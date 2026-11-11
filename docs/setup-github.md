# Setup (GitHub + Azure)

Checklist para subir o Falco e ligar uma superintendência. Tudo é feito por script, exceto onde indicado.
Os scripts de `scripts/bootstrap/` rodam com **Owner** na subscription (e permissão de criar grupos no Entra ID).

## 1. Repositórios

| Repositório | Visibilidade | Conteúdo | Quem escreve |
|---|---|---|---|
| `RodrigoPretes/falco` | privado | módulos, stacks, schemas, scripts, workflow reutilizável, CLI, config das superintendências | Plataforma |
| `RodrigoPretes/<sup>` (`financeiro`, `credito`, `estrategia`) | privado | `<solution>/<env>/<tipo>/<nome>.json`, `.sops.yaml`, `.github/workflows/falco.yml` | Cada superintendência no seu |

O nome do repositório **é** a superintendência (não é um input, para uma não conseguir se passar por outra).
O Falco só aceita o repo se existir `config/superintendencias/<repo>.json` com aquele `github_repository`.

## 2. Limitações do GitHub Free em repositório privado (e como o Falco compensa)

| Recurso que falta | Compensação no Falco |
|---|---|
| Environments com *required reviewers* | Job `aprovação prd`: abre issue no repo da superintendência e espera `aprovado`/`rejeitado` de um aprovador listado em `config/superintendencias/<sup>.json` (no repo Falco, fora do alcance dela). Expira em 60 min; *Re-run failed jobs* pede de novo. |
| Branch protection / rulesets | Step `Exigir PR mergeado`: num push na `main` com JSON alterado, o Falco recusa se o commit não veio de PR mergeado. O `falco apply` exige plan verde e PR em dia com a `main` antes de aplicar e mergear. |
| *Required template* (Azure DevOps) | Credencial federada da identidade Azure presa ao `job_workflow_ref` do workflow do Falco na tag. Workflow escrito pela superintendência não consegue token. |

## 3. Infra base no Azure (uma vez)

`scripts/bootstrap/bootstrap-platform.sh` (idempotente):
- registra os providers `Microsoft.Storage`, `Microsoft.KeyVault` e `Microsoft.ManagedIdentity`
  (as stacks usam `resource_provider_registrations = "none"`: tipo novo que precise de outro provider entra na lista);
- `rg-falco-tfstate-<env>` + `stfalcotfstate<env>` (container `tfstate`; sem shared key, sem acesso público,
  versionamento + soft delete) — backend em `config/backends.json`;
- `rg-falco-core` + `kv-falco-keys` (RBAC, purge protection) para as chaves SOPS;
- `id-falco-platform-<env>` + custom role *Falco Solution Creator*; grava `config/platform.json`;
- lock **ReadOnly** nos RGs da plataforma (`lib.sh`). Os scripts destravam e religam sozinhos.

## 4. Onboarding de uma superintendência

```bash
gh repo create RodrigoPretes/<sup> --private
scripts/bootstrap/onboard.sh <sup> all      # key, devs, github, identity
#   FALCO_DEVS=fulano@empresa.com,beltrano@empresa.com  para já colocar devs no grupo
#   commitar config/superintendencias/<sup>.json no falco e lançar versão (scripts/release.sh)
falco init <sup>                            # no clone do repo da superintendência: workflow, .sops.yaml, README
```

Etapas:
- `key`: chave `<sup>` no `kv-falco-keys` (grava `sops_key_url` no config).
- `devs`: grupo `grp-falco-<sup>-devs` com *Key Vault Crypto User* na chave (é o que libera o `falco encrypt --<sup>`).
- `github`: libera o workflow do Falco para os repos do dono e customiza o `sub` do OIDC do repo (`repo`, `context`, `job_workflow_ref`).
- `identity`: `id-falco-<sup>-<env>` com *Reader* na subscription, *Storage Blob Data Contributor* com ABAC no prefixo
  `<sup>/` e *Key Vault Crypto User* na chave; credenciais federadas `pr-<versão>`/`main-<versão>` nela e
  `<sup>-main-<versão>` na identidade de plataforma; atualiza a condição da plataforma com o novo principal.
  Subject: `repo:<owner>@<owner_id>/<sup>@<repo_id>:<pull_request | ref:refs/heads/main>:job_workflow_ref:<owner>/falco/.github/workflows/falco.yml@refs/tags/<versão>`.

## 5. Remover uma superintendência

```bash
scripts/bootstrap/offboard.sh <sup>   # pede para digitar o nome; apaga RGs, identidades, states, chave, grupo; arquiva o repo
```

## 6. Nova versão do Falco

```bash
scripts/release.sh vX.Y.Z                                               # fixa a action na tag, cria e publica a tag
FALCO_REF=refs/tags/vX.Y.Z scripts/bootstrap/onboard.sh <sup> identity  # credenciais da nova tag (cada superintendência)
# PR no repo <sup>: falco init <sup> --falco-version vX.Y.Z --force  → merge pelo botão
FALCO_REF=refs/tags/vX.Y.Z scripts/bootstrap/onboard.sh <sup> prune     # apaga as credenciais das versões antigas
```
Política: só a última versão tem credencial. O `prune` recusa se a `main` da superintendência ainda não usa a
versão nova (apagar antes derrubaria a pipeline dela).
A tag também publica a CLI na Release (`.github/workflows/cli-release.yml`). Depois cada superintendência troca
`@vX.Y.Z` no `.github/workflows/falco.yml` via PR e baixa a CLI da mesma versão.

A partir da v0.4.0 o workflow da superintendência também precisa de `issue_comment` (para o `falco apply`),
`contents: write` e o mascote em `.github/falco.png`: `falco init --force` regrava os dois arquivos. Limite: 20 credenciais federadas
por identidade — a de plataforma usa uma por superintendência e versão; remover as de versões que ninguém usa mais.

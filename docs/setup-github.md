# Setup (GitHub + Azure)

Checklist para subir o Falco e ligar uma squad. Tudo é feito por script, exceto onde indicado.

## 1. Repositórios

| Repositório | Visibilidade | Conteúdo | Quem escreve |
|---|---|---|---|
| `RodrigoPretes/falco` | privado | módulos, stacks, schemas, scripts, workflow reutilizável, config das squads | Plataforma |
| `RodrigoPretes/squad-<nome>` | privado | `solutions/**.json`, `.sops.yaml`, `.github/workflows/falco.yml` | Cada squad no seu |

O nome `squad-<nome>` é obrigatório: o Falco deriva a squad do nome do repositório (não é um input,
para uma squad não conseguir se passar por outra).

## 2. Limitações do GitHub Free em repositório privado (e como o Falco compensa)

| Recurso que falta | Compensação no Falco |
|---|---|
| Environments com *required reviewers* | Job `aprovação prd`: abre issue no repo da squad e espera `aprovado`/`rejeitado` de um aprovador listado em `config/squads/<squad>.json` (no repo Falco, fora do alcance da squad). Expira em 60 min; *Re-run failed jobs* pede de novo. |
| Branch protection / rulesets | Step `Exigir PR mergeado`: num push na `main` com JSON alterado, o Falco recusa se o commit não veio de PR mergeado. |
| *Required template* (Azure DevOps) | Credencial federada da identidade Azure presa ao `job_workflow_ref` do workflow do Falco na tag. Workflow escrito pela squad não consegue token. |

Se um dia migrar para GitHub Team/Enterprise ou deixar os repos públicos, dá para trocar o gate por
Environments e ligar branch protection com o check `falco / validar` obrigatório.

## 3. Infra base no Azure (uma vez)

`scripts/bootstrap/bootstrap-platform.sh` (idempotente):
- registra os providers `Microsoft.Storage`, `Microsoft.KeyVault` e `Microsoft.ManagedIdentity`;
- `rg-falco-tfstate-<env>` + `stfalcotfstate<env>` (container `tfstate`; sem shared key, sem acesso público,
  versionamento + soft delete) — backend em `config/backends.json`;
- `rg-falco-core` + `kv-falco-keys` (RBAC, purge protection) para as chaves SOPS;
- lock **ReadOnly** nos RGs da plataforma (`lib.sh`). Os scripts destravam e religam sozinhos;
  para mexer à mão: `az lock delete -n falco-platform-readonly -g <rg>` e rode o bootstrap de novo depois.

## 4. Onboarding de uma squad

```bash
scripts/bootstrap/onboard-squad.sh <squad> key        # chave SOPS squad-<squad>; imprime a URL p/ o .sops.yaml
gh repo create RodrigoPretes/squad-<squad> --private  # vazio; conteúdo a partir do modelo squad-arquitetura (sem solutions/*)
scripts/bootstrap/onboard-squad.sh <squad> github     # libera o workflow do Falco e customiza o sub do OIDC
scripts/bootstrap/onboard-squad.sh <squad> identity   # identidades + RBAC + credenciais federadas; grava config/squads/<squad>.json
#   commitar config/squads/<squad>.json no falco e lançar versão (scripts/release.sh); só então dar push no repo da squad
```

`identity` cria, por ambiente, a managed identity `id-falco-<squad>-<env>` (em `rg-falco-core`) com:
- **Contributor** na subscription (cria resource groups);
- **Role Based Access Control Administrator** condicionado às roles *Key Vault Secrets Officer/User*;
- **Storage Blob Data Contributor** no storage de state do ambiente;
- **Key Vault Crypto User** só na chave SOPS da squad;
- credenciais federadas `pr-<versão>` e `main-<versão>` com subject
  `repo:<owner>@<owner_id>/squad-<squad>@<repo_id>:<pull_request | ref:refs/heads/main>:job_workflow_ref:<owner>/falco/.github/workflows/falco.yml@refs/tags/<versão>`
  (prefixo imutável que o GitHub devolve em `actions/oidc/customization/sub`).

## 5. Nova versão do Falco

```bash
scripts/release.sh vX.Y.Z                                       # fixa a action na tag, cria e publica a tag
FALCO_REF=refs/tags/vX.Y.Z scripts/bootstrap/onboard-squad.sh <squad> identity   # credenciais da nova tag
```
Depois a squad troca `@vX.Y.Z` no `.github/workflows/falco.yml` via PR. Limite: 20 credenciais federadas
por identidade — remover as de versões que ninguém usa mais.

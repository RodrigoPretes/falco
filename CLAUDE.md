# Falco — Plataforma de IaC (Terraform)

Contexto para o Claude Code. Responda sempre em português.

## O que é
Falco é a plataforma interna de infraestrutura como código da empresa (no dia a dia: "IaC").
Nome inspirado no falcão-peregrino (*Falco peregrinus*). Existe um projeto CNCF chamado Falco
(segurança em runtime): usar o prefixo `falco-` em repos, pipelines e recursos para evitar confusão.

Modelo: **platform engineering / golden path**. Quem sabe Terraform mantém o Falco; as squads só
declaram o que querem em JSON, sem escrever Terraform.

## Stack
Terraform · Azure · GitHub (repos privados) · GitHub Actions · SOPS (chave no Azure Key Vault) · Checkov · JSON Schema

## Organização no GitHub (decidido em 2026-11-08; Azure DevOps abandonado)
- `RodrigoPretes/falco` (este, privado): módulos, stacks, schemas, policies, scripts, workflow reutilizável e config das squads. Versionado por tag.
- `RodrigoPretes/squad-<nome>` (privado): um por squad, só JSONs + `.github/workflows/falco.yml` que chama o workflow do Falco numa tag. Primeira squad e modelo: `squad-arquitetura` (pasta `../squad-arquitetura/`).
- Plano GitHub Free + repo privado = sem Environments com reviewers e sem branch protection. Compensações no próprio Falco (ver `docs/setup-github.md`).

## Fluxo (decidido)
1. Dev da squad roda a CLI `falco`: escolhe **solution** (≈ resource group), **ambiente** (hml/prd) e **recurso**.
2. A CLI gera o JSON em `solutions/<solution>/<ambiente>/<tipo>/<nome>.json` (e o da solution, se for nova).
3. Dev preenche os parâmetros. Variáveis de ambiente vão em `parameters.secrets` e são criptografadas com **SOPS usando a chave da squad**.
4. Dev cria branch e abre PR para a `main` do repositório da squad.
5. PR: `falco-run.sh validate` (schema, convenção de caminho, segredos criptografados, remoção de JSON) → `plan` HML e PRD + Checkov no plan. Resumo do plan comentado no PR.
6. Merge na `main`: exige que o commit venha de PR → re-plan + `apply` HML; PRD abre issue de aprovação (comentário `aprovado` de um aprovador de `config/squads/<squad>.json`) e só então aplica.

## Decisões técnicas
- **Um state por JSON**: `<squad>/<solution>/<ambiente>/<tipo>/<nome>.tfstate`, storage separado por ambiente.
- **Tipos de recurso** = diretórios em `stacks/` + `schemas/<tipo>.schema.json`. `solution` é processado primeiro (cria `rg-<solution>-<ambiente>`); os outros em ordem alfabética.
- **Stacks** (`stacks/<tipo>`) são root modules finos que chamam `modules/<tipo>`. Variáveis = chaves de `parameters` do JSON. `squad` vem da pipeline (`TF_VAR_squad`).
- **Diff**: PR → `HEAD^1..HEAD` (merge commit); push na main → `github.event.before..HEAD`. Checkout com `fetch-depth: 0`.
- **Remover JSON não destrói**: a validação reprova. Destroy será um fluxo explícito (a definir).
- **Auth**: managed identity por squad/ambiente (`id-falco-<squad>-<env>`, em `rg-falco-core`), OIDC do GitHub. O `sub` do token do repo da squad inclui `job_workflow_ref` e a credencial federada exige o workflow do Falco na tag → só o pipeline oficial obtém credencial (equivalente ao *Required template*).
- **Squad** = nome do repo sem o prefixo `squad-` (não é input). `config/squads/<squad>.json` guarda tenant, subscription, client IDs e aprovadores de PRD.
- **Código do Falco no runner**: vem pela action interna `.github/actions/falco` (o GitHub baixa o repo inteiro; sem token extra). A tag do `uses:` da action é ajustada pelo `scripts/release.sh`.
- **Segredos — decisão consciente do Rodrigo**: valores das variáveis de ambiente passam pelo Git criptografados (SOPS) e são gravados no Key Vault pelo Terraform. Consequência aceita: ficam em texto puro no tfstate → storage de state tratado como sensível. Evolução futura possível: `value_wo` (write-only) ou squad gravando o valor direto no cofre.
- **Key Vault**: RBAC; a identidade da pipeline recebe *Key Vault Secrets Officer* no cofre (com espera de 60s para propagar); `secret_readers` concede *Key Vault Secrets User* (= mudança de permissão, revisão de Segurança). Nomes de segredo: só letras, números e hífen.
- **Acesso público do Key Vault** ligado por padrão porque o agente não está na VNet. Fechar exige agente self-hosted na VNet + private endpoint.
- **Runner**: GitHub-hosted `ubuntu-latest`, fixo no workflow (sem inputs: a squad não escolhe runner nem nome de squad).
- **Ferramentas sem cache** (`actions/cache` do repo da squad é gravável por quem tem push na main dela): baixadas por job, terraform/sops conferidos por SHA256 e pip com versão fixa (`config/versions.env`).
- **State isolado por squad**: Storage Blob Data Contributor com condição ABAC no prefixo `<squad>/` (listar fica liberado para o `terraform init`).
- **require-pr**: o HEAD do push precisa ser o `merge_commit_sha` de um PR mergeado na main; push forçado é recusado.
- **Subscription única** (`Azure subscription 1`): HML e PRD separados por resource group e storage de state, não por subscription.
- **Locks ReadOnly** em `rg-falco-core` e `rg-falco-tfstate-*` (`scripts/bootstrap/lib.sh`): Contributor das squads não altera a plataforma (ex.: religar shared key do state e listar chaves). Scripts de bootstrap destravam e religam.
- **RG da solution** precisa ter a tag `squad` da própria squad (checado no `falco-run.sh` antes do plan/apply).
- **Versões** (`config/versions.env`): Terraform 1.15.7, sops 3.13.3; azurerm 4.81 (lock files commitados por stack, plataforma linux_amd64).
- **Infra base** (`scripts/bootstrap/`): `bootstrap-platform.sh` cria `rg-falco-tfstate-<env>`/`stfalcotfstate<env>` e `rg-falco-core`/`kv-falco-keys`; `onboard-squad.sh <squad> key|identity|github|all` cria a chave SOPS, as identidades com RBAC e credenciais federadas, grava `config/squads/<squad>.json` e configura o OIDC/acesso no GitHub.

## Estrutura deste repositório
```
stacks/<tipo>/          root modules (backend azurerm parcial)
modules/<tipo>/         lógica reutilizável
schemas/<tipo>.schema.json
scripts/falco-run.sh    validate | plan <env> | apply <env> | changed <env>
scripts/install-tools.sh   idempotente; ferramentas Python em venv (PEP 668)
scripts/gh/             require-pr, comentário do plan no PR, gate de aprovação (issue)
scripts/bootstrap/      infra base e onboarding de squad (az CLI + gh)
scripts/release.sh      lança versão (tag) do Falco
.github/workflows/falco.yml        workflow reutilizável chamado pelas squads
.github/workflows/ci.yml           CI deste repo (terraform fmt/validate, shellcheck)
.github/actions/falco/             action interna (contexto, ferramentas, login, execução)
config/                 versions.env, backends.json, squads/<squad>.json
policies/.checkov.yaml  policy-as-code no plan (soft-fail por enquanto)
cli/README.md           especificação da CLI
docs/                   arquitetura (Mermaid) e setup (GitHub + Azure)
```

## Pendências / próximos passos
- Implementar a CLI (`cli/README.md`) — linguagem a definir.
- **BLOQUEANTE antes da 2ª squad** — isolamento entre squads: as identidades têm Contributor + RBAC Administrator (condicionado às roles de segredo do KV) na subscription inteira. Uma squad consegue alterar RGs/cofres de outra e se dar *Key Vault Secrets Officer* no cofre de outra. Caminhos: subscription por squad (management group), ou RGs pré-criados pela plataforma com RBAC por RG. Também alcança RGs fora do Falco na subscription.
- Cada versão nova do Falco exige credenciais federadas novas por squad (`FALCO_REF=... onboard-squad.sh <squad> identity`), e onboarding de squad nova exige release (config fica na tag). Avaliar tag móvel de major (`v0`) se ficar trabalhoso.
- Tag mutável: `v0.1.0` pode ser movida por quem escreve no `falco` (sem rulesets de tag no Free privado). Avaliar fixar `uses` por SHA e a credencial federada no SHA.
- Mesma identidade para plan (PR) e apply: separar identidade de plan (somente leitura) quando houver mais squads.
- Gate de aprovação por issue mantém o job esperando (consome minutos do Actions). Reavaliar se migrar para plano com Environments.
- Definir o fluxo de destroy.
- Drift detection: pipeline agendada com `plan -detailed-exitcode` por state.
- Calibrar Checkov e sair do soft-fail; regra para exigir Segurança quando o plan tiver `azurerm_role_assignment`.
- O login do `az` (azure/login, usado pelo sops) expira em ~1h; o Terraform renova o token OIDC sozinho. Só importa se um job passar de 1h.

## Perguntas em aberto
1. ~~HML e PRD em subscriptions separadas?~~ Não: subscription única, separação por RG/storage.
2. Promoção HML → PRD é obrigatória ou os ambientes evoluem de forma independente? (hoje: independentes)
3. Existe infra criada manualmente que precisa de `terraform import`?
4. ~~A pipeline pode criar resource groups?~~ Sim: Contributor na subscription (ver pendência de escopo).

## Regras de trabalho
- Nunca rodar `terraform apply` ou `destroy` localmente contra ambientes reais; apply só via pipeline.
- Não commitar `*.tfstate`, planos, `*.tfvars(.json)` nem JSON de squad com segredo descriptografado.
- Ao criar um tipo de recurso novo: `modules/<tipo>` + `stacks/<tipo>` + `schemas/<tipo>.schema.json` + exemplo na doc.

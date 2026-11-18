# Falco — Plataforma de IaC (Terraform)

Contexto para o Claude Code. Responda sempre em português.

## O que é
Falco é a plataforma interna de infraestrutura como código da empresa (no dia a dia: "IaC").
Nome inspirado no falcão-peregrino (*Falco peregrinus*). Existe um projeto CNCF chamado Falco
(segurança em runtime): usar o prefixo `falco-` em repos, pipelines e recursos para evitar confusão.

Modelo: **platform engineering / golden path**. Quem sabe Terraform mantém o Falco; as superintendências só
declaram o que querem em JSON (gerado pela CLI `falco`), sem escrever Terraform.

**Superintendências** (= squads de desenvolvimento da empresa; decidido em 2026-11-09): `financeiro` (Financeiro),
`credito` (Crédito), `estrategia` (Estratégia). Nome técnico sem acento, minúsculo; nome de exibição no config.

## Stack
Terraform · Azure · GitHub (repos privados) · GitHub Actions · SOPS (chave no Azure Key Vault) · Checkov · JSON Schema · Go (CLI)

## Organização no GitHub (decidido em 2026-11-08; Azure DevOps abandonado)
- `RodrigoPretes/falco` (este, privado): módulos, stacks, schemas, policies, scripts, workflow reutilizável, CLI e config das superintendências. Versionado por tag.
- `RodrigoPretes/<sup>` (privado, **sem prefixo**): um por superintendência (`financeiro`, `credito`, `estrategia`), só JSONs + `.sops.yaml` + `.github/workflows/falco.yml` que chama o workflow do Falco numa tag. Criado com `falco init` (template em `templates/superintendencia/`).
- A squad de teste `arquitetura` (`squad-arquitetura`) foi substituída pelas superintendências e é removida com `scripts/bootstrap/offboard.sh arquitetura` (repo arquivado).
- Plano GitHub Free + repo privado = sem Environments com reviewers e sem branch protection. Compensações no próprio Falco (ver `docs/setup-github.md`).

## Fluxo (decidido)
1. Dev da superintendência roda `falco` no clone do repo: escolhe **solution** (projeto, ex.: `emprestimos` → RG `rg-<sup>-emprestimos-<env>`), **ambiente** (hml/prd), **região** (padrão `eastus2` em hml, `brazilsouth` em prd; RG sempre em `brazilsouth`), **recurso** e o nome. Só campos obrigatórios são perguntados.
2. A CLI gera o JSON em `<solution>/<ambiente>/<tipo>/<nome>.json` na raiz do repo (e o da solution, se ainda não existir no ambiente). Key Vault: gera também `<nome>.secrets.json` (texto puro, `.gitignore`, com `_leia-me`).
3. Dev escreve as variáveis no `.secrets.json` (`"NOME": "valor"`) e roda `falco encrypt --<sup> <arquivo>`: injeta em `parameters.secrets`, criptografa com SOPS (chave da superintendência; acesso pelo grupo `grp-falco-<sup>-devs`) e apaga o `.secrets.json`. Alterar depois: `falco secrets --<sup>` recria o arquivo (decrypt).
4. Dev cria branch e abre PR para a `main` do repositório da superintendência.
5. PR: `falco-run.sh validate` (schema, convenção de caminho, segredos criptografados, remoção de JSON) → `plan` HML e PRD + Checkov no plan → **uma mensagem fixa no PR com o mascote** (`scripts/gh/report.sh`): deu certo ou não, o que corrigir, próximo passo.
6. **`falco apply`** (decidido em 2026-11-10; modelo apply → merge): o autor do PR comenta `falco apply` → `apply-gate.sh` (autor, em dia com a main, plan verde no commit, aprovação PRD) → apply HML → apply PRD → merge pelo `GITHUB_TOKEN` (não dispara o push) → mensagem com o resultado. Falhou: PR continua aberto, corrige nele.
7. Merge manual na `main` (fallback): exige que o commit venha de PR → re-plan + `apply` HML; PRD abre issue de aprovação (comentário `aprovado` de um aprovador de `config/superintendencias/<sup>.json`) e só então aplica.

## Decisões técnicas
- **Um state por JSON**: `<sup>/<solution>/<ambiente>/<tipo>/<nome>.tfstate`, storage separado por ambiente.
- **Tipos de recurso** = diretórios em `stacks/` + `schemas/<tipo>.schema.json`. Padrão de criação e catálogo: `docs/novo-tipo-de-recurso.md`. Ordem de processamento por `x-falco-order` no schema (solution 0 → base 10 → compute/dados 20 → roleassignment 90; empate alfabético). Disponíveis: `solution`, `keyvault`, `managedidentity`, `nsg`, `roleassignment` (fase 1), `storage`, `servicebus`, `containerregistry` (fase 2), `appserviceplan`, `webapp`, `functionapp` (fase 3), `postgresql`, `mysql`, `vm` (fase 4) — plano de 4 fases decidido em 2026-11-15 concluído.
- **Bancos e VM** (fase 4): PostgreSQL/MySQL Flexible Server privados (VNet injection na subnet delegada do catálogo + zona privada do catálogo); senha do admin gerada na pipeline (`ephemeral random_password`) e passada **write-only** ao servidor e ao `azurerm_key_vault_secret` do Key Vault da solution (`password_keyvault`) → fora do tfstate; rotação por `password_version`. VM Linux sem IP público, só chave SSH ou login Entra ID, NSG na NIC, imagens aprovadas (Ubuntu 24.04/22.04, Debian 12, RHEL 9).
- **App Service** (fase 3): plano é tipo próprio; webapp/functionapp referenciam o plano pelo nome (ID por convenção, mesmo PR pode criar os dois; `x-falco-ref-same-location`), VNet integration obrigatória numa subnet `appservice` do catálogo com `vnet_route_all`. Webapp guarda `hostname_prefix` (1º rótulo) + `domain` wildcard (`config/domains.json`) → tag/output `fqdn`; DNS, custom hostname e certificado ficam para depois. Managed identity opcional (lookup → PR separado), usada para ACR pull e referências ao Key Vault.
- **Private endpoint** (fase 2): `modules/private-endpoint` (auxiliar, não é tipo) com zona privatelink do catálogo. Storage sempre privado (sem chave de acesso, `data_plane_available = false`, containers/filas via ARM). Service Bus e ACR: privados só no Premium (o Azure não tem private endpoint no Standard/Basic), sem connection string/admin em todos os SKUs.
- **Catálogos** (decidido em 2026-11-15): `config/networks.json` (subnets/zonas privadas EXISTENTES por ambiente, chave + propósito + região; o JSON guarda só a chave), `config/domains.json` (wildcards por ambiente; webapp guarda só o prefixo — DNS/certificado ficam para depois), `config/roles.json` (allowlist de roles = condição ABAC do RG). Rede de teste `rg-falco-network-<env>`/`vnet-falco-<env>` só no ar durante testes (custo fixo das zonas privadas; decidido em 2026-11-15): `scripts/bootstrap/test-network.sh up|down|status|catalog` — o bootstrap cria só a role; identidades recebem só *Falco Network Joiner* (join em subnets e zonas privadas, sem escrita de registro DNS: zonas são compartilhadas). Validar no 1º private endpoint (fase 2) que o zone group funciona só com join. PaaS em rede privada (VNet injection/private endpoint). NSG associado à NIC da VM, nunca à subnet.
- **Referências entre recursos** (`x-falco-kind: ref`): por convenção de nome no RG, sem remote state. Campo com `x-falco-ref-lookup` (data source no plan, ex.: managed identity do roleassignment) exige o recurso já na main → PR separado (validate reprova no mesmo PR).
- **Role assignments**: só pelo tipo `roleassignment` (e `secret_readers` do keyvault); `location` fixo brazilsouth. PR de upgrade do Falco (muda `.github/workflows/falco.yml`, que está nos `paths` do workflow da superintendência — corrigido em 2026-11-17, antes o upgrade não disparava a pipeline) re-planeja/re-aplica todas as solutions do ambiente, para o RG pegar a allowlist nova. Upgrade vindo de versão que não re-aplica (≤ v0.4.1): merge pelo botão (o push roda a versão nova), não `falco apply` (roda o workflow da main antiga).
- **Stacks** (`stacks/<tipo>`) são root modules finos que chamam `modules/<tipo>`. Variáveis = chaves de `parameters` do JSON. `superintendencia` vem da pipeline (`TF_VAR_superintendencia`); o stack `solution` também recebe `TF_VAR_superintendencia_principal_id`. Providers com `resource_provider_registrations = "none"`.
- **Diff**: PR → `HEAD^1..HEAD` (merge commit); push na main → `github.event.before..HEAD`; `falco apply` → `merge-base(origin/main, head do PR)..head`. Checkout com `fetch-depth: 0`.
- **`falco apply`**: evento `issue_comment` (roda o workflow da main da superintendência); OIDC sai com `sub` da main → usa a credencial `main-<versão>` (sem credencial nova). Um job com `concurrency: falco-<repo>-apply`, compartilhada com os applies de push. Aprovação de PRD **provisória**: *Approve* no commit atual de alguém em `approvers.prd`, ou o próprio aprovador comentando. Próxima etapa: aprovadores por tipo de recurso/área (ex.: keyvault → Segurança, storage → Infra) como review obrigatório do PR, em config do Falco.
- **Mensagens no PR**: `falco-run.sh` grava resultados em JSON Lines (`FALCO_RESULTS`); `report.sh` + `report.jq` renderizam (teste: `scripts/gh/report_test.sh`). Mascote: `.github/falco.png` do repo da superintendência (o do Falco é privado para os devs), vindo de `templates/superintendencia/` via `falco init`.
- **Remover JSON não destrói**: a validação reprova. Destroy será um fluxo explícito (a definir).
- **Auth**: managed identity por superintendência/ambiente (`id-falco-<sup>-<env>`, em `rg-falco-core`), OIDC do GitHub. O `sub` do token do repo inclui `job_workflow_ref` e a credencial federada exige o workflow do Falco na tag → só o pipeline oficial obtém credencial (equivalente ao *Required template*).
- **Isolamento entre superintendências (resolvido em 2026-11-09)**: identidade da superintendência só tem *Reader* na subscription. O apply do stack `solution` roda com `id-falco-platform-<env>` (custom role *Falco Solution Creator* = criar RG; RBAC Admin com ABAC: só Contributor/RBAC Admin para os principals das superintendências; blobs `*/*/<env>/solution/*.tfstate`), que dá à identidade da superintendência Contributor + RBAC Admin (condicionado à allowlist `config/roles.json`) **só no RG**. O `falco-run.sh` troca `ARM_CLIENT_ID` (mesmo token OIDC). Detalhes em `docs/arquitetura.md`.
- **Superintendência** = nome do repo (não é input). Só vale com `config/superintendencias/<sup>.json` (name, display_name, github_repository, tenant, subscription, sops_key_url, devs_group_id, client/principal IDs por ambiente, aprovadores de PRD). `config/platform.json`: client IDs da identidade de plataforma.
- **Código do Falco no runner**: vem pela action interna `.github/actions/falco` (o GitHub baixa o repo inteiro; sem token extra). A tag do `uses:` da action é ajustada pelo `scripts/release.sh`.
- **Segredos — decisão consciente do Rodrigo**: valores das variáveis de ambiente passam pelo Git criptografados (SOPS) e são gravados no Key Vault pelo Terraform. Consequência aceita: ficam em texto puro no tfstate → storage de state tratado como sensível. Evolução futura possível: `value_wo` (write-only) ou superintendência gravando o valor direto no cofre. (Senhas geradas pelo Falco — bancos — já usam write-only e não vão para o state.)
- **Key Vault**: RBAC; a identidade da pipeline recebe *Key Vault Secrets Officer* no cofre (com espera de 60s para propagar); `secret_readers` concede *Key Vault Secrets User* (= mudança de permissão, revisão de Segurança). Nomes de segredo: só letras, números e hífen.
- **Acesso público do Key Vault** ligado por padrão porque o agente não está na VNet. Fechar exige agente self-hosted na VNet + private endpoint.
- **Runner**: GitHub-hosted `ubuntu-latest`, fixo no workflow (sem inputs: a superintendência não escolhe runner nem o próprio nome).
- **Ferramentas sem cache** (`actions/cache` do repo da superintendência é gravável por quem tem push na main dela): baixadas por job, terraform/sops conferidos por SHA256 e pip com versão fixa (`config/versions.env`).
- **State isolado por superintendência**: Storage Blob Data Contributor com condição ABAC no prefixo `<sup>/` (listar fica liberado para o `terraform init`).
- **require-pr**: o HEAD do push precisa ser o `merge_commit_sha` de um PR mergeado na main; push forçado é recusado.
- **Subscription única** (`Azure subscription 1`): HML e PRD separados por resource group e storage de state, não por subscription.
- **Locks ReadOnly** em `rg-falco-core` e `rg-falco-tfstate-*` (`scripts/bootstrap/lib.sh`): defesa em profundidade sobre a plataforma. Scripts de bootstrap destravam e religam.
- **RG da solution** precisa ter a tag `superintendencia` da própria (checado no `falco-run.sh` antes do plan/apply; defesa extra ao RBAC).
- **Região (decidido em 2026-11-09)**: `config/regions.json` (lista, padrão por ambiente, região fixa do RG). Schemas: `location` com `x-falco-kind: region` e `enum` igual à lista (teste da CLI confere); `solution.location` é `const: brazilsouth`.
- **CLI `falco`** (Go, `cli/`, módulo na raiz `github.com/RodrigoPretes/falco`): embute `schemas/`, `config/superintendencias/`, `config/{regions,networks,domains,roles}.json` e `templates/` (`assets.go`) → versão da CLI = tag. Perguntas vêm do schema (só `required` ou `x-falco-ask`; `x-falco-prompt`, `x-falco-suggest`, `x-falco-when`, `x-falco-kind: region|secrets|subnet|domain|ref|role`; array de objetos não é perguntado). Segredos nunca no terminal: `<recurso>.secrets.json` (pacote `secretsfile`); a pipeline reprova `*.secrets.json` commitado. `falco encrypt --<sup>` usa `sops --azure-kv` com a chave do config e recusa chave de outra superintendência. Release por GoReleaser (`.github/workflows/cli-release.yml`) na tag.
- **Versões** (`config/versions.env`): Terraform 1.15.7, sops 3.13.3; azurerm 4.81 e random 3.9 (bancos: senha ephemeral; stacks com write-only exigem Terraform ≥ 1.11) — lock files commitados por stack, plataforma linux_amd64.
- **Infra base** (`scripts/bootstrap/`): `bootstrap-platform.sh` cria `rg-falco-tfstate-<env>`/`stfalcotfstate<env>`, `rg-falco-core`/`kv-falco-keys` e a identidade de plataforma; `onboard.sh <sup> key|devs|github|identity|all` cria chave SOPS, grupo de devs, identidades com RBAC e credenciais federadas (também na de plataforma), grava `config/superintendencias/<sup>.json` e configura o OIDC no GitHub; `offboard.sh <sup>` remove tudo (RGs, identidades, states, chave, grupo, config) e arquiva o repo.

## Estrutura deste repositório
```
stacks/<tipo>/          root modules (backend azurerm parcial)
modules/<tipo>/         lógica reutilizável
schemas/<tipo>.schema.json
scripts/falco-run.sh    validate | plan <env> | apply <env> | changed <env>
scripts/install-tools.sh   idempotente; ferramentas Python em venv (PEP 668)
scripts/gh/             require-pr, apply-gate/merge (falco apply), report (mensagens no PR), gate de aprovação (issue)
scripts/bootstrap/      infra base, test-network.sh (rede de teste up/down), onboard.sh e offboard.sh de superintendência (az CLI + gh)
scripts/release.sh      lança versão (tag) do Falco
.github/workflows/falco.yml        workflow reutilizável chamado pelas superintendências
.github/workflows/ci.yml           CI deste repo (terraform fmt/validate, shellcheck, go vet/test)
.github/workflows/cli-release.yml  publica a CLI na Release da tag (GoReleaser)
.github/actions/falco/             action interna (contexto, ferramentas, login, execução)
config/                 versions.env, backends.json, platform.json, regions/networks/domains/roles.json, superintendencias/<sup>.json
templates/superintendencia/   template do repo de superintendência (falco init)
assets.go, go.mod       embed dos schemas/config/templates na CLI
policies/.checkov.yaml  policy-as-code no plan (soft-fail por enquanto)
cli/                    CLI falco em Go (cmd/falco, internal/{catalog,resource,repo,sops,wizard,commands})
docs/                   arquitetura (Mermaid), setup (GitHub + Azure), novo-tipo-de-recurso (padrão de tipos)
```

## Pendências / próximos passos
- Cada versão nova do Falco exige credenciais federadas novas por superintendência (`FALCO_REF=... onboard.sh <sup> identity`), e onboarding de superintendência nova exige release (config fica na tag; a CLI também). **Política (2026-11-11): só a última versão tem credencial** — depois de migrar o repo, `onboard.sh <sup> prune` apaga as antigas (limite de 20 por identidade; a de plataforma usa 1 por superintendência). Avaliar tag móvel de major (`v0`) para acabar com credencial por versão.
- Tag mutável: `v0.1.0` pode ser movida por quem escreve no `falco` (sem rulesets de tag no Free privado). Avaliar fixar `uses` por SHA e a credencial federada no SHA.
- Mesma identidade da superintendência para plan (PR) e apply: separar identidade de plan (somente leitura).
- Identidade de plataforma pode atribuir Contributor às identidades das superintendências em qualquer escopo (ABAC não restringe escopo); mitigado por só o código do Falco na tag obter token. Avaliar management group/subscription por superintendência se crescer.
- Gate de aprovação por issue mantém o job esperando (consome minutos do Actions). Reavaliar se migrar para plano com Environments.
- Definir o fluxo de destroy.
- Aprovadores por tipo de recurso/área no `falco apply` (substitui a regra provisória de PRD). Decidir se o merge manual continua aplicando ou passa a ser recusado.
- Validar no 1º uso real do `falco apply`: OIDC aceito com a credencial `main-<versão>` e mascote visível para quem só tem acesso ao repo da superintendência.
- Drift detection: pipeline agendada com `plan -detailed-exitcode` por state.
- Defesa extra contra sequestro de DNS nas zonas privatelink compartilhadas: Azure Policy negando private endpoint cujo alvo esteja fora do RG de quem cria, ou zonas por superintendência quando entrarem redes reais (hoje mitigado por só o código do Falco na tag usar as identidades).
- Function app: storage do host com chave de acesso e acesso público (provisório). Evoluir para `storage_uses_managed_identity` + storage privado com private endpoints (blob/queue/table/file).
- Validar no 1º apply real da fase 4: VNet injection dos bancos e NIC da VM só com *Falco Network Joiner* (join na subnet e na zona privada) e o write-only da senha com o Terraform da pipeline.
- Webapp: binding do domínio (custom hostname + certificado wildcard + registro DNS) e checagem de `hostname_prefix` repetido no mesmo domínio.
- Validar no 1º apply real da fase 2: DNS zone group do private endpoint só com join (Falco Network Joiner) e storage sem acesso público criando containers/filas via ARM.
- Calibrar Checkov e sair do soft-fail; regra para exigir Segurança quando o plan tiver `azurerm_role_assignment`.
- O login do `az` (azure/login, usado pelo sops) expira em ~1h; o Terraform renova o token OIDC sozinho. Só importa se um job passar de 1h.

## Perguntas em aberto
1. ~~HML e PRD em subscriptions separadas?~~ Não: subscription única, separação por RG/storage.
2. Promoção HML → PRD é obrigatória ou os ambientes evoluem de forma independente? (hoje: independentes)
3. Existe infra criada manualmente que precisa de `terraform import`?
4. ~~A pipeline pode criar resource groups?~~ Sim, só a identidade de plataforma no apply do stack `solution`.

## Regras de trabalho
- Nunca rodar `terraform apply` ou `destroy` localmente contra ambientes reais; apply só via pipeline.
- Não commitar `*.tfstate`, planos, `*.tfvars(.json)` nem JSON de superintendência com segredo descriptografado.
- Ao criar ou alterar um tipo de recurso: seguir `docs/novo-tipo-de-recurso.md` (checklist, contrato do schema, regras de Terraform) e atualizar a tabela/exemplos de lá.
- Mudou algo da CLI: `go test ./... && go vet ./...` e `gofmt`.

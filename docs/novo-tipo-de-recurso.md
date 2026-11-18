# Tipos de recurso do Falco — padrão de criação

Referência única para **criar ou alterar um tipo de recurso** no Falco (ex.: `storage`, `webapp`) e para
consultar os tipos que já existem. Todo tipo segue o mesmo contrato: a superintendência declara um **JSON
parametrizado** (gerado pela CLI `falco`), e a pipeline transforma esse JSON em Terraform (`stacks/<tipo>`).
Ninguém das superintendências escreve Terraform.

## 1. Fluxo ponta a ponta

```mermaid
flowchart LR
  dev["Dev da superintendência<br/>falco new / falco"] -->|gera| json["&lt;solution&gt;/&lt;env&gt;/&lt;tipo&gt;/&lt;nome&gt;.json"]
  json --> pr["PR para a main<br/>(repo da superintendência)"]
  pr --> val["falco-run.sh validate<br/>schema · caminho · catálogos · refs · segredos"]
  val --> plan["plan HML + PRD<br/>+ Checkov"]
  plan --> msg["mensagem fixa no PR<br/>(mascote)"]
  msg -->|autor comenta| apply["falco apply"]
  apply --> gate["apply-gate.sh<br/>autor · em dia · plan verde · aprovação PRD"]
  gate --> ah["apply HML"] --> ap["apply PRD"] --> merge["merge do PR"]
```

1. `falco` (interativo) ou `falco new <tipo> --solution X --env hml --set campo=valor` grava o JSON.
2. PR → validação + plan dos dois ambientes + Checkov → mensagem no PR com o resultado.
3. Plan verde → o autor comenta **`falco apply`** → aplica HML, depois PRD, e faz o merge. Falhou: o PR fica
   aberto e a correção vai no próprio PR.

Ordem dentro de um mesmo PR: por camada (`x-falco-order`, seção 4), depois alfabética. Um PR pode criar a
solution, um plano de App Service e o web app juntos.

## 2. O que compõe um tipo

| Peça | Caminho | Papel |
|---|---|---|
| Schema | `schemas/<tipo>.schema.json` | contrato do JSON (validação na CLI e na pipeline) + perguntas da CLI (`x-falco-*`) |
| Stack | `stacks/<tipo>/main.tf` + `.terraform.lock.hcl` | root module fino: variáveis = chaves de `parameters`, backend parcial, provider |
| Módulo | `modules/<tipo>/{main,variables,outputs}.tf` | a lógica (recursos, tags, regras de segurança) |
| Módulos auxiliares (se precisar) | `modules/private-endpoint` | peças reaproveitadas pelos tipos; não são tipos (não têm `stacks/`) |
| Catálogos (se precisar) | `config/networks.json`, `config/domains.json`, `config/roles.json` | valores que a superintendência só **escolhe** (subnets, domínios, roles) |
| Provider do Azure | `scripts/bootstrap/bootstrap-platform.sh` | registro do resource provider (as stacks usam `resource_provider_registrations = "none"`) |

Não existe registro central de tipos: **um diretório em `stacks/` + o schema = tipo disponível** (pipeline e
CLI descobrem sozinhas).

## 3. Checklist para criar um tipo

1. `modules/<tipo>/` — recursos, `locals.tags` padrão, outputs úteis (IDs, nomes, FQDN).
2. `stacks/<tipo>/main.tf` — copie um stack existente (ex.: `stacks/managedidentity`) e ajuste variáveis/outputs.
3. `schemas/<tipo>.schema.json` — copie o esqueleto da seção 6; declare `x-falco-order`.
4. Catálogo/role: campo de subnet → `x-falco-kind: subnet`; recurso que pode receber role → adicione o tipo em
   `modules/roleassignment` (`local.providers`), no `enum` de `target_type` do `roleassignment.schema.json` e nos
   `targets` das roles em `config/roles.json`.
5. Resource provider novo → lista do `bootstrap-platform.sh` (e rodar o bootstrap).
6. Lock file: `cd stacks/<tipo> && terraform init -backend=false && terraform providers lock -platform=linux_amd64`.
7. Local: `terraform fmt -recursive`, `terraform validate` no stack, `go test ./... && go vet ./...`, `gofmt -l .`,
   `shellcheck -S warning scripts/**/*.sh`. Lógica condicional (SKU, private endpoint): `terraform test` com
   `mock_provider "azurerm"` numa cópia do stack sem o bloco `backend` e com um `config/networks.json` de teste
   (os mocks precisam de `id` no formato do Azure, ex.: `mock_resource "azurerm_x" { defaults = { id = "/subscriptions/..." } }`).
8. Teste da CLI no estilo de `TestFluxoRoleAssignment` (`cli/internal/commands/commands_test.go`).
9. Documentação: seção 8 deste arquivo (exemplo de JSON), `README.md` e `CLAUDE.md`.
10. Release (`scripts/release.sh`) → `FALCO_REF=<tag> onboard.sh <sup> identity` (credenciais da versão) → PR de
    upgrade nas superintendências.

## 4. Contrato do schema

Todo JSON tem três blocos:

```json
{
  "falco": { "resource": "<tipo>", "schemaVersion": 1 },
  "parameters": { "solution": "pix", "environment": "hml", "name": "...", "location": "eastus2", "...": "..." },
  "sops": { "...": "só quando há segredos (falco encrypt)" }
}
```

Regras fixas (validadas pela pipeline e pela CLI):

- Caminho = `<solution>/<hml|prd>/<tipo>/<nome>.json`, com `parameters.solution`, `parameters.environment`,
  `falco.resource` e `parameters.name` batendo com o caminho.
- `parameters.solution`, `environment` e `name` são obrigatórios (menos no tipo `solution`, que não tem `name`).
- A solution (`<solution>/<env>/solution/<solution>.json`) precisa existir no ambiente.
- `additionalProperties: false` em todos os níveis: campo desconhecido reprova.
- `tags` (mapa) sempre opcional; `solution`, `environment`, `superintendencia` e `managed_by=falco` são automáticas.
- Remover um JSON **não destrói** o recurso: a validação reprova.

### Anotações `x-falco-*`

| Anotação | Onde | Efeito |
|---|---|---|
| `x-falco-order: <n>` | raiz do schema | camada de processamento: `0` solution · `10` base (managedidentity, nsg, keyvault, storage, servicebus, containerregistry, appserviceplan) · `20` compute/dados (webapp, functionapp, postgresql, mysql, vm) · `90` roleassignment. Sem anotação = 50 (o teste da CLI exige declarar). |
| `x-falco-prompt` | campo | texto da pergunta |
| `x-falco-suggest` | campo (qualquer string) | sugestão (`{superintendencia}`, `{solution}`, `{environment}`), encurtada até casar com o `pattern` (nomes só alfanuméricos: sem hífens, terminando no ambiente). No `falco new` vira o valor se não houver `--set` |
| `x-falco-ask: true` | campo opcional | pergunta mesmo sem ser `required` |
| `x-falco-when: {"campo": "valor" \| ["v1","v2"]}` | campo | só pergunta/grava se os campos citados tiverem esses valores (use `if/then` no schema para a regra valer também na validação) |
| `x-falco-kind: region` | `location` | vem do passo "Região"; `enum` = `config/regions.json` (teste confere) |
| `x-falco-kind: secrets` | objeto | nunca perguntado: vira `<recurso>.secrets.json` → `falco encrypt` (SOPS) |
| `x-falco-kind: subnet` + `x-falco-subnet-purpose` | string | chave de `config/networks.json` do ambiente, com o propósito (`appservice`, `postgresql`, `mysql`, `privateendpoint`, `vm`) e **a mesma região do recurso** |
| `x-falco-kind: domain` | string | domínio wildcard de `config/domains.json` do ambiente |
| `x-falco-kind: ref` + `x-falco-ref: <tipo>` | string | nome de outro recurso **da mesma solution/ambiente** (o JSON dele precisa existir) |
| `x-falco-ref-from: <campo>` | string ref | tipo referenciado vem de outro campo (ex.: `target_type` do roleassignment) |
| `x-falco-ref-lookup: true` | string ref | o Terraform **lê** o recurso no plan (data source): ele precisa já existir na main → criar em PR separado |
| `x-falco-ref-same-location: true` | string ref | o recurso referenciado precisa estar na mesma região (ex.: webapp e App Service Plan) |
| `x-falco-kind: role` | string | role de `config/roles.json` (`enum` igual ao config — teste confere) |
| `type: array` de `object` | campo | lista de objetos (ex.: regras de NSG): a CLI grava o `default` e o dev edita o JSON |

Tipos de campo que a CLI entende: `string` (+`pattern`), `integer`, `boolean`, `enum`, `array` de strings
("a, b, c"), `object` de strings ("k=v, k2=v2"), além das anotações acima.

## 5. Regras de projeto (Terraform)

- **Stack fino**: variáveis = chaves de `parameters` + `superintendencia` (da pipeline, `TF_VAR_superintendencia`).
  Nada de lógica no stack além de montar `resource_group_name = "rg-${superintendencia}-${solution}-${environment}"`.
- **Provider**: `resource_provider_registrations = "none"`; versões só pelo lock file (`azurerm ~> 4.0`, hoje 4.81).
- **Catálogo nunca no JSON**: o JSON guarda a *chave* (ex.: `falco-teste-appservice`); o stack lê o ID com
  `jsondecode(file("${path.module}/../../config/networks.json"))`. Quem muda o catálogo é a Plataforma (PR no Falco).
- **Referências entre recursos por convenção de nome**, sem `terraform_remote_state`: monte o ID
  (`${rg_id}/providers/Microsoft.Web/serverFarms/${var.app_service_plan}`) sempre que possível — assim o mesmo PR
  pode criar os dois. Só use data source quando precisar de um atributo gerado (ex.: `principal_id`) e marque o
  campo com `x-falco-ref-lookup: true`.
- **Permissões**: `azurerm_role_assignment` só nos módulos `roleassignment` e `keyvault`. A condição ABAC do RG
  (`modules/solution`) recusa qualquer role fora de `config/roles.json`.
- **Nunca** alterar VNet/subnet/zonas do catálogo (a identidade só tem *Falco Network Joiner*: `join`).
- **Rede privada por padrão** em PaaS (VNet injection ou private endpoint). O runner do GitHub não está na VNet:
  evite recursos que o Terraform cria pelo **plano de dados** com acesso público desligado (prefira APIs de ARM,
  ex.: `azurerm_storage_container`/`azurerm_storage_queue` com `storage_account_id`; no storage o provider usa
  `features { storage { data_plane_available = false } }` e `storage_use_azuread = true`).
- **Private endpoint**: sempre pelo `modules/private-endpoint` (alvo = recurso criado pelo próprio módulo, nunca um ID
  vindo do JSON; zona privatelink do catálogo; registro A gravado pelo Azure). O stack resolve a subnet e as zonas
  do catálogo e passa `private_endpoint = { subnet_id, zone_ids }` ao módulo; o output `private_endpoints`
  (sub-recurso → IP) fica no stack.
- **Regras entre campos** (ex.: "subnet só no Premium"): `if/then` no schema (CLI e pipeline) + `validation` na
  variável do stack (Terraform ≥ 1.9 aceita referência a outras variáveis) + `precondition` no módulo.
- **Segredos**: preferir gerar na pipeline e nunca passar pelo Git: `ephemeral "random_password"` + atributos
  **write-only** (`*_wo` + `*_wo_version`, Terraform ≥ 1.11) no recurso e no `azurerm_key_vault_secret` (`value_wo`)
  de um Key Vault da solution — o valor não fica no tfstate; rotação incrementando um `*_version` no JSON (ver
  `modules/postgresql`). Quando o valor vier do dev: `x-falco-kind: secrets` (SOPS). Nos testes com
  `mock_provider`, recurso ephemeral não é mockável: use o provider `random` real (roda local).
- **Região**: recurso na região escolhida (`x-falco-kind: region`); RG e role assignment sempre `brazilsouth`.
- **PRD mais rígido** via `var.environment == "prd" ? ... : ...` (ex.: purge protection, retenção, HA).

## 6. Esqueletos

### Schema

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "$id": "falco/<tipo>.schema.json",
  "x-falco-order": 10,
  "title": "Falco — <Nome>",
  "type": "object",
  "required": ["falco", "parameters"],
  "additionalProperties": false,
  "properties": {
    "falco": {
      "type": "object", "required": ["resource", "schemaVersion"], "additionalProperties": false,
      "properties": { "resource": { "const": "<tipo>" }, "schemaVersion": { "const": 1 } }
    },
    "parameters": {
      "type": "object",
      "required": ["solution", "environment", "name"],
      "additionalProperties": false,
      "properties": {
        "solution": { "type": "string", "pattern": "^[a-z][a-z0-9-]{1,29}$" },
        "environment": { "enum": ["hml", "prd"] },
        "name": { "type": "string", "pattern": "...", "x-falco-prompt": "Nome", "x-falco-suggest": "<pref>-{solution}-{environment}" },
        "location": { "x-falco-kind": "region", "enum": ["brazilsouth", "eastus2", "eastus", "centralus", "southcentralus", "westus2", "westus3"] },
        "tags": { "type": "object", "additionalProperties": { "type": "string" }, "x-falco-prompt": "Tags extras" }
      }
    },
    "sops": { "type": "object" }
  },
  "description": "Uma frase: o que o tipo cria."
}
```

### Stack

```hcl
terraform {
  required_version = ">= 1.10"
  backend "azurerm" {}
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.0" }
  }
}

provider "azurerm" {
  resource_provider_registrations = "none"
  features {}
}

variable "solution" { type = string }
variable "environment" { type = string }
variable "name" { type = string }
variable "superintendencia" { type = string }
variable "location" {
  type    = string
  default = "brazilsouth"
}
variable "tags" {
  type    = map(string)
  default = {}
}

module "<tipo>" {
  source              = "../../modules/<tipo>"
  name                = var.name
  resource_group_name = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution            = var.solution
  environment         = var.environment
  superintendencia    = var.superintendencia
  location            = var.location
  tags                = var.tags
}
```

### Módulo (tags padrão)

```hcl
locals {
  tags = merge(var.tags, {
    solution         = var.solution
    environment      = var.environment
    superintendencia = var.superintendencia
    managed_by       = "falco"
  })
}
```

## 7. Catálogos da Plataforma

| Arquivo | Conteúdo | Quem mantém |
|---|---|---|
| `config/regions.json` | regiões oferecidas, padrão por ambiente, região do RG | Plataforma |
| `config/networks.json` | `environments.<env>.subnets.<chave> = {id, region, purpose, label}` e `private_dns_zones.<zona> = id` | Plataforma (rede de teste: `test-network.sh catalog`, IDs pelos nomes fixos; redes reais por PR) |
| `config/domains.json` | domínios wildcard por ambiente (o 1º é o padrão) | Plataforma |
| `config/roles.json` | allowlist de roles (`name`, `id`, `targets`) — também é a condição ABAC do RG | Plataforma + Segurança |

Mudou um catálogo → release do Falco (CLI e pipeline embutem a versão da tag). Mudou `roles.json` → os RGs
existentes só pegam a nova allowlist quando a solution é re-aplicada: o **PR de upgrade de versão** (que altera
`.github/workflows/falco.yml` da superintendência) re-planeja e re-aplica todas as solutions automaticamente — o
workflow da superintendência tem o próprio arquivo nos `paths` para isso. Merge do PR de upgrade: **pelo botão**
quando a main ainda está numa versão que não re-aplica as solutions (o `falco apply` roda o workflow da main; o
push do merge já roda a versão nova: apply HML + issue de aprovação de PRD).

Rede de **teste** (`scripts/bootstrap/test-network.sh`): tem custo fixo (zonas DNS privadas, ~US$ 4/mês por
ambiente), então só fica no ar durante os testes — `up` cria VNet/subnets/zonas e dá a role às identidades,
`down` apaga tudo (recusa se alguma subnet estiver em uso), `status` mostra o que existe e o custo. O catálogo não
muda entre `down` e `up` (mesmos IDs); com a rede fora do ar, só o apply de recursos com rede privada falha.

Rede: as identidades das superintendências recebem *Falco Network Joiner* no `rg-falco-network-<env>` (join em
subnets e nas zonas privadas; sem escrita de registros DNS) pelo `onboard.sh <sup> identity`.

## 8. Tipos disponíveis

| Tipo | Ordem | Cria | Observações |
|---|---|---|---|
| `solution` | 0 | resource group `rg-<sup>-<solution>-<env>` (brazilsouth) + RBAC da superintendência no RG | apply com a identidade de plataforma |
| `keyvault` | 10 | Key Vault (RBAC) + segredos (SOPS) + `secret_readers` | acesso público ligado (runner fora da VNet) |
| `managedidentity` | 10 | managed identity user-assigned | permissões via `roleassignment` |
| `nsg` | 10 | Network Security Group + regras | associado à NIC das VMs, nunca à subnet do catálogo |
| `storage` | 10 | storage account StorageV2 privado + containers + filas + private endpoint de blob (e queue, com filas) | sem acesso público e sem chave de acesso (só Entra ID); `private_endpoint_subnet` obrigatório; roles `Storage Blob/Queue Data *` |
| `servicebus` | 10 | namespace + filas + tópicos | só Entra ID (`local_auth` desligado); **Premium**: privado + private endpoint (`private_endpoint_subnet` obrigatório, `capacity`); **Standard**: público (o Azure não tem private endpoint no Standard); roles `Azure Service Bus Data Sender/Receiver` |
| `appserviceplan` | 10 | App Service Plan Linux | B1 padrão; VNet integration exige Basic ou superior; EP1-EP3 = Functions Premium |
| `webapp` | 20 | web app Linux no plano, integrado a uma VNet do catálogo | `subnet` (appservice) obrigatória, todo o tráfego de saída pela VNet (`vnet_route_all`); `hostname_prefix` + `domain` → tag/output `fqdn` (DNS e certificado wildcard numa etapa futura); runtimes dotnet/node/python/java ou docker (`docker_image`, pull pela VNet com a managed identity); HTTPS only, TLS 1.2, sem FTP/publicação por senha |
| `functionapp` | 20 | function app Linux (Functions v4) no plano, integrada a uma VNet do catálogo | storage próprio do host (`storage_account_name`) com chave de acesso — provisório; runtimes dotnet-isolated/node/python/java/powershell; `always_on` false em EP* |
| `postgresql` | 20 | PostgreSQL Flexible Server (14/15/16) + bancos | privado: VNet injection na subnet `postgresql` do catálogo + zona privada do catálogo; senha do admin gerada na pipeline, **write-only** (fora do tfstate) e gravada no Key Vault da solution (`password_keyvault`, segredo `<servidor>-admin-password`); rotação: `password_version`; HA ZoneRedundant (não em B_*) |
| `mysql` | 20 | MySQL Flexible Server (8.0) + bancos (utf8mb4) | igual ao postgresql, com `storage_gb` e subnet `mysql` |
| `vm` | 20 | VM Linux (Ubuntu 24.04/22.04, Debian 12, RHEL 9) + NIC + discos | sem IP público, só chave SSH (senha desligada) ou login Entra ID (`entra_login` + roles Virtual Machine User/Administrator Login); NSG da solution na NIC; managed identity opcional (por convenção, mesmo PR); `data_disks` editados no JSON |
| `containerregistry` | 10 | Azure Container Registry | sem admin e sem pull anônimo; **Premium**: privado + private endpoint + `retention_days`; **Basic/Standard**: público; roles `AcrPull`/`AcrPush` |
| `roleassignment` | 90 | uma role da allowlist no RG ou num recurso da solution | `location` fixo em brazilsouth; managed identity precisa existir antes (PR separado) |

### Exemplos

`managedidentity` — `pix/hml/managedidentity/id-pix-hml.json`

```json
{
  "falco": { "resource": "managedidentity", "schemaVersion": 1 },
  "parameters": { "solution": "pix", "environment": "hml", "name": "id-pix-hml", "location": "eastus2" }
}
```

`nsg` — `pix/hml/nsg/nsg-pix-hml.json` (regras editadas direto no JSON; prioridade única por direção;
`source_address_prefixes`/`destination_address_prefixes` padrão `VirtualNetwork`)

```json
{
  "falco": { "resource": "nsg", "schemaVersion": 1 },
  "parameters": {
    "solution": "pix", "environment": "hml", "name": "nsg-pix-hml", "location": "eastus2",
    "rules": [
      { "name": "ssh-da-vnet", "priority": 100, "direction": "Inbound", "access": "Allow", "protocol": "Tcp",
        "destination_port_ranges": ["22"], "source_address_prefixes": ["VirtualNetwork"] },
      { "name": "nega-internet", "priority": 4000, "direction": "Inbound", "access": "Deny", "protocol": "*",
        "destination_port_ranges": ["*"], "source_address_prefixes": ["Internet"] }
    ]
  }
}
```

`roleassignment` — `pix/hml/roleassignment/ra-pix-kv-leitura.json` (identidade da solution lê os segredos do cofre)

```json
{
  "falco": { "resource": "roleassignment", "schemaVersion": 1 },
  "parameters": {
    "solution": "pix", "environment": "hml", "name": "ra-pix-kv-leitura", "location": "brazilsouth",
    "target_type": "keyvault", "target_name": "kv-credito-pix-hml",
    "role": "Key Vault Secrets User",
    "principal_type": "managedidentity", "managed_identity": "id-pix-hml",
    "description": "API do pix lê as variáveis de ambiente"
  }
}
```

Para um object ID externo (app registration, grupo): `"principal_type": "object_id", "principal_id": "<guid>"`.
Escopo no RG inteiro: `"target_type": "resourcegroup"` sem `target_name`.

`storage` — `pix/hml/storage/stcreditopixhml.json` (`private_endpoint_subnet` = chave do catálogo, mesma região)

```json
{
  "falco": { "resource": "storage", "schemaVersion": 1 },
  "parameters": {
    "solution": "pix", "environment": "hml", "name": "stcreditopixhml", "location": "eastus2",
    "private_endpoint_subnet": "falco-teste-privateendpoint",
    "account_replication_type": "LRS", "access_tier": "Hot",
    "containers": ["comprovantes"], "queues": ["pedidos"],
    "versioning_enabled": true, "delete_retention_days": 7
  }
}
```

`servicebus` — `pix/hml/servicebus/sb-credito-pix-hml.json` (Premium; no Standard, sem `capacity` e sem subnet)

```json
{
  "falco": { "resource": "servicebus", "schemaVersion": 1 },
  "parameters": {
    "solution": "pix", "environment": "hml", "name": "sb-credito-pix-hml", "location": "eastus2",
    "sku": "Premium", "capacity": 1, "private_endpoint_subnet": "falco-teste-privateendpoint",
    "queues": ["pagamentos"], "topics": ["eventos-pix"]
  }
}
```

`containerregistry` — `pix/hml/containerregistry/acrcreditopixhml.json`

```json
{
  "falco": { "resource": "containerregistry", "schemaVersion": 1 },
  "parameters": {
    "solution": "pix", "environment": "hml", "name": "acrcreditopixhml", "location": "eastus2",
    "sku": "Premium", "private_endpoint_subnet": "falco-teste-privateendpoint", "retention_days": 7
  }
}
```

`webapp` — `pix/hml/webapp/app-credito-pix-hml.json` (VNet do catálogo + nome DNS `pix-api.hml.empresa.com.br`)

```json
{
  "falco": { "resource": "webapp", "schemaVersion": 1 },
  "parameters": {
    "solution": "pix", "environment": "hml", "name": "app-credito-pix-hml", "location": "eastus2",
    "app_service_plan": "asp-pix-hml",
    "subnet": "falco-teste-appservice",
    "hostname_prefix": "pix-api", "domain": "hml.empresa.com.br",
    "runtime": "node", "runtime_version": "22-lts",
    "managed_identity": "id-pix-hml",
    "app_settings": { "NODE_ENV": "production", "DB_PASSWORD": "@Microsoft.KeyVault(VaultName=kv-credito-pix-hml;SecretName=DB-PASSWORD)" },
    "health_check_path": "/health",
    "always_on": true
  }
}
```

`postgresql` — `pix/hml/postgresql/psql-credito-pix-hml.json`

```json
{
  "falco": { "resource": "postgresql", "schemaVersion": 1 },
  "parameters": {
    "solution": "pix", "environment": "hml", "name": "psql-credito-pix-hml", "location": "eastus2",
    "subnet": "falco-teste-postgresql", "password_keyvault": "kv-credito-pix-hml",
    "server_version": "16", "sku_name": "B_Standard_B1ms", "storage_mb": 32768,
    "backup_retention_days": 7, "high_availability": false,
    "databases": ["pix", "auditoria"], "administrator_login": "falcoadmin", "password_version": 1
  }
}
```

`vm` — `pix/hml/vm/vm-pix-hml.json`

```json
{
  "falco": { "resource": "vm", "schemaVersion": 1 },
  "parameters": {
    "solution": "pix", "environment": "hml", "name": "vm-pix-hml", "location": "eastus2",
    "subnet": "falco-teste-vm", "size": "Standard_B2s", "image": "ubuntu-24.04",
    "admin_username": "falcoadmin", "admin_ssh_public_key": "ssh-ed25519 AAAA... rodrigo@notebook",
    "nsg": "nsg-pix-hml", "managed_identity": "id-pix-hml", "entra_login": true,
    "os_disk_size_gb": 64, "os_disk_type": "StandardSSD_LRS",
    "data_disks": [{ "lun": 0, "size_gb": 128, "type": "StandardSSD_LRS" }]
  }
}
```

CLI:

```bash
falco new storage --solution pix --env hml --set private_endpoint_subnet=falco-teste-privateendpoint \
  --set containers=comprovantes --set queues=pedidos
falco new servicebus --solution pix --env hml --set sku=Premium --set private_endpoint_subnet=falco-teste-privateendpoint
falco new roleassignment --solution pix --env hml --name ra-pix-sb-envio \
  --set target_type=servicebus --set target_name=sb-credito-pix-hml \
  --set "role=Azure Service Bus Data Sender" --set managed_identity=id-pix-hml
falco new appserviceplan --solution pix --env hml --set sku_name=P0v3
falco new webapp --solution pix --env hml --set app_service_plan=asp-pix-hml \
  --set subnet=falco-teste-appservice --set hostname_prefix=pix-api \
  --set runtime=docker --set docker_image=acrcreditopixhml.azurecr.io/pix/api:1.0.0 --set managed_identity=id-pix-hml
falco new functionapp --solution pix --env hml --set app_service_plan=asp-pix-hml \
  --set subnet=falco-teste-appservice --set runtime=python --set runtime_version=3.12
falco new postgresql --solution pix --env hml --set subnet=falco-teste-postgresql \
  --set password_keyvault=kv-credito-pix-hml --set databases=pix,auditoria
falco new vm --solution pix --env hml --set subnet=falco-teste-vm --set nsg=nsg-pix-hml \
  --set "admin_ssh_public_key=$(cat ~/.ssh/id_ed25519.pub)"
falco new managedidentity --solution pix --env hml
falco new roleassignment --solution pix --env hml --name ra-pix-kv-leitura \
  --set target_type=keyvault --set target_name=kv-credito-pix-hml \
  --set "role=Key Vault Secrets User" --set managed_identity=id-pix-hml
```

Senha do banco: o app lê do Key Vault (referência `@Microsoft.KeyVault(VaultName=kv-credito-pix-hml;SecretName=psql-credito-pix-hml-admin-password)`
no `app_settings` do webapp, com a managed identity tendo *Key Vault Secrets User* no cofre). Para trocar a senha,
incremente `password_version` no JSON e abra o PR.

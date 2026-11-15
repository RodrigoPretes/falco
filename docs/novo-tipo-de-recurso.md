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
   `shellcheck -S warning scripts/**/*.sh`.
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
| `x-falco-suggest` | campo | sugestão (`{superintendencia}`, `{solution}`, `{environment}`), encurtada até casar com o `pattern` |
| `x-falco-ask: true` | campo opcional | pergunta mesmo sem ser `required` |
| `x-falco-when: {"campo": "valor" \| ["v1","v2"]}` | campo | só pergunta/grava se os campos citados tiverem esses valores (use `if/then` no schema para a regra valer também na validação) |
| `x-falco-kind: region` | `location` | vem do passo "Região"; `enum` = `config/regions.json` (teste confere) |
| `x-falco-kind: secrets` | objeto | nunca perguntado: vira `<recurso>.secrets.json` → `falco encrypt` (SOPS) |
| `x-falco-kind: subnet` + `x-falco-subnet-purpose` | string | chave de `config/networks.json` do ambiente, com o propósito (`appservice`, `postgresql`, `mysql`, `privateendpoint`, `vm`) e **a mesma região do recurso** |
| `x-falco-kind: domain` | string | domínio wildcard de `config/domains.json` do ambiente |
| `x-falco-kind: ref` + `x-falco-ref: <tipo>` | string | nome de outro recurso **da mesma solution/ambiente** (o JSON dele precisa existir) |
| `x-falco-ref-from: <campo>` | string ref | tipo referenciado vem de outro campo (ex.: `target_type` do roleassignment) |
| `x-falco-ref-lookup: true` | string ref | o Terraform **lê** o recurso no plan (data source): ele precisa já existir na main → criar em PR separado |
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
  ex.: `azurerm_storage_container` com `storage_account_id`).
- **Segredos**: preferir gerar no Terraform (`random_password`) e gravar num Key Vault da solution a passar senha
  pelo Git. Quando o valor vier do dev: `x-falco-kind: secrets` (SOPS).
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
| `config/networks.json` | `environments.<env>.subnets.<chave> = {id, region, purpose, label}` e `private_dns_zones.<zona> = id` | Plataforma (`bootstrap-platform.sh` gera a rede de teste; redes reais por PR com `FALCO_TEST_NETWORK=0`) |
| `config/domains.json` | domínios wildcard por ambiente (o 1º é o padrão) | Plataforma |
| `config/roles.json` | allowlist de roles (`name`, `id`, `targets`) — também é a condição ABAC do RG | Plataforma + Segurança |

Mudou um catálogo → release do Falco (CLI e pipeline embutem a versão da tag). Mudou `roles.json` → os RGs
existentes só pegam a nova allowlist quando a solution é re-aplicada: o **PR de upgrade de versão** (que altera
`.github/workflows/falco.yml` da superintendência) re-planeja e re-aplica todas as solutions automaticamente.

Rede: as identidades das superintendências recebem *Falco Network Joiner* no `rg-falco-network-<env>` (join em
subnets e nas zonas privadas; sem escrita de registros DNS) pelo `onboard.sh <sup> identity`.

## 8. Tipos disponíveis

| Tipo | Ordem | Cria | Observações |
|---|---|---|---|
| `solution` | 0 | resource group `rg-<sup>-<solution>-<env>` (brazilsouth) + RBAC da superintendência no RG | apply com a identidade de plataforma |
| `keyvault` | 10 | Key Vault (RBAC) + segredos (SOPS) + `secret_readers` | acesso público ligado (runner fora da VNet) |
| `managedidentity` | 10 | managed identity user-assigned | permissões via `roleassignment` |
| `nsg` | 10 | Network Security Group + regras | associado à NIC das VMs, nunca à subnet do catálogo |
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

CLI:

```bash
falco new managedidentity --solution pix --env hml
falco new roleassignment --solution pix --env hml --name ra-pix-kv-leitura \
  --set target_type=keyvault --set target_name=kv-credito-pix-hml \
  --set "role=Key Vault Secrets User" --set managed_identity=id-pix-hml
```

### Próximos tipos (planejados)

| Fase | Tipos | Pontos principais |
|---|---|---|
| 2 | `storage`, `servicebus`, `containerregistry` | private endpoint na subnet `privateendpoint` do catálogo (Service Bus/ACR só Premium), sem acesso público |
| 3 | `appserviceplan`, `webapp`, `functionapp` | webapp: subnet `appservice` do catálogo (VNet integration), `hostname_prefix` (1º rótulo) + `domain` wildcard → output `fqdn`; DNS e certificado numa etapa futura |
| 4 | `postgresql`, `mysql`, `vm` | bancos Flexible Server com VNet injection e senha gerada gravada num Key Vault da solution; VM só Linux, chave SSH, sem IP público, NSG na NIC |

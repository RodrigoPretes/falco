# Módulo "keyvault": cria um Key Vault (RBAC) dentro do resource group da solution
# e grava os segredos (variáveis de ambiente) recebidos.
#
# DECISÃO CONSCIENTE: os valores dos segredos chegam criptografados (SOPS) no repositório
# da superintendência, são descriptografados só dentro da pipeline e ficam no tfstate em texto puro.
# Por isso o storage de state é tratado como dado sensível (ver CLAUDE.md).
# Evolução futura possível: trocar `value` por `value_wo` (write-only) para não gravar no state.

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }
}

data "azurerm_client_config" "current" {}

locals {
  tags = merge(var.tags, {
    solution         = var.solution
    environment      = var.environment
    superintendencia = var.superintendencia
    managed_by       = "falco"
  })
}

resource "azurerm_key_vault" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = var.sku_name

  # `rbac_authorization_enabled` substituiu `enable_rbac_authorization` no azurerm 4.x (validado com 4.81).
  rbac_authorization_enabled = true

  purge_protection_enabled      = var.environment == "prd"
  soft_delete_retention_days    = var.environment == "prd" ? 90 : 7
  public_network_access_enabled = var.public_network_access_enabled

  tags = local.tags
}

# A identidade da pipeline precisa gravar segredos no plano de dados do cofre.
resource "azurerm_role_assignment" "pipeline_secrets_officer" {
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# Identidades das aplicações que vão LER os segredos.
# Role assignment = mudança de permissão -> cai na aprovação de Segurança (branch policy por path/policy no plan).
resource "azurerm_role_assignment" "secret_readers" {
  for_each             = toset(var.secret_readers)
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = each.value
}

# A propagação do RBAC leva alguns segundos; sem a espera o primeiro apply costuma dar 403.
resource "time_sleep" "rbac_propagation" {
  depends_on      = [azurerm_role_assignment.pipeline_secrets_officer]
  create_duration = "60s"
}

resource "azurerm_key_vault_secret" "this" {
  for_each = nonsensitive(toset(keys(var.secrets)))

  name         = each.value
  value        = var.secrets[each.value]
  key_vault_id = azurerm_key_vault.this.id
  content_type = "env"
  tags         = local.tags

  depends_on = [time_sleep.rbac_propagation]
}

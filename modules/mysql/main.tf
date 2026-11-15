# Módulo "mysql": MySQL Flexible Server privado — VNet injection numa subnet delegada do catálogo, zona DNS privada do
# catálogo, sem acesso público.
#
# Senha do admin: gerada na pipeline (ephemeral random_password) e passada como WRITE-ONLY ao servidor e ao Key Vault
# da solution (segredo <servidor>-admin-password). Não fica no tfstate nem no Git. Só muda quando password_version
# muda (rotação). O cofre é da própria solution: a identidade da pipeline já é Key Vault Secrets Officer nele.

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}

data "azurerm_client_config" "current" {}

ephemeral "random_password" "admin" {
  length           = 32
  special          = true
  override_special = "!#%*-_=+"
  min_lower        = 2
  min_upper        = 2
  min_numeric      = 2
  min_special      = 2
}

locals {
  tags = merge(var.tags, {
    solution         = var.solution
    environment      = var.environment
    superintendencia = var.superintendencia
    managed_by       = "falco"
  })
  rg_id        = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/${var.resource_group_name}"
  key_vault_id = "${local.rg_id}/providers/Microsoft.KeyVault/vaults/${var.password_keyvault}"
}

resource "azurerm_mysql_flexible_server" "this" {
  name                = var.name
  resource_group_name = var.resource_group_name
  location            = var.location
  version             = var.server_version
  sku_name            = var.sku_name

  delegated_subnet_id   = var.subnet_id
  private_dns_zone_id   = var.private_dns_zone_id
  public_network_access = "Disabled"

  storage {
    size_gb           = var.storage_gb
    auto_grow_enabled = true
  }

  administrator_login               = var.administrator_login
  administrator_password_wo         = ephemeral.random_password.admin.result
  administrator_password_wo_version = var.password_version

  backup_retention_days = var.backup_retention_days

  dynamic "high_availability" {
    for_each = var.high_availability ? [1] : []
    content {
      mode = "ZoneRedundant"
    }
  }

  tags = local.tags

  lifecycle {
    # O Azure escolhe a zona (e a da réplica) na criação; mudar depois exige recriar.
    ignore_changes = [zone, high_availability[0].standby_availability_zone]
    precondition {
      condition     = !(var.high_availability && startswith(var.sku_name, "B_"))
      error_message = "Alta disponibilidade não existe nos SKUs burstable (B_*)."
    }
  }
}

resource "azurerm_key_vault_secret" "admin_password" {
  name             = "${var.name}-admin-password"
  key_vault_id     = local.key_vault_id
  value_wo         = ephemeral.random_password.admin.result
  value_wo_version = var.password_version
  content_type     = "mysql-admin-password (usuário: ${var.administrator_login})"
  tags             = local.tags

  # Grava depois do servidor: se a criação do servidor falhar, o cofre não fica com uma senha que não vale.
  depends_on = [azurerm_mysql_flexible_server.this]
}

resource "azurerm_mysql_flexible_database" "this" {
  for_each            = toset(var.databases)
  name                = each.value
  resource_group_name = var.resource_group_name
  server_name         = azurerm_mysql_flexible_server.this.name
  charset             = "utf8mb4"
  collation           = "utf8mb4_0900_ai_ci"
}

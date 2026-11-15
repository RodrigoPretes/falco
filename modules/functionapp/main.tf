# Módulo "functionapp": function app Linux (Functions v4) integrada a uma VNet existente do catálogo (tráfego de
# saída pela VNet), HTTPS only, TLS 1.2, sem FTP e sem publicação por usuário/senha.
#
# Storage do host: storage account próprio, com chave de acesso (padrão do Azure Functions) e sem acesso público a
# blobs. DECISÃO PROVISÓRIA (2026-11-15): evolução para identidade (storage_uses_managed_identity) + storage privado
# com private endpoints de blob/queue/table/file fica como pendência.

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

data "azurerm_client_config" "current" {}

data "azurerm_user_assigned_identity" "this" {
  count               = var.managed_identity == null ? 0 : 1
  name                = var.managed_identity
  resource_group_name = var.resource_group_name
}

locals {
  tags = merge(var.tags, {
    solution         = var.solution
    environment      = var.environment
    superintendencia = var.superintendencia
    managed_by       = "falco"
  })

  service_plan_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/${var.resource_group_name}/providers/Microsoft.Web/serverFarms/${var.app_service_plan}"
  identity        = one(data.azurerm_user_assigned_identity.this)
}

resource "azurerm_storage_account" "host" {
  name                            = var.storage_account_name
  resource_group_name             = var.resource_group_name
  location                        = var.location
  account_kind                    = "StorageV2"
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  https_traffic_only_enabled      = true
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = true
  tags                            = merge(local.tags, { usage = "functionapp-host:${var.name}" })
}

resource "azurerm_linux_function_app" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  service_plan_id     = local.service_plan_id

  storage_account_name        = azurerm_storage_account.host.name
  storage_account_access_key  = azurerm_storage_account.host.primary_access_key
  functions_extension_version = "~4"

  virtual_network_subnet_id = var.subnet_id

  https_only                                     = true
  public_network_access_enabled                  = true
  ftp_publish_basic_authentication_enabled       = false
  webdeploy_publish_basic_authentication_enabled = false
  key_vault_reference_identity_id                = try(local.identity.id, null)

  app_settings = var.app_settings

  dynamic "identity" {
    for_each = local.identity == null ? [] : [local.identity]
    content {
      type         = "UserAssigned"
      identity_ids = [identity.value.id]
    }
  }

  site_config {
    always_on                         = var.always_on
    ftps_state                        = "Disabled"
    http2_enabled                     = true
    minimum_tls_version               = "1.2"
    scm_minimum_tls_version           = "1.2"
    vnet_route_all_enabled            = true
    health_check_path                 = var.health_check_path
    health_check_eviction_time_in_min = var.health_check_path == null ? null : 10

    application_stack {
      dotnet_version              = var.runtime == "dotnet-isolated" ? var.runtime_version : null
      use_dotnet_isolated_runtime = var.runtime == "dotnet-isolated" ? true : null
      node_version                = var.runtime == "node" ? var.runtime_version : null
      python_version              = var.runtime == "python" ? var.runtime_version : null
      java_version                = var.runtime == "java" ? var.runtime_version : null
      powershell_core_version     = var.runtime == "powershell" ? var.runtime_version : null
    }
  }

  tags = local.tags
}

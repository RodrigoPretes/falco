# Módulo "webapp": web app Linux integrado a uma VNet existente do catálogo (todo o tráfego de saída pela VNet),
# HTTPS only, TLS 1.2, sem FTP e sem publicação por usuário/senha.
# Nome DNS: só registra fqdn = <hostname_prefix>.<domain> (tag e output). Custom hostname, DNS e o certificado
# wildcard ficam para uma etapa futura (decidido em 2026-11-15).

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

data "azurerm_client_config" "current" {}

# Managed identity da solution (client ID para ACR pull e referências ao Key Vault): precisa já existir
# (x-falco-ref-lookup no schema: o validate recusa identidade criada no mesmo PR).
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
  fqdn = "${var.hostname_prefix}.${var.domain}"

  service_plan_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/${var.resource_group_name}/providers/Microsoft.Web/serverFarms/${var.app_service_plan}"
  identity        = one(data.azurerm_user_assigned_identity.this)
  docker          = var.runtime == "docker"

  # registry/repositorio:tag -> URL do registry + repositorio:tag
  docker_registry = local.docker ? split("/", var.docker_image)[0] : null
  docker_name     = local.docker ? join("/", slice(split("/", var.docker_image), 1, length(split("/", var.docker_image)))) : null
}

resource "azurerm_linux_web_app" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  service_plan_id     = local.service_plan_id

  virtual_network_subnet_id = var.subnet_id
  vnet_image_pull_enabled   = local.docker

  https_only                                     = true
  public_network_access_enabled                  = true
  client_affinity_enabled                        = false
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

    container_registry_use_managed_identity       = local.docker && local.identity != null
    container_registry_managed_identity_client_id = local.docker ? try(local.identity.client_id, null) : null

    application_stack {
      dotnet_version      = var.runtime == "dotnet" ? var.runtime_version : null
      node_version        = var.runtime == "node" ? var.runtime_version : null
      python_version      = var.runtime == "python" ? var.runtime_version : null
      java_version        = var.runtime == "java" ? var.runtime_version : null
      java_server         = var.runtime == "java" ? "JAVA" : null
      java_server_version = var.runtime == "java" ? var.runtime_version : null
      docker_image_name   = local.docker_name
      docker_registry_url = local.docker ? "https://${local.docker_registry}" : null
    }
  }

  tags = merge(local.tags, { fqdn = local.fqdn })

  lifecycle {
    precondition {
      condition     = local.docker ? var.docker_image != null : var.runtime_version != null
      error_message = "runtime docker exige docker_image; os demais exigem runtime_version."
    }
  }
}

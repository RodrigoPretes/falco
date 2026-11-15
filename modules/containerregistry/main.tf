# Módulo "containerregistry": ACR sem usuário admin e sem pull anônimo (acesso por Entra ID: AcrPull/AcrPush via
# roleassignment). Premium: sem acesso público + private endpoint (subnet do catálogo) e retenção de manifests
# sem tag. Basic/Standard: o Azure não oferece private endpoint, então o registry fica público.

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

locals {
  tags = merge(var.tags, {
    solution         = var.solution
    environment      = var.environment
    superintendencia = var.superintendencia
    managed_by       = "falco"
  })
}

locals {
  premium = var.sku == "Premium"
}

resource "azurerm_container_registry" "this" {
  name                          = var.name
  location                      = var.location
  resource_group_name           = var.resource_group_name
  sku                           = var.sku
  admin_enabled                 = false
  anonymous_pull_enabled        = false
  public_network_access_enabled = !local.premium
  network_rule_bypass_option    = "AzureServices"
  retention_policy_in_days      = local.premium && var.retention_days > 0 ? var.retention_days : null
  tags                          = local.tags

  lifecycle {
    precondition {
      condition     = !local.premium || var.private_endpoint != null
      error_message = "Container Registry Premium exige private_endpoint_subnet."
    }
  }
}

module "private_endpoint" {
  source = "../private-endpoint"
  count  = local.premium ? 1 : 0

  target_id           = azurerm_container_registry.this.id
  target_name         = var.name
  subresource         = "registry"
  subnet_id           = var.private_endpoint.subnet_id
  private_dns_zone_id = var.private_endpoint.zone_ids["privatelink.azurecr.io"]
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = local.tags
}

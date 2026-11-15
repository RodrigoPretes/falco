# Módulo "servicebus": namespace com filas e tópicos, autenticação só por Entra ID (local_auth desligado).
# Premium: sem acesso público + private endpoint (subnet do catálogo). Standard: o Azure não oferece private
# endpoint, então o namespace fica público (mas sem connection string: só identidades com role de dados).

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

resource "azurerm_servicebus_namespace" "this" {
  name                          = var.name
  location                      = var.location
  resource_group_name           = var.resource_group_name
  sku                           = var.sku
  capacity                      = local.premium ? var.capacity : 0
  premium_messaging_partitions  = local.premium ? 1 : 0
  local_auth_enabled            = false
  minimum_tls_version           = "1.2"
  public_network_access_enabled = !local.premium
  tags                          = local.tags

  lifecycle {
    precondition {
      condition     = !local.premium || var.private_endpoint != null
      error_message = "Service Bus Premium exige private_endpoint_subnet."
    }
  }
}

resource "azurerm_servicebus_queue" "this" {
  for_each     = toset(var.queues)
  name         = each.value
  namespace_id = azurerm_servicebus_namespace.this.id
}

resource "azurerm_servicebus_topic" "this" {
  for_each     = toset(var.topics)
  name         = each.value
  namespace_id = azurerm_servicebus_namespace.this.id
}

module "private_endpoint" {
  source = "../private-endpoint"
  count  = local.premium ? 1 : 0

  target_id           = azurerm_servicebus_namespace.this.id
  target_name         = var.name
  subresource         = "namespace"
  subnet_id           = var.private_endpoint.subnet_id
  private_dns_zone_id = var.private_endpoint.zone_ids["privatelink.servicebus.windows.net"]
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = local.tags
}

# Módulo "storage": storage account privado (sem acesso público, sem chave de acesso: só Entra ID), com
# private endpoint de blob (e de queue, quando houver filas) numa subnet do catálogo.
# Containers e filas são criados pela API do ARM (storage_account_id): o runner do GitHub não alcança o plano de
# dados de um storage sem acesso público (o stack usa features.storage.data_plane_available = false).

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
  # Sub-recursos do Private Link -> zona privatelink do catálogo.
  pe_zones = {
    blob  = "privatelink.blob.core.windows.net"
    queue = "privatelink.queue.core.windows.net"
  }
  pe_subresources = length(var.queues) > 0 ? ["blob", "queue"] : ["blob"]
}

resource "azurerm_storage_account" "this" {
  name                     = var.name
  resource_group_name      = var.resource_group_name
  location                 = var.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = var.account_replication_type
  access_tier              = var.access_tier

  https_traffic_only_enabled        = true
  min_tls_version                   = "TLS1_2"
  public_network_access_enabled     = false
  allow_nested_items_to_be_public   = false
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  cross_tenant_replication_enabled  = false
  infrastructure_encryption_enabled = true

  blob_properties {
    versioning_enabled = var.versioning_enabled

    delete_retention_policy {
      days = var.delete_retention_days
    }

    container_delete_retention_policy {
      days = var.delete_retention_days
    }
  }

  tags = local.tags

  lifecycle {
    precondition {
      condition     = var.private_endpoint != null
      error_message = "storage exige private_endpoint_subnet (sem acesso público, só private endpoint)."
    }
  }
}

resource "azurerm_storage_container" "this" {
  for_each              = toset(var.containers)
  name                  = each.value
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}

resource "azurerm_storage_queue" "this" {
  for_each           = toset(var.queues)
  name               = each.value
  storage_account_id = azurerm_storage_account.this.id
}

module "private_endpoint" {
  source   = "../private-endpoint"
  for_each = toset(local.pe_subresources)

  target_id           = azurerm_storage_account.this.id
  target_name         = var.name
  subresource         = each.value
  subnet_id           = var.private_endpoint.subnet_id
  private_dns_zone_id = var.private_endpoint.zone_ids[local.pe_zones[each.value]]
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = local.tags
}

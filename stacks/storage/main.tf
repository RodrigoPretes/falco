# Stack (root module) do tipo "storage". Variáveis = chaves de .parameters do JSON.

terraform {
  required_version = ">= 1.10"

  backend "azurerm" {}

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  resource_provider_registrations = "none"
  # Sem acesso público ao storage: o provider não pode depender do plano de dados (runner fora da VNet).
  # Tudo que o módulo cria (account, containers, filas) passa pelo ARM.
  storage_use_azuread = true
  features {
    storage {
      data_plane_available = false
    }
  }
}

variable "solution" {
  type = string
}

variable "environment" {
  type = string
}

variable "name" {
  type = string
}

variable "location" {
  type    = string
  default = "brazilsouth"
}

variable "superintendencia" {
  type = string
}

variable "private_endpoint_subnet" {
  description = "Chave de uma subnet privateendpoint do catálogo (config/networks.json)."
  type        = string
  default     = null

  validation {
    condition     = var.private_endpoint_subnet != null
    error_message = "storage exige private_endpoint_subnet (sem acesso público, só private endpoint)."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}

# Catálogo de rede do Falco (mesma tag): o JSON da superintendência traz só a chave da subnet.
locals {
  network = jsondecode(file("${path.module}/../../config/networks.json")).environments[var.environment]
  private_endpoint = var.private_endpoint_subnet == null ? null : {
    subnet_id = local.network.subnets[var.private_endpoint_subnet].id
    zone_ids  = local.network.private_dns_zones
  }
}

variable "account_replication_type" {
  type    = string
  default = "LRS"
}

variable "access_tier" {
  type    = string
  default = "Hot"
}

variable "containers" {
  type    = list(string)
  default = []
}

variable "queues" {
  type    = list(string)
  default = []
}

variable "versioning_enabled" {
  type    = bool
  default = true
}

variable "delete_retention_days" {
  type    = number
  default = 7
}

module "storage" {
  source                   = "../../modules/storage"
  name                     = var.name
  resource_group_name      = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution                 = var.solution
  environment              = var.environment
  superintendencia         = var.superintendencia
  location                 = var.location
  private_endpoint         = local.private_endpoint
  tags                     = var.tags
  account_replication_type = var.account_replication_type
  access_tier              = var.access_tier
  containers               = var.containers
  queues                   = var.queues
  versioning_enabled       = var.versioning_enabled
  delete_retention_days    = var.delete_retention_days
}

output "id" {
  value = module.storage.id
}

output "primary_blob_endpoint" {
  value = module.storage.primary_blob_endpoint
}

output "containers" {
  value = module.storage.containers
}

output "queues" {
  value = module.storage.queues
}

output "private_endpoints" {
  value = module.storage.private_endpoints
}

# Stack (root module) do tipo "keyvault".
# Depende da solution existir (rg-<superintendencia>-<solution>-<environment>). O falco-run.sh processa
# "solution" antes dos demais tipos, então um mesmo PR pode criar os dois.

terraform {
  required_version = ">= 1.10"

  backend "azurerm" {}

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

provider "azurerm" {
  # As identidades da pipeline não registram resource providers (não têm permissão na subscription):
  # o bootstrap-platform.sh registra os que o Falco usa.
  resource_provider_registrations = "none"

  features {
    key_vault {
      # Não apagar definitivamente nem tentar recuperar cofres automaticamente.
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = false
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

variable "sku_name" {
  type    = string
  default = "standard"
}

variable "public_network_access_enabled" {
  type    = bool
  default = true
}

variable "secrets" {
  type      = map(string)
  default   = {}
  sensitive = true
}

variable "secret_readers" {
  type    = list(string)
  default = []
}

variable "tags" {
  type    = map(string)
  default = {}
}

module "keyvault" {
  source                        = "../../modules/keyvault"
  name                          = var.name
  resource_group_name           = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution                      = var.solution
  environment                   = var.environment
  superintendencia              = var.superintendencia
  location                      = var.location
  sku_name                      = var.sku_name
  public_network_access_enabled = var.public_network_access_enabled
  secrets                       = var.secrets
  secret_readers                = var.secret_readers
  tags                          = var.tags
}

output "key_vault_uri" {
  value = module.keyvault.key_vault_uri
}

output "secret_names" {
  value = module.keyvault.secret_names
}

# Stack (root module) do tipo "managedidentity". Variáveis = chaves de .parameters do JSON.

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
  # O bootstrap-platform.sh registra os resource providers (as identidades da pipeline não podem).
  resource_provider_registrations = "none"
  features {}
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

variable "tags" {
  type    = map(string)
  default = {}
}

module "managedidentity" {
  source              = "../../modules/managedidentity"
  name                = var.name
  resource_group_name = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution            = var.solution
  environment         = var.environment
  superintendencia    = var.superintendencia
  location            = var.location
  tags                = var.tags
}

output "id" {
  value = module.managedidentity.id
}

output "principal_id" {
  value = module.managedidentity.principal_id
}

output "client_id" {
  value = module.managedidentity.client_id
}

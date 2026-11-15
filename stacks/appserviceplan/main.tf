# Stack (root module) do tipo "appserviceplan". Variáveis = chaves de .parameters do JSON.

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

variable "sku_name" {
  type    = string
  default = "B1"
}

variable "worker_count" {
  type    = number
  default = 1
}

module "appserviceplan" {
  source              = "../../modules/appserviceplan"
  name                = var.name
  resource_group_name = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution            = var.solution
  environment         = var.environment
  superintendencia    = var.superintendencia
  location            = var.location
  tags                = var.tags
  sku_name            = var.sku_name
  worker_count        = var.worker_count
}

output "id" {
  value = module.appserviceplan.id
}

# Stack (root module) do tipo "nsg". Variáveis = chaves de .parameters do JSON.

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

variable "rules" {
  type = list(object({
    name                         = string
    priority                     = number
    direction                    = string
    access                       = string
    protocol                     = string
    destination_port_ranges      = list(string)
    source_address_prefixes      = optional(list(string), ["VirtualNetwork"])
    destination_address_prefixes = optional(list(string), ["VirtualNetwork"])
    description                  = optional(string)
  }))
  default = []
}

variable "tags" {
  type    = map(string)
  default = {}
}

module "nsg" {
  source              = "../../modules/nsg"
  name                = var.name
  resource_group_name = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution            = var.solution
  environment         = var.environment
  superintendencia    = var.superintendencia
  location            = var.location
  rules               = var.rules
  tags                = var.tags
}

output "id" {
  value = module.nsg.id
}

output "rule_names" {
  value = module.nsg.rule_names
}

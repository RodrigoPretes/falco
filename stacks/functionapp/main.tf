# Stack (root module) do tipo "functionapp". Variáveis = chaves de .parameters do JSON.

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

variable "app_service_plan" {
  type = string
}

variable "subnet" {
  description = "Chave de uma subnet appservice do catálogo (config/networks.json)."
  type        = string
}

variable "runtime" {
  type = string
}

variable "runtime_version" {
  type    = string
  default = null
}

variable "managed_identity" {
  type    = string
  default = null
}

variable "app_settings" {
  type    = map(string)
  default = {}
}

variable "health_check_path" {
  type    = string
  default = null
}

variable "always_on" {
  type    = bool
  default = true
}

# Catálogo de rede do Falco (mesma tag): o JSON da superintendência traz só a chave da subnet.
locals {
  subnet = jsondecode(file("${path.module}/../../config/networks.json")).environments[var.environment].subnets[var.subnet]
}

variable "storage_account_name" {
  type = string
}

module "functionapp" {
  source               = "../../modules/functionapp"
  name                 = var.name
  resource_group_name  = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution             = var.solution
  environment          = var.environment
  superintendencia     = var.superintendencia
  location             = var.location
  tags                 = var.tags
  app_service_plan     = var.app_service_plan
  subnet_id            = local.subnet.id
  runtime              = var.runtime
  runtime_version      = var.runtime_version
  managed_identity     = var.managed_identity
  app_settings         = var.app_settings
  health_check_path    = var.health_check_path
  always_on            = var.always_on
  storage_account_name = var.storage_account_name
}

output "id" {
  value = module.functionapp.id
}

output "default_hostname" {
  value = module.functionapp.default_hostname
}

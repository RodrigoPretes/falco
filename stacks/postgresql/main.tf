# Stack (root module) do tipo "postgresql". Variáveis = chaves de .parameters do JSON.

terraform {
  required_version = ">= 1.11" # write-only/ephemeral (senha fora do state) exige 1.11+

  backend "azurerm" {}

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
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

variable "subnet" {
  description = "Chave de uma subnet do catálogo (config/networks.json)."
  type        = string
}

variable "password_keyvault" {
  type = string
}

variable "server_version" {
  type = string
}

variable "sku_name" {
  type = string
}

variable "storage_mb" {
  type    = number
  default = 32768
}

variable "backup_retention_days" {
  type    = number
  default = 7
}

variable "high_availability" {
  type    = bool
  default = false
}

variable "databases" {
  type    = list(string)
  default = []
}

variable "administrator_login" {
  type    = string
  default = "falcoadmin"
}

variable "password_version" {
  type    = number
  default = 1
}

# Catálogo de rede do Falco (mesma tag): o JSON da superintendência traz só a chave da subnet.
locals {
  network = jsondecode(file("${path.module}/../../config/networks.json")).environments[var.environment]
}

module "postgresql" {
  source                = "../../modules/postgresql"
  name                  = var.name
  resource_group_name   = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution              = var.solution
  environment           = var.environment
  superintendencia      = var.superintendencia
  location              = var.location
  tags                  = var.tags
  subnet_id             = local.network.subnets[var.subnet].id
  private_dns_zone_id   = local.network.private_dns_zones["privatelink.postgres.database.azure.com"]
  password_keyvault     = var.password_keyvault
  server_version        = var.server_version
  sku_name              = var.sku_name
  storage_mb            = var.storage_mb
  backup_retention_days = var.backup_retention_days
  high_availability     = var.high_availability
  databases             = var.databases
  administrator_login   = var.administrator_login
  password_version      = var.password_version
}

output "id" {
  value = module.postgresql.id
}

output "fqdn" {
  value = module.postgresql.fqdn
}

output "administrator_login" {
  value = module.postgresql.administrator_login
}

output "password_secret_id" {
  value = module.postgresql.password_secret_id
}

output "databases" {
  value = module.postgresql.databases
}

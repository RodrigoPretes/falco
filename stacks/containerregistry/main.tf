# Stack (root module) do tipo "containerregistry". Variáveis = chaves de .parameters do JSON.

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

variable "private_endpoint_subnet" {
  description = "Chave de uma subnet privateendpoint do catálogo (config/networks.json)."
  type        = string
  default     = null

  validation {
    condition     = (var.sku == "Premium") == (var.private_endpoint_subnet != null)
    error_message = "private_endpoint_subnet é obrigatório no Premium e não existe no Basic/Standard."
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

variable "sku" {
  type    = string
  default = "Standard"
}

variable "retention_days" {
  type    = number
  default = 7
}

module "containerregistry" {
  source              = "../../modules/containerregistry"
  name                = var.name
  resource_group_name = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution            = var.solution
  environment         = var.environment
  superintendencia    = var.superintendencia
  location            = var.location
  private_endpoint    = local.private_endpoint
  tags                = var.tags
  sku                 = var.sku
  retention_days      = var.retention_days
}

output "id" {
  value = module.containerregistry.id
}

output "login_server" {
  value = module.containerregistry.login_server
}

output "private_endpoints" {
  value = module.containerregistry.private_endpoints
}

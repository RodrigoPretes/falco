# Stack (root module) do tipo "roleassignment". Variáveis = chaves de .parameters do JSON.
# Roda por último (x-falco-order 90): o recurso alvo pode ser criado no mesmo PR; a managed identity, não
# (o plan lê o principal ID dela).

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

# Sem efeito no Azure (role assignment não tem região): sempre brazilsouth, como o RG.
variable "location" {
  type    = string
  default = "brazilsouth"
}

variable "superintendencia" {
  type = string
}

variable "target_type" {
  type    = string
  default = "resourcegroup"
}

variable "target_name" {
  type    = string
  default = null
}

variable "role" {
  type = string
}

variable "principal_type" {
  type    = string
  default = "managedidentity"
}

variable "managed_identity" {
  type    = string
  default = null
}

variable "principal_id" {
  type    = string
  default = null
}

variable "description" {
  type    = string
  default = null
}

variable "tags" {
  type    = map(string)
  default = {}
}

module "roleassignment" {
  source              = "../../modules/roleassignment"
  resource_group_name = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  allowed_roles       = jsondecode(file("${path.module}/../../config/roles.json")).roles
  role                = var.role
  target_type         = var.target_type
  target_name         = var.target_name
  principal_type      = var.principal_type
  managed_identity    = var.managed_identity
  principal_id        = var.principal_id
  description         = coalesce(var.description, "falco: ${var.superintendencia}/${var.solution}/${var.environment}/roleassignment/${var.name}")
}

output "id" {
  value = module.roleassignment.id
}

output "scope" {
  value = module.roleassignment.scope
}

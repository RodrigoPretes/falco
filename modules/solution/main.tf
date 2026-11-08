# Módulo "solution": cria o resource group que representa uma solution da squad.
# Convenção de nome: rg-<solution>-<environment>

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

locals {
  name = "rg-${var.solution}-${var.environment}"
  tags = merge(var.tags, {
    solution    = var.solution
    environment = var.environment
    squad       = var.squad
    managed_by  = "falco"
  })
}

resource "azurerm_resource_group" "this" {
  name     = local.name
  location = var.location
  tags     = local.tags
}

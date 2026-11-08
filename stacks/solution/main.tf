# Stack (root module) do tipo "solution".
# Os valores chegam do JSON da squad (.parameters) via -var-file gerado pelo scripts/falco-run.sh.
# Backend parcial: a pipeline passa storage/container/key no `terraform init`.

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
  features {}
  # Autenticação via OIDC (workload identity federation) usando ARM_* exportadas pela pipeline.
}

variable "solution" {
  type = string
}

variable "environment" {
  type = string
}

variable "location" {
  type    = string
  default = "brazilsouth"
}

variable "squad" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

module "solution" {
  source      = "../../modules/solution"
  solution    = var.solution
  environment = var.environment
  location    = var.location
  squad       = var.squad
  tags        = var.tags
}

output "resource_group_name" {
  value = module.solution.resource_group_name
}

# Stack (root module) do tipo "solution".
# Os valores chegam do JSON da superintendência (.parameters) via -var-file gerado pelo scripts/falco-run.sh.
# Backend parcial: a pipeline passa storage/container/key no `terraform init`.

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

  features {}
  # Autenticação via OIDC (workload identity federation) usando ARM_* exportadas pela pipeline.
  # Apply deste stack roda com a identidade de plataforma; plan, com a da superintendência (Reader).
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

variable "superintendencia" {
  type = string
}

# Não vem do JSON: a pipeline injeta (config/superintendencias/<sup>.json).
variable "superintendencia_principal_id" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

# Allowlist de roles (config/roles.json do Falco, na mesma tag): vira a condição ABAC do RBAC Administrator.
locals {
  allowed_role_ids = [for r in jsondecode(file("${path.module}/../../config/roles.json")).roles : r.id]
}

module "solution" {
  source      = "../../modules/solution"
  solution    = var.solution
  environment = var.environment
  location    = var.location
  tags        = var.tags

  superintendencia              = var.superintendencia
  superintendencia_principal_id = var.superintendencia_principal_id
  allowed_role_ids              = local.allowed_role_ids
}

output "resource_group_name" {
  value = module.solution.resource_group_name
}

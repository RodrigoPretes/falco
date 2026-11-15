# Módulo "roleassignment": atribui UMA role da allowlist (config/roles.json) no RG da solution ou num recurso dele.
#
# Segurança em camadas:
#   1. schema + falco-run.sh validate: role na lista, escopo permitido para a role, recurso alvo declarado no repo;
#   2. precondition aqui (mesma regra, caso o JSON passe por fora da validação);
#   3. condição ABAC do RBAC Administrator no RG (modules/solution): o Azure recusa role fora da lista.
# Escopo nunca sai do RG da solution: o ID é montado por convenção (rg-<sup>-<solution>-<env>).

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

data "azurerm_client_config" "current" {}

locals {
  rg_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/${var.resource_group_name}"

  # Tipo do Falco -> provider/tipo do Azure. Tipo novo que puder ser escopo de role entra aqui e no enum
  # target_type do schema (e nos targets do config/roles.json).
  providers = {
    keyvault          = "Microsoft.KeyVault/vaults"
    managedidentity   = "Microsoft.ManagedIdentity/userAssignedIdentities"
    nsg               = "Microsoft.Network/networkSecurityGroups"
    storage           = "Microsoft.Storage/storageAccounts"
    servicebus        = "Microsoft.ServiceBus/namespaces"
    containerregistry = "Microsoft.ContainerRegistry/registries"
    appserviceplan    = "Microsoft.Web/serverFarms"
    webapp            = "Microsoft.Web/sites"
    functionapp       = "Microsoft.Web/sites"
    postgresql        = "Microsoft.DBforPostgreSQL/flexibleServers"
    mysql             = "Microsoft.DBforMySQL/flexibleServers"
    vm                = "Microsoft.Compute/virtualMachines"
  }

  scope = var.target_type == "resourcegroup" ? local.rg_id : "${local.rg_id}/providers/${lookup(local.providers, var.target_type, "desconhecido")}/${coalesce(var.target_name, "-")}"

  role         = [for r in var.allowed_roles : r if r.name == var.role]
  role_allowed = length(local.role) == 1 && contains(try(local.role[0].targets, []), var.target_type)
}

# Principal ID da managed identity da solution: lida no plan, então a identidade precisa já existir
# (validação do falco-run.sh recusa identidade criada no mesmo PR).
data "azurerm_user_assigned_identity" "principal" {
  count               = var.principal_type == "managedidentity" ? 1 : 0
  name                = var.managed_identity
  resource_group_name = var.resource_group_name
}

resource "azurerm_role_assignment" "this" {
  scope              = local.scope
  role_definition_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/providers/Microsoft.Authorization/roleDefinitions/${try(local.role[0].id, "role-fora-da-allowlist")}"
  principal_id       = var.principal_type == "managedidentity" ? data.azurerm_user_assigned_identity.principal[0].principal_id : var.principal_id
  principal_type     = var.principal_type == "managedidentity" ? "ServicePrincipal" : null
  description        = var.description

  # Identidade recém-criada pode ainda não ter replicado no Entra ID.
  skip_service_principal_aad_check = var.principal_type == "managedidentity"

  lifecycle {
    precondition {
      condition     = local.role_allowed
      error_message = "Role '${var.role}' fora de config/roles.json ou não permitida em '${var.target_type}'."
    }
    precondition {
      condition     = var.target_type == "resourcegroup" || (var.target_name != null && contains(keys(local.providers), var.target_type))
      error_message = "target_type '${var.target_type}' exige target_name de um recurso desta solution."
    }
  }
}

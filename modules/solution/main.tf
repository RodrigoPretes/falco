# Módulo "solution": cria o resource group de uma solution (projeto) da superintendência e dá à identidade
# da pipeline da superintendência permissão SÓ nesse resource group.
# Convenção de nome: rg-<superintendencia>-<solution>-<environment>
#
# Isolamento: as identidades das superintendências não têm escrita na subscription. Quem aplica este stack é a
# identidade de plataforma (id-falco-platform-<env>), que só pode criar resource groups e atribuir as duas roles
# abaixo às identidades das superintendências (ver scripts/bootstrap/bootstrap-platform.sh).

terraform {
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

locals {
  name = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  tags = merge(var.tags, {
    solution         = var.solution
    environment      = var.environment
    superintendencia = var.superintendencia
    managed_by       = "falco"
  })

  # Roles que a identidade da superintendência pode atribuir dentro do RG: allowlist do config/roles.json
  # (keyvault, roleassignment). Ordenadas para a condição não mudar à toa.
  allowed_roles = join(", ", sort(distinct(var.allowed_role_ids)))
  rbac_admin_condition = join("", [
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR ",
    "(@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.allowed_roles}})) AND ",
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR ",
    "(@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.allowed_roles}}))",
  ])
}

resource "azurerm_resource_group" "this" {
  name     = local.name
  location = var.location
  tags     = local.tags
}

# A identidade da superintendência cria os recursos dentro do RG...
resource "azurerm_role_assignment" "contributor" {
  scope                = azurerm_resource_group.this.id
  role_definition_name = "Contributor"
  principal_id         = var.superintendencia_principal_id
  principal_type       = "ServicePrincipal"
}

# ...e só pode dar as roles da allowlist (config/roles.json): Key Vault (pipeline e secret_readers) e roleassignment.
resource "azurerm_role_assignment" "rbac_admin" {
  scope                = azurerm_resource_group.this.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = var.superintendencia_principal_id
  principal_type       = "ServicePrincipal"
  condition_version    = "2.0"
  condition            = local.rbac_admin_condition
}

# Propagação do RBAC: o próximo stack do mesmo apply (ex.: keyvault) já usa essas permissões.
resource "time_sleep" "rbac_propagation" {
  depends_on      = [azurerm_role_assignment.contributor, azurerm_role_assignment.rbac_admin]
  create_duration = "60s"
}

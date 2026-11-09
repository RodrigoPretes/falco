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

  # Roles built-in que a identidade da superintendência pode atribuir dentro do RG (usadas pelo módulo keyvault).
  role_kv_secrets_officer = "b86a8fe4-44ce-4948-aee5-eccb2c155cd7"
  role_kv_secrets_user    = "4633458b-17de-408a-b874-0445c86b69e6"
  rbac_admin_condition = join("", [
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR ",
    "(@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.role_kv_secrets_officer}, ${local.role_kv_secrets_user}})) AND ",
    "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR ",
    "(@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.role_kv_secrets_officer}, ${local.role_kv_secrets_user}}))",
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

# ...e só pode dar as roles de segredo do Key Vault (o próprio pipeline e os secret_readers).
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

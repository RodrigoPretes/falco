# Módulo "nsg": Network Security Group no RG da solution, com as regras do JSON.
# É associado à NIC das VMs (módulo vm), nunca às subnets do catálogo (que são compartilhadas).

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

locals {
  tags = merge(var.tags, {
    solution         = var.solution
    environment      = var.environment
    superintendencia = var.superintendencia
    managed_by       = "falco"
  })
}

resource "azurerm_network_security_group" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = local.tags
}

# Regras como recursos separados: mudar uma regra não recria o NSG nem as outras.
resource "azurerm_network_security_rule" "this" {
  for_each = { for r in var.rules : r.name => r }

  name                         = each.value.name
  priority                     = each.value.priority
  direction                    = each.value.direction
  access                       = each.value.access
  protocol                     = each.value.protocol
  description                  = each.value.description
  source_port_range            = "*"
  source_address_prefixes      = each.value.source_address_prefixes
  destination_port_ranges      = each.value.destination_port_ranges
  destination_address_prefixes = each.value.destination_address_prefixes
  resource_group_name          = var.resource_group_name
  network_security_group_name  = azurerm_network_security_group.this.name
}

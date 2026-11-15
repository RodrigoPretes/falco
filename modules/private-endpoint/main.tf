# Módulo auxiliar (não é tipo: não há stacks/private-endpoint). Cria UM private endpoint para um recurso da
# solution, numa subnet "privateendpoint" do catálogo (config/networks.json), com o DNS zone group na zona
# privatelink do catálogo. O registro A é gravado pelo Azure (a identidade só tem join na zona: ver
# "Falco Network Joiner" no bootstrap-platform.sh).
#
# O alvo é sempre o recurso criado pelo próprio módulo do tipo (ID vindo do Terraform, nunca do JSON).

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

resource "azurerm_private_endpoint" "this" {
  name                          = "pe-${var.target_name}-${var.subresource}"
  custom_network_interface_name = "nic-pe-${var.target_name}-${var.subresource}"
  location                      = var.location
  resource_group_name           = var.resource_group_name
  subnet_id                     = var.subnet_id
  tags                          = var.tags

  private_service_connection {
    name                           = "psc-${var.target_name}-${var.subresource}"
    private_connection_resource_id = var.target_id
    subresource_names              = [var.subresource]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [var.private_dns_zone_id]
  }
}

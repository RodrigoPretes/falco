output "id" {
  value = azurerm_linux_virtual_machine.this.id
}

output "private_ip" {
  value = azurerm_network_interface.this.private_ip_address
}

output "system_identity_principal_id" {
  description = "Principal da identidade de sistema (só com entra_login)."
  value       = try(azurerm_linux_virtual_machine.this.identity[0].principal_id, null)
}

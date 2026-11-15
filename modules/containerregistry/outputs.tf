output "id" {
  value = azurerm_container_registry.this.id
}

output "login_server" {
  value = azurerm_container_registry.this.login_server
}

output "private_endpoints" {
  description = "Sub-recurso do Private Link => IP privado."
  value       = { for pe in module.private_endpoint : "registry" => pe.private_ip }
}

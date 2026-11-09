output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "resource_group_id" {
  value = azurerm_resource_group.this.id
}

output "ready" {
  description = "Só fica pronto depois da propagação do RBAC."
  value       = time_sleep.rbac_propagation.id
}

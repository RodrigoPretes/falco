output "id" {
  value = azurerm_storage_account.this.id
}

output "primary_blob_endpoint" {
  value = azurerm_storage_account.this.primary_blob_endpoint
}

output "primary_queue_endpoint" {
  value = azurerm_storage_account.this.primary_queue_endpoint
}

output "containers" {
  value = keys(azurerm_storage_container.this)
}

output "queues" {
  value = keys(azurerm_storage_queue.this)
}

output "private_endpoints" {
  description = "Sub-recurso do Private Link => IP privado."
  value       = { for k, pe in module.private_endpoint : k => pe.private_ip }
}

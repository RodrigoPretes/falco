output "id" {
  value = azurerm_servicebus_namespace.this.id
}

output "endpoint" {
  value = azurerm_servicebus_namespace.this.endpoint
}

output "queues" {
  value = keys(azurerm_servicebus_queue.this)
}

output "topics" {
  value = keys(azurerm_servicebus_topic.this)
}

output "private_endpoints" {
  description = "Sub-recurso do Private Link => IP privado."
  value       = { for pe in module.private_endpoint : "namespace" => pe.private_ip }
}

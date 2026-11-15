output "id" {
  value = azurerm_linux_web_app.this.id
}

output "default_hostname" {
  value = azurerm_linux_web_app.this.default_hostname
}

output "fqdn" {
  description = "Nome DNS planejado (<hostname_prefix>.<domain>); DNS e certificado numa etapa futura."
  value       = local.fqdn
}

output "outbound_ip_addresses" {
  value = azurerm_linux_web_app.this.outbound_ip_address_list
}

output "id" {
  value = azurerm_network_security_group.this.id
}

output "rule_names" {
  value = keys(azurerm_network_security_rule.this)
}

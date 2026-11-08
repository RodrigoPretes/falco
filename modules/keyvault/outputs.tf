output "key_vault_id" {
  value = azurerm_key_vault.this.id
}

output "key_vault_uri" {
  value = azurerm_key_vault.this.vault_uri
}

output "secret_names" {
  value = keys(azurerm_key_vault_secret.this)
}

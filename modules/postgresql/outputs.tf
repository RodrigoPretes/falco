output "id" {
  value = azurerm_postgresql_flexible_server.this.id
}

output "fqdn" {
  description = "Nome privado do servidor (resolve só dentro da VNet)."
  value       = azurerm_postgresql_flexible_server.this.fqdn
}

output "administrator_login" {
  value = var.administrator_login
}

output "password_secret_id" {
  description = "Segredo do Key Vault com a senha do admin (versionless)."
  value       = azurerm_key_vault_secret.admin_password.versionless_id
}

output "databases" {
  value = keys(azurerm_postgresql_flexible_server_database.this)
}

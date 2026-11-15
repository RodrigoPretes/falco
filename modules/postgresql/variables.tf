variable "name" {
  type = string
}

variable "resource_group_name" {
  description = "Resource group da solution (rg-<superintendencia>-<solution>-<environment>)."
  type        = string
}

variable "solution" {
  type = string
}

variable "environment" {
  type = string
}

variable "superintendencia" {
  type = string
}

variable "location" {
  type    = string
  default = "brazilsouth"
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "subnet_id" {
  description = "Subnet delegada ao PostgreSQL Flexible Server (catálogo)."
  type        = string
}

variable "private_dns_zone_id" {
  description = "Zona privatelink.postgres.database.azure.com do catálogo (linkada à VNet)."
  type        = string
}

variable "password_keyvault" {
  description = "Key Vault da solution onde a senha do admin é gravada."
  type        = string
}

variable "server_version" {
  description = "Versão do PostgreSQL (parameters.server_version)."
  type        = string
}

variable "sku_name" {
  type = string
}

variable "storage_mb" {
  type    = number
  default = 32768
}

variable "backup_retention_days" {
  type    = number
  default = 7
}

variable "high_availability" {
  type    = bool
  default = false
}

variable "databases" {
  type    = list(string)
  default = []
}

variable "administrator_login" {
  type    = string
  default = "falcoadmin"
}

variable "password_version" {
  description = "Incrementar gera e grava uma senha nova (servidor e Key Vault)."
  type        = number
  default     = 1
}

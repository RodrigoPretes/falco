variable "name" {
  description = "Nome do Key Vault (3-24 caracteres, único globalmente)."
  type        = string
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

variable "sku_name" {
  type    = string
  default = "standard"
}

variable "public_network_access_enabled" {
  description = "Com agente Microsoft-hosted o cofre precisa de acesso público para a pipeline gravar segredos. Para fechar, use agente self-hosted na VNet + private endpoint."
  type        = bool
  default     = true
}

variable "secrets" {
  description = "Mapa NOME => VALOR. Nomes só com letras, números e hífen (regra do Key Vault)."
  type        = map(string)
  default     = {}
  sensitive   = true
}

variable "secret_readers" {
  description = "Object IDs (managed identities/apps) que recebem Key Vault Secrets User."
  type        = list(string)
  default     = []
}

variable "tags" {
  type    = map(string)
  default = {}
}

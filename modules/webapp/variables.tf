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

variable "app_service_plan" {
  description = "Nome do App Service Plan (mesmo RG e região)."
  type        = string
}

variable "subnet_id" {
  description = "Subnet de integração (catálogo, delegada a Microsoft.Web/serverFarms)."
  type        = string
}

variable "runtime" {
  type = string
}

variable "runtime_version" {
  type    = string
  default = null
}

variable "managed_identity" {
  description = "Nome da managed identity da solution (opcional)."
  type        = string
  default     = null
}

variable "app_settings" {
  type    = map(string)
  default = {}
}

variable "health_check_path" {
  type    = string
  default = null
}

variable "always_on" {
  type    = bool
  default = true
}

variable "hostname_prefix" {
  description = "Primeiro rótulo do nome DNS (ex.: pix-api)."
  type        = string
}

variable "domain" {
  description = "Domínio wildcard do ambiente (config/domains.json)."
  type        = string
}

variable "docker_image" {
  description = "registry/repositorio:tag (runtime docker)."
  type        = string
  default     = null
}

variable "resource_group_name" {
  description = "Resource group da solution: o escopo nunca sai dele."
  type        = string
}

variable "role" {
  description = "Nome da role (config/roles.json)."
  type        = string
}

variable "allowed_roles" {
  description = "Allowlist (config/roles.json .roles)."
  type = list(object({
    name    = string
    id      = string
    targets = list(string)
  }))
}

variable "target_type" {
  description = "resourcegroup ou o tipo do Falco do recurso alvo."
  type        = string
}

variable "target_name" {
  description = "Nome do recurso alvo (quando target_type != resourcegroup)."
  type        = string
  default     = null
}

variable "principal_type" {
  type = string
  validation {
    condition     = contains(["managedidentity", "object_id"], var.principal_type)
    error_message = "principal_type deve ser managedidentity ou object_id."
  }
}

variable "managed_identity" {
  type    = string
  default = null
}

variable "principal_id" {
  type    = string
  default = null
}

variable "description" {
  type    = string
  default = null
}

variable "solution" {
  description = "Nome da solution/projeto (vira o resource group rg-<superintendencia>-<solution>-<environment>)."
  type        = string
}

variable "environment" {
  description = "Ambiente: hml ou prd."
  type        = string
  validation {
    condition     = contains(["hml", "prd"], var.environment)
    error_message = "environment deve ser hml ou prd."
  }
}

variable "location" {
  description = "Região do Azure."
  type        = string
  default     = "brazilsouth"
}

variable "superintendencia" {
  description = "Superintendência dona do recurso (injetada pela pipeline via TF_VAR_superintendencia)."
  type        = string
}

variable "superintendencia_principal_id" {
  description = "Object ID da identidade da pipeline da superintendência no ambiente (TF_VAR_superintendencia_principal_id)."
  type        = string
}

variable "tags" {
  description = "Tags extras."
  type        = map(string)
  default     = {}
}

variable "allowed_role_ids" {
  description = "GUIDs das roles que a identidade da superintendência pode atribuir no RG (config/roles.json)."
  type        = list(string)
  validation {
    condition     = length(var.allowed_role_ids) > 0 && alltrue([for id in var.allowed_role_ids : can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", id))])
    error_message = "allowed_role_ids precisa de GUIDs válidos."
  }
}

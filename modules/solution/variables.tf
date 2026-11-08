variable "solution" {
  description = "Nome da solution (vira o resource group rg-<solution>-<environment>)."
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

variable "squad" {
  description = "Squad dona do recurso (injetada pela pipeline via TF_VAR_squad)."
  type        = string
}

variable "tags" {
  description = "Tags extras."
  type        = map(string)
  default     = {}
}

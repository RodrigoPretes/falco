variable "name" {
  description = "Nome da managed identity."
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

variable "tags" {
  type    = map(string)
  default = {}
}

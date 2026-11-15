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

variable "sku_name" {
  type    = string
  default = "B1"
}

variable "worker_count" {
  type    = number
  default = 1
}

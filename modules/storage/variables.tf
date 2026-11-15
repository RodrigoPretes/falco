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

variable "private_endpoint" {
  description = "Subnet e zonas privatelink do catálogo (resolvidas pelo stack a partir de config/networks.json). null = sem private endpoint."
  type = object({
    subnet_id = string
    zone_ids  = map(string)
  })
  default = null
}

variable "account_replication_type" {
  type    = string
  default = "LRS"
}

variable "access_tier" {
  type    = string
  default = "Hot"
}

variable "containers" {
  type    = list(string)
  default = []
}

variable "queues" {
  type    = list(string)
  default = []
}

variable "versioning_enabled" {
  type    = bool
  default = true
}

variable "delete_retention_days" {
  type    = number
  default = 7
}

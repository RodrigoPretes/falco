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

variable "sku" {
  type    = string
  default = "Standard"
  validation {
    condition     = contains(["Standard", "Premium"], var.sku)
    error_message = "sku deve ser Standard ou Premium."
  }
}

variable "capacity" {
  type    = number
  default = 1
}

variable "queues" {
  type    = list(string)
  default = []
}

variable "topics" {
  type    = list(string)
  default = []
}

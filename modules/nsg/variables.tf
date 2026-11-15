variable "name" {
  description = "Nome do NSG."
  type        = string
}

variable "resource_group_name" {
  type = string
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

variable "rules" {
  description = "Regras de segurança (schemas/nsg.schema.json)."
  type = list(object({
    name                         = string
    priority                     = number
    direction                    = string
    access                       = string
    protocol                     = string
    destination_port_ranges      = list(string)
    source_address_prefixes      = optional(list(string), ["VirtualNetwork"])
    destination_address_prefixes = optional(list(string), ["VirtualNetwork"])
    description                  = optional(string)
  }))
  default = []

  validation {
    condition     = length(var.rules) == length(distinct([for r in var.rules : r.name]))
    error_message = "Nome de regra repetido."
  }
  validation {
    condition     = length(var.rules) == length(distinct([for r in var.rules : "${r.direction}-${r.priority}"]))
    error_message = "Prioridade repetida na mesma direção (Inbound/Outbound)."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}

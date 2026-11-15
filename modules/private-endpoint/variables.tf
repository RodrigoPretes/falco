variable "target_id" {
  description = "ID do recurso (criado pelo módulo do tipo)."
  type        = string
}

variable "target_name" {
  description = "Nome do recurso (compõe pe-<nome>-<subrecurso>)."
  type        = string
}

variable "subresource" {
  description = "Sub-recurso do Private Link (blob, queue, namespace, registry...)."
  type        = string
}

variable "subnet_id" {
  description = "Subnet de propósito privateendpoint do catálogo."
  type        = string
}

variable "private_dns_zone_id" {
  description = "Zona privatelink do catálogo para o sub-recurso."
  type        = string
}

variable "location" {
  description = "Região da VNet da subnet (a validação garante que é a do recurso)."
  type        = string
}

variable "resource_group_name" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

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

variable "subnet_id" {
  description = "Subnet de propósito vm do catálogo."
  type        = string
}

variable "size" {
  type    = string
  default = "Standard_B2s"
}

variable "image" {
  type    = string
  default = "ubuntu-24.04"
  validation {
    condition     = contains(["ubuntu-24.04", "ubuntu-22.04", "debian-12", "rhel-9"], var.image)
    error_message = "Imagem fora da lista aprovada."
  }
}

variable "admin_username" {
  type    = string
  default = "falcoadmin"
}

variable "admin_ssh_public_key" {
  description = "Chave PÚBLICA SSH do admin."
  type        = string
}

variable "nsg" {
  description = "Nome do NSG da solution (aplicado na NIC)."
  type        = string
  default     = null
}

variable "managed_identity" {
  description = "Nome da managed identity da solution."
  type        = string
  default     = null
}

variable "entra_login" {
  type    = bool
  default = false
}

variable "os_disk_size_gb" {
  type    = number
  default = 64
}

variable "os_disk_type" {
  type    = string
  default = "StandardSSD_LRS"
}

variable "data_disks" {
  type = list(object({
    lun     = number
    size_gb = number
    type    = optional(string)
  }))
  default = []
  validation {
    condition     = length(var.data_disks) == length(distinct([for d in var.data_disks : d.lun]))
    error_message = "lun repetido nos data_disks."
  }
}

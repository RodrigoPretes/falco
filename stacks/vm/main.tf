# Stack (root module) do tipo "vm". Variáveis = chaves de .parameters do JSON.

terraform {
  required_version = ">= 1.10"

  backend "azurerm" {}

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  resource_provider_registrations = "none"
  features {}
}

variable "solution" {
  type = string
}

variable "environment" {
  type = string
}

variable "name" {
  type = string
}

variable "location" {
  type    = string
  default = "brazilsouth"
}

variable "superintendencia" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "subnet" {
  description = "Chave de uma subnet do catálogo (config/networks.json)."
  type        = string
}

variable "size" {
  type    = string
  default = "Standard_B2s"
}

variable "image" {
  type    = string
  default = "ubuntu-24.04"
}

variable "admin_username" {
  type    = string
  default = "falcoadmin"
}

variable "admin_ssh_public_key" {
  type = string
}

variable "nsg" {
  type    = string
  default = null
}

variable "managed_identity" {
  type    = string
  default = null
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
}

# Catálogo de rede do Falco (mesma tag): o JSON da superintendência traz só a chave da subnet.
locals {
  network = jsondecode(file("${path.module}/../../config/networks.json")).environments[var.environment]
}

module "vm" {
  source               = "../../modules/vm"
  name                 = var.name
  resource_group_name  = "rg-${var.superintendencia}-${var.solution}-${var.environment}"
  solution             = var.solution
  environment          = var.environment
  superintendencia     = var.superintendencia
  location             = var.location
  tags                 = var.tags
  subnet_id            = local.network.subnets[var.subnet].id
  size                 = var.size
  image                = var.image
  admin_username       = var.admin_username
  admin_ssh_public_key = var.admin_ssh_public_key
  nsg                  = var.nsg
  managed_identity     = var.managed_identity
  entra_login          = var.entra_login
  os_disk_size_gb      = var.os_disk_size_gb
  os_disk_type         = var.os_disk_type
  data_disks           = var.data_disks
}

output "id" {
  value = module.vm.id
}

output "private_ip" {
  value = module.vm.private_ip
}

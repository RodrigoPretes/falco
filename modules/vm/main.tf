# Módulo "vm": VM Linux sem IP público numa subnet do catálogo. Acesso só por chave SSH (senha desligada) ou login
# Entra ID (extensão AADSSHLoginForLinux), NSG da solution na placa de rede (nunca na subnet compartilhada),
# discos gerenciados e boot diagnostics gerenciado (sem storage account).
# NSG e managed identity são referenciados por convenção de nome (sem data source: mesmo PR pode criar tudo).

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

data "azurerm_client_config" "current" {}

locals {
  tags = merge(var.tags, {
    solution         = var.solution
    environment      = var.environment
    superintendencia = var.superintendencia
    managed_by       = "falco"
  })
  rg_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/resourceGroups/${var.resource_group_name}"

  # Imagens aprovadas (sempre a última versão publicada).
  images = {
    "ubuntu-24.04" = { publisher = "Canonical", offer = "ubuntu-24_04-lts", sku = "server" }
    "ubuntu-22.04" = { publisher = "Canonical", offer = "0001-com-ubuntu-server-jammy", sku = "22_04-lts-gen2" }
    "debian-12"    = { publisher = "Debian", offer = "debian-12", sku = "12-gen2" }
    "rhel-9"       = { publisher = "RedHat", offer = "RHEL", sku = "9-lvm-gen2" }
  }

  user_identity_id = var.managed_identity == null ? null : "${local.rg_id}/providers/Microsoft.ManagedIdentity/userAssignedIdentities/${var.managed_identity}"
  identity_type = join(", ", compact([
    var.entra_login ? "SystemAssigned" : "",
    local.user_identity_id == null ? "" : "UserAssigned",
  ]))
  data_disks = { for d in var.data_disks : tostring(d.lun) => d }
}

resource "azurerm_network_interface" "this" {
  name                = "nic-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = local.tags

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = var.subnet_id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_network_interface_security_group_association" "this" {
  count                     = var.nsg == null ? 0 : 1
  network_interface_id      = azurerm_network_interface.this.id
  network_security_group_id = "${local.rg_id}/providers/Microsoft.Network/networkSecurityGroups/${var.nsg}"
}

resource "azurerm_linux_virtual_machine" "this" {
  name                  = var.name
  computer_name         = var.name
  location              = var.location
  resource_group_name   = var.resource_group_name
  size                  = var.size
  network_interface_ids = [azurerm_network_interface.this.id]

  admin_username                  = var.admin_username
  disable_password_authentication = true
  admin_ssh_key {
    username   = var.admin_username
    public_key = var.admin_ssh_public_key
  }

  provision_vm_agent    = true
  patch_assessment_mode = "AutomaticByPlatform"

  os_disk {
    name                 = "osdisk-${var.name}"
    caching              = "ReadWrite"
    storage_account_type = var.os_disk_type
    disk_size_gb         = var.os_disk_size_gb
  }

  source_image_reference {
    publisher = local.images[var.image].publisher
    offer     = local.images[var.image].offer
    sku       = local.images[var.image].sku
    version   = "latest"
  }

  # Boot diagnostics gerenciado pelo Azure (sem storage account).
  boot_diagnostics {}

  dynamic "identity" {
    for_each = local.identity_type == "" ? [] : [1]
    content {
      type         = local.identity_type
      identity_ids = local.user_identity_id == null ? null : [local.user_identity_id]
    }
  }

  tags = local.tags

  lifecycle {
    # "latest" é resolvido na criação; atualizar a imagem depois não recria a VM.
    ignore_changes = [source_image_reference[0].version]
  }
}

# Login SSH com usuários do Entra ID (acesso dado por roleassignment: Virtual Machine User/Administrator Login).
resource "azurerm_virtual_machine_extension" "entra_login" {
  count                      = var.entra_login ? 1 : 0
  name                       = "AADSSHLoginForLinux"
  virtual_machine_id         = azurerm_linux_virtual_machine.this.id
  publisher                  = "Microsoft.Azure.ActiveDirectory"
  type                       = "AADSSHLoginForLinux"
  type_handler_version       = "1.0"
  auto_upgrade_minor_version = true
  tags                       = local.tags
}

resource "azurerm_managed_disk" "data" {
  for_each             = local.data_disks
  name                 = "datadisk-${var.name}-lun${each.key}"
  location             = var.location
  resource_group_name  = var.resource_group_name
  storage_account_type = coalesce(each.value.type, "StandardSSD_LRS")
  create_option        = "Empty"
  disk_size_gb         = each.value.size_gb
  tags                 = local.tags
}

resource "azurerm_virtual_machine_data_disk_attachment" "data" {
  for_each           = local.data_disks
  managed_disk_id    = azurerm_managed_disk.data[each.key].id
  virtual_machine_id = azurerm_linux_virtual_machine.this.id
  lun                = each.value.lun
  caching            = "ReadWrite"
}

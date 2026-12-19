# -----------------------------------------------------------------------------
# Network: one VNet, one subnet per purpose, one NSG per subnet.
#
# With Azure CNI Overlay, pods take their IPs from a private overlay range,
# so the node subnets only need room for nodes (plus surge nodes during
# upgrades). That keeps the VNet small and easy to peer later.
# -----------------------------------------------------------------------------

locals {
  public_web_ports = {
    allow-http-inbound = {
      priority = 100
      port     = "80"
    }
    allow-https-inbound = {
      priority = 110
      port     = "443"
    }
  }

  # Flatten "subnet x rule" into one map so each NSG rule is its own resource.
  public_web_rules = merge([
    for subnet_key, subnet in var.subnets : {
      for rule_name, rule in local.public_web_ports :
      "${subnet_key}/${rule_name}" => merge(rule, { subnet_key = subnet_key, name = rule_name })
    } if subnet.allow_public_web
  ]...)
}

resource "azurerm_virtual_network" "this" {
  name                = "vnet-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.resource_group_name
  address_space       = var.address_space
  tags                = var.tags
}

resource "azurerm_subnet" "this" {
  for_each = var.subnets

  name                              = "snet-${replace(each.key, "_", "-")}"
  resource_group_name               = var.resource_group_name
  virtual_network_name              = azurerm_virtual_network.this.name
  address_prefixes                  = [each.value.address_prefix]
  private_endpoint_network_policies = "Disabled"
}

resource "azurerm_network_security_group" "this" {
  for_each = var.subnets

  name                = "nsg-${var.name_prefix}-${replace(each.key, "_", "-")}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

# AKS load balancer rules use floating IP, so packets reach the nodes with the
# public frontend IP still as the destination. The rule therefore targets "*"
# rather than the subnet range.
resource "azurerm_network_security_rule" "public_web" {
  for_each = local.public_web_rules

  name                        = each.value.name
  priority                    = each.value.priority
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = each.value.port
  source_address_prefix       = "Internet"
  destination_address_prefix  = "*"
  resource_group_name         = var.resource_group_name
  network_security_group_name = azurerm_network_security_group.this[each.value.subnet_key].name
}

resource "azurerm_subnet_network_security_group_association" "this" {
  for_each = var.subnets

  subnet_id                 = azurerm_subnet.this[each.key].id
  network_security_group_id = azurerm_network_security_group.this[each.key].id
}

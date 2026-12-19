output "vnet_id" {
  description = "ID of the virtual network."
  value       = azurerm_virtual_network.this.id
}

output "vnet_name" {
  description = "Name of the virtual network."
  value       = azurerm_virtual_network.this.name
}

output "subnet_ids" {
  description = "Subnet IDs keyed by purpose."
  value       = { for key, subnet in azurerm_subnet.this : key => subnet.id }
}

output "public_web_rule_keys" {
  description = "Keys of the NSG rules that open 80/443, as subnet/rule. Used by tests."
  value       = keys(local.public_web_rules)
}

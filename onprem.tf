# onprem.tf - OPTIONAL private link between the range VPC and your on-prem
# Security Onion grid (your own hardware). Off unless onprem_public_ip is set,
# e.g. in an untracked terraform.tfvars:
#
#   onprem_public_ip = "203.0.113.10"        # public IP of your on-prem VPN device
#   onprem_cidrs     = ["192.168.50.0/24"]   # subnet(s) holding the Security Onion boxes
#
# AWS Site-to-Site VPN (static routes, IPsec). Routes to onprem_cidrs are
# propagated into the bastion, blue and red route tables, so the blue Linux
# clients, Kali and Caldera reach Security Onion directly, with no NAT: SO sees
# the real 10.0.x.x source addresses. See docs/security-onion.md.

variable "onprem_public_ip" {
  type        = string
  default     = ""
  description = "Public IP of the on-prem IPsec device; empty disables the on-prem link."
}

variable "onprem_cidrs" {
  type        = list(string)
  default     = []
  description = "On-prem CIDRs reachable over the link (where Security Onion lives)."
}

locals {
  onprem_enabled = var.onprem_public_ip != "" && length(var.onprem_cidrs) > 0
}

resource "aws_vpn_gateway" "onprem" {
  count  = local.onprem_enabled ? 1 : 0
  vpc_id = aws_vpc.range.id
  tags   = { Name = "range_onprem_vgw" }
}

resource "aws_customer_gateway" "onprem" {
  count      = local.onprem_enabled ? 1 : 0
  bgp_asn    = 65000
  ip_address = var.onprem_public_ip
  type       = "ipsec.1"
  tags       = { Name = "range_onprem_cgw" }
}

resource "aws_vpn_connection" "onprem" {
  count               = local.onprem_enabled ? 1 : 0
  vpn_gateway_id      = aws_vpn_gateway.onprem[0].id
  customer_gateway_id = aws_customer_gateway.onprem[0].id
  type                = "ipsec.1"
  static_routes_only  = true
  tags                = { Name = "range_onprem_vpn" }
}

resource "aws_vpn_connection_route" "onprem" {
  count                  = local.onprem_enabled ? length(var.onprem_cidrs) : 0
  vpn_connection_id      = aws_vpn_connection.onprem[0].id
  destination_cidr_block = var.onprem_cidrs[count.index]
}

resource "aws_vpn_gateway_route_propagation" "onprem" {
  for_each = local.onprem_enabled ? merge({
    bastion = aws_route_table.bastion_routes.id
    red     = aws_route_table.red_routes.id
    blue    = aws_route_table.blue_routes.id # the one route table every Blue subnet shares
  }) : {}
  vpn_gateway_id = aws_vpn_gateway.onprem[0].id
  route_table_id = each.value
}

output "onprem_vpn_connection_id" {
  value       = local.onprem_enabled ? aws_vpn_connection.onprem[0].id : null
  description = "Download the device config for your on-prem router from this connection (VPC console > Site-to-Site VPN)."
}

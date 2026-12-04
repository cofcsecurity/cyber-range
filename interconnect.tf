# Make the range DNS box (10.0.10.5) the VPC's primary
# resolver, so the blue boxes (and the bastion / scoring box / Kali) resolve peer
# names through the range's own DNS instead of only the VPC-reserved DNS.
#
# This is deliberately VPC-level, NOT per-box user_data:
#   - It touches no instance and no pre-built AMI, so it cannot break a box's
#     own service config.
#   - The VPC-reserved DNS (AmazonProvidedDNS = 169.254.169.253) is kept as the
#     secondary, so if the DNS box is down, name resolution degrades to VPC DNS
#     rather than failing entirely.
#
# Services that are pre-configured with hardcoded peer IPs (see the note at the
# top of bluenet.tf) are unaffected - they already talk by IP. This makes
# *name*-based resolution (red-team, admin, and the DNS section of
# scripts/check-connectivity.sh) go through the range DNS box, which is what the
# "real range" model expects.
#
# domain_name is intentionally left unset (no search domain) so short-name
# lookups (blue_dns, blue_web, ...) keep working exactly as the probe and the
# connectivity gate query them (dig @10.0.10.5 <short-name>).

resource "aws_vpc_dhcp_options" "range" {
  domain_name_servers = ["10.0.10.5", "AmazonProvidedDNS"]

  tags = { Name = "range_dhcp_options" }
}

resource "aws_vpc_dhcp_options_association" "range" {
  vpc_id          = aws_vpc.range.id
  dhcp_options_id = aws_vpc_dhcp_options.range.id
}

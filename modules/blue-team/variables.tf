# One Blue team's network and boxes (bluenet.tf's old content, made repeatable). Team 1 keeps the
# addresses and names it always had (prefix 10.0.10, no suffix); team k gets 10.0.<9+k> (teams 11 and up: 10.16.0.0/12) and a suffix.
variable "prefix" {
  description = "First three octets of the team's /24, e.g. 10.0.10"
  type        = string
}
variable "suffix" {
  description = "Appended to resource names that must be unique in the VPC (security groups, NIC tags): '' or '_t2'"
  type        = string
  default     = ""
}
variable "label" {
  description = "Appended to instance Name tags: '' or ' (team 2)'"
  type        = string
  default     = ""
}
variable "team" {
  type    = string
  default = "1"
}
variable "range_cidrs" {
  description = "What counts as the range for the security groups: the VPC's /16 and, past 10 teams, the blue supernet"
  type        = list(string)
  default     = ["10.0.0.0/16"]
}
variable "route_table_id" {
  description = "The one route table every Blue subnet shares (out through the NAT)"
  type        = string
}
variable "boxes" {
  description = "Which optional boxes this team's network has (full / standard / mini, see locals in blue-teams.tf)"
  type        = object({ samba = bool, dc = bool, fs = bool, ws1 = bool, ws2 = bool })
}
variable "vpc_id" { type = string }
variable "key_name" { type = string }
variable "ssm_profile" { type = string }
variable "default_sg_id" { type = string }
variable "availability_zone" { type = string }
variable "amis" {
  description = "AMI ids by name: dns, ubuntu-django, centos-db, centos-samba, windows-ad, windows-db, ubuntu-email, mongo"
  type        = map(string)
}
variable "ad_domain" { type = string }
variable "ssm_msi_url" { type = string }
variable "smb_password" {
  type      = string
  sensitive = true
}
variable "windows_cfg" {
  description = "Per-box Windows setup (gzip+base64 JSON) for this team: dc, fs, ws1, ws2"
  type        = map(string)
  sensitive   = true
}
variable "scen_ps1" {
  description = "Per-box scenario plants (gzip+base64) for this team"
  type        = map(string)
}
variable "dns_ip" {
  description = "This team's DNS box, handed to the Windows boxes (the VPC DHCP option names team 1's)"
  type        = string
}

output "subnet_id" { value = aws_subnet.blue_subnet.id }
output "cidr" { value = aws_subnet.blue_subnet.cidr_block }

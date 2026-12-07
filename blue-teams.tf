# The Blue teams. Each team is its own copy of the Blue network (modules/blue-team): own subnet, own boxes, own
# security groups, and an ACL that refuses every other Blue subnet, so teams cannot reach each other.
# Red (Kali, Caldera) and the scoring box reach all of them.
#
# var.blue_teams is "people:network" per team, e.g. "4:mini,4:mini" or "8:full,8:full". Empty = one full team, which
# is the range as it always was (10.0.10.0/24, no name suffix). Team k>=2 lives in 10.0.<10+k>.0/24 with the same last
# octets as team 1 (.5 dns, .10 web, ...).
#
# Networks (a team's boxes; enable_windows = false drops the Windows boxes from any of them):
#   full      10 boxes: dns web mysql samba mail mongo + dc fs ws1 ws2
#   standard   8 boxes: full without fs and ws2
#   mini       5 boxes: dns web mysql mail mongo (Linux only)
locals {
  team_specs = [for s in split(",", var.blue_teams == "" ? "8:full" : var.blue_teams) : trimspace(s) if trimspace(s) != ""]
  networks = {
    full     = { samba = true, dc = true, fs = true, ws1 = true, ws2 = true }
    standard = { samba = true, dc = true, fs = false, ws1 = true, ws2 = false }
    mini     = { samba = false, dc = false, fs = false, ws1 = false, ws2 = false }
  }
  teams = { for i, s in local.team_specs : tostring(i + 1) => {
    people  = tonumber(try(split(":", s)[0], "8"))
    network = try(split(":", s)[1], "full")
    prefix  = i == 0 ? "10.0.10" : "10.0.${11 + i - 1}"
    cidr    = i == 0 ? "10.0.10.0/24" : "10.0.${11 + i - 1}.0/24"
  } }
  blue_cidrs = [for id, t in local.teams : t.cidr]
  ami_ids = {
    dns           = data.aws_ami.dns.id
    ubuntu-django = data.aws_ami.ubuntu-django.id
    centos-db     = data.aws_ami.centos-db.id
    centos-samba  = data.aws_ami.centos-samba.id
    windows-ad    = data.aws_ami.windows-ad.id
    windows-db    = data.aws_ami.windows-db.id
    ubuntu-email  = data.aws_ami.ubuntu-email.id
    mongo         = data.aws_ami.mongo.id
  }
}

module "blue_team" {
  source   = "./modules/blue-team"
  for_each = local.teams

  team             = each.key
  prefix           = each.value.prefix
  suffix           = each.key == "1" ? "" : "_t${each.key}"
  label            = each.key == "1" ? "" : " (team ${each.key})"
  other_blue_cidrs = [for id, t in local.teams : t.cidr if id != each.key]
  dns_ip           = "${each.value.prefix}.5"
  boxes            = { for k, v in local.networks[each.value.network] : k => v && (k == "samba" || var.enable_windows) }

  vpc_id            = aws_vpc.range.id
  nat_gateway_id    = aws_nat_gateway.bastion_nat_gateway.id
  key_name          = aws_key_pair.range_ssh_public_key.key_name
  ssm_profile       = aws_iam_instance_profile.range_ssm.name
  default_sg_id     = aws_security_group.range_default_sg.id
  availability_zone = var.aws_availability_zone
  amis              = local.ami_ids
  ad_domain         = var.ad_domain
  ssm_msi_url       = var.ssm_msi_url
  smb_password      = local.smb_password[each.key]
  windows_cfg       = local.windows_cfg[each.key]
  scen_ps1          = local.scen_ps1[each.key]
}

check "blue_teams_valid" {
  assert {
    condition     = length(local.teams) <= 6 && alltrue([for id, t in local.teams : contains(keys(local.networks), t.network)])
    error_message = "blue_teams: at most 6 teams, each 'people:network' with network full, standard or mini."
  }
}

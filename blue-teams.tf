# The Blue teams. Each team is its own copy of the Blue network (modules/blue-team): own subnet, own boxes, own
# security groups, and an ACL that refuses every other Blue subnet, so teams cannot reach each other.
# Red (Kali, Caldera) and the scoring box reach all of them.
#
# var.blue_teams is "people:network" per team, e.g. "4:mini,4:mini" or "8:full,8:full". Empty = one full team, which
# is the range as it always was (10.0.10.0/24, no name suffix). Team k>=2 lives in 10.0.<9+k>.0/24 (teams 1-10) with the
# same last octets as team 1 (.5 dns, .10 web, ...). Teams 11 and up live in the blue supernet 10.16.0.0/12, one /24 each,
# 250 to a /16: team 11 is 10.16.0.0/24, team 260 is 10.16.249.0/24, team 261 is 10.17.0.0/24 (docs/scale-plan.md). Each /16 in use is added
# to the VPC as a secondary CIDR block. Teams 1 to 10 keep exactly the addresses they always had.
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
    prefix  = i < 10 ? "10.0.${10 + i}" : "10.${16 + floor((i - 10) / 250)}.${(i - 10) % 250}"
    cidr    = i < 10 ? "10.0.${10 + i}.0/24" : "10.${16 + floor((i - 10) / 250)}.${(i - 10) % 250}.0/24"
  } }
  blue_cidrs = [for id, t in local.teams : t.cidr]
  # the /16s of the blue supernet this range needs (none up to 10 teams), added to the VPC as secondary blocks
  blue_super_blocks = [for b in range(ceil(max(0, length(local.team_specs) - 10) / 250)) : "10.${16 + b}.0.0/16"]
  # everything that counts as "the range" for security groups and ACLs: the VPC's own /16 and, past 10 teams, the whole blue supernet
  range_cidrs = length(local.team_specs) > 10 ? ["10.0.0.0/16", "10.16.0.0/12"] : ["10.0.0.0/16"]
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

# Teams 11 and up: their /16s become part of the VPC (nothing at all up to 10 teams).
resource "aws_vpc_ipv4_cidr_block_association" "blue_super" {
  for_each   = toset(local.blue_super_blocks)
  vpc_id     = aws_vpc.range.id
  cidr_block = each.value
}

# ONE route table for every Blue subnet: they are identical (everything out through the NAT), and a route table per team would hit the
# 200 per VPC quota at 200 teams for nothing.
resource "aws_route_table" "blue_routes" {
  vpc_id = aws_vpc.range.id
  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.bastion_nat_gateway.id
  }
}

module "blue_team" {
  source     = "./modules/blue-team"
  for_each   = local.teams
  depends_on = [terraform_data.blue_teams_valid, aws_vpc_ipv4_cidr_block_association.blue_super]

  team           = each.key
  prefix         = each.value.prefix
  suffix         = each.key == "1" ? "" : "_t${each.key}"
  label          = each.key == "1" ? "" : " (team ${each.key})"
  range_cidrs    = local.range_cidrs
  route_table_id = aws_route_table.blue_routes.id
  dns_ip         = "${each.value.prefix}.5"
  boxes          = { for k, v in local.networks[each.value.network] : k => v && (k == "samba" || var.enable_windows) }

  vpc_id            = aws_vpc.range.id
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

# A bad blue_teams value stops the plan here, before anything is built (a plain check{} block only warns). The cap on the
# number of teams is an INTENTIONAL safety net (cost, quota, address plan) and lives in one file, blue-teams-max.env, which
# the selector and the docs read too. Teams 1-10 are 10.0.<9+k>.0/24 and teams 11 and up are in 10.16.0.0/12; the cap itself
# may not pass the address ceiling in that file (how many /16 blocks one VPC may take).
locals {
  blue_cap_file  = file("${path.module}/blue-teams-max.env")
  max_blue_teams = tonumber(regex("(?m)^MAX_BLUE_TEAMS=([0-9]+)", local.blue_cap_file)[0])
  blue_addr_ceil = tonumber(regex("(?m)^BLUE_TEAMS_ADDRESS_CEILING=([0-9]+)", local.blue_cap_file)[0])
}

resource "terraform_data" "blue_teams_valid" {
  input = var.blue_teams
  lifecycle {
    precondition {
      condition     = local.max_blue_teams >= 1 && local.max_blue_teams <= local.blue_addr_ceil
      error_message = "blue-teams-max.env: MAX_BLUE_TEAMS (${local.max_blue_teams}) must be between 1 and ${local.blue_addr_ceil}. Past that the address plan runs out of VPC address blocks (see 'Raising the cap' in docs/multi-team.md and docs/scale-plan.md)."
    }
    precondition {
      condition     = length(local.teams) >= 1 && length(local.teams) <= local.max_blue_teams
      error_message = "blue_teams: ${length(local.teams)} teams asked for, but this range allows between 1 and ${local.max_blue_teams}. The limit is an intentional safety net against an accidental huge range and AWS bill. To raise it, set MAX_BLUE_TEAMS in blue-teams-max.env (at most ${local.blue_addr_ceil}) after reading 'Raising the cap' in docs/multi-team.md."
    }
    precondition {
      condition     = alltrue([for id, t in local.teams : contains(keys(local.networks), t.network) && can(tonumber(t.people)) && try(tonumber(t.people) >= 1, false)])
      error_message = "blue_teams: each team is 'people:network', people a number of at least 1 and network full, standard or mini."
    }
    precondition {
      condition     = length(setintersection([for id, t in local.teams : t.cidr], ["10.0.0.0/24", "10.0.20.0/24", "10.0.30.0/24"])) == 0
      error_message = "blue_teams: a team's subnet would collide with the bastion, white or red subnet."
    }
  }
}

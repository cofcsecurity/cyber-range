# Per-box Windows accounts come from setups/acme/users.csv (the same file the
# Linux provisioning reads). Passwords are intentionally weak: the range is
# ephemeral and teams are meant to change them.
#
# Nothing is shared between boxes:
#   * local accounts differ on every box;
#   * each AD user (box "domain:<home>") may sign in only on its home box;
#   * only the DC's user data carries AD passwords. Members join the domain with
#     a one-time password for their own pre-created computer account, so no
#     domain credential ever sits on a member.
locals {
  accounts     = csvdecode(file("${path.module}/setups/acme/users.csv"))
  domain_users = [for r in local.accounts : merge(r, { home = trimprefix(r.box, "domain:") }) if startswith(r.box, "domain:")]
  dc_admin_pw  = one([for r in local.accounts : r.password if r.box == "dc" && r.user == "Administrator"])
  members      = { fs = "ACMEE-FS1", ws1 = "ACMEE-WS1", ws2 = "ACMEE-WS2" }
  # one-time join passwords, derived so plan/apply stays stable; useless after the join
  join_otp = { for box, host in local.members : box => substr(sha256("${local.dc_admin_pw}:${host}:join"), 0, 24) }
  # Samba share login the workstations' activity task uses (scored account)
  smb_password = var.samba_password != "" ? var.samba_password : regex("(?m)^RANGE_SMB_PASSWORD=(.*)$", file("${path.module}/provision/range.env"))[0]

  windows_cfg = merge(
    { for box, host in local.members : box => jsonencode({
      users     = [for r in local.accounts : { user = r.user, password = r.password, admin = r.admin == "yes" } if r.box == box]
      rdp_users = [for r in local.domain_users : r.user if r.home == box]
      # every AD user homed elsewhere, plus the domain Administrator, is denied logon here
      deny_users = concat([for r in local.domain_users : r.user if r.home != box], ["Administrator"])
      join_otp   = local.join_otp[box]
    }) },
    { dc = jsonencode({
      users                 = [for r in local.accounts : { user = r.user, password = r.password, admin = r.admin == "yes" } if r.box == "dc"]
      domain_users          = [for r in local.domain_users : { user = r.user, password = r.password, admin = r.admin == "yes" }]
      domain_admin_password = local.dc_admin_pw
      computers             = [for box, host in local.members : { name = host, otp = local.join_otp[box] }]
    }) }
  )
}

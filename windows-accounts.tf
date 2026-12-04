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
  # each AD user is in the access group of its home box; a member lets in only its own group
  access = { fs = "Access-FS1", ws1 = "Access-WS1", ws2 = "Access-WS2", dc = "Access-DC" }
  # one-time join passwords, derived so plan/apply stays stable; useless after the join
  join_otp = { for box, host in local.members : box => substr(sha256("${local.dc_admin_pw}:${host}:join"), 0, 24) }
  # Samba share login the workstations' activity task uses (scored account)
  smb_password = var.samba_password != "" ? var.samba_password : regex("(?m)^RANGE_SMB_PASSWORD=(.*)$", file("${path.module}/provision/range.env"))[0]

  # Scenario Windows plants: setups/acme/scenarios/<scenario>/windows/<box>.ps1
  # (box = dc, fs, ws1, ws2), gzip+base64 like the account config so the 16 KB
  # user data limit holds. The template runs the script at the end of setup and
  # deletes it afterwards; no scenario script (or the baseline) means "".
  # NOTE: user data only runs at instance launch - the scenario is baked in at
  # build time, so changing it needs a rebuild, not a re-apply.
  scen_ps1 = {
    for box in ["dc", "fs", "ws1", "ws2"] :
    box => fileexists("${path.module}/setups/acme/scenarios/${var.scenario_name}/windows/${box}.ps1")
      ? base64gzip(file("${path.module}/setups/acme/scenarios/${var.scenario_name}/windows/${box}.ps1"))
      : ""
  }

  # gzip + base64 keeps the DC's user list well under the 16 KB user data limit
  windows_cfg = merge(
    { for box, host in local.members : box => base64gzip(jsonencode({
      users     = [for r in local.accounts : { user = r.user, password = r.password, admin = r.admin == "yes" } if r.box == box]
      rdp_users = [local.access[box]]
      # users homed on other boxes (their access groups), plus the domain Administrator, are denied logon here
      deny_users = concat([for b, g in local.access : g if b != box], ["Administrator"])
      join_otp   = local.join_otp[box]
    })) },
    { dc = base64gzip(jsonencode({
      users                 = [for r in local.accounts : { user = r.user, password = r.password, admin = r.admin == "yes" } if r.box == "dc"]
      domain_users          = [for r in local.domain_users : { user = r.user, password = r.password, admin = r.admin == "yes", dept = startswith(r.note, "unlisted") ? "" : trimspace(split(";", r.note)[0]), access = local.access[r.home] }]
      domain_admin_password = local.dc_admin_pw
      computers             = [for box, host in local.members : { name = host, otp = local.join_otp[box] }]
    })) }
  )
}

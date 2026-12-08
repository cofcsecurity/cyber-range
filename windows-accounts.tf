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
  # Team 1 reads setups/acme/users.csv and provision/range.env as always; team k>=2 reads its own generated pair
  # (.teams/team-<k>/users.csv and range.env, made by scripts/range-teams.sh), so no login or password repeats across teams.
  team_root  = { for id, t in local.teams : id => id == "1" ? path.module : "${path.module}/.teams/team-${id}" }
  users_file = { for id, r in local.team_root : id => "${r}/setups/acme/users.csv" }
  env_file   = { for id, r in local.team_root : id => "${r}/provision/range.env" }

  accounts     = { for id, f in local.users_file : id => csvdecode(file(f)) }
  domain_users = { for id, a in local.accounts : id => [for r in a : merge(r, { home = trimprefix(r.box, "domain:") }) if startswith(r.box, "domain:")] }
  dc_admin_pw  = { for id, a in local.accounts : id => one([for r in a : r.password if r.box == "dc" && r.user == "Administrator"]) }
  members      = { fs = "ACMEE-FS1", ws1 = "ACMEE-WS1", ws2 = "ACMEE-WS2" }
  # each AD user is in the access group of its home box; a member lets in only its own group
  access = { fs = "Access-FS1", ws1 = "Access-WS1", ws2 = "Access-WS2", dc = "Access-DC" }
  # one-time join passwords, derived so plan/apply stays stable; useless after the join
  join_otp = { for id, pw in local.dc_admin_pw : id => { for box, host in local.members : box => substr(sha256("${pw}:${host}:join"), 0, 24) } }
  # Samba share login the workstations' activity task uses (scored account)
  smb_password = { for id, f in local.env_file : id => var.samba_password != "" && id == "1" ? var.samba_password : regex("(?m)^RANGE_SMB_PASSWORD=(.*)$", file(f))[0] }

  # Scenario Windows plants: setups/acme/scenarios/<scenario>/windows/<box>.ps1
  # (box = dc, fs, ws1, ws2). Several stacked scenarios are concatenated into one
  # per-box script, each wrapped in try/catch so one failing plant does not stop
  # the next. gzip+base64 keeps the 16 KB user data limit; event-verify.sh warns
  # if a box's combined source gets large (S3 fallback is not built yet).
  # NOTE: user data only runs at instance launch - plants are baked in at build
  # time, so changing them needs a rebuild, not a re-apply.
  # A script that names the guard's directory is read from .range-staged/ instead (scripts/stage-implant.py win-all, run by range-up.sh): the
  # build stops here, rather than ship the fixed name, if that staged copy is missing.
  # The plants name team 1's addresses; a team's copy gets its own prefix (10.0.10. -> 10.0.<10+k>.).
  scenario_list = [
    for s in split(" ", trimspace(var.scenario_names != "" ? var.scenario_names : var.scenario_name)) : s
    if s != ""
  ]
  scen_ps1_src = { for id, t in local.teams : id => {
    for box in ["dc", "fs", "ws1", "ws2"] :
    box => replace(join("\n", [
      for s in local.scenario_list :
      "try {\n${file(length(regexall("range-implants", file("${local.team_root[id]}/setups/acme/scenarios/${s}/windows/${box}.ps1"))) == 0 ? "${local.team_root[id]}/setups/acme/scenarios/${s}/windows/${box}.ps1" : "${path.module}/.range-staged/team-${id}/${s}/${box}.ps1")}\n} catch { Write-Output \"[scenario ${s}/${box} plant failed] $_\" }"
      if fileexists("${local.team_root[id]}/setups/acme/scenarios/${s}/windows/${box}.ps1")
    ]), "10.0.10.", "${t.prefix}.")
  } }
  scen_ps1 = { for id, m in local.scen_ps1_src : id => { for box, src in m : box => src == "" ? "" : base64gzip(src) } }

  # gzip + base64 keeps the DC's user list well under the 16 KB user data limit
  windows_cfg = { for id, a in local.accounts : id => merge(
    { for box, host in local.members : box => base64gzip(jsonencode({
      users     = [for r in a : { user = r.user, password = r.password, admin = r.admin == "yes" } if r.box == box]
      rdp_users = [local.access[box]]
      # users homed on other boxes (their access groups), plus the domain Administrator, are denied logon here
      deny_users = concat([for b, g in local.access : g if b != box], ["Administrator"])
      join_otp   = local.join_otp[id][box]
    })) },
    { dc = base64gzip(jsonencode({
      users                 = [for r in a : { user = r.user, password = r.password, admin = r.admin == "yes" } if r.box == "dc"]
      domain_users          = [for r in local.domain_users[id] : { user = r.user, password = r.password, admin = r.admin == "yes", dept = startswith(r.note, "unlisted") ? "" : trimspace(split(";", r.note)[0]), access = local.access[r.home] }]
      domain_admin_password = local.dc_admin_pw[id]
      computers             = [for box, host in local.members : { name = host, otp = local.join_otp[id][box] }]
    })) }
  ) }
}

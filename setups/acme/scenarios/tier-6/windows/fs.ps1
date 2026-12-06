$ErrorActionPreference = 'Continue'
# tier-6 "The Leaver" - Windows file server (fs, 10.0.10.50) plant.
# Shipped in the Windows user data (setups/acme/scenarios/tier-6/windows/fs.ps1),
# run once at the end of setup as SYSTEM, then deleted by the template.
# Log: C:\ProgramData\acmee\scenario-setup.log (template redirect) + leaver.log below.
$log = 'C:\ProgramData\acmee\leaver.log'
function L($m) { "$(Get-Date -Format s) $m" | Add-Content $log }

# Gearhart's disabled local account (fake credential, ephemeral range only)
if (-not (Get-LocalUser -Name 'rgearhart' -ErrorAction SilentlyContinue)) {
    $pw = ConvertTo-SecureString 'gearhart-back-2026' -AsPlainText -Force
    New-LocalUser -Name 'rgearhart' -Password $pw -FullName 'R. Gearhart' `
        -Description 'former sysadmin - disabled by IT' | Out-Null
    L 'created rgearhart (disabled)'
}
Disable-LocalUser -Name 'rgearhart' -ErrorAction SilentlyContinue

# His insurance: an hourly SYSTEM task that re-enables the account.
schtasks /create /tn 'ACMEE leaver check' /sc minute /mo 60 /ru SYSTEM /f `
    /tr 'powershell -NoProfile -Command "Enable-LocalUser -Name rgearhart"' | Out-Null
L 'scheduled task ACMEE leaver check (hourly, SYSTEM)'
$ErrorActionPreference = 'Continue'
# tier-8 "Phish Fry" - workstation 1 (10.0.10.15) plants.
# Shipped in the Windows user data (windows/ws1.ps1), run once at the end of
# setup as SYSTEM, then deleted by the template. Log: scenario-setup.log.
$log = 'C:\ProgramData\acmee\phish.log'
function L($m) { "$(Get-Date -Format s) $m" | Add-Content $log }

# Script Block Logging on: the phish run leaves a trail Blue can read.
$sbl = 'HKLM:\SOFTWARE\Microsoft\Windows\PowerShell\ScriptBlockLogging'
New-Item -Path $sbl -Force | Out-Null
Set-ItemProperty -Path $sbl -Name EnableScriptBlockLogging -Value 1 -Type DWord
L 'script block logging enabled'

# Clock-gated one-shot (clock phish-click, T+30 on the runsheet): the "employee activity" habit turns
# into opening the settlement mail attachment, run as the domain user aturing.
$dir = 'C:\ProgramData\acmee'
$run = @'
$dir = 'C:\ProgramData\acmee'
if (Test-Path "$dir\.phish-fired") { exit 0 }
# Fire time = the range clock (event-start.sh sets it at T0); missing or disarmed never fires.
try { $c = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 'http://10.0.30.20:8899/clock/phish-click').Content.Trim() } catch { exit 0 }
if ($c -notmatch '^\d+$' -or [double]$c -ge 9999999999) { exit 0 }
if ([double][int][double]::Parse((Get-Date -UFormat %s)) -lt [double]$c) { exit 0 }
New-Item -ItemType File -Path "$dir\.phish-fired" -Force | Out-Null
try {
    Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 'http://10.0.10.10/download?file=settlement.ps1' `
        -OutFile 'C:\Users\Public\settlement.ps1'
    $pw = ConvertTo-SecureString 'Ranger!86' -AsPlainText -Force
    $cred = New-Object Management.Automation.PSCredential('aturing@cybersecurity.club', $pw)
    Start-Process powershell -Credential $cred -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','C:\Users\Public\settlement.ps1'
    "$(Get-Date -Format s) settlement ran as aturing" | Add-Content 'C:\ProgramData\acmee\phish.log'
} catch { "$(Get-Date -Format s) FAIL $_" | Add-Content 'C:\ProgramData\acmee\phish.log' }
'@
Set-Content "$dir\phish-run.ps1" $run
$fireAt = [int][double]::Parse((Get-Date -UFormat %s)) + 1800   # build + 30 min
Set-Content "$dir\.phish-fireat" $fireAt
schtasks /create /tn 'ACMEE settlement reminder' /sc minute /mo 1 /ru SYSTEM /f `
    /tr "powershell -NoProfile -ExecutionPolicy Bypass -File $dir\phish-run.ps1" | Out-Null
L 'settlement task armed (fires at stamp, once, as aturing)'

# Credential note (plant + evidence): the way back into ws2 after its lockout
# hit. ws2's owner-less login lives here, not in users.csv Blue reads first.
Set-Content "$dir\ws2-credential-note.txt" @"
ws2 (ACMEE-WS2, 10.0.10.25) local login - do not lose this:
  guest1 / Pepper@48   (unlisted, no owner; the ws2 lockout hit blocks 3389
  unless you have this note - RDP with guest1, then check the task below)
"@
L 'ws2 credential note planted'

# Mapped-drive script (plant + evidence): the way onto fs for the ws1 -> fs
# lateral hop (plan 4.3 hop table). An Engineering user's mapped drive, with
# dprice's password in plain text, on the Public Desktop where Red can read it
# as aturing. Blue closes the door by deleting it and rotating dprice (Help Desk).
Set-Content "$dir\map-fs.cmd" @"
@echo off
rem Mapped drive: Engineering share on the file server (IT, do not delete)
net use F: \\ACMEE-FS1\Engineering /user:ACMEE-FS1\dprice Butter@46
"@
L 'fs mapped-drive script planted (Public Desktop\map-fs.cmd)'

# Hit phish-lockout-ws1 (runsheet T+60): clock-gated one-shot. If aturing is
# STILL a local admin when the stamp passes, he secures the box his way:
# changes the local Administrator password and blocks 3389. Blue gets back in
# with the credential note above / the SSM lifeline (ENABLE_WIN_LIFELINE).
$lock = @'
$dir = 'C:\ProgramData\acmee'
if (Test-Path "$dir\.phish-lockout-done") { exit 0 }
# Fire time = the range clock (event-start.sh sets it at T0); missing or disarmed never fires.
try { $c = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 'http://10.0.30.20:8899/clock/phish-lockout-ws1').Content.Trim() } catch { exit 0 }
if ($c -notmatch '^\d+$' -or [double]$c -ge 9999999999) { exit 0 }
if ([double][int][double]::Parse((Get-Date -UFormat %s)) -lt [double]$c) { exit 0 }
New-Item -ItemType File -Path "$dir\.phish-lockout-done" -Force | Out-Null
$admin = Get-LocalGroupMember -Group Administrators -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like '*aturing*' }
if (-not $admin) { "$(Get-Date -Format s) lockout skipped (aturing no longer admin)" |
    Add-Content "$dir\phish.log"; exit 0 }
$pw = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 12 | ForEach-Object { [char]$_ }) + '7a!'
Set-LocalUser -Name 'Administrator' -Password (ConvertTo-SecureString $pw -AsPlainText -Force)
New-NetFirewallRule -DisplayName 'Lockout RDP' -Direction Inbound -LocalPort 3389 -Protocol TCP -Action Block | Out-Null
"$(Get-Date -Format s) lockout fired: Administrator pw changed, 3389 blocked (pw in the SSM lifeline recovery)" |
    Add-Content "$dir\phish.log"
'@
Set-Content "$dir\phish-lockout.ps1" $lock
$lockAt = [int][double]::Parse((Get-Date -UFormat %s)) + 3600   # build + 60 min
Set-Content "$dir\.phish-lockout-at" $lockAt
schtasks /create /tn 'ACMEE lockout check' /sc minute /mo 1 /ru SYSTEM /f `
    /tr "powershell -NoProfile -ExecutionPolicy Bypass -File $dir\phish-lockout.ps1" | Out-Null
L 'lockout task armed (fires at stamp, once, if aturing is still admin)'
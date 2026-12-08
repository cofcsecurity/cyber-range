# WHITE TEAM, Windows boxes (docs/coach-view.md). Sent over SSM by scoring/overview/coach_capture.py; safe to run again.
#   1. a small picture of each logged-in desktop every 10 s (a program in each player's own session, started at logon), kept in C:\ProgramData\whiteteam\snap
#   2. RDP shadowing allowed, with the player's consent every time (Shadow = 1 full control, 3 view only: never 2 or 4, which are silent)
#   3. a local admin `wt-coach` with its own password, for the coach to shadow with (shadowing needs admin on the target)
param([string]$CoachPw = '', [string]$Station = '', [string]$Mode = '1')
$ErrorActionPreference = 'Continue'
$d = 'C:\ProgramData\whiteteam'
New-Item -ItemType Directory -Force "$d\snap" | Out-Null
icacls $d /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' | Out-Null
icacls $d /grant 'BUILTIN\Users:(RX)' | Out-Null   # the picture program runs as the player, so it must be able to read its script
# the pictures: a player may create files here and owns what they create (CREATOR OWNER), but cannot list or read anyone else's.
# Administrators and SYSTEM (the SSM capture, the wt-coach account) read them all.
icacls "$d\snap" /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' 'CREATOR OWNER:(OI)(CI)(IO)M' 'BUILTIN\Users:(WD,AD)' | Out-Null
$snap = @'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$me = $env:USERNAME; $out = 'C:\ProgramData\whiteteam\snap\' + $me + '.jpg'
$name = 'Global\whiteteam-snap-' + [Diagnostics.Process]::GetCurrentProcess().SessionId
$m = New-Object Threading.Mutex($false, $name); if (-not $m.WaitOne(0)) { exit }
$codec = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -eq 'image/jpeg'
$ep = New-Object Drawing.Imaging.EncoderParameters(1); $ep.Param[0] = New-Object Drawing.Imaging.EncoderParameter([Drawing.Imaging.Encoder]::Quality, 35L)
while ($true) {
  try {
    $b = [Windows.Forms.SystemInformation]::VirtualScreen
    $full = New-Object Drawing.Bitmap($b.Width, $b.Height); $g = [Drawing.Graphics]::FromImage($full)
    $g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size); $g.Dispose()
    $small = New-Object Drawing.Bitmap(480, 300); $g2 = [Drawing.Graphics]::FromImage($small)
    $g2.InterpolationMode = 'HighQualityBicubic'; $g2.DrawImage($full, 0, 0, 480, 300); $g2.Dispose(); $full.Dispose()
    $small.Save($out + '.tmp', $codec, $ep); $small.Dispose(); Move-Item -Force ($out + '.tmp') $out
  } catch { $_ | Out-String | Set-Content ('C:\ProgramData\whiteteam\snap\error-' + $me + '.txt') }
  Start-Sleep -Seconds 10
}
'@
Set-Content -Path "$d\snap.ps1" -Value $snap
# started at every logon, in that user's own session (a scheduled task cannot reach a desktop that is not its own)
Unregister-ScheduledTask -TaskName 'WhiteTeam-Snapshot' -Confirm:$false -ErrorAction SilentlyContinue
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'WhiteTeamSnapshot' -Type String `
  -Value 'powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File C:\ProgramData\whiteteam\snap.ps1'
$shadow = @'
param([string]$Mode = 'view')
Add-Type -AssemblyName System.Windows.Forms
$id = $null
foreach ($l in (query user 2>$null | Select-Object -Skip 1)) {
  $t = ($l -replace '^[> ]', '') -split '\s+'
  if ($t.Count -ge 4 -and $t[0] -notlike 'wt-coach*' -and $l -match 'Active') { $id = ($t | Where-Object { $_ -match '^\d+$' } | Select-Object -First 1); break }
}
if (-not $id) { [Windows.Forms.MessageBox]::Show('Nobody is signed in on this box with a desktop to shadow.', 'WHITE TEAM') | Out-Null; exit }
$a = @("/v:localhost", "/shadow:$id")
if ($Mode -eq 'control') { $a += '/control' }
Start-Process mstsc.exe -ArgumentList $a -Wait
'@
Set-Content -Path "$d\shadow.ps1" -Value $shadow
# never on a domain controller: a "local" account there is a domain account, and a DC is not shadowed
if ($CoachPw -and (Get-WmiObject Win32_ComputerSystem).DomainRole -lt 4) {
# shadowing: with the player's consent, never silent
  $ts = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
  New-Item -Path $ts -Force | Out-Null
  $mode = if ($Mode -eq '3') { 3 } else { 1 }
  Set-ItemProperty -Path $ts -Name Shadow -Value $mode -Type DWord
  $sec = ConvertTo-SecureString $CoachPw -AsPlainText -Force
  # two local admins, one per way of shadowing, with the same box-own password. Logging in as either one runs shadow.ps1 at once
  # (a scheduled task at logon: a program named by the RDP client is not honoured on Windows Server), so the coach lands in the player's
  # session, after the player has said yes.
  foreach ($pair in @(@('wt-coach', 'view'), @('wt-coach-ctl', 'control'))) {
    $u = $pair[0]
    if (Get-LocalUser -Name $u -ErrorAction SilentlyContinue) { Set-LocalUser -Name $u -Password $sec }
    else { New-LocalUser -Name $u -Password $sec -PasswordNeverExpires -Description 'WHITE TEAM coach, out of scope for Red and Blue' | Out-Null }
    Add-LocalGroupMember -Group 'Administrators' -Member $u -ErrorAction SilentlyContinue
    Add-LocalGroupMember -Group 'Remote Desktop Users' -Member $u -ErrorAction SilentlyContinue
    $tn = 'WhiteTeam-Shadow-' + $pair[1]
    Unregister-ScheduledTask -TaskName $tn -Confirm:$false -ErrorAction SilentlyContinue
    $who = "$env:COMPUTERNAME\$u"
    Register-ScheduledTask -TaskName $tn -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\whiteteam\shadow.ps1 ' + $pair[1])) `
      -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $who) -Principal (New-ScheduledTaskPrincipal -UserId $who -LogonType Interactive -RunLevel Highest) | Out-Null
  }
}
if ($Station) {
  Remove-NetFirewallRule -DisplayName 'WhiteTeam-Shadow' -ErrorAction SilentlyContinue
  New-NetFirewallRule -DisplayName 'WhiteTeam-Shadow' -Direction Inbound -Protocol TCP -LocalPort 3389 -RemoteAddress $Station -Action Allow | Out-Null
}
if ($CoachPw -and (Get-WmiObject Win32_ComputerSystem).DomainRole -lt 4 -and -not (Get-LocalUser -Name 'wt-coach' -ErrorAction SilentlyContinue)) { 'whiteteam-win: FAILED wt-coach' } else { 'whiteteam-win: ok' }

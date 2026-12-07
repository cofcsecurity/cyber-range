# WHITE TEAM, Windows boxes (docs/coach-view.md). Sent over SSM by scoring/overview/coach_capture.py; safe to run again.
#   1. a small picture of each logged-in desktop every 10 s (a scheduled task in the player's own session), kept in C:\ProgramData\whiteteam\snap
#   2. RDP shadowing allowed, with the player's consent every time (Shadow = 1 full control, 3 view only: never 2 or 4, which are silent)
#   3. a local admin `wt-coach` with its own password, for the coach to shadow with (shadowing needs admin on the target)
param([string]$CoachPw = '', [string]$Station = '', [string]$Mode = '1')
$ErrorActionPreference = 'Continue'
$d = 'C:\ProgramData\whiteteam'
New-Item -ItemType Directory -Force "$d\snap" | Out-Null
icacls $d /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' | Out-Null
icacls "$d\snap" /grant 'BUILTIN\Users:(OI)(CI)M' | Out-Null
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
  } catch { }
  Start-Sleep -Seconds 10
}
'@
Set-Content -Path "$d\snap.ps1" -Value $snap
$act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File C:\ProgramData\whiteteam\snap.ps1'
$trg = New-ScheduledTaskTrigger -AtLogOn
$pri = New-ScheduledTaskPrincipal -GroupId 'BUILTIN\Users' -RunLevel Limited
$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances Parallel
Unregister-ScheduledTask -TaskName 'WhiteTeam-Snapshot' -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName 'WhiteTeam-Snapshot' -Action $act -Trigger $trg -Principal $pri -Settings $set | Out-Null
# desktops that are already open: start the picture loop in each of them now
Get-ScheduledTask -TaskName 'WhiteTeam-Snapshot' | Start-ScheduledTask -ErrorAction SilentlyContinue
if ($CoachPw) {
# shadowing: with the player's consent, never silent
  $ts = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
  New-Item -Path $ts -Force | Out-Null
  $mode = if ($Mode -eq '3') { 3 } else { 1 }
  Set-ItemProperty -Path $ts -Name Shadow -Value $mode -Type DWord
  $sec = ConvertTo-SecureString $CoachPw -AsPlainText -Force
  if (Get-LocalUser -Name 'wt-coach' -ErrorAction SilentlyContinue) { Set-LocalUser -Name 'wt-coach' -Password $sec }
  else { New-LocalUser -Name 'wt-coach' -Password $sec -PasswordNeverExpires -Description 'WHITE TEAM coach login - OUT OF SCOPE for Red and Blue' | Out-Null }
  Add-LocalGroupMember -Group 'Administrators' -Member 'wt-coach' -ErrorAction SilentlyContinue
  Add-LocalGroupMember -Group 'Remote Desktop Users' -Member 'wt-coach' -ErrorAction SilentlyContinue
}
if ($Station) {
  Remove-NetFirewallRule -DisplayName 'WhiteTeam-Shadow' -ErrorAction SilentlyContinue
  New-NetFirewallRule -DisplayName 'WhiteTeam-Shadow' -Direction Inbound -Protocol TCP -LocalPort 3389 -RemoteAddress $Station -Action Allow | Out-Null
}
'whiteteam-win: ok'

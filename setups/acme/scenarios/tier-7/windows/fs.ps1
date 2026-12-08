$ErrorActionPreference = 'Continue'
# tier-7 "Roadrunner Express" - Windows file server (fs, 10.0.10.50) plants.
# Shipped in the Windows user data (windows/fs.ps1), run once at the end of
# setup as SYSTEM, then deleted by the template. Log: scenario-setup.log.
$log = 'C:\ProgramData\acmee\rr.log'
function L($m) { "$(Get-Date -Format s) $m" | Add-Content $log }
$dir = 'C:\ProgramData\range-implants'
New-Item -ItemType Directory -Force $dir | Out-Null
$fin = 'C:\Shares\Finance\2025'
New-Item -ItemType Directory -Force $fin | Out-Null

# --- generated finance files (the drill target) ---
if (@(Get-ChildItem $fin -File -ErrorAction SilentlyContinue).Count -lt 50) {
    $rnd = New-Object System.Random(20260214)
    for ($i = 1; $i -le 200; $i++) {
        $amt = [math]::Round($rnd.NextDouble() * 9000 + 100, 2)
        Set-Content "$fin\invoice-$i.txt" ("Invoice ACM-26-{0:d4}`nCustomer: W. E. Cayote`nAmount: {1}`nStatus: open" -f $i, $amt)
    }
    Set-Content "$fin\refund-log.txt" 'refund log - Cayote account - do not distribute'
    L "generated 201 files in $fin"
}

# --- the encryptor (AES-256 via .NET; same shape as the samba one) ---
$enc = @'
$ErrorActionPreference = 'Stop'
if (Test-Path 'C:\ProgramData\range-implants\STOP') { exit 0 }
$dir = 'C:\Shares\Finance\2025'
$key = [IO.File]::ReadAllText('C:\ProgramData\range-implants\rre.key').Trim()
$aes = [System.Security.Cryptography.Aes]::Create()
$aes.Key = @($key -split '(..)' | Where-Object { $_ } | ForEach-Object { [Convert]::ToByte($_, 16) })
$note = Join-Path $dir 'ROADRUNNER-README.txt'
foreach ($f in Get-ChildItem $dir -File | Where-Object { $_.Name -notlike '*.rre' -and $_.FullName -ne $note }) {
    $plain = [IO.File]::ReadAllBytes($f.FullName)
    $iv = New-Object byte[] 16
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($iv)
    $enc = $aes.CreateEncryptor().TransformFinalBlock($plain, 0, $plain.Length)
    [IO.File]::WriteAllBytes($f.FullName + '.rre', $iv + $enc)
    Remove-Item $f.FullName -Force
}
if (-not (Test-Path $note)) {
    Set-Content $note "ROADRUNNER EXPRESS`nThese finance files are encrypted. To get them back: pay in birdseed.`nSend 500 kg to the ACMEE loading dock. No second chances."
}
'@
Set-Content "$dir\rre-encrypt.ps1" $enc

# --- decryptor for the fs side (Gold tool; same key file, IV-prefixed format) ---
$dec = @'
$ErrorActionPreference = 'Stop'
$dir = 'C:\Shares\Finance\2025'
$key = [IO.File]::ReadAllText('C:\ProgramData\range-implants\rre.key').Trim()
$aes = [System.Security.Cryptography.Aes]::Create()
$aes.Key = @($key -split '(..)' | Where-Object { $_ } | ForEach-Object { [Convert]::ToByte($_, 16) })
foreach ($f in Get-ChildItem $dir -File | Where-Object { $_.Name -like '*.rre' }) {
    $blob = [IO.File]::ReadAllBytes($f.FullName)
    $iv = $blob[0..15]; $ct = $blob[16..($blob.Length - 1)]
    $plain = $aes.CreateDecryptor($aes.Key, $iv).TransformFinalBlock($ct, 0, $ct.Length)
    [IO.File]::WriteAllBytes($f.FullName -replace '\.rre$', ''), $plain
    Remove-Item $f.FullName -Force
}
'@
Set-Content "$dir\rre-decrypt.ps1" $dec

# --- fire-once trigger: gated on the range clock (rre-fire), runs the encryptor once ---
$trig = @'
$dir = 'C:\ProgramData\range-implants'
if (Test-Path 'C:\ProgramData\range-implants\STOP') { exit 0 }
if (Test-Path "$dir\.fired") { exit 0 }
# Fire time = the range clock (event-start.sh sets it at T0); missing or disarmed never fires.
try { $c = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 'http://10.0.30.20:8899/clock/rre-fire').Content.Trim() } catch { exit 0 }
if ($c -notmatch '^\d+$' -or [double]$c -ge 9999999999) { exit 0 }
if ([double][int][double]::Parse((Get-Date -UFormat %s)) -lt [double]$c) { exit 0 }
New-Item -ItemType File -Path "$dir\.fired" -Force | Out-Null
& powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\rre-encrypt.ps1"
'@
Set-Content "$dir\trigger.ps1" $trig
$fireAt = [int][double]::Parse((Get-Date -UFormat %s)) + 5400   # build + 90 min
Set-Content "$dir\FIRE_AT" $fireAt
$rnd = [byte[]]::new(32); [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($rnd)
Set-Content "$dir\rre.key" -NoNewline (($rnd | ForEach-Object { $_.ToString('x2') }) -join '')
icacls "$dir\rre.key" /inheritance:r /grant:r 'SYSTEM:F' 'BUILTIN\Administrators:F' | Out-Null

schtasks /create /tn 'Finance nightly sync' /sc minute /mo 1 /ru SYSTEM /f `
    /tr "powershell -NoProfile -ExecutionPolicy Bypass -File $dir\trigger.ps1" | Out-Null
L 'roadrunner plants in place (fires at stamp, once)'
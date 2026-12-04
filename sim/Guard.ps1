# Guard.ps1 - containment guard for planted range samples (PowerShell).
#
# Source of truth: sim/Guard.ps1 in the cyber-range repo. Each scenario's
# windows setup ships a copy into the sample's working directory on the box;
# every sample must call Assert-Checked first and Wait-StopFlag in any loop.
#
# Rules enforced (docs/organizers/scenarios.md, "Containment rules"):
#   * host: the box must have an IPv4 address in 10.0.0.0/16 (the range);
#   * destination: network targets must be IP literals inside 10.0.0.0/16,
#     and on the sample's allowlist when it declares one;
#   * paths: file operations must stay inside the sample's one working
#     directory (root); the root itself must never be a system tree;
#   * stop flag: when C:\ProgramData\range-implants\STOP exists the sample
#     exits (scripts/scenario-stop.sh pauses the Caldera timer; the flag on
#     Windows boxes is written over RDP or by a Caldera stop ability).
#
# Exit code 2 means "refused to run". Samples must not trap it.
# The guard makes no network connections, writes no log, and never acts on
# anything it receives.
#
# Typical use in a sample:
#   . C:\ProgramData\range-implants\<sample>\Guard.ps1
#   Assert-Checked -Dest '10.0.30.20' -Path 'C:\ProgramData\range-implants\<sample>\queue'
#   ... Wait-StopFlag   # in any loop

$script:GuardStopFlag = 'C:\ProgramData\range-implants\STOP'
$script:GuardDenyRootPrefixes = @(
    'C:\Windows', 'C:\Program Files', 'C:\Program Files (x86)',
    'C:\Users', 'C:\ProgramData\acmee'
)
# Exact paths that may never be a sample's working directory.
#   C:\Shares and C:\ProgramData\range-implants are denied as a whole but
#   their subfolders are allowed: samples live in a subfolder of each, and
#   the tier-6 ransomware drill encrypts one generated subfolder
#   (C:\Shares\Finance\2025), never the share root or every sample at once.
$script:GuardDenyRootExact = @('C:\', 'C:\Shares', 'C:\ProgramData\range-implants')

function Get-GuardLocalIPv4 {
    $ips = @()
    try { $ips += Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object { $_.IPAddress -notlike '127.*' } | ForEach-Object { $_.IPAddress } }
    catch {
        try { $ips += ([System.Net.Dns]::GetHostAddresses($env:COMPUTERNAME) |
                Where-Object { $_.AddressFamily -eq 'InterNetwork' } |
                ForEach-Object { $_.IPAddressToString }) }
        catch { }
    }
    return $ips | Select-Object -Unique
}

function Test-GuardHostInRange {
    foreach ($ip in Get-GuardLocalIPv4) {
        $b = $null
        if ([System.Net.IPAddress]::TryParse($ip, [ref]$b)) {
            $o = $b.GetAddressBytes()
            if ($o.Length -eq 4 -and $o[0] -eq 10 -and $o[1] -eq 0) { return $true }
        }
    }
    return $false
}

function Test-GuardDest {
    param([string]$Dest, [string[]]$DestAllow)
    $b = $null
    if (-not [System.Net.IPAddress]::TryParse($Dest, [ref]$b)) { return $false }  # IP literal only
    $o = $b.GetAddressBytes()
    if ($o.Length -ne 4 -or $o[0] -ne 10 -or $o[1] -ne 0) { return $false }
    if ($PSBoundParameters.ContainsKey('DestAllow') -and $DestAllow) {
        if ($DestAllow -notcontains $Dest) { return $false }
    }
    return $true
}

function Get-GuardRealPath {
    param([string]$Path)
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        if ($full -match '^[A-Za-z]:\\$') { return $full }   # drive root stays 'C:\'
        $item = Get-Item -LiteralPath $full -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            $t = $item.Target
            if ($t) { $full = [System.IO.Path]::GetFullPath(($t | Select-Object -First 1)) }
        }
        return $full.TrimEnd('\')
    } catch { return $Path.TrimEnd('\') }
}

function Test-GuardRootOk {
    param([string]$Root)
    # check both the resolved form (catches symlink/reparse redirects) and the
    # unresolved full path (defense in depth)
    foreach ($cand in @((Get-GuardRealPath $Root), ([System.IO.Path]::GetFullPath($Root)).TrimEnd('\'))) {
        if ($script:GuardDenyRootExact -contains $cand) { return $false }
        foreach ($pre in $script:GuardDenyRootPrefixes) {
            if ($cand -ieq $pre -or $cand.StartsWith($pre + '\')) { return $false }
        }
    }
    return $true
}

function Test-GuardPathOk {
    param([string]$Path, [string]$Root)
    if (-not (Test-GuardRootOk $Root)) { return $false }
    $p = Get-GuardRealPath $Path
    $r = Get-GuardRealPath $Root
    return ($p -eq $r) -or $p.StartsWith($r + '\')
}

function Assert-Guard {
    param(
        [string]$Dest,
        [string[]]$DestAllow,
        [string[]]$Path,
        [string]$Root,
        [string]$StopFlag = $script:GuardStopFlag
    )
    if (-not (Test-GuardHostInRange)) { exit 2 }
    if ($PSBoundParameters.ContainsKey('Dest') -and -not (Test-GuardDest $Dest $DestAllow)) { exit 2 }
    if ($PSBoundParameters.ContainsKey('Path')) {
        if (-not $Root) { $Root = $PSScriptRoot }
        foreach ($p in $Path) { if (-not (Test-GuardPathOk $p $Root)) { exit 2 } }
    }
    if ($StopFlag -and (Test-Path -LiteralPath $StopFlag)) { exit 2 }
}
Set-Alias -Name Assert-Checked -Value Assert-Guard

function Wait-GuardStopFlag {
    param([string]$StopFlag = $script:GuardStopFlag, [int]$IntervalSeconds = 3)
    while ($true) {
        if ($StopFlag -and (Test-Path -LiteralPath $StopFlag)) { exit 2 }
        if (-not (Test-GuardHostInRange)) { exit 2 }
        Start-Sleep -Seconds $IntervalSeconds
    }
}
Set-Alias -Name Wait-StopFlag -Value Wait-GuardStopFlag

function Get-GuardEnvRequired {
    param([string]$Name)
    $v = [Environment]::GetEnvironmentVariable($Name)
    if (-not $v) { exit 2 }
    return $v
}

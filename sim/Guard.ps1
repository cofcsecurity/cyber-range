# Guard.ps1 - containment guard for planted range samples (PowerShell).
#
# Source of truth: sim/Guard.ps1 in the cyber-range repo. Each scenario's
# windows setup ships a copy into the sample's working directory on the box;
# every sample must call Assert-Checked first and Wait-StopFlag in any loop.
#
# This is Guard v2 manifest mode. It enforces:
#   * host: the box must have an IPv4 address in 10.0.0.0/16 (the range);
#   * destination: network targets must be IP literals inside 10.0.0.0/16,
#     and on the sample's allowlist when it declares one;
#   * paths: file operations must stay inside the sample's one working
#     directory (root); the root itself must never be a system tree;
#   * stop flag: when C:\ProgramData\range-implants\STOP exists the sample
#     exits (scripts/scenario-stop.sh pauses the Caldera timer; the flag on
#     Windows boxes is written over RDP or by a Caldera stop ability);
#   * manifest mode: destructive actions require guard.env and a matching
#     manifest entry; journal entries are written before acting;
#   * lifeline protection: root and lifeline users (ubuntu, ec2-user, admin)
#     are protected from lockout actions;
#   * clock: a single network call to http://10.0.30.20:8899/clock/<name>.
#
# Exit code 2 means "refused to run". Samples must not trap it.
# The guard makes ONE network connection (to read the clock); it writes only
# to the journal file when acting.
#
# Typical use in a sample (basic containment):
#   . C:\ProgramData\range-implants\<sample>\Guard.ps1
#   Assert-Checked -Dest '10.0.30.20' -Path 'C:\ProgramData\range-implants\<sample>\queue'
#   ... Wait-StopFlag   # in any loop
#
# Typical use for manifest mode (privileged destructive actions):
#   . C:\ProgramData\range-implants\<sample>\Guard.ps1
#   $env = Get-GuardEnv
#   $entries = Get-GuardManifest
#   Test-GuardManifest 'stop-unit' @('rangeweb.service')
#   Write-GuardJournal 'stopped' 'rangeweb.service' ''
#   $clock = Get-GuardClock 'rre-fire'
#
# CLI usage (run via sudo by samples):
#   powershell -ExecutionPolicy Bypass -File Guard.ps1 disrupt <verb> [args]
#   powershell -ExecutionPolicy Bypass -File Guard.ps1 lateral-ok <dest-ip> <user>
#   powershell -ExecutionPolicy Bypass -File Guard.ps1 clock <name>

$script:GuardStopFlag = 'C:\ProgramData\range-implants\STOP'
$script:GuardDenyRootPrefixes = @(
    'C:\Windows', 'C:\Program Files', 'C:\Program Files (x86)',
    'C:\Users', 'C:\ProgramData\acmee'
)
$script:GuardDenyRootExact = @('C:\', 'C:\Shares', 'C:\ProgramData\range-implants')

# Default lifeline users. `gold` is the out-of-band management/recovery account
# (same name on every box); the others are the AMI provisioning defaults.
$script:GuardLifelineUsers = @('ubuntu', 'ec2-user', 'admin', 'gold')

# Protected IPs (hard-coded, white net - never lateral targets)
$script:GuardProtectedIps = @('10.0.20.10', '10.0.30.20')  # scoring box, caldera

# SPREAD (guard.env, plan decision 5): how far red may spread in one operation,
# enforced by the lateral-ok verb.
#   hop             one allowlisted hop: the destination must be in LATERAL_ALLOW
#   chain           chained hops: any destination inside the range
#   hop-then-chain  hop until SPREAD_CHAIN_AT_MIN minutes after T0 (the
#                   event-start clock), then chain. No T0 clock = hop only.
$script:GuardSpreadDefault = 'hop'
$script:GuardSpreadChainAtMin = 180

# Guard config paths
$script:GuardEnvPath = 'C:\ProgramData\range-implants\guard.env'
$script:GuardManifestDir = 'C:\ProgramData\range-implants\manifest.d'
$script:GuardJournalPath = 'C:\ProgramData\range-implants\journal'

# Clock endpoint
$script:GuardClockHost = '10.0.30.20'
$script:GuardClockPort = 8899
$script:GuardClockTimeout = 3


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

# Blue teams 11 and up live in 10.16.0.0/12 (scripts/addrplan.py). That space counts as the range ONLY when a marker file lists the /16
# blocks the build added, inside the blue supernet and no wider than a /16, and nobody but SYSTEM/Administrators can write the file.
# No marker, or anything wrong with it: the range is 10.0.0.0/16 and nothing else. Same rule as sim/guard.py.
$script:GuardSupernetMarker = 'C:\ProgramData\range-implants\blue-supernet'
function Get-GuardExtraBlocks {
    if (-not (Test-Path -LiteralPath $script:GuardSupernetMarker -PathType Leaf)) { return @() }
    try {
        foreach ($ace in (Get-Acl -LiteralPath $script:GuardSupernetMarker).Access) {
            if ($ace.AccessControlType -eq 'Allow' -and ($ace.FileSystemRights -band 0x40116) -and
                $ace.IdentityReference.Value -notmatch '^(NT AUTHORITY\\SYSTEM|BUILTIN\\Administrators|NT SERVICE\\TrustedInstaller)$') { return @() }
        }
        $out = @()
        foreach ($t in ((Get-Content -LiteralPath $script:GuardSupernetMarker -Raw) -split '\s+' | Where-Object { $_ })) {
            if ($t -notmatch '^10\.(\d{1,3})\.0\.0/16$') { return @() }
            $second = [int]$Matches[1]
            if ($second -lt 16 -or $second -gt 31) { return @() }
            $out += $second
        }
        return $out
    } catch { return @() }
}
function Test-GuardInRangeBytes([byte[]]$o) {
    if ($o.Length -ne 4 -or $o[0] -ne 10) { return $false }
    if ($o[1] -eq 0) { return $true }
    return ((Get-GuardExtraBlocks) -contains [int]$o[1])
}

function Test-GuardHostInRange {
    foreach ($ip in Get-GuardLocalIPv4) {
        $b = $null
        if ([System.Net.IPAddress]::TryParse($ip, [ref]$b)) {
            $o = $b.GetAddressBytes()
            if (Test-GuardInRangeBytes $o) { return $true }
        }
    }
    return $false
}

function Test-GuardDest {
    param([string]$Dest, [string[]]$DestAllow)
    $b = $null
    if (-not [System.Net.IPAddress]::TryParse($Dest, [ref]$b)) { return $false }  # IP literal only
    $o = $b.GetAddressBytes()
    if (-not (Test-GuardInRangeBytes $o)) { return $false }
    if ($PSBoundParameters.ContainsKey('DestAllow') -and $DestAllow) {
        if ($DestAllow -notcontains $Dest) { return $false }
    }
    return $true
}

function Get-GuardRealPath {
    param([string]$Path)
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        if ($full -match '^[A-Za-z]:\\$') { return $full }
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

# ==================== Guard v2 Manifest Mode ====================

function Get-GuardEnv {
    <#
    .SYNOPSIS
        Load guard.env into a hashtable. Returns $null if file missing.
    #>
    $env = @{}
    try {
        if (-not (Test-Path $script:GuardEnvPath)) {
            return $null
        }
        $lines = Get-Content -LiteralPath $script:GuardEnvPath -ErrorAction Stop
        foreach ($line in $lines) {
            $line = $line.Trim()
            if (-not $line -or $line.StartsWith('#')) { continue }
            if ($line -match '^([^=]+)=(.*)$') {
                $key = $matches[1].Trim()
                $val = $matches[2].Trim()
                $env[$key] = $val
            }
        }
    } catch {
        return $null
    }
    return $env
}

function Get-GuardManifest {
    <#
    .SYNOPSIS
        Load all manifest .conf files. Returns array of [PSCustomObject] with Verb and Args.
        Returns $null on error.
    #>
    $entries = @()
    try {
        if (-not (Test-Path $script:GuardManifestDir -PathType Container)) {
            return $null
        }
        $files = Get-ChildItem -LiteralPath $script:GuardManifestDir -Filter '*.conf' -ErrorAction Stop
        foreach ($file in $files | Sort-Object Name) {
            try {
                $lines = Get-Content -LiteralPath $file.FullName -ErrorAction Stop
                foreach ($line in $lines) {
                    $line = $line.Trim()
                    if (-not $line -or $line.StartsWith('#')) { continue }
                    $parts = $line -split '\s+'
                    if ($parts.Count -gt 0) {
                        $obj = [PSCustomObject]@{
                            Verb = $parts[0]
                            Args = if ($parts.Count -gt 1) { $parts[1..($parts.Count-1)] } else { @() }
                        }
                        $entries += $obj
                    }
                }
            } catch {
                Write-Warning "guard: warning: skipping manifest $($file.FullName): $_"
                continue
            }
        }
    } catch {
        return $null
    }
    return $entries
}

function Test-GuardLifelineRefused {
    param(
        [string]$Verb,
        [string[]]$Args,
        [hashtable]$Env
    )
    # Lifeline users
    $users = @()
    if ($Env -and $Env.ContainsKey('LIFELINE_USERS')) {
        $users = $Env['LIFELINE_USERS'] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }
    if (-not $users) {
        $users = $script:GuardLifelineUsers
    }

    $verbLower = $Verb.ToLower()

    if ($verbLower -eq 'stop-unit' -or $verbLower -eq 'mask-unit') {
        # Refuse ssh-related units
        $unit = if ($Args.Count -gt 0) { $Args[0] } else { '' }
        $sshPatterns = @('ssh', 'sshd', 'sshd.socket', 'sshd.service')
        foreach ($pat in $sshPatterns) {
            if ($unit.ToLower().Contains($pat)) {
                return $true, 'lifeline: ssh unit refused'
            }
        }
        return $false, ''
    }

    if ($verbLower -eq 'passwd' -or $verbLower -eq 'deny-ssh' -or $verbLower -eq 'terminate-user') {
        # Refuse lifeline users and root
        $user = if ($Args.Count -gt 0) { $Args[0] } else { '' }
        if (-not $user) {
            return $true, 'lifeline: user argument required'
        }
        if ($user -eq 'root' -or $users -contains $user) {
            return $true, 'lifeline: lifeline user protected'
        }
        return $false, ''
    }

    return $false, ''
}

function Get-GuardIPv4AsUInt32 {
    # Network-order (first octet = high bits) IPv4 as uint32, endianness-safe.
    param([System.Net.IPAddress]$Addr)
    $b = $Addr.GetAddressBytes()
    ([uint32]([uint32]$b[0] -shl 24) -bor [uint32]([uint32]$b[1] -shl 16) -bor
     [uint32]([uint32]$b[2] -shl 8) -bor [uint32]$b[3])
}

function Test-GuardIPInNetworks {
    param([string]$IpStr, [string[]]$Networks)
    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse($IpStr, [ref]$addr)) { return $false }
    foreach ($netStr in $Networks) {
        if ($netStr -match '^(\d+\.\d+\.\d+\.\d+)/(\d+)$') {
            $base = [System.Net.IPAddress]::Parse($matches[1])
            $prefix = [int]$matches[2]
            if ($prefix -lt 0 -or $prefix -gt 32) { continue }
            if ($prefix -eq 0) { $mask = [uint32]0 }
            else { $mask = [uint32]([uint32]0xFFFFFFFF -shl (32 - $prefix)) }
            if ((Get-GuardIPv4AsUInt32 $addr -band $mask) -eq (Get-GuardIPv4AsUInt32 $base -band $mask)) {
                return $true
            }
        }
    }
    return $false
}

function Get-GuardSpreadMode {
    param([hashtable]$Env)
    <#
    .SYNOPSIS
        SPREAD value from guard.env or the default (hop).
    #>
    if ($Env -and $Env.ContainsKey('SPREAD') -and "$($Env['SPREAD'])".Trim()) {
        return $Env['SPREAD'].Trim()
    }
    return $script:GuardSpreadDefault
}

function Test-GuardSpreadChainOpen {
    param([hashtable]$Env)
    <#
    .SYNOPSIS
        True when a hop-then-chain build has reached its chain time: the
        chain window opens SPREAD_CHAIN_AT_MIN minutes after T0, read from
        the event-start clock file. A missing or disarmed clock never opens
        the window (fail toward hop).
    #>
    $t0 = Get-GuardClock -Name 'event-start'
    if ($null -eq $t0) { return $false }
    if ($t0 -eq 9999999999) { return $false }
    $chainAt = $script:GuardSpreadChainAtMin
    if ($Env -and $Env.ContainsKey('SPREAD_CHAIN_AT_MIN')) {
        try { $chainAt = [int]$Env['SPREAD_CHAIN_AT_MIN'] } catch { }
    }
    $now = [int](Get-Date -UFormat '%s')
    return $now -ge ($t0 + $chainAt * 60)
}

function Test-GuardLateralOk {
    param(
        [string]$DestIp,
        [string]$User,
        [hashtable]$Env
    )
    # Check dest IP is in range
    $b = $null
    if (-not [System.Net.IPAddress]::TryParse($DestIp, [ref]$b)) {
        return $false, 'destination is not a valid IP literal'
    }
    $o = $b.GetAddressBytes()
    if (-not (Test-GuardInRangeBytes $o)) {
        return $false, 'destination outside range'
    }

    # Check protected IPs
    foreach ($pip in $script:GuardProtectedIps) {
        if ($DestIp -eq $pip) {
            return $false, 'destination is protected (white-net box)'
        }
    }

    # SPREAD enforcement (plan decision 5): hop = one allowlisted hop,
    # chain = any destination in the range, hop-then-chain = hop until the
    # chain window opens at the event clock, then chain.
    $spreadMode = Get-GuardSpreadMode -Env $Env
    if ($spreadMode -eq 'hop-then-chain') {
        if (Test-GuardSpreadChainOpen -Env $Env) { $spreadMode = 'chain' } else { $spreadMode = 'hop' }
    }
    if ($spreadMode -ne 'chain') {
        # Get lateral allow list
        $lateralAllow = @('10.0.10.0/24')
        if ($Env -and $Env.ContainsKey('LATERAL_ALLOW')) {
            $lateralAllow = $Env['LATERAL_ALLOW'] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
        }

        if (-not (Test-GuardIPInNetworks $DestIp $lateralAllow)) {
            return $false, 'destination not in LATERAL_ALLOW (SPREAD={0})' -f (Get-GuardSpreadMode -Env $Env)
        }
    }

    # Check user is not a lifeline user
    $users = @()
    if ($Env -and $Env.ContainsKey('LIFELINE_USERS')) {
        $users = $Env['LIFELINE_USERS'] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }
    if (-not $users) {
        $users = $script:GuardLifelineUsers
    }
    if ($User -eq 'root' -or $users -contains $User) {
        return $false, 'user is a lifeline user'
    }

    return $true, ''
}

function Test-GuardManifest {
    param(
        [string]$Verb,
        [string[]]$Args
    )
    <#
    .SYNOPSIS
        Run full check chain for disrupt verb: config, manifest match, lifeline.
        Returns $true if authorized, $false otherwise.
    #>
    $env = Get-GuardEnv
    $entries = Get-GuardManifest

    # Fail-closed
    if (-not $env) {
        Write-Error 'guard: refused: guard.env missing (fail-closed)'
        return $false
    }
    if (-not $entries) {
        Write-Error 'guard: refused: manifest.d missing (fail-closed)'
        return $false
    }

    # Check gating
    $verbLower = $Verb.ToLower()
    $destructiveVerbs = @('stop-unit', 'mask-unit', 'move-file', 'write-file',
                          'encrypt-in-place', 'kill-proc', 'sql-update', 'mongo-drop', 'relay-flood')
    $lockoutVerbs = @('passwd', 'deny-ssh', 'terminate-user', 'fw-block')

    if ($lockoutVerbs -contains $verbLower) {
        if ($env['DESTRUCTIVE'] -ne '1') {
            Write-Error 'guard: refused: DESTRUCTIVE=1 required for this verb'
            return $false
        }
        if ($env['LOCKOUT'] -ne '1') {
            Write-Error 'guard: refused: LOCKOUT=1 required for this verb'
            return $false
        }
    } elseif ($destructiveVerbs -contains $verbLower) {
        if ($env['DESTRUCTIVE'] -ne '1') {
            Write-Error 'guard: refused: DESTRUCTIVE=1 required for this verb'
            return $false
        }
    }

    # Lifeline check
    $refused, $reason = Test-GuardLifelineRefused -Verb $Verb -Args $Args -Env $env
    if ($refused) {
        Write-Error "guard: refused: $reason"
        return $false
    }

    # Manifest exact match
    $found = $false
    foreach ($entry in $entries) {
        if ($entry.Verb.ToLower() -eq $verbLower) {
            if (@($entry.Args).Count -eq $Args.Count) {
                if (-not (Compare-Object @($entry.Args) $Args)) {
                    $found = $true
                    break
                }
            }
        }
    }
    if (-not $found) {
        Write-Error 'guard: refused: verb+args not in manifest'
        return $false
    }

    return $true
}


function Write-GuardJournal {
    param(
        [string]$Verb,
        [string]$Arg1 = '',
        [string]$Arg2 = ''
    )
    <#
    .SYNOPSIS
        Append a journal entry. Returns $true on success.
    #>
    try {
        $jdir = Split-Path $script:GuardJournalPath -Parent
        if (-not (Test-Path $jdir)) {
            return $false
        }

        # Sanitize pipe and newline
        $verbSan = $Verb -replace '[|\r\n]', ''
        $arg1San = $Arg1 -replace '[|\r\n]', ''
        $arg2San = $Arg2 -replace '[|\r\n]', ''

        $line = '{0}|{1}|{2}|{3}' -f [int](Get-Date -UFormat '%s'), $verbSan, $arg1San, $arg2San
        Add-Content -LiteralPath $script:GuardJournalPath -Value $line -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Get-GuardClock {
    param([string]$Name)
    <#
    .SYNOPSIS
        Read clock value from http://10.0.30.20:8899/clock/<name>.
        Returns [int] or $null.
    #>
    try {
        $url = 'http://{0}:{1}/clock/{2}' -f $script:GuardClockHost, $script:GuardClockPort, $Name
        $req = Invoke-WebRequest -Uri $url -TimeoutSec $script:GuardClockTimeout -UseBasicParsing -MaximumRedirection 0 -ErrorAction Stop
        $body = $req.Content.Trim()
        if ($body -match '^\d+$') {
            return [int]$body
        }
        return $null
    } catch {
        return $null
    }
}

function Test-GuardFired {
    param([string]$Name)
    <#
    .SYNOPSIS
        True iff clock value is not $null, != 9999999999, and now >= value.
    #>
    $val = Get-GuardClock -Name $Name
    if ($null -eq $val) { return $false }
    if ($val -eq 9999999999) { return $false }
    $now = [int](Get-Date -UFormat '%s')
    return $now -ge $val
}

function Get-GuardRehitDeadline {
    <#
    .SYNOPSIS
        Return now + REHIT_MIN*60 for re-hit pacing.
    #>
    $env = Get-GuardEnv
    $rehitMin = 30  # default
    if ($env -and $env.ContainsKey('REHIT_MIN')) {
        try {
            $rehitMin = [int]$env['REHIT_MIN']
        } catch { }
    }
    return [int](Get-Date -UFormat '%s') + ($rehitMin * 60)
}

# ==================== CLI ====================

# If running directly (not dot-sourced), execute CLI
# Dot-sourcing sets InvocationName to '.'; only run CLI when it's NOT '.' and script path matches
if ($MyInvocation.InvocationName -ne '.' -and $MyInvocation.MyCommand.Path -and $MyInvocation.MyCommand.Path -eq $PSCommandPath) {
    $verb = $null
    $rest = @()
    $argsCopy = $args.Clone()
    if ($argsCopy.Count -gt 0) {
        $verb = $argsCopy[0]
        $rest = if ($argsCopy.Count -gt 1) { @($argsCopy[1..($argsCopy.Count-1)]) } else { @() }
    }

    if ($verb -eq 'disrupt' -and $rest.Count -gt 0) {
        $disruptVerb = $rest[0]
        $disruptArgs = if ($rest.Count -gt 1) { @($rest[1..($rest.Count-1)]) } else { @() }

        $verbLower = $disruptVerb.ToLower()

        # Single gating path: guard.env/manifest fail-closed + switch gating +
        # lifeline refusal + manifest exact match all live in Test-GuardManifest.
        $ok = Test-GuardManifest -Verb $disruptVerb -Args $disruptArgs
        if (-not $ok) { exit 2 }

        # Windows applicability: refuse BEFORE journaling, so the journal never
        # records an action that was not (and will not be) performed.
        if (@('move-file', 'kill-proc', 'deny-ssh', 'terminate-user') -contains $verbLower) {
            Write-Error ('guard: refused: {0} not applicable on Windows' -f $verbLower)
            exit 2
        }

        # Journal before acting. Fail-closed: if the entry cannot be written
        # (missing journal dir, permissions, ...) the action is refused --
        # never act without a journal record.
        $jVerb = ''; $jArg1 = ''; $jArg2 = ''
        switch ($verbLower) {
            'stop-unit' {
                if ($disruptArgs.Count -lt 1) { Write-Error 'guard: refused: stop-unit needs a unit name'; exit 2 }
                $jVerb = 'stopped'; $jArg1 = $disruptArgs[0]
            }
            'mask-unit' {
                if ($disruptArgs.Count -lt 1) { Write-Error 'guard: refused: mask-unit needs a unit name'; exit 2 }
                $jVerb = 'masked'; $jArg1 = $disruptArgs[0]
            }
            'passwd' {
                if ($disruptArgs.Count -lt 1) { Write-Error 'guard: refused: passwd needs a user'; exit 2 }
                # Windows passwd restore is manual and the old hash is not
                # recoverable; journal the user so the organizer knows.
                $jVerb = 'passwd'; $jArg1 = $disruptArgs[0]
            }
            'fw-block' {
                if ($disruptArgs.Count -lt 1) { Write-Error 'guard: refused: fw-block needs a port'; exit 2 }
                $jVerb = 'note'; $jArg1 = 'firewall rule blocking inbound {0}' -f $disruptArgs[0]
            }
            'write-file' {
                if ($disruptArgs.Count -lt 1) { Write-Error 'guard: refused: write-file needs a target'; exit 2 }
                # Authorize-only on Windows: no file is touched and no .rre
                # backup exists, so journal a note, NOT a 'moved' entry.
                $jVerb = 'note'; $jArg1 = 'authorized write-file: {0}' -f $disruptArgs[0]
            }
            'sql-update' {
                $jVerb = 'note'; $jArg1 = 'support_cases rows updated via gearhart grant'
            }
            'mongo-drop' {
                if ($disruptArgs.Count -lt 1) { Write-Error 'guard: refused: mongo-drop needs a db.collection'; exit 2 }
                $jVerb = 'note'; $jArg1 = 'dropped {0}; data was exfiltrated earlier' -f $disruptArgs[0]
            }
            'relay-flood' {
                $jVerb = 'note'; $jArg1 = 'relay flood sent to range mailbox'
            }
            'encrypt-in-place' {
                if ($disruptArgs.Count -lt 1) { Write-Error 'guard: refused: encrypt-in-place needs a path'; exit 2 }
                $jVerb = 'note'; $jArg1 = 'encrypted {0} in place; decryptor kept by the sample' -f $disruptArgs[0]
            }
            'note' {
                $jVerb = 'note'; $jArg1 = $disruptArgs -join ' '
            }
            default {
                Write-Error ('guard: refused: unknown disrupt verb {0}' -f $disruptVerb)
                exit 2
            }
        }

        if (-not (Write-GuardJournal -Verb $jVerb -Arg1 $jArg1 -Arg2 $jArg2)) {
            Write-Error 'guard: refused: could not write journal entry'
            exit 2
        }

        # Act (Windows-specific). move-file/kill-proc/deny-ssh/terminate-user
        # were already refused before journaling.
        # Real actions: stop-unit, mask-unit, passwd, fw-block.
        # Authorize-only (journal is the record, no action): write-file,
        # sql-update, mongo-drop, relay-flood, encrypt-in-place. note: record only.
        try {
            switch ($verbLower) {
                'stop-unit' { Stop-Service -Name $disruptArgs[0] -Force -ErrorAction Stop }
                'mask-unit' { Set-Service -Name $disruptArgs[0] -StartupType Disabled -ErrorAction Stop }
                'passwd' {
                    $rand = -join ((48..57) + (97..102) | Get-Random -Count 16 | ForEach-Object { [char]$_ })
                    $secString = ConvertTo-SecureString $rand -AsPlainText -Force
                    Set-LocalUser -Name $disruptArgs[0] -Password $secString -ErrorAction Stop
                }
                'fw-block' {
                    New-NetFirewallRule -DisplayName 'range lockout' -Direction Inbound -LocalPort $disruptArgs[0] -Action Block -ErrorAction Stop
                }
                default { } # authorize-only verbs and note: journal already written, no action
            }
        } catch {
            # Corrective note so the organizer's journal shows the action did
            # not complete; best effort (the journal write can fail for the
            # same reason the action failed).
            [void](Write-GuardJournal -Verb 'note' -Arg1 ('{0} {1} action failed' -f $verbLower, ($disruptArgs -join ' ')))
            Write-Error ('guard: action failed: {0}' -f $_.Exception.Message)
            exit 2
        }

        exit 0
    }

    elseif ($verb -eq 'lateral-ok' -and $rest.Count -ge 2) {
        $destIp = $rest[0]
        $user = $rest[1]

        $env = Get-GuardEnv
        if (-not $env) {
            Write-Error 'guard: refused: guard.env missing (fail-closed)'
            exit 2
        }

        $ok, $reason = Test-GuardLateralOk -DestIp $destIp -User $user -Env $env
        if (-not $ok) {
            Write-Error "guard: refused: $reason"
            exit 2
        }

        exit 0
    }

    elseif ($verb -eq 'clock' -and $rest.Count -gt 0) {
        $name = $rest[0]
        $val = Get-GuardClock -Name $name
        if ($null -ne $val) {
            Write-Output $val
            exit 0
        } else {
            exit 1
        }
    }

    else {
        Write-Host 'Guard.ps1 CLI usage:'
        Write-Host '  powershell -ExecutionPolicy Bypass -File Guard.ps1 disrupt <verb> [args...]'
        Write-Host '  powershell -ExecutionPolicy Bypass -File Guard.ps1 lateral-ok <dest-ip> <user>'
        Write-Host '  powershell -ExecutionPolicy Bypass -File Guard.ps1 clock <name>'
        exit 1
    }
}

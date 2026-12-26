# AI Collab Controller (WPF UI)
# Version 1.6.25
# 1.6.25: HUM1-HUM5: board role-table seat truth, single suffix-tolerant scratchpad parser with duplicate collapse, hash-checked DiskScriptIsNewer, verified DeepSeek/Hermes paste & clipboard reporting, live phase override when Auto-Step is on, Hermes Agent MSIX profile, and UNC safe.directory / clobber-safe / local-saved / skew-tolerant network board support.
# 1.6.24: the save compares the board's bytes, not its size and timestamp, immediately before it writes, so an outside write of the same length inside the timestamp granularity still wins.
# 1.6.23: a save keeps text under a later heading inside a seat pad and re-reads pads from disk before write. Adopt ignore rules include .ai/blackboard.md.*.old.
# Standalone dual-session controller for multi-agent collaboration with human-in-the-loop steering.
# SemVer tracks protocol and feature releases. Do not bump the patch on every local edit.
# 1.6.22: a role-table [ ] clears a box that was already checked. The keep path and the clear path are both asserted.
# 1.6.21: a [x] already in the role table stays checked on load, so the next save does not clear it.
# 1.6.20: a newly created board drops the template's "Key design choice" lines so Alignment starts empty.
# 1.6.19: Adopt also ignores .ai/history/ and .ai/saved/, the directories a switched board creates.
# 1.6.18: Adopt writes the board gitignore rules when the folder has none, and appends only the rules that are missing.
# 1.6.17: a lease timestamp read back from JSON is already UTC, so staleness does not convert it a second time.
# 1.6.16: a save keeps an Alignment edit made on disk when the box still matches the last load, and skips the save when both changed.
# 1.6.15: the reuse warning fires only when the next new id is the one just removed. A gap does not reuse the freed id.
# 1.6.14: demoting the highest-numbered decision announces that its id will be reused, instead of reusing it silently.
# 1.6.13: AG ids are stable across saves, so a decision keeps the handle Demote acts on.
# 1.6.12: a promoted decision keeps every backtick, including one that both begins and ends with a code span.
# 1.6.11: Demote accepts AG-n so a real Alignment row can be removed, and a promoted decision keeps its opening backtick.
# 1.6.10: the atomic writer attempts before it decides, so losing the create race no longer discards the new bytes.
# 1.6.9: every atomic save leaves a .bak (both are gitignored), and the shared-workspace assert registers a real switcher row.
# 1.6.8: the atomic writer keeps a failed-restore fallback copy, and the replace preserves the previous board as .bak.
# 1.6.7: the atomic writer never deletes its destination, and the shared-workspace assert uses the real row predicate.
# 1.6.6: viewer save uses the atomic writer, the atomic writer cleans up and degrades on failure, .tmp is gitignored.
# 1.6.5: atomic replace passes NullString so an existing board save does not throw.
# 1.6.4: lease exclusive-create test runs on a local temp path; board and clients.json save via temp plus replace.
# 1.6.3: lease claim is an exclusive create, and a mapped drive is canonicalized before the network test.
# 1.6.2: lease.json for network boards, Adopt Folder does not overwrite an existing board.
# 1.6.1: UNC ProviderPath, no bare separator on join, steering-notes Add box, promote skips duplicates.
# 1.6.0: project registry (projects.json), UNC canonical paths, offline rows stay disabled in the existing switcher.
# 1.5.7: single-issue objective input box with HUMn codes, retain objective in debrief, DeepSeek Harness profile, strict 3-signoff close.
# 1.5.6: kickoff and re-prompt no longer paste scratchpad excerpts or repeat the scratchpad rule.
# 1.5.5: last-response panes show the whole scratchpad, not the first bold bullet.
# 1.5.4: headless UI test for Refresh, F5, Promote, Demote, reconcile, and control round-trip.
# 1.5.3: strip multiline alignment indexes and drop repeated decisions.
# 1.5.2: F5 refresh, none seats, debrief questions, AG indexes, item codes, reconcile.

param(
    [string]$TargetRepo = "",
    [switch]$HeadlessTest
)

$OutputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new()
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
[System.Reflection.Assembly]::LoadWithPartialName("System.Windows.Forms") | Out-Null

$script:HeadlessTest = [bool]$HeadlessTest
$script:AppVersion = "v1.6.26"
$script:ShipBranch = "main"
$script:SuppressConfigSave = $false
$script:EnabledPhases = @("pitch","discuss","plan","implement","review","test","debrief")
$script:UnsignedRollbackStreak = 0
$script:LastImplementerSeat = $null
$script:PhaseBeforeReconcile = ""
$script:ReconcileTurns1 = 0
$script:ReconcileTurns2 = 0
$script:ControllerRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).ProviderPath
$script:UserConfigDir = Join-Path $HOME ".blackboard"
$script:UserConfigPath = Join-Path $script:UserConfigDir "config.json"
$script:ProjectsRegistryPath = Join-Path $script:UserConfigDir "projects.json"
$script:DriveUncMap = @{}
# Counts real Win32_LogicalDisk lookups so a test can prove memoization actually happens.
$script:DriveUncQueryCount = 0
# Reachability cache: one TCP probe per server per interval, not one per project.
$script:UncServerUp = @{}
$script:UncServerProbeUtc = @{}
$script:UncServerProbeSeconds = 30
$script:ActiveClientIdentity = $null

function Test-ActiveClientIsLead {
    return ($null -ne $script:ActiveClientIdentity -and $script:ActiveClientIdentity.State -eq 'lead')
}

function Test-CodexNewChatTargeted {
    param(
        [string]$Seat1,
        [string]$Seat2,
        [string]$Target,
        [string]$Seat3 = "",
        [string]$Seat4 = "",
        [int]$AiCount = 2
    )
    $active = @($Seat1, $Seat2, $Seat3, $Seat4) | Select-Object -First ([Math]::Max(1, [Math]::Min(4, $AiCount)))
    if ($Target -eq "Both" -or $Target -eq "All") { return ($active -contains "Codex") }
    if ($Target -match '^Seat([1-4])$') {
        $slot = [int]$Matches[1]
        if ($slot -gt $active.Count) { return $false }
        return ($active[$slot - 1] -eq "Codex")
    }
    return $false
}

function Test-RelaunchScriptLocked {
    if (-not $script:DiskScriptIsNewer) { return $false }
    $secondsSinceWrite = if ($script:NewerScriptSinceUtc) { ([DateTime]::UtcNow - $script:NewerScriptSinceUtc).TotalSeconds } else { 999 }
    $aiCntLock = Get-SelectedAiCount
    $isImplementActive = (
        (Get-PhaseString) -eq "implement" -or
        ($cbCursorRole -and $cbCursorRole.Text -eq "implement") -or
        ($aiCntLock -ge 2 -and $cbGeminiRole -and $cbGeminiRole.Text -eq "implement") -or
        ($aiCntLock -ge 3 -and $cbSeat3Role -and $cbSeat3Role.Text -eq "implement") -or
        ($aiCntLock -ge 4 -and $cbSeat4Role -and $cbSeat4Role.Text -eq "implement")
    )
    return (($secondsSinceWrite -lt 4) -or ($isImplementActive -and $secondsSinceWrite -lt 6))
}

function Test-RelaunchButtonAllowed {
    $canRestart = ($null -ne $script:ActiveClientIdentity -and $script:ActiveClientIdentity.State -in @('lead', 'human'))
    return ($canRestart -and -not (Test-RelaunchScriptLocked))
}

function Test-SameFullPath {
    param([string]$left, [string]$right)
    if ([string]::IsNullOrWhiteSpace($left) -or [string]::IsNullOrWhiteSpace($right)) { return $false }
    try {
        $a = [System.IO.Path]::GetFullPath($left).TrimEnd('\', '/')
        $b = [System.IO.Path]::GetFullPath($right).TrimEnd('\', '/')
        return $a.Equals($b, [System.StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

function Get-CanonicalProjectPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    $p = $Path.Trim().TrimEnd('\', '/')
    if ($p -match '^([A-Za-z]):[\\/]') {
        $drive = $Matches[1].ToUpper() + ":"
        if (-not $script:DriveUncMap.ContainsKey($drive)) {
            $script:DriveUncQueryCount++
            $provider = $null
            try {
                $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$drive'" -ErrorAction Stop
                if ($disk) { $provider = [string]$disk.ProviderName }
            } catch { }
            $script:DriveUncMap[$drive] = if ($provider) { $provider.TrimEnd('\', '/') } else { "" }
        }
        $unc = [string]$script:DriveUncMap[$drive]
        if ($unc) { $p = $unc + $p.Substring(2) }
    }
    return $p
}

function Get-ProjectRootFromTarget {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    $p = $Path.Trim().TrimEnd('\', '/')
    if ($p -match '(?i)[\\/]\.ai[\\/]blackboard\.md$') {
        $ai = Split-Path $p -Parent
        return (Split-Path $ai -Parent)
    }
    return $p
}

function Get-ProjectBoardPath {
    param([string]$ProjectRoot)
    return (Join-Path $ProjectRoot ".ai\blackboard.md")
}

$script:LeaseTtlSeconds = 120
$script:LeaseClockSkewSeconds = 30

function Test-NetworkBoardPath {
    param([string]$BoardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return $false }
    return ($BoardPath.StartsWith("\\") -or $BoardPath.StartsWith("//"))
}

function Get-BoardLeasePath {
    param([string]$BoardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return "" }
    return (Join-Path (Split-Path -Parent $BoardPath) "lease.json")
}

function Get-LeaseAcquiredUtc {
    param($Value)
    if ($null -eq $Value) { throw "missing lease time" }
    if ($Value -is [datetime]) {
        $dt = [datetime]$Value
        if ($dt.Kind -eq [DateTimeKind]::Utc) { return $dt }
        if ($dt.Kind -eq [DateTimeKind]::Local) { return $dt.ToUniversalTime() }
        return [datetime]::SpecifyKind($dt, [DateTimeKind]::Utc)
    }
    $parsed = [datetime]::MinValue
    $styles = [Globalization.DateTimeStyles]::RoundtripKind
    $ok = [datetime]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)
    if (-not $ok) { throw "unparsed lease time" }
    if ($parsed.Kind -eq [DateTimeKind]::Unspecified) {
        return [datetime]::SpecifyKind($parsed, [DateTimeKind]::Utc)
    }
    return $parsed.ToUniversalTime()
}

function Test-BoardLeaseStale {
    param(
        $Lease,
        [string]$LeasePath = ""
    )
    if (-not $Lease -or -not $Lease.acquiredUtc) { return $true }
    try {
        $acquired = Get-LeaseAcquiredUtc $Lease.acquiredUtc
    } catch {
        return $true
    }
    $ttl = $script:LeaseTtlSeconds
    if ($Lease.ttlSeconds) { $ttl = [int]$Lease.ttlSeconds }
    $skew = if ($null -ne $script:LeaseClockSkewSeconds) { [int]$script:LeaseClockSkewSeconds } else { 30 }
    $age = ([datetime]::UtcNow - $acquired).TotalSeconds
    if ($age -le ($ttl + $skew)) { return $false }
    if ($LeasePath -and (Test-Path -LiteralPath $LeasePath)) {
        try {
            $fileAge = ([datetime]::UtcNow - (Get-Item -LiteralPath $LeasePath).LastWriteTimeUtc).TotalSeconds
            if ($fileAge -le $ttl) { return $false }
        } catch {}
    }
    return $true
}

function Test-LeaseBlocksWriter {
    param($Lease)
    if (-not $Lease) { return $false }
    if (Test-BoardLeaseStale $Lease) { return $false }
    return ([string]$Lease.holder -ne "$env:COMPUTERNAME|$PID")
}

function Write-TextAtomic {
    param([string]$Path, [string]$Content)
    # Unique sidecar: two writers must not collide on one temp name.
    $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $bak = "$Path.bak"
    $landed = $false
    try {
        [System.IO.File]::WriteAllText($tmp, $Content, [System.Text.Encoding]::UTF8)
        # Attempt first, decide from the failure second. Checking Test-Path before choosing
        # Move vs Replace is a check-then-act race: when it was lost, Move threw "Cannot
        # create a file when that file already exists" and the finally then discarded the
        # sidecar holding the new bytes.
        $mode = "replaced"
        try {
            # Three-argument ReplaceFile hands us the previous file as $bak as part of the
            # atomic replace, so the original is never unattended even if the call throws.
            # This is also the .bak the .gitignore template already lists.
            [System.IO.File]::Replace($tmp, $Path, $bak)
        } catch [System.IO.FileNotFoundException] { $mode = "create" }
        catch [System.IO.DirectoryNotFoundException] { $mode = "create" }
        catch { $mode = "fallback" }

        if ($mode -eq "create") {
            try {
                [System.IO.File]::Move($tmp, $Path)
            } catch [System.IO.IOException] {
                # Something created the destination between the Replace attempt and the
                # Move. It exists now, so Replace is the correct way to overwrite it.
                [System.IO.File]::Replace($tmp, $Path, $bak)
            }
            $landed = $true
        } elseif ($mode -eq "fallback") {
            # ReplaceFile can fail while the destination is held open, and some network
            # redirectors refuse it. Degrade by moving the original aside, putting the new
            # bytes in place, and restoring on failure. The aside is deleted ONLY after the
            # new bytes have landed: on any failure path it can be the only surviving copy
            # of the previous file, so deleting it there would destroy it outright. File.Move
            # with overwrite is .NET Core only, so this form stays 5.1-safe for the
            # powershell.exe fallback in blackboard-ui.bat.
            $aside = "$Path.$([guid]::NewGuid().ToString('N')).old"
            [System.IO.File]::Move($Path, $aside)
            try {
                [System.IO.File]::Move($tmp, $Path)
                $landed = $true
            } catch {
                $restoreErr = ""
                try { [System.IO.File]::Move($aside, $Path) } catch { $restoreErr = $_.Exception.Message }
                if ($restoreErr) {
                    throw "Board write failed and the previous board could not be restored; it is preserved at '$aside'. Restore error: $restoreErr"
                }
                throw
            }
            # Reached only when the new bytes are in place, so the aside is redundant.
            if (Test-Path -LiteralPath $aside) {
                try { Remove-Item -LiteralPath $aside -Force -ErrorAction Stop } catch { }
            }
        } else {
            $landed = $true
        }
    } finally {
        # Only drop the sidecar when its bytes did not become the board. On success it has
        # already been consumed by Replace/Move; on failure the caller still holds the
        # previous board and this prevents a stray .tmp in the repo. Cleanup must never
        # replace the real outcome: -ErrorAction SilentlyContinue is not enough, because an
        # access-denied from Remove-Item can still surface as a terminating error and mask
        # (or substitute for) the write result the caller needs to see.
        if (-not $landed -and (Test-Path -LiteralPath $tmp)) {
            try { Remove-Item -LiteralPath $tmp -Force -ErrorAction Stop } catch { }
        }
    }
}

function Lock-BoardLease {
    param(
        [string]$BoardPath,
        [string]$Seat = "",
        # Test-only. Production callers leave this empty so the holder is this process.
        [string]$Holder = "",
        [switch]$ForceNetwork
    )
    $canonical = if ($ForceNetwork) { $BoardPath } else { Get-CanonicalProjectPath $BoardPath }
    if (-not $ForceNetwork -and -not (Test-NetworkBoardPath $canonical)) { return $true }
    $lp = Get-BoardLeasePath $canonical
    if (-not $lp) { return $false }
    $who = if ($Holder) { $Holder } else { "$env:COMPUTERNAME|$PID" }
    $dir = Split-Path -Parent $lp
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $obj = [PSCustomObject]@{
        holder      = $who
        machine     = [string]$env:COMPUTERNAME
        user        = [string]$env:USERNAME
        seat        = $Seat
        pid         = $PID
        acquiredUtc = [datetime]::UtcNow.ToString("o")
        ttlSeconds  = $script:LeaseTtlSeconds
    }
    $json = $obj | ConvertTo-Json
    $claim = {
        $stream = [System.IO.File]::Open($lp, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
    }
    try {
        & $claim
        return $true
    } catch [System.IO.IOException] {
        if (-not (Test-Path -LiteralPath $lp)) { return $false }
        try {
            $existing = Get-Content -LiteralPath $lp -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            return $false
        }
        if ([string]$existing.holder -eq $who) { return $true }
        if (-not (Test-BoardLeaseStale $existing -LeasePath $lp)) { return $false }
        Remove-Item -LiteralPath $lp -Force -ErrorAction SilentlyContinue
        try {
            & $claim
            return $true
        } catch {
            return $false
        }
    } catch {
        return $false
    }
}

function Unlock-BoardLease {
    param([string]$BoardPath, [string]$Holder = "")
    $canonical = Get-CanonicalProjectPath $BoardPath
    if (-not (Test-NetworkBoardPath $canonical)) { return }
    $lp = Get-BoardLeasePath $canonical
    if (-not $lp -or -not (Test-Path -LiteralPath $lp)) { return }
    $who = if ($Holder) { $Holder } else { "$env:COMPUTERNAME|$PID" }
    try {
        $existing = Get-Content -LiteralPath $lp -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$existing.holder -eq $who) {
            Remove-Item -LiteralPath $lp -Force -ErrorAction SilentlyContinue
        }
    } catch { }
}

function Add-BoardGitignoreRules {
    param([string]$Folder)
    $root = Get-ProjectRootFromTarget $Folder
    if ([string]::IsNullOrWhiteSpace($root)) { return "skipped" }
    $rules = @(
        '.ai/blackboard.md',
        '.ai/blackboard.md.bak',
        '.ai/blackboard.md.*.tmp',
        '.ai/blackboard.md.*.old',
        '.ai/lease.json',
        '.ai/join-requests.json',
        '.ai/join-requests.json.bak',
        '.ai/human-proposals.json',
        '.ai/human-proposals.json.bak',
        '.ai/human-access.json',
        '.ai/human-access.json.bak',
        '.ai/lead-lock.json',
        '.ai/lead-lock.json.bak',
        '.ai/history/',
        '.ai/saved/'
    )
    $path = Join-Path $root '.gitignore'
    $existing = ""
    if (Test-Path -LiteralPath $path) {
        $existing = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    }
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($rule in $rules) {
        $has = $false
        foreach ($line in ($existing -split '\r?\n')) {
            if ($line.Trim() -eq $rule) { $has = $true; break }
        }
        if (-not $has) { [void]$missing.Add($rule) }
    }
    if ($missing.Count -eq 0) { return "present" }
    $block = ($missing -join "`n") + "`n"
    if ([string]::IsNullOrEmpty($existing)) {
        $block = "# Dual-Session Agent Blackboard (gitignored live session)`n" + $block
        [System.IO.File]::WriteAllText($path, $block, [System.Text.Encoding]::UTF8)
        return "created"
    }
    if (-not $existing.EndsWith("`n")) { $block = "`n" + $block }
    [System.IO.File]::AppendAllText($path, $block, [System.Text.Encoding]::UTF8)
    return "appended"
}

function Test-AiChildCoveredByGitignore {
    param([string]$GitignoreText, [string]$ChildName)
    foreach ($line in ($GitignoreText -split '\r?\n')) {
        $rule = $line.Trim()
        if ($rule.Length -eq 0 -or $rule.StartsWith('#') -or $rule.StartsWith('!')) { continue }
        if ($rule -notmatch '^\.ai/(.+)$') { continue }
        $pat = $Matches[1].TrimEnd('/')
        $regex = '^' + ([regex]::Escape($pat) -replace '\\\*', '.*') + '$'
        if ($ChildName -match $regex) { return $true }
    }
    return $false
}

function Clear-BoardTemplatePlaceholders {
    param([string]$BoardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) { return $false }
    $text = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
    $cleared = [regex]::Replace($text, '(?m)^- Key design choice \d+[ \t]*(?:\r?\n)?', '')
    if ($cleared -eq $text) { return $false }
    [System.IO.File]::WriteAllText($BoardPath, $cleared, [System.Text.Encoding]::UTF8)
    return $true
}

function Initialize-AdoptedBoard {
    param([string]$Folder)
    $root = Get-ProjectRootFromTarget $Folder
    if ([string]::IsNullOrWhiteSpace($root)) { return "" }
    Add-BoardGitignoreRules $root | Out-Null
    $board = Get-ProjectBoardPath $root
    if (Test-Path -LiteralPath $board) { return "existing" }
    $ai = Split-Path -Parent $board
    if (-not (Test-Path -LiteralPath $ai)) { New-Item -ItemType Directory -Force -Path $ai | Out-Null }
    $template = Join-Path $script:ControllerRoot ".ai\blackboard.example.md"
    if (Test-Path -LiteralPath $template) {
        Copy-Item -LiteralPath $template -Destination $board
        Clear-BoardTemplatePlaceholders $board | Out-Null
    } else {
        [System.IO.File]::WriteAllText($board, "# Dual-Session Agent Blackboard`n", [System.Text.Encoding]::UTF8)
    }
    return "created"
}

function Test-UncServerUp {
    param([string]$Server)
    if ([string]::IsNullOrWhiteSpace($Server)) { return $false }
    $key = $Server.ToLowerInvariant()
    $now = [DateTime]::UtcNow
    if ($script:UncServerUp.ContainsKey($key)) {
        if (($now - $script:UncServerProbeUtc[$key]).TotalSeconds -lt $script:UncServerProbeSeconds) {
            return [bool]$script:UncServerUp[$key]
        }
    }
    $up = $false
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        # ConnectAsync plus a blocking Wait: no AsyncCallback, so no managed callback can
        # still be pending when the runtime tears down.
        $task = $client.ConnectAsync($Server, 445)
        if ($task.Wait(300) -and $client.Connected) { $up = $true }
    } catch {
        $up = $false
    } finally {
        try { $client.Close() } catch { }
    }
    $script:UncServerUp[$key] = $up
    $script:UncServerProbeUtc[$key] = $now
    return $up
}

# Defined here, before Test-PathQuick, because Resolve-LaunchRepoRoot reaches
# Import-LegacyProjectsIntoRegistry during script load, and that function calls this one.
# While it lived further down the file the call failed with "not recognized", so every
# legacy board was skipped and migration silently imported nothing.
function Test-DisposableBoardPath {
    param([string]$path)
    if ([string]::IsNullOrWhiteSpace($path)) { return $true }
    $n = $path -replace '\\', '/'
    if ($n -match '(?i)/bb-test-') { return $true }
    $temp = if ($env:TEMP) { ($env:TEMP -replace '\\', '/').TrimEnd('/') } else { "" }
    if ($temp -and $n.ToLower().StartsWith($temp.ToLower() + "/")) { return $true }
    return $false
}

function Test-PathQuick {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $unc = $Path.StartsWith("\\") -or $Path.StartsWith("//")
    if ($unc) {
        if ($script:HeadlessTest) { return $false }
        if ($Path -notmatch '^\\\\([^\\]+)\\') { return $false }
        # One probe per server per interval, so populating the switcher cannot cost
        # 300 ms per network project on the UI thread.
        if (-not (Test-UncServerUp -Server $Matches[1])) { return $false }
    }
    try { return [bool](Test-Path -LiteralPath $Path) } catch { return $false }
}

function Get-EmptyProjectRegistry {
    return [PSCustomObject]@{
        schemaVersion   = 1
        activeProjectId = ""
        projects        = @()
    }
}

function Save-ProjectRegistry {
    param($Registry)
    if ($script:SuppressConfigSave) { return }
    if ($script:HeadlessTest -and (Test-SameFullPath $script:ProjectsRegistryPath $script:LiveProjectsRegistryPath)) { return }
    if ([string]::IsNullOrWhiteSpace($script:ProjectsRegistryPath)) { return }
    $dir = Split-Path $script:ProjectsRegistryPath -Parent
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $json = $Registry | ConvertTo-Json -Depth 6
    # One atomic writer for every registry-class file. The hand-rolled replace/move pair
    # that lived here threw "Cannot create a file when that file already exists" whenever
    # the destination already existed at the Move but Test-Path had reported it absent.
    # Write-TextAtomic never deletes its own destination, keeps a .bak, and cleans its sidecar.
    Write-TextAtomic -Path $script:ProjectsRegistryPath -Content $json
}

function Import-LegacyProjectsIntoRegistry {
    param($Registry)
    $seen = @{}
    foreach ($existing in @($Registry.projects)) {
        if ($existing.path) { $seen[$existing.path.ToLowerInvariant()] = $true }
    }
    $boards = @()
    $seatMap = @{}
    # Resolve the legacy config path here instead of relying on $script:ClientsConfigPath:
    # Resolve-LaunchRepoRoot reaches this function during script load, before that variable is
    # assigned. A $null path raised a non-terminating Test-Path error and migration silently
    # did nothing, leaving projects.json unseeded.
    $legacyConfigPath = $script:ClientsConfigPath
    if ([string]::IsNullOrWhiteSpace($legacyConfigPath)) {
        $legacyConfigPath = Join-Path (Join-Path $script:ControllerRoot ".ai") "clients.json"
    }
    if (Test-Path -LiteralPath $legacyConfigPath) {
        try {
            $clients = Get-Content -LiteralPath $legacyConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($clients.recentBoards) { $boards += @($clients.recentBoards) }
            if ($clients.workspaces) {
                foreach ($ws in @($clients.workspaces)) {
                    if ($ws.boardPath) { $boards += [string]$ws.boardPath }
                }
            }
            if ($clients.boardSeats) {
                foreach ($prop in @($clients.boardSeats.PSObject.Properties)) {
                    $seatMap[$prop.Name] = $prop.Value
                }
            }
            $bak = Join-Path (Split-Path $legacyConfigPath -Parent) "clients.v1.bak.json"
            if (-not (Test-Path -LiteralPath $bak)) {
                Copy-Item -LiteralPath $legacyConfigPath -Destination $bak -Force
            }
        } catch { }
    }
    $projects = @($Registry.projects)
    foreach ($board in $boards) {
        if ([string]::IsNullOrWhiteSpace([string]$board)) { continue }
        if (Test-DisposableBoardPath $board) { continue }
        $root = Get-CanonicalProjectPath (Get-ProjectRootFromTarget $board)
        if ([string]::IsNullOrWhiteSpace($root)) { continue }
        $key = $root.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $seats = $null
        if ($seatMap.ContainsKey([string]$board)) { $seats = $seatMap[[string]$board] }
        $kind = "folder"
        $gitDir = Join-Path $root ".git"
        if (-not ($root.StartsWith("\\") -or $root.StartsWith("//"))) {
            try { if (Test-Path -LiteralPath $gitDir) { $kind = "git" } } catch { }
        }
        $projects += [PSCustomObject]@{
            id            = [guid]::NewGuid().ToString()
            name          = [System.IO.Path]::GetFileName($root)
            path          = $root
            kind          = $kind
            pinned        = $false
            lastOpenedUtc = ""
            seats         = [PSCustomObject]@{
                seat1 = if ($seats -and $seats.seat1) { [string]$seats.seat1 } else { "" }
                seat2 = if ($seats -and $seats.seat2) { [string]$seats.seat2 } else { "" }
            }
        }
    }
    $Registry.projects = @($projects)
    return $Registry
}

function Get-ProjectRegistry {
    $empty = Get-EmptyProjectRegistry
    if ($script:HeadlessTest -and (Test-SameFullPath $script:ProjectsRegistryPath $script:LiveProjectsRegistryPath)) {
        return $empty
    }
    if ([string]::IsNullOrWhiteSpace($script:ProjectsRegistryPath) -or -not (Test-Path -LiteralPath $script:ProjectsRegistryPath)) {
        $imported = Import-LegacyProjectsIntoRegistry $empty
        if (@($imported.projects).Count -gt 0) { Save-ProjectRegistry $imported }
        return $imported
    }
    try {
        $json = Get-Content -LiteralPath $script:ProjectsRegistryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $json) { return $empty }
        if (-not $json.PSObject.Properties['schemaVersion']) { $json | Add-Member -NotePropertyName "schemaVersion" -NotePropertyValue 1 -Force }
        if (-not $json.PSObject.Properties['activeProjectId']) { $json | Add-Member -NotePropertyName "activeProjectId" -NotePropertyValue "" -Force }
        if (-not $json.PSObject.Properties['projects'] -or $null -eq $json.projects) { $json | Add-Member -NotePropertyName "projects" -NotePropertyValue @() -Force }
        $json.projects = @($json.projects)
        return $json
    } catch {
        return $empty
    }
}

function Register-Project {
    param(
        [string]$Path,
        [string]$Seat1 = "",
        [string]$Seat2 = ""
    )
    $root = Get-CanonicalProjectPath (Get-ProjectRootFromTarget $Path)
    if ([string]::IsNullOrWhiteSpace($root)) { return $null }
    if (Test-DisposableBoardPath (Get-ProjectBoardPath $root)) { return $null }
    $reg = Get-ProjectRegistry
    $key = $root.ToLowerInvariant()
    $found = $null
    foreach ($p in @($reg.projects)) {
        if ($p.path -and ($p.path.ToLowerInvariant() -eq $key)) { $found = $p; break }
        if ($p.PSObject.Properties['fallbackPath'] -and $p.fallbackPath -and ((Get-CanonicalProjectPath ([string]$p.fallbackPath)).ToLowerInvariant() -eq $key)) { $found = $p; break }
    }
    if (-not $found) {
        $kind = "folder"
        $gitDir = Join-Path $root ".git"
        if (Test-PathQuick $gitDir) { $kind = "git" }
        $found = [PSCustomObject]@{
            id            = [guid]::NewGuid().ToString()
            name          = [System.IO.Path]::GetFileName($root)
            path          = $root
            kind          = $kind
            pinned        = $false
            lastOpenedUtc = ""
            seats         = [PSCustomObject]@{ seat1 = $Seat1; seat2 = $Seat2 }
        }
        $reg.projects = @($reg.projects) + $found
    } else {
        if ($Seat1) { $found.seats.seat1 = $Seat1 }
        if ($Seat2) { $found.seats.seat2 = $Seat2 }
    }
    $found.lastOpenedUtc = [DateTime]::UtcNow.ToString("o")
    $reg.activeProjectId = [string]$found.id
    Save-ProjectRegistry $reg
    return $found
}

function Unregister-Project {
    param([string]$Id)
    $reg = Get-ProjectRegistry
    $reg.projects = @($reg.projects | Where-Object { [string]$_.id -ne $Id })
    if ([string]$reg.activeProjectId -eq $Id) { $reg.activeProjectId = "" }
    Save-ProjectRegistry $reg
}

function Get-UserBlackboardConfig {
    $empty = [PSCustomObject]@{
        lastOpenedRepo      = ""
        myHumanIds          = [PSCustomObject]@{}
        pendingJoinRequests = [PSCustomObject]@{}
    }
    if (-not (Test-Path $script:UserConfigPath)) { return $empty }
    try {
        $json = Get-Content $script:UserConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $json) { return $empty }
        if (-not $json.PSObject.Properties['lastOpenedRepo']) {
            $json | Add-Member -NotePropertyName "lastOpenedRepo" -NotePropertyValue "" -Force
        }
        if (-not $json.PSObject.Properties['myHumanIds'] -or -not $json.myHumanIds) {
            $json | Add-Member -NotePropertyName "myHumanIds" -NotePropertyValue ([PSCustomObject]@{}) -Force
        }
        if (-not $json.PSObject.Properties['pendingJoinRequests'] -or -not $json.pendingJoinRequests) {
            $json | Add-Member -NotePropertyName "pendingJoinRequests" -NotePropertyValue ([PSCustomObject]@{}) -Force
        }
        return $json
    } catch {
        return $empty
    }
}

function Save-UserBlackboardConfig {
    param($Config)
    if ($script:SuppressConfigSave) { return }
    try {
        if (-not (Test-Path $script:UserConfigDir)) {
            New-Item -ItemType Directory -Force -Path $script:UserConfigDir | Out-Null
        }
        $jsonStr = $Config | ConvertTo-Json -Depth 6
        Write-TextAtomic -Path $script:UserConfigPath -Content $jsonStr
    } catch {
        Write-Warning "Save-UserBlackboardConfig failed: $_"
    }
}

function Get-LocalIdentityBoardKey {
    param([string]$BoardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return "" }
    $norm = Get-CanonicalProjectPath -Path $BoardPath
    if (-not $norm) { $norm = $BoardPath }
    return $norm.Trim().ToLowerInvariant()
}

function Get-OrCreateLocalClientId {
    $cfg = Get-UserBlackboardConfig
    if ($cfg -and $cfg.PSObject.Properties['clientId'] -and $cfg.clientId) {
        $existing = ([string]$cfg.clientId).Trim()
        if ($existing -match '^cli-[a-zA-Z0-9]{8,}$') { return $existing }
    }
    $newId = "cli-" + [guid]::NewGuid().ToString("N").Substring(0, 12)
    if ($cfg) {
        $cfg | Add-Member -NotePropertyName "clientId" -NotePropertyValue $newId -Force
        Save-UserBlackboardConfig -Config $cfg
    }
    return $newId
}

function Get-LocalHumanIdentity {
    param([string]$BoardPath = $script:BlackboardPath)
    $key = Get-LocalIdentityBoardKey -BoardPath $BoardPath
    if (-not $key) { return "" }
    $cfg = Get-UserBlackboardConfig
    if (-not $cfg -or -not $cfg.myHumanIds) { return "" }
    $prop = $cfg.myHumanIds.PSObject.Properties[$key]
    if ($prop -and $prop.Value) { return [string]$prop.Value }
    return ""
}

function Save-LocalHumanIdentity {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$ParticipantId
    )
    $key = Get-LocalIdentityBoardKey -BoardPath $BoardPath
    if (-not $key) { return $false }
    $cleanId = ($ParticipantId -replace '[^a-zA-Z0-9_-]', '')
    if (-not $cleanId) { return $false }
    $cfg = Get-UserBlackboardConfig
    if (-not $cfg.PSObject.Properties['myHumanIds'] -or -not $cfg.myHumanIds) {
        $cfg | Add-Member -NotePropertyName "myHumanIds" -NotePropertyValue ([PSCustomObject]@{}) -Force
    }
    $cfg.myHumanIds | Add-Member -NotePropertyName $key -NotePropertyValue $cleanId -Force
    Save-UserBlackboardConfig -Config $cfg
    return $true
}

function Save-LastOpenedRepo {
    param([string]$repoPath)
    if ([string]::IsNullOrWhiteSpace($repoPath)) { return }
    try {
        if (-not (Test-Path $script:UserConfigDir)) {
            New-Item -ItemType Directory -Force -Path $script:UserConfigDir | Out-Null
        }
        $cfg = Get-UserBlackboardConfig
        $cfg.lastOpenedRepo = $repoPath
        Save-UserBlackboardConfig -Config $cfg
    } catch {
        Write-Warning "Save-LastOpenedRepo failed: $_"
    }
}

function Get-ResolvedFilesystemPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    try {
        $item = Resolve-Path -LiteralPath $Path -ErrorAction Stop
        if ($item.ProviderPath) { return [string]$item.ProviderPath }
        return [string]$item.Path
    } catch {
        return ""
    }
}

function Get-ProjectSourceState {
    param([string]$RepoPath)
    $empty = [PSCustomObject]@{
        Project      = $null
        HasFallback  = $false
        PrimaryPath  = ""
        FallbackPath = ""
        ActiveSource = "none"
    }
    if ([string]::IsNullOrWhiteSpace($RepoPath)) { return $empty }
    $canon = (Get-CanonicalProjectPath $RepoPath).ToLowerInvariant()
    $reg = Get-ProjectRegistry
    foreach ($p in @($reg.projects)) {
        if (-not $p) { continue }
        $pPath = if ($p.path) { Get-CanonicalProjectPath ([string]$p.path) } else { "" }
        $fPath = if ($p.PSObject.Properties['fallbackPath'] -and $p.fallbackPath) { Get-CanonicalProjectPath ([string]$p.fallbackPath) } else { "" }
        $hasFb = -not [string]::IsNullOrWhiteSpace($fPath)
        if ($pPath -and $pPath.ToLowerInvariant() -eq $canon) {
            return [PSCustomObject]@{
                Project      = $p
                HasFallback  = $hasFb
                PrimaryPath  = $pPath
                FallbackPath = $fPath
                ActiveSource = "primary"
            }
        }
        if ($hasFb -and $fPath.ToLowerInvariant() -eq $canon) {
            return [PSCustomObject]@{
                Project      = $p
                HasFallback  = $true
                PrimaryPath  = $pPath
                FallbackPath = $fPath
                ActiveSource = "fallback"
            }
        }
    }
    return $empty
}

function Set-ProjectFallbackPath {
    param(
        [string]$PrimaryPath,
        [string]$FallbackPath
    )
    if ([string]::IsNullOrWhiteSpace($PrimaryPath)) { return $false }
    $canonPrimary = (Get-CanonicalProjectPath $PrimaryPath).ToLowerInvariant()
    $canonFb = if ([string]::IsNullOrWhiteSpace($FallbackPath)) { "" } else { Get-CanonicalProjectPath $FallbackPath }
    $reg = Get-ProjectRegistry
    foreach ($p in @($reg.projects)) {
        if ($p -and $p.path -and ((Get-CanonicalProjectPath ([string]$p.path)).ToLowerInvariant() -eq $canonPrimary)) {
            if ($canonFb) {
                $p | Add-Member -NotePropertyName "fallbackPath" -NotePropertyValue $canonFb -Force
            } elseif ($p.PSObject.Properties['fallbackPath']) {
                $p.PSObject.Properties.Remove('fallbackPath')
            }
            Save-ProjectRegistry $reg
            return $true
        }
    }
    return $false
}

function Resolve-BoardFailoverTarget {
    param([string]$BoardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return $null }
    $repoFromBoard = Get-ProjectRootFromTarget $BoardPath
    $state = Get-ProjectSourceState -RepoPath $repoFromBoard
    if (-not $state.HasFallback) { return $null }
    if ($state.ActiveSource -ne "primary") { return $null }
    $fbBoard = Get-ProjectBoardPath $state.FallbackPath
    if (Test-PathQuick $fbBoard) { return $fbBoard }
    return $null
}

function Resolve-LaunchRepoRoot {
    if (-not [string]::IsNullOrWhiteSpace($TargetRepo)) {
        if (Test-Path -LiteralPath $TargetRepo) {
            return (Get-ResolvedFilesystemPath $TargetRepo)
        }
        Write-Warning "TargetRepo not found: $TargetRepo"
    }
    if (-not $script:HeadlessTest) {
        $reg = Get-ProjectRegistry
        $active = @($reg.projects) | Where-Object { [string]$_.id -eq [string]$reg.activeProjectId } | Select-Object -First 1
        if ($active -and $active.path) {
            $board = Get-ProjectBoardPath $active.path
            if (Test-PathQuick $board) { return [string]$active.path }
            if ($active.PSObject.Properties['fallbackPath'] -and $active.fallbackPath) {
                $fbBoard = Get-ProjectBoardPath ([string]$active.fallbackPath)
                if (Test-PathQuick $fbBoard) {
                    $ans = [System.Windows.MessageBox]::Show(
                        "Cannot reach primary board:`n$board`n`nFail over to the local fallback copy?`n$fbBoard",
                        "Board Connection Failed — Fallback Available",
                        [System.Windows.MessageBoxButton]::YesNo,
                        [System.Windows.MessageBoxImage]::Warning
                    )
                    if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
                        return [string]$active.fallbackPath
                    }
                }
            }
        }
    }
    $saved = [string](Get-UserBlackboardConfig).lastOpenedRepo
    if ($saved -and (Test-Path -LiteralPath $saved)) {
        $resolved = Get-ResolvedFilesystemPath $saved
        if (-not (Test-SameFullPath $resolved $script:ControllerRoot)) {
            return $resolved
        }
    }
    return $null
}

$script:LaunchRepoRoot = Resolve-LaunchRepoRoot
if ($script:LaunchRepoRoot) {
    $script:RepoRoot = $script:LaunchRepoRoot
} else {
    $script:RepoRoot = $script:ControllerRoot
}
$script:ProjectName = (Split-Path $script:RepoRoot -Leaf)
$script:ScriptFilePath = if ($PSCommandPath) { $PSCommandPath } else { Join-Path $PSScriptRoot "blackboard-ui.ps1" }
$script:LoadedScriptWriteTime = if (Test-Path $script:ScriptFilePath) { (Get-Item $script:ScriptFilePath).LastWriteTime } else { [DateTime]::MinValue }
$script:LoadedScriptHash = if (Test-Path $script:ScriptFilePath) { try { (Get-FileHash -LiteralPath $script:ScriptFilePath -Algorithm SHA256).Hash } catch { "" } } else { "" }
$script:DiskScriptIsNewer = $false
$script:ClosingSignoffsCompleted = $false
$script:GitHubRepo = $null
function Get-TargetGitHubRepo {
    if ($script:GitHubRepo) { return $script:GitHubRepo }
    try {
        $origin = (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot config --get remote.origin.url 2>$null)
        if ($origin -match 'github\.com[:/]([^/]+/[^/.]+?)(?:\.git)?$') {
            $script:GitHubRepo = $Matches[1]
            return $script:GitHubRepo
        }
    } catch {}
    try {
        $r = & gh repo view --json nameWithOwner -q .nameWithOwner 2>$null
        if ($LASTEXITCODE -eq 0 -and $r) {
            $script:GitHubRepo = $r.Trim()
            return $script:GitHubRepo
        }
    } catch {}
    return $null
}
$script:ControllerAiDir = Join-Path $script:ControllerRoot ".ai"
$script:ClientsConfigPath = Join-Path $script:ControllerAiDir "clients.json"
# The live config is captured before any startup path can save, so the headless guard
# covers the whole run (startup, test, and the window-close save), not just the close.
$script:LiveClientsConfigPath = $script:ClientsConfigPath
$script:HeadlessConfigHashBefore = if ($script:HeadlessTest -and (Test-Path -LiteralPath $script:LiveClientsConfigPath)) { (Get-FileHash -LiteralPath $script:LiveClientsConfigPath -Algorithm SHA256).Hash } else { "" }
$script:LiveProjectsRegistryPath = $script:ProjectsRegistryPath
$script:HeadlessProjectsHashBefore = if ($script:HeadlessTest -and (Test-Path -LiteralPath $script:LiveProjectsRegistryPath)) { (Get-FileHash -LiteralPath $script:LiveProjectsRegistryPath -Algorithm SHA256).Hash } else { "" }
$script:SignoffBaselinePath = Join-Path $script:ControllerAiDir "signoff-baseline.json"
$script:ClientsExamplePath = Join-Path $script:ControllerAiDir "clients.example.json"

$script:AiDir = Join-Path $script:RepoRoot ".ai"
$script:HistoryDir = Join-Path $script:AiDir "history"
$script:BlackboardPath = Join-Path $script:AiDir "blackboard.md"
$script:SavedDir = if (Test-NetworkBoardPath $script:BlackboardPath) { Join-Path $script:ControllerAiDir "saved" } else { Join-Path $script:AiDir "saved" }
$script:ExamplePath = Join-Path $script:AiDir "blackboard.example.md"

foreach ($dir in @($script:ControllerAiDir, $script:AiDir, $script:HistoryDir, $script:SavedDir)) {
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
}

$win32Type = @"
using System;
using System.Runtime.InteropServices;
using System.Diagnostics;
using System.Text;

public class WinHelper {
    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    public static extern bool SetCursorPos(int X, int Y);

    [DllImport("user32.dll")]
    public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT {
        public int X;
        public int Y;
    }

    [DllImport("user32.dll")]
    public static extern IntPtr WindowFromPoint(POINT Point);

    [DllImport("user32.dll")]
    public static extern IntPtr GetAncestor(IntPtr hwnd, uint gaFlags);

    public const uint GA_ROOT = 2;
    public static string LastError = "";

    public const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    public const uint MOUSEEVENTF_LEFTUP = 0x0004;

    public static IntPtr LastHwnd = IntPtr.Zero;

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    public static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentThreadId();

    [DllImport("user32.dll")]
    public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Auto, SetLastError = true)]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    public const int SW_RESTORE = 9;
    public const int SW_SHOW = 5;
    public const byte VK_MENU = 0x12;
    public const uint KEYEVENTF_KEYUP = 0x0002;

    public static bool ClickLowerComposer(IntPtr hWnd) {
        return ClickLowerComposer(hWnd, 72, 35);
    }

    public static bool ClickLowerComposer(IntPtr hWnd, int yFromBottom, int widthPercent) {
        LastError = "";
        if (hWnd == IntPtr.Zero) { LastError = "null window handle"; return false; }
        RECT r;
        if (!GetWindowRect(hWnd, out r)) { LastError = "GetWindowRect failed"; return false; }
        int width = r.Right - r.Left;
        int height = r.Bottom - r.Top;
        if (width < 80 || height < 80) { LastError = "window too small (" + width + "x" + height + ")"; return false; }
        if (widthPercent < 5) widthPercent = 5;
        if (widthPercent > 95) widthPercent = 95;
        if (yFromBottom < 24) yFromBottom = 24;
        int x = r.Left + (width * widthPercent / 100);
        int y = r.Bottom - yFromBottom;
        POINT pt;
        pt.X = x;
        pt.Y = y;
        IntPtr hit = WindowFromPoint(pt);
        IntPtr hitRoot = (hit != IntPtr.Zero) ? GetAncestor(hit, GA_ROOT) : IntPtr.Zero;
        if (hit != hWnd && hitRoot != hWnd) {
            LastError = "click point (" + x + "," + y + ") occluded by another window";
            return false;
        }
        SetCursorPos(x, y);
        mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, UIntPtr.Zero);
        mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, UIntPtr.Zero);
        return true;
    }

    public static bool ForceForeground(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return false;
        LastHwnd = hWnd;
        if (IsIconic(hWnd)) {
            ShowWindow(hWnd, SW_RESTORE);
        } else {
            ShowWindow(hWnd, SW_SHOW);
        }
        IntPtr fgWnd = GetForegroundWindow();
        uint pid = 0;
        uint fgThread = GetWindowThreadProcessId(fgWnd, out pid);
        uint curThread = GetCurrentThreadId();
        if (fgThread != curThread && fgThread != 0) {
            AttachThreadInput(curThread, fgThread, true);
        }
        keybd_event(VK_MENU, 0, 0, UIntPtr.Zero);
        keybd_event(VK_MENU, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
        bool res = SetForegroundWindow(hWnd);
        if (fgThread != curThread && fgThread != 0) {
            AttachThreadInput(curThread, fgThread, false);
        }
        return res;
    }

    public static bool FocusProcess(string nameOrTitlePattern) {
        Process[] processes = Process.GetProcesses();
        for (int i = 0; i < processes.Length; i++) {
            Process p = processes[i];
            try {
                if (p.ProcessName.IndexOf(nameOrTitlePattern, StringComparison.OrdinalIgnoreCase) >= 0) {
                    if (p.MainWindowHandle != IntPtr.Zero) {
                        return ForceForeground(p.MainWindowHandle);
                    }
                }
            } catch {}
        }
        IntPtr foundWnd = IntPtr.Zero;
        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam) {
            if (!IsWindowVisible(hWnd)) return true;
            StringBuilder sb = new StringBuilder(256);
            GetWindowText(hWnd, sb, 256);
            string title = sb.ToString();
            if (!string.IsNullOrEmpty(title) && title.IndexOf(nameOrTitlePattern, StringComparison.OrdinalIgnoreCase) >= 0) {
                foundWnd = hWnd;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        if (foundWnd != IntPtr.Zero) {
            return ForceForeground(foundWnd);
        }
        return false;
    }
}
"@
if (-not ([System.Management.Automation.PSTypeName]"WinHelper").Type) {
    Add-Type -TypeDefinition $win32Type
}

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Dual-Session Blackboard Controller"
        Height="850" Width="1040"
        MinHeight="750" MinWidth="960"
        WindowStartupLocation="CenterScreen"
        Background="#181825" Foreground="#CDD6F4"
        FontFamily="Segoe UI">
    <Window.Resources>
        <Style TargetType="TextBlock">
            <Setter Property="Foreground" Value="#CDD6F4"/>
        </Style>
        <Style TargetType="TextBox">
            <Setter Property="Background" Value="#1E1E2E"/>
            <Setter Property="Foreground" Value="#CDD6F4"/>
            <Setter Property="BorderBrush" Value="#45475A"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="6,4"/>
            <Setter Property="FontFamily" Value="Consolas"/>
            <Setter Property="FontSize" Value="12"/>
        </Style>
        <Style TargetType="ComboBox">
            <Setter Property="Background" Value="#E6E9EF"/>
            <Setter Property="Foreground" Value="#11111B"/>
            <Setter Property="BorderBrush" Value="#89B4FA"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="8,4"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
        </Style>
        <Style TargetType="ComboBoxItem">
            <Setter Property="Background" Value="#F2F4F8"/>
            <Setter Property="Foreground" Value="#11111B"/>
            <Setter Property="Padding" Value="8,5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="FontSize" Value="12"/>
            <Style.Triggers>
                <Trigger Property="IsHighlighted" Value="True">
                    <Setter Property="Background" Value="#BAC2DE"/>
                    <Setter Property="Foreground" Value="#0F172A"/>
                </Trigger>
                <Trigger Property="IsSelected" Value="True">
                    <Setter Property="Background" Value="#A6E3A1"/>
                    <Setter Property="Foreground" Value="#11111B"/>
                </Trigger>
            </Style.Triggers>
        </Style>
        <Style TargetType="Button">
            <Setter Property="Background" Value="#313244"/>
            <Setter Property="Foreground" Value="#CDD6F4"/>
            <Setter Property="BorderBrush" Value="#45475A"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="10,4"/>
            <Setter Property="Cursor" Value="Hand"/>
        </Style>
        <Style TargetType="RadioButton">
            <Setter Property="Foreground" Value="#CDD6F4"/>
            <Setter Property="Margin" Value="0,0,12,0"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
        </Style>
        <Style TargetType="CheckBox">
            <Setter Property="Foreground" Value="#CDD6F4"/>
            <Setter Property="Margin" Value="0,0,12,0"/>
        </Style>
    </Window.Resources>
    <Grid Margin="12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/> <!-- 0: Header & Presets -->
            <RowDefinition Height="Auto"/> <!-- 1: Stoplight & Phase -->
            <RowDefinition Height="Auto"/> <!-- 2: Roles & Issue Tracker -->
            <RowDefinition Height="*" MinHeight="120"/> <!-- 3: Objective, Alignment & Human Steering Notes -->
            <RowDefinition Height="Auto"/> <!-- 4: Resize grip between the notes area and the response panes -->
            <RowDefinition Height="*" MinHeight="240"/> <!-- 5: Cursor | Gemini last-response panes -->
            <RowDefinition Height="Auto"/> <!-- 6: Agent Kickoff & Re-prompting -->
            <RowDefinition Height="Auto"/> <!-- 7: Actions -->
            <RowDefinition Height="Auto"/> <!-- 8: Status -->
        </Grid.RowDefinitions>

        <!-- 0: Header Bar & Synced Phase Controls Pair -->
        <Grid Grid.Row="0" Margin="0,0,0,10">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>

            <!-- Phase Control Pair: Phase Presets & Current Phase -->
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <TextBlock Text="⚡ Task Preset:" FontWeight="Bold" FontSize="11" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,6,0"/>
                <ComboBox Name="cbPresets" Width="150" SelectedIndex="0" Margin="0,0,10,0" ToolTip="Task preset sets which phase badges are on. It does not assign roles.">
                    <ComboBoxItem Content="Full" Tag="Full" ToolTip="Phases on: pitch, discuss, plan, implement, review, test, debrief"/>
                    <ComboBoxItem Content="Hotfix" Tag="Hotfix" ToolTip="Phases on: implement, test, debrief"/>
                    <ComboBoxItem Content="Docs" Tag="Docs" ToolTip="Phases on: discuss, implement, test, debrief"/>
                    <ComboBoxItem Content="Refactor" Tag="Refactor" ToolTip="Phases on: discuss, plan, implement, review, test, debrief"/>
                    <ComboBoxItem Content="RFC" Tag="RFC" ToolTip="Phases on: pitch, discuss, debrief"/>
                </ComboBox>
                <TextBlock Text="📍 Current Phase:" FontWeight="Bold" FontSize="11" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,6,0"/>
                <ComboBox Name="cbPhase" Width="175" SelectedIndex="0" ToolTip="Current project workflow phase step">
                    <ComboBoxItem Content="ready (Waiting for Objective)"/>
                    <ComboBoxItem Content="pitch (Proposals &amp; Ideas)"/>
                    <ComboBoxItem Content="discuss (Discussion &amp; Debate)"/>
                    <ComboBoxItem Content="plan (Architecture &amp; Design)"/>
                    <ComboBoxItem Content="implement (Active Coding)"/>
                    <ComboBoxItem Content="review (Audit &amp; Verification)"/>
                    <ComboBoxItem Content="test (Verify scripts/UI)"/>
                    <ComboBoxItem Content="debrief (Post-run Review)"/>
                    <ComboBoxItem Content="reconcile (Disagreement turns)"/>
                </ComboBox>
            </StackPanel>

            <!-- Active Turn Badge, Relaunch, Update Buttons & Tooltip/Audio Toggles -->
            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                <CheckBox Name="chkEnableTooltips" Content="💡 Tooltips" IsChecked="True" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,10,0"/>
                <CheckBox Name="chkAudioCue" Content="🔔 Sound" IsChecked="False" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,10,0" ToolTip="Play subtle audio chime when an agent responds or changes turn (default off)"/>
                <CheckBox Name="chkShowObjective" Content="Objective" IsChecked="True" Foreground="#BAC2DE" Margin="0,0,6,0"/>
                <CheckBox Name="chkShowAlignment" Content="Alignment" IsChecked="True" Foreground="#BAC2DE" Margin="0,0,6,0"/>
                <CheckBox Name="chkShowNotes" Content="Notes" IsChecked="True" Foreground="#BAC2DE" Margin="0,0,6,0"/>
                <CheckBox Name="chkShowResponses" Content="Responses" IsChecked="True" Foreground="#BAC2DE" Margin="0,0,6,0"/>
                <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,8,0">
                    <TextBlock Text="⚡ Auto Step:" FontWeight="Bold" FontSize="11" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,4,0"/>
                    <ComboBox Name="cbAutoStepMode" Width="130" SelectedIndex="0" ToolTip="Auto Step modes: Off (no auto-advance), L1 (Lead only), L2 (Lead + Seat 1), L3 (Lead + both seats).">
                        <ComboBoxItem Content="Off" Tag="Off"/>
                        <ComboBoxItem Content="L1 (Lead)" Tag="L1"/>
                        <ComboBoxItem Content="L2 (Lead + Seat 1)" Tag="L2"/>
                        <ComboBoxItem Content="L3 (Lead + Both)" Tag="L3"/>
                    </ComboBox>
                </StackPanel>
                <Button Name="btnStats" Content="📊 Stats" Background="#313244" Foreground="#F9E2AF" Margin="0,0,8,0" Padding="8,3" ToolTip="Open the per-seat stats window"/>
                <Button Name="btnUpdateController" Content="🔄 Update App" Background="#313244" Foreground="#89B4FA" Margin="0,0,4,0" Padding="8,3" FontWeight="SemiBold"/>
                <Button Name="btnRelaunch" Content="⏭️ Relaunch" Background="#313244" Foreground="#BAC2DE" Margin="0,0,8,0" Padding="8,3"/>
                <Button Name="btnClientIdentity" Content="👤 Set Identity" Background="#313244" Foreground="#F9E2AF" BorderBrush="#F9E2AF" BorderThickness="1" Margin="0,0,8,0" Padding="8,3" FontWeight="SemiBold" ToolTip="Local per-client human identity stored in $HOME\.blackboard\config.json (convenience guard, not authentication)"/>
                <Border Name="badgeTurn" Background="#45475A" CornerRadius="12" Padding="10,3">
                    <TextBlock Name="txtActiveTurn" Text="Human (Lead)" FontWeight="Bold" FontSize="11" Foreground="#A6E3A1"/>
                </Border>
            </StackPanel>
        </Grid>

        <!-- 1: Stoplight Flow Control & Active Board Path -->
        <Border Grid.Row="1" Background="#1E1E2E" CornerRadius="8" Padding="10,8" Margin="0,0,0,8" BorderBrush="#313244" BorderThickness="1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>

                <!-- Stoplight -->
                <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="🚦 Flow Control:" FontWeight="Bold" FontSize="12" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,12,0"/>
                    <RadioButton Name="rbGo" Content="🟢 GO" IsChecked="True" Foreground="#A6E3A1" VerticalAlignment="Center" ToolTip="Normal execution"/>
                    <RadioButton Name="rbPause" Content="🟡 PAUSE" Foreground="#F9E2AF" VerticalAlignment="Center" ToolTip="Wait for human input/review"/>
                    <RadioButton Name="rbStop" Content="🔴 ALL STOP" Foreground="#F38BA8" VerticalAlignment="Center" ToolTip="Emergency freeze"/>
                </StackPanel>

                <!-- Board Path Info Box -->
                <Border Grid.Column="1" Background="#11111B" CornerRadius="4" Padding="6,2" Margin="10,0,0,0" BorderBrush="#313244" BorderThickness="1" VerticalAlignment="Center" HorizontalAlignment="Right">
                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                        <TextBlock Text="📋 Board: " FontSize="11" FontWeight="SemiBold" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,4,0"/>
                        <ComboBox Name="cbRecentBoards" Width="145" Margin="0,0,6,0" ToolTip="Recent project boards (Select to switch)"/>
                        <TextBlock Name="txtBoardPath" Text="" FontSize="10" Foreground="#89B4FA" FontFamily="Consolas, monospace" VerticalAlignment="Center" ToolTip="Active Blackboard.md path (Click to copy)" Cursor="Hand" Margin="0,0,6,0"/>
                        <Border Name="bdrFallbackBadge" Visibility="Collapsed" Background="#F9E2AF" CornerRadius="3" Padding="5,1" Margin="0,0,5,0" VerticalAlignment="Center" ToolTip="Running on the project's local fallback copy">
                            <TextBlock Text="⚠ FALLBACK" FontSize="9" FontWeight="Bold" Foreground="#1E1E2E"/>
                        </Border>
                        <Button Name="btnSwitchBoardSource" Content="⇄ Use Fallback" Visibility="Collapsed" FontSize="10" Padding="5,1" Margin="0,0,3,0" Background="#45475A" Foreground="#F9E2AF" FontWeight="SemiBold" ToolTip="Switch between primary and fallback board locations"/>
                        <Button Name="btnNewBoard" Content="➕ New Project Board" FontSize="10" Padding="5,1" Margin="0,0,3,0" Background="#313244" Foreground="#A6E3A1" FontWeight="SemiBold" ToolTip="Ask for a folder, create .ai/blackboard.md, and carry the current objective"/>
                        <Button Name="btnAdoptFolder" Content="Adopt" FontSize="10" Padding="5,1" Margin="0,0,3,0" Background="#313244" Foreground="#A6E3A1" ToolTip="Register a folder. An existing board is opened unchanged."/>
                        <Button Name="btnSwitchBoard" Content="📂 Browse" FontSize="10" Padding="5,1" Margin="0,0,3,0" Background="#313244" Foreground="#BAC2DE" ToolTip="Browse to select an existing blackboard.md file"/>
                        <Button Name="btnReloadBoard" Content="🔄 Refresh" FontSize="10" Padding="5,1" Margin="0,0,0,0" Background="#313244" Foreground="#89B4FA" FontWeight="SemiBold" ToolTip="Reload the blackboard from disk (F5). If the form is dirty, confirm first. Disk wins."/>
                    </StackPanel>
                </Border>
            </Grid>
        </Border>

        <!-- 2: Agent Roles, Sign-off, & Issue Tracker Card -->
        <Border Grid.Row="2" Background="#1E1E2E" CornerRadius="8" Padding="10,8" Margin="0,0,0,8" BorderBrush="#313244" BorderThickness="1">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="1.2*"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>

                <!-- AI 1 Role + AI Count Selector -->
                <StackPanel Grid.Row="0" Grid.Column="0" Margin="0,0,6,0">
                    <StackPanel Orientation="Horizontal" Margin="0,0,0,3">
                        <TextBlock Name="lblAiCount" Text="AIs:" FontSize="10" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,4,0"/>
                        <ComboBox Name="cbAiCount" Width="42" SelectedIndex="1" FontSize="10" Padding="4,0" ToolTip="Number of active AI seats (1 to 4, default 2). Lowering deactivates higher seats without deleting scratchpad notes.">
                            <ComboBoxItem Content="1"/>
                            <ComboBoxItem Content="2"/>
                            <ComboBoxItem Content="3"/>
                            <ComboBoxItem Content="4"/>
                        </ComboBox>
                    </StackPanel>
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Name="lblSeat1Role" Text="AI 1 Role" FontWeight="Bold" FontSize="11" Foreground="#89B4FA" VerticalAlignment="Center" Margin="0,0,8,0"/>
                        <StackPanel Grid.Column="1">
                            <ComboBox Name="cbSeat1Client" Width="110" Margin="0,0,0,3" Padding="4,2" FontSize="11" FontWeight="SemiBold" ToolTip="Select AI Client / IDE profile for Seat 1"/>
                            <ComboBox Name="cbCursorRole" Width="110" SelectedIndex="5">
                                <ComboBoxItem Content="implement"/>
                                <ComboBoxItem Content="review"/>
                                <ComboBoxItem Content="advise"/>
                                <ComboBoxItem Content="inventory"/>
                                <ComboBoxItem Content="plan"/>
                                <ComboBoxItem Content="idle"/>
                                <ComboBoxItem Content="none"/>
                            </ComboBox>
                        </StackPanel>
                    </Grid>
                </StackPanel>

                <StackPanel Grid.Row="0" Grid.Column="1" Margin="6,0" VerticalAlignment="Center">
                    <TextBlock Text="Implementation Scope" FontWeight="Bold" FontSize="11" Foreground="#CBA6F7" Margin="0,0,0,4"/>
                    <ComboBox Name="cbImplementMode" Width="160" SelectedIndex="0">
                        <ComboBoxItem Content="Code" ToolTip="Edits tracked files in the target repo."/>
                        <ComboBoxItem Content="Submit GitHub Issues" ToolTip="Files GitHub issues and does not edit tracked files."/>
                    </ComboBox>
                </StackPanel>

                <!-- AI 2 Role -->
                <StackPanel Name="panelSeat2Role" Grid.Row="0" Grid.Column="2" Margin="6,0,6,0" VerticalAlignment="Bottom">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Name="lblSeat2Role" Text="AI 2 Role" FontWeight="Bold" FontSize="11" Foreground="#A6E3A1" VerticalAlignment="Center" Margin="0,0,8,0"/>
                        <StackPanel Grid.Column="1">
                            <ComboBox Name="cbSeat2Client" Width="110" Margin="0,0,0,3" Padding="4,2" FontSize="11" FontWeight="SemiBold" ToolTip="Select AI Client / IDE profile for Seat 2"/>
                            <ComboBox Name="cbGeminiRole" Width="110" SelectedIndex="5">
                                <ComboBoxItem Content="review"/>
                                <ComboBoxItem Content="implement"/>
                                <ComboBoxItem Content="advise"/>
                                <ComboBoxItem Content="inventory"/>
                                <ComboBoxItem Content="plan"/>
                                <ComboBoxItem Content="idle"/>
                                <ComboBoxItem Content="none"/>
                            </ComboBox>
                        </StackPanel>
                    </Grid>
                </StackPanel>

                <!-- AI 3 & AI 4 Roles (collapsed when aiCount <= 2) -->
                <StackPanel Name="panelSeat3Role" Grid.Row="1" Grid.Column="0" Margin="0,6,6,0" Visibility="Collapsed">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Name="lblSeat3Role" Text="AI 3 Role" FontWeight="Bold" FontSize="11" Foreground="#F9E2AF" VerticalAlignment="Center" Margin="0,0,8,0"/>
                        <StackPanel Grid.Column="1">
                            <ComboBox Name="cbSeat3Client" Width="110" Margin="0,0,0,3" Padding="4,2" FontSize="11" FontWeight="SemiBold" ToolTip="Select AI Client / IDE profile for Seat 3"/>
                            <ComboBox Name="cbSeat3Role" Width="110" SelectedIndex="5">
                                <ComboBoxItem Content="implement"/>
                                <ComboBoxItem Content="review"/>
                                <ComboBoxItem Content="advise"/>
                                <ComboBoxItem Content="inventory"/>
                                <ComboBoxItem Content="plan"/>
                                <ComboBoxItem Content="idle"/>
                                <ComboBoxItem Content="none"/>
                            </ComboBox>
                        </StackPanel>
                    </Grid>
                </StackPanel>

                <StackPanel Name="panelSeat4Role" Grid.Row="1" Grid.Column="2" Margin="6,6,6,0" Visibility="Collapsed">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Name="lblSeat4Role" Text="AI 4 Role" FontWeight="Bold" FontSize="11" Foreground="#CBA6F7" VerticalAlignment="Center" Margin="0,0,8,0"/>
                        <StackPanel Grid.Column="1">
                            <ComboBox Name="cbSeat4Client" Width="110" Margin="0,0,0,3" Padding="4,2" FontSize="11" FontWeight="SemiBold" ToolTip="Select AI Client / IDE profile for Seat 4"/>
                            <ComboBox Name="cbSeat4Role" Width="110" SelectedIndex="5">
                                <ComboBoxItem Content="implement"/>
                                <ComboBoxItem Content="review"/>
                                <ComboBoxItem Content="advise"/>
                                <ComboBoxItem Content="inventory"/>
                                <ComboBoxItem Content="plan"/>
                                <ComboBoxItem Content="idle"/>
                                <ComboBoxItem Content="none"/>
                            </ComboBox>
                        </StackPanel>
                    </Grid>
                </StackPanel>

                <!-- Completion Sign-offs -->
                <StackPanel Grid.Column="3" Margin="6,0,6,0">
                    <StackPanel Orientation="Horizontal" Margin="0,0,0,3">
                        <TextBlock Text="Project Sign-off" FontWeight="Bold" FontSize="11" Foreground="#F9E2AF" VerticalAlignment="Center" Margin="0,0,8,0"/>
                        <Button Name="btnJoinRequests" Content="📨 Join (0)" Visibility="Collapsed" Background="#313244" Foreground="#F9E2AF" BorderBrush="#F9E2AF" BorderThickness="1" FontSize="10" Padding="5,0" Margin="0,0,6,0" ToolTip="Review pending join requests from new human clients"/>
                        <Button Name="btnHumanProposals" Content="📝 Proposals (0)" Visibility="Collapsed" Background="#313244" Foreground="#F9E2AF" BorderBrush="#F9E2AF" BorderThickness="1" FontSize="10" Padding="5,0" Margin="0,0,6,0" ToolTip="Review pending prompt and steering-note proposals from human co-reviewers"/>
                        <TextBlock Name="lblHumanCount" Text="Humans:" Visibility="Collapsed" FontSize="10" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,4,0"/>
                        <ComboBox Name="cbHumanCount" Visibility="Collapsed" Width="42" SelectedIndex="0" FontSize="10" Padding="4,0" ToolTip="Total human participants (managed via Lead-approved join requests).">
                            <ComboBoxItem Content="1"/>
                            <ComboBoxItem Content="2"/>
                            <ComboBoxItem Content="3"/>
                            <ComboBoxItem Content="4"/>
                        </ComboBox>
                    </StackPanel>
                    <WrapPanel Orientation="Horizontal" Margin="0,2,0,0">
                        <CheckBox Name="chkSignHuman" Content="Human" Margin="0,0,3,2" ToolTip="Human stays required for Close Project"/>
                        <Button Name="btnHuman1" Content="👑" Background="#313244" Foreground="#F9E2AF" Padding="4,0" FontSize="10" Margin="0,0,6,2" ToolTip="Rename Human (Lead)"/>
                        <CheckBox Name="chkSignHuman2" Content="H2" Visibility="Collapsed" Margin="0,0,3,2" ToolTip="Human 2 Co-Reviewer sign-off"/>
                        <Button Name="btnHuman2" Content="👥 H2" Visibility="Collapsed" Background="#313244" Foreground="#CBA6F7" Padding="4,0" FontSize="10" Margin="0,0,6,2" ToolTip="Human 2 Co-Reviewer: edit notes, propose a prompt or steering note for Lead approval, rename, sign off, remove, or pause/stop"/>
                        <CheckBox Name="chkSignHuman3" Content="H3" Visibility="Collapsed" Margin="0,0,3,2" ToolTip="Human 3 Co-Reviewer sign-off"/>
                        <Button Name="btnHuman3" Content="👥 H3" Visibility="Collapsed" Background="#313244" Foreground="#CBA6F7" Padding="4,0" FontSize="10" Margin="0,0,6,2" ToolTip="Human 3 Co-Reviewer: edit notes, propose a prompt or steering note for Lead approval, rename, sign off, remove, or pause/stop"/>
                        <CheckBox Name="chkSignHuman4" Content="H4" Visibility="Collapsed" Margin="0,0,3,2" ToolTip="Human 4 Co-Reviewer sign-off"/>
                        <Button Name="btnHuman4" Content="👥 H4" Visibility="Collapsed" Background="#313244" Foreground="#CBA6F7" Padding="4,0" FontSize="10" Margin="0,0,6,2" ToolTip="Human 4 Co-Reviewer: edit notes, propose a prompt or steering note for Lead approval, rename, sign off, remove, or pause/stop"/>
                        <CheckBox Name="chkSignCursor" Content="AI 1" Margin="0,0,4,2"/>
                        <CheckBox Name="chkGateSeat1" Content="Gate" IsChecked="True" Margin="0,0,6,2" ToolTip="Seat 1 counts toward sign-off"/>
                        <CheckBox Name="chkSignGemini" Content="AI 2" Margin="0,0,4,2"/>
                        <CheckBox Name="chkGateSeat2" Content="Gate" IsChecked="True" Margin="0,0,4,2" ToolTip="Seat 2 counts toward sign-off"/>
                        <CheckBox Name="chkSignSeat3" Content="AI 3" Visibility="Collapsed" Margin="0,0,4,2"/>
                        <CheckBox Name="chkGateSeat3" Content="Gate" IsChecked="True" Visibility="Collapsed" Margin="0,0,6,2" ToolTip="Seat 3 counts toward sign-off"/>
                        <CheckBox Name="chkSignSeat4" Content="AI 4" Visibility="Collapsed" Margin="0,0,4,2"/>
                        <CheckBox Name="chkGateSeat4" Content="Gate" IsChecked="True" Visibility="Collapsed" Margin="0,0,4,2" ToolTip="Seat 4 counts toward sign-off"/>
                    </WrapPanel>
                    <TextBlock Name="txtGitStatusSummary" Text="Git: clean" FontSize="10" Foreground="#A6ADC8" Margin="0,2,0,0" ToolTip="Read-only git status for active repository"/>
                </StackPanel>

                <!-- GitHub Issue Tracker -->
                <StackPanel Grid.Column="4" Margin="6,0,0,0">
                    <TextBlock Text="GitHub Issue #" FontWeight="Bold" FontSize="11" Foreground="#BAC2DE" Margin="0,0,0,4"/>
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBox Name="txtIssueNum" Text="" VerticalContentAlignment="Center"/>
                        <Button Name="btnFetchIssue" Grid.Column="1" Content="🔍" Margin="4,0,0,0" Padding="5,2" ToolTip="Fetch Issue info via gh CLI"/>
                        <Button Name="btnNewIssue" Grid.Column="2" Content="➕" Margin="2,0,0,0" Padding="5,2" ToolTip="Create new issue on GitHub"/>
                    </Grid>
                    <TextBlock Name="txtIssueTitle" Text="" FontSize="10" Foreground="#A6ADC8" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- 3: Objective, Alignment & Human Steering Notes -->
        <Grid Grid.Row="3" Margin="0,0,0,10">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <!-- Objective & Prompt -->
            <Border Name="borderObjective" Grid.Column="0" Background="#1E1E2E" CornerRadius="8" Padding="10" Margin="0,0,4,0" BorderBrush="#313244" BorderThickness="1" VerticalAlignment="Stretch">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <TextBlock Grid.Row="0" Text="📝 CURRENT OBJECTIVE &amp; PROMPT" FontWeight="Bold" FontSize="11" Foreground="#89B4FA" Margin="0,0,0,6"/>
                    <Grid Grid.Row="1" Margin="0,0,0,6">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBox Name="txtNewObjectiveItem" Grid.Column="0" ToolTip="Enter a single objective/issue to append as next HUMn item" Height="24" Padding="4,2" Margin="0,0,4,0"/>
                        <Button Name="btnSubmitObjectiveItem" Grid.Column="1" Content="➕ Add" Background="#313244" Foreground="#89B4FA" FontWeight="SemiBold" Padding="8,2" FontSize="10" ToolTip="Append issue to Current Objective with next HUMn code"/>
                    </Grid>
                    <TextBox Name="txtPrompt" Grid.Row="2" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                             MinHeight="64" VerticalAlignment="Stretch"
                             Text="Implement proposed quality-of-life and automation enhancements to the Dual-Session Blackboard Controller."/>
                </Grid>
            </Border>

            <!-- Alignment & Constraints -->
            <Border Name="borderAlignment" Grid.Column="1" Background="#1E1E2E" CornerRadius="8" Padding="10" Margin="4,0,4,0" BorderBrush="#313244" BorderThickness="1" VerticalAlignment="Stretch">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <TextBlock Grid.Row="0" Text="🤝 ALIGNMENT &amp; DECISIONS" FontWeight="Bold" FontSize="11" Foreground="#A6E3A1" Margin="0,0,0,6"/>
                    <TextBox Name="txtAlignment" Grid.Row="1" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                             MinHeight="64" VerticalAlignment="Stretch"
                             Text="- Follow Windows WPF / PowerShell standards.&#x0a;- Maintain safety guard: max 1 implement agent.&#x0a;- Ephemeral snapshots in .ai/history/."/>
                    <TextBlock Grid.Row="2" Text="Bug / disagreement" FontSize="10" Foreground="#F38BA8" Margin="0,6,0,2"/>
                    <TextBox Name="txtBugs" Grid.Row="3" AcceptsReturn="True" TextWrapping="Wrap" MinHeight="36" Margin="0,0,0,0" ToolTip="Bugs and disagreements. A disagreement jumps to reconcile when Auto Step is on."/>
                    <StackPanel Grid.Row="4" Orientation="Horizontal" Margin="0,6,0,0">
                        <TextBox Name="txtItemCode" Width="88" Margin="0,0,4,0" ToolTip="Item code such as CUR1 or ANT1. Click a colored code to fill this box."/>
                        <Button Name="btnPromoteCode" Content="Promote" Margin="0,0,4,0" Padding="8,2" ToolTip="Add this code's suggestion to Alignment if it is not already there"/>
                        <Button Name="btnDemoteCode" Content="Demote" Padding="8,2" ToolTip="Remove this code from Alignment"/>
                    </StackPanel>
                </Grid>
            </Border>

            <!-- Human (Lead) Steering Notes -->
            <Border Name="borderNotes" Grid.Column="2" Background="#1E1E2E" CornerRadius="8" Padding="10" Margin="4,0,0,0" BorderBrush="#313244" BorderThickness="1" VerticalAlignment="Stretch">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Grid Grid.Row="0" Margin="0,0,0,6">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <TextBlock Text="👑 HUMAN STEERING NOTES" FontWeight="Bold" FontSize="11" Foreground="#F9E2AF" VerticalAlignment="Center"/>
                            <Border Name="badgeHumanNotesName" Background="#313244" BorderBrush="#F9E2AF" BorderThickness="1" CornerRadius="4" Padding="5,1" Margin="6,0,0,0" VerticalAlignment="Center">
                                <TextBlock Name="lblHumanNotesBadge" Text="Human" FontSize="10" FontWeight="SemiBold" Foreground="#F9E2AF"/>
                            </Border>
                        </StackPanel>
                        <Button Grid.Column="1" Name="btnPromoteNotes" Content="📝 Promote to Prompt" Background="#313244" Foreground="#F9E2AF" Padding="6,2" FontSize="10" ToolTip="Draft a Prompt from these steering notes (requires confirmation before replacing Current Objective)"/>
                    </Grid>
                    <Grid Grid.Row="1" Margin="0,0,0,6">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBox Name="txtNewNoteItem" Grid.Column="0" Height="24" Padding="4,2" Margin="0,0,4,0" ToolTip="Append one steering note. No item code."/>
                        <Button Name="btnSubmitNoteItem" Grid.Column="1" Content="➕ Add" Background="#313244" Foreground="#F9E2AF" FontWeight="SemiBold" Padding="8,2" FontSize="10"/>
                    </Grid>
                    <TextBox Name="txtHumanNotes" Grid.Row="2" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                             MinHeight="64" VerticalAlignment="Stretch"
                             Text="- Active steering notes."/>
                </Grid>
            </Border>
        </Grid>

        <!-- 4: AI 1 | AI 2 last-response panes (#23) -->
        <GridSplitter Grid.Row="4" Height="6" HorizontalAlignment="Stretch" VerticalAlignment="Center" Background="#313244" ResizeBehavior="PreviousAndNext" ResizeDirection="Rows" Margin="0,2,0,2" ToolTip="Drag to resize the notes area and the response panes"/>

        <Grid Name="gridResponses" Grid.Row="5" Margin="0,0,0,8">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <GridSplitter Grid.Column="1" Width="6" HorizontalAlignment="Center" VerticalAlignment="Stretch" Background="#313244" ResizeBehavior="PreviousAndNext" ResizeDirection="Columns" ToolTip="Drag to resize the two response panes"/>
            <Border Grid.Column="0" Background="#181825" CornerRadius="8" Padding="10" Margin="0,0,4,0" BorderBrush="#313244" BorderThickness="1" VerticalAlignment="Stretch">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Grid Grid.Row="0" Margin="0,0,0,6">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Name="lblSeat1Pane" Grid.Column="0" Text="💠 AI 1 LAST RESPONSE" FontWeight="Bold" FontSize="11" Foreground="#89B4FA" VerticalAlignment="Center"/>
                        <Button Grid.Column="1" Name="btnPromoteSeat1" Content="🤝 Promote to Alignment" Background="#313244" Foreground="#A6E3A1" Padding="6,2" FontSize="10" FontWeight="SemiBold" ToolTip="Promote selected text or latest proposal bullet from Seat 1 into Alignment"/>
                    </Grid>
                    <RichTextBox Name="rtbCursorLast" Grid.Row="1" IsReadOnly="True" IsTabStop="False" IsUndoEnabled="False"
                             MinHeight="120" VerticalAlignment="Stretch"
                             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"
                             Background="#11111B" Foreground="#CDD6F4" BorderThickness="0" Padding="8,6"
                             FontFamily="Segoe UI" FontSize="13"/>
                </Grid>
            </Border>
            <Border Grid.Column="2" Background="#181825" CornerRadius="8" Padding="10" Margin="4,0,0,0" BorderBrush="#313244" BorderThickness="1" VerticalAlignment="Stretch">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Grid Grid.Row="0" Margin="0,0,0,6">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Name="lblSeat2Pane" Grid.Column="0" Text="🪐 AI 2 LAST RESPONSE" FontWeight="Bold" FontSize="11" Foreground="#A6E3A1" VerticalAlignment="Center"/>
                        <Button Grid.Column="1" Name="btnPromoteSeat2" Content="🤝 Promote to Alignment" Background="#313244" Foreground="#A6E3A1" Padding="6,2" FontSize="10" FontWeight="SemiBold" ToolTip="Promote selected text or latest proposal bullet from Seat 2 into Alignment"/>
                    </Grid>
                    <RichTextBox Name="rtbGeminiLast" Grid.Row="1" IsReadOnly="True" IsTabStop="False" IsUndoEnabled="False"
                             MinHeight="120" VerticalAlignment="Stretch"
                             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"
                             Background="#11111B" Foreground="#CDD6F4" BorderThickness="0" Padding="8,6"
                             FontFamily="Segoe UI" FontSize="13"/>
                </Grid>
            </Border>
        </Grid>

        <!-- 5: Agent Kickoff & Prompt Automation Card -->
        <Border Grid.Row="6" Background="#1E1E2E" CornerRadius="8" Padding="10,8" Margin="0,0,0,8" BorderBrush="#313244" BorderThickness="1">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>

                <!-- Row 0 Left: Kickoff Controls -->
                <StackPanel Grid.Row="0" Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="🚀 Kickoff:" FontWeight="Bold" FontSize="11" Foreground="#A6E3A1" VerticalAlignment="Center" Margin="0,0,6,0"/>
                    <ComboBox Name="cbKickoffTarget" Width="105" SelectedIndex="4" Margin="0,0,6,0" ToolTip="Select kickoff recipient target (active AI seat or Both/All)">
                        <ComboBoxItem Name="cbiKickoffSeat1" Content="AI 1" Tag="Seat1"/>
                        <ComboBoxItem Name="cbiKickoffSeat2" Content="AI 2" Tag="Seat2"/>
                        <ComboBoxItem Name="cbiKickoffSeat3" Content="AI 3" Tag="Seat3" Visibility="Collapsed"/>
                        <ComboBoxItem Name="cbiKickoffSeat4" Content="AI 4" Tag="Seat4" Visibility="Collapsed"/>
                        <ComboBoxItem Name="cbiKickoffBoth" Content="Both" Tag="Both"/>
                    </ComboBox>
                    <CheckBox Name="chkAutoSwitchSeat" Content="⇄ Auto-Switch" IsChecked="False" Foreground="#BAC2DE" VerticalAlignment="Center" Margin="0,0,6,0" ToolTip="When on, automatically switches kickoff target between Seat 1 and Seat 2 after each prompt copy/send. Inactive when target is Both."/>
                    <Button Name="btnSendKickoffPrompt" Content="Send (best-effort)" Background="#313244" Foreground="#BAC2DE" Margin="0,0,4,0" ToolTip="Best-effort only. Focus and SendKeys can miss Electron chats. The prompt is also copied to the clipboard."/>
                    <Button Name="btnCopyKickoffPrompt" Content="📋 Copy Prompt" Background="#89B4FA" Foreground="#11111B" FontWeight="Bold" Margin="0,0,6,0" ToolTip="Canonical handoff. Copy the kickoff prompt to the clipboard."/>
                    <CheckBox Name="chkNewChatKickoff" Content="New Chat" IsChecked="False" VerticalAlignment="Center" Margin="4,0,4,0" Foreground="#A6E3A1" ToolTip="Optional one-shot on Kickoff. Cursor uses Chat: New Chat; Antigravity uses Ctrl+Shift+I then Ctrl+Shift+L; DeepSeek uses its UIA New session button; Hermes uses Ctrl+N. Codex New Chat is unavailable (desktop app limitation; open new chat manually in Codex). Re-prompt never opens a new chat."/>
                    <CheckBox Name="chkDryRunKickoff" Content="Dry run" IsChecked="False" VerticalAlignment="Center" Margin="4,0,4,0" Foreground="#89B4FA" ToolTip="Record the selected kickoff target, New Chat state, and status. Do not copy or send the prompt."/>
                </StackPanel>

                <!-- Center Safety Warning -->
                <TextBlock Name="txtSafetyWarning" Grid.Row="0" Grid.Column="1" Text="" Foreground="#FAB387" FontWeight="Bold" FontSize="11" VerticalAlignment="Center" HorizontalAlignment="Center" TextAlignment="Center"/>

                <!-- Row 0 Right: Re-prompt Buttons -->
                <StackPanel Grid.Row="0" Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="⚡ Re-prompt Sync:" FontWeight="Bold" FontSize="11" Foreground="#F9E2AF" VerticalAlignment="Center" Margin="0,0,6,0"/>
                    <Button Name="btnRepromptCursor" Content="AI 1 (best-effort)" Background="#313244" Margin="0,0,4,0" ToolTip="Best-effort re-prompt for AI 1. Clipboard copy is the reliable handoff."/>
                    <Button Name="btnRepromptGemini" Content="AI 2 (best-effort)" Background="#313244" Margin="0,0,4,0" ToolTip="Best-effort re-prompt for AI 2. Clipboard copy is the reliable handoff."/>
                    <Button Name="btnRepromptBoth" Content="Both (best-effort)" Background="#45475A" Foreground="#F9E2AF" Margin="0,0,6,0" ToolTip="Best-effort re-prompt for both seats. Clipboard copy is the reliable handoff."/>
                    <Button Name="btnCompareNotes" Content="⚖️ Compare Notes" Background="#313244" Foreground="#89B4FA" FontWeight="SemiBold" ToolTip="Send a compare-notes re-prompt to both agents without replacing Objective or Alignment"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- 6: Action Controls -->
        <Grid Grid.Row="7" Margin="0,0,0,8">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>

            <!-- Left Controls: Apply, Close Project, Reset, Text Output -->
            <StackPanel Orientation="Horizontal">
                <Button Name="btnApply" Content="💾 Apply Blackboard" Background="#89B4FA" Foreground="#11111B" FontWeight="Bold" Margin="0,0,6,0" Padding="12,5"/>
                <Button Name="btnCloseProject" Content="🏁 Close Project" Background="#313244" Foreground="#A6E3A1" FontWeight="Bold" Margin="0,0,6,0" Padding="10,5" ToolTip="Audit the target repo git status, confirm tracked files, ff-only push, then archive and idle"/>
                <Button Name="btnReset" Content="🔄 Reset (Auto-Save)" Background="#F38BA8" Foreground="#11111B" FontWeight="Bold" Margin="0,0,6,0" Padding="10,5" ToolTip="Archive the current board to .ai/history, then clear the form for the next task on this same file"/>
                <Button Name="btnViewText" Content="📄 Blackboard Output" Background="#45475A" Foreground="#89B4FA" Margin="0,0,6,0" Padding="8,5" ToolTip="Open separate window showing live blackboard markdown text"/>
                <Button Name="btnViewDiff" Content="🔍 Review Diff" Background="#45475A" Foreground="#A6E3A1" Margin="0,0,6,0" Padding="8,5" ToolTip="Open window showing git diff of uncommitted changes"/>
                <Button Name="btnViewCompare" Content="⚖️ Compare Turns" Background="#45475A" Foreground="#89B4FA" Margin="0,0,6,0" Padding="8,5" ToolTip="Open side-by-side window comparing AI 1 and AI 2 scratchpads"/>
            </StackPanel>

            <!-- Right Controls: History Folder -->
            <Button Name="btnOpenHistory" Grid.Column="1" Content="🕒 Open .ai/history" Background="#313244" Padding="8,5" ToolTip="Open history snapshots directory in Explorer"/>
        </Grid>

        <!-- 7: Status Bar -->
        <Border Grid.Row="8" Background="#11111B" CornerRadius="4" Padding="8,4" Margin="0,2,0,0">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock Name="txtStatus" Text="Ready. Blackboard initialized." FontSize="11" Foreground="#A6ADC8"/>
                <TextBlock Grid.Column="1" Name="txtLastSaved" Text="Last write: -" FontSize="11" Foreground="#6C7086"/>
            </Grid>
        </Border>
    </Grid>
</Window>
"@

$reader = (New-Object System.Xml.XmlNodeReader $xaml)
$window = [System.Windows.Markup.XamlReader]::Load($reader)
$window.Title = "AI Collab Controller - " + $script:AppVersion

$txtBoardPath          = $window.FindName("txtBoardPath")
$bdrFallbackBadge      = $window.FindName("bdrFallbackBadge")
$btnSwitchBoardSource  = $window.FindName("btnSwitchBoardSource")
if ($btnSwitchBoardSource) {
    $btnSwitchBoardSource.add_Click({ Switch-BoardSource })
}
if ($txtBoardPath) {
    $txtBoardPath.Text = $script:BlackboardPath
    $txtBoardPath.Cursor = [System.Windows.Input.Cursors]::Hand
    $txtBoardPath.ToolTip = "Active Blackboard.md path (Click to copy):`n$script:BlackboardPath"
    $txtBoardPath.add_MouseDown({
        try {
            [System.Windows.Clipboard]::SetText($script:BlackboardPath)
            $txtStatus.Text = "Copied blackboard path to clipboard: $script:BlackboardPath"
        } catch {
            $txtStatus.Text = "Failed to copy path: $($_.Exception.Message)"
        }
    })
}

$cbRecentBoards        = $window.FindName("cbRecentBoards")
if ($cbRecentBoards) {
    $cbRecentBoards.add_SelectionChanged({
        if ($script:SuppressBoardSwitch) { return }
        $selectedItem = $cbRecentBoards.SelectedItem
        if ($selectedItem -and $selectedItem.Tag) {
            $target = [string]$selectedItem.Tag
            $isSame = ($script:BlackboardPath -and ((Get-ResolvedFilesystemPath $script:BlackboardPath) -eq (Get-ResolvedFilesystemPath $target)))
            if ($isSame) {
                Reload-ActiveBlackboard
                return
            }
            if (-not (Confirm-DiscardUnsavedEdits -actionName "switching boards")) {
                Populate-RecentBoardsDropdown
                return
            }
            Set-ActiveBlackboardPath -targetPath $target
        }
    })
}

$btnNewBoard           = $window.FindName("btnNewBoard")
$btnAdoptFolder        = $window.FindName("btnAdoptFolder")
if ($btnNewBoard) {
    $btnNewBoard.add_Click({
        try {
            if (-not (Confirm-DiscardUnsavedEdits -actionName "creating a new board")) { return }
            $creatorWasLead = Test-ActiveClientIsLead
            $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
            $fbd.Description = "Select Project / Repository Folder for New Blackboard"
            $fbd.SelectedPath = if (Test-Path $script:RepoRoot) { $script:RepoRoot } else { [Environment]::GetFolderPath("UserProfile") }
            $fbd.ShowNewFolderButton = $true
            if ($fbd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                $chosenFolder = $fbd.SelectedPath
                if ([string]::IsNullOrWhiteSpace($chosenFolder) -or -not (Test-Path $chosenFolder)) { return }
                
                $targetAiDir = Join-Path $chosenFolder ".ai"
                $targetBlackboard = Join-Path $targetAiDir "blackboard.md"
                $targetBoardWasMissing = -not (Test-Path -LiteralPath $targetBlackboard)
                
                if (-not (Test-Path $targetAiDir)) {
                    New-Item -ItemType Directory -Force -Path $targetAiDir | Out-Null
                }
                foreach ($sub in @("history", "saved")) {
                    $subPath = Join-Path $targetAiDir $sub
                    if (-not (Test-Path $subPath)) {
                        New-Item -ItemType Directory -Force -Path $subPath | Out-Null
                    }
                }
                Add-BoardGitignoreRules $chosenFolder | Out-Null

                if (-not (Test-Path $targetBlackboard)) {
                    $templateSource = if (Test-Path $script:ExamplePath) {
                        $script:ExamplePath
                    } elseif (Test-Path (Join-Path $script:ControllerAiDir "blackboard.example.md")) {
                        Join-Path $script:ControllerAiDir "blackboard.example.md"
                    } else {
                        $null
                    }
                    
                    if ($templateSource) {
                        Copy-Item -Path $templateSource -Destination $targetBlackboard -Force
                        Clear-BoardTemplatePlaceholders $targetBlackboard | Out-Null
                    } else {
                        $newSeat1 = [string](Get-Seat1Client)
                        if ([string]::IsNullOrWhiteSpace($newSeat1) -or $newSeat1 -eq "None") { $newSeat1 = "AI 1" }
                        $newSeat2 = [string](Get-Seat2Client)
                        if ([string]::IsNullOrWhiteSpace($newSeat2) -or $newSeat2 -eq "None") { $newSeat2 = "AI 2" }
                        $initContent = @"
# Dual-Session Agent Blackboard

> **Flow Control**: `🟢 GO`
> **Project Phase**: `advise`
> **Active Turn**: Human (Lead)
> **GitHub Issue**: none
> **Last Updated**: $((Get-Date).ToString("yyyy-MM-dd HH:mm:ss"))

---

## Agent Roles & Safety

| Participant | Active Role | Status | Sign-off (Complete) |
|-------------|-------------|--------|---------------------|
| **Human (Lead)** | `lead` | Active | [ ] |
| **$newSeat1** | `advise` | Active | [ ] |
| **$newSeat2** | `advise` | Active | [ ] |

> [!NOTE]
> **Safety Guard**: Only ONE agent may hold the `implement` role at any time. When one implements, the other must be `review`, `advise`, or `idle`.

---

## Current Objective & Prompt

New board initialized.

---

## Alignment & Agreed Decisions



---

## Working Notes & Scratchpads

### Human (Lead)
- Active steering notes.

### $newSeat1 Scratchpad
- ($newSeat1 updates here)

### $newSeat2 Scratchpad
- ($newSeat2 updates here)
"@
                        [System.IO.File]::WriteAllText($targetBlackboard, $initContent, [System.Text.Encoding]::UTF8)
                    }
                }
                
                $carried = if ($txtPrompt) { $txtPrompt.Text } else { "" }
                if ($targetBoardWasMissing -and $creatorWasLead) {
                    [void](Save-LocalHumanIdentity -BoardPath $targetBlackboard -ParticipantId 'human-1')
                }
                Set-ActiveBlackboardPath -targetPath $targetBlackboard
                if ($carried -and $txtPrompt) {
                    $txtPrompt.Text = $carried
                    Save-BlackboardContent
                }
                if ($targetBoardWasMissing -and $creatorWasLead) {
                    $newLock = Enable-LeadBoardLock -BoardPath $script:BlackboardPath
                    if ($newLock.Ok) {
                        Load-BlackboardIntoUI
                        $txtStatus.Text = "New project board: $targetBlackboard (Lead role locked to this PC's key)."
                    } else {
                        $txtStatus.Text = "New project board: $targetBlackboard (Lead lock not created: $($newLock.Reason))"
                    }
                } else {
                    $txtStatus.Text = "New project board: $targetBlackboard"
                }
            }
        } catch {
            $txtStatus.Text = "Error creating new board: $_"
        }
    })
}

$btnSwitchBoard        = $window.FindName("btnSwitchBoard")
if ($btnSwitchBoard) {
    $btnSwitchBoard.add_Click({
        try {
            if (-not (Confirm-DiscardUnsavedEdits -actionName "switching boards")) { return }
            $dlg = New-Object System.Windows.Forms.OpenFileDialog
            $dlg.Title = "Select Target Blackboard Markdown File"
            $dlg.InitialDirectory = if (Test-Path $script:AiDir) { $script:AiDir } else { $script:RepoRoot }
            $dlg.Filter = "Blackboard File (*blackboard*.md)|*blackboard*.md|Markdown files (*.md)|*.md|All files (*.*)|*.*"
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                Set-ActiveBlackboardPath -targetPath $dlg.FileName
            }
        } catch {
            $txtStatus.Text = "Error selecting board: $_"
        }
    })
}

$btnReloadBoard        = $window.FindName("btnReloadBoard")
if ($btnReloadBoard) {
    $btnReloadBoard.add_Click({
        Reload-ActiveBlackboard
    })
}
$window.add_PreviewKeyDown({
    if ($_.Key -eq [System.Windows.Input.Key]::F5) {
        $_.Handled = $true
        Reload-ActiveBlackboard
    }
})

$btnUpdateController   = $window.FindName("btnUpdateController")
$btnRelaunch           = $window.FindName("btnRelaunch")
$badgeTurn             = $window.FindName("badgeTurn")
$txtActiveTurn         = $window.FindName("txtActiveTurn")
$rbGo                  = $window.FindName("rbGo")
$rbPause               = $window.FindName("rbPause")
$rbStop                = $window.FindName("rbStop")
$cbPhase               = $window.FindName("cbPhase")
$cbCursorRole          = $window.FindName("cbCursorRole")
$cbGeminiRole          = $window.FindName("cbGeminiRole")
$cbAiCount             = $window.FindName("cbAiCount")
$panelSeat2Role        = $window.FindName("panelSeat2Role")
$panelSeat3Role        = $window.FindName("panelSeat3Role")
$panelSeat4Role        = $window.FindName("panelSeat4Role")
$cbSeat3Client         = $window.FindName("cbSeat3Client")
$cbSeat4Client         = $window.FindName("cbSeat4Client")
$cbSeat3Role           = $window.FindName("cbSeat3Role")
$cbSeat4Role           = $window.FindName("cbSeat4Role")
$lblSeat3Role          = $window.FindName("lblSeat3Role")
$lblSeat4Role          = $window.FindName("lblSeat4Role")
$cbHumanCount          = $window.FindName("cbHumanCount")
$chkSignHuman          = $window.FindName("chkSignHuman")
$btnHuman1             = $window.FindName("btnHuman1")
$chkSignHuman2         = $window.FindName("chkSignHuman2")
$btnHuman2             = $window.FindName("btnHuman2")
$chkSignHuman3         = $window.FindName("chkSignHuman3")
$btnHuman3             = $window.FindName("btnHuman3")
$chkSignHuman4         = $window.FindName("chkSignHuman4")
$btnHuman4             = $window.FindName("btnHuman4")
$chkSignCursor         = $window.FindName("chkSignCursor")
$chkSignGemini         = $window.FindName("chkSignGemini")
$chkSignSeat3          = $window.FindName("chkSignSeat3")
$chkSignSeat4          = $window.FindName("chkSignSeat4")
$cbAutoStepMode        = $window.FindName("cbAutoStepMode")
$chkAutoStep           = $null  # Legacy compatibility
$txtIssueNum           = $window.FindName("txtIssueNum")
$txtIssueTitle         = $window.FindName("txtIssueTitle")
$btnFetchIssue         = $window.FindName("btnFetchIssue")
$btnNewIssue           = $window.FindName("btnNewIssue")
$txtPrompt             = $window.FindName("txtPrompt")
$txtNewObjectiveItem    = $window.FindName("txtNewObjectiveItem")
$btnSubmitObjectiveItem = $window.FindName("btnSubmitObjectiveItem")
$txtAlignment          = $window.FindName("txtAlignment")
$txtHumanNotes         = $window.FindName("txtHumanNotes")
$badgeHumanNotesName   = $window.FindName("badgeHumanNotesName")
$lblHumanNotesBadge    = $window.FindName("lblHumanNotesBadge")
$btnClientIdentity     = $window.FindName("btnClientIdentity")
$btnJoinRequests       = $window.FindName("btnJoinRequests")
$btnHumanProposals     = $window.FindName("btnHumanProposals")
$txtNewNoteItem        = $window.FindName("txtNewNoteItem")
$btnSubmitNoteItem     = $window.FindName("btnSubmitNoteItem")
$chkEnableTooltips     = $window.FindName("chkEnableTooltips")
$chkAudioCue           = $window.FindName("chkAudioCue")
$badgeTurn             = $window.FindName("badgeTurn")
$rtbCursorLast         = $window.FindName("rtbCursorLast")
$rtbGeminiLast         = $window.FindName("rtbGeminiLast")
$cbPresets             = $window.FindName("cbPresets")
$btnApplyPreset        = $window.FindName("btnApplyPreset")
$txtGitStatusSummary   = $window.FindName("txtGitStatusSummary")
$cbKickoffTarget       = $window.FindName("cbKickoffTarget")
$chkAutoSwitchSeat     = $window.FindName("chkAutoSwitchSeat")
$cbiKickoffSeat1       = $window.FindName("cbiKickoffSeat1")
$cbiKickoffSeat2       = $window.FindName("cbiKickoffSeat2")
$cbiKickoffSeat3       = $window.FindName("cbiKickoffSeat3")
$cbiKickoffSeat4       = $window.FindName("cbiKickoffSeat4")
$cbiKickoffBoth        = $window.FindName("cbiKickoffBoth")
$btnCopyKickoffPrompt  = $window.FindName("btnCopyKickoffPrompt")
$btnSendKickoffPrompt  = $window.FindName("btnSendKickoffPrompt")
$chkNewChatKickoff     = $window.FindName("chkNewChatKickoff")
$chkDryRunKickoff      = $window.FindName("chkDryRunKickoff")
$btnRepromptCursor     = $window.FindName("btnRepromptCursor")
$btnRepromptGemini     = $window.FindName("btnRepromptGemini")
$btnRepromptBoth       = $window.FindName("btnRepromptBoth")
$btnCompareNotes       = $window.FindName("btnCompareNotes")
$btnApply              = $window.FindName("btnApply")
$btnCloseProject        = $window.FindName("btnCloseProject")
$btnReset              = $window.FindName("btnReset")
$btnViewText           = $window.FindName("btnViewText")
$btnViewDiff           = $window.FindName("btnViewDiff")
$btnViewCompare        = $window.FindName("btnViewCompare")
$btnPromoteNotes       = $window.FindName("btnPromoteNotes")
$btnOpenHistory        = $window.FindName("btnOpenHistory")
$txtSafetyWarning      = $window.FindName("txtSafetyWarning")
$txtStatus             = $window.FindName("txtStatus")
$txtBugs               = $window.FindName("txtBugs")
$txtItemCode           = $window.FindName("txtItemCode")
$btnPromoteCode        = $window.FindName("btnPromoteCode")
$btnDemoteCode         = $window.FindName("btnDemoteCode")
$cbImplementMode       = $window.FindName("cbImplementMode")
$btnStats              = $window.FindName("btnStats")
$chkGateSeat1          = $window.FindName("chkGateSeat1")
$chkGateSeat2          = $window.FindName("chkGateSeat2")
$chkGateSeat3          = $window.FindName("chkGateSeat3")
$chkGateSeat4          = $window.FindName("chkGateSeat4")
$chkShowObjective      = $window.FindName("chkShowObjective")
$chkShowAlignment      = $window.FindName("chkShowAlignment")
$chkShowNotes          = $window.FindName("chkShowNotes")
$chkShowResponses      = $window.FindName("chkShowResponses")
$borderObjective       = $window.FindName("borderObjective")
$borderAlignment       = $window.FindName("borderAlignment")
$borderNotes           = $window.FindName("borderNotes")
$gridResponses         = $window.FindName("gridResponses")
$txtLastSaved          = $window.FindName("txtLastSaved")
$cbSeat1Client         = $window.FindName("cbSeat1Client")
$cbSeat2Client         = $window.FindName("cbSeat2Client")
$lblSeat1Role          = $window.FindName("lblSeat1Role")
$lblSeat2Role          = $window.FindName("lblSeat2Role")
$lblSeat1Pane          = $window.FindName("lblSeat1Pane")
$lblSeat2Pane          = $window.FindName("lblSeat2Pane")
$btnPromoteSeat1       = $window.FindName("btnPromoteSeat1")
$btnPromoteSeat2       = $window.FindName("btnPromoteSeat2")

function Get-ClientConfiguration {
    $defaultConfig = [PSCustomObject]@{
        seat1 = "AI 1"
        seat2 = "AI 2"
        seat3 = "AI 3"
        seat4 = "AI 4"
        aiCount = 2
        boardPath = ""
        recentBoards = @()
        boardSeats = [PSCustomObject]@{}
        tooltips = $true
        audioCue = $false
        autoStep = $false
        profiles = [PSCustomObject]@{
            "AI 1" = [PSCustomObject]@{ process = ""; description = "Generic Seat 1 (Manual Clipboard Copy)" }
            "AI 2" = [PSCustomObject]@{ process = ""; description = "Generic Seat 2 (Manual Clipboard Copy)" }
            "AI 3" = [PSCustomObject]@{ process = ""; description = "Generic Seat 3 (Manual Clipboard Copy)" }
            "AI 4" = [PSCustomObject]@{ process = ""; description = "Generic Seat 4 (Manual Clipboard Copy)" }
            "Cursor" = [PSCustomObject]@{ process = "Cursor"; description = "Cursor AI IDE" }
            "Antigravity" = [PSCustomObject]@{ process = "Antigravity"; description = "Google Antigravity IDE" }
            "Windsurf" = [PSCustomObject]@{ process = "Windsurf"; description = "Codeium Windsurf IDE" }
            "VS Code" = [PSCustomObject]@{ process = "Code"; description = "VS Code / GitHub Copilot" }
            "Terminal" = [PSCustomObject]@{ process = "WindowsTerminal"; description = "Windows Terminal (Claude Code, Aider, CLI)" }
            "Codex" = [PSCustomObject]@{ process = "ChatGPT"; description = "OpenAI Codex in the ChatGPT desktop app" }
            "DeepSeek" = [PSCustomObject]@{ process = "DeepSeek Harness"; composerYFromBottom = 110; composerWidthPercent = 50; newChatVia = "uia"; newChatKeys = ""; newChatMigrated = $true; newChatSchemaVersion = 2; description = "DeepSeek V4 Flash (DeepSeek Harness IDE)" }
            "Hermes" = [PSCustomObject]@{ process = "Hermes Agent"; aumid = "NousResearchInc.HermesAgent_sznbd6dv1j3v4!HermesBundled"; composerYFromBottom = 50; composerWidthPercent = 50; newChatVia = "keys"; newChatKeys = "^n"; description = "NousResearch Hermes Agent (MSIX desktop app)" }
            "None" = [PSCustomObject]@{ process = ""; description = "Empty seat. Left out of kickoff and the sign-off gate." }
        }
    }

    $ensureConfig = {
        param($obj)
        if ($obj) {
            if (-not $obj.PSObject.Properties['recentBoards']) { $obj | Add-Member -NotePropertyName "recentBoards" -NotePropertyValue @() -Force }
            if (-not $obj.PSObject.Properties['boardSeats']) { $obj | Add-Member -NotePropertyName "boardSeats" -NotePropertyValue ([PSCustomObject]@{}) -Force }
            if (-not $obj.PSObject.Properties['tooltips']) { $obj | Add-Member -NotePropertyName "tooltips" -NotePropertyValue $true -Force }
            if (-not $obj.PSObject.Properties['audioCue']) { $obj | Add-Member -NotePropertyName "audioCue" -NotePropertyValue $false -Force }
            if (-not $obj.PSObject.Properties['autoStep']) { $obj | Add-Member -NotePropertyName "autoStep" -NotePropertyValue "Off" -Force }
            if (-not $obj.PSObject.Properties['autoSwitchSeat']) { $obj | Add-Member -NotePropertyName "autoSwitchSeat" -NotePropertyValue $false -Force }
            if (-not $obj.PSObject.Properties['role1']) { $obj | Add-Member -NotePropertyName "role1" -NotePropertyValue "" -Force }
            if (-not $obj.PSObject.Properties['role2']) { $obj | Add-Member -NotePropertyName "role2" -NotePropertyValue "" -Force }
            if (-not $obj.PSObject.Properties['role3']) { $obj | Add-Member -NotePropertyName "role3" -NotePropertyValue "idle" -Force }
            if (-not $obj.PSObject.Properties['role4']) { $obj | Add-Member -NotePropertyName "role4" -NotePropertyValue "idle" -Force }
            if (-not $obj.PSObject.Properties['seat3']) { $obj | Add-Member -NotePropertyName "seat3" -NotePropertyValue "AI 3" -Force }
            if (-not $obj.PSObject.Properties['seat4']) { $obj | Add-Member -NotePropertyName "seat4" -NotePropertyValue "AI 4" -Force }
            if (-not $obj.PSObject.Properties['aiCount']) { $obj | Add-Member -NotePropertyName "aiCount" -NotePropertyValue 2 -Force }
            if (-not $obj.PSObject.Properties['humanCount']) { $obj | Add-Member -NotePropertyName "humanCount" -NotePropertyValue 1 -Force }
            if ($obj.profiles) {
                if (-not $obj.profiles.PSObject.Properties['AI 3']) {
                    $obj.profiles | Add-Member -NotePropertyName "AI 3" -NotePropertyValue ([PSCustomObject]@{ process = ""; description = "Generic Seat 3 (Manual Clipboard Copy)" }) -Force
                }
                if (-not $obj.profiles.PSObject.Properties['AI 4']) {
                    $obj.profiles | Add-Member -NotePropertyName "AI 4" -NotePropertyValue ([PSCustomObject]@{ process = ""; description = "Generic Seat 4 (Manual Clipboard Copy)" }) -Force
                }
                if (-not $obj.profiles.PSObject.Properties['None']) {
                    $obj.profiles | Add-Member -NotePropertyName "None" -NotePropertyValue ([PSCustomObject]@{ process = ""; description = "Empty seat. Left out of kickoff and the sign-off gate." }) -Force
                }
                if (-not $obj.profiles.PSObject.Properties['Codex']) {
                    $obj.profiles | Add-Member -NotePropertyName "Codex" -NotePropertyValue ([PSCustomObject]@{ process = "ChatGPT"; description = "OpenAI Codex in the ChatGPT desktop app" }) -Force
                }
                if (-not $obj.profiles.PSObject.Properties['DeepSeek']) {
                    $obj.profiles | Add-Member -NotePropertyName "DeepSeek" -NotePropertyValue ([PSCustomObject]@{ process = "DeepSeek Harness"; composerYFromBottom = 110; composerWidthPercent = 50; newChatVia = "uia"; newChatKeys = ""; newChatMigrated = $true; newChatSchemaVersion = 2; description = "DeepSeek V4 Flash (DeepSeek Harness IDE)" }) -Force
                } elseif (-not $obj.profiles.DeepSeek.process -or $obj.profiles.DeepSeek.process -eq "harness") {
                    $obj.profiles.DeepSeek.process = "DeepSeek Harness"
                }
                $dsAlreadyMigrated = ($obj.profiles.DeepSeek.PSObject.Properties['newChatMigrated'] -and [bool]$obj.profiles.DeepSeek.newChatMigrated)
                if (-not $dsAlreadyMigrated) {
                    $dsViaProp = $obj.profiles.DeepSeek.PSObject.Properties['newChatVia']
                    $dsKeysProp = $obj.profiles.DeepSeek.PSObject.Properties['newChatKeys']
                    $dsViaVal = if ($dsViaProp) { [string]$dsViaProp.Value } else { "" }
                    $dsKeysEmpty = ($null -eq $dsKeysProp) -or [string]::IsNullOrWhiteSpace([string]$dsKeysProp.Value)
                    if ($dsViaVal -eq "none" -and $dsKeysEmpty) {
                        $obj.profiles.DeepSeek | Add-Member -NotePropertyName "newChatVia" -NotePropertyValue "keys" -Force
                        $obj.profiles.DeepSeek | Add-Member -NotePropertyName "newChatKeys" -NotePropertyValue "^n" -Force
                    }
                    $obj.profiles.DeepSeek | Add-Member -NotePropertyName "newChatMigrated" -NotePropertyValue $true -Force
                }
                if (-not $obj.profiles.DeepSeek.PSObject.Properties['newChatVia']) {
                    $obj.profiles.DeepSeek | Add-Member -NotePropertyName "newChatVia" -NotePropertyValue "uia" -Force
                }
                if (-not $obj.profiles.DeepSeek.PSObject.Properties['newChatKeys']) {
                    $obj.profiles.DeepSeek | Add-Member -NotePropertyName "newChatKeys" -NotePropertyValue "" -Force
                }
                # HUM38: versioned DeepSeek migration. Previous release only ever wrote the
                # default keys/^n pair; migrate that once to semantic UIA and leave an explicit
                # none (or a later explicit keys override) alone once the schema is at v2.
                $dsSchemaVersion = 0
                $dsSchemaProp = $obj.profiles.DeepSeek.PSObject.Properties['newChatSchemaVersion']
                if ($dsSchemaProp) {
                    $dsSchemaParsed = 0
                    if ([int]::TryParse([string]$dsSchemaProp.Value, [ref]$dsSchemaParsed)) { $dsSchemaVersion = $dsSchemaParsed }
                }
                if ($dsSchemaVersion -lt 2) {
                    if ($obj.profiles.DeepSeek.newChatVia -eq "keys" -and [string]$obj.profiles.DeepSeek.newChatKeys -eq "^n") {
                        $obj.profiles.DeepSeek.newChatVia = "uia"
                        $obj.profiles.DeepSeek.newChatKeys = ""
                    }
                    $obj.profiles.DeepSeek | Add-Member -NotePropertyName "newChatSchemaVersion" -NotePropertyValue 2 -Force
                }
                if (-not $obj.profiles.PSObject.Properties['Hermes']) {
                    $obj.profiles | Add-Member -NotePropertyName "Hermes" -NotePropertyValue ([PSCustomObject]@{ process = "Hermes Agent"; aumid = "NousResearchInc.HermesAgent_sznbd6dv1j3v4!HermesBundled"; composerYFromBottom = 50; composerWidthPercent = 50; newChatVia = "keys"; newChatKeys = "^n"; description = "NousResearch Hermes Agent (MSIX desktop app)" }) -Force
                } elseif (-not $obj.profiles.Hermes.process) {
                    $obj.profiles.Hermes.process = "Hermes Agent"
                }
                if (-not $obj.profiles.Hermes.PSObject.Properties['newChatVia']) {
                    $obj.profiles.Hermes | Add-Member -NotePropertyName "newChatVia" -NotePropertyValue "keys" -Force
                }
                if (-not $obj.profiles.Hermes.PSObject.Properties['newChatKeys']) {
                    $obj.profiles.Hermes | Add-Member -NotePropertyName "newChatKeys" -NotePropertyValue "^n" -Force
                }
                if ($obj.profiles.PSObject.Properties['ChatGPT']) {
                    $obj.profiles.PSObject.Properties.Remove('ChatGPT')
                }
            }
            if ($obj.seat1 -eq "ChatGPT") { $obj.seat1 = "Codex" }
            if ($obj.seat2 -eq "ChatGPT") { $obj.seat2 = "Codex" }
        }
    }

    if (Test-Path $script:ClientsConfigPath) {
        try {
            $json = Get-Content $script:ClientsConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($json -and $json.profiles) {
                & $ensureConfig $json
                return $json
            }
        } catch {}
    }

    if (Test-Path $script:ClientsExamplePath) {
        try {
            $json = Get-Content $script:ClientsExamplePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($json -and $json.profiles) {
                & $ensureConfig $json
                return $json
            }
        } catch {}
    }

    return $defaultConfig
}

$script:MasterTooltips = @{
    # Presets & Top Toolbar
    "cbPresets"            = "Select a dual-agent workflow preset (auto-applies roles and phase on change)"
    "chkEnableTooltips"    = "Toggle hover tooltips on/off across all controller controls"
    "chkAudioCue"          = "Toggle audio chime on agent response / turn completion (default off)"
    "btnUpdateController"  = "Check GitHub for newer controller version, pull, and relaunch"
    "btnRelaunch"          = "Relaunch controller script immediately (reloads local code changes). A newer script also relaunches on its own after a short settle when the form is clean."
    "badgeTurn"            = "Current active turn indicator"
    "txtActiveTurn"        = "Current active participant who has the turn"

    # Flow Control, Board Path & Phase
    "rbGo"                 = "Normal execution — agents proceed with tasks in assigned roles"
    "rbPause"              = "Pause execution — agents wait for Human Lead input or review"
    "rbStop"               = "Emergency freeze — all agents cease work immediately"
    "cbRecentBoards"       = "Select a recent project board to switch active context"
    "txtBoardPath"         = "Active blackboard file path (Click to copy to clipboard)"
    "btnNewBoard"          = "Initialize a new blackboard in a project folder"
    "btnAdoptFolder"       = "Adopt a folder. An existing .ai/blackboard.md is not overwritten."
    "btnSwitchBoard"       = "Browse to select an existing blackboard.md file"
    "btnReloadBoard"       = "Reload the blackboard from disk (F5). If the form is dirty, confirm first. Disk wins."
    "cbPhase"              = "Select current project workflow phase (ready, pitch, discuss, plan, implement, review, test, closing, debrief)"

    # Seat Profiles, Roles, Sign-offs & Issues
    "cbSeat1Client"        = "Select AI client / IDE profile for Seat 1"
    "cbSeat2Client"        = "Select AI client / IDE profile for Seat 2"
    "cbCursorRole"         = "Select active role permissions for Seat 1"
    "cbGeminiRole"         = "Select active role permissions for Seat 2"
    "chkSignHuman"         = "Phase sign-off approval from Human Lead (all 3 advance phase / close project)"
    "chkSignCursor"        = "Phase sign-off approval from Seat 1 (all 3 advance phase / close project)"
    "chkSignGemini"        = "Phase sign-off approval from Seat 2 (all 3 advance phase / close project)"
    "chkAutoStep"          = "Off by default. On advances one phase badge when all three sign-offs are checked. Roles are not changed."
    "txtGitStatusSummary"  = "Read-only summary of active git branch and uncommitted changes"
    "txtIssueNum"          = "Associated GitHub issue number (e.g. 24 or none)"
    "txtIssueTitle"        = "Fetched title of the linked GitHub issue"
    "btnFetchIssue"        = "Fetch issue title and metadata via gh CLI"
    "btnNewIssue"          = "Create a new issue on GitHub via gh CLI"

    # Prompt, Alignment & Steering Notes
    "txtPrompt"            = "Enter primary task objective, requirements, and acceptance criteria"
    "txtNewObjectiveItem"  = "Enter a single objective issue or task to append as next sequential HUMn item"
    "btnSubmitObjectiveItem" = "Append single issue to Current Objective with next sequential HUMn item code"
    "txtAlignment"         = "Key design rules, architectural constraints, and agreed decisions"
    "txtHumanNotes"        = "Active steering notes and directives from the Human Lead"
    "txtNewNoteItem"       = "Append one steering note as a plain line. No item code."
    "btnSubmitNoteItem"    = "Append the steering note line"
    "btnPromoteNotes"      = "Draft a Prompt from these steering notes (appends to Current Objective)"

    # Response Panes
    "rtbCursorLast"        = "Formatted view of Seat 1's latest scratchpad response"
    "rtbGeminiLast"        = "Formatted view of Seat 2's latest scratchpad response"
    "btnPromoteSeat1"      = "Promote selected text or latest proposal bullet from Seat 1 into Alignment"
    "btnPromoteSeat2"      = "Promote selected text or latest proposal bullet from Seat 2 into Alignment"

    # Kickoff & Reprompt Dispatch
    "cbKickoffTarget"      = "Select kickoff recipient target (Seat 1, Seat 2, or Both)"
    "btnCopyKickoffPrompt" = "Canonical handoff. Copy the kickoff prompt to the clipboard."
    "btnSendKickoffPrompt" = "Best-effort only. Focus and SendKeys can miss the chat. The prompt is also on the clipboard."
    "chkNewChatKickoff"    = "Optional one-shot on Kickoff. Cursor uses Chat: New Chat; Antigravity uses Ctrl+Shift+I then Ctrl+Shift+L; DeepSeek uses its UIA New session button; Hermes uses Ctrl+N. Codex New Chat is unavailable (desktop app limitation; open new chat manually in Codex). Re-prompt never opens a new chat."
    "chkDryRunKickoff"     = "Record the selected kickoff target, New Chat state, and status. Do not copy or send the prompt."
    "btnRepromptCursor"    = "Best-effort re-prompt for Seat 1. Clipboard copy is the reliable handoff."
    "btnRepromptGemini"    = "Best-effort re-prompt for Seat 2. Clipboard copy is the reliable handoff."
    "btnRepromptBoth"      = "Best-effort re-prompt for both seats. Clipboard copy is the reliable handoff."
    "btnCompareNotes"      = "Send a compare-notes re-prompt to both agents without replacing Objective or Alignment"

    # Bottom Toolbar Actions
    "btnApply"             = "Write current form configuration to active blackboard.md on disk"
    "btnCloseProject"      = "Audit the target repo, confirm tracked files, archive the session to .ai/history, and reset the board"
    "btnReset"             = "Archive the current board to .ai/history and clear the form for the next task on this same file"
    "btnViewText"          = "Open live blackboard markdown text viewer window"
    "btnViewDiff"          = "Open Review Diff viewer showing uncommitted working tree changes"
    "btnViewCompare"       = "Open side-by-side pop-out window comparing AI 1 and AI 2 scratchpads"
    "btnOpenHistory"       = "Open .ai/history directory in File Explorer"
    "txtStatus"            = "Controller status and activity log"
    "txtLastSaved"         = "Timestamp of last save to disk"
    "txtSafetyWarning"     = "Safety and mutual exclusion status indicator"
}

function Set-ControllerTooltips {
    param([bool]$enabled)
    foreach ($entry in $script:MasterTooltips.GetEnumerator()) {
        $ctrl = $window.FindName($entry.Key)
        if ($ctrl -and ($ctrl -is [System.Windows.FrameworkElement])) {
            $ctrl.ToolTip = if ($enabled) { $entry.Value } else { $null }
        }
    }
}

function Save-ClientConfiguration {
    if ($script:SuppressConfigSave) { return }
    # A headless run must never write the live config, at startup or at close. Saves that
    # target the redirected temp path still run, so test semantics are unchanged.
    if ($script:HeadlessTest -and (Test-SameFullPath $script:ClientsConfigPath $script:LiveClientsConfigPath)) { return }
    try {
        $s1 = Get-Seat1Client
        $s2 = Get-Seat2Client
        $cfg = $script:ClientConfig
        if (-not $cfg) { $cfg = Get-ClientConfiguration }

        $s3 = Get-SeatClientBySlot -Slot 3
        $s4 = Get-SeatClientBySlot -Slot 4
        $aiCountVal = Get-SelectedAiCount
        $propsToEnsure = @{
            "seat1"          = $s1
            "seat2"          = $s2
            "seat3"          = $s3
            "seat4"          = $s4
            "aiCount"        = $aiCountVal
            "boardPath"      = $script:BlackboardPath
            "tooltips"       = $true
            "audioCue"       = $false
            "autoStep"       = "Off"
            "autoSwitchSeat" = $false
            "role1"          = ""
            "role2"          = ""
            "role3"          = "idle"
            "role4"          = "idle"
            "humanCount"     = 1
            "recentBoards"   = @()
            "boardSeats"     = [PSCustomObject]@{}
        }
        foreach ($propName in $propsToEnsure.Keys) {
            if (-not $cfg.PSObject.Properties[$propName]) {
                $cfg | Add-Member -NotePropertyName $propName -NotePropertyValue $propsToEnsure[$propName] -Force
            }
        }

        $cfg.seat1 = $s1
        $cfg.seat2 = $s2
        $cfg.seat3 = $s3
        $cfg.seat4 = $s4
        $cfg.aiCount = $aiCountVal
        $cfg.boardPath = $script:BlackboardPath
        $tooltipsVal = if ($chkEnableTooltips) { [bool]$chkEnableTooltips.IsChecked } elseif ($null -ne $cfg.tooltips) { [bool]$cfg.tooltips } else { $true }
        $cfg.tooltips = $tooltipsVal
        $audioCueVal = if ($chkAudioCue) { [bool]$chkAudioCue.IsChecked } elseif ($null -ne $cfg.audioCue) { [bool]$cfg.audioCue } else { $false }
        $cfg.audioCue = $audioCueVal
        $autoStepVal = Get-AutoStepMode
        $cfg.autoStep = $autoStepVal
        $autoSwitchVal = if ($chkAutoSwitchSeat) { [bool]$chkAutoSwitchSeat.IsChecked } elseif ($null -ne $cfg.autoSwitchSeat) { [bool]$cfg.autoSwitchSeat } else { $false }
        $cfg.autoSwitchSeat = $autoSwitchVal
        $getComboVal = {
            param($cb)
            if (-not $cb) { return "" }
            if ($cb.SelectedItem) {
                $item = $cb.SelectedItem
                if ($item -is [System.Windows.Controls.ComboBoxItem] -and $null -ne $item.Content) {
                    return [string]$item.Content
                }
                return [string]$item
            }
            return [string]$cb.Text
        }
        if (-not $script:PreferSavedRolesOnStartup) {
            $r1Now = & $getComboVal $cbCursorRole
            $r2Now = & $getComboVal $cbGeminiRole
            $r3Now = & $getComboVal $cbSeat3Role
            $r4Now = & $getComboVal $cbSeat4Role
            if (-not [string]::IsNullOrWhiteSpace($r1Now)) { $cfg.role1 = $r1Now }
            if (-not [string]::IsNullOrWhiteSpace($r2Now)) { $cfg.role2 = $r2Now }
            if (-not [string]::IsNullOrWhiteSpace($r3Now)) { $cfg.role3 = $r3Now }
            if (-not [string]::IsNullOrWhiteSpace($r4Now)) { $cfg.role4 = $r4Now }
        }
        if ($cbHumanCount -and $cbHumanCount.SelectedItem) {
            $hc = 1
            if ([int]::TryParse([string]$cbHumanCount.SelectedItem.Content, [ref]$hc) -and $hc -ge 1 -and $hc -le 4) {
                $cfg.humanCount = $hc
            }
        }

        if ($script:BlackboardPath) {
            $resolvedPath = if ($script:BlackboardPath.StartsWith("\\") -or $script:BlackboardPath.StartsWith("//")) {
                [System.IO.Path]::GetFullPath($script:BlackboardPath)
            } else {
                $rp = Get-ResolvedFilesystemPath $script:BlackboardPath
                if ($rp) { $rp } else { [System.IO.Path]::GetFullPath($script:BlackboardPath) }
            }
            if ($resolvedPath) {
                $boardSeatObj = [PSCustomObject]@{
                    seat1   = $s1
                    seat2   = $s2
                    seat3   = $s3
                    seat4   = $s4
                    aiCount = $aiCountVal
                }
                $cfg.boardSeats | Add-Member -NotePropertyName $resolvedPath -NotePropertyValue $boardSeatObj -Force
            }
        }

        $recent = @()
        if ($cfg.recentBoards) {
            $recent = @($cfg.recentBoards | Where-Object { $_ -and -not (Test-DisposableBoardPath $_) })
        }
        if ($script:BlackboardPath -and -not (Test-DisposableBoardPath $script:BlackboardPath)) {
            $resolvedActive = if ($script:BlackboardPath.StartsWith("\\") -or $script:BlackboardPath.StartsWith("//")) {
                [System.IO.Path]::GetFullPath($script:BlackboardPath)
            } else {
                $ra = Get-ResolvedFilesystemPath $script:BlackboardPath
                if ($ra) { $ra } else { [System.IO.Path]::GetFullPath($script:BlackboardPath) }
            }
            if ($resolvedActive) {
                $recent = @($resolvedActive) + @($recent | Where-Object {
                    $itemPath = [string]$_
                    $r = if ($itemPath.StartsWith("\\") -or $itemPath.StartsWith("//")) {
                        [System.IO.Path]::GetFullPath($itemPath)
                    } else {
                        $ri = Get-ResolvedFilesystemPath $itemPath
                        if ($ri) { $ri } else { [System.IO.Path]::GetFullPath($itemPath) }
                    }
                    $r -and ($r -ne $resolvedActive)
                })
            }
        }
        $cfg.recentBoards = $recent
        if ($cfg.boardSeats) {
            $keptSeats = [PSCustomObject]@{}
            foreach ($prop in @($cfg.boardSeats.PSObject.Properties)) {
                if (Test-DisposableBoardPath $prop.Name) { continue }
                $keptSeats | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value -Force
            }
            $cfg.boardSeats = $keptSeats
        }
        if ((Test-Path -LiteralPath $script:ProjectsRegistryPath) -and -not ($script:HeadlessTest -and (Test-SameFullPath $script:ProjectsRegistryPath $script:LiveProjectsRegistryPath))) {
            $regMirror = Get-ProjectRegistry
            $mirrorProjects = @($regMirror.projects | Where-Object { $_ -and $_.path })
            if ($mirrorProjects.Count -gt 0) {
                # Union, do not replace. Replacing dropped any board present in clients.json
                # but not yet in projects.json (a partial migration, or after
                # Unregister-Project), truncating recentBoards and losing board memory.
                $union = New-Object System.Collections.Generic.List[string]
                foreach ($b in @($recent)) {
                    if ($b -and -not $union.Contains([string]$b)) { [void]$union.Add([string]$b) }
                }
                $mirrorSeats = [PSCustomObject]@{}
                if ($cfg.boardSeats) {
                    foreach ($prop in @($cfg.boardSeats.PSObject.Properties)) {
                        $mirrorSeats | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value -Force
                    }
                }
                foreach ($proj in $mirrorProjects) {
                    $board = Get-ProjectBoardPath ([string]$proj.path)
                    if (Test-DisposableBoardPath $board) { continue }
                    if (-not $union.Contains($board)) { [void]$union.Add($board) }
                    $seat1 = if ($proj.seats) { [string]$proj.seats.seat1 } else { "" }
                    $seat2 = if ($proj.seats) { [string]$proj.seats.seat2 } else { "" }
                    # Registry seats win for seat1/seat2 when present, but never drop seat3/seat4/aiCount
                    # learned from clients.json for the same board.
                    if ($seat1 -or $seat2) {
                        $existingBoardRec = if ($mirrorSeats.PSObject.Properties[$board]) { $mirrorSeats.$board } else { $null }
                        $keepS3 = if ($existingBoardRec -and $existingBoardRec.PSObject.Properties['seat3']) { [string]$existingBoardRec.seat3 } else { "" }
                        $keepS4 = if ($existingBoardRec -and $existingBoardRec.PSObject.Properties['seat4']) { [string]$existingBoardRec.seat4 } else { "" }
                        $keepAi = 0
                        if ($existingBoardRec -and $existingBoardRec.PSObject.Properties['aiCount']) {
                            [void][int]::TryParse([string]$existingBoardRec.aiCount, [ref]$keepAi)
                        }
                        $mergedBoardRec = [PSCustomObject]@{ seat1 = $seat1; seat2 = $seat2 }
                        if ($keepS3) { $mergedBoardRec | Add-Member -NotePropertyName "seat3" -NotePropertyValue $keepS3 -Force }
                        if ($keepS4) { $mergedBoardRec | Add-Member -NotePropertyName "seat4" -NotePropertyValue $keepS4 -Force }
                        if ($keepAi -ge 1 -and $keepAi -le 4) { $mergedBoardRec | Add-Member -NotePropertyName "aiCount" -NotePropertyValue $keepAi -Force }
                        $mirrorSeats | Add-Member -NotePropertyName $board -NotePropertyValue $mergedBoardRec -Force
                    }
                }
                $recent = @($union)
                $cfg.recentBoards = $recent
                $cfg.boardSeats = $mirrorSeats
            }
        }
        # One authoritative workspace list. Paths come from the recent list; the seat memory
        # comes from boardSeats, and a remembered board counts as a workspace even when it is
        # not among the most recent. recentBoards and boardSeats are exported as derived
        # mirrors so an older build can still read the file.
        $workspacePaths = New-Object System.Collections.Generic.List[string]
        foreach ($board in $recent) {
            if ($board -and -not $workspacePaths.Contains($board)) { [void]$workspacePaths.Add($board) }
        }
        if ($cfg.boardSeats) {
            foreach ($prop in @($cfg.boardSeats.PSObject.Properties)) {
                if (-not $prop.Name) { continue }
                if (Test-DisposableBoardPath $prop.Name) { continue }
                if (-not $workspacePaths.Contains($prop.Name)) { [void]$workspacePaths.Add($prop.Name) }
            }
        }
        $workspaces = @()
        foreach ($board in $workspacePaths) {
            $seatInfo = if ($cfg.boardSeats -and $cfg.boardSeats.$board) { $cfg.boardSeats.$board } else { $null }
            $wsObj = [PSCustomObject]@{
                name      = [System.IO.Path]::GetFileName($board)
                boardPath = $board
                seat1     = if ($seatInfo) { [string]$seatInfo.seat1 } else { "" }
                seat2     = if ($seatInfo) { [string]$seatInfo.seat2 } else { "" }
            }
            if ($seatInfo -and $seatInfo.PSObject.Properties['seat3'] -and $seatInfo.seat3) {
                $wsObj | Add-Member -NotePropertyName "seat3" -NotePropertyValue ([string]$seatInfo.seat3) -Force
            }
            if ($seatInfo -and $seatInfo.PSObject.Properties['seat4'] -and $seatInfo.seat4) {
                $wsObj | Add-Member -NotePropertyName "seat4" -NotePropertyValue ([string]$seatInfo.seat4) -Force
            }
            if ($seatInfo -and $seatInfo.PSObject.Properties['aiCount']) {
                $wsAi = 0
                if ([int]::TryParse([string]$seatInfo.aiCount, [ref]$wsAi) -and $wsAi -ge 1 -and $wsAi -le 4) {
                    $wsObj | Add-Member -NotePropertyName "aiCount" -NotePropertyValue $wsAi -Force
                }
            }
            $workspaces += $wsObj
        }
        $cfg | Add-Member -NotePropertyName "workspaces" -NotePropertyValue $workspaces -Force
        $script:ClientConfig = $cfg
        $exportObj = [PSCustomObject]@{
            '$schema'      = "https://json-schema.org/draft/2020-12/schema"
            seat1          = $s1
            seat2          = $s2
            seat3          = $s3
            seat4          = $s4
            aiCount        = $aiCountVal
            boardPath      = $script:BlackboardPath
            workspaces     = $workspaces
            shipBranch     = $script:ShipBranch
            recentBoards   = $recent
            boardSeats     = $cfg.boardSeats
            tooltips       = $tooltipsVal
            audioCue       = $audioCueVal
            autoStep       = $autoStepVal
            autoSwitchSeat = $autoSwitchVal
            role1          = [string]$cfg.role1
            role2          = [string]$cfg.role2
            role3          = [string]$cfg.role3
            role4          = [string]$cfg.role4
            humanCount     = [int]$cfg.humanCount
            profiles       = $cfg.profiles
        }
        $dir = Split-Path $script:ClientsConfigPath -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $jsonStr = $exportObj | ConvertTo-Json -Depth 5
        Write-TextAtomic -Path $script:ClientsConfigPath -Content $jsonStr
    } catch {
        if ($txtStatus) { $txtStatus.Text = "Config save error: $($_.Exception.Message)" }
        Write-Warning "Save-ClientConfiguration failed: $_"
    }
}

function Get-AutoStepMode {
    if ($cbAutoStepMode -and $cbAutoStepMode.SelectedItem) {
        $item = $cbAutoStepMode.SelectedItem
        if ($item -is [System.Windows.Controls.ComboBoxItem] -and $item.Tag) {
            return [string]$item.Tag
        }
        $val = [string]$item
        if ($val -match "^L[123]") { return ($val -replace '\s.*$', '') }
        if ($val -match "^Off") { return "Off" }
        return $val
    }
    if ($script:ClientConfig -and $script:ClientConfig.autoStep) {
        $val = $script:ClientConfig.autoStep
        if ($val -is [bool]) { return if ($val) { "L3" } else { "Off" } }
        return [string]$val
    }
    return "Off"
}

function Set-AutoStepMode {
    param([string]$Mode)
    if (-not $cbAutoStepMode) { return }
    $targetTag = switch -Regex ($Mode) {
        "^L1" { "L1" }
        "^L2" { "L2" }
        "^L3" { "L3" }
        default { "Off" }
    }
    for ($i = 0; $i -lt $cbAutoStepMode.Items.Count; $i++) {
        $item = $cbAutoStepMode.Items[$i]
        $tag = if ($item -is [System.Windows.Controls.ComboBoxItem] -and $item.Tag) { [string]$item.Tag } else { [string]$item }
        if ($tag -eq $targetTag) {
            $cbAutoStepMode.SelectedIndex = $i
            break
        }
    }
}

function Get-Seat1Client {
    if ($cbSeat1Client -and $cbSeat1Client.SelectedItem) {
        return [string]$cbSeat1Client.SelectedItem
    }
    if ($script:ClientConfig -and $script:ClientConfig.seat1) {
        $val = [string]$script:ClientConfig.seat1
        if ($val -eq "Agent 1") { return "AI 1" }
        return $val
    }
    return "AI 1"
}

function Get-Seat2Client {
    if ($cbSeat2Client -and $cbSeat2Client.SelectedItem) {
        return [string]$cbSeat2Client.SelectedItem
    }
    if ($script:ClientConfig -and $script:ClientConfig.seat2) {
        $val = [string]$script:ClientConfig.seat2
        if ($val -eq "Agent 2") { return "AI 2" }
        return $val
    }
    return "AI 2"
}

function Get-SeatClientBySlot {
    param([int]$Slot)
    switch ($Slot) {
        1 { return (Get-Seat1Client) }
        2 { return (Get-Seat2Client) }
        3 {
            if ($cbSeat3Client -and $cbSeat3Client.SelectedItem) { return [string]$cbSeat3Client.SelectedItem }
            if ($script:ClientConfig -and $script:ClientConfig.PSObject.Properties['seat3'] -and $script:ClientConfig.seat3) { return [string]$script:ClientConfig.seat3 }
            return "AI 3"
        }
        4 {
            if ($cbSeat4Client -and $cbSeat4Client.SelectedItem) { return [string]$cbSeat4Client.SelectedItem }
            if ($script:ClientConfig -and $script:ClientConfig.PSObject.Properties['seat4'] -and $script:ClientConfig.seat4) { return [string]$script:ClientConfig.seat4 }
            return "AI 4"
        }
        default { return "" }
    }
}

function Get-SeatRoleCombo {
    param([int]$Slot)
    switch ($Slot) {
        1 { return $cbCursorRole }
        2 { return $cbGeminiRole }
        3 { return $cbSeat3Role }
        4 { return $cbSeat4Role }
        default { return $null }
    }
}

function Get-SeatClientCombo {
    param([int]$Slot)
    switch ($Slot) {
        1 { return $cbSeat1Client }
        2 { return $cbSeat2Client }
        3 { return $cbSeat3Client }
        4 { return $cbSeat4Client }
        default { return $null }
    }
}

function Get-SeatSignCheck {
    param([int]$Slot)
    switch ($Slot) {
        1 { return $chkSignCursor }
        2 { return $chkSignGemini }
        3 { return $chkSignSeat3 }
        4 { return $chkSignSeat4 }
        default { return $null }
    }
}

function Get-SeatGateCheck {
    param([int]$Slot)
    switch ($Slot) {
        1 { return $chkGateSeat1 }
        2 { return $chkGateSeat2 }
        3 { return $chkGateSeat3 }
        4 { return $chkGateSeat4 }
        default { return $null }
    }
}

$script:SuppressAiCountChange = $false

function Get-SelectedAiCount {
    if ($cbAiCount -and $cbAiCount.SelectedItem) {
        $n = 2
        if ([int]::TryParse([string]$cbAiCount.SelectedItem.Content, [ref]$n) -and $n -ge 1 -and $n -le 4) {
            return $n
        }
    }
    if ($script:ClientConfig -and $script:ClientConfig.PSObject.Properties['aiCount']) {
        $c = 0
        if ([int]::TryParse([string]$script:ClientConfig.aiCount, [ref]$c) -and $c -ge 1 -and $c -le 4) {
            return $c
        }
    }
    return 2
}

function Update-AiSeatVisibility {
    param([int]$Count = 0)
    if ($Count -lt 1 -or $Count -gt 4) { $Count = Get-SelectedAiCount }
    $vis = [System.Windows.Visibility]::Visible
    $col = [System.Windows.Visibility]::Collapsed
    if ($panelSeat2Role) { $panelSeat2Role.Visibility = if ($Count -ge 2) { $vis } else { $col } }
    if ($panelSeat3Role) { $panelSeat3Role.Visibility = if ($Count -ge 3) { $vis } else { $col } }
    if ($panelSeat4Role) { $panelSeat4Role.Visibility = if ($Count -ge 4) { $vis } else { $col } }
    if ($chkSignGemini)  { $chkSignGemini.Visibility  = if ($Count -ge 2) { $vis } else { $col } }
    if ($chkGateSeat2)   { $chkGateSeat2.Visibility   = if ($Count -ge 2) { $vis } else { $col } }
    if ($chkSignSeat3)   { $chkSignSeat3.Visibility   = if ($Count -ge 3) { $vis } else { $col } }
    if ($chkGateSeat3)   { $chkGateSeat3.Visibility   = if ($Count -ge 3) { $vis } else { $col } }
    if ($chkSignSeat4)   { $chkSignSeat4.Visibility   = if ($Count -ge 4) { $vis } else { $col } }
    if ($chkGateSeat4)   { $chkGateSeat4.Visibility   = if ($Count -ge 4) { $vis } else { $col } }
    if ($cbiKickoffSeat2) { $cbiKickoffSeat2.Visibility = if ($Count -ge 2) { $vis } else { $col } }
    if ($cbiKickoffSeat3) { $cbiKickoffSeat3.Visibility = if ($Count -ge 3) { $vis } else { $col } }
    if ($cbiKickoffSeat4) { $cbiKickoffSeat4.Visibility = if ($Count -ge 4) { $vis } else { $col } }
    if ($cbiKickoffBoth) {
        $cbiKickoffBoth.Visibility = if ($Count -ge 2) { $vis } else { $col }
        $cbiKickoffBoth.Content = if ($Count -le 2) { "Both" } else { "All ($Count)" }
    }
    if ($cbKickoffTarget -and $Count -eq 1 -and $cbKickoffTarget.SelectedIndex -ne 0) {
        $cbKickoffTarget.SelectedIndex = 0
    } elseif ($cbKickoffTarget -and $cbKickoffTarget.SelectedItem -and $cbKickoffTarget.SelectedItem.Visibility -ne $vis) {
        $cbKickoffTarget.SelectedIndex = 4
    }
    if ($chkAutoSwitchSeat -and $Count -eq 1) {
        $chkAutoSwitchSeat.IsChecked = $false
        $chkAutoSwitchSeat.IsEnabled = $false
    } elseif ($chkAutoSwitchSeat -and (Test-ActiveClientIsLead)) {
        $chkAutoSwitchSeat.IsEnabled = $true
    }
}

function Set-SelectedAiCount {
    param([int]$Count)
    $clamped = [Math]::Max(1, [Math]::Min(4, $Count))
    if ($cbAiCount) {
        $prev = $script:SuppressAiCountChange
        $script:SuppressAiCountChange = $true
        try {
            for ($i = 0; $i -lt $cbAiCount.Items.Count; $i++) {
                if ([string]$cbAiCount.Items[$i].Content -eq [string]$clamped) {
                    $cbAiCount.SelectedIndex = $i
                    break
                }
            }
        } finally {
            $script:SuppressAiCountChange = $prev
        }
    }
    if ($script:ClientConfig) {
        $script:ClientConfig | Add-Member -NotePropertyName "aiCount" -NotePropertyValue $clamped -Force
    }
    Update-AiSeatVisibility -Count $clamped
}

if ($cbAiCount) {
    $cbAiCount.add_SelectionChanged({
        if ($script:SuppressAiCountChange) { return }
        $cnt = Get-SelectedAiCount
        if ($script:ClientConfig) {
            $script:ClientConfig | Add-Member -NotePropertyName "aiCount" -NotePropertyValue $cnt -Force
        }
        Update-AiSeatVisibility -Count $cnt
        Update-SeatClientLabels
        Check-Safety
        if (-not $script:SuppressFormDirty -and -not $script:SuppressSeatSave) {
            Save-ClientConfiguration
        }
        if (-not $script:SuppressFormDirty) { $script:FormDirty = $true }
    })
}

$script:CodexAlertTimer = $null
$script:CodexFlashCount = 0
$script:LastCodexTargeted = $false

function Trigger-CodexNewChatAlert {
    param([string]$message = "⚠️ New Chat unavailable for Codex: manually open a new chat in the Codex app.")
    
    if ($txtStatus) {
        $txtStatus.Text = $message
        $txtStatus.FontWeight = [System.Windows.FontWeights]::Bold
        $txtStatus.FontSize = 12
        $txtStatus.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FAB387")
    }
    
    $cursorRole = if (Get-Command Get-ComboRoleText -ErrorAction SilentlyContinue) { Get-ComboRoleText $cbCursorRole } else { "" }
    $geminiRole = if (Get-Command Get-ComboRoleText -ErrorAction SilentlyContinue) { Get-ComboRoleText $cbGeminiRole } else { "" }
    $hasRoleConflict = ($cursorRole -eq "implement" -and $geminiRole -eq "implement")
    if (-not $hasRoleConflict -and $txtSafetyWarning) {
        $txtSafetyWarning.Text = $message
        $txtSafetyWarning.FontWeight = [System.Windows.FontWeights]::Bold
        $txtSafetyWarning.FontSize = 11
        $txtSafetyWarning.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
    }

    if ($script:CodexAlertTimer) {
        $script:CodexAlertTimer.Stop()
    }
    $script:CodexFlashCount = 0
    $script:CodexAlertTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:CodexAlertTimer.Interval = [TimeSpan]::FromMilliseconds(350)
    $script:CodexAlertTimer.add_Tick({
        $script:CodexFlashCount++
        $isBright = ($script:CodexFlashCount % 2 -eq 1)
        
        if ($txtStatus) {
            $txtStatus.Foreground = if ($isBright) {
                [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
            } else {
                [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FAB387")
            }
        }
        if (-not $hasRoleConflict -and $txtSafetyWarning) {
            $txtSafetyWarning.Foreground = if ($isBright) {
                [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
            } else {
                [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
            }
        }
        
        if ($script:CodexFlashCount -ge 6) {
            $script:CodexAlertTimer.Stop()
            $script:CodexAlertTimer = $null
            if ($txtStatus) {
                $txtStatus.FontWeight = [System.Windows.FontWeights]::Normal
                $txtStatus.FontSize = 11
                $txtStatus.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
            }
        }
    })
    $script:CodexAlertTimer.Start()
}

function Sync-CodexNewChatState {
    param(
        [string]$seat1,
        [string]$seat2,
        [string]$target,
        [string]$seat3 = "",
        [string]$seat4 = "",
        [int]$aiCount = 0
    )

    if (-not $chkNewChatKickoff) { return }
    if ($aiCount -lt 1 -or $aiCount -gt 4) { $aiCount = Get-SelectedAiCount }
    if (-not $seat3) { $seat3 = Get-SeatClientBySlot -Slot 3 }
    if (-not $seat4) { $seat4 = Get-SeatClientBySlot -Slot 4 }

    $isCodexTargeted = Test-CodexNewChatTargeted -Seat1 $seat1 -Seat2 $seat2 -Seat3 $seat3 -Seat4 $seat4 -AiCount $aiCount -Target $target

    if ($isCodexTargeted) {
        $wasChecked = $chkNewChatKickoff.IsChecked
        $chkNewChatKickoff.IsChecked = $false
        $chkNewChatKickoff.IsEnabled = $false
        $chkNewChatKickoff.Opacity = 0.4
        $chkNewChatKickoff.ToolTip = "New Chat is unavailable when Codex is targeted (ChatGPT client limitation). Please manually open a new chat in the Codex app."

        if (-not $script:LastCodexTargeted -or $wasChecked) {
            Trigger-CodexNewChatAlert -message "⚠️ New Chat unavailable for Codex: manually open a new chat in the Codex app."
        }
        $script:LastCodexTargeted = $true
    } else {
        $chkNewChatKickoff.IsEnabled = (Test-ActiveClientIsLead)
        $chkNewChatKickoff.Opacity = 1.0
        if ($script:MasterTooltips -and $script:MasterTooltips["chkNewChatKickoff"]) {
            $chkNewChatKickoff.ToolTip = $script:MasterTooltips["chkNewChatKickoff"]
        } else {
            $chkNewChatKickoff.ToolTip = "Optional one-shot on Kickoff. Cursor uses Chat: New Chat; Antigravity uses Ctrl+Shift+I then Ctrl+Shift+L; DeepSeek uses its UIA New session button; Hermes uses Ctrl+N. Codex New Chat is unavailable (desktop app limitation; open new chat manually in Codex). Re-prompt never opens a new chat."
        }
        
        if ($txtSafetyWarning -and $txtSafetyWarning.Text -like "*New Chat unavailable for Codex*") {
            $txtSafetyWarning.Text = ""
        }
        $script:LastCodexTargeted = $false
    }
}

function Update-KickoffButtonTooltips {
    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    $s3 = Get-SeatClientBySlot -Slot 3
    $s4 = Get-SeatClientBySlot -Slot 4
    $aiCount = Get-SelectedAiCount
    $targetName = if ($aiCount -le 1) { $s1 } elseif ($aiCount -eq 2) { "Both ($s1 & $s2)" } else { "All $aiCount active seats" }
    $targetTag = if ($aiCount -le 1) { "Seat1" } else { "Both" }
    if ($cbKickoffTarget -and $cbKickoffTarget.SelectedItem) {
        $tag = [string]$cbKickoffTarget.SelectedItem.Tag
        if ($tag -match '^Seat([1-4])$') {
            $slot = [int]$Matches[1]
            $targetName = Get-SeatClientBySlot -Slot $slot
            $targetTag = $tag
        }
    }
    if (-not $script:DiskScriptIsNewer) {
        if ($btnCopyKickoffPrompt) {
            $btnCopyKickoffPrompt.ToolTip = "Canonical handoff. Copy the $targetName kickoff prompt to the clipboard."
        }
        if ($btnSendKickoffPrompt) {
            $btnSendKickoffPrompt.ToolTip = "Best-effort focus and SendKeys for $targetName. The prompt is also copied to the clipboard."
        }
    }

    Sync-CodexNewChatState -seat1 $s1 -seat2 $s2 -seat3 $s3 -seat4 $s4 -aiCount $aiCount -target $targetTag
}

function Update-PromptButtonsLockState {
    param([bool]$locked)

    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    $brushConv = [System.Windows.Media.BrushConverter]::new()

    if ($locked) {
        $redBg = $brushConv.ConvertFromString("#F38BA8")
        $darkFg = $brushConv.ConvertFromString("#11111B")
        $borderBrush = $brushConv.ConvertFromString("#EBA0AC")
        $lockCursor = [System.Windows.Input.Cursors]::No
        $lockedTip = "🔒 Prompt dispatch is locked because scripts/blackboard-ui.ps1 was modified on disk. Please click 'Relaunch' before prompting."

        if ($btnCopyKickoffPrompt) {
            $btnCopyKickoffPrompt.Background = $redBg
            $btnCopyKickoffPrompt.Foreground = $darkFg
            $btnCopyKickoffPrompt.BorderBrush = $borderBrush
            $btnCopyKickoffPrompt.BorderThickness = New-Object System.Windows.Thickness(2)
            $btnCopyKickoffPrompt.FontWeight = [System.Windows.FontWeights]::Bold
            $btnCopyKickoffPrompt.Content = "🔒 Copy (Locked)"
            $btnCopyKickoffPrompt.ToolTip = $lockedTip
            $btnCopyKickoffPrompt.Cursor = $lockCursor
        }
        if ($btnSendKickoffPrompt) {
            $btnSendKickoffPrompt.Background = $redBg
            $btnSendKickoffPrompt.Foreground = $darkFg
            $btnSendKickoffPrompt.BorderBrush = $borderBrush
            $btnSendKickoffPrompt.BorderThickness = New-Object System.Windows.Thickness(2)
            $btnSendKickoffPrompt.FontWeight = [System.Windows.FontWeights]::Bold
            $btnSendKickoffPrompt.Content = "🔒 Send (Locked)"
            $btnSendKickoffPrompt.ToolTip = $lockedTip
            $btnSendKickoffPrompt.Cursor = $lockCursor
        }
        if ($btnRepromptCursor) {
            $btnRepromptCursor.Background = $redBg
            $btnRepromptCursor.Foreground = $darkFg
            $btnRepromptCursor.BorderBrush = $borderBrush
            $btnRepromptCursor.BorderThickness = New-Object System.Windows.Thickness(2)
            $btnRepromptCursor.FontWeight = [System.Windows.FontWeights]::Bold
            $btnRepromptCursor.Content = "🔒 $s1 (Locked)"
            $btnRepromptCursor.ToolTip = $lockedTip
            $btnRepromptCursor.Cursor = $lockCursor
        }
        if ($btnRepromptGemini) {
            $btnRepromptGemini.Background = $redBg
            $btnRepromptGemini.Foreground = $darkFg
            $btnRepromptGemini.BorderBrush = $borderBrush
            $btnRepromptGemini.BorderThickness = New-Object System.Windows.Thickness(2)
            $btnRepromptGemini.FontWeight = [System.Windows.FontWeights]::Bold
            $btnRepromptGemini.Content = "🔒 $s2 (Locked)"
            $btnRepromptGemini.ToolTip = $lockedTip
            $btnRepromptGemini.Cursor = $lockCursor
        }
        if ($btnRepromptBoth) {
            $btnRepromptBoth.Background = $redBg
            $btnRepromptBoth.Foreground = $darkFg
            $btnRepromptBoth.BorderBrush = $borderBrush
            $btnRepromptBoth.BorderThickness = New-Object System.Windows.Thickness(2)
            $btnRepromptBoth.FontWeight = [System.Windows.FontWeights]::Bold
            $btnRepromptBoth.Content = "🔒 Both (Locked)"
            $btnRepromptBoth.ToolTip = $lockedTip
            $btnRepromptBoth.Cursor = $lockCursor
        }
        if ($btnCompareNotes) {
            $btnCompareNotes.Background = $redBg
            $btnCompareNotes.Foreground = $darkFg
            $btnCompareNotes.BorderBrush = $borderBrush
            $btnCompareNotes.BorderThickness = New-Object System.Windows.Thickness(2)
            $btnCompareNotes.FontWeight = [System.Windows.FontWeights]::Bold
            $btnCompareNotes.Content = "🔒 Compare (Locked)"
            $btnCompareNotes.ToolTip = $lockedTip
            $btnCompareNotes.Cursor = $lockCursor
        }
    } else {
        $defaultCursor = [System.Windows.Input.Cursors]::Arrow
        $defaultBorder = $brushConv.ConvertFromString("#45475A")
        $darkBg = $brushConv.ConvertFromString("#313244")
        $lightFg = $brushConv.ConvertFromString("#CDD6F4")

        if ($btnCopyKickoffPrompt) {
            $btnCopyKickoffPrompt.Background = $brushConv.ConvertFromString("#89B4FA")
            $btnCopyKickoffPrompt.Foreground = $brushConv.ConvertFromString("#11111B")
            $btnCopyKickoffPrompt.BorderBrush = $defaultBorder
            $btnCopyKickoffPrompt.BorderThickness = New-Object System.Windows.Thickness(1)
            $btnCopyKickoffPrompt.FontWeight = [System.Windows.FontWeights]::Bold
            $btnCopyKickoffPrompt.Content = "📋 Copy Prompt"
            $btnCopyKickoffPrompt.Cursor = $defaultCursor
        }
        if ($btnSendKickoffPrompt) {
            $btnSendKickoffPrompt.Background = $darkBg
            $btnSendKickoffPrompt.Foreground = $lightFg
            $btnSendKickoffPrompt.BorderBrush = $defaultBorder
            $btnSendKickoffPrompt.BorderThickness = New-Object System.Windows.Thickness(1)
            $btnSendKickoffPrompt.FontWeight = [System.Windows.FontWeights]::Normal
            $btnSendKickoffPrompt.Content = "Send (best-effort)"
            $btnSendKickoffPrompt.Cursor = $defaultCursor
        }
        if ($btnRepromptCursor) {
            $btnRepromptCursor.Background = $darkBg
            $btnRepromptCursor.Foreground = $lightFg
            $btnRepromptCursor.BorderBrush = $defaultBorder
            $btnRepromptCursor.BorderThickness = New-Object System.Windows.Thickness(1)
            $btnRepromptCursor.FontWeight = [System.Windows.FontWeights]::Normal
            $btnRepromptCursor.Content = "$s1 (best-effort)"
            $btnRepromptCursor.ToolTip = "Best-effort re-prompt for $s1. Clipboard copy is the reliable handoff."
            $btnRepromptCursor.Cursor = $defaultCursor
        }
        if ($btnRepromptGemini) {
            $btnRepromptGemini.Background = $darkBg
            $btnRepromptGemini.Foreground = $lightFg
            $btnRepromptGemini.BorderBrush = $defaultBorder
            $btnRepromptGemini.BorderThickness = New-Object System.Windows.Thickness(1)
            $btnRepromptGemini.FontWeight = [System.Windows.FontWeights]::Normal
            $btnRepromptGemini.Content = "$s2 (best-effort)"
            $btnRepromptGemini.ToolTip = "Best-effort re-prompt for $s2. Clipboard copy is the reliable handoff."
            $btnRepromptGemini.Cursor = $defaultCursor
        }
        if ($btnRepromptBoth) {
            $btnRepromptBoth.Background = $brushConv.ConvertFromString("#45475A")
            $btnRepromptBoth.Foreground = $brushConv.ConvertFromString("#F9E2AF")
            $btnRepromptBoth.BorderBrush = $defaultBorder
            $btnRepromptBoth.BorderThickness = New-Object System.Windows.Thickness(1)
            $btnRepromptBoth.FontWeight = [System.Windows.FontWeights]::Normal
            $btnRepromptBoth.Content = "Both (best-effort)"
            $btnRepromptBoth.ToolTip = "Best-effort re-prompt for both seats. Clipboard copy is the reliable handoff."
            $btnRepromptBoth.Cursor = $defaultCursor
        }
        if ($btnCompareNotes) {
            $btnCompareNotes.Background = $darkBg
            $btnCompareNotes.Foreground = $brushConv.ConvertFromString("#89B4FA")
            $btnCompareNotes.BorderBrush = $defaultBorder
            $btnCompareNotes.BorderThickness = New-Object System.Windows.Thickness(1)
            $btnCompareNotes.FontWeight = [System.Windows.FontWeights]::SemiBold
            $btnCompareNotes.Content = "⚖️ Compare Notes"
            $btnCompareNotes.ToolTip = "Send a compare-notes re-prompt to both agents without replacing Objective or Alignment"
            $btnCompareNotes.Cursor = $defaultCursor
        }
        Update-KickoffButtonTooltips
    }
}

function Update-SeatClientLabels {
    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    $s3 = Get-SeatClientBySlot -Slot 3
    $s4 = Get-SeatClientBySlot -Slot 4
    
    if ($lblSeat1Role) { $lblSeat1Role.Text = "$s1 Role" }
    if ($lblSeat2Role) { $lblSeat2Role.Text = "$s2 Role" }
    if ($lblSeat3Role) { $lblSeat3Role.Text = "$s3 Role" }
    if ($lblSeat4Role) { $lblSeat4Role.Text = "$s4 Role" }
    
    if ($chkSignCursor) { $chkSignCursor.Content = $s1 }
    if ($chkSignGemini) { $chkSignGemini.Content = $s2 }
    if ($chkSignSeat3)  { $chkSignSeat3.Content  = $s3 }
    if ($chkSignSeat4)  { $chkSignSeat4.Content  = $s4 }
    
    if ($cbiKickoffSeat1) { $cbiKickoffSeat1.Content = $s1 }
    if ($cbiKickoffSeat2) { $cbiKickoffSeat2.Content = $s2 }
    if ($cbiKickoffSeat3) { $cbiKickoffSeat3.Content = $s3 }
    if ($cbiKickoffSeat4) { $cbiKickoffSeat4.Content = $s4 }
    Update-AiSeatVisibility
    Update-KickoffButtonTooltips
    
    if (-not $script:DiskScriptIsNewer) {
        if ($btnRepromptCursor) { $btnRepromptCursor.Content = $s1 }
        if ($btnRepromptGemini) { $btnRepromptGemini.Content = $s2 }
    }
    
    if ($lblSeat1Pane) { $lblSeat1Pane.Text = "💠 " + $s1.ToUpper() + " LAST RESPONSE" }
    if ($lblSeat2Pane) { $lblSeat2Pane.Text = "🪐 " + $s2.ToUpper() + " LAST RESPONSE" }
    
    if (Get-Command Update-UiActiveTurn -ErrorAction SilentlyContinue) {
        Update-UiActiveTurn -keepOverride
    }
}

function Normalize-BoardSeatName {
    param([string]$Name)
    $n = ([string]$Name).Trim()
    if (-not $n) { return "" }
    switch -Regex ($n) {
        '^Gemini(?:\s+\(Antigravity\))?$' { return "Antigravity" }
        '^Agent\s*1$' { return "AI 1" }
        '^Agent\s*2$' { return "AI 2" }
        '^ChatGPT$'   { return "Codex" }
        default       { return $n }
    }
}

function Get-BoardSeatsFromFile {
    param([string]$Path)
    $result = [PSCustomObject]@{ Seat1 = ""; Seat2 = ""; Seat3 = ""; Seat4 = ""; Count = 0 }
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) { return $result }
    try {
        $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        $ms = [regex]::Matches($raw, '(?m)^\|\s*\*\*([^*|\r\n]+?)\*\*\s*\|\s*`([^`|\r\n]+)`\s*\|[^\r\n]*')
        $seats = New-Object System.Collections.Generic.List[string]
        foreach ($m in $ms) {
            $line = $m.Value
            $who = $m.Groups[1].Value.Trim()
            $role = $m.Groups[2].Value.Trim().ToLowerInvariant()
            if ($role -eq "lead" -or $who -match '(?i)\(Lead\)$' -or $who -eq "Human") { continue }
            if ($role -match '^(?:human|co-reviewer|co-lead|reviewer-human)$' -or $who -match '(?i)^Human\s*\d+$' -or $line -match '<!--\s*id:human-\d+\s*-->') { continue }
            $norm = Normalize-BoardSeatName $who
            if ($norm) { [void]$seats.Add($norm) }
            if ($seats.Count -ge 4) { break }
        }
        if ($seats.Count -ge 1) { $result.Seat1 = $seats[0] }
        if ($seats.Count -ge 2) { $result.Seat2 = $seats[1] }
        if ($seats.Count -ge 3) { $result.Seat3 = $seats[2] }
        if ($seats.Count -ge 4) { $result.Seat4 = $seats[3] }
        $result.Count = $seats.Count
    } catch {}
    return $result
}

$script:SuppressSeatSave = $false

function Populate-SeatClientDropdowns {
    param([switch]$forceFromBoard)
    $prevSuppressSeat = $script:SuppressSeatSave
    $script:SuppressSeatSave = $true
    try {
    $script:ClientConfig = Get-ClientConfiguration
    if ($script:ClientConfig -and $script:ClientConfig.PSObject.Properties['shipBranch'] -and -not [string]::IsNullOrWhiteSpace([string]$script:ClientConfig.shipBranch)) {
        $script:ShipBranch = [string]$script:ClientConfig.shipBranch
    }
    $profileNames = @($script:ClientConfig.profiles.PSObject.Properties | ForEach-Object { $_.Name })
    if ($profileNames.Count -eq 0) {
        $profileNames = @("AI 1", "AI 2", "Cursor", "Antigravity", "Windsurf", "VS Code", "Terminal", "Codex", "DeepSeek", "Hermes", "None")
    }

    $boardSeat1 = $null
    $boardSeat2 = $null
    $boardSeat3 = $null
    $boardSeat4 = $null
    $boardAiCount = 0
    if ($script:BlackboardPath) {
        # The board's own role table is authoritative over cached workspaces/boardSeats.
        $fileSeats = Get-BoardSeatsFromFile -Path $script:BlackboardPath
        $tableSeat1 = if ($fileSeats.Seat1 -and ($profileNames -contains $fileSeats.Seat1)) { $fileSeats.Seat1 } else { $null }
        $tableSeat2 = if ($fileSeats.Seat2 -and ($profileNames -contains $fileSeats.Seat2)) { $fileSeats.Seat2 } else { $null }
        $tableSeat3 = if ($fileSeats.Seat3 -and ($profileNames -contains $fileSeats.Seat3)) { $fileSeats.Seat3 } else { $null }
        $tableSeat4 = if ($fileSeats.Seat4 -and ($profileNames -contains $fileSeats.Seat4)) { $fileSeats.Seat4 } else { $null }

        $resolvedActive = Get-ResolvedFilesystemPath $script:BlackboardPath
        $wsSeat = $null
        if ($resolvedActive -and $script:ClientConfig.workspaces) {
            $wsSeat = @($script:ClientConfig.workspaces | Where-Object { $_ -and $_.boardPath -and (Test-SameFullPath $_.boardPath $resolvedActive) }) | Select-Object -First 1
        }
        $bsRec = $null
        if ($resolvedActive -and $script:ClientConfig.boardSeats) {
            $bsProp = @($script:ClientConfig.boardSeats.PSObject.Properties | Where-Object { $_.Name -and (Test-SameFullPath $_.Name $resolvedActive) }) | Select-Object -First 1
            if ($bsProp) { $bsRec = $bsProp.Value }
        }
        if ($wsSeat -and (-not [string]::IsNullOrWhiteSpace([string]$wsSeat.seat1) -or -not [string]::IsNullOrWhiteSpace([string]$wsSeat.seat2))) {
            $boardSeat1 = [string]$wsSeat.seat1
            $boardSeat2 = [string]$wsSeat.seat2
            if ($wsSeat.PSObject.Properties['seat3'] -and $wsSeat.seat3) { $boardSeat3 = [string]$wsSeat.seat3 }
            if ($wsSeat.PSObject.Properties['seat4'] -and $wsSeat.seat4) { $boardSeat4 = [string]$wsSeat.seat4 }
            if ($wsSeat.PSObject.Properties['aiCount']) { [void][int]::TryParse([string]$wsSeat.aiCount, [ref]$boardAiCount) }
        }
        if ($bsRec) {
            if (-not $boardSeat1) { $boardSeat1 = [string]$bsRec.seat1 }
            if (-not $boardSeat2) { $boardSeat2 = [string]$bsRec.seat2 }
            if (-not $boardSeat3 -and $bsRec.PSObject.Properties['seat3'] -and $bsRec.seat3) { $boardSeat3 = [string]$bsRec.seat3 }
            if (-not $boardSeat4 -and $bsRec.PSObject.Properties['seat4'] -and $bsRec.seat4) { $boardSeat4 = [string]$bsRec.seat4 }
            if (($boardAiCount -lt 1 -or $boardAiCount -gt 4) -and $bsRec.PSObject.Properties['aiCount']) {
                [void][int]::TryParse([string]$bsRec.aiCount, [ref]$boardAiCount)
            }
        }

        if ($tableSeat1) { $boardSeat1 = $tableSeat1 }
        if ($tableSeat2) { $boardSeat2 = $tableSeat2 }
        if ($tableSeat3) { $boardSeat3 = $tableSeat3 }
        if ($tableSeat4) { $boardSeat4 = $tableSeat4 }
        if ($fileSeats.Count -ge 3 -and $fileSeats.Count -gt $boardAiCount) { $boardAiCount = $fileSeats.Count }

        if ($resolvedActive -and ($tableSeat1 -or $tableSeat2 -or $tableSeat3 -or $tableSeat4)) {
            $corr1 = if ($tableSeat1) { $tableSeat1 } else { [string]$boardSeat1 }
            $corr2 = if ($tableSeat2) { $tableSeat2 } else { [string]$boardSeat2 }
            $corr3 = if ($tableSeat3) { $tableSeat3 } else { [string]$boardSeat3 }
            $corr4 = if ($tableSeat4) { $tableSeat4 } else { [string]$boardSeat4 }
            $corrObj = [PSCustomObject]@{ seat1 = $corr1; seat2 = $corr2 }
            if ($corr3) { $corrObj | Add-Member -NotePropertyName "seat3" -NotePropertyValue $corr3 -Force }
            if ($corr4) { $corrObj | Add-Member -NotePropertyName "seat4" -NotePropertyValue $corr4 -Force }
            if ($boardAiCount -ge 1 -and $boardAiCount -le 4) { $corrObj | Add-Member -NotePropertyName "aiCount" -NotePropertyValue $boardAiCount -Force }
            if ($wsSeat) {
                if ($corr1) { $wsSeat.seat1 = $corr1 }
                if ($corr2) { $wsSeat.seat2 = $corr2 }
                if ($corr3) { $wsSeat | Add-Member -NotePropertyName "seat3" -NotePropertyValue $corr3 -Force }
                if ($corr4) { $wsSeat | Add-Member -NotePropertyName "seat4" -NotePropertyValue $corr4 -Force }
                if ($boardAiCount -ge 1 -and $boardAiCount -le 4) { $wsSeat | Add-Member -NotePropertyName "aiCount" -NotePropertyValue $boardAiCount -Force }
            }
            if ($script:ClientConfig.boardSeats) {
                $script:ClientConfig.boardSeats | Add-Member -NotePropertyName $resolvedActive -NotePropertyValue $corrObj -Force
            }
        }
    }

    if ($cbSeat1Client) {
        $current1 = [string]$cbSeat1Client.SelectedItem
        $cbSeat1Client.Items.Clear()
        foreach ($p in $profileNames) {
            [void]$cbSeat1Client.Items.Add($p)
        }
        $target1 = if (-not $forceFromBoard -and $current1 -and $cbSeat1Client.Items.Contains($current1)) {
            $current1
        } elseif ($boardSeat1 -and $cbSeat1Client.Items.Contains($boardSeat1)) {
            $boardSeat1
        } elseif ($script:ClientConfig.seat1 -and $script:ClientConfig.seat1 -ne "Agent 1") {
            [string]$script:ClientConfig.seat1
        } else {
            "AI 1"
        }
        $idx1 = $cbSeat1Client.Items.IndexOf($target1)
        if ($idx1 -ge 0) { $cbSeat1Client.SelectedIndex = $idx1 } else { $cbSeat1Client.SelectedIndex = 0 }
    }

    if ($cbSeat2Client) {
        $current2 = [string]$cbSeat2Client.SelectedItem
        $cbSeat2Client.Items.Clear()
        foreach ($p in $profileNames) {
            [void]$cbSeat2Client.Items.Add($p)
        }
        $target2 = if (-not $forceFromBoard -and $current2 -and $cbSeat2Client.Items.Contains($current2)) {
            $current2
        } elseif ($boardSeat2 -and $cbSeat2Client.Items.Contains($boardSeat2)) {
            $boardSeat2
        } elseif ($script:ClientConfig.seat2 -and $script:ClientConfig.seat2 -ne "Agent 2") {
            [string]$script:ClientConfig.seat2
        } else {
            "AI 2"
        }
        $idx2 = $cbSeat2Client.Items.IndexOf($target2)
        if ($idx2 -ge 0) { $cbSeat2Client.SelectedIndex = $idx2 } else { $cbSeat2Client.SelectedIndex = 1 }
    }

    foreach ($extraSlot in @(3, 4)) {
        $cbExtra = Get-SeatClientCombo -Slot $extraSlot
        if (-not $cbExtra) { continue }
        $curExtra = [string]$cbExtra.SelectedItem
        $cbExtra.Items.Clear()
        foreach ($p in $profileNames) { [void]$cbExtra.Items.Add($p) }
        $boardExtra = if ($extraSlot -eq 3) { $boardSeat3 } else { $boardSeat4 }
        $propName = "seat$extraSlot"
        $cfgExtra = if ($script:ClientConfig -and $script:ClientConfig.PSObject.Properties[$propName]) { [string]$script:ClientConfig.$propName } else { "" }
        $defaultExtra = "AI $extraSlot"
        $targetExtra = if (-not $forceFromBoard -and $curExtra -and $cbExtra.Items.Contains($curExtra)) {
            $curExtra
        } elseif ($boardExtra -and $cbExtra.Items.Contains($boardExtra)) {
            $boardExtra
        } elseif ($cfgExtra -and $cbExtra.Items.Contains($cfgExtra)) {
            $cfgExtra
        } elseif ($cbExtra.Items.Contains($defaultExtra)) {
            $defaultExtra
        } else {
            [string]$profileNames[0]
        }
        $idxExtra = $cbExtra.Items.IndexOf($targetExtra)
        if ($idxExtra -ge 0) { $cbExtra.SelectedIndex = $idxExtra } else { $cbExtra.SelectedIndex = 0 }
    }

    # Never leak a previous board's global aiCount=4 into a board that has no saved per-board
    # aiCount (AG-164): prefer the board's own role-table row count (1..4), else default to 2.
    $initAiCount = 2
    if ($boardAiCount -ge 1 -and $boardAiCount -le 4) {
        $initAiCount = $boardAiCount
    } elseif ($fileSeats -and $fileSeats.Count -ge 1 -and $fileSeats.Count -le 4) {
        $initAiCount = $fileSeats.Count
    }
    Set-SelectedAiCount -Count $initAiCount

    Update-SeatClientLabels
    } finally {
        $script:SuppressSeatSave = $prevSuppressSeat
    }
}

function Confirm-DiscardUnsavedEdits {
    param([string]$actionName = "switching boards")
    if ($script:FormDirty) {
        if (-not (Test-ActiveClientIsLead)) {
            if ($txtStatus) { $txtStatus.Text = "Read-only client identity: unsaved edits were not saved to the shared board." }
            return $true
        }
        $res = [System.Windows.MessageBox]::Show(
            "You have unsaved changes in the Blackboard UI.`n`nDo you want to save before $actionName?`n`nYes = Save & Continue`nNo = Discard & Continue`nCancel = Stay here",
            "Unsaved Changes",
            [System.Windows.MessageBoxButton]::YesNoCancel,
            [System.Windows.MessageBoxImage]::Warning
        )
        if ($res -eq [System.Windows.MessageBoxResult]::Cancel) { return $false }
        if ($res -eq [System.Windows.MessageBoxResult]::Yes) {
            Save-BlackboardContent
        }
    }
    return $true
}

$script:SuppressBoardSwitch = $false

function Populate-RecentBoardsDropdown {
    if (-not $cbRecentBoards) { return }
    $script:SuppressBoardSwitch = $true
    try {
        $cbRecentBoards.Items.Clear()
        $reg = Get-ProjectRegistry
        $projects = @($reg.projects | Where-Object { $_ -and $_.path -and -not (Test-DisposableBoardPath (Get-ProjectBoardPath $_.path)) })
        $projects = @($projects | Sort-Object @{ Expression = { -not [bool]$_.pinned } }, @{ Expression = { [string]$_.lastOpenedUtc }; Descending = $true })

        $selectedIdx = -1
        $currentIdx = 0
        $activeRoot = ""
        if ($script:RepoRoot) { $activeRoot = (Get-CanonicalProjectPath $script:RepoRoot).ToLowerInvariant() }
        foreach ($proj in $projects) {
            $board = Get-ProjectBoardPath $proj.path
            $reachable = Test-PathQuick $board
            $item = New-Object System.Windows.Controls.ComboBoxItem
            $label = [string]$proj.name
            if (-not $reachable) {
                $fbBoard = Resolve-BoardFailoverTarget -BoardPath $board
                if ($fbBoard) {
                    $label = "⚠ $label (fallback ready)"
                } else {
                    $item.IsEnabled = $false
                    $server = ""
                    if ($board -match '^\\\\([^\\]+)\\') { $server = $Matches[1] }
                    $nameFailed = $false
                    if ($server -and $server -notmatch '^\d{1,3}(\.\d{1,3}){3}$') {
                        try { $null = [System.Net.Dns]::GetHostAddresses($server) } catch { $nameFailed = $true }
                    }
                    $label = if ($nameFailed) { "⛔ $label (name)" } else { "⛔ $label (offline)" }
                }
            }
            $item.Content = $label
            $item.Tag = $board
            $item.ToolTip = [string]$proj.path
            $cbRecentBoards.Items.Add($item) | Out-Null
            if ($activeRoot -and (
                ([string]$proj.path).ToLowerInvariant() -eq $activeRoot -or
                ($proj.PSObject.Properties['fallbackPath'] -and $proj.fallbackPath -and (Get-CanonicalProjectPath ([string]$proj.fallbackPath)).ToLowerInvariant() -eq $activeRoot)
            )) {
                $selectedIdx = $currentIdx
            }
            $currentIdx++
        }

        if ($selectedIdx -ge 0) {
            $cbRecentBoards.SelectedIndex = $selectedIdx
        }
    } finally {
        $script:SuppressBoardSwitch = $false
    }
}

function Update-BoardSourceIndicator {
    $state = Get-ProjectSourceState -RepoPath $script:RepoRoot
    $isFallback = ($state.ActiveSource -eq "fallback")
    if ($bdrFallbackBadge) {
        $bdrFallbackBadge.Visibility = if ($isFallback) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    }
    if ($txtBoardPath) {
        $hex = if ($isFallback) { "#F9E2AF" } else { "#89B4FA" }
        try {
            $txtBoardPath.Foreground = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
        } catch {}
    }
    if ($btnSwitchBoardSource) {
        if ($state.HasFallback) {
            $btnSwitchBoardSource.Visibility = [System.Windows.Visibility]::Visible
            if ($isFallback) {
                $btnSwitchBoardSource.Content = "⇄ Use Primary"
                $btnSwitchBoardSource.ToolTip = "Currently on fallback copy.`nSwitch back to primary: $($state.PrimaryPath)`nFallback: $($state.FallbackPath)"
            } else {
                $btnSwitchBoardSource.Content = "⇄ Use Fallback"
                $btnSwitchBoardSource.ToolTip = "Currently on primary copy.`nSwitch to fallback: $($state.FallbackPath)`nPrimary: $($state.PrimaryPath)"
            }
        } else {
            $btnSwitchBoardSource.Visibility = [System.Windows.Visibility]::Collapsed
        }
    }
}

function Switch-BoardSource {
    $state = Get-ProjectSourceState -RepoPath $script:RepoRoot
    if (-not $state.HasFallback) {
        if ($txtStatus) { $txtStatus.Text = "No fallback path configured for this project." }
        return
    }
    $targetLabel = if ($state.ActiveSource -eq "fallback") { "primary" } else { "fallback" }
    $targetRoot  = if ($state.ActiveSource -eq "fallback") { $state.PrimaryPath } else { $state.FallbackPath }
    $targetBoard = Get-ProjectBoardPath $targetRoot
    if (-not (Test-PathQuick $targetBoard)) {
        [System.Windows.MessageBox]::Show(
            "Cannot switch to $targetLabel board (unreachable):`n$targetBoard",
            "Switch Board Source",
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Warning
        ) | Out-Null
        return
    }
    if (-not (Confirm-DiscardUnsavedEdits -actionName "switching to $targetLabel board")) { return }
    Set-ActiveBlackboardPath -targetPath $targetBoard
}

function Set-ActiveBlackboardPath {
    param([string]$targetPath)
    
    if ([string]::IsNullOrWhiteSpace($targetPath)) { return }
    if (-not (Test-Path $targetPath)) {
        $fbBoard = Resolve-BoardFailoverTarget -BoardPath $targetPath
        if ($fbBoard) {
            $ans = [System.Windows.MessageBox]::Show(
                "Cannot reach primary board:`n$targetPath`n`nFail over to the local fallback copy?`n$fbBoard",
                "Board Connection Failed — Fallback Available",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
                $targetPath = $fbBoard
            } else {
                Populate-RecentBoardsDropdown
                return
            }
        } else {
            [System.Windows.MessageBox]::Show("Blackboard file not found: $targetPath", "Switch Blackboard", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
            Populate-RecentBoardsDropdown
            return
        }
    }
    if ($script:BlackboardPath -and ($script:BlackboardPath -ne $targetPath)) {
        Unlock-BoardLease $script:BlackboardPath
    }

    try {
        $resolved = Get-ResolvedFilesystemPath $targetPath
        $parentDir = Split-Path $resolved -Parent
        $isDotAi = ((Split-Path $parentDir -Leaf) -eq ".ai")
        
        $script:BlackboardPath = $resolved
        if ($isDotAi) {
            $script:AiDir = $parentDir
            $script:RepoRoot = Split-Path $parentDir -Parent
        } else {
            $script:AiDir = Join-Path $parentDir ".ai"
            $script:RepoRoot = $parentDir
        }
        $script:ProjectName = Split-Path $script:RepoRoot -Leaf
        $script:HistoryDir = Join-Path $script:AiDir "history"
        # HUM5: keep .ai/saved controller-local for network boards so snapshots do not bloat the SMB share.
        $script:SavedDir = if (Test-NetworkBoardPath $script:BlackboardPath) { Join-Path $script:ControllerAiDir "saved" } else { Join-Path $script:AiDir "saved" }
        $script:ExamplePath = Join-Path $script:AiDir "blackboard.example.md"
        $script:GitHubRepo = $null
        Save-LastOpenedRepo -repoPath $script:RepoRoot
        Register-Project -Path $script:RepoRoot | Out-Null

        foreach ($dir in @($script:AiDir, $script:HistoryDir, $script:SavedDir)) {
            if (-not (Test-Path $dir)) {
                New-Item -ItemType Directory -Force -Path $dir | Out-Null
            }
        }

        Populate-SeatClientDropdowns -forceFromBoard
        Save-ClientConfiguration
        Populate-RecentBoardsDropdown

        if ($txtBoardPath) {
            $txtBoardPath.Text = $script:BlackboardPath
            $txtBoardPath.ToolTip = "Active Blackboard.md path (Click to copy):`n$script:BlackboardPath"
        }
        Update-BoardSourceIndicator
        $window.Title = "AI Collab Controller - " + $script:AppVersion + " [" + $script:ProjectName + "]"

        $script:FormDirty = $false
        $script:LastReadBlackboardText = ""
        $script:AlignmentBaselineSet = $false
        $script:LastLoadedAlignment = ""
        $script:ObjectiveBaselineSet = $false
        $script:LastLoadedObjective = ""
        $script:BugsBaselineSet = $false
        $script:LastLoadedBugs = ""
        $script:HumanNotesBaselineSet = $false
        $script:LastLoadedHumanNotes = ""
        $script:LastCursorPad = $null
        $script:LastGeminiPad = $null
        $script:ActiveTurnOverride = $null
        Load-BlackboardIntoUI
        Update-BlackboardViewer -force
        $txtStatus.Text = "Switched active board to: $script:BlackboardPath (Project: $script:ProjectName)"
    } catch {
        [System.Windows.MessageBox]::Show("Failed to switch blackboard: $($_.Exception.Message)", "Error", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error)
    }
}

function Reload-ActiveBlackboard {
    param([switch]$force)
    if (-not (Test-Path $script:BlackboardPath)) {
        $fbBoard = Resolve-BoardFailoverTarget -BoardPath $script:BlackboardPath
        if ($fbBoard) {
            $ans = [System.Windows.MessageBox]::Show(
                "Lost connection to primary board:`n$script:BlackboardPath`n`nFail over to the local fallback copy?`n$fbBoard",
                "Board Connection Failed — Fallback Available",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
                Set-ActiveBlackboardPath -targetPath $fbBoard
            }
        } else {
            [System.Windows.MessageBox]::Show(
                "Board is unreachable:`n$script:BlackboardPath",
                "Board Connection Failed",
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Warning
            ) | Out-Null
        }
        return
    }
    if (-not $force) {
        if ($script:FormDirty) {
            $res = [System.Windows.MessageBox]::Show(
                "The form has unsaved edits. Reload from disk and discard those edits?",
                "Refresh from disk",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
        }
    }
    $script:FormDirty = $false
    $script:LastReadBlackboardText = ""
    $script:AlignmentBaselineSet = $false
    $script:LastLoadedAlignment = ""
    $script:ObjectiveBaselineSet = $false
    $script:LastLoadedObjective = ""
    $script:BugsBaselineSet = $false
    $script:LastLoadedBugs = ""
    $script:HumanNotesBaselineSet = $false
    $script:LastLoadedHumanNotes = ""
    $script:LastCursorPad = $null
    $script:LastGeminiPad = $null
    $script:ActiveTurnOverride = $null
    Populate-SeatClientDropdowns -forceFromBoard
    Load-BlackboardIntoUI
    Update-BlackboardViewer -force
    if ($txtStatus) {
        $txtStatus.Text = "Reloaded blackboard from disk (" + (Get-Date -Format "HH:mm:ss") + "): " + (Split-Path $script:BlackboardPath -Leaf)
    }
}

Populate-SeatClientDropdowns
Populate-RecentBoardsDropdown
Update-BoardSourceIndicator

if ($cbSeat1Client) {
    $cbSeat1Client.add_SelectionChanged({
        if ($script:SuppressSeatSave) { return }
        Update-SeatClientLabels
        Save-ClientConfiguration
        Mark-FormDirty
    })
}

if ($cbSeat2Client) {
    $cbSeat2Client.add_SelectionChanged({
        if ($script:SuppressSeatSave) { return }
        Update-SeatClientLabels
        Save-ClientConfiguration
        Mark-FormDirty
    })
}

if ($cbSeat3Client) {
    $cbSeat3Client.add_SelectionChanged({
        if ($script:SuppressSeatSave) { return }
        Update-SeatClientLabels
        Save-ClientConfiguration
        Mark-FormDirty
    })
}

if ($cbSeat4Client) {
    $cbSeat4Client.add_SelectionChanged({
        if ($script:SuppressSeatSave) { return }
        Update-SeatClientLabels
        Save-ClientConfiguration
        Mark-FormDirty
    })
}

if ($window) {
    $window.add_Closing({
        Unlock-BoardLease $script:BlackboardPath
        Save-ClientConfiguration
    })
}

if ($chkEnableTooltips) {
    $initialTooltips = if ($script:ClientConfig -and $null -ne $script:ClientConfig.tooltips) { [bool]$script:ClientConfig.tooltips } else { $true }
    $chkEnableTooltips.IsChecked = $initialTooltips
    Set-ControllerTooltips -enabled $initialTooltips

    $chkEnableTooltips.add_Checked({
        Set-ControllerTooltips -enabled $true
        Save-ClientConfiguration
        $txtStatus.Text = "Tooltips enabled across controller."
    })
    $chkEnableTooltips.add_Unchecked({
        Set-ControllerTooltips -enabled $false
        Save-ClientConfiguration
        $txtStatus.Text = "Tooltips disabled across controller."
    })
}

if ($chkAudioCue) {
    $initialAudio = if ($script:ClientConfig -and $null -ne $script:ClientConfig.audioCue) { [bool]$script:ClientConfig.audioCue } else { $false }
    $chkAudioCue.IsChecked = $initialAudio

    $chkAudioCue.add_Checked({
        Save-ClientConfiguration
        $txtStatus.Text = "Turn change audio chime enabled."
    })
    $chkAudioCue.add_Unchecked({
        Save-ClientConfiguration
        $txtStatus.Text = "Turn change audio chime disabled."
    })
}

function Update-PhaseSelectionLock {
    # HUM3: Keep manual phase selection enabled even when Auto Step is active.
    if ($cbPhase) {
        $cbPhase.IsEnabled = $true
    }
}

if ($cbAutoStepMode) {
    $initialAutoStep = if ($script:ClientConfig -and $null -ne $script:ClientConfig.autoStep) {
        if ($script:ClientConfig.autoStep -is [bool]) {
            if ($script:ClientConfig.autoStep) { "L3" } else { "Off" }
        } else {
            [string]$script:ClientConfig.autoStep
        }
    } else { "Off" }
    Set-AutoStepMode $initialAutoStep
    $cbAutoStepMode.add_SelectionChanged({
        Save-ClientConfiguration
        $mode = Get-AutoStepMode
        if ($mode -ne "Off") {
            $txtStatus.Text = "Auto step $mode. Gated sign-offs advance one enabled phase badge. Manual phase override stays available."
            Update-PhaseSelectionLock
            Check-PhaseAutoAdvance
        } else {
            $txtStatus.Text = "Auto step off. You can change the phase."
            Update-PhaseSelectionLock
        }
    })
    Update-PhaseSelectionLock
}

if ($chkAutoSwitchSeat) {
    $initialAutoSwitch = if ($script:ClientConfig -and $null -ne $script:ClientConfig.autoSwitchSeat) { [bool]$script:ClientConfig.autoSwitchSeat } else { $false }
    $chkAutoSwitchSeat.IsChecked = $initialAutoSwitch
    $chkAutoSwitchSeat.add_Click({
        Save-ClientConfiguration
    })
}

# Live Blackboard Text Viewer Window with Color/Diff Highlighting
$script:ViewerWindow = $null
$script:ViewerRtbBox = $null
$script:ViewerRawBox = $null
$script:ViewerStatus = $null
$script:ViewerBadge  = $null
$script:ViewerIsRaw  = $false
$script:ViewerLastText = ""

function Add-MarkdownRuns {
    param(
        $paragraph,
        [string]$text,
        $brushDefault,
        $brushBold,
        $brushCode
    )
    if ([string]::IsNullOrEmpty($text)) { return }
    $idx = 0
    foreach ($m in [regex]::Matches($text, '(\*\*[^*]+\*\*|`[^`]+`|\b(?:CUR|ANT|HUM)\d+\b)')) {
        if ($m.Index -gt $idx) {
            $r = New-Object System.Windows.Documents.Run ($text.Substring($idx, $m.Index - $idx))
            $r.Foreground = $brushDefault
            $paragraph.Inlines.Add($r) | Out-Null
        }
        $tok = $m.Value
        if ($tok.StartsWith("**")) {
            $r = New-Object System.Windows.Documents.Run ($tok.Substring(2, $tok.Length - 4))
            $r.Foreground = $brushBold
            $r.FontWeight = [System.Windows.FontWeights]::Bold
        } elseif ($tok.StartsWith('`')) {
            $r = New-Object System.Windows.Documents.Run ($tok.Substring(1, $tok.Length - 2))
            $r.Foreground = $brushCode
            $r.FontFamily = New-Object System.Windows.Media.FontFamily("Consolas")
        } else {
            $r = New-Object System.Windows.Documents.Run ($tok)
            $r.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
            $r.FontWeight = [System.Windows.FontWeights]::Bold
        }
        $paragraph.Inlines.Add($r) | Out-Null
        $idx = $m.Index + $m.Length
    }
    if ($idx -lt $text.Length) {
        $r = New-Object System.Windows.Documents.Run ($text.Substring($idx))
        $r.Foreground = $brushDefault
        $paragraph.Inlines.Add($r) | Out-Null
    }
}

function Render-MarkdownToFlowDocument {
    param(
        [string]$text,
        [switch]$ChatStyle
    )
    if ($null -eq $text) { $text = "" }
    $doc = New-Object System.Windows.Documents.FlowDocument
    $brushH1 = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89B4FA")
    $brushH2 = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CBA6F7")
    $brushH3 = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
    $brushDiffAdd = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
    $brushDiffDel = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
    $brushQuote = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FAB387")
    $brushTable = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#BAC2DE")
    $brushMuted = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#6C7086")
    $brushCheck = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
    $brushDefault = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
    $brushBold = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FFFFFF")
    $brushCode = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89B4FA")

    if ($ChatStyle) {
        $doc.PagePadding = New-Object System.Windows.Thickness(10)
        $doc.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
        $doc.FontFamily = New-Object System.Windows.Media.FontFamily("Segoe UI")
        $doc.FontSize = 13
        $doc.LineHeight = 22
    } else {
        $doc.PagePadding = New-Object System.Windows.Thickness(10)
        $doc.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
        $doc.FontFamily = New-Object System.Windows.Media.FontFamily("Consolas, Segoe UI")
        $doc.FontSize = 12
    }

    $lines = $text -split "\r?\n"
    foreach ($line in $lines) {
        $p = New-Object System.Windows.Documents.Paragraph
        $p.Margin = New-Object System.Windows.Thickness(0, 3, 0, 3)

        if ($line -match "^#\s+(.+)") {
            Add-MarkdownRuns $p $matches[1] $brushH1 $brushH1 $brushCode
            $p.FontWeight = [System.Windows.FontWeights]::Bold
            $p.FontSize = 15
            $p.Margin = New-Object System.Windows.Thickness(0, 8, 0, 3)
        }
        elseif ($line -match "^##\s+(.+)") {
            Add-MarkdownRuns $p $matches[1] $brushH2 $brushH2 $brushCode
            $p.FontWeight = [System.Windows.FontWeights]::Bold
            $p.FontSize = 13.5
            $p.Margin = New-Object System.Windows.Thickness(0, 7, 0, 2)
        }
        elseif ($line -match "^###\s+(.+)") {
            Add-MarkdownRuns $p $matches[1] $brushH3 $brushH3 $brushCode
            $p.FontWeight = [System.Windows.FontWeights]::Bold
            $p.Margin = New-Object System.Windows.Thickness(0, 5, 0, 1)
        }
        elseif ($ChatStyle -and $line -match "^(\s{2,})[-*]\s+(.+)$") {
            # Indented sub-bullet (level 2+)
            $indentSpaces = $matches[1].Length
            $leftMargin = [Math]::Min(14 * [Math]::Floor($indentSpaces / 2), 36)
            $p.Margin = New-Object System.Windows.Thickness($leftMargin, 2, 0, 2)
            Add-MarkdownRuns $p ("◦ " + $matches[2]) $brushDefault $brushBold $brushCode
        }
        elseif ($ChatStyle -and $line -match "^(\s{2,})(\d+[\.)]\s+.+)$") {
            # Indented numbered item
            $indentSpaces = $matches[1].Length
            $leftMargin = [Math]::Min(14 * [Math]::Floor($indentSpaces / 2), 36)
            $p.Margin = New-Object System.Windows.Thickness($leftMargin, 2, 0, 2)
            Add-MarkdownRuns $p $matches[2] $brushDefault $brushBold $brushCode
        }
        elseif ($line -match "^[-*]\s+(.+)$") {
            $topMargin = if ($ChatStyle) { 6 } else { 3 }
            $p.Margin = New-Object System.Windows.Thickness(0, $topMargin, 0, 2)
            Add-MarkdownRuns $p ("• " + $matches[1]) $brushDefault $brushBold $brushCode
        }
        elseif ($ChatStyle) {
            Add-MarkdownRuns $p $line $brushDefault $brushBold $brushCode
        }
        elseif ($line.StartsWith("+") -or $line -match "^\s*\+\s+") {
            $r = New-Object System.Windows.Documents.Run $line
            $r.Foreground = $brushDiffAdd
            $r.FontWeight = [System.Windows.FontWeights]::SemiBold
            $p.Inlines.Add($r) | Out-Null
        }
        elseif ($line.StartsWith("-") -and -not $line.StartsWith("---") -and ($line -match "error|fail|remove|delete|warning|drop|crash")) {
            $r = New-Object System.Windows.Documents.Run $line
            $r.Foreground = $brushDiffDel
            $r.FontWeight = [System.Windows.FontWeights]::SemiBold
            $p.Inlines.Add($r) | Out-Null
        }
        elseif ($line.StartsWith(">")) {
            $r = New-Object System.Windows.Documents.Run $line
            $r.Foreground = $brushQuote
            $p.Inlines.Add($r) | Out-Null
        }
        elseif ($line.StartsWith("|")) {
            $r = New-Object System.Windows.Documents.Run $line
            if ($line -match "\[x\]") {
                $r.Foreground = $brushCheck
            } else {
                $r.Foreground = $brushTable
            }
            $p.Inlines.Add($r) | Out-Null
        }
        elseif ($line.StartsWith("---")) {
            $r = New-Object System.Windows.Documents.Run "────────────────────────────────────────────────────────────"
            $r.Foreground = $brushMuted
            $p.Margin = New-Object System.Windows.Thickness(0, 4, 0, 4)
            $p.Inlines.Add($r) | Out-Null
        }
        else {
            Add-MarkdownRuns $p $line $brushDefault $brushBold $brushCode
        }
        $doc.Blocks.Add($p) | Out-Null
    }
    return $doc
}

function Show-BlackboardViewer {
    if ($script:ViewerWindow -and $script:ViewerWindow.IsVisible) {
        $script:ViewerWindow.Activate() | Out-Null
        Update-BlackboardViewer
        return
    }
    
    [xml]$viewXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Live Blackboard Output Viewer (Rich Highlight)"
        Height="750" Width="880"
        WindowStartupLocation="CenterScreen"
        Background="#181825" Foreground="#CDD6F4"
        FontFamily="Segoe UI">
    <Grid Margin="12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        
        <!-- Viewer Header -->
        <Border Grid.Row="0" Background="#1E1E2E" CornerRadius="6" Padding="10,6" Margin="0,0,0,8" BorderBrush="#313244" BorderThickness="1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="📄 LIVE BLACKBOARD OUTPUT (.ai/blackboard.md)" FontWeight="Bold" FontSize="12" Foreground="#89B4FA" VerticalAlignment="Center"/>
                    <TextBlock Name="txtViewerBadge" Text="🎨 Rich Highlight" FontSize="10" Foreground="#A6E3A1" Background="#313244" Padding="6,2" Margin="8,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <StackPanel Grid.Column="1" Orientation="Horizontal">
                    <Button Name="btnViewerToggle" Content="📝 Raw Edit Mode" Background="#313244" Foreground="#BAC2DE" Padding="10,3" Margin="0,0,6,0" FontWeight="SemiBold" Cursor="Hand"/>
                    <Button Name="btnViewerCopy" Content="📋 Copy All" Background="#313244" Foreground="#CDD6F4" Padding="10,3" Margin="0,0,6,0" FontWeight="SemiBold" Cursor="Hand"/>
                    <Button Name="btnViewerRefresh" Content="🔄 Refresh" Background="#313244" Foreground="#CDD6F4" Padding="10,3" Margin="0,0,6,0" FontWeight="SemiBold" Cursor="Hand"/>
                    <Button Name="btnViewerSave" Content="💾 Save Edits" Background="#89B4FA" Foreground="#11111B" Padding="10,3" FontWeight="Bold" Cursor="Hand" Visibility="Collapsed"/>
                </StackPanel>
            </Grid>
        </Border>
        
        <!-- Content Area -->
        <Border Grid.Row="1" Background="#1E1E2E" CornerRadius="6" Padding="4" BorderBrush="#45475A" BorderThickness="1">
            <Grid>
                <RichTextBox Name="rtbViewerContent" Background="#1E1E2E" Foreground="#CDD6F4" BorderThickness="0"
                             FontFamily="Consolas, Segoe UI" FontSize="12" IsReadOnly="True"
                             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"/>
                <TextBox Name="txtViewerRaw" Background="#1E1E2E" Foreground="#CDD6F4" BorderThickness="0"
                         FontFamily="Consolas" FontSize="12" AcceptsReturn="True" TextWrapping="Wrap"
                         VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                         Padding="8" Visibility="Collapsed"/>
            </Grid>
        </Border>
                 
        <!-- Viewer Footer -->
        <Border Grid.Row="2" Background="#11111B" CornerRadius="4" Padding="8,4" Margin="0,6,0,0">
            <TextBlock Name="txtViewerStatus" Text="Showing live color-highlighted content of .ai/blackboard.md" FontSize="11" Foreground="#A6ADC8"/>
        </Border>
    </Grid>
</Window>
"@
    $vReader = (New-Object System.Xml.XmlNodeReader $viewXaml)
    $script:ViewerWindow = [System.Windows.Markup.XamlReader]::Load($vReader)
    $script:ViewerRtbBox = $script:ViewerWindow.FindName("rtbViewerContent")
    $script:ViewerRawBox = $script:ViewerWindow.FindName("txtViewerRaw")
    $script:ViewerStatus = $script:ViewerWindow.FindName("txtViewerStatus")
    $script:ViewerBadge  = $script:ViewerWindow.FindName("txtViewerBadge")
    
    $btnViewerToggle  = $script:ViewerWindow.FindName("btnViewerToggle")
    $btnViewerCopy    = $script:ViewerWindow.FindName("btnViewerCopy")
    $btnViewerRefresh = $script:ViewerWindow.FindName("btnViewerRefresh")
    $btnViewerSave    = $script:ViewerWindow.FindName("btnViewerSave")
    
    $btnViewerToggle.add_Click({
        $script:ViewerIsRaw = -not $script:ViewerIsRaw
        if ($script:ViewerIsRaw) {
            $script:ViewerRtbBox.Visibility = [System.Windows.Visibility]::Collapsed
            $script:ViewerRawBox.Visibility = [System.Windows.Visibility]::Visible
            $btnViewerSave.Visibility = [System.Windows.Visibility]::Visible
            $btnViewerToggle.Content = "🎨 Rich View Mode"
            $script:ViewerBadge.Text = "📝 Raw Edit Mode"
            $script:ViewerBadge.Foreground = [System.Windows.Media.Brushes]::Gold
            if (Test-Path $script:BlackboardPath) {
                $script:ViewerRawBox.Text = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
            }
        } else {
            $script:ViewerRawBox.Visibility = [System.Windows.Visibility]::Collapsed
            $script:ViewerRtbBox.Visibility = [System.Windows.Visibility]::Visible
            $btnViewerSave.Visibility = [System.Windows.Visibility]::Collapsed
            $btnViewerToggle.Content = "📝 Raw Edit Mode"
            $script:ViewerBadge.Text = "🎨 Rich Highlight"
            $script:ViewerBadge.Foreground = [System.Windows.Media.Brushes]::LightGreen
            Update-BlackboardViewer
        }
    })
    
    $btnViewerCopy.add_Click({
        try {
            if (Test-Path $script:BlackboardPath) {
                $txt = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
                Safe-SetClipboard $txt
                $script:ViewerStatus.Text = "📋 Copied all blackboard text to clipboard (" + (Get-Date -Format "HH:mm:ss") + ")."
            }
        } catch {}
    })
    
    $btnViewerRefresh.add_Click({
        Update-BlackboardViewer -force
    })
    
    $btnViewerSave.IsEnabled = (Test-ActiveClientIsLead)
    $btnViewerSave.add_Click({
        if (-not (Test-ActiveClientIsLead)) {
            $script:ViewerStatus.Text = "Read-only: only Human (Lead) may save raw blackboard edits."
            return
        }
        try {
            if (-not (Lock-BoardLease $script:BlackboardPath)) {
                $script:ViewerStatus.Text = "Board lease is held by another machine."
                return
            }
            Write-TextAtomic -Path $script:BlackboardPath -Content $script:ViewerRawBox.Text
            $script:ViewerStatus.Text = "💾 Saved edits to .ai/blackboard.md (" + (Get-Date -Format "HH:mm:ss") + ")."
            Load-BlackboardIntoUI
        } catch {
            $script:ViewerStatus.Text = "Error saving edits: $_"
        }
    })
    
    Update-BlackboardViewer -force
    $script:ViewerWindow.Show()
}

function Update-BlackboardViewer {
    param([switch]$force)
    
    if ($script:ViewerWindow -and $script:ViewerWindow.IsVisible) {
        try {
            if (Test-Path $script:BlackboardPath) {
                $txt = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
                if ((-not $force) -and ($script:ViewerLastText -eq $txt)) {
                    return
                }
                $script:ViewerLastText = $txt
                if ($script:ViewerRtbBox -and (-not $script:ViewerIsRaw)) {
                    $offset = $script:ViewerRtbBox.VerticalOffset
                    $doc = Render-MarkdownToFlowDocument $txt
                    $script:ViewerRtbBox.Document = $doc
                    $script:ViewerRtbBox.Dispatcher.BeginInvoke([Action]{
                        $script:ViewerRtbBox.ScrollToVerticalOffset($offset)
                    }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
                    if ($script:ViewerStatus) {
                        $script:ViewerStatus.Text = "Color-highlighted from .ai/blackboard.md (" + (Get-Date -Format "HH:mm:ss") + ")."
                    }
                } elseif ($script:ViewerRawBox -and $script:ViewerIsRaw) {
                    if ($script:ViewerRawBox.Text -ne $txt) {
                        $offset = $script:ViewerRawBox.VerticalOffset
                        $script:ViewerRawBox.Text = $txt
                        $script:ViewerRawBox.Dispatcher.BeginInvoke([Action]{
                            $script:ViewerRawBox.ScrollToVerticalOffset($offset)
                        }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
                    }
                }
            }
        } catch {}
    }
}

$btnViewText.add_Click({ Show-BlackboardViewer })

# Review Git Diff Viewer Window (Read-Only)
$script:DiffViewerWindow = $null
$script:DiffViewerRtbBox = $null
$script:DiffViewerStatus = $null

function Test-PngPath {
    param([string]$path)
    return [bool]($path -and ($path -match '(?i)\.png$'))
}

function Add-PngPreview {
    param(
        $paragraph,
        [string]$fullPath,
        [string]$label
    )
    $caption = New-Object System.Windows.Documents.Run("$label`n")
    $caption.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89B4FA")
    $paragraph.Inlines.Add($caption)
    if (-not (Test-Path -LiteralPath $fullPath)) {
        $miss = New-Object System.Windows.Documents.Run("(PNG preview unavailable)`n")
        $miss.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#6C7086")
        $paragraph.Inlines.Add($miss)
        return
    }
    try {
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmp.CreateOptions = [System.Windows.Media.Imaging.BitmapCreateOptions]::IgnoreImageCache
        $bmp.UriSource = New-Object System.Uri (Get-ResolvedFilesystemPath $fullPath)
        $bmp.DecodePixelWidth = 420
        $bmp.EndInit()
        $bmp.Freeze()
        $img = New-Object System.Windows.Controls.Image
        $img.Source = $bmp
        $img.MaxWidth = 420
        $img.Margin = New-Object System.Windows.Thickness(0, 4, 0, 8)
        $paragraph.Inlines.Add((New-Object System.Windows.Documents.InlineUIContainer($img)))
        $paragraph.Inlines.Add((New-Object System.Windows.Documents.Run("`n")))
    } catch {
        $fail = New-Object System.Windows.Documents.Run("(PNG preview failed)`n")
        $fail.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
        $paragraph.Inlines.Add($fail)
    }
}

function Save-GitBlobToFile {
    param(
        [string]$spec,
        [string]$dest
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "git"
    $psi.WorkingDirectory = [string]$script:RepoRoot
    $psi.Arguments = "show --no-textconv `"$spec`""
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $fs = [System.IO.File]::Open($dest, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
    try {
        $proc.StandardOutput.BaseStream.CopyTo($fs)
    } finally {
        $fs.Close()
    }
    [void]$proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    return ($proc.ExitCode -eq 0 -and (Test-Path -LiteralPath $dest) -and ((Get-Item -LiteralPath $dest).Length -gt 8))
}

function Add-BlobPngPreview {
    param(
        $paragraph,
        [string]$spec,
        [string]$label
    )
    $tmp = Join-Path $env:TEMP ("bb-png-" + [System.IO.Path]::GetRandomFileName() + ".png")
    try {
        if (Save-GitBlobToFile -spec $spec -dest $tmp) {
            Add-PngPreview -paragraph $paragraph -fullPath $tmp -label $label
        }
    } finally {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}

function Add-CommittedPngPreview {
    param(
        $paragraph,
        [string]$line,
        [string]$upstream
    )
    if ($line -match 'Binary files a/(.+\.png) and /dev/null differ') {
        $rel = $Matches[1].Trim().Trim('"')
        if ($upstream) {
            Add-BlobPngPreview -paragraph $paragraph -spec "${upstream}:${rel}" -label "PNG deleted (was at ${upstream}): $rel"
        }
        return
    }
    $oldRel = $null
    $newRel = $null
    if ($line -match 'Binary files /dev/null and b/(.+\.png) differ') {
        $newRel = $Matches[1].Trim().Trim('"')
    } elseif ($line -match 'Binary files a/(.+\.png) and b/(.+\.png) differ') {
        $oldRel = $Matches[1].Trim().Trim('"')
        $newRel = $Matches[2].Trim().Trim('"')
    } else {
        return
    }
    if ($oldRel -and $upstream) {
        Add-BlobPngPreview -paragraph $paragraph -spec "${upstream}:${oldRel}" -label "PNG before (${upstream}): $oldRel"
    }
    if ($newRel) {
        Add-BlobPngPreview -paragraph $paragraph -spec "HEAD:${newRel}" -label "PNG at HEAD: $newRel"
    }
}

function Add-WorktreePngPreview {
    param(
        $paragraph,
        [string]$line
    )
    if ($line -match 'Binary files a/(.+\.png) and /dev/null differ') {
        $rel = $Matches[1].Trim().Trim('"')
        Add-BlobPngPreview -paragraph $paragraph -spec "HEAD:${rel}" -label "PNG deleted (removed from the working tree; was at HEAD): $rel"
        return
    }
    if ($line -match 'Binary files .+ and b/(.+\.png) differ') {
        $rel = $Matches[1].Trim().Trim('"')
        $fullPath = Join-Path $script:RepoRoot $rel
        if (Test-Path -LiteralPath $fullPath) {
            Add-PngPreview -paragraph $paragraph -fullPath $fullPath -label "PNG preview: $rel"
        } else {
            Add-BlobPngPreview -paragraph $paragraph -spec "HEAD:${rel}" -label "PNG deleted (removed from the working tree; was at HEAD): $rel"
        }
    }
}

function Update-ReviewDiffViewer {
    if (-not $script:DiffViewerWindow -or -not $script:DiffViewerWindow.IsVisible) { return }
    try {
        $targetUpstream = (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>$null)
        if (-not $targetUpstream) {
            if (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot rev-parse --verify origin/main 2>$null) {
                $targetUpstream = "origin/main"
            } elseif (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot rev-parse --verify origin/master 2>$null) {
                $targetUpstream = "origin/master"
            }
        }

        $commitsAhead = if ($targetUpstream) {
            @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot log --oneline "$targetUpstream..HEAD" 2>$null)
        } else { @() }

        $branchDiff = if ($targetUpstream -and $commitsAhead.Count -gt 0) {
            @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot diff "$targetUpstream..HEAD" 2>$null)
        } else { @() }

        $diffRaw = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot diff HEAD 2>$null)
        $statusRaw = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot status --short 2>$null)
        
        $doc = New-Object System.Windows.Documents.FlowDocument
        $doc.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
        $doc.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
        $doc.FontFamily = New-Object System.Windows.Media.FontFamily("Consolas, Courier New, monospace")
        $doc.FontSize = 12
        $doc.PagePadding = New-Object System.Windows.Thickness(10)

        # 1. Git Status
        if ($statusRaw.Count -gt 0) {
            $pStat = New-Object System.Windows.Documents.Paragraph
            $pStat.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
            $pStat.Inlines.Add((New-Object System.Windows.Documents.Run("=== GIT STATUS (Changed & Untracked Files) ===`n") -property @{ FontWeight = [System.Windows.FontWeights]::Bold; Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF") }))
            foreach ($s in $statusRaw) {
                $col = if ($s.StartsWith("??")) { "#F38BA8" } elseif ($s.StartsWith(" M") -or $s.StartsWith("M ")) { "#A6E3A1" } else { "#89B4FA" }
                $pStat.Inlines.Add((New-Object System.Windows.Documents.Run("$s`n") -property @{ Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($col) }))
            }
            $doc.Blocks.Add($pStat)
        }

        # 2. Commits Ahead of Upstream
        if ($commitsAhead.Count -gt 0) {
            $pCommits = New-Object System.Windows.Documents.Paragraph
            $pCommits.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
            $pCommits.Inlines.Add((New-Object System.Windows.Documents.Run("=== COMMITS ON BRANCH (Ahead of $($targetUpstream): $($commitsAhead.Count)) ===`n") -property @{ FontWeight = [System.Windows.FontWeights]::Bold; Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF") }))
            foreach ($c in $commitsAhead) {
                $pCommits.Inlines.Add((New-Object System.Windows.Documents.Run("  • $c`n") -property @{ Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89DCEB") }))
            }
            $doc.Blocks.Add($pCommits)
        }

        # 3. Clean check
        if ($diffRaw.Count -eq 0 -and $statusRaw.Count -eq 0 -and $branchDiff.Count -eq 0) {
            $pClean = New-Object System.Windows.Documents.Paragraph
            $pClean.Margin = New-Object System.Windows.Thickness(0, 10, 0, 0)
            $pClean.Inlines.Add((New-Object System.Windows.Documents.Run("Working tree clean. No uncommitted changes or branch commits ahead of upstream detected.") -property @{ Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1"); FontStyle = [System.Windows.FontStyles]::Italic }))
            $doc.Blocks.Add($pClean)
        }

        # 4. Committed Diff (Upstream..HEAD)
        if ($branchDiff.Count -gt 0) {
            $pBranch = New-Object System.Windows.Documents.Paragraph
            $pBranch.Margin = New-Object System.Windows.Thickness(0, 8, 0, 0)
            $pBranch.Inlines.Add((New-Object System.Windows.Documents.Run("=== COMMITTED DIFF ($targetUpstream..HEAD) ===`n") -property @{ FontWeight = [System.Windows.FontWeights]::Bold; Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89B4FA") }))
            foreach ($line in $branchDiff) {
                $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
                $weight = [System.Windows.FontWeights]::Normal
                if ($line.StartsWith("diff --git") -or $line.StartsWith("index ")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CBA6F7")
                    $weight = [System.Windows.FontWeights]::Bold
                } elseif ($line.StartsWith("--- ") -or $line.StartsWith("+++ ")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FAB387")
                    $weight = [System.Windows.FontWeights]::Bold
                } elseif ($line.StartsWith("@@")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89DCEB")
                    $weight = [System.Windows.FontWeights]::SemiBold
                } elseif ($line.StartsWith("+")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
                } elseif ($line.StartsWith("-")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
                }
                $run = New-Object System.Windows.Documents.Run("$line`n")
                $run.Foreground = $brush
                $run.FontWeight = $weight
                $pBranch.Inlines.Add($run)
                Add-CommittedPngPreview -paragraph $pBranch -line $line -upstream $targetUpstream
            }
            $doc.Blocks.Add($pBranch)
        }

        # 5. Uncommitted Diff (HEAD vs Working Tree)
        if ($diffRaw.Count -gt 0) {
            $pDiff = New-Object System.Windows.Documents.Paragraph
            $pDiff.Margin = New-Object System.Windows.Thickness(0, 8, 0, 0)
            $pDiff.Inlines.Add((New-Object System.Windows.Documents.Run("=== UNCOMMITTED DIFF (Working Tree vs HEAD) ===`n") -property @{ FontWeight = [System.Windows.FontWeights]::Bold; Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1") }))
            foreach ($line in $diffRaw) {
                $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
                $weight = [System.Windows.FontWeights]::Normal
                if ($line.StartsWith("diff --git") -or $line.StartsWith("index ")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CBA6F7")
                    $weight = [System.Windows.FontWeights]::Bold
                } elseif ($line.StartsWith("--- ") -or $line.StartsWith("+++ ")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FAB387")
                    $weight = [System.Windows.FontWeights]::Bold
                } elseif ($line.StartsWith("@@")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89DCEB")
                    $weight = [System.Windows.FontWeights]::SemiBold
                } elseif ($line.StartsWith("+")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
                } elseif ($line.StartsWith("-")) {
                    $brush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
                }
                $run = New-Object System.Windows.Documents.Run("$line`n")
                $run.Foreground = $brush
                $run.FontWeight = $weight
                $pDiff.Inlines.Add($run)
                Add-WorktreePngPreview -paragraph $pDiff -line $line
            }
            $doc.Blocks.Add($pDiff)
        }

        # 6. Render contents of untracked files
        $untrackedEntries = @($statusRaw | Where-Object { $_.StartsWith("??") })
        if ($untrackedEntries.Count -gt 0) {
            $pUntracked = New-Object System.Windows.Documents.Paragraph
            $pUntracked.Margin = New-Object System.Windows.Thickness(0, 10, 0, 0)
            $pUntracked.Inlines.Add((New-Object System.Windows.Documents.Run("=== UNTRACKED FILES CONTENT ===`n") -property @{ FontWeight = [System.Windows.FontWeights]::Bold; Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FAB387") }))
            foreach ($entry in $untrackedEntries) {
                $relPath = $entry.Substring(2).Trim().Trim('"')
                $fullPath = Join-Path $script:RepoRoot $relPath
                if ((Test-Path $fullPath) -and -not (Test-Path $fullPath -PathType Container)) {
                    $pUntracked.Inlines.Add((New-Object System.Windows.Documents.Run("--- /dev/null`n+++ b/$relPath`n") -property @{ FontWeight = [System.Windows.FontWeights]::Bold; Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CBA6F7") }))
                    if (Test-PngPath $relPath) {
                        Add-PngPreview -paragraph $pUntracked -fullPath $fullPath -label "PNG preview: $relPath"
                        continue
                    }
                    try {
                        $uLines = @(Get-Content -Path $fullPath -TotalCount 300 -ErrorAction SilentlyContinue)
                        foreach ($ul in $uLines) {
                            $r = New-Object System.Windows.Documents.Run("+$ul`n")
                            $r.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
                            $pUntracked.Inlines.Add($r)
                        }
                        if ((Get-Content -Path $fullPath -ErrorAction SilentlyContinue | Measure-Object).Count -gt 300) {
                            $pUntracked.Inlines.Add((New-Object System.Windows.Documents.Run("[... content truncated after 300 lines ...]`n") -property @{ Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#6C7086"); FontStyle = [System.Windows.FontStyles]::Italic }))
                        }
                    } catch {}
                }
            }
            $doc.Blocks.Add($pUntracked)
        }

        $script:DiffViewerRtbBox.Document = $doc
        if ($script:DiffViewerStatus) {
            $script:DiffViewerStatus.Text = "Diff updated (" + (Get-Date -Format "HH:mm:ss") + "). Ahead: $($commitsAhead.Count) commit(s) | Uncommitted lines: " + $diffRaw.Count + " | Changed files: " + $statusRaw.Count
        }
    } catch {
        if ($script:DiffViewerStatus) {
            $script:DiffViewerStatus.Text = "Error rendering diff: $_"
        }
    }
}

function Show-ReviewDiffViewer {
    if ($script:DiffViewerWindow -and $script:DiffViewerWindow.IsVisible) {
        $script:DiffViewerWindow.Activate() | Out-Null
        Update-ReviewDiffViewer
        return
    }
    
    [xml]$diffXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Review Git Diff Viewer (Read-Only)"
        Height="720" Width="880"
        WindowStartupLocation="CenterScreen"
        Background="#181825" Foreground="#CDD6F4"
        FontFamily="Segoe UI">
    <Grid Margin="12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        
        <!-- Diff Viewer Header -->
        <Border Grid.Row="0" Background="#1E1E2E" CornerRadius="6" Padding="10,6" Margin="0,0,0,8" BorderBrush="#313244" BorderThickness="1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="🔍 REVIEW GIT DIFF (Working Tree &amp; Branch Commits)" FontWeight="Bold" FontSize="12" Foreground="#A6E3A1" VerticalAlignment="Center"/>
                    <TextBlock Text="🔒 Read-Only" FontSize="10" Foreground="#BAC2DE" Background="#313244" Padding="6,2" Margin="8,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <StackPanel Grid.Column="1" Orientation="Horizontal">
                    <Button Name="btnDiffCopy" Content="📋 Copy Diff" Background="#313244" Foreground="#CDD6F4" Padding="10,3" Margin="0,0,6,0" FontWeight="SemiBold" Cursor="Hand"/>
                    <Button Name="btnDiffRefresh" Content="🔄 Refresh" Background="#313244" Foreground="#A6E3A1" Padding="10,3" FontWeight="SemiBold" Cursor="Hand"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- Diff Content RichTextBox -->
        <Border Grid.Row="1" Background="#11111B" CornerRadius="6" BorderBrush="#313244" BorderThickness="1" Padding="4">
            <RichTextBox Name="rtbDiffContent" IsReadOnly="True" IsTabStop="False" IsUndoEnabled="False"
                         VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                         Background="#11111B" Foreground="#CDD6F4" BorderThickness="0" Padding="8,6"
                         FontFamily="Consolas, Courier New, monospace" FontSize="12"/>
        </Border>

        <!-- Diff Status Footer -->
        <Border Grid.Row="2" Background="#1E1E2E" CornerRadius="4" Padding="8,4" Margin="0,6,0,0" BorderBrush="#313244" BorderThickness="1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock Name="txtDiffStatus" Text="Ready." FontSize="11" Foreground="#BAC2DE" VerticalAlignment="Center"/>
                <TextBlock Grid.Column="1" Text="git diff upstream..HEAD + working tree" FontSize="10" Foreground="#6C7086" VerticalAlignment="Center"/>
            </Grid>
        </Border>
    </Grid>
</Window>
"@

    $reader = New-Object System.Xml.XmlNodeReader($diffXaml)
    $diffWin = [System.Windows.Markup.XamlReader]::Load($reader)
    $script:DiffViewerWindow = $diffWin
    $script:DiffViewerRtbBox = $diffWin.FindName("rtbDiffContent")
    $script:DiffViewerStatus = $diffWin.FindName("txtDiffStatus")
    $btnCopy = $diffWin.FindName("btnDiffCopy")
    $btnRefresh = $diffWin.FindName("btnDiffRefresh")

    $btnRefresh.add_Click({ Update-ReviewDiffViewer })
    $btnCopy.add_Click({
        try {
            $diffText = [System.Collections.Generic.List[string]]::new()
            $targetUpstream = (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>$null)
            if (-not $targetUpstream) {
                if (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot rev-parse --verify origin/main 2>$null) { $targetUpstream = "origin/main" }
            }
            if ($targetUpstream) {
                $commits = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot log --oneline "$targetUpstream..HEAD" 2>$null)
                if ($commits.Count -gt 0) {
                    [void]$diffText.Add("=== COMMITS ON BRANCH (Ahead of $($targetUpstream): $($commits.Count)) ===")
                    foreach ($c in $commits) { [void]$diffText.Add("  • $c") }
                    [void]$diffText.Add("")
                    $bDiff = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot diff "$targetUpstream..HEAD" 2>$null)
                    if ($bDiff.Count -gt 0) {
                        [void]$diffText.Add("=== COMMITTED DIFF ($targetUpstream..HEAD) ===")
                        [void]$diffText.AddRange($bDiff)
                        [void]$diffText.Add("")
                    }
                }
            }
            $raw = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot diff HEAD 2>$null)
            if ($raw.Count -gt 0) {
                [void]$diffText.Add("=== UNCOMMITTED DIFF (Working Tree vs HEAD) ===")
                [void]$diffText.AddRange($raw)
                [void]$diffText.Add("")
            }
            $statusRaw = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot status --short 2>$null)
            $untrackedEntries = @($statusRaw | Where-Object { $_.StartsWith("??") })
            if ($untrackedEntries.Count -gt 0) {
                [void]$diffText.Add("=== UNTRACKED FILES ===")
                foreach ($entry in $untrackedEntries) {
                    $relPath = $entry.Substring(2).Trim().Trim('"')
                    $fullPath = Join-Path $script:RepoRoot $relPath
                    if ((Test-Path $fullPath) -and -not (Test-Path $fullPath -PathType Container)) {
                        if (Test-PngPath $relPath) {
                            [void]$diffText.Add("PNG (shown in the diff viewer, not copied as text): $relPath")
                            continue
                        }
                        [void]$diffText.Add("--- /dev/null")
                        [void]$diffText.Add("+++ b/$relPath")
                        $uLines = @(Get-Content -Path $fullPath -TotalCount 300 -ErrorAction SilentlyContinue)
                        foreach ($ul in $uLines) { [void]$diffText.Add("+$ul") }
                    }
                }
            }
            if ($diffText.Count -gt 0) {
                [System.Windows.Clipboard]::SetText(($diffText -join "`n"))
                $script:DiffViewerStatus.Text = "Diff (including branch commits & untracked files) copied to clipboard."
            } else {
                $script:DiffViewerStatus.Text = "Nothing to copy (working tree clean and no commits ahead)."
            }
        } catch {
            $script:DiffViewerStatus.Text = "Copy failed: $_"
        }
    })

    $diffWin.add_Closed({
        $script:DiffViewerWindow = $null
        $script:DiffViewerRtbBox = $null
        $script:DiffViewerStatus = $null
    })

    $diffWin.Show()
    Update-ReviewDiffViewer
}

if ($btnViewDiff) {
    $btnViewDiff.add_Click({ Show-ReviewDiffViewer })
}

# Side-by-Side Scratchpad Compare Viewer Window (Modeless Pop-Out)
$script:CompareViewerWindow = $null
$script:CompareViewerRtb1 = $null
$script:CompareViewerRtb2 = $null
$script:CompareViewerStatus = $null
$script:CompareViewerBtnPromote = $null
$script:CompareViewerLastS1Text = ""
$script:CompareViewerLastS2Text = ""
$script:CompareViewerHeaderInfo = $null
$script:CompareViewerSeat1Header = $null
$script:CompareViewerSeat2Header = $null

function Get-AgreedSentences {
    param(
        [string]$pad,
        [switch]$LatestPerTopic
    )
    $out = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrEmpty($pad)) { return @() }
    $pattern = '(?im)^\s*[-*]?\s*`?(?:-\s*)?`?\*\*Agreed\*\*`?\s*:\s*(.+)$'
    $topicIdx = @{}
    foreach ($m in [regex]::Matches($pad, $pattern)) {
        # Whitespace only. The capture group is everything after "**Agreed**:", so every
        # backtick in it belongs to the sentence.
        $val = $m.Groups[1].Value.Trim()
        if ($val -match '(?i)^\s*[*◦\-`"]*?\s*(?:Summary|Next)\b') { continue }
        if ($LatestPerTopic) {
            # Skip drafts explicitly struck through or marked superseded/withdrawn/retired/abandoned.
            if ($val -match '~~.+~~' -or $val -match '(?i)\b(?:superseded|withdrawn|retired|abandoned)\b') { continue }
            $topicKey = ""
            $cleanTopic = $val -replace '^\s*', ''
            # Key only on explicit decision/revision identifiers (e.g. [AG-12], [DEC-1], [D-2], id:foo, or hum28_root_causes),
            # NOT bare leading ticket numbers like HUM28 (which collapse distinct decisions for the same ticket).
            if ($cleanTopic -match '(?i)^`?\[((?:AG|DEC|D)-\d+|ID:[A-Z0-9_-]+)\]') {
                $topicKey = $Matches[1].ToUpperInvariant()
            } elseif ($cleanTopic -match '(?i)^`?(?:the\s+)?`?(HUM\d+_[A-Z0-9_]+)\b') {
                $topicKey = $Matches[1].ToUpperInvariant()
            }
            if ($topicKey) {
                if ($topicIdx.ContainsKey($topicKey)) {
                    $out[$topicIdx[$topicKey]] = $val
                } else {
                    $topicIdx[$topicKey] = $out.Count
                    [void]$out.Add($val)
                }
                continue
            }
        }
        if ($val -and ($out -notcontains $val)) { [void]$out.Add($val) }
    }
    return @($out)
}

function Test-HasAgreeToken {
    param([string]$pad)
    if ([string]::IsNullOrEmpty($pad)) { return $false }
    return [regex]::IsMatch($pad, '(?im)^\s*[-*]?\s*`?(?:-\s*)?`?\*\*Agree\*\*`?\s*:?\s*$')
}

function Test-AgreedSentenceMatch {
    param([string]$a, [string]$b)
    if ([string]::IsNullOrWhiteSpace($a) -or [string]::IsNullOrWhiteSpace($b)) { return $false }
    if (Test-AlignmentRepeat $a $b) { return $true }
    $stripCore = {
        param([string]$line)
        $s = $line -replace '^\s*\[AG-\d+\]\s*', ''
        $s = $s -replace '`', ''
        # Strip trailing parentheticals (e.g. "(lands after...)" or "(Hermes + Antigravity)")
        while ($s -match '\s*\([^()]*\)\.?\s*$') {
            $s = $s -replace '\s*\([^()]*\)\.?\s*$', ''
        }
        $s = ($s -replace '\s+', ' ').Trim().TrimEnd('.')
        return $s
    }
    $cA = & $stripCore $a
    $cB = & $stripCore $b
    if ([string]::IsNullOrEmpty($cA) -or [string]::IsNullOrEmpty($cB)) { return $false }
    if ($cA.Equals($cB, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }

    $getTopicKey = {
        param([string]$line)
        $clean = $line -replace '^\s*\[AG-\d+\]\s*', ''
        if ($clean -match '(?i)^\s*(?:the\s+)?`?(?:\[(AG-\d+)\]|(HUM\d+_[A-Z0-9_]+)|(HUM\d+|CUR\d+|ANT\d+)\b)') {
            if ($Matches[1]) { return $Matches[1].ToUpperInvariant() }
            if ($Matches[2]) { return $Matches[2].ToUpperInvariant() }
            if ($Matches[3]) { return $Matches[3].ToUpperInvariant() }
        }
        return ""
    }
    $kA = & $getTopicKey $a
    $kB = & $getTopicKey $b
    if ($kA -and $kB) {
        return ($kA -eq $kB)
    }

    $short = if ($cA.Length -le $cB.Length) { $cA } else { $cB }
    $long  = if ($cA.Length -le $cB.Length) { $cB } else { $cA }
    if ($short.Length -ge 24 -and $long.IndexOf($short, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
        return $true
    }

    $wA = @(Get-AlignmentWords $cA)
    $wB = @(Get-AlignmentWords $cB)
    if ($wA.Count -gt 0 -and $wB.Count -gt 0) {
        $setA = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $setB = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($w in $wA) { [void]$setA.Add($w) }
        foreach ($w in $wB) { [void]$setB.Add($w) }
        $inter = 0
        foreach ($w in $setA) { if ($setB.Contains($w)) { $inter++ } }
        $union = $setA.Count + $setB.Count - $inter
        if ($union -gt 0 -and (($inter / $union) -ge 0.65)) { return $true }
    }
    return $false
}

function Get-LatestPadTurnSection {
    param([string]$pad)
    if ([string]::IsNullOrWhiteSpace($pad)) { return "" }
    $turnPat = '(?im)^-\s+\*\*(?:Discuss|Plan|Advise|Implement|Review|Test|Debrief|Reconcile)\b'
    $matches = [regex]::Matches($pad, $turnPat)
    if ($matches.Count -eq 0) { return $pad }
    return $pad.Substring($matches[$matches.Count - 1].Index)
}

function Get-SharedAgreedLines {
    param([string]$pad1, [string]$pad2)
    # Only the latest turn of each pad is eligible. Older turns remain as history,
    # but must not be re-promoted after a later correction (even if both pads once
    # contained the same superseded wording).
    $latestPad1 = Get-LatestPadTurnSection $pad1
    $latestPad2 = Get-LatestPadTurnSection $pad2
    $left = @(Get-AgreedSentences $latestPad1 -LatestPerTopic)
    $right = @(Get-AgreedSentences $latestPad2 -LatestPerTopic)
    $shared = New-Object System.Collections.Generic.List[string]
    $add = {
        param($text, [bool]$exactOnly = $false)
        $txt = [string]$text
        for ($i = 0; $i -lt $shared.Count; $i++) {
            if ($shared[$i].Equals($txt, [System.StringComparison]::OrdinalIgnoreCase)) { return }
            if (-not $exactOnly -and (Test-AgreedSentenceMatch $shared[$i] $txt)) {
                $shared[$i] = $txt
                return
            }
        }
        [void]$shared.Add($txt)
    }
    # A bare **Agree** token only ratifies the OTHER pad's latest turn block, never historical Turn 1 drafts.
    # Semantically dedupe across pads so both-pads-bare-Agree with paraphrased lines does not emit duplicates (AG-94).
    if (Test-HasAgreeToken $latestPad2) { foreach ($s in $left) { & $add $s $true } }
    if (Test-HasAgreeToken $latestPad1) { foreach ($s in $right) { & $add $s } }
    foreach ($s in $left) {
        foreach ($t in $right) {
            if (Test-AgreedSentenceMatch $s $t) {
                $pick = if ($t.Length -ge $s.Length) { $t } else { $s }
                & $add $pick
            }
        }
    }
    return @($shared)
}

function Render-ScratchpadCompareDoc {
    param([string]$text, [string]$seatTitle)
    $doc = New-Object System.Windows.Documents.FlowDocument
    $doc.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
    $doc.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
    $doc.FontFamily = New-Object System.Windows.Media.FontFamily("Segoe UI")
    $doc.FontSize = 14
    $doc.PagePadding = New-Object System.Windows.Thickness(12, 10, 12, 10)

    $lines = $text -split "\r?\n"
    foreach ($line in $lines) {
        $p = New-Object System.Windows.Documents.Paragraph
        $p.LineHeight = 22
        $top = 0
        if ($line -match '^\s*-\s+\*\*') { $top = 10 }
        if ([string]::IsNullOrWhiteSpace($line)) {
            $p.Margin = New-Object System.Windows.Thickness(0, 6, 0, 6)
            $line = " "
        } else {
            $p.Margin = New-Object System.Windows.Thickness(0, $top, 0, 8)
        }

        $run = New-Object System.Windows.Documents.Run($line)
        if ($line -match '(?i)^\s*[-*]?\s*`?[-*]?\s*`?\*\*(?:Agreed|Agree)\*\*') {
            # Highlight agreement lines in mint green
            $p.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E3A2F")
            $run.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
            $run.FontWeight = [System.Windows.FontWeights]::Bold
        } elseif ($line -match '^###\s+') {
            $run.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89B4FA")
            $run.FontWeight = [System.Windows.FontWeights]::Bold
        } elseif ($line -match '^####\s+') {
            $run.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
            $run.FontWeight = [System.Windows.FontWeights]::Bold
        } elseif ($line -match '^\s*-\s+\*\*(?:advise|plan|implement|review|test)\*\*') {
            $run.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CBA6F7")
            $run.FontWeight = [System.Windows.FontWeights]::SemiBold
        }
        $p.Inlines.Add($run)
        $doc.Blocks.Add($p)
    }
    return $doc
}

function Update-CompareTurnsViewer {
    if (-not $script:CompareViewerWindow -or -not $script:CompareViewerWindow.IsVisible) { return }
    try {
        $s1 = Get-Seat1Client
        $s2 = Get-Seat2Client

        if ($script:CompareViewerSeat1Header) { $script:CompareViewerSeat1Header.Text = "$s1 Scratchpad (Seat 1)" }
        if ($script:CompareViewerSeat2Header) { $script:CompareViewerSeat2Header.Text = "$s2 Scratchpad (Seat 2)" }

        $raw = if (Test-Path $script:BlackboardPath) { [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8) } else { "" }
        $s1Esc = [regex]::Escape($s1)
        $s2Esc = [regex]::Escape($s2)
        $pad1 = Get-LastMarkdownBody $raw "(?:###|##)\s+(?:$s1Esc|Cursor|Agent\s*1|AI\s*1)(?:\s+Scratchpad)?"
        $pad2 = Get-LastMarkdownBody $raw "(?:###|##)\s+(?:$s2Esc|Gemini(?:\s+\(Antigravity\))?|Agent\s*2|AI\s*2)(?:\s+Scratchpad)?"

        if ($pad1 -ne $script:CompareViewerLastS1Text -or -not $script:CompareViewerRtb1.Document) {
            $script:CompareViewerLastS1Text = $pad1
            $script:CompareViewerRtb1.Document = Render-ScratchpadCompareDoc -text $pad1 -seatTitle $s1
        }
        if ($pad2 -ne $script:CompareViewerLastS2Text -or -not $script:CompareViewerRtb2.Document) {
            $script:CompareViewerLastS2Text = $pad2
            $script:CompareViewerRtb2.Document = Render-ScratchpadCompareDoc -text $pad2 -seatTitle $s2
        }

        $matchedAgreed = @(Get-SharedAgreedLines $pad1 $pad2)

        if ($script:CompareViewerPinnedPanel -and $script:CompareViewerPinnedAgreed) {
            if ($matchedAgreed.Count -gt 0) {
                $script:CompareViewerPinnedAgreed.Text = ($matchedAgreed | ForEach-Object { "- **Agreed**: $_" }) -join [Environment]::NewLine
                $script:CompareViewerPinnedPanel.Visibility = [System.Windows.Visibility]::Visible
            } else {
                $script:CompareViewerPinnedPanel.Visibility = [System.Windows.Visibility]::Collapsed
            }
        }

        $nowStr = Get-Date -Format "HH:mm:ss"
        if ($script:CompareViewerStatus) {
            $l1 = ($pad1 -split "`n").Count
            $l2 = ($pad2 -split "`n").Count
            $script:CompareViewerStatus.Text = "Updated $nowStr | ${s1}: $l1 lines | ${s2}: $l2 lines | Shared consensus items: $($matchedAgreed.Count)"
        }
        if ($script:CompareViewerHeaderInfo) {
            $script:CompareViewerHeaderInfo.Text = "$s1 vs $s2 | $nowStr"
        }
    } catch {
        if ($script:CompareViewerStatus) {
            $script:CompareViewerStatus.Text = "Error updating compare: $_"
        }
    }
}

function Show-CompareTurnsViewer {
    if ($script:CompareViewerWindow -and $script:CompareViewerWindow.IsVisible) {
        $script:CompareViewerWindow.Activate() | Out-Null
        Update-CompareTurnsViewer
        return
    }

    [xml]$compXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="⚖️ Scratchpad Compare Viewer (AI 1 vs AI 2)"
        Height="760" Width="1060"
        WindowStartupLocation="CenterScreen"
        Background="#181825" Foreground="#CDD6F4"
        FontFamily="Segoe UI">
    <Grid Margin="12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        
        <!-- Header -->
        <Border Grid.Row="0" Background="#1E1E2E" CornerRadius="6" Padding="10,6" Margin="0,0,0,8" BorderBrush="#313244" BorderThickness="1">
            <StackPanel>
                <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,0,8">
                    <TextBlock Text="⚖️ SCRATCHPAD COMPARE VIEWER" FontWeight="Bold" FontSize="12" Foreground="#89B4FA" VerticalAlignment="Center"/>
                    <TextBlock Name="txtCompareHeaderInfo" Text="Side-by-Side AI Turns" FontSize="10" Foreground="#BAC2DE" Background="#313244" Padding="6,2" Margin="8,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal">
                    <Button Name="btnComparePromote" Content="Promote shared lines" Background="#A6E3A1" Foreground="#11111B" Padding="12,4" Margin="0,0,6,0" FontWeight="Bold" Cursor="Hand" ToolTip="Copy a sentence into Alignment when one scratchpad has - **Agreed**: and the other has - **Agree**"/>
                    <Button Name="btnCompareCopy" Content="Copy Both" Background="#313244" Foreground="#CDD6F4" Padding="10,4" Margin="0,0,6,0" FontWeight="SemiBold" Cursor="Hand"/>
                    <Button Name="btnCompareRefresh" Content="Refresh" Background="#313244" Foreground="#89B4FA" Padding="10,4" FontWeight="SemiBold" Cursor="Hand"/>
                </StackPanel>

                <!-- Pinned Consensus Panel -->
                <Border Name="pnlPinnedAgreed" Visibility="Collapsed" Background="#1E3A2F" BorderBrush="#A6E3A1" BorderThickness="1" CornerRadius="4" Padding="8,6" Margin="0,8,0,0">
                    <StackPanel>
                        <TextBlock Text="🤝 PINNED CONSENSUS (- **Agreed**:)" FontWeight="Bold" FontSize="11" Foreground="#A6E3A1" Margin="0,0,0,4"/>
                        <TextBlock Name="txtPinnedAgreed" TextWrapping="Wrap" FontSize="12" Foreground="#CDD6F4" FontFamily="Consolas, Courier New, monospace"/>
                    </StackPanel>
                </Border>
            </StackPanel>
        </Border>

        <!-- Side-by-Side Body Grid -->
        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="8"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <!-- Column 0: Seat 1 -->
            <Border Grid.Column="0" Background="#11111B" CornerRadius="6" BorderBrush="#313244" BorderThickness="1" Padding="4">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Border Grid.Row="0" Background="#181825" Padding="6,4" Margin="0,0,0,4" CornerRadius="4">
                        <TextBlock Name="txtSeat1Header" Text="AI 1 Scratchpad" FontWeight="Bold" FontSize="11" Foreground="#89B4FA"/>
                    </Border>
                    <RichTextBox Name="rtbCompareSeat1" Grid.Row="1" IsReadOnly="True" IsTabStop="False" IsUndoEnabled="False"
                                 VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                                 Background="#11111B" Foreground="#CDD6F4" BorderThickness="0" Padding="8,6"
                                 FontFamily="Consolas, Courier New, monospace" FontSize="12"/>
                </Grid>
            </Border>

            <!-- Column 1: GridSplitter -->
            <GridSplitter Grid.Column="1" Width="4" HorizontalAlignment="Center" VerticalAlignment="Stretch" Background="#313244"/>

            <!-- Column 2: Seat 2 -->
            <Border Grid.Column="2" Background="#11111B" CornerRadius="6" BorderBrush="#313244" BorderThickness="1" Padding="4">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Border Grid.Row="0" Background="#181825" Padding="6,4" Margin="0,0,0,4" CornerRadius="4">
                        <TextBlock Name="txtSeat2Header" Text="AI 2 Scratchpad" FontWeight="Bold" FontSize="11" Foreground="#CBA6F7"/>
                    </Border>
                    <RichTextBox Name="rtbCompareSeat2" Grid.Row="1" IsReadOnly="True" IsTabStop="False" IsUndoEnabled="False"
                                 VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                                 Background="#11111B" Foreground="#CDD6F4" BorderThickness="0" Padding="8,6"
                                 FontFamily="Consolas, Courier New, monospace" FontSize="12"/>
                </Grid>
            </Border>
        </Grid>

        <!-- Footer -->
        <Border Grid.Row="2" Background="#1E1E2E" CornerRadius="4" Padding="8,4" Margin="0,6,0,0" BorderBrush="#313244" BorderThickness="1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock Name="txtCompareStatus" Text="Ready." FontSize="11" Foreground="#BAC2DE" VerticalAlignment="Center"/>
                <TextBlock Grid.Column="1" Text="Modeless Split Viewer" FontSize="10" Foreground="#6C7086" VerticalAlignment="Center"/>
            </Grid>
        </Border>
    </Grid>
</Window>
"@

    $reader = New-Object System.Xml.XmlNodeReader($compXaml)
    $compWin = [System.Windows.Markup.XamlReader]::Load($reader)
    $script:CompareViewerWindow = $compWin
    $script:CompareViewerRtb1 = $compWin.FindName("rtbCompareSeat1")
    $script:CompareViewerRtb2 = $compWin.FindName("rtbCompareSeat2")
    $script:CompareViewerStatus = $compWin.FindName("txtCompareStatus")
    $script:CompareViewerHeaderInfo = $compWin.FindName("txtCompareHeaderInfo")
    $script:CompareViewerSeat1Header = $compWin.FindName("txtSeat1Header")
    $script:CompareViewerSeat2Header = $compWin.FindName("txtSeat2Header")
    $script:CompareViewerPinnedPanel = $compWin.FindName("pnlPinnedAgreed")
    $script:CompareViewerPinnedAgreed = $compWin.FindName("txtPinnedAgreed")
    $btnPromote = $compWin.FindName("btnComparePromote")
    $btnCopy = $compWin.FindName("btnCompareCopy")
    $btnRefresh = $compWin.FindName("btnCompareRefresh")

    $btnRefresh.add_Click({ Update-CompareTurnsViewer })
    $btnCopy.add_Click({
        try {
            $s1 = Get-Seat1Client
            $s2 = Get-Seat2Client
            $combined = "=== [$s1 SCRATCHPAD] ===" + [Environment]::NewLine + $script:CompareViewerLastS1Text + [Environment]::NewLine + [Environment]::NewLine + "=== [$s2 SCRATCHPAD] ===" + [Environment]::NewLine + $script:CompareViewerLastS2Text
            Safe-SetClipboard $combined
            if ($script:CompareViewerStatus) { $script:CompareViewerStatus.Text = "📋 Copied both scratchpads to clipboard." }
        } catch {
            if ($script:CompareViewerStatus) { $script:CompareViewerStatus.Text = "Copy failed: $_" }
        }
    })

    $btnPromote.IsEnabled = (Test-ActiveClientIsLead)
    $btnPromote.add_Click({
        if (-not (Test-ActiveClientIsLead)) {
            if ($script:CompareViewerStatus) { $script:CompareViewerStatus.Text = "Read-only: only Human (Lead) may promote lines to Alignment." }
            return
        }
        try {
            $raw = if (Test-Path $script:BlackboardPath) { [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8) } else { "" }
            $s1 = Get-Seat1Client
            $s2 = Get-Seat2Client
            $s1Esc = [regex]::Escape($s1)
            $s2Esc = [regex]::Escape($s2)
            $pad1 = Get-LastMarkdownBody $raw "(?:###|##)\s+(?:$s1Esc|Cursor|Agent\s*1|AI\s*1)(?:\s+Scratchpad)?"
            $pad2 = Get-LastMarkdownBody $raw "(?:###|##)\s+(?:$s2Esc|Gemini(?:\s+\(Antigravity\))?|Agent\s*2|AI\s*2)(?:\s+Scratchpad)?"

            $shared = @(Get-SharedAgreedLines $pad1 $pad2)
            $newItems = @()
            foreach ($item in $shared) {
                if (-not ($txtAlignment.Text -match [regex]::Escape($item))) {
                    $newItems += $item
                }
            }

            if ($newItems.Count -gt 0) {
                $appendLines = ($newItems | ForEach-Object { "- **Agreed**: $_" }) -join [Environment]::NewLine
                $joined = Join-TextWithSeparator -existing $txtAlignment.Text -addition $appendLines
                if ($joined -eq $txtAlignment.Text) { return }
                $txtAlignment.Text = $joined
                Save-BlackboardContent
                if ($script:CompareViewerStatus) { $script:CompareViewerStatus.Text = "Promoted $($newItems.Count) shared line(s) to Alignment and saved." }
                $txtStatus.Text = "Promoted $($newItems.Count) shared line(s) from Compare Viewer to Alignment."
            } elseif ($shared.Count -eq 0) {
                if ($script:CompareViewerStatus) { $script:CompareViewerStatus.Text = "No shared line yet. One scratchpad needs a - **Agreed**: sentence and the other needs - **Agree**." }
                $txtStatus.Text = "Promote found no shared line."
            } else {
                if ($script:CompareViewerStatus) { $script:CompareViewerStatus.Text = "Those shared lines are already in Alignment." }
            }
        } catch {
            if ($script:CompareViewerStatus) { $script:CompareViewerStatus.Text = "Promote error: $_" }
        }
    })

    $compWin.add_Closed({
        $script:CompareViewerWindow = $null
        $script:CompareViewerRtb1 = $null
        $script:CompareViewerRtb2 = $null
        $script:CompareViewerStatus = $null
        $script:CompareViewerHeaderInfo = $null
        $script:CompareViewerSeat1Header = $null
        $script:CompareViewerSeat2Header = $null
        $script:CompareViewerPinnedPanel = $null
        $script:CompareViewerPinnedAgreed = $null
    })

    $compWin.Show()
    Update-CompareTurnsViewer
}

if ($btnViewCompare) {
    $btnViewCompare.add_Click({ Show-CompareTurnsViewer })
}

if ($btnPromoteNotes) {
    $btnPromoteNotes.add_Click({
        $selected = if ($txtHumanNotes -and $txtHumanNotes.SelectionLength -gt 0) { $txtHumanNotes.SelectedText.Trim() } else { "" }
        $rawNotes = if ($selected) { $selected } else { if ($txtHumanNotes) { $txtHumanNotes.Text.Trim() } else { "" } }
        if ([string]::IsNullOrWhiteSpace($rawNotes) -or $rawNotes -eq "- Active steering notes.") {
            [System.Windows.MessageBox]::Show("Human Notes are empty or default. Enter steering notes first.", "Promote Notes", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information)
            return
        }
        $confirm = [System.Windows.MessageBox]::Show("Promote Human Notes to Current Objective & Prompt?`n`n[Notes Preview]:`n$rawNotes`n`nNote: This will append to the Prompt field and mark blackboard dirty. It will not auto-send or create an issue.", "Confirm Promote Notes", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
        if ($confirm -eq [System.Windows.MessageBoxResult]::Yes) {
            $clean = $rawNotes -replace '^(?:-\s*|\*\s*)', ''
            if ($txtPrompt.Text -and $txtPrompt.Text.Contains($clean)) {
                $txtStatus.Text = "Human Notes are already in the Objective."
                return
            }
            $joined = Join-TextWithSeparator -existing $txtPrompt.Text -addition $clean
            $txtPrompt.Text = $joined
            Mark-FormDirty
            $txtStatus.Text = "Human Notes promoted to Current Objective & Prompt."
        }
    })
}

function Get-FlowControlString {
    if ($rbStop.IsChecked) { return "$([char]::ConvertFromUtf32(0x1F534)) ALL STOP" }
    if ($rbPause.IsChecked) { return "$([char]::ConvertFromUtf32(0x1F7E1)) PAUSE (Wait for Human)" }
    return "$([char]::ConvertFromUtf32(0x1F7E2)) GO"
}

function Get-PhaseString {
    $item = $cbPhase.SelectedItem
    if ($item) {
        return ($item.Content -split " ")[0].ToLower()
    }
    return "pitch"
}

$script:SuppressPresetSync = $false
$script:LastAutoAdvanceTime = [DateTime]::MinValue
$script:PhaseAdvanceGateLatched = $false
$script:PhaseAdvanceUncheckObserved = $false
$script:SuppressAutoAdvanceLatchReset = $false
$script:SuppressPhaseAutoAdvance = $false
$script:NewSignoffDuringLoad = $false
$script:PendingUnsignedRollback = $false
$script:NewerScriptSinceUtc = $null
$script:NewerScriptWriteTime = [DateTime]::MinValue
$script:AutoRelaunchStarted = $false
$script:AutoRelaunchSettleSeconds = 8
$script:RelaunchFlashToggle = $false

function Read-SignoffBaseline {
    if ($null -ne $script:CursorPadAtPhaseChange -or $null -ne $script:GeminiPadAtPhaseChange) { return }
    if (-not (Test-Path $script:SignoffBaselinePath)) { return }
    try {
        $saved = Get-Content -Raw -Path $script:SignoffBaselinePath | ConvertFrom-Json
        $script:CursorPadAtPhaseChange = [string]$saved.cursor
        $script:GeminiPadAtPhaseChange = [string]$saved.gemini
    } catch {}
}

function Save-SignoffBaseline {
    try {
        $payload = [ordered]@{
            cursor = [string]$script:CursorPadAtPhaseChange
            gemini = [string]$script:GeminiPadAtPhaseChange
        }
        ($payload | ConvertTo-Json -Compress) | Set-Content -Path $script:SignoffBaselinePath -Encoding UTF8
    } catch {}
}

function Sync-PresetFromPhase {
    param([string]$phaseName)
    if ($script:SuppressPresetSync -or -not $cbPresets) { return }
    if ([string]::IsNullOrWhiteSpace($phaseName)) {
        $phaseName = Get-PhaseString
    }
    $p = $phaseName.Trim().ToLower()
    $targetTag = switch ($p) {
        "pitch"     { "Pitch" }
        "discuss"   { "Discuss" }
        "advise"    { "Discuss" }
        "plan"      { "Plan" }
        "implement" { "Implement" }
        "review"    { "Review" }
        "test"      { "Test" }
        default     { $null }
    }
    $script:SuppressPresetSync = $true
    try {
        if ($null -eq $targetTag) {
            $cbPresets.SelectedIndex = -1
        } else {
            $found = $false
            for ($i = 0; $i -lt $cbPresets.Items.Count; $i++) {
                $item = $cbPresets.Items[$i]
                $tag = if ($item.Tag) { [string]$item.Tag } else { [string]$item.Content }
                if ($tag -match "(?i)^$targetTag") {
                    if ($cbPresets.SelectedIndex -ne $i) {
                        $cbPresets.SelectedIndex = $i
                    }
                    $found = $true
                    break
                }
            }
            if (-not $found) { $cbPresets.SelectedIndex = -1 }
        }
    } finally {
        $script:SuppressPresetSync = $false
    }
}

function Set-RolesForPhase {
    param([string]$phaseName)
    if (-not $cbCursorRole -or -not $cbGeminiRole) { return }
    if ([string]::IsNullOrWhiteSpace($phaseName)) { return }
    $pair = switch ($phaseName.Trim().ToLower()) {
        "ready"     { "idle","idle" }
        "pitch"     { "advise","advise" }
        "discuss"   { "advise","advise" }
        "advise"    { "advise","advise" }
        "plan"      { "plan","idle" }
        "implement" { "review","review" }
        "review"    { "review","review" }
        "test"      { "review","review" }
        "debrief"   { "advise","advise" }
        "reconcile" { "advise","advise" }
        "closed"    { "idle","idle" }
        default     { $null }
    }
    if (-not $pair) { return }
    if (-not (Test-RoleNone $cbCursorRole.Text)) { Set-ComboToRole $cbCursorRole $pair[0] }
    if (-not (Test-RoleNone $cbGeminiRole.Text)) { Set-ComboToRole $cbGeminiRole $pair[1] }
    if ((Get-NormalizedRole $cbCursorRole.Text) -eq "implement" -and (Get-NormalizedRole $cbGeminiRole.Text) -eq "implement") {
        Set-ComboToRole $cbGeminiRole "review"
    }
}

function Set-Phase {
    param([string]$targetPhase)
    if ([string]::IsNullOrWhiteSpace($targetPhase)) { return }
    $prevPhase = Get-PhaseString
    $script:SuppressRoleDefault = $true
    try {
        $tgt = $targetPhase.Trim().ToLower()
        if ($tgt -eq "debrief" -and $txtPrompt -and [string]::IsNullOrWhiteSpace($txtPrompt.Text)) {
            if ($txtStatus) { $txtStatus.Text = "Cannot switch to debrief: Objective prompt cannot be empty." }
            return
        }
        if ($tgt -in @("pitch", "discuss", "implement", "test")) {
            $script:ClosingSignoffsCompleted = $false
        }
        if ($tgt -eq "ready" -and $prevPhase -and $prevPhase -ne "ready") {
            Record-RunCompletion
        }
        for ($i = 0; $i -lt $cbPhase.Items.Count; $i++) {
            $itemText = [string]$cbPhase.Items[$i].Content
            $token = ($itemText -split " ")[0].ToLower()
            if ($token -eq $tgt -or ($tgt -eq "advise" -and $token -eq "discuss") -or ($tgt -eq "discuss" -and $token -eq "advise")) {
                $cbPhase.SelectedIndex = $i
                Sync-PresetFromPhase $tgt
                return
            }
        }
    } finally {
        $script:SuppressRoleDefault = $false
    }
}

function Get-NextPhase {
    param([string]$currentPhase)
    $ladder = @("pitch","discuss","plan","implement","review","test","debrief","ready")
    $cur = $currentPhase.ToLower()
    if ($cur -eq "advise") { $cur = "discuss" }
    if ($cur -eq "closed") { $cur = "ready" }
    if ($cur -eq "reconcile") {
        $back = [string]$script:PhaseBeforeReconcile
        if ($back) { return $back.ToLower() }
        return "discuss"
    }
    $start = [array]::IndexOf($ladder, $cur)
    if ($start -lt 0) { $start = -1 }
    for ($step = 1; $step -le $ladder.Count; $step++) {
        $candidate = $ladder[($start + $step) % $ladder.Count]
        if ($candidate -eq "ready" -or $script:EnabledPhases -contains $candidate) { return $candidate }
    }
    return "ready"
}

function Test-RoleNone {
    param([string]$role)
    return (Get-NormalizedRole $role) -eq "none"
}

function Test-SeatRequired {
    param(
        $roleCombo,
        [string]$clientName,
        $gate
    )
    if ($roleCombo -and (Test-RoleNone $roleCombo.Text)) { return $false }
    if ($clientName -eq "None") { return $false }
    if ($gate -and -not $gate.IsChecked) { return $false }
    return $true
}

function Test-RequiredSignoffsMet {
    param([string]$Mode = "")
    if ([string]::IsNullOrWhiteSpace($Mode)) {
        $Mode = Get-AutoStepMode
    }
    if ($chkSignHuman -and -not $chkSignHuman.IsChecked) { return $false }
    foreach ($cbH in @($chkSignHuman2, $chkSignHuman3, $chkSignHuman4)) {
        if ($cbH -and $cbH.Visibility -eq [System.Windows.Visibility]::Visible -and -not $cbH.IsChecked) { return $false }
    }

    $aiCount = Get-SelectedAiCount
    for ($slot = 1; $slot -le $aiCount; $slot++) {
        $seatName = Get-SeatClientBySlot -Slot $slot
        $roleCb = Get-SeatRoleCombo -Slot $slot
        $gateCb = Get-SeatGateCheck -Slot $slot
        $signCb = Get-SeatSignCheck -Slot $slot
        $need = Test-SeatRequired $roleCb $seatName $gateCb
        if ($Mode -eq "L2" -and $slot -gt 1 -and -not $need) { continue }
        if ($need -and $signCb -and -not $signCb.IsChecked) { return $false }
    }
    return $true
}

function Update-BugsVisibility {
    if (-not $txtBugs) { return }
    $txtBugs.Visibility = [System.Windows.Visibility]::Visible
}

function Update-PanelVisibility {
    if ($borderObjective -and $chkShowObjective) { $borderObjective.Visibility = if ($chkShowObjective.IsChecked) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed } }
    if ($borderAlignment -and $chkShowAlignment) { $borderAlignment.Visibility = if ($chkShowAlignment.IsChecked) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed } }
    if ($borderNotes -and $chkShowNotes) { $borderNotes.Visibility = if ($chkShowNotes.IsChecked) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed } }
    if ($gridResponses -and $chkShowResponses) { $gridResponses.Visibility = if ($chkShowResponses.IsChecked) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed } }
}

function Add-SeatStat {
    param([string]$seat, [string]$field, [int]$amount = 1)
    if ([string]::IsNullOrWhiteSpace($seat) -or $seat -eq "None") { return }
    $path = Join-Path $script:UserConfigDir "stats.json"
    $stats = [PSCustomObject]@{}
    if (Test-Path $path) {
        try { $stats = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $stats = [PSCustomObject]@{} }
    }
    if (-not $stats.PSObject.Properties[$seat]) {
        $stats | Add-Member -NotePropertyName $seat -NotePropertyValue ([PSCustomObject]@{ runs = 0; reviewCatches = 0; linesAdded = 0; linesRemoved = 0; promptsCopied = 0 }) -Force
    }
    $row = $stats.$seat
    $current = 0
    if ($row.PSObject.Properties[$field]) { $current = [int]$row.$field }
    $row | Add-Member -NotePropertyName $field -NotePropertyValue ($current + $amount) -Force
    if (-not (Test-Path $script:UserConfigDir)) { New-Item -ItemType Directory -Force -Path $script:UserConfigDir | Out-Null }
    [System.IO.File]::WriteAllText($path, ($stats | ConvertTo-Json -Depth 5), [System.Text.Encoding]::UTF8)
}

function Test-UnsafeObjective {
    param([string]$text)
    if ([string]::IsNullOrWhiteSpace($text)) { return }
    if ($text -match '(?i)secret|password|private key|drop table|format c:|rm -rf /') {
        if ($txtStatus) { $txtStatus.Text = "Safety: this objective mentions secrets or a destructive command. Keep secrets out of the board and out of git. You still decide." }
    }
}

function Check-PhaseAutoAdvance {
    if ($script:SuppressPhaseAutoAdvance) { return }
    $mode = Get-AutoStepMode
    if ($mode -eq "Off") { return }
    $flow = Get-FlowControlString
    if ($flow -match "STOP|PAUSE") { return }

    if ($script:PhaseAdvanceGateLatched) { return }

    if (-not (Test-RequiredSignoffsMet -Mode $mode)) {
        return
    }

    if ($script:LastAutoAdvanceTime -and ([DateTime]::UtcNow - $script:LastAutoAdvanceTime).TotalSeconds -lt 3) {
        return
    }

    $currentPhase = Get-PhaseString
    if ($currentPhase -eq "ready" -or $currentPhase -eq "closed") { return }

    $nextPhase = Get-NextPhase $currentPhase
    if ($nextPhase -eq $currentPhase) { return }

    if ($nextPhase -eq "debrief" -and $txtPrompt -and [string]::IsNullOrWhiteSpace($txtPrompt.Text)) {
        if ($txtStatus) { $txtStatus.Text = "Auto-advance to debrief blocked: Objective prompt cannot be empty." }
        return
    }

    if ($currentPhase -eq "debrief") {
        # A headless run must never open a modal: MessageBox.Show waits for a click and
        # blocks the suite indefinitely. It must also not take either real branch, because
        # advancing here clears the sign-off boxes the close-gate asserts depend on, and
        # Close Project would run the git audit inside a test. Return instead.
        if ($script:HeadlessTest) { return }
        $askClose = [System.Windows.MessageBox]::Show(
            "Debrief complete with all required sign-offs.`n`nClose Project now (run git audit, commit, push, archive, and open ready)?`n`nClick 'Yes' to Close and Ship project now.`nClick 'No' to arm New Chat and move to ready.",
            "Close Project or Advance to Ready",
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Question
        )
        if ($askClose -eq [System.Windows.MessageBoxResult]::Yes) {
            Invoke-CloseProjectWorkflow -promptConfirm $false
            return
        }
    }

    $script:LastAutoAdvanceTime = [DateTime]::UtcNow
    $script:PhaseAdvanceGateLatched = $true
    $script:PhaseAdvanceUncheckObserved = $false
    $script:SuppressAutoAdvanceLatchReset = $true
    $script:SuppressFormDirty = $true
    try {
        $chkSignHuman.IsChecked = $false
        foreach ($slot in 1..4) {
            $sCb = Get-SeatSignCheck -Slot $slot
            if ($sCb) { $sCb.IsChecked = $false }
        }

        $raw = if (Test-Path $script:BlackboardPath) { [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8) } else { "" }
        $s1 = Get-Seat1Client
        $s2 = Get-Seat2Client
        $s1Esc = [regex]::Escape($s1)
        $s2Esc = [regex]::Escape($s2)
        $cPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $s1 -OtherSeatName $s2 -Slot 1
        $gPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $s2 -OtherSeatName $s1 -Slot 2
        $script:CursorPadAtPhaseChange = if ($cPad) { ($cPad -replace '\r\n', "`n" -replace '\r', "`n").Trim() } else { "" }
        $script:GeminiPadAtPhaseChange = if ($gPad) { ($gPad -replace '\r\n', "`n" -replace '\r', "`n").Trim() } else { "" }
        Save-SignoffBaseline

        Set-Phase $nextPhase

        if ($currentPhase -eq "debrief" -and $nextPhase -eq "ready") {
            $targetTag = if ($cbKickoffTarget -and $cbKickoffTarget.SelectedItem) { [string]$cbKickoffTarget.SelectedItem.Tag } else { "Both" }
            $isCodex = Test-CodexNewChatTargeted -Seat1 $s1 -Seat2 $s2 -Seat3 (Get-SeatClientBySlot -Slot 3) -Seat4 (Get-SeatClientBySlot -Slot 4) -AiCount (Get-SelectedAiCount) -Target $targetTag
            if ($chkNewChatKickoff -and -not $isCodex) {
                $chkNewChatKickoff.IsChecked = $true
            }
            Update-KickoffButtonTooltips
        }

        $txtStatus.Text = "Phase auto-advanced: $currentPhase -> $nextPhase (required sign-offs complete)."
        Save-BlackboardContent
        Update-UiActiveTurn -keepOverride
    } finally {
        $script:SuppressAutoAdvanceLatchReset = $false
        $script:SuppressFormDirty = $false
        $allSigned = (Test-RequiredSignoffsMet -Mode "L3")
        if (-not $allSigned) {
            $script:PhaseAdvanceGateLatched = $false
            $script:PhaseAdvanceUncheckObserved = $false
        }
    }
}

function Invoke-UnsignedTestRollback {
    if (-not $script:PendingUnsignedRollback) { return }
    $script:PendingUnsignedRollback = $false
    $phaseNow = Get-PhaseString
    if ($phaseNow -ne "test") { return }
    if ((Get-AutoStepMode) -eq "Off") { return }
    $flow = Get-FlowControlString
    if ($flow -match "STOP|PAUSE") { return }

    $script:SuppressPhaseAutoAdvance = $true
    $script:SuppressFormDirty = $true
    try {
        if ($chkSignHuman) { $chkSignHuman.IsChecked = $false }
        foreach ($slot in 1..4) {
            $sCb = Get-SeatSignCheck -Slot $slot
            if ($sCb) { $sCb.IsChecked = $false }
        }
        Set-Phase "implement"
        $script:UnsignedRollbackStreak++
        $aiCntRb = Get-SelectedAiCount
        for ($slot = 1; $slot -le $aiCntRb; $slot++) {
            $rCb = Get-SeatRoleCombo -Slot $slot
            if ($rCb -and (Get-NormalizedRole (Get-ComboRoleText $rCb)) -eq "review") {
                Add-SeatStat -seat (Get-SeatClientBySlot -Slot $slot) -field "reviewCatches"
            }
        }
        if ($txtStatus) { $txtStatus.Text = "Auto step: an AI $phaseNow turn has no Sign-off [x]. Phase badge returned to implement. Roles were left as assigned. Streak $($script:UnsignedRollbackStreak)." }
        if ($script:UnsignedRollbackStreak -ge 3) {
            # Same headless rule as the debrief ask: never block a test run on a modal.
            $swapAsk = if ($script:HeadlessTest) {
                [System.Windows.MessageBoxResult]::No
            } else {
                [System.Windows.MessageBox]::Show(
                    "This run has rolled back from test 3 times without a sign-off.`n`nSwap the implement seat to the other AI?",
                    "Swap implement seat?",
                    [System.Windows.MessageBoxButton]::YesNo,
                    [System.Windows.MessageBoxImage]::Question,
                    [System.Windows.MessageBoxResult]::No
                )
            }
            $script:UnsignedRollbackStreak = 0
            if ($swapAsk -eq [System.Windows.MessageBoxResult]::Yes -and $cbCursorRole -and $cbGeminiRole) {
                $role1 = [string]$cbCursorRole.Text
                $role2 = [string]$cbGeminiRole.Text
                Set-ComboToRole $cbCursorRole $role2
                Set-ComboToRole $cbGeminiRole $role1
                if ($txtStatus) { $txtStatus.Text = "Implement seat swap confirmed by the operator." }
            }
        }
        Save-BlackboardContent
        Update-UiActiveTurn -keepOverride
    } finally {
        $script:SuppressPhaseAutoAdvance = $false
        $script:SuppressFormDirty = $false
    }
}

function Promote-SelectedBulletToAlignment {
    param(
        [System.Windows.Controls.RichTextBox]$rtbSource,
        [string]$seatName
    )
    if (-not (Test-ActiveClientIsLead)) {
        if ($txtStatus) { $txtStatus.Text = "Read-only: only Human (Lead) may promote text to Alignment." }
        return
    }
    try {
        $selectedText = if ($rtbSource -and $rtbSource.Selection) { $rtbSource.Selection.Text.Trim() } else { "" }
        if ([string]::IsNullOrWhiteSpace($selectedText)) {
            if ($txtStatus) { $txtStatus.Text = "Please highlight text in the $seatName response pane to promote to Alignment." }
            return
        }

        $clean = $selectedText -replace '^(?:-\s*|\*\s*)', '' -replace '^`?-\s*\*\*Agreed\*\*`?\s*:\s*', ''
        $clean = $clean.Trim()
        if ([string]::IsNullOrWhiteSpace($clean)) { return }
        $lineToAdd = "- **Agreed**: $clean"

        if ($txtAlignment.Text -match [regex]::Escape($clean)) {
            if ($txtStatus) { $txtStatus.Text = "Proposal already exists in Alignment." }
            return
        }

        $joined = Join-TextWithSeparator -existing $txtAlignment.Text -addition $lineToAdd
        if ($joined -eq $txtAlignment.Text) { return }
        $txtAlignment.Text = $joined

        Mark-FormDirty
        Save-BlackboardContent
        if ($txtStatus) { $txtStatus.Text = "Promoted selected text from $seatName into Alignment." }
    } catch {
        if ($txtStatus) { $txtStatus.Text = "Promote error: $_" }
    }
}

function Get-ActiveTurn {
    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client

    $signHuman = $chkSignHuman.IsChecked
    $signCursor = $chkSignCursor.IsChecked
    $signGemini = $chkSignGemini.IsChecked

    # 1. Flow control paused or stopped -> Waiting on human (even if boxes are checked)
    $flow = Get-FlowControlString
    if ($flow -match "STOP|PAUSE") {
        $badgeTurn.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
        $txtActiveTurn.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
        return "👤 Waiting on Human (Lead) [$flow]"
    }

    # 2. Closed phase with all 3 signed off -> Ready to close / archive
    $phaseNow = Get-PhaseString
    if ((Test-RequiredSignoffsMet) -and ($phaseNow -eq "debrief" -or $phaseNow -eq "ready" -or $phaseNow -eq "closed")) {
        $badgeTurn.Background = [System.Windows.Media.Brushes]::DarkGreen
        $txtActiveTurn.Foreground = [System.Windows.Media.Brushes]::White
        return "✅ Complete - Ready to Close"
    }

    # 3. Active Turn Override (Agent responded)
    if ($script:ActiveTurnOverride) {
        $s2Esc = [regex]::Escape($s2)
        if ($script:ActiveTurnOverride -match "$s2Esc|Gemini|AI 2|Agent 2") {
            $badgeTurn.Background = [System.Windows.Media.Brushes]::DarkBlue
        } else {
            $badgeTurn.Background = [System.Windows.Media.Brushes]::DarkCyan
        }
        $txtActiveTurn.Foreground = [System.Windows.Media.Brushes]::White
        return $script:ActiveTurnOverride
    }

    # 4. Check active agents (seats 1..aiCount)
    $aiCountTurn = Get-SelectedAiCount
    $firstActiveTurn = $null
    for ($slot = 1; $slot -le $aiCountTurn; $slot++) {
        $rCb = Get-SeatRoleCombo -Slot $slot
        $sCb = Get-SeatSignCheck -Slot $slot
        $sName = Get-SeatClientBySlot -Slot $slot
        $sRole = Get-ComboRoleText $rCb
        if (-not $sRole) { $sRole = "idle" }
        $sSigned = if ($sCb) { [bool]$sCb.IsChecked } else { $false }
        if ($sRole -eq "implement" -and -not $sSigned) {
            $badgeTurn.Background = if ($slot % 2 -eq 0) { [System.Windows.Media.Brushes]::DarkBlue } else { [System.Windows.Media.Brushes]::DarkCyan }
            $txtActiveTurn.Foreground = [System.Windows.Media.Brushes]::White
            return ("$sName (implement)")
        }
        if ($null -eq $firstActiveTurn -and $sRole -ne "idle" -and $sRole -ne "none" -and -not $sSigned) {
            $firstActiveTurn = [PSCustomObject]@{ Slot = $slot; Name = $sName; Role = $sRole }
        }
    }
    if ($null -ne $firstActiveTurn) {
        $badgeTurn.Background = if ($firstActiveTurn.Slot % 2 -eq 0) { [System.Windows.Media.Brushes]::DarkBlue } else { [System.Windows.Media.Brushes]::DarkCyan }
        $txtActiveTurn.Foreground = [System.Windows.Media.Brushes]::White
        return ("$($firstActiveTurn.Name) ($($firstActiveTurn.Role))")
    }

    # 5. Neither agent active or both signed off -> Waiting on human
    $badgeTurn.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
    $txtActiveTurn.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
    return "👤 Waiting on Human (Lead)"
}

function Update-UiActiveTurn {
    param([switch]$keepOverride)
    if ($script:SuppressTurnReset -and -not $keepOverride) {
        return
    }
    if (-not $keepOverride) {
        $script:ActiveTurnOverride = $null
        $script:TurnCueExpiresAt = $null
    }
    $txtActiveTurn.Text = Get-ActiveTurn
    if ($btnCloseProject) {
        $phaseForClose = Get-PhaseString
        $isSigned = Test-RequiredSignoffsMet -Mode "L3"
        if (($phaseForClose -eq "debrief" -or $phaseForClose -eq "ready" -or $phaseForClose -eq "closed") -and $isSigned) {
            $btnCloseProject.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
            $btnCloseProject.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
        } else {
            $btnCloseProject.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#313244")
            $btnCloseProject.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
        }
    }
}

function Get-ComboRoleText {
    param($combo)
    if ($combo -and $combo.SelectedItem -and $combo.SelectedItem.Content) {
        return [string]$combo.SelectedItem.Content
    }
    if ($combo -and $combo.Text) { return [string]$combo.Text }
    return ""
}

function Test-DualImplementBlocked {
    $aiCount = Get-SelectedAiCount
    $implSeats = @()
    for ($slot = 1; $slot -le $aiCount; $slot++) {
        $roleCb = Get-SeatRoleCombo -Slot $slot
        if ((Get-NormalizedRole (Get-ComboRoleText $roleCb)) -eq "implement") {
            $implSeats += (Get-SeatClientBySlot -Slot $slot)
        }
    }
    if ($implSeats.Count -gt 1) {
        if ($txtStatus) {
            $txtStatus.Text = "🛑 Refused: Dual implement seats forbidden ($($implSeats -join ', ')). Change roles so only one active seat implements."
        }
        return $true
    }
    return $false
}

function Check-Safety {
    $aiCount = Get-SelectedAiCount
    $implSeats = @()
    for ($slot = 1; $slot -le $aiCount; $slot++) {
        $roleCb = Get-SeatRoleCombo -Slot $slot
        if ((Get-NormalizedRole (Get-ComboRoleText $roleCb)) -eq "implement") {
            $implSeats += (Get-SeatClientBySlot -Slot $slot)
        }
    }
    if ($implSeats.Count -eq 1) { $script:LastImplementerSeat = $implSeats[0] }

    if ($implSeats.Count -gt 1) {
        $txtSafetyWarning.Text = "🛑 SAFETY VIOLATION: Multiple implement seats forbidden ($($implSeats -join ', '))! Prompt dispatch is blocked."
        $txtSafetyWarning.Foreground = [System.Windows.Media.Brushes]::Salmon
    } elseif ($script:LastCodexTargeted) {
        $txtSafetyWarning.Text = "⚠️ New Chat unavailable for Codex: manually open a new chat in the Codex app."
        $txtSafetyWarning.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
    } else {
        $txtSafetyWarning.Text = ""
    }
    Update-UiActiveTurn
}

function Record-RunCompletion {
    param([string]$implementerOverride = "")
    $implSeat = $implementerOverride
    if (-not $implSeat) {
        $r1 = Get-NormalizedRole (Get-ComboRoleText $cbCursorRole)
        $r2 = Get-NormalizedRole (Get-ComboRoleText $cbGeminiRole)
        if ($r1 -eq "implement") {
            $implSeat = Get-Seat1Client
        } elseif ($r2 -eq "implement") {
            $implSeat = Get-Seat2Client
        } elseif ($script:LastImplementerSeat) {
            $implSeat = $script:LastImplementerSeat
        } else {
            # Never fall back to "Human" when no implementer is active.
            $implSeat = ""
        }
    }
    if ($implSeat -and $implSeat -ne "None") {
        Add-SeatStat -seat $implSeat -field "runs"
        try {
            $num = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot diff --numstat HEAD 2>$null)
            $added = 0; $removed = 0
            foreach ($row in $num) {
                if ($row -match '^(\d+)\s+(\d+)\s+') { $added += [int]$Matches[1]; $removed += [int]$Matches[2] }
            }
            if ($added -gt 0) { Add-SeatStat -seat $implSeat -field "linesAdded" -amount $added }
            if ($removed -gt 0) { Add-SeatStat -seat $implSeat -field "linesRemoved" -amount $removed }
        } catch {}
    }
}

function Mark-FormDirty {
    if (-not $script:SuppressFormDirty) {
        $script:FormDirty = $true
    }
}

$cbCursorRole.add_SelectionChanged({
    $newR1 = if ($cbCursorRole.SelectedItem -and $cbCursorRole.SelectedItem.Content) { [string]$cbCursorRole.SelectedItem.Content } else { [string]$cbCursorRole.Text }
    if (Test-RoleNone $newR1) {
        if ($chkSignCursor) { $chkSignCursor.IsChecked = $false }
        if ($chkGateSeat1) { $chkGateSeat1.IsChecked = $false }
    }
    Check-Safety
    if (-not $script:SuppressFormDirty) { Save-ClientConfiguration }
    Mark-FormDirty
})
$cbGeminiRole.add_SelectionChanged({
    $newR2 = if ($cbGeminiRole.SelectedItem -and $cbGeminiRole.SelectedItem.Content) { [string]$cbGeminiRole.SelectedItem.Content } else { [string]$cbGeminiRole.Text }
    if (Test-RoleNone $newR2) {
        if ($chkSignGemini) { $chkSignGemini.IsChecked = $false }
        if ($chkGateSeat2) { $chkGateSeat2.IsChecked = $false }
    }
    Check-Safety
    if (-not $script:SuppressFormDirty) { Save-ClientConfiguration }
    Mark-FormDirty
})

if ($cbSeat3Role) {
    $cbSeat3Role.add_SelectionChanged({
        $newR3 = if ($cbSeat3Role.SelectedItem -and $cbSeat3Role.SelectedItem.Content) { [string]$cbSeat3Role.SelectedItem.Content } else { [string]$cbSeat3Role.Text }
        if (Test-RoleNone $newR3) {
            if ($chkSignSeat3) { $chkSignSeat3.IsChecked = $false }
            if ($chkGateSeat3) { $chkGateSeat3.IsChecked = $false }
        }
        Check-Safety
        if (-not $script:SuppressFormDirty) { Save-ClientConfiguration }
        Mark-FormDirty
    })
}

if ($cbSeat4Role) {
    $cbSeat4Role.add_SelectionChanged({
        $newR4 = if ($cbSeat4Role.SelectedItem -and $cbSeat4Role.SelectedItem.Content) { [string]$cbSeat4Role.SelectedItem.Content } else { [string]$cbSeat4Role.Text }
        if (Test-RoleNone $newR4) {
            if ($chkSignSeat4) { $chkSignSeat4.IsChecked = $false }
            if ($chkGateSeat4) { $chkGateSeat4.IsChecked = $false }
        }
        Check-Safety
        if (-not $script:SuppressFormDirty) { Save-ClientConfiguration }
        Mark-FormDirty
    })
}
function Clear-SignoffBoxesForPhaseChange {
    $script:SuppressPhaseAutoAdvance = $true
    $script:SuppressAutoAdvanceLatchReset = $true
    $script:SuppressFormDirty = $true
    try {
        if ($chkSignHuman) { $chkSignHuman.IsChecked = $false }
        foreach ($slot in 1..4) {
            $sCb = Get-SeatSignCheck -Slot $slot
            if ($sCb) { $sCb.IsChecked = $false }
        }
        if (Test-Path $script:BlackboardPath) {
            $raw = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
            $s1 = Get-Seat1Client
            $s2 = Get-Seat2Client
            $s1Esc = [regex]::Escape($s1)
            $s2Esc = [regex]::Escape($s2)
            $cPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $s1 -OtherSeatName $s2 -Slot 1
            $gPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $s2 -OtherSeatName $s1 -Slot 2
            $script:CursorPadAtPhaseChange = if ($cPad) { ($cPad -replace '\r\n', "`n" -replace '\r', "`n").Trim() } else { "" }
            $script:GeminiPadAtPhaseChange = if ($gPad) { ($gPad -replace '\r\n', "`n" -replace '\r', "`n").Trim() } else { "" }
            Save-SignoffBaseline
        }
        Save-BlackboardContent
    } finally {
        $script:SuppressPhaseAutoAdvance = $false
        $script:SuppressAutoAdvanceLatchReset = $false
        $script:SuppressFormDirty = $false
    }
}

$cbPhase.add_SelectionChanged({
    $isManualOverride = (-not $script:SuppressPhaseAutoAdvance) -and (-not $script:SuppressFormDirty)
    $autoOn = (Get-AutoStepMode) -ne "Off"
    if (-not $script:SuppressPresetSync) {
        Sync-PresetFromPhase (Get-PhaseString)
    }
    if (-not $script:SuppressRoleDefault) {
        if ((Get-PhaseString) -eq "ready") {
            Record-RunCompletion
        }
        Set-RolesForPhase (Get-PhaseString)
    }
    if ($isManualOverride -and $autoOn) {
        # HUM3: Manual phase override while Auto Step is on latches auto-advance so it cannot bounce back.
        # Clear-SignoffBoxesForPhaseChange clears all sign-off boxes below, so mark UncheckObserved = $true
        # so the next round of sign-offs can release the latch and resume Auto Step.
        $script:PhaseAdvanceGateLatched = $true
        $script:PhaseAdvanceUncheckObserved = $true
    } elseif (-not $script:SuppressAutoAdvanceLatchReset) {
        $script:PhaseAdvanceGateLatched = $false
        $script:PhaseAdvanceUncheckObserved = $false
    }
    Ensure-PitchSeatsAdvise
    if ($isManualOverride) {
        Clear-SignoffBoxesForPhaseChange
        if ($autoOn) {
            $script:PhaseAdvanceGateLatched = $true
            $script:PhaseAdvanceUncheckObserved = $true
            if ($txtStatus) { $txtStatus.Text = "Manual phase override to '$(Get-PhaseString)' (Auto Step latched; sign-offs cleared, phase roles applied)." }
        }
    }
    Mark-FormDirty
})
$script:LastObservedDiskFlow = ""
$script:ObservedDiskStopFlow = ""
$script:ExplicitLeadResumeForStop = ""
$script:ObservedDiskStopSnapshot = ""
$script:ExplicitLeadResumeSnapshot = ""
$armExplicitLeadResume = {
    if (-not $script:SuppressFormDirty -and $script:ObservedDiskStopFlow -and $script:ObservedDiskStopSnapshot) {
        $script:ExplicitLeadResumeForStop = $script:ObservedDiskStopFlow
        $script:ExplicitLeadResumeSnapshot = $script:ObservedDiskStopSnapshot
    } else {
        $script:ExplicitLeadResumeForStop = ""
        $script:ExplicitLeadResumeSnapshot = ""
    }
}
function Save-FlowControlImmediate {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$RequestedFlow = "",
        [string]$ActorKind = '',
        [switch]$ExplicitLeadResume
    )
    if ([string]::IsNullOrWhiteSpace($ActorKind)) {
        if ($script:ActiveClientIdentity -and $script:ActiveClientIdentity.ActorKind) {
            $ActorKind = [string]$script:ActiveClientIdentity.ActorKind
        } else {
            $ActorKind = 'lead'
        }
    }
    if ([string]::IsNullOrWhiteSpace($RequestedFlow)) { $RequestedFlow = Get-FlowControlString }
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) { return $false }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'flow-control')) {
        if ($txtStatus) { $txtStatus.Text = "Flow Control update pending: board lease busy." }
        return $false
    }
    try {
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $flowReadPat = '(?m)^>\s*\*\*Flow Control\*\*:\s*`([^`]+)`(?=\r?$)'
        $flowRepPat  = '(?m)^(>\s*\*\*Flow Control\*\*:\s*`)[^`]+(`)(?=\r?$)'
        if ($raw -notmatch $flowReadPat) { return $false }
        $diskFlow = $Matches[1]
        $leadExplicit = ([bool]$ExplicitLeadResume) -or (
            $ActorKind -eq 'lead' -and
            [bool]$script:ExplicitLeadResumeForStop -and
            $script:ExplicitLeadResumeForStop -eq $diskFlow -and
            [bool]$script:ExplicitLeadResumeSnapshot -and
            $script:ExplicitLeadResumeSnapshot -eq $raw
        )
        $tx = Resolve-FlowControlTransition -DiskFlow $diskFlow -RequestedFlow $RequestedFlow -ActorKind $ActorKind -ExplicitLeadResume:$leadExplicit
        if ($tx.Blocked) {
            $script:ObservedDiskStopFlow = $diskFlow
            $script:ObservedDiskStopSnapshot = $raw
            $script:ExplicitLeadResumeForStop = ""
            $script:ExplicitLeadResumeSnapshot = ""
            $script:LastObservedDiskFlow = $diskFlow
            $prevSupBlk = $script:SuppressFormDirty
            $script:SuppressFormDirty = $true
            try {
                if ($rbStop -and $rbPause -and $rbGo) {
                    if ($diskFlow -match 'STOP') { $rbStop.IsChecked = $true }
                    elseif ($diskFlow -match 'PAUSE') { $rbPause.IsChecked = $true }
                    else { $rbGo.IsChecked = $true }
                }
            } finally {
                $script:SuppressFormDirty = $prevSupBlk
            }
            if ($txtStatus) { $txtStatus.Text = "Flow Control kept disk $diskFlow (click GO again after observing stop to resume)." }
            return $false
        }
        $effectiveFlow = $tx.Flow
        $updated = ([regex]$flowRepPat).Replace($raw, "`${1}$effectiveFlow`${2}", 1)
        if ($updated -ne $raw) {
            Write-TextAtomic -Path $BoardPath -Content $updated
        }
        $script:LastObservedDiskFlow = $effectiveFlow
        # Do NOT advance $script:LastReadBlackboardText here: $raw may contain unseen concurrent
        # edits from another writer, which the 2s poll must still detect and load into the UI.
        $script:ExplicitLeadResumeForStop = ""
        $script:ExplicitLeadResumeSnapshot = ""
        if ($effectiveFlow -match 'STOP|PAUSE') {
            $script:ObservedDiskStopFlow = $effectiveFlow
            $script:ObservedDiskStopSnapshot = $updated
        } else {
            $script:ObservedDiskStopFlow = ""
            $script:ObservedDiskStopSnapshot = ""
        }
        if ($txtStatus) { $txtStatus.Text = "Flow Control synced: $effectiveFlow" }
        return $true
    } catch {
        if ($txtStatus) { $txtStatus.Text = "Flow Control sync failed: $($_.Exception.Message)" }
        return $false
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

$rbGo.add_Checked({
    & $armExplicitLeadResume
    Update-UiActiveTurn; Mark-FormDirty
})
$rbGo.add_Click({
    # Fires only on real user click (even when GO is already selected): immediately sync GO to disk.
    & $armExplicitLeadResume
    if (-not $script:SuppressFormDirty -and -not $script:HeadlessTest) {
        [void](Save-FlowControlImmediate -RequestedFlow (Get-FlowControlString))
    }
})
$rbPause.add_Checked({
    $script:ExplicitLeadResumeForStop = ""
    $script:ExplicitLeadResumeSnapshot = ""
    Update-UiActiveTurn; Mark-FormDirty
})
$rbPause.add_Click({
    if (-not $script:SuppressFormDirty -and -not $script:HeadlessTest) {
        [void](Save-FlowControlImmediate -RequestedFlow (Get-FlowControlString))
    }
})
$rbStop.add_Checked({
    $script:ExplicitLeadResumeForStop = ""
    $script:ExplicitLeadResumeSnapshot = ""
    Update-UiActiveTurn; Mark-FormDirty
})
$rbStop.add_Click({
    if (-not $script:SuppressFormDirty -and -not $script:HeadlessTest) {
        [void](Save-FlowControlImmediate -RequestedFlow (Get-FlowControlString))
    }
})
$chkSignHuman.add_Checked({
    if ($script:PhaseAdvanceGateLatched -and $script:PhaseAdvanceUncheckObserved) {
        $script:PhaseAdvanceGateLatched = $false
        $script:PhaseAdvanceUncheckObserved = $false
    }
    Check-PhaseAutoAdvance
    Update-UiActiveTurn
    Mark-FormDirty
})
$chkSignHuman.add_Unchecked({
    if (-not $script:SuppressAutoAdvanceLatchReset) {
        $script:PhaseAdvanceUncheckObserved = $true
    }
    Update-UiActiveTurn
    Mark-FormDirty
})
$chkSignCursor.add_Checked({
    if ($script:PhaseAdvanceGateLatched -and $script:PhaseAdvanceUncheckObserved) {
        $script:PhaseAdvanceGateLatched = $false
        $script:PhaseAdvanceUncheckObserved = $false
    }
    Check-PhaseAutoAdvance
    Update-UiActiveTurn
    Mark-FormDirty
})
$chkSignCursor.add_Unchecked({
    if (-not $script:SuppressAutoAdvanceLatchReset) {
        $script:PhaseAdvanceUncheckObserved = $true
    }
    Update-UiActiveTurn
    Mark-FormDirty
})
$chkSignGemini.add_Checked({
    if ($script:PhaseAdvanceGateLatched -and $script:PhaseAdvanceUncheckObserved) {
        $script:PhaseAdvanceGateLatched = $false
        $script:PhaseAdvanceUncheckObserved = $false
    }
    Check-PhaseAutoAdvance
    Update-UiActiveTurn
    Mark-FormDirty
})
$chkSignGemini.add_Unchecked({
    if (-not $script:SuppressAutoAdvanceLatchReset) {
        $script:PhaseAdvanceUncheckObserved = $true
    }
    Update-UiActiveTurn
    Mark-FormDirty
})
$txtPrompt.add_TextChanged({ Mark-FormDirty; Test-UnsafeObjective $txtPrompt.Text })
if ($txtBugs) { $txtBugs.add_TextChanged({ Update-BugsVisibility; Mark-FormDirty; Enter-ReconcilePhase }) }
foreach ($hide in @($chkShowObjective, $chkShowAlignment, $chkShowNotes, $chkShowResponses)) {
    if ($hide) { $hide.add_Click({ Update-PanelVisibility }) }
}
Update-PanelVisibility
Update-BugsVisibility
$txtAlignment.add_TextChanged({ Mark-FormDirty })
$txtHumanNotes.add_TextChanged({ Mark-FormDirty })
if ($rtbCursorLast) {
    $rtbCursorLast.add_SizeChanged({
        if ($rtbCursorLast.Document -and $rtbCursorLast.ActualWidth -gt 48) {
            $rtbCursorLast.Document.PageWidth = $rtbCursorLast.ActualWidth - 16
        }
    })
    $menu1 = New-Object System.Windows.Controls.ContextMenu
    $item1 = New-Object System.Windows.Controls.MenuItem
    $item1.Header = "🤝 Promote to Alignment"
    $item1.add_Click({
        Promote-SelectedBulletToAlignment -rtbSource $rtbCursorLast -seatName (Get-Seat1Client)
    })
    [void]$menu1.Items.Add($item1)
    $rtbCursorLast.ContextMenu = $menu1
}
if ($rtbGeminiLast) {
    $rtbGeminiLast.add_SizeChanged({
        if ($rtbGeminiLast.Document -and $rtbGeminiLast.ActualWidth -gt 48) {
            $rtbGeminiLast.Document.PageWidth = $rtbGeminiLast.ActualWidth - 16
        }
    })
    $menu2 = New-Object System.Windows.Controls.ContextMenu
    $item2 = New-Object System.Windows.Controls.MenuItem
    $item2.Header = "🤝 Promote to Alignment"
    $item2.add_Click({
        Promote-SelectedBulletToAlignment -rtbSource $rtbGeminiLast -seatName (Get-Seat2Client)
    })
    [void]$menu2.Items.Add($item2)
    $rtbGeminiLast.ContextMenu = $menu2
}
if ($btnPromoteSeat1) {
    $btnPromoteSeat1.add_Click({
        Promote-SelectedBulletToAlignment -rtbSource $rtbCursorLast -seatName (Get-Seat1Client)
    })
}
if ($btnPromoteSeat2) {
    $btnPromoteSeat2.add_Click({
        Promote-SelectedBulletToAlignment -rtbSource $rtbGeminiLast -seatName (Get-Seat2Client)
    })
}
$txtIssueNum.add_TextChanged({
    Mark-FormDirty
    if (-not $txtIssueNum.Text.Trim()) {
        $txtIssueTitle.Text = ""
    }
})

function Get-NormalizedRole {
    param([string]$role)
    if ([string]::IsNullOrWhiteSpace($role)) { return "idle" }
    return (($role.Trim() -split '\s+')[0]).ToLower()
}

function Test-CloseProjectDeniedPath {
    param([string]$relPath)
    $n = ($relPath -replace '\\', '/').Trim().Trim('"')
    if ($n -match '(^|/)\.env($|\.)' -or $n -match '\.pem$' -or $n -match '(?i)secret|credential') { return $true }
    if ($n -match '(?i)(^|/)\.ai/(blackboard\.md|clients\.json)$') { return $true }
    if ($n -match '(?i)(^|/)\.ai/(history|saved)/') { return $true }
    return $false
}

function Get-CloseAllowPatterns {
    $allowFile = Join-Path $script:AiDir "close-allow.json"
    if (-not (Test-Path -LiteralPath $allowFile)) { return $null }
    try {
        $json = Get-Content -LiteralPath $allowFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($json -and $json.paths) { return @($json.paths | Where-Object { $_ }) }
    } catch {}
    return $null
}

function Test-CloseProjectAllowedPath {
    param([string]$relPath)
    $n = ($relPath -replace '\\', '/').Trim().Trim('"')
    if (Test-CloseProjectDeniedPath $n) { return $false }
    $patterns = Get-CloseAllowPatterns
    if ($null -eq $patterns -or $patterns.Count -eq 0) { return $true }
    foreach ($pattern in $patterns) {
        $p = ([string]$pattern) -replace '\\', '/'
        if ($n -like $p) { return $true }
    }
    return $false
}

function Get-CloseProjectGitAudit {
    $raw = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot status --porcelain -uall 2>$null)
    $tracked = [System.Collections.Generic.List[string]]::new()
    $untracked = [System.Collections.Generic.List[string]]::new()
    $allowed = [System.Collections.Generic.List[string]]::new()
    $blocked = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $raw) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $isUntracked = $line.StartsWith('??')
        $path = $line.Substring([Math]::Min(3, $line.Length)).Trim()
        if ($path -match ' -> ') { $path = ($path -split ' -> ')[-1] }
        $path = $path.Trim('"') -replace '\\', '/'
        if ($path -match '(?i)(^|/)\.ai/(blackboard\.md|clients\.json)$') { continue }
        if ($path -match '(?i)(^|/)\.ai/(history|saved)/') { continue }
        if ($isUntracked) { [void]$untracked.Add($path); continue }
        [void]$tracked.Add($path)
        if (Test-CloseProjectAllowedPath $path) { [void]$allowed.Add($path) } else { [void]$blocked.Add($path) }
    }
    [pscustomobject]@{
        Tracked   = @($tracked)
        Untracked = @($untracked)
        Allowed   = @($allowed)
        Blocked   = @($blocked)
    }
}

function Update-GitStatusSummary {
    if (-not $txtGitStatusSummary) { return }
    try {
        $branch = (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot branch --show-current 2>$null)
        if (-not $branch) { $branch = "detached" }
        $rawStatus = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot status --porcelain -uall 2>$null)
        $dirty = @($rawStatus | Where-Object { $_ -and $_.Trim() -and ($_ -notmatch '(?i)(^|/)\.ai/') })
        if ($dirty.Count -gt 0) {
            $txtGitStatusSummary.Text = "Git: $branch ($($dirty.Count) changed)"
            $txtGitStatusSummary.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
            $firstFiles = ($dirty | Select-Object -First 8) -join "`n"
            $txtGitStatusSummary.ToolTip = "Branch: $branch`nUncommitted changes ($($dirty.Count)):`n$firstFiles"
        } else {
            $txtGitStatusSummary.Text = "Git: $branch (clean)"
            $txtGitStatusSummary.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
            $txtGitStatusSummary.ToolTip = "Branch: $branch`nWorking tree clean."
        }
    } catch {
        $txtGitStatusSummary.Text = "Git: unavailable"
    }
}

function Invoke-CloseProjectGitShip {
    param(
        [bool]$allSigned,
        [bool]$promptConfirm = $true
    )
    if (-not $allSigned) { return }
    if ($promptConfirm -and (Test-SameFullPath $script:RepoRoot $script:ControllerRoot)) {
        $selfAsk = [System.Windows.MessageBox]::Show(
            "The active git root is the controller repo itself:`n$script:RepoRoot`n`nClose Project will commit and push that repo. Continue only if this session is about the controller.",
            "Controller repo is the git target",
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Warning
        )
        if ($selfAsk -ne [System.Windows.MessageBoxResult]::Yes) {
            $txtStatus.Text = "Close Project git ship cancelled. Browse to the target repo board first."
            return
        }
    }
    $audit = Get-CloseProjectGitAudit
    $lines = [System.Collections.Generic.List[string]]::new()
    [void]$lines.Add("Git audit before Close Project ($script:AppVersion):")
    [void]$lines.Add("Repo: $script:RepoRoot")
    if ($audit.Allowed.Count -gt 0) { [void]$lines.Add("Tracked dirty (can commit):`n  " + ($audit.Allowed -join "`n  ")) } else { [void]$lines.Add("Tracked dirty: none") }
    if ($audit.Blocked.Count -gt 0) { [void]$lines.Add("Refused (secrets, .ai, or outside optional close-allow.json):`n  " + ($audit.Blocked -join "`n  ")) }
    if ($audit.Untracked.Count -gt 0) { [void]$lines.Add("Untracked (will NOT auto-add):`n  " + ($audit.Untracked -join "`n  ")) }
    [void]$lines.Add("")
    if ($audit.Allowed.Count -gt 0) {
        $doCommit = if ($promptConfirm) {
            [void]$lines.Add("Commit these tracked files now?")
            ([System.Windows.MessageBox]::Show(($lines -join "`n"), "Close Project git audit", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question) -eq [System.Windows.MessageBoxResult]::Yes)
        } else {
            $false
        }
        if ($doCommit) {
            foreach ($p in $audit.Allowed) {
                git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot add -- $p
            }
            $issueHint = $txtIssueNum.Text.Trim()
            $msg = if ($issueHint -and $issueHint -ne "none") {
                "docs: ship on Close Project (Refs #$issueHint)"
            } else {
                "docs: ship on Close Project"
            }
            git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot commit -m $msg
            if ($LASTEXITCODE -ne 0) {
                $txtStatus.Text = "Warning: git commit on Close Project failed (exit $LASTEXITCODE)."
            }
        }
    }
    if ($audit.Blocked.Count -gt 0) {
        if ($promptConfirm) {
            [System.Windows.MessageBox]::Show("Push skipped. Refused dirty paths are still in the working tree:`n`n" + ($audit.Blocked -join "`n"), "Close Project push skipped", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
        }
        $txtStatus.Text = "Push skipped: refused dirty paths remain."
        return
    }
    if (-not $promptConfirm) { return }
    git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot fetch origin $script:ShipBranch 2>$null | Out-Null
    $aheadStr = (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot rev-list --count "origin/$($script:ShipBranch)..HEAD" 2>$null)
    $behindStr = (git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot rev-list --count "HEAD..origin/$($script:ShipBranch)" 2>$null)
    $aheadCount = 0
    $behindCount = 0
    if ($aheadStr -match '^\d+$') { $aheadCount = [int]$aheadStr }
    if ($behindStr -match '^\d+$') { $behindCount = [int]$behindStr }

    if ($behindCount -gt 0) {
        # Pre-flight conflict dry run using modern git merge-tree --write-tree
        $hasConflicts = $false
        $mergeTreeOut = @(git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot merge-tree --write-tree HEAD origin/main 2>&1)
        if ($LASTEXITCODE -ne 0 -or ($mergeTreeOut -match 'CONFLICT|conflicts')) {
            $hasConflicts = $true
        }
        if ($hasConflicts) {
            [System.Windows.MessageBox]::Show("Pre-flight conflict dry-run FAILED:`n`nLocal main is behind origin/main by $behindCount commit(s) and potential MERGE CONFLICTS were detected.`n`nPush cannot succeed. Please pull and rebase manually before closing.", "Pre-Flight Conflict Warning", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error)
            $txtStatus.Text = "Pre-flight check: $behindCount commits behind origin/main with conflicts."
        } else {
            [System.Windows.MessageBox]::Show("Pre-flight dry-run check:`n`nLocal main is behind origin/main by $behindCount commit(s).`n`nPush will be rejected until local is updated. Please pull/rebase with origin/main.", "Branch Behind origin/main", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
            $txtStatus.Text = "Pre-flight check: $behindCount commits behind origin/main."
        }
    } elseif ($aheadCount -gt 0) {
        $pushPrompt = [System.Windows.MessageBox]::Show("Pre-flight dry-run PASSED: Clean fast-forward verified (0 behind, $aheadCount ahead).`n`nPush to origin/$script:ShipBranch now?", "Upload to GitHub (Pre-flight Passed)", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
        if ($pushPrompt -eq [System.Windows.MessageBoxResult]::Yes) {
            $txtStatus.Text = "Pushing to origin/$script:ShipBranch..."
            git -c "safe.directory=$($script:RepoRoot -replace '\\', '/')" -C $script:RepoRoot push origin $script:ShipBranch
            if ($LASTEXITCODE -eq 0) {
                $txtStatus.Text = "Pushed to origin/$script:ShipBranch."
            } else {
                [System.Windows.MessageBox]::Show("git push failed (exit $LASTEXITCODE). Archive will still run. Pull/rebase if needed.", "Push failed", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
                $txtStatus.Text = "Warning: push failed (exit $LASTEXITCODE)."
            }
        }
    } else {
        $txtStatus.Text = "Pre-flight check: Local is synchronized with origin/$script:ShipBranch (0 ahead, 0 behind)."
    }
}

function Invoke-CloseProjectWorkflow {
    param(
        [bool]$promptConfirm = $true
    )
    $script:ClosingSignoffsCompleted = $false
    $signHuman = if ($chkSignHuman) { [bool]$chkSignHuman.IsChecked } else { $false }
    $signCursor = if ($chkSignCursor) { [bool]$chkSignCursor.IsChecked } else { $false }
    $signGemini = if ($chkSignGemini) { [bool]$chkSignGemini.IsChecked } else { $false }

    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    $need1 = Test-SeatRequired $cbCursorRole $s1 $chkGateSeat1
    $need2 = Test-SeatRequired $cbGeminiRole $s2 $chkGateSeat2

    $missingExtraHumans = @()
    foreach ($cbH in @($chkSignHuman2, $chkSignHuman3, $chkSignHuman4)) {
        if ($cbH -and $cbH.Visibility -eq [System.Windows.Visibility]::Visible -and -not $cbH.IsChecked) {
            $missingExtraHumans += [string]$cbH.Content
        }
    }
    $allSigned = Test-RequiredSignoffsMet -Mode "L3"
    $phaseNow = Get-PhaseString

    if (-not $allSigned) {
        $neededList = @()
        if (-not $signHuman) { $neededList += "Human" }
        foreach ($mh in $missingExtraHumans) { $neededList += $mh }
        if ($need1 -and -not $signCursor) { $neededList += $s1 }
        if ($need2 -and -not $signGemini) { $neededList += $s2 }
        if ($neededList.Count -eq 0) { $neededList += "Human" }
        $neededStr = $neededList -join ", "
        if ($promptConfirm) {
            [System.Windows.MessageBox]::Show(
                "Cannot close project: Required participant sign-offs ($neededStr) must be checked ([x]).`n`nPlease ensure all required sign-offs are completed before closing.",
                "Sign-offs Incomplete",
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Warning
            ) | Out-Null
        }
        if ($txtStatus) { $txtStatus.Text = "Close Project blocked: Required sign-offs ($neededStr) must all be checked." }
        return $false
    }

    if ($script:HeadlessTest) { return $true }

    if ($promptConfirm) {
        if ($phaseNow -ne "test" -and $phaseNow -ne "debrief" -and $phaseNow -ne "ready" -and $phaseNow -ne "closed") {
            $testWarn = [System.Windows.MessageBox]::Show(
                "Project phase is '$phaseNow' (not test or debrief). For programs/scripts, sign-off should follow the test phase.`n`nClose anyway?",
                "Testing phase not reached",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($testWarn -ne [System.Windows.MessageBoxResult]::Yes) {
                return $false
            }
        }

        $confirmMsg = "Required participants have signed off.`n`nClose this project, archive session history, and reset board to idle?"
        $result = [System.Windows.MessageBox]::Show($confirmMsg, "Close Project", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
        if ($result -ne [System.Windows.MessageBoxResult]::Yes) {
            return $false
        }
    }

    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    Invoke-CloseProjectGitShip -allSigned ([bool]$allSigned) -promptConfirm $promptConfirm

    $num = if ($txtIssueNum) { $txtIssueNum.Text.Trim() } else { "" }
    if ($promptConfirm -and $num -and $num -ne "none") {
        $closeIssuePrompt = [System.Windows.MessageBox]::Show("Linked GitHub Issue #$num detected.`n`nClose Issue #$num on GitHub via gh CLI?", "Close GitHub Issue #$num", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
        if ($closeIssuePrompt -eq [System.Windows.MessageBoxResult]::Yes) {
            try {
                if ($txtStatus) { $txtStatus.Text = "Closing issue #$num via gh CLI..." }
                $targetRepo = Get-TargetGitHubRepo
                $closeArgs = @("issue", "close", $num, "--comment", "Completed with sign-offs from Human, $s1, and $s2.")
                if ($targetRepo) { $closeArgs += @("--repo", $targetRepo) }
                & gh @closeArgs
                if ($txtStatus) { $txtStatus.Text = "Closed GitHub Issue #$num." }
            } catch {
                if ($txtStatus) { $txtStatus.Text = "Warning: Failed to close issue #$num via gh: $_" }
            }
        }
    }

    # Derive slug for archive
    $slug = "closed"
    if ($num -and $num -ne "none") {
        $slug += "-issue$num"
    } else {
        $firstLine = if ($txtPrompt) { ($txtPrompt.Text -split "\r?\n")[0].Trim() } else { "" }
        if ($firstLine) {
            $short = ($firstLine -replace '[^a-zA-Z0-9]', '-').Trim('-')
            if ($short.Length -gt 25) { $short = $short.Substring(0, 25).Trim('-') }
            if ($short) { $slug += "-$short" }
        }
    }

    $null = Auto-ArchiveSnapshot -customLabel $slug
    Clear-FormInMemory
    $script:ClosingSignoffsCompleted = $false
    Set-Phase "ready"
    if ($rbGo) { $rbGo.IsChecked = $true }
    $resetOk = Save-BlackboardContent -clearScratchpads
    if (-not $resetOk) {
        if ($promptConfirm) {
            [System.Windows.MessageBox]::Show(
                "Project was archived, but the blackboard could not be cleared. Check the status bar and use Reset to retry.",
                "Blackboard Reset Failed",
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Warning
            ) | Out-Null
        }
        if ($txtStatus -and ($txtStatus.Text -notmatch '^Save skipped|^Board lease')) {
            $txtStatus.Text = "Close Project warning: archive saved, but blackboard was not cleared."
        }
        return $false
    }
    if ($chkNewChatKickoff) {
        $targetTag = if ($cbKickoffTarget -and $cbKickoffTarget.SelectedItem) { [string]$cbKickoffTarget.SelectedItem.Tag } else { "Both" }
        $isCodex = Test-CodexNewChatTargeted -Seat1 $s1 -Seat2 $s2 -Seat3 (Get-SeatClientBySlot -Slot 3) -Seat4 (Get-SeatClientBySlot -Slot 4) -AiCount (Get-SelectedAiCount) -Target $targetTag
        if (-not $isCodex) {
            $chkNewChatKickoff.IsChecked = $true
        }
    }
    Update-KickoffButtonTooltips
    if ($txtStatus) { $txtStatus.Text = "Project closed & archived to .ai/history. Controller reset to ready state. New Chat armed for next project." }
    return $true
}

function Get-RoleGuidance {
    param([string]$role)
    $boardPath = $script:BlackboardPath
    $phase = Get-PhaseString
    if ($phase -eq "ready" -or $phase -eq "closed") {
        return "This project/objective is READY. All sign-offs complete. Hold IDLE. Do not modify files or execute tasks unless a new active objective is assigned."
    }
    if ($phase -eq "debrief") {
        return "Project phase is DEBRIEF. Retain objective text on the board until debrief answers are written. Answer these four items for this run: Did we complete the mission? Give a short grade for yourself and for the other occupied seat. What would you do differently? Give suggestions covering the process, the work, and the rules (unbounded list with at least one Process, one Work, and one Rules line). Do not modify tracked files. Sign off immediately after writing your complete debrief answers (do not wait for the Human Lead). Human Lead sign-off remains required before Close Project."
    }
    if ($phase -eq "reconcile") {
        return "Project phase is RECONCILE. The human advances one occupied seat at a time. The seat that disagreed goes first and states why. Each occupied seat has five turns, not five shared. If it is still open after those turns, the human makes the call. Reconcile ends when every occupied seat and the human have signed off. Do not modify tracked files."
    }
    if ($phase -eq "review") {
        return "Project phase is REVIEW. Read the implementer's notes and diff. On this first review pass, write each UI control to the board, read that markdown back into the control, and compare them before sign-off. A parse-only check does not pass review. FORBIDDEN: editing the same tracked files the implementer is changing. GO does not make you implement."
    }
    if ($phase -eq "test") {
        return "Project phase is TEST. Run scripts/blackboard-ui-test.ps1. It uses a hidden window and does not attach to the already-open controller. Record its PASS or FAIL in your scratchpad. Do not start a second interactive controller. FORBIDDEN: new features. After a recorded pass (or N/A with why), set your Agent Roles Sign-off [x] and scratchpad Sign-off: [x]. GO does not mean implement."
    }
    if ($phase -eq "discuss") {
        return "You hold ADVISE. The first discuss note includes one turn-parameter table with columns parameter, value, and who decided. Reconcile turns are five per occupied seat, not five shared. The other seat edits a cell or answers Agree. End your note with `- **Agreed**: <decision>` sentences, or a single `- **Agree** if the other agent's scratchpad is already right. FORBIDDEN: editing tracked repo files."
    }
    if ($phase -eq "pitch") {
        return "Project phase is PITCH. Suggest additions, improvements, updates, fixes, or alternatives to whatever is listed in the current objective. Human has the final say on what moves on to discussion. FORBIDDEN: editing tracked files, git operations. Propose options with trade-offs in your scratchpad. End your note with your proposals and phase sign-off when aligned."
    }
    switch (Get-NormalizedRole $role) {
        "implement" {
            $modeNote = ""
            if ($cbImplementMode -and $cbImplementMode.SelectedItem -and [string]$cbImplementMode.SelectedItem.Content -match 'Issue') {
                $modeNote = " Implement mode is Submit GitHub Issues. File GitHub issues only. Do not edit tracked files."
            }
            "You hold IMPLEMENT. Before the first code edit, copy the current build into .ai/saved/ and write that path on the board. That copy is not a git commit. Review objective and Alignment in '$boardPath', then land the change. Append progress under your scratchpad heading only. Do not edit the other agent's scratchpad or the Human Lead's notes.$modeNote"
        }
        "review"    { "You hold REVIEW. Read the implementer's notes and diff. Record findings in your scratchpad. FORBIDDEN: editing the same tracked files they are changing. GO does not make you implement." }
        "advise"    { "You hold ADVISE. Analyze and recommend in your scratchpad only. FORBIDDEN: editing tracked repo files, git commit/push, live infrastructure changes. REQUIRED: Edit '$boardPath' under your scratchpad heading. End your note with `- **Agreed**: <decision>` sentences, or a single `- **Agree**` if the other agent's scratchpad is already right, so consensus auto-promotes to Alignment." }
        "plan"      { "You hold PLAN. Propose approach and risks in your scratchpad. Do not edit tracked files unless the Human Lead says so." }
        "inventory" { "You hold INVENTORY. Read environment/tools/git log. No live writes. No tracked-file edits except your blackboard scratchpad." }
        default     { "You hold IDLE. Read the board. Do not act. Do not edit files. Wait." }
    }
}

function Get-KickoffPromptForAgent {
    param(
        [string]$agentName,
        [string]$role,
        [string]$seatId = "seat1"
    )

    $normRole = Get-NormalizedRole $role
    $flow = Get-FlowControlString
    $phase = Get-PhaseString
    $issueNum = $txtIssueNum.Text.Trim()
    $issueText = if ($issueNum -and $issueNum -ne "none") { " for GitHub Issue #$issueNum" } else { "" }
    $boardPath = $script:BlackboardPath

    $fullObj = ""
    if ($txtPrompt -and $txtPrompt.Text) {
        $fullObj = $txtPrompt.Text.Trim()
    }
    if (-not $fullObj) { $fullObj = "(Refer to $boardPath)" }

    $roleGuidance = Get-RoleGuidance $normRole
    if ($normRole -eq "idle") {
        return @"
You hold IDLE on $script:ProjectName$issueText.
Phase: $phase. Flow: $flow.
Read $boardPath. Do not act and do not edit files.
"@
    }
    return @"
Read $boardPath. Follow the blackboard skill. Open one other project skill only when this objective matches it. Do not paste skill bodies into chat.
- Agent: $agentName
- Assigned Role: $normRole
- Project Phase: $phase
- Flow Control: $flow
- Canonical Blackboard: $boardPath

Current Objective:
$fullObj

$roleGuidance
"@
}

function Get-RepromptPromptForAgent {
    param(
        [string]$agentName,
        [string]$role,
        [string]$seatId = "seat1",
        [string]$customDirective = ""
    )
    $normRole = Get-NormalizedRole $role
    $flow = Get-FlowControlString
    $phase = Get-PhaseString
    $boardPath = $script:BlackboardPath
    $leadDirective = if ($customDirective) {
        $customDirective
    } elseif ($phase -eq "pitch") {
        "Read $boardPath again. Pitch suggestions, improvements, updates, or alternative approaches to the current objective in your scratchpad. Human Lead decides what graduates to discussion."
    } elseif ($normRole -eq "advise" -or $phase -eq "advise" -or $phase -eq "discuss") {
        "Read $boardPath again and respond to the latest notes from the other agent or the Human Lead. End your note with `- **Agreed**: <decision>` sentences, or a single `- **Agree**` if the other agent's scratchpad is already right, so consensus auto-promotes to Alignment."
    } else {
        "Read $boardPath again and respond to the latest notes from the other agent or the Human Lead."
    }
    if ($normRole -eq "idle") {
        return "IDLE. Phase: $phase. Read $boardPath. Do not act and do not edit files."
    }
    return @"
$leadDirective
Stay in role $normRole. Phase: $phase. Flow: $flow.
Read $boardPath again. Do not paste the scratchpad into chat.
"@
}

function Remove-DanglingSeparators {
    param([string]$text)
    if ([string]::IsNullOrWhiteSpace($text)) { return "" }
    $lines = @($text -split "`r?`n")
    $end = $lines.Count
    while ($end -gt 0) {
        $trimmed = $lines[$end - 1].Trim()
        if ($trimmed -eq "" -or $trimmed -eq "---") { $end-- } else { break }
    }
    if ($end -le 0) { return "" }
    if ($end -eq 1) { return $lines[0].TrimEnd() }
    return (($lines[0..($end - 1)] -join "`n").TrimEnd())
}

function Join-TextWithSeparator {
    param([string]$existing, [string]$addition)
    if ([string]::IsNullOrWhiteSpace($addition)) { return $existing }
    $add = Remove-DanglingSeparators $addition
    if ([string]::IsNullOrWhiteSpace($add)) { return $existing }
    if ([string]::IsNullOrWhiteSpace($existing)) { return $add }
    $base = Remove-DanglingSeparators $existing
    if ([string]::IsNullOrWhiteSpace($base)) { return $add }
    return ($base + [Environment]::NewLine + [Environment]::NewLine + $add)
}

function Get-LatestTurnText {
    param([string]$pad)
    if ([string]::IsNullOrWhiteSpace($pad)) { return "" }
    $lines = @($pad -split "`r?`n")
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^[-*]\s+(?!\*\*Agreed\*\*)') { $start = $i; break }
    }
    if ($start -lt 0) { return $pad.Trim() }
    $end = $lines.Count
    for ($j = $start + 1; $j -lt $lines.Count; $j++) {
        if ($lines[$j] -match '^[-*]\s+(?!\*\*Agreed\*\*)') { $end = $j; break }
    }
    if ($end -le $start) { return "" }
    return (($lines[$start..($end - 1)] -join "`n").Trim())
}

function Test-LatestTurnSigned {
    param([string]$pad)
    $turn = Get-LatestTurnText $pad
    if ([string]::IsNullOrWhiteSpace($turn)) { return $false }
    return $turn -match '(?i)Sign-?off\s*(?:\*\*)?\s*:\s*\[x\]'
}

function Test-AutoRelaunchReady {
    param(
        [bool]$diskNewer,
        [bool]$formDirty,
        $seenUtc,
        $nowUtc,
        [int]$settleSeconds = 8
    )
    # Automatic relaunch timer removed in v1.2.36 in favor of prompt button lockout.
    return $false
}

function Test-UnsignedTestRollback {
    param(
        [string]$phase,
        [bool]$autoStep,
        [string]$flow,
        [bool]$padChanged,
        [string]$pad
    )
    if ($phase -ne "test") { return $false }
    if (-not $autoStep) { return $false }
    if ($flow -match "STOP|PAUSE") { return $false }
    if (-not $padChanged) { return $false }
    if ([string]::IsNullOrWhiteSpace($pad)) { return $false }
    if ($pad -match '(?i)^-\s*\(.*(?:updates?|scratchpad)') { return $false }
    return -not (Test-LatestTurnSigned $pad)
}

function Get-LastMarkdownBody {
    param(
        [string]$raw,
        [string]$headingLineRegex
    )
    if ([string]::IsNullOrEmpty($raw)) { return "" }
    $pattern = '(?ms)^' + $headingLineRegex + '\s*\r?\n(.*?)(?=\r?\n(?:## |### )|\Z)'
    $ms = [regex]::Matches($raw, $pattern)
    if ($ms.Count -eq 0) { return "" }
    return $ms[$ms.Count - 1].Groups[1].Value.Trim()
}

function Get-SeatScratchpadPatterns {
    param(
        [string]$SeatName,
        [string]$OtherSeatName = "",
        [int]$Slot = 1
    )
    $patterns = New-Object System.Collections.Generic.List[string]
    $seatClean = ([string]$SeatName).Trim()
    $otherClean = ([string]$OtherSeatName).Trim()
    if ($seatClean) {
        [void]$patterns.Add(([regex]::Escape($seatClean)) + '\s+Scratchpad')
    }
    if ($Slot -eq 1) {
        foreach ($legacy in @('Agent\s*1\s+Scratchpad', 'AI\s*1\s+Scratchpad')) {
            [void]$patterns.Add($legacy)
        }
        if ($seatClean -eq 'Antigravity' -and $otherClean -ne 'Gemini') {
            [void]$patterns.Add('Gemini(?:\s+\(Antigravity\))?\s+Scratchpad')
        }
    } else {
        foreach ($legacy in @('Agent\s*2\s+Scratchpad', 'AI\s*2\s+Scratchpad')) {
            [void]$patterns.Add($legacy)
        }
        # Only match Gemini legacy alias on Seat 2 when Seat 2 is Antigravity/Gemini and Seat 1 is not Antigravity.
        if (($seatClean -eq 'Antigravity' -or $seatClean -eq 'Gemini') -and $otherClean -ne 'Antigravity') {
            [void]$patterns.Add('Gemini(?:\s+\(Antigravity\))?\s+Scratchpad')
        }
    }
    return @($patterns)
}

# One canonical seat scratchpad parser for display, sign-off, baseline, and save.
# Tolerates decorated headings (e.g. "### DeepSeek Scratchpad — discuss turn 2"),
# stops at any participant heading (including duplicate same-seat headings),
# and collapses duplicate headings / drops stubs instead of absorbing them.
function Get-SeatScratchpadBody {
    param(
        [string]$Raw,
        [string[]]$HeadingPattern
    )
    if ([string]::IsNullOrEmpty($Raw) -or -not $HeadingPattern) { return "" }
    $lines = @($Raw -split '\r?\n')
    $isSeatMatch = {
        param([string]$Line)
        foreach ($p in $HeadingPattern) {
            if ($Line -match ('^(?:###|##)\s+' + $p + '(?:\s*(?:[—–-].*)?)?\s*$')) { return $true }
        }
        return $false
    }
    $extraHumanNames = @()
    try {
        $extraHumanNames = @(Get-BoardParticipants -Raw $Raw | Where-Object { $_.kind -eq 'human' } | ForEach-Object { [regex]::Escape($_.name) })
    } catch {}
    $isAnyParticipantHeading = {
        param([string]$Line)
        if ($Line -match '^## [^#]') { return $true }
        if ($Line -match '^(?:###|##)\s+.+\s+Scratchpad(?:\s*(?:[—–-].*)?)?\s*$') { return $true }
        if ($Line -match '^(?:###|##)\s+(?:Human(?:\s+\(Lead\)|\s+\d+)?|.+\s+\(Lead\))(?:\s*(?:[—–-].*)?)?\s*$') { return $true }
        foreach ($ehName in $extraHumanNames) {
            if ($Line -match ('^(?:###|##)\s+' + $ehName + '(?:\s*(?:[—–-].*)?)?\s*$')) { return $true }
        }
        return $false
    }

    $blocks = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    # Precompute which lines sit inside fenced code blocks (``` or ~~~) so quoted headings inside a pad are never treated as boundaries.
    $inFence = New-Object bool[] $lines.Count
    $fenceChar = ""
    for ($fi = 0; $fi -lt $lines.Count; $fi++) {
        if ($lines[$fi] -match '^\s*(```|~~~)') {
            $tok = $Matches[1]
            if (-not $fenceChar) {
                $fenceChar = $tok
                $inFence[$fi] = $true
                continue
            } elseif ($tok -eq $fenceChar) {
                $inFence[$fi] = $true
                $fenceChar = ""
                continue
            }
        }
        $inFence[$fi] = [bool]$fenceChar
    }
    $i = 0
    while ($i -lt $lines.Count) {
        if (-not $inFence[$i] -and (& $isSeatMatch $lines[$i])) {
            $j = $i + 1
            while ($j -lt $lines.Count) {
                if (-not $inFence[$j] -and (& $isAnyParticipantHeading $lines[$j])) { break }
                $j++
            }
            if ($j -gt ($i + 1)) {
                $body = (($lines[($i + 1)..($j - 1)] -join "`n").Trim())
                if ($body -and $seen.Add($body)) {
                    [void]$blocks.Add($body)
                }
            }
            $i = $j
            continue
        }
        $i++
    }
    if ($blocks.Count -eq 0) { return "" }
    $realBlocks = @($blocks | Where-Object { $_ -notmatch '(?i)^-\s*\([^)\r\n]*(?:updates?|scratchpad)[^)\r\n]*\)\s*$' })
    if ($realBlocks.Count -gt 0) {
        return ($realBlocks -join "`n`n")
    }
    return $blocks[0]
}

function Get-SeatScratchpadFromRaw {
    param(
        [string]$Raw,
        [string]$SeatName,
        [string]$OtherSeatName = "",
        [int]$Slot = 1
    )
    if ([string]::IsNullOrEmpty($Raw)) { return "" }
    $pats = Get-SeatScratchpadPatterns -SeatName $SeatName -OtherSeatName $OtherSeatName -Slot $Slot
    return (Get-SeatScratchpadBody -Raw $Raw -HeadingPattern $pats)
}

function Read-SaveScratchpads {
    param(
        [string]$Path,
        [string]$Seat1,
        [string]$Seat2,
        [bool]$Clear
    )
    $cursor = "- ($Seat1 updates here)"
    $gemini = "- ($Seat2 updates here)"
    if ($Clear -or [string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) {
        return @{ Cursor = $cursor; Gemini = $gemini }
    }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $cPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $Seat1 -OtherSeatName $Seat2 -Slot 1
    $gPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $Seat2 -OtherSeatName $Seat1 -Slot 2
    if ($cPad) { $cursor = $cPad }
    if ($gPad) { $gemini = $gPad }
    $item = Get-Item -LiteralPath $Path
    # Raw travels back with the pads so the writer can compare the file's actual bytes
    # immediately before it writes. Size plus timestamp misses an outside write that
    # changes content without changing length inside the filesystem's timestamp
    # granularity; the bytes cannot miss it. Ticks/Length stay for the settle loop.
    return @{ Cursor = $cursor; Gemini = $gemini; Raw = $raw; Ticks = $item.LastWriteTimeUtc.Ticks; Length = $item.Length }
}

function Get-ScratchpadExcerpt {
    param(
        [string]$body,
        [int]$maxChars = 4000,
        [int]$maxLines = 28,
        [string]$PreferRole = ""
    )
    if ([string]::IsNullOrWhiteSpace($body)) { return "" }
    $trimmed = $body.Trim()

    $rawLines = $trimmed -split "\r?\n"
    $cleanLines = @()
    foreach ($l in $rawLines) {
        if ($l -match '(?i)^\s*[-*]?\s*(?:\*\*)?Sign-?off(?:\*\*)?[:\s]') { continue }
        $cleanLines += $l
    }
    if ($cleanLines.Count -eq 0) { return "" }

    $topLevelIndices = @()
    for ($i = 0; $i -lt $cleanLines.Count; $i++) {
        if ($cleanLines[$i] -match '^[-*]\s+\*\*(?:Role|Phase)\*\*') {
            $topLevelIndices += $i
        }
    }
    # Do not treat every "- **title**" bullet as a turn. That cut the pane to one line
    # whenever a note used bold labels (SUG-01, Agree, Accept). Split only on Role/Phase headers.

    $startIdx = 0
    $endExclusive = $cleanLines.Count
    if ($topLevelIndices.Count -gt 0) {
        # Prefer the first `- **Role**: \`current\`` turn (prepend or append). Else first titled, skip IDLE.
        $pick = 0
        $roleKey = ([string]$PreferRole).Trim().ToLowerInvariant()
        if ($roleKey) {
            for ($t = 0; $t -lt $topLevelIndices.Count; $t++) {
                $line = $cleanLines[$topLevelIndices[$t]]
                if ($line -match '(?i)^\s*[-*]\s+\*\*Role\*\*' -and $line.ToLowerInvariant().Contains($roleKey)) {
                    $pick = $t
                    break
                }
            }
        }
        if ($cleanLines[$topLevelIndices[$pick]] -match '(?i)^\s*[-*]\s+\*\*[^*]*IDLE') {
            for ($t = 0; $t -lt $topLevelIndices.Count; $t++) {
                if ($cleanLines[$topLevelIndices[$t]] -notmatch '(?i)^\s*[-*]\s+\*\*[^*]*IDLE') {
                    $pick = $t
                    break
                }
            }
        }
        $startIdx = $topLevelIndices[$pick]
        if ($pick -lt ($topLevelIndices.Count - 1)) {
            $endExclusive = $topLevelIndices[$pick + 1]
        } else {
            $endExclusive = $cleanLines.Count
        }
    }

    $excerptLines = @()
    for ($i = $startIdx; $i -lt $endExclusive; $i++) {
        $excerptLines += $cleanLines[$i]
        if ($excerptLines.Count -ge $maxLines) {
            $excerptLines += "…"
            break
        }
    }

    $excerpt = $excerptLines -join [Environment]::NewLine
    if ($excerpt.Length -gt $maxChars) {
        return $excerpt.Substring(0, $maxChars).TrimEnd() + "…"
    }
    return $excerpt
}

function Set-LastResponseDocument {
    param($rtb, [string]$markdown)
    if (-not $rtb) { return }
    if ([string]::IsNullOrWhiteSpace($markdown)) { $markdown = "(no scratchpad yet)" }
    $doc = Render-MarkdownToFlowDocument -text $markdown -ChatStyle
    $w = $rtb.ActualWidth
    if ($w -gt 48) { $doc.PageWidth = $w - 16 }
    $rtb.Document = $doc
}

function Update-LastResponsePanes {
    param(
        [string]$cursorPad,
        [string]$geminiPad
    )
    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    $cRole = if ($cbCursorRole.Text) { $cbCursorRole.Text } else { "" }
    $gRole = if ($cbGeminiRole.Text) { $cbGeminiRole.Text } else { "" }
    $cText = if ($cursorPad) { Get-ScratchpadExcerpt $cursorPad -PreferRole $cRole -maxLines 120 -maxChars 12000 } else { "(no $s1 scratchpad yet)" }
    $gText = if ($geminiPad) { Get-ScratchpadExcerpt $geminiPad -PreferRole $gRole -maxLines 120 -maxChars 12000 } else { "(no $s2 scratchpad yet)" }
    Set-LastResponseDocument $rtbCursorLast $cText
    Set-LastResponseDocument $rtbGeminiLast $gText
}

function Get-LatestTopLevelBullet {
    param([string]$pad)
    if ([string]::IsNullOrEmpty($pad)) { return "" }
    $lines = @($pad -split "`r?`n")
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^[-*]\s+\S') { $start = $i; break }
    }
    if ($start -lt 0) { return "" }
    $end = $lines.Count
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^[-*]\s+\S') { $end = $i; break }
    }
    return ($lines[$start..($end - 1)] -join "`n")
}

function Set-ComboToRole {
    param($combo, [string]$role)
    if (-not $combo) { return }
    for ($i = 0; $i -lt $combo.Items.Count; $i++) {
        if ([string]$combo.Items[$i].Content -eq $role) {
            if ($combo.SelectedIndex -ne $i) { $combo.SelectedIndex = $i }
            return
        }
    }
}

function Ensure-PitchSeatsAdvise {
    if ((Get-PhaseString) -ne "pitch") { return }
    $aiCntPitch = Get-SelectedAiCount
    for ($slot = 1; $slot -le $aiCntPitch; $slot++) {
        $rCb = Get-SeatRoleCombo -Slot $slot
        if ($rCb) { Set-ComboToRole $rCb "advise" }
    }
}

function Test-LatestBulletSignedOff {
    param([string]$pad)
    $latest = Get-LatestTopLevelBullet $pad
    if ([string]::IsNullOrEmpty($latest)) { return $false }
    return [regex]::IsMatch($latest, '(?im)sign-?off(?:\*\*)?\s*:\s*\[x\]')
}

function Sync-SignoffCheckboxes {
    param([string]$raw)
    if ([string]::IsNullOrEmpty($raw)) { return }
    
    Read-SignoffBaseline
    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    $s1Esc = [regex]::Escape($s1)
    $s2Esc = [regex]::Escape($s2)

    # 2. Seat 1: a new latest Sign-off: [x] checks the box. The note from the last advance does not.
    if (Test-RoleNone $cbCursorRole.Text) {
        if ($chkSignCursor) { $chkSignCursor.IsChecked = $false }
        if ($chkGateSeat1) { $chkGateSeat1.IsChecked = $false }
    } else {
    $cWho = $s1Esc + '|Cursor|Agent\s*1'
    $cCleared = $raw -match ('(?m)\|\s*\*\*(?:' + $cWho + ')\*\*\s*\|\s*`[^`]*`\s*\|\s*Active\s*\|\s*\[\s\]')
    $cTable = ($raw -match ('(?m)\|\s*\*\*(?:' + $cWho + ')\*\*\s*\|\s*`[^`]*`\s*\|\s*Active\s*\|\s*\[x\]'))
    $cPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $s1 -OtherSeatName $s2 -Slot 1
    $cPadSign = Test-LatestBulletSignedOff $cPad
    $cPadNorm = if ($cPad) { ($cPad -replace '\r\n', "`n" -replace '\r', "`n").Trim() } else { "" }
    $cHasBaseline = $null -ne $script:CursorPadAtPhaseChange
    $cPadIsNew = $cHasBaseline -and ($cPadNorm -ne $script:CursorPadAtPhaseChange)
    $cFreshSignoff = $cPadSign -and ($cPadIsNew -or ((-not $cHasBaseline) -and $cCleared))
    if ($cFreshSignoff) {
        $chkSignCursor.IsChecked = $true
        $script:NewSignoffDuringLoad = $true
    } elseif ($cTable) {
        $chkSignCursor.IsChecked = $true
    } elseif (-not [string]::IsNullOrWhiteSpace($cPad) -and -not $cPadSign) {
        $chkSignCursor.IsChecked = $false
    } elseif ($cCleared) {
        $chkSignCursor.IsChecked = $false
    }
    }
    
    # 1. Human (Lead): role table is the saved box
    if ($raw -match '(?m)\|\s*\*\*([^*]+)\*\*\s*\|\s*`lead`\s*\|\s*Active\s*\|\s*\[\s\]') {
        $chkSignHuman.IsChecked = $false
    } elseif ($raw -match '(?m)\|\s*\*\*([^*]+)\*\*\s*\|\s*`lead`\s*\|\s*Active\s*\|\s*\[x\]') {
        $chkSignHuman.IsChecked = $true
    }
    Sync-Human2UiFromRaw -Raw $raw

    # 3. Seat 2: a new latest Sign-off: [x] checks the box. The note from the last advance does not.
    if (Test-RoleNone $cbGeminiRole.Text) {
        if ($chkSignGemini) { $chkSignGemini.IsChecked = $false }
        if ($chkGateSeat2) { $chkGateSeat2.IsChecked = $false }
    } else {
    $gWho = $s2Esc + '|Gemini(?:\s+\(Antigravity\))?|Agent\s*2'
    $gCleared = $raw -match ('(?m)\|\s*\*\*(?:' + $gWho + ')\*\*\s*\|\s*`[^`]*`\s*\|\s*Active\s*\|\s*\[\s\]')
    $gTable = ($raw -match ('(?m)\|\s*\*\*(?:' + $gWho + ')\*\*\s*\|\s*`[^`]*`\s*\|\s*Active\s*\|\s*\[x\]'))
    $gPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $s2 -OtherSeatName $s1 -Slot 2
    $gPadSign = Test-LatestBulletSignedOff $gPad
    $gPadNorm = if ($gPad) { ($gPad -replace '\r\n', "`n" -replace '\r', "`n").Trim() } else { "" }
    $gHasBaseline = $null -ne $script:GeminiPadAtPhaseChange
    $gPadIsNew = $gHasBaseline -and ($gPadNorm -ne $script:GeminiPadAtPhaseChange)
    $gFreshSignoff = $gPadSign -and ($gPadIsNew -or ((-not $gHasBaseline) -and $gCleared))
    if ($gFreshSignoff) {
        $chkSignGemini.IsChecked = $true
        $script:NewSignoffDuringLoad = $true
    } elseif ($gTable) {
        $chkSignGemini.IsChecked = $true
    } elseif (-not [string]::IsNullOrWhiteSpace($gPad) -and -not $gPadSign) {
        $chkSignGemini.IsChecked = $false
    } elseif ($gCleared) {
        $chkSignGemini.IsChecked = $false
    }
    }

    # 4. Seats 3 & 4 (when active)
    $aiCountSync = Get-SelectedAiCount
    foreach ($exSlot in @(3, 4)) {
        if ($aiCountSync -lt $exSlot) { continue }
        $exName = Get-SeatClientBySlot -Slot $exSlot
        $exRoleCb = Get-SeatRoleCombo -Slot $exSlot
        $exSignCb = Get-SeatSignCheck -Slot $exSlot
        $exGateCb = Get-SeatGateCheck -Slot $exSlot
        if (-not $exSignCb -or -not $exRoleCb) { continue }
        if (Test-RoleNone $exRoleCb.Text) {
            $exSignCb.IsChecked = $false
            if ($exGateCb) { $exGateCb.IsChecked = $false }
            continue
        }
        $exEsc = [regex]::Escape($exName)
        $exCleared = $raw -match ('(?m)\|\s*\*\*' + $exEsc + '\*\*\s*\|\s*`[^`]*`\s*\|\s*Active\s*\|\s*\[\s\]')
        $exTable = $raw -match ('(?m)\|\s*\*\*' + $exEsc + '\*\*\s*\|\s*`[^`]*`\s*\|\s*Active\s*\|\s*\[x\]')
        if ($exTable) {
            $exSignCb.IsChecked = $true
        } elseif ($exCleared) {
            $exSignCb.IsChecked = $false
        }
    }
}

function Get-ImplementModeString {
    if ($cbImplementMode -and $cbImplementMode.SelectedItem) { return [string]$cbImplementMode.SelectedItem.Content }
    return "Code"
}

function Remove-AlignmentIndexPrefix {
    param([string]$body)
    $body = $body.Trim()
    for ($i = 0; $i -lt 8; $i++) {
        if ($body -match '(?s)^\s*\[(?:AG|DEC)-\d+\]\s*(.*)$') {
            $body = $Matches[1].Trim()
            continue
        }
        if ($body -match '(?s)^\s*\[A(\d+)\]\s*(.*)$') {
            $num = [int]$Matches[1]
            $rest = $Matches[2].Trim()
            $seatToken = ($num -eq 1 -or $num -eq 2) -and ($rest -match '(?is)^(is Cursor|is Antigravity|seat id)')
            if ($seatToken) { break }
            $body = $rest
            continue
        }
        break
    }
    return $body.Trim()
}

function Get-AlignmentWords {
    param([string]$body)
    $t = $body.ToLowerInvariant() -replace '[^\p{L}\p{N}]+', ' '
    $t = $t -replace '\s+', ' '
    return @($t.Trim().Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries) | Where-Object { $_.Length -gt 3 })
}

function Get-NormalizedAlignmentIdentity {
    param([string]$text)
    if ([string]::IsNullOrWhiteSpace($text)) { return "" }
    $norm = $text -replace '^\s*\[AG-\d+\]\s*', ''
    $norm = $norm -replace '`', ''
    $norm = ($norm -replace '\s+', ' ').Trim()
    return $norm
}

function Test-AlignmentRepeat {
    param([string]$earlier, [string]$later)
    $a = Get-NormalizedAlignmentIdentity $earlier
    $b = Get-NormalizedAlignmentIdentity $later
    if ([string]::IsNullOrEmpty($a) -or [string]::IsNullOrEmpty($b)) { return $false }
    return $a.Equals($b, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-AgIdHighWater {
    # HUM23: the highest [AG-n] this board has ever issued, so a retired id is never re-used.
    # Two sources: a persisted monotonic watermark (survives ids retired before the next archive)
    # and the board's history archives (survives a lost watermark). The live ids are the caller's job.
    param([string]$BoardPath = $script:BlackboardPath)
    $max = 0
    $dir = if ($BoardPath) { Split-Path -Parent $BoardPath } else { $script:AiDir }
    if (-not $dir) { return 0 }
    $sidecar = Join-Path $dir "ag-high-water.txt"
    if (Test-Path -LiteralPath $sidecar) {
        try {
            $v = [int](([System.IO.File]::ReadAllText($sidecar, [System.Text.Encoding]::UTF8)).Trim())
            if ($v -gt $max) { $max = $v }
        } catch {}
    }
    $hist = Join-Path $dir "history"
    if (Test-Path -LiteralPath $hist) {
        foreach ($f in @(Get-ChildItem -LiteralPath $hist -Filter "*.md" -File -ErrorAction SilentlyContinue)) {
            try {
                $t = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
                foreach ($m in [regex]::Matches($t, '\[AG-(\d+)\]')) {
                    $v = [int]$m.Groups[1].Value
                    if ($v -gt $max) { $max = $v }
                }
            } catch {}
        }
    }
    return $max
}

function Set-AgIdHighWater {
    # Raise (never lower) the persisted watermark so a later promote cannot re-issue a retired id.
    param([int]$Value, [string]$BoardPath = $script:BlackboardPath)
    if ($Value -le 0) { return }
    $dir = if ($BoardPath) { Split-Path -Parent $BoardPath } else { $script:AiDir }
    if (-not $dir) { return }
    $sidecar = Join-Path $dir "ag-high-water.txt"
    $cur = 0
    if (Test-Path -LiteralPath $sidecar) {
        try { $cur = [int](([System.IO.File]::ReadAllText($sidecar, [System.Text.Encoding]::UTF8)).Trim()) } catch {}
    }
    if ($Value -gt $cur) {
        try { [System.IO.File]::WriteAllText($sidecar, "$Value", (New-Object System.Text.UTF8Encoding($false))) } catch {}
    }
}

function Get-ArchivedAgreedSentences {
    # HUM20: a decision promoted in an earlier round is recorded in that round's history archive.
    # When its live Alignment row is later retired, the pad line that produced it still exists, so
    # the promote keeps re-adding it and the section re-grows. Treat an archived decision as already
    # present so a retired row is not silently re-created on the next load.
    param([string]$BoardPath = $script:BlackboardPath)
    $out = New-Object System.Collections.Generic.List[string]
    $dir = if ($BoardPath) { Split-Path -Parent $BoardPath } else { $script:AiDir }
    if (-not $dir) { return $out }
    $hist = Join-Path $dir "history"
    if (-not (Test-Path -LiteralPath $hist)) { return $out }
    foreach ($f in @(Get-ChildItem -LiteralPath $hist -Filter "*.md" -File -ErrorAction SilentlyContinue)) {
        try {
            $t = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
            # Whole archive, not just its Alignment section: a decision promoted in a past round is
            # recorded in that round's pads even when its Alignment row was later restored away.
            foreach ($s in @(Get-AgreedSentences $t)) {
                if ($s) { [void]$out.Add($s) }
            }
        } catch {}
    }
    return $out
}

$script:PendingAutoPromote = $false
$script:LastAutoPromoteError = ""
$script:IncomingDiskChange = $false
$script:LastDeepSeekComposerElement = $null
$script:HeadlessDshFocusShim = $false
$script:HeadlessDshFocusOk = $false
$script:HeadlessDshValueShim = $false
$script:HeadlessDshValue = ""
$script:HeadlessPromoteFailLease = $false
$script:HeadlessPasteSentinel = ""

$script:HumanColorPalette = @(
    [PSCustomObject]@{ Name = "Gold";  Hex = "#F9E2AF" },
    [PSCustomObject]@{ Name = "Blue";  Hex = "#89B4FA" },
    [PSCustomObject]@{ Name = "Green"; Hex = "#A6E3A1" },
    [PSCustomObject]@{ Name = "Mauve"; Hex = "#CBA6F7" },
    [PSCustomObject]@{ Name = "Pink";  Hex = "#F5C2E7" },
    [PSCustomObject]@{ Name = "Peach"; Hex = "#FAB387" },
    [PSCustomObject]@{ Name = "Teal";  Hex = "#94E2D5" },
    [PSCustomObject]@{ Name = "Text";  Hex = "#CDD6F4" }
)

function Resolve-HumanColor {
    param(
        [string]$Color = "",
        [string]$Kind = "human"
    )
    $defaultHex = if ($Kind -eq "lead") { "#F9E2AF" } else { "#CBA6F7" }
    if ([string]::IsNullOrWhiteSpace($Color)) { return $defaultHex }
    $trimmed = $Color.Trim()
    if ($trimmed -notmatch '^#[0-9A-Fa-f]{6}$') { return $defaultHex }
    $upper = $trimmed.ToUpperInvariant()
    foreach ($entry in $script:HumanColorPalette) {
        if ($entry.Hex.ToUpperInvariant() -eq $upper) { return $entry.Hex }
    }
    return $defaultHex
}

function Format-ParticipantMetaComment {
    param(
        [string]$Id,
        [string]$Color = "",
        [string]$Kind = "human"
    )
    $safeId = ($Id -replace '[^a-zA-Z0-9_-]', '')
    if (-not $safeId) { $safeId = if ($Kind -eq "lead") { "human-1" } else { "human-2" } }
    if ([string]::IsNullOrWhiteSpace($Color)) {
        return "<!-- id:$safeId -->"
    }
    $validColor = Resolve-HumanColor -Color $Color -Kind $Kind
    return "<!-- id:$safeId color:$validColor -->"
}

function Get-BoardParticipants {
    param([string]$Raw)
    $list = @()
    if ([string]::IsNullOrWhiteSpace($Raw)) { return @() }
    $roleSection = Get-LastMarkdownBody $Raw '##\s+Agent Roles\s*&\s*Safety'
    if (-not $roleSection) { return @() }
    $agentIdx = 0
    $humanIdx = 1
    foreach ($line in ($roleSection -split '\r?\n')) {
        if ($line -notmatch '^\|\s*\*\*([^*]+?)\*\*\s*\|\s*`([^`]+)`\s*\|\s*([^|]+?)\s*\|\s*\[( |x|X)\]\s*\|') { continue }
        $name = $Matches[1].Trim()
        $role = $Matches[2].Trim()
        $status = $Matches[3].Trim()
        $signed = ($Matches[4] -match '[xX]')
        $idMatch = [regex]::Match($line, '<!--[^>]*\bid:([a-zA-Z0-9_-]+)')
        $colorMatch = [regex]::Match($line, '<!--[^>]*\bcolor:(#[0-9A-Fa-f]{6})\b')
        $rawColor = if ($colorMatch.Success) { $colorMatch.Groups[1].Value } else { "" }
        $isLead = ($role -eq 'lead' -or $name -match '\(Lead\)$')
        $isExtraHuman = (-not $isLead) -and ($role -match '^(?:human|co-reviewer|co-lead|reviewer-human)$' -or $name -match '^Human\s*\d+')
        if ($isLead) {
            $kind = 'lead'
            $id = if ($idMatch.Success) { $idMatch.Groups[1].Value } else { 'human-1' }
        } elseif ($isExtraHuman) {
            $humanIdx++
            $kind = 'human'
            $id = if ($idMatch.Success) { $idMatch.Groups[1].Value } else { "human-$humanIdx" }
        } else {
            $agentIdx++
            $kind = 'agent'
            $id = if ($idMatch.Success) { $idMatch.Groups[1].Value } else { "agent-$agentIdx" }
        }
        $color = if ($kind -eq 'lead' -or $kind -eq 'human') { Resolve-HumanColor -Color $rawColor -Kind $kind } else { "" }
        $rawValidColor = if (($kind -eq 'lead' -or $kind -eq 'human') -and -not [string]::IsNullOrWhiteSpace($rawColor)) { Resolve-HumanColor -Color $rawColor -Kind $kind } else { "" }
        $list += [PSCustomObject]@{
            id        = $id
            name      = $name
            kind      = $kind
            role      = $role
            status    = $status
            signedOff = $signed
            color     = $color
            rawColor  = $rawValidColor
        }
    }
    return @($list)
}

function Test-HasExtraHumanParticipant {
    param([string]$Raw)
    $parts = @(Get-BoardParticipants -Raw $Raw)
    return [bool]($parts | Where-Object { $_.kind -eq 'human' })
}

function Resolve-FlowControlTransition {
    param(
        [string]$DiskFlow,
        [string]$RequestedFlow,
        [string]$ActorKind = 'lead',
        [switch]$ExplicitLeadResume
    )
    $diskNorm = if ($DiskFlow -match 'STOP') { 'STOP' } elseif ($DiskFlow -match 'PAUSE') { 'PAUSE' } else { 'GO' }
    $reqNorm  = if ($RequestedFlow -match 'STOP') { 'STOP' } elseif ($RequestedFlow -match 'PAUSE') { 'PAUSE' } else { 'GO' }
    $severity = @{ 'GO' = 0; 'PAUSE' = 1; 'STOP' = 2 }
    # Monotonic stop floor: neither non-Lead nor implicit/stale Lead saves may downgrade STOP->PAUSE/GO or PAUSE->GO.
    if ($severity[$reqNorm] -lt $severity[$diskNorm]) {
        if ($ActorKind -ne 'lead' -or -not $ExplicitLeadResume) {
            return [PSCustomObject]@{ Flow = $DiskFlow; Blocked = $true; Reason = 'sticky_stop' }
        }
    }
    return [PSCustomObject]@{ Flow = $RequestedFlow; Blocked = $false; Reason = '' }
}

function Merge-BoardFieldsThreeWay {
    param(
        [hashtable]$Base,
        [hashtable]$Disk,
        [hashtable]$Local
    )
    $merged = @{}
    $conflicts = New-Object System.Collections.Generic.List[string]
    $keys = @($Base.Keys) + @($Disk.Keys) + @($Local.Keys) | Select-Object -Unique
    foreach ($k in $keys) {
        $b = if ($Base.ContainsKey($k))  { [string]$Base[$k] }  else { '' }
        $d = if ($Disk.ContainsKey($k))  { [string]$Disk[$k] }  else { '' }
        $l = if ($Local.ContainsKey($k)) { [string]$Local[$k] } else { '' }
        if ($d -eq $l) {
            $merged[$k] = $l
        } elseif ($l -eq $b) {
            $merged[$k] = $d
        } elseif ($d -eq $b) {
            $merged[$k] = $l
        } else {
            $merged[$k] = $d
            [void]$conflicts.Add($k)
        }
    }
    return [PSCustomObject]@{ Merged = $merged; Conflicts = @($conflicts) }
}

function Save-Human2ParticipantUpdate {
    param(
        [string]$BoardPath,
        [string]$ParticipantId = 'human-2',
        [string]$DisplayName = 'Human 2',
        [string]$Role = 'co-reviewer',
        [string]$Notes = '',
        [bool]$SignedOff = $false,
        [string]$RequestedFlow = '',
        [string]$Color = '',
        [switch]$AlreadyLocked
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board'; FlowBlocked = $false }
    }
    if (-not $AlreadyLocked -and -not (Lock-BoardLease -BoardPath $BoardPath -Seat $DisplayName)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy'; FlowBlocked = $false }
    }
    try {
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $eol = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
        $flowBlocked = $false

        if ($RequestedFlow) {
            $diskFlow = '🟢 GO'
            $flowReadPat = '(?m)^>\s*\*\*Flow Control\*\*:\s*`([^`]+)`(?=\r?$)'
            $flowRepPat  = '(?m)^(>\s*\*\*Flow Control\*\*:\s*`)[^`]+(`)(?=\r?$)'
            if ($raw -match $flowReadPat) { $diskFlow = $Matches[1] }
            $tx = Resolve-FlowControlTransition -DiskFlow $diskFlow -RequestedFlow $RequestedFlow -ActorKind 'human'
            $flowBlocked = $tx.Blocked
            if (-not $tx.Blocked -and $tx.Flow -ne $diskFlow) {
                $raw = ([regex]$flowRepPat).Replace($raw, "`${1}$($tx.Flow)`${2}", 1)
            }
        }

        $signMark = if ($SignedOff) { '[x]' } else { '[ ]' }
        $q = [char]96
        $idEsc = [regex]::Escape($ParticipantId)
        $rowEsc = [regex]::Escape($DisplayName)
        $existingColor = ''
        $existingPart = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.id -eq $ParticipantId -or $_.name -eq $DisplayName }) | Select-Object -First 1
        if ($existingPart -and $existingPart.rawColor) { $existingColor = $existingPart.rawColor }
        $finalColor = if (-not [string]::IsNullOrWhiteSpace($Color)) {
            Resolve-HumanColor -Color $Color -Kind 'human'
        } elseif ($existingColor) {
            Resolve-HumanColor -Color $existingColor -Kind 'human'
        } else {
            ''
        }
        $metaComment = Format-ParticipantMetaComment -Id $ParticipantId -Color $finalColor -Kind 'human'
        $rowLine = "| **$DisplayName** | ${q}$Role${q} | Active | $signMark | $metaComment"
        $oldName = ""
        # Match by stable ParticipantId first so renaming updates the row in place instead of duplicating it.
        # Use (?=\r?$) so CRLF lines match identically to LF lines.
        $idRowPat = "(?m)^\|\s*\*\*([^*]+?)\*\*\s*\|[^\r\n]*<!--[^>]*\bid:$idEsc\b[^>]*-->[^\r\n]*(?=\r?$)"
        $nameRowPat = "(?m)^\|\s*\*\*$rowEsc\*\*\s*\|[^\r\n]*(?=\r?$)"
        if ($raw -match $idRowPat) {
            $oldName = $Matches[1].Trim()
            $raw = ([regex]$idRowPat).Replace($raw, $rowLine, 1)
        } elseif ($raw -match $nameRowPat) {
            $oldName = $DisplayName
            $raw = ([regex]$nameRowPat).Replace($raw, $rowLine, 1)
        } else {
            $raw = ([regex]'(?m)(^\|\s*\*\*[^*]+?\*\*\s*\|\s*`lead`[^\r\n]*)').Replace($raw, "`$1$eol$rowLine", 1)
        }

        if ($oldName -and $oldName -ne $DisplayName) {
            $oldHeadEsc = [regex]::Escape("### $oldName")
            if ($raw -match "(?m)^$oldHeadEsc[ \t]*(?=\r?$)") {
                $raw = ([regex]"(?m)^$oldHeadEsc([ \t]*)(?=\r?$)").Replace($raw, "### $DisplayName`$1", 1)
            }
        }

        if ($Notes -ne '') {
            $heading = "### $DisplayName"
            $headEsc = [regex]::Escape($heading)
            if ($raw -match "(?ms)^$headEsc\s*\r?\n(.*?)(?=\r?\n###\s|\z)") {
                $raw = [regex]::Replace($raw, "(?ms)(^$headEsc\s*\r?\n)(.*?)(?=\r?\n###\s|\z)", {
                    param($m)
                    $m.Groups[1].Value + $Notes.TrimEnd() + $eol
                }, 1)
            } else {
                $trimmed = $raw.TrimEnd("`r", "`n")
                $raw = $trimmed + $eol + $eol + $heading + $eol + $Notes.TrimEnd() + $eol
            }
        }

        Write-TextAtomic -Path $BoardPath -Content $raw
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; FlowBlocked = $flowBlocked }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message; FlowBlocked = $false }
    } finally {
        if (-not $AlreadyLocked) { Unlock-BoardLease -BoardPath $BoardPath }
    }
}

function Get-SelectedHumanCount {
    if (-not $cbHumanCount -or -not $cbHumanCount.SelectedItem) { return 1 }
    $n = 1
    if ([int]::TryParse([string]$cbHumanCount.SelectedItem.Content, [ref]$n)) {
        if ($n -lt 1) { return 1 }
        if ($n -gt 4) { return 4 }
        return $n
    }
    return 1
}

function Set-SelectedHumanCount {
    param([int]$Count)
    if (-not $cbHumanCount) { return }
    $c = [Math]::Max(1, [Math]::Min(4, $Count))
    $prev = $script:SuppressFormDirty
    $script:SuppressFormDirty = $true
    try {
        for ($i = 0; $i -lt $cbHumanCount.Items.Count; $i++) {
            if ([string]$cbHumanCount.Items[$i].Content -eq [string]$c) {
                $cbHumanCount.SelectedIndex = $i
                break
            }
        }
    } finally {
        $script:SuppressFormDirty = $prev
    }
}

function Get-HumanControlSlot {
    param([int]$Slot)
    switch ($Slot) {
        2 { return @{ CheckBox = $chkSignHuman2; Button = $btnHuman2; Id = "human-2"; DefaultName = "Human 2" } }
        3 { return @{ CheckBox = $chkSignHuman3; Button = $btnHuman3; Id = "human-3"; DefaultName = "Human 3" } }
        4 { return @{ CheckBox = $chkSignHuman4; Button = $btnHuman4; Id = "human-4"; DefaultName = "Human 4" } }
        default { return $null }
    }
}

function Update-HumanSlotVisibility {
    param([int]$Count = 0)
    if ($Count -lt 1) { $Count = Get-SelectedHumanCount }
    foreach ($slot in 2..4) {
        $ctl = Get-HumanControlSlot -Slot $slot
        if (-not $ctl) { continue }
        # Buttons follow the selected human count so extra humans can join.
        # Sign-off checkboxes are shown/gated only when that participant actually exists on the board.
        $btnVis = if ($Count -ge $slot) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        if ($ctl.Button) { $ctl.Button.Visibility = $btnVis }
    }
}

function Remove-HumanParticipant {
    param(
        [string]$BoardPath,
        [string]$ParticipantId
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board' }
    }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat "remove-$ParticipantId")) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy' }
    }
    try {
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $idEsc = [regex]::Escape($ParticipantId)
        $removedName = ""
        $idRowPat = "(?m)^\|\s*\*\*([^*]+?)\*\*\s*\|[^\r\n]*<!--[^>]*\bid:$idEsc\b[^>]*-->[^\r\n]*\r?\n?"
        if ($raw -match $idRowPat) {
            $removedName = $Matches[1].Trim()
            $raw = ([regex]$idRowPat).Replace($raw, "", 1)
        } else {
            return [PSCustomObject]@{ Ok = $false; Reason = 'not_found'; RemovedName = '' }
        }
        if ($removedName) {
            $headEsc = [regex]::Escape("### $removedName")
            $raw = ([regex]"(?ms)\r?\n?$headEsc[ \t]*\r?\n.*?(?=\r?\n###\s|\z)").Replace($raw, "", 1)
        }
        Write-TextAtomic -Path $BoardPath -Content $raw
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; RemovedName = $removedName }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Sync-Human2UiFromRaw {
    param([string]$Raw)
    if ($Raw -match '>\s*\*\*Flow Control\*\*:\s*`([^`]+)`') {
        $df = $Matches[1]
        if ($df -match 'STOP|PAUSE') {
            # A confirmation is for one exact observation. Any newer board content
            # (even another STOP with the same label) invalidates an earlier click.
            if ($script:ObservedDiskStopSnapshot -ne $Raw) {
                $script:ExplicitLeadResumeForStop = ""
                $script:ExplicitLeadResumeSnapshot = ""
            }
            $script:ObservedDiskStopFlow = $df
            $script:ObservedDiskStopSnapshot = $Raw
        } else {
            $script:ObservedDiskStopFlow = ""
            $script:ObservedDiskStopSnapshot = ""
            $script:ExplicitLeadResumeForStop = ""
            $script:ExplicitLeadResumeSnapshot = ""
        }
        if ($df -ne $script:LastObservedDiskFlow -and $rbStop -and $rbPause -and $rbGo) {
            $prevSupDf = $script:SuppressFormDirty
            $script:SuppressFormDirty = $true
            try {
                if ($df -match 'STOP') { $rbStop.IsChecked = $true }
                elseif ($df -match 'PAUSE') { $rbPause.IsChecked = $true }
                else { $rbGo.IsChecked = $true }
                $script:LastObservedDiskFlow = $df
            } finally {
                $script:SuppressFormDirty = $prevSupDf
            }
        }
    }
    $leadPart = @(Get-BoardParticipants -Raw $Raw | Where-Object { $_.kind -eq 'lead' }) | Select-Object -First 1
    if ($leadPart) {
        $prevSupLead = $script:SuppressFormDirty
        $script:SuppressFormDirty = $true
        try {
            $leadShortName = ($leadPart.name -replace '\s*\(Lead\)$', '')
            $leadColorHex = Resolve-HumanColor -Color $leadPart.color -Kind 'lead'
            $leadBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($leadColorHex)
            if ($chkSignHuman) {
                $chkSignHuman.Content = $leadShortName
                $chkSignHuman.Foreground = $leadBrush
            }
            if ($btnHuman1) { $btnHuman1.Foreground = $leadBrush }
            if ($lblHumanNotesBadge) {
                $lblHumanNotesBadge.Text = $leadShortName
                $lblHumanNotesBadge.Foreground = $leadBrush
            }
            if ($badgeHumanNotesName) { $badgeHumanNotesName.BorderBrush = $leadBrush }
        } finally {
            $script:SuppressFormDirty = $prevSupLead
        }
    }
    $extraHumans = @(Get-BoardParticipants -Raw $Raw | Where-Object { $_.kind -eq 'human' })
    $maxSlot = Get-SelectedHumanCount
    foreach ($eh in $extraHumans) {
        if ($eh.id -match '^human-(\d+)$') {
            $sn = [int]$Matches[1]
            if ($sn -gt $maxSlot -and $sn -le 4) { $maxSlot = $sn }
        }
    }
    if ($maxSlot -gt (Get-SelectedHumanCount)) {
        Set-SelectedHumanCount -Count $maxSlot
    }
    $prevSup = $script:SuppressFormDirty
    $script:SuppressFormDirty = $true
    try {
        foreach ($slot in 2..4) {
            $ctl = Get-HumanControlSlot -Slot $slot
            if (-not $ctl -or -not $ctl.CheckBox) { continue }
            $hMatch = @($extraHumans | Where-Object { $_.id -eq $ctl.Id }) | Select-Object -First 1
            if ($hMatch) {
                $hColorHex = Resolve-HumanColor -Color $hMatch.color -Kind 'human'
                $hBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($hColorHex)
                $ctl.CheckBox.Visibility = [System.Windows.Visibility]::Visible
                $ctl.CheckBox.Content = $hMatch.name
                $ctl.CheckBox.IsChecked = [bool]$hMatch.signedOff
                $ctl.CheckBox.Foreground = $hBrush
                if ($ctl.Button) {
                    $ctl.Button.Visibility = [System.Windows.Visibility]::Visible
                    $ctl.Button.Content = "👥 $($hMatch.name)"
                    $ctl.Button.Foreground = $hBrush
                }
            } else {
                $defBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CBA6F7")
                $ctl.CheckBox.Visibility = [System.Windows.Visibility]::Collapsed
                $ctl.CheckBox.Content = "H$slot"
                $ctl.CheckBox.IsChecked = $false
                $ctl.CheckBox.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
                if ($ctl.Button) {
                    $ctl.Button.Visibility = [System.Windows.Visibility]::Collapsed
                    $ctl.Button.Content = "👥 H$slot"
                    $ctl.Button.Foreground = $defBrush
                }
            }
        }
    } finally {
        $script:SuppressFormDirty = $prevSup
    }
    if (-not $script:HeadlessTest -and $script:BlackboardPath) {
        $curIdent = Resolve-ActiveClientIdentity -BoardPath $script:BlackboardPath -Raw $Raw
        Apply-ClientIdentityUiState -Identity $curIdent
        Sync-JoinRequestsUi -BoardPath $script:BlackboardPath
        Sync-HumanProposalUi -BoardPath $script:BlackboardPath
        $bKey = Get-LocalIdentityBoardKey -BoardPath $script:BlackboardPath
        if (($curIdent.State -eq 'unset' -or $curIdent.State -eq 'stale') -and $bKey -and -not $script:ClientIdentityPromptedBoards.ContainsKey($bKey)) {
            $script:ClientIdentityPromptedBoards[$bKey] = $true
            $window.Dispatcher.BeginInvoke([Action]{
                Show-ClientIdentityChooser -BoardPath $script:BlackboardPath
            }) | Out-Null
        }
    }
}

function Show-Human2Window {
    param([int]$Slot = 2)
    if ([string]::IsNullOrWhiteSpace($script:BlackboardPath) -or -not (Test-Path -LiteralPath $script:BlackboardPath)) {
        if ($txtStatus) { $txtStatus.Text = "Human ${Slot}: open a blackboard file first." }
        return
    }
    $ctlInfo = Get-HumanControlSlot -Slot $Slot
    $defId = if ($ctlInfo) { $ctlInfo.Id } else { "human-$Slot" }
    $fallbackName = if ($ctlInfo) { $ctlInfo.DefaultName } else { "Human $Slot" }
    $raw = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
    $existing = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.id -eq $defId }) | Select-Object -First 1
    $defName = if ($existing) { $existing.name } else { $fallbackName }
    $defSigned = if ($existing) { [bool]$existing.signedOff } else { $false }
    $defColor = if ($existing -and $existing.color) { Resolve-HumanColor -Color $existing.color -Kind 'human' } else { Resolve-HumanColor -Color '' -Kind 'human' }
    $defNotes = ""
    $headEsc = [regex]::Escape("### $defName")
    if ($raw -match "(?ms)^$headEsc\s*\r?\n(.*?)(?=\r?\n###\s|\z)") {
        $defNotes = $Matches[1].Trim()
    }
    $isOwnHuman = ($script:ActiveClientIdentity -and $script:ActiveClientIdentity.State -eq 'human' -and $script:ActiveClientIdentity.Id -eq $defId)
    $myAccess = if ($isOwnHuman) { Get-HumanAccessLevel -BoardPath $script:BlackboardPath -ParticipantId $defId } else { 'read' }
    $canPropose = ($isOwnHuman -and $myAccess -in @('approval', 'edit'))
    $canDirectEdit = ($isOwnHuman -and $myAccess -eq 'edit')
    $showAccessArea = ($canPropose -or $canDirectEdit)
    $isLeadViewer = Test-ActiveClientIsLead
    $dlg = New-Object System.Windows.Window
    $dlg.Title = "$fallbackName Co-Reviewer"
    $dlg.Width = 460
    $dlg.Height = 430
    $dlg.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
    $dlg.Owner = $window
    $dlg.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
    $dlg.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")

    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Object System.Windows.Thickness(12)
    $lblN = New-Object System.Windows.Controls.TextBlock; $lblN.Text = "Display Name:"; $lblN.Margin = "0,0,0,4"; [void]$sp.Children.Add($lblN)
    $tbName = New-Object System.Windows.Controls.TextBox; $tbName.Text = $defName; $tbName.Margin = "0,0,0,8"; [void]$sp.Children.Add($tbName)
    $lblClr = New-Object System.Windows.Controls.TextBlock; $lblClr.Text = "Text Color (UI badge & heading):"; $lblClr.Margin = "0,0,0,4"; [void]$sp.Children.Add($lblClr)
    $cbColor = New-Object System.Windows.Controls.ComboBox; $cbColor.Margin = "0,0,0,8"
    $selColorIdx = 0
    for ($ci = 0; $ci -lt $script:HumanColorPalette.Count; $ci++) {
        $cEntry = $script:HumanColorPalette[$ci]
        $cItem = New-Object System.Windows.Controls.ComboBoxItem
        $cItem.Content = "$($cEntry.Name) ($($cEntry.Hex))"
        $cItem.Tag = $cEntry.Hex
        $cItem.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($cEntry.Hex)
        $cItem.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
        [void]$cbColor.Items.Add($cItem)
        if ($cEntry.Hex.ToUpperInvariant() -eq $defColor.ToUpperInvariant()) { $selColorIdx = $ci }
    }
    $cbColor.SelectedIndex = $selColorIdx
    [void]$sp.Children.Add($cbColor)
    $cbAccess = $null
    if ($isLeadViewer -and $existing) {
        $lblAccess = New-Object System.Windows.Controls.TextBlock
        $lblAccess.Text = "Human access level (Lead-controlled):"
        $lblAccess.Margin = "0,0,0,4"
        [void]$sp.Children.Add($lblAccess)
        $cbAccess = New-Object System.Windows.Controls.ComboBox
        $cbAccess.Margin = "0,0,0,8"
        $accessChoices = @(
            @('Read only — view, own notes and own sign-off', 'read'),
            @('Approval — propose prompt/steering changes for Lead approval', 'approval'),
            @('Edit — directly edit prompt and steering notes', 'edit')
        )
        $currentAccess = Get-HumanAccessLevel -BoardPath $script:BlackboardPath -ParticipantId $defId
        $accessSelIdx = 0
        for ($ai = 0; $ai -lt $accessChoices.Count; $ai++) {
            $aiItem = New-Object System.Windows.Controls.ComboBoxItem
            $aiItem.Content = [string]$accessChoices[$ai][0]
            $aiItem.Tag = [string]$accessChoices[$ai][1]
            [void]$cbAccess.Items.Add($aiItem)
            if ([string]$accessChoices[$ai][1] -eq $currentAccess) { $accessSelIdx = $ai }
        }
        $cbAccess.SelectedIndex = $accessSelIdx
        [void]$sp.Children.Add($cbAccess)
    } elseif ($isOwnHuman) {
        $lblOwnAccess = New-Object System.Windows.Controls.TextBlock
        $lblOwnAccess.Text = "Access level: $myAccess"
        $lblOwnAccess.FontSize = 10
        $lblOwnAccess.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
        $lblOwnAccess.Margin = "0,0,0,8"
        [void]$sp.Children.Add($lblOwnAccess)
    }
    $notesHdr = New-Object System.Windows.Controls.StackPanel; $notesHdr.Orientation = "Horizontal"; $notesHdr.Margin = "0,0,0,4"
    $lblNotes = New-Object System.Windows.Controls.TextBlock; $lblNotes.Text = "Notes (scoped to ### <Name>):"; $lblNotes.VerticalAlignment = "Center"; [void]$notesHdr.Children.Add($lblNotes)
    $h2Badge = New-Object System.Windows.Controls.Border; $h2Badge.CornerRadius = "4"; $h2Badge.BorderThickness = "1"; $h2Badge.Padding = "5,1"; $h2Badge.Margin = "6,0,0,0"
    $h2Badge.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#313244")
    $h2Badge.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($defColor)
    $h2BadgeTxt = New-Object System.Windows.Controls.TextBlock; $h2BadgeTxt.Text = $defName; $h2BadgeTxt.FontSize = 10; $h2BadgeTxt.FontWeight = "SemiBold"
    $h2BadgeTxt.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($defColor)
    $h2Badge.Child = $h2BadgeTxt
    [void]$notesHdr.Children.Add($h2Badge)
    [void]$sp.Children.Add($notesHdr)
    $tbNotes = New-Object System.Windows.Controls.TextBox; $tbNotes.Text = $defNotes; $tbNotes.AcceptsReturn = $true; $tbNotes.TextWrapping = "Wrap"; $tbNotes.Height = 120; $tbNotes.VerticalScrollBarVisibility = "Auto"; $tbNotes.Margin = "0,0,0,8"; [void]$sp.Children.Add($tbNotes)
    $refreshH2Preview = {
        $pHex = if ($cbColor.SelectedItem -and $cbColor.SelectedItem.Tag) { [string]$cbColor.SelectedItem.Tag } else { $defColor }
        $pBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($pHex)
        $h2Badge.BorderBrush = $pBrush
        $h2BadgeTxt.Foreground = $pBrush
        $h2BadgeTxt.Text = if ($tbName.Text.Trim()) { $tbName.Text.Trim() } else { $fallbackName }
    }
    $cbColor.add_SelectionChanged($refreshH2Preview)
    $tbName.add_TextChanged($refreshH2Preview)
    $cbSign = New-Object System.Windows.Controls.CheckBox; $cbSign.Content = "Sign-off (Complete)"; $cbSign.IsChecked = $defSigned; $cbSign.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1"); $cbSign.Margin = "0,0,0,8"; [void]$sp.Children.Add($cbSign)
    $lblFlow = New-Object System.Windows.Controls.TextBlock; $lblFlow.Text = "Optional Flow Control (non-Lead cannot clear PAUSE/STOP):"; $lblFlow.Margin = "0,0,0,4"; [void]$sp.Children.Add($lblFlow)
    $cbFlow = New-Object System.Windows.Controls.ComboBox; $cbFlow.Margin = "0,0,0,12"
    foreach ($opt in @("(unchanged)", "🟡 PAUSE", "🔴 ALL STOP")) { [void]$cbFlow.Items.Add($opt) }
    $cbFlow.SelectedIndex = 0
    [void]$sp.Children.Add($cbFlow)
    if ($canPropose) {
        $lblPropHeader = New-Object System.Windows.Controls.TextBlock
        $lblPropHeader.Text = "PROPOSE A PROMPT OR STEERING NOTE (Lead approval required)"
        $lblPropHeader.FontWeight = "Bold"
        $lblPropHeader.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
        $lblPropHeader.Margin = "0,6,0,2"
        [void]$sp.Children.Add($lblPropHeader)
        $lblPropHelp = New-Object System.Windows.Controls.TextBlock
        $lblPropHelp.Text = "The Lead reviews this under the Proposals button. Nothing is added to the shared prompt or steering notes until the Lead approves."
        $lblPropHelp.TextWrapping = "Wrap"
        $lblPropHelp.FontSize = 10
        $lblPropHelp.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
        $lblPropHelp.Margin = "0,0,0,4"
        [void]$sp.Children.Add($lblPropHelp)
        $cbPropKind = New-Object System.Windows.Controls.ComboBox
        $cbPropKind.Margin = "0,0,0,4"
        $propPromptItem = New-Object System.Windows.Controls.ComboBoxItem
        $propPromptItem.Content = "Prompt — append to Current Objective & Prompt"
        $propPromptItem.Tag = "prompt"
        [void]$cbPropKind.Items.Add($propPromptItem)
        $propSteerItem = New-Object System.Windows.Controls.ComboBoxItem
        $propSteerItem.Content = "Steering note — append to Human Steering Notes"
        $propSteerItem.Tag = "steering"
        [void]$cbPropKind.Items.Add($propSteerItem)
        $cbPropKind.SelectedIndex = 0
        [void]$sp.Children.Add($cbPropKind)
        $tbProp = New-Object System.Windows.Controls.TextBox
        $tbProp.AcceptsReturn = $true
        $tbProp.TextWrapping = "Wrap"
        $tbProp.Height = 70
        $tbProp.VerticalScrollBarVisibility = "Auto"
        $tbProp.Margin = "0,0,0,4"
        [void]$sp.Children.Add($tbProp)
        $propRow = New-Object System.Windows.Controls.StackPanel
        $propRow.Orientation = "Horizontal"
        $btnSubmitProp = New-Object System.Windows.Controls.Button
        $btnSubmitProp.Content = "Submit for Lead approval"
        $btnSubmitProp.Padding = New-Object System.Windows.Thickness(8,3,8,3)
        $lblPropResult = New-Object System.Windows.Controls.TextBlock
        $lblPropResult.FontSize = 10
        $lblPropResult.VerticalAlignment = "Center"
        $lblPropResult.Margin = "8,0,0,0"
        $lblPropResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
        [void]$propRow.Children.Add($btnSubmitProp)
        [void]$propRow.Children.Add($lblPropResult)
        [void]$sp.Children.Add($propRow)
        $mineProps = @(Get-HumanProposals -BoardPath $script:BlackboardPath | Where-Object { $_.participantId -eq $defId } | Select-Object -Last 4)
        if ($mineProps.Count -gt 0) {
            $mineLines = @()
            foreach ($mp in $mineProps) {
                $shortText = ([string]$mp.text -replace '\s+', ' ').Trim()
                if ($shortText.Length -gt 64) { $shortText = $shortText.Substring(0, 64) + '…' }
                $mineLines += "$($mp.status): $(Get-HumanProposalKindLabel -Kind ([string]$mp.kind)) — $shortText"
            }
            $lblMine = New-Object System.Windows.Controls.TextBlock
            $lblMine.Text = "Your recent proposals:`n" + ($mineLines -join "`n")
            $lblMine.TextWrapping = "Wrap"
            $lblMine.FontSize = 10
            $lblMine.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
            $lblMine.Margin = "0,4,0,8"
            [void]$sp.Children.Add($lblMine)
        }
        $btnSubmitProp.add_Click({
            $kindVal = if ($cbPropKind.SelectedItem -and $cbPropKind.SelectedItem.Tag) { [string]$cbPropKind.SelectedItem.Tag } else { "prompt" }
            $submitRes = Submit-HumanProposal -BoardPath $script:BlackboardPath -Kind $kindVal -Text $tbProp.Text -ParticipantId $defId -ClientId (Get-OrCreateLocalClientId)
            if ($submitRes.Ok) {
                $tbProp.Text = ""
                $lblPropResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
                $lblPropResult.Text = if ($submitRes.Reason -eq 'duplicate') { "That exact proposal is already pending." } else { "Submitted for Lead approval." }
                if ($txtStatus) { $txtStatus.Text = if ($submitRes.Reason -eq 'duplicate') { "That exact proposal is already pending." } else { "Proposal submitted for Lead approval." } }
                Sync-HumanProposalUi -BoardPath $script:BlackboardPath
            } else {
                $lblPropResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
                $lblPropResult.Text = "Could not submit: $($submitRes.Reason)"
            }
        })
    }
    if ($canDirectEdit) {
        $directLead = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'lead' }) | Select-Object -First 1
        $directLeadHeading = if ($directLead -and $directLead.name) { '###\s+' + [regex]::Escape([string]$directLead.name) } else { '###\s+(?:Human(?:\s+\(Lead\))?|[^\r\n]+?\s+\(Lead\)|Lead)' }
        $directPromptBase = Remove-DanglingSeparators (Get-LastMarkdownBody $raw '##\s+Current Objective\s*&\s*Prompt')
        $directSteerBase = Get-LastMarkdownBody $raw $directLeadHeading
        $lblDirectHeader = New-Object System.Windows.Controls.TextBlock
        $lblDirectHeader.Text = "DIRECT EDIT ACCESS — PROMPT AND STEERING NOTES"
        $lblDirectHeader.FontWeight = "Bold"
        $lblDirectHeader.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
        $lblDirectHeader.Margin = "0,8,0,2"
        [void]$sp.Children.Add($lblDirectHeader)
        $lblDirectHelp = New-Object System.Windows.Controls.TextBlock
        $lblDirectHelp.Text = "Your Lead-granted Edit access allows direct edits to these two shared sections. Save is lease-protected and refuses to overwrite a newer disk revision."
        $lblDirectHelp.TextWrapping = "Wrap"
        $lblDirectHelp.FontSize = 10
        $lblDirectHelp.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
        $lblDirectHelp.Margin = "0,0,0,4"
        [void]$sp.Children.Add($lblDirectHelp)
        $lblDirectPrompt = New-Object System.Windows.Controls.TextBlock
        $lblDirectPrompt.Text = "Current Objective & Prompt:"
        $lblDirectPrompt.FontSize = 10
        $lblDirectPrompt.Margin = "0,0,0,2"
        [void]$sp.Children.Add($lblDirectPrompt)
        $tbDirectPrompt = New-Object System.Windows.Controls.TextBox
        $tbDirectPrompt.Text = $directPromptBase
        $tbDirectPrompt.AcceptsReturn = $true
        $tbDirectPrompt.TextWrapping = "Wrap"
        $tbDirectPrompt.Height = 90
        $tbDirectPrompt.VerticalScrollBarVisibility = "Auto"
        $tbDirectPrompt.Margin = "0,0,0,6"
        [void]$sp.Children.Add($tbDirectPrompt)
        $lblDirectSteer = New-Object System.Windows.Controls.TextBlock
        $lblDirectSteer.Text = "Human Steering Notes:"
        $lblDirectSteer.FontSize = 10
        $lblDirectSteer.Margin = "0,0,0,2"
        [void]$sp.Children.Add($lblDirectSteer)
        $tbDirectSteer = New-Object System.Windows.Controls.TextBox
        $tbDirectSteer.Text = $directSteerBase
        $tbDirectSteer.AcceptsReturn = $true
        $tbDirectSteer.TextWrapping = "Wrap"
        $tbDirectSteer.Height = 70
        $tbDirectSteer.VerticalScrollBarVisibility = "Auto"
        $tbDirectSteer.Margin = "0,0,0,4"
        [void]$sp.Children.Add($tbDirectSteer)
        $btnSaveDirect = New-Object System.Windows.Controls.Button
        $btnSaveDirect.Content = "Save direct edits"
        $btnSaveDirect.Padding = New-Object System.Windows.Thickness(8,3,8,3)
        $lblDirectResult = New-Object System.Windows.Controls.TextBlock
        $lblDirectResult.FontSize = 10
        $lblDirectResult.VerticalAlignment = "Center"
        $lblDirectResult.Margin = "8,0,0,0"
        $lblDirectResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
        $directRow = New-Object System.Windows.Controls.StackPanel
        $directRow.Orientation = "Horizontal"
        [void]$directRow.Children.Add($btnSaveDirect)
        [void]$directRow.Children.Add($lblDirectResult)
        [void]$sp.Children.Add($directRow)
        $btnSaveDirect.add_Click({
            $directRes = Save-HumanManagedEdits -BoardPath $script:BlackboardPath -ParticipantId $defId -PromptText $tbDirectPrompt.Text -SteeringText $tbDirectSteer.Text -ExpectedPrompt $directPromptBase -ExpectedSteering $directSteerBase
            if ($directRes.Ok) {
                $directPromptBase = $directRes.PromptBody
                $directSteerBase = $directRes.SteeringBody
                $tbDirectPrompt.Text = $directPromptBase
                $tbDirectSteer.Text = $directSteerBase
                $lblDirectResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
                $lblDirectResult.Text = "Saved directly to the board."
                if ($txtStatus) { $txtStatus.Text = "Saved direct prompt/steering edits (Edit access)." }
                Sync-HumanProposalUi -BoardPath $script:BlackboardPath
            } elseif ($directRes.Reason -eq 'conflict') {
                $lblDirectResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
                $lblDirectResult.Text = "Board changed on disk; reopen this dialog to refresh."
            } elseif ($directRes.Reason -eq 'unchanged') {
                $lblDirectResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
                $lblDirectResult.Text = "No changes to save."
            } else {
                $lblDirectResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
                $lblDirectResult.Text = "Could not save: $($directRes.Reason)"
            }
        })
    }
    $btnRow = New-Object System.Windows.Controls.StackPanel; $btnRow.Orientation = "Horizontal"; $btnRow.HorizontalAlignment = "Right"
    if ($existing) {
        $btnRemoveH = New-Object System.Windows.Controls.Button; $btnRemoveH.Content = "Remove"; $btnRemoveH.Padding = "10,4"; $btnRemoveH.Margin = "0,0,10,0"
        $btnRemoveH.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
        $btnRemoveH.add_Click({
            $confirm = [System.Windows.MessageBox]::Show(
                "Remove $defName ($defId) and their notes section from the board?",
                "Confirm Remove Participant",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $rm = Remove-HumanParticipant -BoardPath $script:BlackboardPath -ParticipantId $defId
            if ($rm.Ok) {
                $newRaw = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
                $script:LastReadBlackboardText = $newRaw
                Sync-Human2UiFromRaw -Raw $newRaw
                if ($txtStatus) { $txtStatus.Text = "Removed $defName ($defId) from board." }
                $dlg.Close()
            } else {
                [System.Windows.MessageBox]::Show("Could not remove ${defName}: $($rm.Reason)", $fallbackName) | Out-Null
            }
        })
        [void]$btnRow.Children.Add($btnRemoveH)
    }
    $btnSaveH2 = New-Object System.Windows.Controls.Button; $btnSaveH2.Content = "Save $fallbackName"; $btnSaveH2.Padding = "12,4"; $btnSaveH2.Margin = "0,0,6,0"
    $btnCancelH2 = New-Object System.Windows.Controls.Button; $btnCancelH2.Content = "Cancel"; $btnCancelH2.Padding = "12,4"
    $btnCancelH2.add_Click({ $dlg.Close() })
    $btnSaveH2.add_Click({
        $nameVal = $tbName.Text.Trim()
        if (-not $nameVal) { $nameVal = $fallbackName }
        $reqFlow = if ($cbFlow.SelectedIndex -gt 0) { [string]$cbFlow.SelectedItem } else { "" }
        $selClr = if ($cbColor.SelectedItem -and $cbColor.SelectedItem.Tag) { [string]$cbColor.SelectedItem.Tag } else { "" }
        $res = Save-Human2ParticipantUpdate -BoardPath $script:BlackboardPath -ParticipantId $defId -DisplayName $nameVal -Role 'co-reviewer' -Notes $tbNotes.Text -SignedOff ([bool]$cbSign.IsChecked) -RequestedFlow $reqFlow -Color $selClr
        if ($res.Ok) {
            if ($cbAccess -and $cbAccess.SelectedItem -and $cbAccess.SelectedItem.Tag) {
                $accessRes = Set-HumanAccessLevel -BoardPath $script:BlackboardPath -ParticipantId $defId -Level ([string]$cbAccess.SelectedItem.Tag)
                if (-not $accessRes.Ok) {
                    [System.Windows.MessageBox]::Show("Could not save the access level for ${fallbackName}: $($accessRes.Reason)", "Access Level") | Out-Null
                    return
                }
            }
            $newRaw = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
            $script:LastReadBlackboardText = $newRaw
            Sync-Human2UiFromRaw -Raw $newRaw
            if ($txtStatus) {
                $txtStatus.Text = if ($res.FlowBlocked) { "Saved $fallbackName ($nameVal); flow resume blocked (Lead only)." } else { "Saved $fallbackName ($nameVal) under lease." }
            }
            $dlg.Close()
        } else {
            [System.Windows.MessageBox]::Show("Could not save ${fallbackName}: $($res.Reason)", $fallbackName) | Out-Null
        }
    })
    [void]$btnRow.Children.Add($btnSaveH2)
    [void]$btnRow.Children.Add($btnCancelH2)
    [void]$sp.Children.Add($btnRow)
    if ($showAccessArea) {
        $dlg.Height = 650
        $propScroll = New-Object System.Windows.Controls.ScrollViewer
        $propScroll.VerticalScrollBarVisibility = "Auto"
        $propScroll.Content = $sp
        $dlg.Content = $propScroll
    } else {
        $dlg.Content = $sp
    }
    [void]$dlg.ShowDialog()
}

if ($cbHumanCount) {
    $initHc = if ($script:ClientConfig -and $script:ClientConfig.PSObject.Properties['humanCount'] -and [int]$script:ClientConfig.humanCount -ge 1) { [int]$script:ClientConfig.humanCount } else { 1 }
    Set-SelectedHumanCount -Count $initHc
    Update-HumanSlotVisibility -Count $initHc
    $cbHumanCount.add_SelectionChanged({
        Update-HumanSlotVisibility
        if (-not $script:SuppressFormDirty) { Save-ClientConfiguration }
    })
}
function Rename-HumanLeadParticipant {
    param(
        [string]$BoardPath,
        [string]$DisplayName,
        [string]$Color = ""
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board' }
    }
    $cleanName = $DisplayName.Trim()
    if (-not $cleanName) { return [PSCustomObject]@{ Ok = $false; Reason = 'empty_name' } }
    if ($cleanName -notmatch '\(Lead\)$') { $cleanName = "$cleanName (Lead)" }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'rename-lead')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy' }
    }
    try {
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $oldName = ""
        $leadPart = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'lead' }) | Select-Object -First 1
        $leadId = if ($leadPart -and $leadPart.id) { $leadPart.id } else { 'human-1' }
        $existingColor = if ($leadPart -and $leadPart.rawColor) { $leadPart.rawColor } else { '' }
        $finalColor = if (-not [string]::IsNullOrWhiteSpace($Color)) {
            Resolve-HumanColor -Color $Color -Kind 'lead'
        } elseif ($existingColor) {
            Resolve-HumanColor -Color $existingColor -Kind 'lead'
        } else {
            ''
        }
        $metaComment = Format-ParticipantMetaComment -Id $leadId -Color $finalColor -Kind 'lead'
        $leadRowPat = '(?m)^\|\s*\*\*([^*]+?)\*\*\s*\|\s*`lead`([^\r\n]*)(?=\r?$)'
        if ($raw -match $leadRowPat) {
            $oldName = $Matches[1].Trim()
            $tail = ($Matches[2] -replace '\s*<!--[^>]*-->\s*', ' ').TrimEnd()
            if (-not $tail.EndsWith('|')) { $tail = "$tail |" }
            $raw = ([regex]$leadRowPat).Replace($raw, "| **$cleanName** | ``lead``$tail $metaComment", 1)
        }
        if ($oldName -and $oldName -ne $cleanName) {
            $oldHeadEsc = [regex]::Escape("### $oldName")
            if ($raw -match "(?m)^$oldHeadEsc[ \t]*(?=\r?$)") {
                $raw = ([regex]"(?m)^$oldHeadEsc([ \t]*)(?=\r?$)").Replace($raw, "### $cleanName`$1", 1)
            }
        }
        Write-TextAtomic -Path $BoardPath -Content $raw
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; Name = $cleanName; Color = $finalColor }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Show-HumanLeadWindow {
    if ([string]::IsNullOrWhiteSpace($script:BlackboardPath) -or -not (Test-Path -LiteralPath $script:BlackboardPath)) {
        if ($txtStatus) { $txtStatus.Text = "Human (Lead): open a blackboard file first." }
        return
    }
    $raw = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
    $lead = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'lead' }) | Select-Object -First 1
    $defName = if ($lead) { $lead.name } else { "Human (Lead)" }
    $defColor = if ($lead -and $lead.color) { Resolve-HumanColor -Color $lead.color -Kind 'lead' } else { Resolve-HumanColor -Color '' -Kind 'lead' }
    $dlg = New-Object System.Windows.Window
    $dlg.Title = "Human (Lead) Options"
    $dlg.Width = 380
    $dlg.Height = 390
    $dlg.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
    $dlg.Owner = $window
    $dlg.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
    $dlg.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Object System.Windows.Thickness(12)
    $lbl = New-Object System.Windows.Controls.TextBlock; $lbl.Text = "Lead Display Name ((Lead) suffix kept automatically):"; $lbl.Margin = "0,0,0,6"; [void]$sp.Children.Add($lbl)
    $tb = New-Object System.Windows.Controls.TextBox; $tb.Text = $defName; $tb.Margin = "0,0,0,8"; [void]$sp.Children.Add($tb)
    $lblClr = New-Object System.Windows.Controls.TextBlock; $lblClr.Text = "Text Color (UI badge & heading):"; $lblClr.Margin = "0,0,0,4"; [void]$sp.Children.Add($lblClr)
    $cbColor = New-Object System.Windows.Controls.ComboBox; $cbColor.Margin = "0,0,0,12"
    $selColorIdx = 0
    for ($ci = 0; $ci -lt $script:HumanColorPalette.Count; $ci++) {
        $cEntry = $script:HumanColorPalette[$ci]
        $cItem = New-Object System.Windows.Controls.ComboBoxItem
        $cItem.Content = "$($cEntry.Name) ($($cEntry.Hex))"
        $cItem.Tag = $cEntry.Hex
        $cItem.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($cEntry.Hex)
        $cItem.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
        [void]$cbColor.Items.Add($cItem)
        if ($cEntry.Hex.ToUpperInvariant() -eq $defColor.ToUpperInvariant()) { $selColorIdx = $ci }
    }
    $cbColor.SelectedIndex = $selColorIdx
    [void]$sp.Children.Add($cbColor)
    $lockState = Read-LeadBoardLock -BoardPath $script:BlackboardPath
    $lblLock = New-Object System.Windows.Controls.TextBlock
    $lblLock.TextWrapping = "Wrap"
    $lblLock.FontSize = 10
    $lblLock.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
    $lblLock.Margin = "0,0,0,6"
    $localLeadKey = if ($lockState.Exists) { Get-LocalLeadKey -BoardPath $script:BlackboardPath } else { "" }
    $hasLocalLeadKey = ($lockState.Valid -and (Test-LeadBoardKey -BoardPath $script:BlackboardPath -Key $localLeadKey))
    if ($lockState.Exists -and $lockState.Valid) {
        $lblLock.Text = if ($hasLocalLeadKey) { "Lead role is locked to a key. This PC holds that Lead key." } else { "Lead role is locked to a key, but this PC does not hold it." }
    } elseif ($lockState.Exists) {
        $lblLock.Text = "Lead lock file is invalid. Lead claiming is blocked until it is repaired."
    } else {
        $lblLock.Text = "Legacy/unlocked board: the Lead role is not bound to a key yet."
    }
    [void]$sp.Children.Add($lblLock)
    if (-not $lockState.Exists) {
        $btnLockAction = New-Object System.Windows.Controls.Button
        $btnLockAction.Content = "Lock Lead role to this PC"
        $btnLockAction.Padding = New-Object System.Windows.Thickness(8,3,8,3)
        $btnLockAction.Margin = "0,0,0,8"
        $btnLockAction.HorizontalAlignment = "Left"
        $btnLockAction.add_Click({
            $lockRes = Enable-LeadBoardLock -BoardPath $script:BlackboardPath
            if ($lockRes.Ok) {
                $lblLock.Text = "Lead role is now locked to this PC's key. Copy the key to unlock Lead from another PC."
                $btnLockAction.IsEnabled = $false
            } else {
                [System.Windows.MessageBox]::Show("Could not lock the Lead role: $($lockRes.Reason)", "Lead Lock") | Out-Null
            }
        })
        [void]$sp.Children.Add($btnLockAction)
    } elseif ($lockState.Valid -and $hasLocalLeadKey) {
        $btnLockAction = New-Object System.Windows.Controls.Button
        $btnLockAction.Content = "Copy Lead key (for another PC)"
        $btnLockAction.Padding = New-Object System.Windows.Thickness(8,3,8,3)
        $btnLockAction.Margin = "0,0,0,8"
        $btnLockAction.HorizontalAlignment = "Left"
        $btnLockAction.add_Click({
            try {
                [System.Windows.Clipboard]::SetText([string]$localLeadKey)
                $lblLock.Text = "Lead key copied to the clipboard. Keep it private."
            } catch {
                $lblLock.Text = "Could not access the clipboard. The key is in this PC's lead-keys.json."
            }
        })
        [void]$sp.Children.Add($btnLockAction)
    }
    $btnRow = New-Object System.Windows.Controls.StackPanel; $btnRow.Orientation = "Horizontal"; $btnRow.HorizontalAlignment = "Right"
    $btnSave = New-Object System.Windows.Controls.Button; $btnSave.Content = "Save"; $btnSave.Padding = "12,4"; $btnSave.Margin = "0,0,6,0"
    $btnCancel = New-Object System.Windows.Controls.Button; $btnCancel.Content = "Cancel"; $btnCancel.Padding = "12,4"
    $btnCancel.add_Click({ $dlg.Close() })
    $btnSave.add_Click({
        $selClr = if ($cbColor.SelectedItem -and $cbColor.SelectedItem.Tag) { [string]$cbColor.SelectedItem.Tag } else { "" }
        $res = Rename-HumanLeadParticipant -BoardPath $script:BlackboardPath -DisplayName $tb.Text -Color $selClr
        if ($res.Ok) {
            $newRaw = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
            $script:LastReadBlackboardText = $newRaw
            Sync-Human2UiFromRaw -Raw $newRaw
            if ($txtStatus) { $txtStatus.Text = "Renamed Human (Lead) to $($res.Name)." }
            $dlg.Close()
        } else {
            [System.Windows.MessageBox]::Show("Could not rename Lead: $($res.Reason)", "Human (Lead)") | Out-Null
        }
    })
    [void]$btnRow.Children.Add($btnSave)
    [void]$btnRow.Children.Add($btnCancel)
    [void]$sp.Children.Add($btnRow)
    $dlg.Content = $sp
    [void]$dlg.ShowDialog()
}

function Get-HumanAccessPath {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return "" }
    $dir = [System.IO.Path]::GetDirectoryName($BoardPath)
    if (-not $dir) { return "" }
    return (Join-Path $dir "human-access.json")
}

function Get-HumanAccessMap {
    param([string]$BoardPath = $script:BlackboardPath)
    $map = @{}
    $path = Get-HumanAccessPath -BoardPath $BoardPath
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $map }
    try {
        $obj = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($obj -and $obj.PSObject.Properties['access'] -and $obj.access) {
            foreach ($prop in $obj.access.PSObject.Properties) {
                $map[[string]$prop.Name] = [string]$prop.Value
            }
        }
    } catch {}
    return $map
}

function Get-HumanAccessLevel {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$ParticipantId
    )
    if ([string]::IsNullOrWhiteSpace($ParticipantId)) { return 'read' }
    $map = Get-HumanAccessMap -BoardPath $BoardPath
    $level = if ($map.ContainsKey($ParticipantId)) { [string]$map[$ParticipantId] } else { 'approval' }
    if ($level -notin @('read', 'approval', 'edit')) { return 'read' }
    return $level
}

function Set-HumanAccessLevel {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$ParticipantId,
        [string]$Level,
        [switch]$AlreadyLocked
    )
    $cleanLevel = ([string]$Level).Trim().ToLowerInvariant()
    if ($cleanLevel -notin @('read', 'approval', 'edit')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'invalid_level' }
    }
    $cleanId = ([string]$ParticipantId -replace '[^a-zA-Z0-9_-]', '')
    if (-not $cleanId -or [string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'invalid_target' }
    }
    if (-not $AlreadyLocked -and -not (Lock-BoardLease -BoardPath $BoardPath -Seat 'human-access')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy' }
    }
    try {
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $target = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'human' -and $_.id -eq $cleanId }) | Select-Object -First 1
        if (-not $target) { return [PSCustomObject]@{ Ok = $false; Reason = 'not_a_human' } }
        $map = Get-HumanAccessMap -BoardPath $BoardPath
        $map[$cleanId] = $cleanLevel
        $payload = [PSCustomObject]@{ access = $map } | ConvertTo-Json -Depth 4
        Write-TextAtomic -Path (Get-HumanAccessPath -BoardPath $BoardPath) -Content $payload
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; Level = $cleanLevel; ParticipantId = $cleanId }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message }
    } finally {
        if (-not $AlreadyLocked) { Unlock-BoardLease -BoardPath $BoardPath }
    }
}

function Get-LeadLockPath {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return "" }
    $dir = [System.IO.Path]::GetDirectoryName($BoardPath)
    if (-not $dir) { return "" }
    return (Join-Path $dir "lead-lock.json")
}

function Read-LeadBoardLock {
    param([string]$BoardPath = $script:BlackboardPath)
    $path = Get-LeadLockPath -BoardPath $BoardPath
    if (-not $path -or -not (Test-Path -LiteralPath $path)) {
        return [PSCustomObject]@{ Exists = $false; Valid = $false; Lock = $null }
    }
    try {
        $obj = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $valid = ($obj -and $obj.PSObject.Properties['version'] -and [string]$obj.version -eq '1' -and
            $obj.PSObject.Properties['boardId'] -and [string]$obj.boardId -and
            $obj.PSObject.Properties['salt'] -and [string]$obj.salt -and
            $obj.PSObject.Properties['verifier'] -and [string]$obj.verifier)
        return [PSCustomObject]@{ Exists = $true; Valid = [bool]$valid; Lock = $obj }
    } catch {
        return [PSCustomObject]@{ Exists = $true; Valid = $false; Lock = $null }
    }
}

function Get-LeadKeyStorePath {
    if ([string]::IsNullOrWhiteSpace($script:UserConfigDir)) { return "" }
    return (Join-Path $script:UserConfigDir "lead-keys.json")
}

function Get-LeadKeyStore {
    $store = @{}
    $path = Get-LeadKeyStorePath
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $store }
    try {
        $obj = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($obj -and $obj.PSObject.Properties['keys'] -and $obj.keys) {
            foreach ($prop in $obj.keys.PSObject.Properties) {
                $store[[string]$prop.Name] = $prop.Value
            }
        }
    } catch {}
    return $store
}

function Save-LeadKeyStore {
    param([hashtable]$Store)
    $path = Get-LeadKeyStorePath
    if (-not $path) { return $false }
    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $payload = [PSCustomObject]@{ keys = $Store } | ConvertTo-Json -Depth 6
    Write-TextAtomic -Path $path -Content $payload
    return $true
}

function Get-LocalLeadKey {
    param([string]$BoardPath = $script:BlackboardPath)
    $lockState = Read-LeadBoardLock -BoardPath $BoardPath
    if (-not $lockState.Valid -or -not $lockState.Lock) { return '' }
    $store = Get-LeadKeyStore
    $boardId = [string]$lockState.Lock.boardId
    if (-not $store.ContainsKey($boardId)) { return '' }
    $entry = $store[$boardId]
    if ($entry -and $entry.PSObject.Properties['key']) { return [string]$entry.key }
    return ''
}

function Set-LocalLeadKey {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$BoardId,
        [string]$Key
    )
    if ([string]::IsNullOrWhiteSpace($BoardId) -or [string]::IsNullOrWhiteSpace($Key)) { return $false }
    $store = Get-LeadKeyStore
    $store[$BoardId] = [PSCustomObject]@{
        key       = $Key
        boardPath = $BoardPath
        savedAt   = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    }
    try { return (Save-LeadKeyStore -Store $store) } catch { return $false }
}

function Get-LeadKeyVerifier {
    param([string]$Salt, [string]$Key)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes([string]$Salt + ':' + [string]$Key))
        return (-join ($bytes | ForEach-Object { $_.ToString('x2') }))
    } finally { $sha.Dispose() }
}

function Test-LeadBoardKey {
    param([string]$BoardPath = $script:BlackboardPath, [string]$Key)
    $lockState = Read-LeadBoardLock -BoardPath $BoardPath
    if (-not $lockState.Exists) { return $true }
    if (-not $lockState.Valid -or -not $lockState.Lock -or [string]::IsNullOrWhiteSpace($Key)) { return $false }
    $expected = ([string]$lockState.Lock.verifier).ToLowerInvariant()
    return ((Get-LeadKeyVerifier -Salt ([string]$lockState.Lock.salt) -Key $Key).ToLowerInvariant() -eq $expected)
}

function Enable-LeadBoardLock {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board'; BoardId = '' }
    }
    if (-not (Test-ActiveClientIsLead)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lead_only'; BoardId = '' }
    }
    $state = Read-LeadBoardLock -BoardPath $BoardPath
    if ($state.Exists) {
        $lockReason = if ($state.Valid) { 'already_locked' } else { 'invalid_lock' }
        return [PSCustomObject]@{ Ok = $false; Reason = $lockReason; BoardId = '' }
    }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'lead-lock')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy'; BoardId = '' }
    }
    try {
        $state = Read-LeadBoardLock -BoardPath $BoardPath
        if ($state.Exists) {
            $lockReason = if ($state.Valid) { 'already_locked' } else { 'invalid_lock' }
            return [PSCustomObject]@{ Ok = $false; Reason = $lockReason; BoardId = '' }
        }
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $lead = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'lead' }) | Select-Object -First 1
        if (-not $lead) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'missing_lead'; BoardId = '' }
        }
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try {
            $keyBytes = New-Object byte[] 32
            $saltBytes = New-Object byte[] 16
            $rng.GetBytes($keyBytes)
            $rng.GetBytes($saltBytes)
        } finally { $rng.Dispose() }
        $boardId = "b-" + [guid]::NewGuid().ToString('N')
        $key = [Convert]::ToBase64String($keyBytes)
        $salt = [Convert]::ToBase64String($saltBytes)
        $verifier = Get-LeadKeyVerifier -Salt $salt -Key $key
        if (-not (Set-LocalLeadKey -BoardPath $BoardPath -BoardId $boardId -Key $key)) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'local_key_save_failed'; BoardId = '' }
        }
        $lock = [PSCustomObject]@{
            version    = 1
            boardId    = $boardId
            salt       = $salt
            verifier   = $verifier
            algorithm  = 'SHA256'
            createdAt  = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            createdBy  = [string]$lead.id
        }
        Write-TextAtomic -Path (Get-LeadLockPath -BoardPath $BoardPath) -Content ($lock | ConvertTo-Json)
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; BoardId = $boardId }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message; BoardId = '' }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

$script:ClientIdentityPromptedBoards = @{}

function Resolve-ActiveClientIdentity {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$Raw = ""
    )
    if ([string]::IsNullOrWhiteSpace($Raw) -and $BoardPath -and (Test-Path -LiteralPath $BoardPath)) {
        try { $Raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8) } catch { $Raw = "" }
    }
    $savedId = Get-LocalHumanIdentity -BoardPath $BoardPath
    if ([string]::IsNullOrWhiteSpace($savedId)) {
        return [PSCustomObject]@{ State = 'unset'; Id = ''; Name = ''; Color = '#F9E2AF'; ActorKind = 'none' }
    }
    $humans = @(Get-BoardParticipants -Raw $Raw | Where-Object { $_.kind -eq 'lead' -or $_.kind -eq 'human' })
    $match = @($humans | Where-Object { $_.id -eq $savedId }) | Select-Object -First 1
    if (-not $match) {
        return [PSCustomObject]@{ State = 'stale'; Id = $savedId; Name = ''; Color = '#F38BA8'; ActorKind = 'none' }
    }
    if ($match.kind -eq 'lead') {
        $lockState = Read-LeadBoardLock -BoardPath $BoardPath
        if ($lockState.Exists) {
            $localKey = Get-LocalLeadKey -BoardPath $BoardPath
            if (-not $lockState.Valid -or -not (Test-LeadBoardKey -BoardPath $BoardPath -Key $localKey)) {
                return [PSCustomObject]@{ State = 'stale'; Id = $savedId; Name = ''; Color = '#F38BA8'; ActorKind = 'none' }
            }
        }
    }
    $actor = if ($match.kind -eq 'lead') { 'lead' } else { 'human' }
    $clr = Resolve-HumanColor -Color $match.color -Kind $match.kind
    return [PSCustomObject]@{ State = $actor; Id = $match.id; Name = $match.name; Color = $clr; ActorKind = $actor }
}

$script:MaxPendingJoinRequests = 8
$script:MaxJoinRequestHistory  = 20
$script:LastSeenPendingJoinRequestIds = @{}
$script:JoinToastFireCount = 0
$script:LastJoinToastMessage = ""
$script:MaxPendingHumanProposals = 8
$script:MaxHumanProposalHistory = 20
$script:MaxHumanProposalTextLength = 8000
$script:LastSeenPendingHumanProposalIds = @{}
$script:HumanProposalToastFireCount = 0
$script:LastHumanProposalToastMessage = ""

function Get-MainWindowInteractiveControlNames {
    $types = @('Button', 'TextBox', 'ComboBox', 'CheckBox', 'RadioButton', 'ToggleButton')
    $names = [System.Collections.Generic.List[string]]::new()
    if ($xaml -and $xaml.DocumentElement) {
        foreach ($node in $xaml.SelectNodes("//*[@Name]")) {
            if ($types -contains $node.LocalName) {
                $n = [string]$node.GetAttribute('Name')
                if ($n -and -not $names.Contains($n)) { [void]$names.Add($n) }
            }
        }
    }
    return @($names | Sort-Object)
}

function Get-ClientIdentityControlPolicy {
    # Single shared source of truth consumed by BOTH Apply-ClientIdentityUiState and headless tests.
    # Buckets:
    #   always_safe_readonly   - zero shared-board writes, zero external dispatches (enabled in all states; viewer write buttons gated separately to Lead)
    #   local_ui_only          - local-only view/layout preferences (enabled in all states; zero shared-board writes, zero git/pull/save side effects)
    #   human_slot_or_escalate - Lead: all; Human (H2-H4): own btnHumanN/chkSignHumanN + rbPause/rbStop; unset/stale: disabled
    #   lead_only              - board writes, roles, dispatches, promotions, reprompts, issues, presets, reset, close, join approval, git update, relaunch, board switching
    return @{
        # always_safe_readonly (7) — viewer write actions inside btnViewText/btnViewCompare are strictly Lead-gated in their handlers
        btnClientIdentity      = 'always_safe_readonly'
        btnReloadBoard         = 'always_safe_readonly'
        btnOpenHistory         = 'always_safe_readonly'
        btnStats               = 'always_safe_readonly'
        btnViewCompare         = 'always_safe_readonly'
        btnViewDiff            = 'always_safe_readonly'
        btnViewText            = 'always_safe_readonly'
        # local_ui_only (6) — strictly local display/audio preferences
        chkAudioCue            = 'local_ui_only'
        chkEnableTooltips      = 'local_ui_only'
        chkShowAlignment       = 'local_ui_only'
        chkShowNotes           = 'local_ui_only'
        chkShowObjective       = 'local_ui_only'
        chkShowResponses       = 'local_ui_only'
        # relaunch_safe (1) — restart the local UI without saving shared state; H2 never gets
        # the Lead's save-on-relaunch path, and Update App remains lead_only.
        btnRelaunch            = 'relaunch_safe'
        # board_navigation (3) — switch to another local/project board or its failover copy.
        # These handlers never save the current shared board for non-Lead identities; a dirty
        # non-Lead form is discarded. Keeping this available even when an identity is unset/stale
        # lets a human open a different board they own without editing the current board.
        btnSwitchBoard         = 'board_navigation'
        btnSwitchBoardSource   = 'board_navigation'
        cbRecentBoards         = 'board_navigation'
        # human_slot_or_escalate (8)
        btnHuman2              = 'human_slot_or_escalate'
        btnHuman3              = 'human_slot_or_escalate'
        btnHuman4              = 'human_slot_or_escalate'
        chkSignHuman2          = 'human_slot_or_escalate'
        chkSignHuman3          = 'human_slot_or_escalate'
        chkSignHuman4          = 'human_slot_or_escalate'
        rbPause                = 'human_slot_or_escalate'
        rbStop                 = 'human_slot_or_escalate'
        # lead_only (50) — includes Update/NewBoard/Adopt (save/pull/registry side effects)
        btnAdoptFolder         = 'lead_only'
        btnApply               = 'lead_only'
        btnCloseProject        = 'lead_only'
        btnCompareNotes        = 'lead_only'
        btnCopyKickoffPrompt   = 'lead_only'
        btnDemoteCode          = 'lead_only'
        btnFetchIssue          = 'lead_only'
        btnHuman1              = 'lead_only'
        btnHumanProposals      = 'lead_only'
        btnJoinRequests        = 'lead_only'
        btnNewBoard            = 'lead_only'
        btnNewIssue            = 'lead_only'
        btnPromoteCode         = 'lead_only'
        btnPromoteNotes        = 'lead_only'
        btnPromoteSeat1        = 'lead_only'
        btnPromoteSeat2        = 'lead_only'
        btnRepromptBoth        = 'lead_only'
        btnRepromptCursor      = 'lead_only'
        btnRepromptGemini      = 'lead_only'
        btnReset               = 'lead_only'
        btnSendKickoffPrompt   = 'lead_only'
        btnSubmitNoteItem      = 'lead_only'
        btnSubmitObjectiveItem = 'lead_only'
        btnUpdateController    = 'lead_only'
        cbAiCount              = 'lead_only'
        cbAutoStepMode         = 'lead_only'
        cbCursorRole           = 'lead_only'
        cbGeminiRole           = 'lead_only'
        cbHumanCount           = 'lead_only'
        cbImplementMode        = 'lead_only'
        cbKickoffTarget        = 'lead_only'
        cbPhase                = 'lead_only'
        cbPresets              = 'lead_only'
        cbSeat1Client          = 'lead_only'
        cbSeat2Client          = 'lead_only'
        cbSeat3Client          = 'lead_only'
        cbSeat3Role            = 'lead_only'
        cbSeat4Client          = 'lead_only'
        cbSeat4Role            = 'lead_only'
        chkAutoSwitchSeat      = 'lead_only'
        chkDryRunKickoff       = 'lead_only'
        chkGateSeat1           = 'lead_only'
        chkGateSeat2           = 'lead_only'
        chkGateSeat3           = 'lead_only'
        chkGateSeat4           = 'lead_only'
        chkNewChatKickoff      = 'lead_only'
        chkSignCursor          = 'lead_only'
        chkSignGemini          = 'lead_only'
        chkSignHuman           = 'lead_only'
        chkSignSeat3           = 'lead_only'
        chkSignSeat4           = 'lead_only'
        rbGo                   = 'lead_only'
        txtAlignment           = 'lead_only'
        txtBugs                = 'lead_only'
        txtHumanNotes          = 'lead_only'
        txtIssueNum            = 'lead_only'
        txtItemCode            = 'lead_only'
        txtNewNoteItem         = 'lead_only'
        txtNewObjectiveItem    = 'lead_only'
        txtPrompt              = 'lead_only'
    }
}

function Apply-ClientIdentityUiState {
    param($Identity)
    if (-not $Identity) { $Identity = [PSCustomObject]@{ State = 'unset'; Id = ''; Name = ''; Color = '#F9E2AF'; ActorKind = 'none' } }
    $script:ActiveClientIdentity = $Identity
    $conv = [System.Windows.Media.BrushConverter]::new()
    if ($btnClientIdentity) {
        switch ($Identity.State) {
            'lead' {
                $short = ($Identity.Name -replace '\s*\(Lead\)$', '')
                $b = $conv.ConvertFromString($Identity.Color)
                $btnClientIdentity.Content = "👑 $short (Lead)"
                $btnClientIdentity.Foreground = $b
                $btnClientIdentity.BorderBrush = $b
            }
            'human' {
                $b = $conv.ConvertFromString($Identity.Color)
                $slotLabel = if ($Identity.Id -match '^human-(\d+)$') { "H$($Matches[1])" } else { $Identity.Id }
                $btnClientIdentity.Content = "👥 $($Identity.Name) ($slotLabel)"
                $btnClientIdentity.Foreground = $b
                $btnClientIdentity.BorderBrush = $b
            }
            'stale' {
                $b = $conv.ConvertFromString('#F38BA8')
                $btnClientIdentity.Content = "⚠ Identity Stale"
                $btnClientIdentity.Foreground = $b
                $btnClientIdentity.BorderBrush = $b
            }
            default {
                $b = $conv.ConvertFromString('#F9E2AF')
                $btnClientIdentity.Content = "👤 Set Identity"
                $btnClientIdentity.Foreground = $b
                $btnClientIdentity.BorderBrush = $b
            }
        }
    }
    $policy = Get-ClientIdentityControlPolicy
    $inventory = Get-MainWindowInteractiveControlNames
    $allowLead = ($Identity.State -eq 'lead')
    $allowEscalate = ($Identity.State -eq 'lead' -or $Identity.State -eq 'human')
    $kickoffTargetTag = "Both"
    if ($cbKickoffTarget -and $cbKickoffTarget.SelectedItem) {
        $candidateTag = [string]$cbKickoffTarget.SelectedItem.Tag
        if ($candidateTag -in @('Both', 'All', 'Seat1', 'Seat2', 'Seat3', 'Seat4')) { $kickoffTargetTag = $candidateTag }
    }
    $codexTargeted = Test-CodexNewChatTargeted -Seat1 (Get-Seat1Client) -Seat2 (Get-Seat2Client) -Seat3 (Get-SeatClientBySlot -Slot 3) -Seat4 (Get-SeatClientBySlot -Slot 4) -AiCount (Get-SelectedAiCount) -Target $kickoffTargetTag
    $relaunchBlocked = Test-RelaunchScriptLocked
    # Default-deny: compute the effective desired state (identity grant AND any feature lock), then assign ONLY when it differs.
    foreach ($name in $inventory) {
        $ctl = if ($window) { $window.FindName($name) } else { $null }
        if (-not $ctl) { continue }
        $desired = $false
        $bucket = if ($policy.ContainsKey($name)) { $policy[$name] } else { 'unknown' }
        switch ($bucket) {
            'always_safe_readonly' { $desired = $true }
            'local_ui_only'        { $desired = $true }
            'lead_only'            { $desired = $allowLead }
            'relaunch_safe'        { $desired = $allowEscalate }
            'board_navigation'     { $desired = $true }
            'human_slot_or_escalate' {
                if ($name -eq 'rbPause' -or $name -eq 'rbStop') {
                    $desired = $allowEscalate
                } elseif ($name -match '^(?:btnHuman|chkSignHuman)([2-4])$') {
                    $slotId = "human-$($Matches[1])"
                    $desired = $allowLead -or ($Identity.State -eq 'human' -and $Identity.Id -eq $slotId)
                }
            }
            default {
                $desired = $false
            }
        }
        if ($name -eq 'chkNewChatKickoff' -and $codexTargeted) { $desired = $false }
        if ($name -eq 'btnRelaunch' -and $relaunchBlocked) { $desired = $false }
        if ([bool]$ctl.IsEnabled -ne [bool]$desired) {
            $ctl.IsEnabled = $desired
        }
    }
    # Sync context-menu Promote items on AI response RichTextBoxes (not in named interactive inventory).
    foreach ($rtb in @($rtbCursorLast, $rtbGeminiLast)) {
        if ($rtb -and $rtb.ContextMenu) {
            foreach ($mi in $rtb.ContextMenu.Items) {
                if ($mi -and ([bool]$mi.IsEnabled -ne [bool]$allowLead)) {
                    $mi.IsEnabled = $allowLead
                }
            }
        }
    }
}

function Get-JoinRequestsPath {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return "" }
    $dir = [System.IO.Path]::GetDirectoryName($BoardPath)
    if (-not $dir) { return "" }
    return (Join-Path $dir "join-requests.json")
}

function Get-JoinRequests {
    param([string]$BoardPath = $script:BlackboardPath)
    $path = Get-JoinRequestsPath -BoardPath $BoardPath
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        $obj = $raw | ConvertFrom-Json
        if ($obj -and $obj.PSObject.Properties['requests']) {
            return @($obj.requests)
        }
        return @()
    } catch {
        return @()
    }
}

function Get-PendingJoinRequests {
    param([string]$BoardPath = $script:BlackboardPath)
    return @(Get-JoinRequests -BoardPath $BoardPath | Where-Object { $_.status -eq 'pending' })
}

function Save-LocalPendingJoinRequest {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$RequestId
    )
    $key = Get-LocalIdentityBoardKey -BoardPath $BoardPath
    if (-not $key) { return }
    $cfg = Get-UserBlackboardConfig
    if (-not $cfg.PSObject.Properties['pendingJoinRequests'] -or -not $cfg.pendingJoinRequests) {
        $cfg | Add-Member -NotePropertyName "pendingJoinRequests" -NotePropertyValue ([PSCustomObject]@{}) -Force
    }
    $cfg.pendingJoinRequests | Add-Member -NotePropertyName $key -NotePropertyValue $RequestId -Force
    Save-UserBlackboardConfig -Config $cfg
}

function Get-LocalPendingJoinRequest {
    param([string]$BoardPath = $script:BlackboardPath)
    $key = Get-LocalIdentityBoardKey -BoardPath $BoardPath
    if (-not $key) { return "" }
    $cfg = Get-UserBlackboardConfig
    if (-not $cfg -or -not $cfg.pendingJoinRequests) { return "" }
    $prop = $cfg.pendingJoinRequests.PSObject.Properties[$key]
    if ($prop -and $prop.Value) { return [string]$prop.Value }
    return ""
}

function Format-SafeJoinName {
    param([string]$RawName)
    if ([string]::IsNullOrWhiteSpace($RawName)) { return "" }
    $s = $RawName -replace '<!--.*?-->', ''
    $s = $s -replace '[\r\n|`*<>#\[\]]', ' '
    $s = ($s -replace '\s+', ' ').Trim()
    if ($s.Length -gt 32) { $s = $s.Substring(0, 32).Trim() }
    return $s
}

function Submit-JoinRequest {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$DisplayName,
        [string]$Color = "",
        [string]$ClientId = ""
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board'; RequestId = ''; SupersededCount = 0 }
    }
    $cleanName = Format-SafeJoinName -RawName $DisplayName
    if (-not $cleanName) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'empty_name'; RequestId = ''; SupersededCount = 0 }
    }
    $cleanClientId = ($ClientId -replace '[^a-zA-Z0-9_-]', '')
    $validColor = Resolve-HumanColor -Color $Color -Kind 'human'
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'join-request')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy'; RequestId = ''; SupersededCount = 0 }
    }
    try {
        $path = Get-JoinRequestsPath -BoardPath $BoardPath
        $reqs = @(Get-JoinRequests -BoardPath $BoardPath)
        $nowStr = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        $supersededCount = 0
        if ($cleanClientId) {
            foreach ($r in $reqs) {
                $rCid = if ($r.PSObject.Properties['clientId']) { [string]$r.clientId } else { '' }
                if ($r.status -eq 'pending' -and $rCid -eq $cleanClientId) {
                    $r.status = 'superseded'
                    $r | Add-Member -NotePropertyName "resolvedAt" -NotePropertyValue $nowStr -Force
                    $supersededCount++
                }
            }
        }
        $pendingCount = @($reqs | Where-Object { $_.status -eq 'pending' }).Count
        if ($pendingCount -ge $script:MaxPendingJoinRequests) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'pending_limit'; RequestId = ''; SupersededCount = $supersededCount }
        }
        $reqId = "jr-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        $entry = [PSCustomObject]@{
            id          = $reqId
            clientId    = $cleanClientId
            name        = $cleanName
            color       = $validColor
            status      = 'pending'
            assignedId  = ''
            requestedAt = $nowStr
        }
        $reqs += $entry
        # Bound history: keep all pending entries plus the most recent N resolved entries.
        $keepPending  = @($reqs | Where-Object { $_.status -eq 'pending' })
        $keepResolved = @($reqs | Where-Object { $_.status -ne 'pending' })
        if ($keepResolved.Count -gt $script:MaxJoinRequestHistory) {
            $keepResolved = @($keepResolved | Select-Object -Last $script:MaxJoinRequestHistory)
        }
        $bounded = @($keepResolved) + @($keepPending)
        $payload = [PSCustomObject]@{ requests = @($bounded) } | ConvertTo-Json -Depth 6
        Write-TextAtomic -Path $path -Content $payload
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; RequestId = $reqId; Name = $cleanName; Color = $validColor; SupersededCount = $supersededCount }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message; RequestId = ''; SupersededCount = 0 }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Approve-JoinRequest {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$RequestId
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board'; AssignedId = '' }
    }
    if ([string]::IsNullOrWhiteSpace($RequestId)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_request_id'; AssignedId = '' }
    }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'join-approve')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy'; AssignedId = '' }
    }
    try {
        $path = Get-JoinRequestsPath -BoardPath $BoardPath
        $reqsFresh = @(Get-JoinRequests -BoardPath $BoardPath)
        $target = @($reqsFresh | Where-Object { $_.id -eq $RequestId }) | Select-Object -First 1
        if (-not $target) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'not_found'; AssignedId = '' }
        }
        if ($target.status -ne 'pending') {
            return [PSCustomObject]@{ Ok = $false; Reason = 'not_pending'; AssignedId = '' }
        }
        $safeName = Format-SafeJoinName -RawName ([string]$target.name)
        if (-not $safeName) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'invalid_name'; AssignedId = '' }
        }
        $validClr = Resolve-HumanColor -Color ([string]$target.color) -Kind 'human'
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $usedIds = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'human' } | ForEach-Object { $_.id })
        $freeSlot = ''
        foreach ($cand in @('human-2', 'human-3', 'human-4')) {
            if ($usedIds -notcontains $cand) { $freeSlot = $cand; break }
        }
        if (-not $freeSlot) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'no_free_slots'; AssignedId = '' }
        }
        $addRes = Save-Human2ParticipantUpdate -BoardPath $BoardPath -ParticipantId $freeSlot -DisplayName $safeName -Role 'co-reviewer' -Notes '' -SignedOff $false -Color $validClr -AlreadyLocked
        if (-not $addRes.Ok) {
            return [PSCustomObject]@{ Ok = $false; Reason = $addRes.Reason; AssignedId = '' }
        }
        [void](Set-HumanAccessLevel -BoardPath $BoardPath -ParticipantId $freeSlot -Level 'read' -AlreadyLocked)
        foreach ($r in $reqsFresh) {
            if ($r.id -eq $RequestId) {
                $r.status = 'approved'
                $r.assignedId = $freeSlot
                $r.name = $safeName
                $r.color = $validClr
            }
        }
        $payload = [PSCustomObject]@{ requests = @($reqsFresh) } | ConvertTo-Json -Depth 6
        Write-TextAtomic -Path $path -Content $payload
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; AssignedId = $freeSlot; Name = $safeName; Color = $validClr }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Deny-JoinRequest {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$RequestId
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board' }
    }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'join-deny')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy' }
    }
    try {
        $path = Get-JoinRequestsPath -BoardPath $BoardPath
        $reqsFresh = @(Get-JoinRequests -BoardPath $BoardPath)
        $found = $false
        foreach ($r in $reqsFresh) {
            if ($r.id -eq $RequestId -and $r.status -eq 'pending') {
                $r.status = 'denied'
                $found = $true
            }
        }
        if (-not $found) { return [PSCustomObject]@{ Ok = $false; Reason = 'not_found' } }
        $payload = [PSCustomObject]@{ requests = @($reqsFresh) } | ConvertTo-Json -Depth 6
        Write-TextAtomic -Path $path -Content $payload
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok' }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Show-JoinRequestToast {
    param(
        [int]$Count,
        [string[]]$Names = @()
    )
    $nameList = ($Names | Where-Object { $_ }) -join ", "
    $msg = if ($Count -eq 1 -and $nameList) {
        "New join request from $nameList. Click Join ($Count) to review."
    } elseif ($nameList) {
        "$Count pending join requests ($nameList). Click Join ($Count) to review."
    } else {
        "$Count pending join requests. Click Join ($Count) to review."
    }
    $script:JoinToastFireCount++
    $script:LastJoinToastMessage = $msg
    if ($txtStatus) { $txtStatus.Text = $msg }
    if ($script:HeadlessTest) { return }
    try {
        [System.Media.SystemSounds]::Asterisk.Play()
    } catch {}
    if ($window -and $window.IsVisible) {
        try {
            $toast = New-Object System.Windows.Window
            $toast.Title = "Join Request"
            $toast.Width = 340
            $toast.Height = 84
            $toast.WindowStyle = [System.Windows.WindowStyle]::ToolWindow
            $toast.Topmost = $true
            $toast.ShowActivated = $false
            $toast.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#313244")
            $toast.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
            $tb = New-Object System.Windows.Controls.TextBlock
            $tb.Text = $msg
            $tb.TextWrapping = "Wrap"
            $tb.Margin = New-Object System.Windows.Thickness(12, 10, 12, 10)
            $toast.Content = $tb
            $toast.Left = $window.Left + [Math]::Max(16, ($window.Width - $toast.Width - 20))
            $toast.Top  = $window.Top + 44
            $tTimer = New-Object System.Windows.Threading.DispatcherTimer
            $tTimer.Interval = [TimeSpan]::FromSeconds(5)
            $tTimer.add_Tick({
                $tTimer.Stop()
                try { $toast.Close() } catch {}
            }.GetNewClosure())
            $toast.Show()
            $tTimer.Start()
        } catch {}
    }
}

function Get-HumanProposalsPath {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return "" }
    $dir = [System.IO.Path]::GetDirectoryName($BoardPath)
    if (-not $dir) { return "" }
    return (Join-Path $dir "human-proposals.json")
}

function Get-HumanProposals {
    param([string]$BoardPath = $script:BlackboardPath)
    $path = Get-HumanProposalsPath -BoardPath $BoardPath
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        $obj = $raw | ConvertFrom-Json
        if ($obj -and $obj.PSObject.Properties['proposals']) { return @($obj.proposals) }
        return @()
    } catch {
        return @()
    }
}

function Get-PendingHumanProposals {
    param([string]$BoardPath = $script:BlackboardPath)
    return @(Get-HumanProposals -BoardPath $BoardPath | Where-Object { $_.status -eq 'pending' })
}

function Get-HumanProposalKindLabel {
    param([string]$Kind)
    if ($Kind -eq 'prompt') { return 'Prompt' }
    if ($Kind -eq 'steering') { return 'Steering note' }
    return 'Unknown'
}

function Normalize-HumanProposalText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return "" }
    $t = $Text -replace "`r`n", "`n" -replace "`r", "`n"
    return $t.Trim()
}

function Save-HumanProposalList {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [object[]]$Proposals = @()
    )
    $path = Get-HumanProposalsPath -BoardPath $BoardPath
    if (-not $path) { return $false }
    $keepPending = @($Proposals | Where-Object { $_.status -eq 'pending' })
    $keepResolved = @($Proposals | Where-Object { $_.status -ne 'pending' })
    if ($keepResolved.Count -gt $script:MaxHumanProposalHistory) {
        $keepResolved = @($keepResolved | Select-Object -Last $script:MaxHumanProposalHistory)
    }
    $bounded = @($keepResolved) + @($keepPending)
    $payload = [PSCustomObject]@{ proposals = @($bounded) } | ConvertTo-Json -Depth 6
    Write-TextAtomic -Path $path -Content $payload
    return $true
}

function Submit-HumanProposal {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$Kind,
        [string]$Text,
        [string]$ParticipantId,
        [string]$ClientId = ""
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board'; ProposalId = ''; Kind = '' }
    }
    $cleanKind = ([string]$Kind).Trim().ToLowerInvariant()
    if ($cleanKind -notin @('prompt', 'steering')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'invalid_kind'; ProposalId = ''; Kind = '' }
    }
    $body = Normalize-HumanProposalText -Text $Text
    if (-not $body) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'empty_text'; ProposalId = ''; Kind = $cleanKind }
    }
    if ($body.Length -gt $script:MaxHumanProposalTextLength) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'too_long'; ProposalId = ''; Kind = $cleanKind }
    }
    $authorId = ([string]$ParticipantId -replace '[^a-zA-Z0-9_-]', '')
    if (-not $authorId) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'invalid_author'; ProposalId = ''; Kind = $cleanKind }
    }
    $cleanClientId = ([string]$ClientId -replace '[^a-zA-Z0-9_-]', '')
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'human-proposal')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy'; ProposalId = ''; Kind = $cleanKind }
    }
    try {
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $author = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'human' -and $_.id -eq $authorId }) | Select-Object -First 1
        if (-not $author) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'invalid_author'; ProposalId = ''; Kind = $cleanKind }
        }
        if ((Get-HumanAccessLevel -BoardPath $BoardPath -ParticipantId $authorId) -eq 'read') {
            return [PSCustomObject]@{ Ok = $false; Reason = 'access_denied'; ProposalId = ''; Kind = $cleanKind }
        }
        $proposals = @(Get-HumanProposals -BoardPath $BoardPath)
        $pending = @($proposals | Where-Object { $_.status -eq 'pending' })
        $duplicate = @($pending | Where-Object {
            $_.participantId -eq $authorId -and $_.kind -eq $cleanKind -and $_.text -eq $body
        }) | Select-Object -First 1
        if ($duplicate) {
            return [PSCustomObject]@{ Ok = $true; Reason = 'duplicate'; ProposalId = [string]$duplicate.id; Kind = $cleanKind }
        }
        if ($pending.Count -ge $script:MaxPendingHumanProposals) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'pending_limit'; ProposalId = ''; Kind = $cleanKind }
        }
        $proposalId = "hp-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        $entry = [PSCustomObject]@{
            id            = $proposalId
            kind          = $cleanKind
            text          = $body
            participantId = $authorId
            authorName    = [string]$author.name
            clientId      = $cleanClientId
            status        = 'pending'
            requestedAt   = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            resolvedAt    = ''
            resolvedBy    = ''
        }
        $proposals += $entry
        [void](Save-HumanProposalList -BoardPath $BoardPath -Proposals $proposals)
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; ProposalId = $proposalId; Kind = $cleanKind }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message; ProposalId = ''; Kind = $cleanKind }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Save-HumanManagedEdits {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$ParticipantId,
        [string]$PromptText,
        [string]$SteeringText,
        [string]$ExpectedPrompt = '',
        [string]$ExpectedSteering = ''
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board'; PromptBody = ''; SteeringBody = '' }
    }
    $authorId = ([string]$ParticipantId -replace '[^a-zA-Z0-9_-]', '')
    if ((Get-HumanAccessLevel -BoardPath $BoardPath -ParticipantId $authorId) -ne 'edit') {
        return [PSCustomObject]@{ Ok = $false; Reason = 'access_denied'; PromptBody = ''; SteeringBody = '' }
    }
    $promptNorm = if ($null -eq $PromptText) { '' } else { ([string]$PromptText -replace "`r`n", "`n" -replace "`r", "`n").Trim() }
    $steerNorm = if ($null -eq $SteeringText) { '' } else { ([string]$SteeringText -replace "`r`n", "`n" -replace "`r", "`n").Trim() }
    if (-not $promptNorm) { return [PSCustomObject]@{ Ok = $false; Reason = 'empty_prompt'; PromptBody = ''; SteeringBody = '' } }
    if (-not $steerNorm) { return [PSCustomObject]@{ Ok = $false; Reason = 'empty_steering'; PromptBody = ''; SteeringBody = '' } }
    if ($promptNorm.Length -gt $script:MaxHumanProposalTextLength -or $steerNorm.Length -gt $script:MaxHumanProposalTextLength) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'too_long'; PromptBody = ''; SteeringBody = '' }
    }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'human-managed-edit')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy'; PromptBody = ''; SteeringBody = '' }
    }
    try {
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $author = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'human' -and $_.id -eq $authorId }) | Select-Object -First 1
        if (-not $author) { return [PSCustomObject]@{ Ok = $false; Reason = 'invalid_author'; PromptBody = ''; SteeringBody = '' } }
        $eol = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
        $promptRx = '(?ms)(^##\s+Current Objective\s*&\s*Prompt\s*\r?\n\s*\r?\n)(.*?)(?=\r?\n---\s*\r?\n|\r?\n##\s|\z)'
        $steerRx = '(?ms)(^###\s+(?:(?:Human)(?:\s+\(Lead\))?|[^\r\n]+?\s+\(Lead\)|Lead)\s*\r?\n)(.*?)(?=\r?\n(?:###|##)\s|\z)'
        $promptMatches = [regex]::Matches($raw, $promptRx)
        $steerMatches = [regex]::Matches($raw, $steerRx)
        if ($promptMatches.Count -eq 0 -or $steerMatches.Count -eq 0) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'section_missing'; PromptBody = ''; SteeringBody = '' }
        }
        $promptGroup = $promptMatches[$promptMatches.Count - 1].Groups[2]
        $steerGroup = $steerMatches[$steerMatches.Count - 1].Groups[2]
        $currentPrompt = ([string]$promptGroup.Value -replace "`r`n", "`n" -replace "`r", "`n").Trim()
        $currentSteer = ([string]$steerGroup.Value -replace "`r`n", "`n" -replace "`r", "`n").Trim()
        $expectedPromptNorm = if ($null -eq $ExpectedPrompt) { '' } else { ([string]$ExpectedPrompt -replace "`r`n", "`n" -replace "`r", "`n").Trim() }
        $expectedSteerNorm = if ($null -eq $ExpectedSteering) { '' } else { ([string]$ExpectedSteering -replace "`r`n", "`n" -replace "`r", "`n").Trim() }
        if ($currentPrompt -ne $expectedPromptNorm -or $currentSteer -ne $expectedSteerNorm) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'conflict'; PromptBody = ''; SteeringBody = '' }
        }
        if ($currentPrompt -eq $promptNorm -and $currentSteer -eq $steerNorm) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'unchanged'; PromptBody = $currentPrompt; SteeringBody = $currentSteer }
        }
        $newPrompt = ($promptNorm -replace "`n", $eol)
        $newSteer = ($steerNorm -replace "`n", $eol)
        $updates = @(
            [PSCustomObject]@{ Group = $promptGroup; Text = $newPrompt + $eol },
            [PSCustomObject]@{ Group = $steerGroup; Text = $newSteer + $eol }
        ) | Sort-Object { $_.Group.Index } -Descending
        foreach ($update in $updates) {
            $g = $update.Group
            $raw = $raw.Substring(0, $g.Index) + $update.Text + $raw.Substring($g.Index + $g.Length)
        }
        Write-TextAtomic -Path $BoardPath -Content $raw
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; PromptBody = $promptNorm; SteeringBody = $steerNorm }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message; PromptBody = ''; SteeringBody = '' }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Approve-HumanProposal {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$RequestId
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board'; ProposalId = ''; Kind = '' }
    }
    if ([string]::IsNullOrWhiteSpace($RequestId)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_request_id'; ProposalId = ''; Kind = '' }
    }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'human-proposal-approve')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy'; ProposalId = ''; Kind = '' }
    }
    try {
        $proposals = @(Get-HumanProposals -BoardPath $BoardPath)
        $target = @($proposals | Where-Object { $_.id -eq $RequestId }) | Select-Object -First 1
        if (-not $target) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'not_found'; ProposalId = ''; Kind = '' }
        }
        $cleanKind = [string]$target.kind
        if ($target.status -ne 'pending') {
            return [PSCustomObject]@{ Ok = $false; Reason = 'not_pending'; ProposalId = [string]$target.id; Kind = $cleanKind }
        }
        if ($cleanKind -notin @('prompt', 'steering')) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'invalid_kind'; ProposalId = [string]$target.id; Kind = $cleanKind }
        }
        $body = Normalize-HumanProposalText -Text ([string]$target.text)
        if (-not $body) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'empty_text'; ProposalId = [string]$target.id; Kind = $cleanKind }
        }
        $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $authorExists = @(Get-BoardParticipants -Raw $raw | Where-Object {
            $_.kind -eq 'human' -and $_.id -eq [string]$target.participantId
        }).Count -gt 0
        if (-not $authorExists) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'author_missing'; ProposalId = [string]$target.id; Kind = $cleanKind }
        }
        $eol = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
        $formatted = ([string]$body -replace "`r`n", "`n" -replace "`n", $eol)
        if ($cleanKind -eq 'prompt') {
            $rx = '(?ms)(^##\s+Current Objective\s*&\s*Prompt\s*\r?\n\s*\r?\n)(.*?)(?=\r?\n---\s*\r?\n|\r?\n##\s|\z)'
        } else {
            $rx = '(?ms)(^###\s+(?:(?:Human)(?:\s+\(Lead\))?|[^\r\n]+?\s+\(Lead\)|Lead)\s*\r?\n)(.*?)(?=\r?\n(?:###|##)\s|\z)'
        }
        $matches = [regex]::Matches($raw, $rx)
        if ($matches.Count -eq 0) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'section_missing'; ProposalId = [string]$target.id; Kind = $cleanKind }
        }
        $match = $matches[$matches.Count - 1]
        $bodyGroup = $match.Groups[2]
        $existingBody = $bodyGroup.Value.Trim()
        $joined = Join-TextWithSeparator -existing $existingBody -addition $body
        $newBody = ([string]$joined -replace "`r`n", "`n" -replace "`n", $eol)
        $updatedRaw = $raw.Substring(0, $bodyGroup.Index) + $newBody + $eol + $raw.Substring($bodyGroup.Index + $bodyGroup.Length)
        if ($updatedRaw -eq $raw) {
            return [PSCustomObject]@{ Ok = $false; Reason = 'unchanged'; ProposalId = [string]$target.id; Kind = $cleanKind }
        }
        Write-TextAtomic -Path $BoardPath -Content $updatedRaw
        $resolvedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        foreach ($proposal in $proposals) {
            if ($proposal.id -eq $RequestId) {
                $proposal.status = 'approved'
                $proposal.resolvedAt = $resolvedAt
                $proposal.resolvedBy = 'lead'
            }
        }
        [void](Save-HumanProposalList -BoardPath $BoardPath -Proposals $proposals)
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok'; ProposalId = [string]$target.id; Kind = $cleanKind }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message; ProposalId = ''; Kind = '' }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Deny-HumanProposal {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$RequestId
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'missing_board' }
    }
    if (-not (Lock-BoardLease -BoardPath $BoardPath -Seat 'human-proposal-deny')) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'lease_busy' }
    }
    try {
        $proposals = @(Get-HumanProposals -BoardPath $BoardPath)
        $found = $false
        $resolvedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        foreach ($proposal in $proposals) {
            if ($proposal.id -eq $RequestId -and $proposal.status -eq 'pending') {
                $proposal.status = 'denied'
                $proposal.resolvedAt = $resolvedAt
                $proposal.resolvedBy = 'lead'
                $found = $true
            }
        }
        if (-not $found) { return [PSCustomObject]@{ Ok = $false; Reason = 'not_found' } }
        [void](Save-HumanProposalList -BoardPath $BoardPath -Proposals $proposals)
        return [PSCustomObject]@{ Ok = $true; Reason = 'ok' }
    } catch {
        return [PSCustomObject]@{ Ok = $false; Reason = $_.Exception.Message }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Show-HumanProposalToast {
    param(
        [int]$Count,
        [string[]]$Names = @()
    )
    $nameList = ($Names | Where-Object { $_ }) -join ", "
    $msg = if ($Count -eq 1 -and $nameList) {
        "New human proposal from $nameList. Click Proposals ($Count) to review."
    } elseif ($nameList) {
        "$Count pending human proposals ($nameList). Click Proposals ($Count) to review."
    } else {
        "$Count pending human proposals. Click Proposals ($Count) to review."
    }
    $script:HumanProposalToastFireCount++
    $script:LastHumanProposalToastMessage = $msg
    if ($txtStatus) { $txtStatus.Text = $msg }
    if ($script:HeadlessTest) { return }
    try {
        [System.Media.SystemSounds]::Asterisk.Play()
    } catch {}
    if ($window -and $window.IsVisible) {
        try {
            $toast = New-Object System.Windows.Window
            $toast.Title = "Human Proposal"
            $toast.Width = 360
            $toast.Height = 88
            $toast.WindowStyle = [System.Windows.WindowStyle]::ToolWindow
            $toast.Topmost = $true
            $toast.ShowActivated = $false
            $toast.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#313244")
            $toast.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
            $tb = New-Object System.Windows.Controls.TextBlock
            $tb.Text = $msg
            $tb.TextWrapping = "Wrap"
            $tb.Margin = New-Object System.Windows.Thickness(12, 10, 12, 10)
            $toast.Content = $tb
            $toast.Left = $window.Left + [Math]::Max(16, ($window.Width - $toast.Width - 20))
            $toast.Top  = $window.Top + 44
            $tTimer = New-Object System.Windows.Threading.DispatcherTimer
            $tTimer.Interval = [TimeSpan]::FromSeconds(5)
            $tTimer.add_Tick({
                $tTimer.Stop()
                try { $toast.Close() } catch {}
            }.GetNewClosure())
            $toast.Show()
            $tTimer.Start()
        } catch {}
    }
}

function Sync-HumanProposalUi {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) { return }
    $pending = @(Get-PendingHumanProposals -BoardPath $BoardPath)
    $isLeadNow = ($script:ActiveClientIdentity -and $script:ActiveClientIdentity.State -eq 'lead')
    $boardKey = Get-LocalIdentityBoardKey -BoardPath $BoardPath
    if ($btnHumanProposals) {
        if ($pending.Count -gt 0 -and $isLeadNow) {
            $btnHumanProposals.Content = "📝 Proposals ($($pending.Count))"
            $btnHumanProposals.Visibility = [System.Windows.Visibility]::Visible
            $btnHumanProposals.IsEnabled = $true
            $prevIds = if ($boardKey -and $script:LastSeenPendingHumanProposalIds.ContainsKey($boardKey)) {
                @($script:LastSeenPendingHumanProposalIds[$boardKey])
            } else {
                @()
            }
            $curIds = @($pending | ForEach-Object { [string]$_.id })
            $newOnes = @($pending | Where-Object { $prevIds -notcontains [string]$_.id })
            if ($newOnes.Count -gt 0) {
                $newNames = @($newOnes | ForEach-Object { [string]$_.authorName })
                Show-HumanProposalToast -Count $pending.Count -Names $newNames
            }
            if ($boardKey) { $script:LastSeenPendingHumanProposalIds[$boardKey] = $curIds }
        } else {
            $btnHumanProposals.Visibility = [System.Windows.Visibility]::Collapsed
            if ($boardKey) { $script:LastSeenPendingHumanProposalIds[$boardKey] = @() }
        }
    }
}

function Poll-HumanProposalUi {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return }
    try { Sync-HumanProposalUi -BoardPath $BoardPath } catch {}
}

function Sync-JoinRequestsUi {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) { return }
    # Auto-promote this client's local identity if its own pending join request was approved.
    $pendingId = Get-LocalPendingJoinRequest -BoardPath $BoardPath
    if ($pendingId) {
        $myReq = @(Get-JoinRequests -BoardPath $BoardPath | Where-Object { $_.id -eq $pendingId }) | Select-Object -First 1
        if ($myReq -and $myReq.status -eq 'approved' -and $myReq.assignedId) {
            [void](Save-LocalHumanIdentity -BoardPath $BoardPath -ParticipantId ([string]$myReq.assignedId))
            Save-LocalPendingJoinRequest -BoardPath $BoardPath -RequestId ""
            $freshRaw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
            $newId = Resolve-ActiveClientIdentity -BoardPath $BoardPath -Raw $freshRaw
            Apply-ClientIdentityUiState -Identity $newId
            if ($txtStatus) { $txtStatus.Text = "Join request approved! Using this client as $($newId.Name) ($($newId.Id))." }
        } elseif ($myReq -and $myReq.status -eq 'denied') {
            Save-LocalPendingJoinRequest -BoardPath $BoardPath -RequestId ""
            if ($txtStatus) { $txtStatus.Text = "Join request for $($myReq.name) was denied by Lead." }
        }
    }
    if ($btnJoinRequests) {
        $pending = @(Get-PendingJoinRequests -BoardPath $BoardPath)
        $isLeadNow = ($script:ActiveClientIdentity -and $script:ActiveClientIdentity.State -eq 'lead')
        $boardKey = Get-LocalIdentityBoardKey -BoardPath $BoardPath
        if ($pending.Count -gt 0 -and $isLeadNow) {
            $btnJoinRequests.Content = "📨 Join ($($pending.Count))"
            $btnJoinRequests.Visibility = [System.Windows.Visibility]::Visible
            $btnJoinRequests.IsEnabled = $true
            $prevIds = if ($boardKey -and $script:LastSeenPendingJoinRequestIds.ContainsKey($boardKey)) {
                @($script:LastSeenPendingJoinRequestIds[$boardKey])
            } else { @() }
            $curIds = @($pending | ForEach-Object { [string]$_.id })
            $newOnes = @($pending | Where-Object { $prevIds -notcontains [string]$_.id })
            if ($newOnes.Count -gt 0) {
                $newNames = @($newOnes | ForEach-Object { [string]$_.name })
                Show-JoinRequestToast -Count $pending.Count -Names $newNames
            }
            if ($boardKey) { $script:LastSeenPendingJoinRequestIds[$boardKey] = $curIds }
        } else {
            $btnJoinRequests.Visibility = [System.Windows.Visibility]::Collapsed
            if ($boardKey) { $script:LastSeenPendingJoinRequestIds[$boardKey] = @() }
        }
    }
}

function Poll-JoinRequestsUi {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath)) { return }
    try { Sync-JoinRequestsUi -BoardPath $BoardPath } catch {}
}

function Show-JoinRequestsWindow {
    param([string]$BoardPath = $script:BlackboardPath)
    $pending = @(Get-PendingJoinRequests -BoardPath $BoardPath)
    if ($pending.Count -eq 0) {
        if ($txtStatus) { $txtStatus.Text = "No pending join requests." }
        return
    }
    $dlg = New-Object System.Windows.Window
    $dlg.Title = "Pending Human Join Requests"
    $dlg.Width = 440
    $dlg.Height = 300
    $dlg.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
    $dlg.Owner = $window
    $dlg.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
    $dlg.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")

    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Object System.Windows.Thickness(12)
    foreach ($req in $pending) {
        $row = New-Object System.Windows.Controls.DockPanel
        $row.Margin = "0,0,0,8"
        $reqId = [string]$req.id
        $btnDeny = New-Object System.Windows.Controls.Button; $btnDeny.Content = "Deny"; $btnDeny.Padding = "8,3"; $btnDeny.Margin = "4,0,0,0"
        $btnApp  = New-Object System.Windows.Controls.Button; $btnApp.Content = "Approve"; $btnApp.Padding = "8,3"; $btnApp.Margin = "4,0,0,0"
        $btnApp.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
        $btnDeny.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
        [System.Windows.Controls.DockPanel]::SetDock($btnDeny, [System.Windows.Controls.Dock]::Right)
        [System.Windows.Controls.DockPanel]::SetDock($btnApp,  [System.Windows.Controls.Dock]::Right)
        $btnApp.add_Click({
            $res = Approve-JoinRequest -BoardPath $BoardPath -RequestId $reqId
            if ($res.Ok) {
                $newRaw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
                $script:LastReadBlackboardText = $newRaw
                Sync-Human2UiFromRaw -Raw $newRaw
                Sync-JoinRequestsUi -BoardPath $BoardPath
                if ($txtStatus) { $txtStatus.Text = "Approved $($res.Name) as $($res.AssignedId)." }
                $dlg.Close()
            } else {
                [System.Windows.MessageBox]::Show("Approve failed: $($res.Reason)", "Join Request") | Out-Null
            }
        }.GetNewClosure())
        $btnDeny.add_Click({
            $res = Deny-JoinRequest -BoardPath $BoardPath -RequestId $reqId
            if ($res.Ok) {
                Sync-JoinRequestsUi -BoardPath $BoardPath
                if ($txtStatus) { $txtStatus.Text = "Denied join request $reqId." }
                $dlg.Close()
            } else {
                [System.Windows.MessageBox]::Show("Deny failed: $($res.Reason)", "Join Request") | Out-Null
            }
        }.GetNewClosure())
        $lbl = New-Object System.Windows.Controls.TextBlock
        $lbl.Text = "$($req.name) ($($req.requestedAt))"
        $lbl.VerticalAlignment = "Center"
        $lbl.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString((Resolve-HumanColor -Color ([string]$req.color) -Kind 'human'))
        [void]$row.Children.Add($btnDeny)
        [void]$row.Children.Add($btnApp)
        [void]$row.Children.Add($lbl)
        [void]$sp.Children.Add($row)
    }
    $dlg.Content = $sp
    [void]$dlg.ShowDialog()
}

if ($btnJoinRequests) {
    $btnJoinRequests.add_Click({ Show-JoinRequestsWindow })
}

function Show-HumanProposalsWindow {
    param([string]$BoardPath = $script:BlackboardPath)
    if (-not (Test-ActiveClientIsLead)) {
        if ($txtStatus) { $txtStatus.Text = "Only the Human Lead can review human proposals." }
        return
    }
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        if ($txtStatus) { $txtStatus.Text = "Human proposals: open a blackboard file first." }
        return
    }
    $pending = @(Get-PendingHumanProposals -BoardPath $BoardPath)
    if ($pending.Count -eq 0) {
        if ($txtStatus) { $txtStatus.Text = "No pending human proposals." }
        return
    }
    $dlg = New-Object System.Windows.Window
    $dlg.Title = "Human Proposals — Lead Approval"
    $dlg.Width = 640
    $dlg.Height = 520
    $dlg.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
    $dlg.Owner = $window
    $dlg.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
    $dlg.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")

    $scroll = New-Object System.Windows.Controls.ScrollViewer
    $scroll.VerticalScrollBarVisibility = "Auto"
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Object System.Windows.Thickness(12)
    foreach ($req in $pending) {
        $RequestId = [string]$req.id
        $kindLabel = Get-HumanProposalKindLabel -Kind ([string]$req.kind)
        $border = New-Object System.Windows.Controls.Border
        $border.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#181825")
        $border.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#45475A")
        $border.BorderThickness = New-Object System.Windows.Thickness(1)
        $border.CornerRadius = [System.Windows.CornerRadius]::new(4)
        $border.Padding = New-Object System.Windows.Thickness(8)
        $border.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
        $card = New-Object System.Windows.Controls.StackPanel

        $head = New-Object System.Windows.Controls.TextBlock
        $head.Text = "$([string]$req.authorName)  ·  $kindLabel  ·  $([string]$req.requestedAt)"
        $head.FontWeight = [System.Windows.FontWeights]::SemiBold
        $head.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
        $head.Margin = "0,0,0,4"
        [void]$card.Children.Add($head)

        $targetLine = if ([string]$req.kind -eq 'prompt') { "Approve appends to Current Objective & Prompt." } else { "Approve appends to Human Steering Notes." }
        $lblTarget = New-Object System.Windows.Controls.TextBlock
        $lblTarget.Text = $targetLine
        $lblTarget.FontSize = 10
        $lblTarget.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
        $lblTarget.Margin = "0,0,0,4"
        [void]$card.Children.Add($lblTarget)

        $tb = New-Object System.Windows.Controls.TextBox
        $tb.Text = [string]$req.text
        $tb.IsReadOnly = $true
        $tb.AcceptsReturn = $true
        $tb.TextWrapping = "Wrap"
        $tb.VerticalScrollBarVisibility = "Auto"
        $tb.Height = 90
        $tb.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
        $tb.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
        $tb.Margin = "0,0,0,6"
        [void]$card.Children.Add($tb)

        $row = New-Object System.Windows.Controls.StackPanel
        $row.Orientation = "Horizontal"
        $btnApp = New-Object System.Windows.Controls.Button
        $btnApp.Content = "Approve & add to board"
        $btnApp.Padding = New-Object System.Windows.Thickness(8, 3, 8, 3)
        $btnApp.Margin = "0,0,6,0"
        $btnApp.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
        $btnDeny = New-Object System.Windows.Controls.Button
        $btnDeny.Content = "Deny"
        $btnDeny.Padding = New-Object System.Windows.Thickness(8, 3, 8, 3)
        $btnDeny.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
        $lblResult = New-Object System.Windows.Controls.TextBlock
        $lblResult.Text = ""
        $lblResult.FontSize = 10
        $lblResult.VerticalAlignment = "Center"
        $lblResult.Margin = "8,0,0,0"
        $lblResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
        [void]$row.Children.Add($btnApp)
        [void]$row.Children.Add($btnDeny)
        [void]$row.Children.Add($lblResult)

        $btnApp.add_Click({
            if (-not (Test-ActiveClientIsLead)) { return }
            $res = Approve-HumanProposal -BoardPath $BoardPath -RequestId $RequestId
            if ($res.Ok) {
                $btnApp.IsEnabled = $false
                $btnDeny.IsEnabled = $false
                $lblResult.Text = "Approved and appended to the board."
                if ($txtStatus) { $txtStatus.Text = "Approved human proposal and appended it to the board." }
                Sync-HumanProposalUi -BoardPath $BoardPath
            } else {
                $lblResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
                $lblResult.Text = "Could not approve: $($res.Reason)"
            }
        }.GetNewClosure())
        $btnDeny.add_Click({
            if (-not (Test-ActiveClientIsLead)) { return }
            $res = Deny-HumanProposal -BoardPath $BoardPath -RequestId $RequestId
            if ($res.Ok) {
                $btnApp.IsEnabled = $false
                $btnDeny.IsEnabled = $false
                $lblResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
                $lblResult.Text = "Denied. The board was not changed."
                if ($txtStatus) { $txtStatus.Text = "Denied human proposal; the board was not changed." }
                Sync-HumanProposalUi -BoardPath $BoardPath
            } else {
                $lblResult.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F38BA8")
                $lblResult.Text = "Could not deny: $($res.Reason)"
            }
        }.GetNewClosure())
        [void]$card.Children.Add($row)
        $border.Child = $card
        [void]$sp.Children.Add($border)
    }
    $btnClose = New-Object System.Windows.Controls.Button
    $btnClose.Content = "Close"
    $btnClose.Padding = New-Object System.Windows.Thickness(12, 4, 12, 4)
    $btnClose.HorizontalAlignment = "Right"
    $btnClose.Margin = "0,4,0,0"
    $btnClose.add_Click({ $dlg.Close() }.GetNewClosure())
    [void]$sp.Children.Add($btnClose)
    $scroll.Content = $sp
    $dlg.Content = $scroll
    [void]$dlg.ShowDialog()
    Sync-HumanProposalUi -BoardPath $BoardPath
}

if ($btnHumanProposals) {
    $btnHumanProposals.add_Click({ Show-HumanProposalsWindow })
}

function Show-ClientIdentityChooser {
    param([string]$BoardPath = $script:BlackboardPath)
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        if ($txtStatus) { $txtStatus.Text = "Set Identity: open a blackboard file first." }
        return
    }
    $raw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
    $humans = @(Get-BoardParticipants -Raw $raw | Where-Object { $_.kind -eq 'lead' -or $_.kind -eq 'human' })
    if ($humans.Count -eq 0) { return }
    $curId = Get-LocalHumanIdentity -BoardPath $BoardPath
    $lockState = Read-LeadBoardLock -BoardPath $BoardPath

    $dlg = New-Object System.Windows.Window
    $dlg.Title = "This Client's Human Identity (Local Only)"
    $dlg.Width = 420
    $dlg.Height = 395
    $dlg.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
    $dlg.Owner = $window
    $dlg.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
    $dlg.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")

    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Object System.Windows.Thickness(12)
    $lbl = New-Object System.Windows.Controls.TextBlock
    $lbl.Text = "Choose who is using THIS PC for this board (saved locally in `$HOME\.blackboard\config.json, not shared .ai/clients.json):"
    $lbl.TextWrapping = "Wrap"
    $lbl.Margin = "0,0,0,8"
    [void]$sp.Children.Add($lbl)

    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.Margin = "0,0,0,8"
    $selIdx = 0
    for ($i = 0; $i -lt $humans.Count; $i++) {
        $p = $humans[$i]
        $it = New-Object System.Windows.Controls.ComboBoxItem
        $tagTxt = if ($p.kind -eq 'lead') { "Lead" } elseif ($p.id -match '^human-(\d+)$') { "H$($Matches[1])" } else { $p.id }
        $it.Content = "$($p.name) [$tagTxt]"
        $it.Tag = $p.id
        $pClr = Resolve-HumanColor -Color $p.color -Kind $p.kind
        $it.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($pClr)
        $it.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
        [void]$cb.Items.Add($it)
        if ($p.id -eq $curId) { $selIdx = $i }
    }
    $cb.SelectedIndex = $selIdx
    [void]$sp.Children.Add($cb)

    $note = New-Object System.Windows.Controls.TextBlock
    $note.Text = "Convenience guard against accidental Lead edits — not authentication/access control."
    if ($lockState.Exists -and $lockState.Valid) {
        $note.Text += " Lead is locked to the board creator's key; choosing Lead requires that key or a copy of it."
    } elseif ($lockState.Exists) {
        $note.Text += " The Lead lock file is invalid; Lead claiming is blocked until it is repaired."
    }
    $note.FontSize = 10
    $note.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
    $note.TextWrapping = "Wrap"
    $note.Margin = "0,0,0,12"
    [void]$sp.Children.Add($note)

    $btnRow = New-Object System.Windows.Controls.StackPanel
    $btnRow.Orientation = "Horizontal"
    $btnRow.HorizontalAlignment = "Right"
    $btnSave = New-Object System.Windows.Controls.Button; $btnSave.Content = "Use This Identity"; $btnSave.Padding = "12,4"; $btnSave.Margin = "0,0,6,0"
    $btnCancel = New-Object System.Windows.Controls.Button; $btnCancel.Content = "Cancel"; $btnCancel.Padding = "12,4"
    $btnCancel.add_Click({ $dlg.Close() })
    $btnSave.add_Click({
        if ($cb.SelectedItem -and $cb.SelectedItem.Tag) {
            $chosenId = [string]$cb.SelectedItem.Tag
            $chosenPart = @($humans | Where-Object { $_.id -eq $chosenId }) | Select-Object -First 1
            if ($chosenPart -and $chosenPart.kind -eq 'lead' -and $lockState.Exists) {
                if (-not $lockState.Valid) {
                    [System.Windows.MessageBox]::Show("The Lead lock file is invalid. Lead claiming is blocked.", "Lead Lock") | Out-Null
                    return
                }
                $existingKey = Get-LocalLeadKey -BoardPath $BoardPath
                if (-not (Test-LeadBoardKey -BoardPath $BoardPath -Key $existingKey)) {
                    $enteredKey = [Microsoft.VisualBasic.Interaction]::InputBox("This board's Lead role is locked. Paste the Lead key for this board:", "Lead Key Required", "")
                    $enteredKey = ([string]$enteredKey).Trim()
                    if (-not $enteredKey) { return }
                    if (-not (Test-LeadBoardKey -BoardPath $BoardPath -Key $enteredKey)) {
                        [System.Windows.MessageBox]::Show("That Lead key does not match this board's lock.", "Invalid Lead Key") | Out-Null
                        return
                    }
                    [void](Set-LocalLeadKey -BoardPath $BoardPath -BoardId ([string]$lockState.Lock.boardId) -Key $enteredKey)
                }
            }
            [void](Save-LocalHumanIdentity -BoardPath $BoardPath -ParticipantId $chosenId)
            $freshRaw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
            $newId = Resolve-ActiveClientIdentity -BoardPath $BoardPath -Raw $freshRaw
            Apply-ClientIdentityUiState -Identity $newId
            if ($txtStatus) { $txtStatus.Text = "Using this client as: $($newId.Name) ($($newId.Id))." }
        }
        $dlg.Close()
    })
    [void]$btnRow.Children.Add($btnSave)
    [void]$btnRow.Children.Add($btnCancel)
    [void]$sp.Children.Add($btnRow)

    # HUM26: Request to Join as a new co-reviewer (Lead approves next free human-N slot).
    $sep = New-Object System.Windows.Controls.Separator; $sep.Margin = "0,12,0,8"; [void]$sp.Children.Add($sep)
    $jrHdr = New-Object System.Windows.Controls.TextBlock; $jrHdr.Text = "New client? Request to Join (Lead approves):"; $jrHdr.FontWeight = "SemiBold"; $jrHdr.Margin = "0,0,0,4"; [void]$sp.Children.Add($jrHdr)
    $jrGrid = New-Object System.Windows.Controls.Grid; $jrGrid.Margin = "0,0,0,8"
    $jrC1 = New-Object System.Windows.Controls.ColumnDefinition; $jrC1.Width = "*"
    $jrC2 = New-Object System.Windows.Controls.ColumnDefinition; $jrC2.Width = "130"
    [void]$jrGrid.ColumnDefinitions.Add($jrC1); [void]$jrGrid.ColumnDefinitions.Add($jrC2)
    $tbJrName = New-Object System.Windows.Controls.TextBox; $tbJrName.Margin = "0,0,6,0"; $tbJrName.ToolTip = "Your display name"
    [System.Windows.Controls.Grid]::SetColumn($tbJrName, 0); [void]$jrGrid.Children.Add($tbJrName)
    $cbJrClr = New-Object System.Windows.Controls.ComboBox
    foreach ($cEntry in $script:HumanColorPalette) {
        $ci = New-Object System.Windows.Controls.ComboBoxItem
        $ci.Content = $cEntry.Name; $ci.Tag = $cEntry.Hex
        $ci.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($cEntry.Hex)
        $ci.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
        [void]$cbJrClr.Items.Add($ci)
    }
    $cbJrClr.SelectedIndex = 1
    [System.Windows.Controls.Grid]::SetColumn($cbJrClr, 1); [void]$jrGrid.Children.Add($cbJrClr)
    [void]$sp.Children.Add($jrGrid)
    $btnReqJoin = New-Object System.Windows.Controls.Button; $btnReqJoin.Content = "Request to Join"; $btnReqJoin.Padding = "12,4"; $btnReqJoin.HorizontalAlignment = "Right"
    $btnReqJoin.add_Click({
        $jrClr = if ($cbJrClr.SelectedItem -and $cbJrClr.SelectedItem.Tag) { [string]$cbJrClr.SelectedItem.Tag } else { "#89B4FA" }
        $jrRes = Submit-JoinRequest -BoardPath $BoardPath -DisplayName $tbJrName.Text -Color $jrClr -ClientId (Get-OrCreateLocalClientId)
        if ($jrRes.Ok) {
            Save-LocalPendingJoinRequest -BoardPath $BoardPath -RequestId $jrRes.RequestId
            if ($txtStatus) { $txtStatus.Text = "Join request sent for $($jrRes.Name). Waiting for Lead approval." }
            $dlg.Close()
        } else {
            [System.Windows.MessageBox]::Show("Request failed: $($jrRes.Reason)", "Request to Join") | Out-Null
        }
    })
    [void]$sp.Children.Add($btnReqJoin)

    $dlg.Content = $sp
    [void]$dlg.ShowDialog()
}

if ($btnClientIdentity) {
    $btnClientIdentity.add_Click({ Show-ClientIdentityChooser })
}

if ($btnHuman1) { $btnHuman1.add_Click({ Show-HumanLeadWindow }) }
if ($btnHuman2) { $btnHuman2.add_Click({ Show-Human2Window -Slot 2 }) }
if ($btnHuman3) { $btnHuman3.add_Click({ Show-Human2Window -Slot 3 }) }
if ($btnHuman4) { $btnHuman4.add_Click({ Show-Human2Window -Slot 4 }) }

function Invoke-ScopedAlignmentAutoPromote {
    param(
        [string]$BoardPath = $script:BlackboardPath,
        [string]$Seat1 = (Get-Seat1Client),
        [string]$Seat2 = (Get-Seat2Client),
        [string]$Phase = '',
        [switch]$Force
    )
    if ([string]::IsNullOrWhiteSpace($BoardPath) -or -not (Test-Path -LiteralPath $BoardPath)) {
        return [PSCustomObject]@{ Promoted = 0; Pending = $false; Reason = 'no_board' }
    }
    if (-not $Phase) {
        $Phase = if ($cbPhase -and $cbPhase.SelectedItem) { ([string]$cbPhase.SelectedItem.Content -split '\s+')[0].ToLowerInvariant() } else { '' }
    }
    if (-not $Force -and (-not $Phase -or $Phase -match '^(?:ready|closed)$')) {
        return [PSCustomObject]@{ Promoted = 0; Pending = $false; Reason = 'phase_gated' }
    }
    if ($script:HeadlessPromoteFailLease -or -not (Lock-BoardLease -BoardPath $BoardPath -Seat 'auto-promote')) {
        $script:PendingAutoPromote = $true
        $script:LastAutoPromoteError = 'lease_busy'
        if ($txtStatus) { $txtStatus.Text = "Auto-promote pending: board lease busy (will retry)." }
        return [PSCustomObject]@{ Promoted = 0; Pending = $true; Reason = 'lease_busy' }
    }
    try {
        $diskRaw = [System.IO.File]::ReadAllText($BoardPath, [System.Text.Encoding]::UTF8)
        $eol = if ($diskRaw.Contains("`r`n")) { "`r`n" } else { "`n" }
        $pad1 = Get-SeatScratchpadFromRaw -Raw $diskRaw -SeatName $Seat1 -OtherSeatName $Seat2 -Slot 1
        $pad2 = Get-SeatScratchpadFromRaw -Raw $diskRaw -SeatName $Seat2 -OtherSeatName $Seat1 -Slot 2
        $sharedLines = @(Get-SharedAgreedLines $pad1 $pad2)
        $diskAlignBody = Get-AlignmentBodyFromRaw $diskRaw
        $existingAlignRows = @(Get-AgreedSentences $diskAlignBody)
        $archivedAlignRows = @(Get-ArchivedAgreedSentences -BoardPath $BoardPath)
        $newAgreedItems = @()
        foreach ($item in $sharedLines) {
            if ($item -match '(?i)^\s*[*◦\-`"]*?\s*(?:Summary|Next)\b') { continue }
            $alreadyInAlign = $false
            foreach ($row in $existingAlignRows) {
                if (Test-AgreedSentenceMatch $row $item) { $alreadyInAlign = $true; break }
            }
            if (-not $alreadyInAlign) {
                foreach ($row in $archivedAlignRows) {
                    if (Test-AgreedSentenceMatch $row $item) { $alreadyInAlign = $true; break }
                }
            }
            if (-not $alreadyInAlign) {
                foreach ($queued in $newAgreedItems) {
                    if (Test-AgreedSentenceMatch $queued $item) { $alreadyInAlign = $true; break }
                }
            }
            if (-not $alreadyInAlign) { $newAgreedItems += $item }
        }
        if ($newAgreedItems.Count -eq 0) {
            $script:PendingAutoPromote = $false
            $script:LastAutoPromoteError = ''
            return [PSCustomObject]@{ Promoted = 0; Pending = $false; Reason = 'none_new' }
        }
        $appendLines = ($newAgreedItems | ForEach-Object { "- **Agreed**: $_" }) -join $eol
        $joined = Join-TextWithSeparator -existing $diskAlignBody -addition $appendLines
        $formatted = (Format-AlignmentIds (Remove-DanglingSeparators $joined)).Trim()
        if ($formatted -eq $diskAlignBody.Trim()) {
            $script:PendingAutoPromote = $false
            $script:LastAutoPromoteError = ''
            return [PSCustomObject]@{ Promoted = 0; Pending = $false; Reason = 'unchanged' }
        }
        $alignPat = '(?ms)(##\s+Alignment\s*&\s*Agreed Decisions\s*\r?\n\s*\r?\n)(.*?)(?=\r?\n---\s*\r?\n|\r?\n##\s|\z)'
        if ($diskRaw -notmatch $alignPat) {
            $script:PendingAutoPromote = $true
            $script:LastAutoPromoteError = 'missing_alignment_section'
            return [PSCustomObject]@{ Promoted = 0; Pending = $true; Reason = 'missing_alignment_section' }
        }
        $updatedRaw = [regex]::Replace($diskRaw, $alignPat, {
            param($m)
            $m.Groups[1].Value + $formatted + $eol
        }, 1)
        Write-TextAtomic -Path $BoardPath -Content $updatedRaw
        $script:PendingAutoPromote = $false
        $script:LastAutoPromoteError = ''
        $script:LastReadBlackboardText = $updatedRaw
        $script:LastLoadedAlignment = $formatted
        $script:AlignmentBaselineSet = $true
        if ($txtAlignment) {
            $prevSup = $script:SuppressFormDirty
            $script:SuppressFormDirty = $true
            try { $txtAlignment.Text = $formatted } finally { $script:SuppressFormDirty = $prevSup }
        }
        if ($txtStatus) {
            $txtStatus.Text = "Auto-promoted $($newAgreedItems.Count) agreed decision(s) to Alignment (scoped disk write)."
        }
        return [PSCustomObject]@{ Promoted = $newAgreedItems.Count; Pending = $false; Reason = 'ok' }
    } catch {
        $script:PendingAutoPromote = $true
        $script:LastAutoPromoteError = $_.Exception.Message
        if ($txtStatus) { $txtStatus.Text = "Auto-promote pending (will retry): $($_.Exception.Message)" }
        return [PSCustomObject]@{ Promoted = 0; Pending = $true; Reason = $_.Exception.Message }
    } finally {
        Unlock-BoardLease -BoardPath $BoardPath
    }
}

function Format-AlignmentIds {
    param([string]$text)
    if ([string]::IsNullOrWhiteSpace($text)) { return $text }
    $lines = $text -split "`r?`n"
    $blocks = New-Object System.Collections.Generic.List[string]
    $buf = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        if ($line -match '^\s*---\s*$') { continue }
        if ($line -match '^\s*-\s+\*\*Agreed\*\*' -and $buf.Count -gt 0) {
            [void]$blocks.Add(($buf -join "`n").Trim())
            $buf.Clear()
        }
        [void]$buf.Add($line)
    }
    if ($buf.Count -gt 0) { [void]$blocks.Add(($buf -join "`n").Trim()) }
    $bodies = New-Object System.Collections.Generic.List[string]
    $bodyIds = New-Object System.Collections.Generic.List[int]
    $other = New-Object System.Collections.Generic.List[string]
    foreach ($b in $blocks) {
        if ([string]::IsNullOrWhiteSpace($b)) { continue }
        if ($b -match '(?s)^\s*-\s+\*\*Agreed\*\*\s*:\s*(.*)$') {
            $captured = $Matches[1]
            # Read the id before Remove-AlignmentIndexPrefix removes it. An id already on a row
            # is an identity, not a position, and must survive the next save unchanged.
            $existingId = 0
            if ($captured -match '^\s*\[AG-(\d+)\]') { $existingId = [int]$Matches[1] }
            $raw = Remove-AlignmentIndexPrefix $captured
            $parts = @($raw -split '(?m)(?=^\s*[◦•]\s*Agreed\s*:)')
            foreach ($part in $parts) {
                $body = ($part -replace '^\s*[◦•]\s*Agreed\s*:\s*', '').Trim()
                if ($body) {
                    [void]$bodies.Add($body)
                    [void]$bodyIds.Add($existingId)
                    $existingId = 0   # the id belongs to the first continuation only
                }
            }
        } else {
            [void]$other.Add($b.Trim())
        }
    }
    $keep = New-Object System.Collections.Generic.List[string]
    $keepIds = New-Object System.Collections.Generic.List[int]
    for ($i = $bodies.Count - 1; $i -ge 0; $i--) {
        $drop = $false
        if ($bodyIds[$i] -le 0) {
            foreach ($later in $keep) {
                if (Test-AlignmentRepeat $bodies[$i] $later) { $drop = $true; break }
            }
        }
        if (-not $drop) {
            $keep.Insert(0, $bodies[$i])
            $keepIds.Insert(0, $bodyIds[$i])
        }
    }
    # New rows continue above the highest id already present, so adding a decision never
    # renumbers the rows above it and AG-n stays a stable handle for Demote.
    $n = 0
    foreach ($id in $keepIds) { if ($id -gt $n) { $n = $id } }
    # HUM23: never re-use a retired id — floor the counter at the highest id this board has ever
    # issued (including ids that survive only in archived snapshots), so retiring the top rows
    # cannot let a later decision alias onto a dead [AG-n].
    $hw = Get-AgIdHighWater
    if ($hw -gt $n) { $n = $hw }
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($line in $other) { [void]$out.Add($line) }
    for ($i = 0; $i -lt $keep.Count; $i++) {
        $id = $keepIds[$i]
        if ($id -le 0) { $n++; $id = $n }
        [void]$out.Add("- **Agreed**: [AG-$id] $($keep[$i])")
    }
    # HUM23: record the highest id issued so far, so a later pass cannot re-issue a retired id.
    Set-AgIdHighWater -Value $n
    return ($out -join "`n`n")
}

function Get-ItemCodeToken {
    param([string]$text)
    if ([string]::IsNullOrWhiteSpace($text)) { return "" }
    # AG must be recognised: Format-AlignmentIds emits [AG-n] for every decision, so Demote
    # could not reach the very rows the Promote/Demote row exists to manage.
    if ($text -match '(?i)\b((?:CUR|ANT|HUM|AG))-?(\d+)\b') {
        return ($Matches[1].ToUpper() + $Matches[2])
    }
    return ""
}

function Test-DisagreementText {
    param([string]$text)
    if ([string]::IsNullOrWhiteSpace($text)) { return $false }
    if ($text.Trim() -eq "_None_") { return $false }
    return $text -match '(?i)\*\*Disagreed\*\*|\[D\d+\]|\bdisagreement\b'
}

function Enter-ReconcilePhase {
    if ($script:SuppressPhaseAutoAdvance) { return }
    if ((Get-AutoStepMode) -eq "Off") { return }
    $flow = Get-FlowControlString
    if ($flow -match "STOP|PAUSE") { return }
    $cur = Get-PhaseString
    if ($cur -eq "reconcile") { return }
    if (-not (Test-DisagreementText $(if ($txtBugs) { $txtBugs.Text } else { "" }))) { return }
    $script:PhaseBeforeReconcile = $cur
    $script:ReconcileTurns1 = 0
    $script:ReconcileTurns2 = 0
    Set-Phase "reconcile"
    if ($txtStatus) { $txtStatus.Text = "Auto Step: disagreement opened reconcile. The seat that disagreed goes first. Return phase is $cur." }
}

function Note-ReconcileTurn {
    param([string]$seatKey)
    if ((Get-PhaseString) -ne "reconcile") { return }
    if ($seatKey -eq "seat1") {
        if (Test-RoleNone $cbCursorRole.Text) { return }
        $script:ReconcileTurns1++
        $n = $script:ReconcileTurns1
        $name = Get-Seat1Client
    } else {
        if (Test-RoleNone $cbGeminiRole.Text) { return }
        $script:ReconcileTurns2++
        $n = $script:ReconcileTurns2
        $name = Get-Seat2Client
    }
    if ($n -ge 5 -and $txtStatus) {
        $txtStatus.Text = "$name has used 5 reconcile turns. If the disagreement is still open, the human makes the call."
    }
}

function Find-SuggestionLineByCode {
    param([string]$code)
    $sources = @()
    if ($txtHumanNotes) { $sources += $txtHumanNotes.Text }
    if ($script:LastCursorPad) { $sources += $script:LastCursorPad }
    if ($script:LastGeminiPad) { $sources += $script:LastGeminiPad }
    if ($txtAlignment) { $sources += $txtAlignment.Text }
    foreach ($src in $sources) {
        foreach ($line in ($src -split "`r?`n")) {
            $hit = Get-ItemCodeToken $line
            if ($hit -eq $code) { return $line.Trim() }
        }
    }
    return ""
}

function Invoke-SubmitObjectiveItem {
    if (-not $txtNewObjectiveItem) { return }
    $text = $txtNewObjectiveItem.Text
    if ([string]::IsNullOrWhiteSpace($text)) { return }
    
    $max = 0
    $allText = ""
    if ($txtPrompt) { $allText += "$($txtPrompt.Text)`n" }
    if ($txtAlignment) { $allText += "$($txtAlignment.Text)`n" }
    if ($txtHumanNotes) { $allText += "$($txtHumanNotes.Text)`n" }
    if ($script:LastCursorPad) { $allText += "$($script:LastCursorPad)`n" }
    if ($script:LastGeminiPad) { $allText += "$($script:LastGeminiPad)`n" }
    $codeMatches = [regex]::Matches($allText, '(?i)\bHUM-?(\d+)\b')
    foreach ($m in $codeMatches) {
        $num = [int]$m.Groups[1].Value
        if ($num -gt $max) { $max = $num }
    }
    $nextCode = "HUM$($max + 1)"
    $line = "$($nextCode): $($text.Trim())"
    
    if ($txtPrompt) {
        if ([string]::IsNullOrWhiteSpace($txtPrompt.Text)) {
            $txtPrompt.Text = $line
        } else {
            $txtPrompt.Text = "$($txtPrompt.Text.TrimEnd())`r`n$line"
        }
    }
    $txtNewObjectiveItem.Text = ""
    Mark-FormDirty
    Save-BlackboardContent
    if ($txtStatus) { $txtStatus.Text = "Added objective item $nextCode." }
}

function Invoke-SubmitNoteItem {
    if (-not $txtNewNoteItem -or -not $txtHumanNotes) { return }
    $text = $txtNewNoteItem.Text
    if ([string]::IsNullOrWhiteSpace($text)) { return }
    $line = $text.Trim()
    if ([string]::IsNullOrWhiteSpace($txtHumanNotes.Text)) {
        $txtHumanNotes.Text = $line
    } else {
        $txtHumanNotes.Text = "$($txtHumanNotes.Text.TrimEnd())`r`n$line"
    }
    $txtNewNoteItem.Text = ""
    Mark-FormDirty
    Save-BlackboardContent
    if ($txtStatus) { $txtStatus.Text = "Added steering note." }
}

function Invoke-PromoteItemCode {
    $code = Get-ItemCodeToken $(if ($txtItemCode) { $txtItemCode.Text } else { "" })
    if (-not $code) {
        if ($txtStatus) { $txtStatus.Text = "Enter a code such as CUR1 or ANT1." }
        return
    }
    if ($txtAlignment -and $txtAlignment.Text -match [regex]::Escape($code)) {
        if ($txtStatus) { $txtStatus.Text = "$code is already in Alignment." }
        return
    }
    $line = Find-SuggestionLineByCode $code
    if (-not $line) {
        if ($txtStatus) { $txtStatus.Text = "No suggestion found for $code." }
        return
    }
    $clean = $line -replace '^(?:-\s*)?\*\*Agreed\*\*:\s*', ''
    $joined = Join-TextWithSeparator -existing $txtAlignment.Text -addition "- **Agreed**: $clean"
    $txtAlignment.Text = $joined
    Mark-FormDirty
    Save-BlackboardContent
    if ($txtStatus) { $txtStatus.Text = "Promoted $code into Alignment." }
}

function Invoke-DemoteItemCode {
    $code = Get-ItemCodeToken $(if ($txtItemCode) { $txtItemCode.Text } else { "" })
    if (-not $code) {
        if ($txtStatus) { $txtStatus.Text = "Enter a code such as CUR1 or ANT1." }
        return
    }
    if (-not $txtAlignment) { return }
    $kept = New-Object System.Collections.Generic.List[string]
    $removed = $false
    foreach ($block in ($txtAlignment.Text -split "(?m)(?=^\s*-\s+\*\*Agreed\*\*)")) {
        if ([string]::IsNullOrWhiteSpace($block)) { continue }
        if ((Get-ItemCodeToken $block) -eq $code -or $block -match [regex]::Escape($code)) {
            $removed = $true
            continue
        }
        [void]$kept.Add($block.Trim())
    }
    if (-not $removed) {
        if ($txtStatus) { $txtStatus.Text = "$code is not in Alignment." }
        return
    }
    $txtAlignment.Text = ($kept -join "`n`n")
    Mark-FormDirty
    Save-BlackboardContent
    # The next id is one past the highest id still present. That equals the removed id only
    # when the removed row was contiguous with what remains. A gap (AG-9 removed while AG-5
    # remains) makes the next id AG-6, so claiming "reuse AG-9" is false.
    $freedMaxId = 0
    if ($code -match '^AG(\d+)$') {
        $removedNum = [int]$Matches[1]
        $maxRemaining = 0
        foreach ($hit in [regex]::Matches($txtAlignment.Text, '\[AG-(\d+)\]')) {
            $v = [int]$hit.Groups[1].Value
            if ($v -gt $maxRemaining) { $maxRemaining = $v }
        }
        if ($removedNum -eq ($maxRemaining + 1)) { $freedMaxId = $removedNum }
    }
    if ($txtStatus) {
        if ($freedMaxId -gt 0) {
            $txtStatus.Text = "Demoted $code from Alignment. That was the highest id, so the next new decision will reuse AG-$freedMaxId."
        } else {
            $txtStatus.Text = "Demoted $code from Alignment."
        }
    }
}

function Register-ItemCodeClick {
    param($rtb)
    if (-not $rtb) { return }
    $rtb.add_PreviewMouseLeftButtonUp({
        param($sender, $e)
        try {
            $pos = $sender.GetPositionFromPoint($e.GetPosition($sender), $true)
            if (-not $pos) { return }
            $back = $pos
            $fwd = $pos
            for ($i = 0; $i -lt 8; $i++) {
                $prev = $back.GetNextInsertionPosition([System.Windows.Documents.LogicalDirection]::Backward)
                if (-not $prev) { break }
                $back = $prev
            }
            for ($i = 0; $i -lt 8; $i++) {
                $next = $fwd.GetNextInsertionPosition([System.Windows.Documents.LogicalDirection]::Forward)
                if (-not $next) { break }
                $fwd = $next
            }
            $range = New-Object System.Windows.Documents.TextRange($back, $fwd)
            $code = Get-ItemCodeToken $range.Text
            if ($code -and $txtItemCode) { $txtItemCode.Text = $code }
        } catch {}
    })
}

function Format-StatsSummaryText {
    $path = Join-Path $script:UserConfigDir "stats.json"
    $lines = @()
    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    $seatsToShow = @($s1, $s2, "Human") | Where-Object { $_ -and $_ -ne "None" } | Select-Object -Unique
    $lines += "As of: $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))"
    $lines += "Stats File: $path"
    $lines += ""
    $lines += ("{0,-14} {1,8} {2,8} {3,8} {4,8} {5,8}" -f "Seat", "Phases", "Catches", "Added", "Removed", "Prompts")
    $lines += ("{0,-14} {1,8} {2,8} {3,8} {4,8} {5,8}" -f "----", "------", "-------", "-----", "-------", "-------")

    $stats = $null
    if (Test-Path $path) {
        try {
            $stats = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            return "As of: $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))`r`nCould not parse stats.json."
        }
    }

    $totRuns = 0; $totCatches = 0; $totAdded = 0; $totRemoved = 0; $totPrompts = 0
    foreach ($seat in $seatsToShow) {
        $r = if ($stats -and $stats.PSObject.Properties[$seat]) { $stats.$seat } else { $null }
        $runs    = if ($r -and $null -ne $r.runs)          { [int]$r.runs }          else { 0 }
        $catches = if ($r -and $null -ne $r.reviewCatches) { [int]$r.reviewCatches } else { 0 }
        $added   = if ($r -and $null -ne $r.linesAdded)    { [int]$r.linesAdded }    else { 0 }
        $removed = if ($r -and $null -ne $r.linesRemoved)  { [int]$r.linesRemoved }  else { 0 }
        $prompts = if ($r -and $null -ne $r.promptsCopied) { [int]$r.promptsCopied } else { 0 }
        $totRuns += $runs; $totCatches += $catches; $totAdded += $added; $totRemoved += $removed; $totPrompts += $prompts
        $lines += ("{0,-14} {1,8} {2,8} {3,8} {4,8} {5,8}" -f $seat, $runs, $catches, ("+" + $added), ("-" + $removed), $prompts)
    }
    $lines += ("{0,-14} {1,8} {2,8} {3,8} {4,8} {5,8}" -f "----", "------", "-------", "-----", "-------", "-------")
    $lines += ("{0,-14} {1,8} {2,8} {3,8} {4,8} {5,8}" -f "Total", $totRuns, $totCatches, ("+" + $totAdded), ("-" + $totRemoved), $totPrompts)
    return ($lines -join [Environment]::NewLine)
}

function Show-StatsWindow {
    $body = Format-StatsSummaryText
    $win = New-Object System.Windows.Window
    $win.Title = "Per-seat stats"
    $win.Width = 520
    $win.Height = 320
    $win.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1E1E2E")
    $box = New-Object System.Windows.Controls.TextBox
    $box.Text = $body
    $box.IsReadOnly = $true
    $box.AcceptsReturn = $true
    $box.TextWrapping = "Wrap"
    $box.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
    $box.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
    $box.BorderThickness = 0
    $box.Margin = New-Object System.Windows.Thickness(12)
    $box.FontFamily = New-Object System.Windows.Media.FontFamily("Consolas")
    $win.Content = $box
    $win.Owner = $window
    [void]$win.ShowDialog()
}

function Get-AlignmentBodyFromRaw {
    param([string]$Raw)
    if ([string]::IsNullOrEmpty($Raw)) { return "" }
    return (Format-AlignmentIds (Remove-DanglingSeparators (Get-LastMarkdownBody $Raw '##\s+Alignment\s*&\s*Agreed Decisions'))).Trim()
}

function Get-ObjectiveBodyFromRaw {
    param([string]$Raw)
    if ([string]::IsNullOrEmpty($Raw)) { return "" }
    return (Remove-DanglingSeparators (Get-LastMarkdownBody $Raw '##\s+Current Objective\s*&\s*Prompt')).Trim()
}

function Resolve-ObjectiveSaveText {
    param([string]$Textbox, [string]$DiskRaw)
    $box = (Remove-DanglingSeparators $Textbox).Trim()
    if (-not $script:ObjectiveBaselineSet) {
        return [pscustomobject]@{ Text = $box; Source = "box" }
    }
    $disk = Get-ObjectiveBodyFromRaw $DiskRaw
    $last = if ($null -ne $script:LastLoadedObjective) { ([string]$script:LastLoadedObjective).Trim() } else { "" }
    $diskChanged = ($disk -ne $last)
    $boxChanged = ($box -ne $last)
    if ($diskChanged -and -not $boxChanged) {
        return [pscustomobject]@{ Text = $disk; Source = "disk" }
    }
    if ($diskChanged -and $boxChanged) {
        return [pscustomobject]@{ Text = $box; Source = "conflict" }
    }
    return [pscustomobject]@{ Text = $box; Source = "box" }
}

function Get-BugsBodyFromRaw {
    param([string]$Raw)
    if ([string]::IsNullOrEmpty($Raw)) { return "" }
    $b = (Remove-DanglingSeparators (Get-LastMarkdownBody $Raw '##\s+Bugs')).Trim()
    if ($b -eq "_None_") { return "" }
    return $b
}

function Resolve-BugsSaveText {
    param([string]$Textbox, [string]$DiskRaw)
    $box = (Remove-DanglingSeparators $Textbox).Trim()
    if ($box -eq "_None_") { $box = "" }
    if (-not $script:BugsBaselineSet) {
        return [pscustomobject]@{ Text = $box; Source = "box" }
    }
    $disk = Get-BugsBodyFromRaw $DiskRaw
    $last = if ($null -ne $script:LastLoadedBugs) { ([string]$script:LastLoadedBugs).Trim() } else { "" }
    if ($last -eq "_None_") { $last = "" }
    $diskChanged = ($disk -ne $last)
    $boxChanged = ($box -ne $last)
    if ($diskChanged -and -not $boxChanged) {
        return [pscustomobject]@{ Text = $disk; Source = "disk" }
    }
    if ($diskChanged -and $boxChanged) {
        return [pscustomobject]@{ Text = $box; Source = "conflict" }
    }
    return [pscustomobject]@{ Text = $box; Source = "box" }
}

function Get-HumanNotesBodyFromRaw {
    param([string]$Raw)
    if ([string]::IsNullOrEmpty($Raw)) { return "" }
    return (Remove-DanglingSeparators (Get-LastMarkdownBody $Raw '(?:###|##)\s+(?:Human(?:\s+\(Lead\))?|[^\r\n]+?\s+\(Lead\)|Lead)')).Trim()
}

function Resolve-HumanNotesSaveText {
    param([string]$Textbox, [string]$DiskRaw)
    $box = (Remove-DanglingSeparators $Textbox).Trim()
    if (-not $script:HumanNotesBaselineSet) {
        return [pscustomobject]@{ Text = $box; Source = "box" }
    }
    $disk = Get-HumanNotesBodyFromRaw $DiskRaw
    $last = if ($null -ne $script:LastLoadedHumanNotes) { ([string]$script:LastLoadedHumanNotes).Trim() } else { "" }
    $diskChanged = ($disk -ne $last)
    $boxChanged = ($box -ne $last)
    if ($diskChanged -and -not $boxChanged) {
        return [pscustomobject]@{ Text = $disk; Source = "disk" }
    }
    if ($diskChanged -and $boxChanged) {
        return [pscustomobject]@{ Text = $box; Source = "conflict" }
    }
    return [pscustomobject]@{ Text = $box; Source = "box" }
}

function Resolve-AlignmentSaveText {
    param([string]$Textbox, [string]$DiskRaw)
    $box = (Format-AlignmentIds (Remove-DanglingSeparators $Textbox)).Trim()
    $disk = Get-AlignmentBodyFromRaw $DiskRaw
    if ([string]::IsNullOrWhiteSpace($box) -and -not [string]::IsNullOrWhiteSpace($disk)) {
        return [pscustomobject]@{ Text = $disk; Source = "conflict" }
    }
    if (-not $script:AlignmentBaselineSet) {
        return [pscustomobject]@{ Text = $box; Source = "box" }
    }
    $last = [string]$script:LastLoadedAlignment
    if ($null -ne $last) { $last = $last.Trim() } else { $last = "" }
    $diskChanged = ($disk -ne $last)
    $boxChanged = ($box -ne $last)
    if ($diskChanged -and -not $boxChanged) {
        return [pscustomobject]@{ Text = $disk; Source = "disk" }
    }
    if ($diskChanged -and $boxChanged) {
        return [pscustomobject]@{ Text = $box; Source = "conflict" }
    }
    return [pscustomobject]@{ Text = $box; Source = "box" }
}

function Save-BlackboardContent {
    param(
        [string]$customPath = $script:BlackboardPath,
        [switch]$clearScratchpads,
        [switch]$ExplicitLeadResume
    )
    
    Update-UiActiveTurn -keepOverride
    $s1 = Get-Seat1Client
    $s2 = Get-Seat2Client
    $s1Esc = [regex]::Escape($s1)
    $s2Esc = [regex]::Escape($s2)

    $flow = Get-FlowControlString
    $phase = Get-PhaseString
    $cursorRole = if ($cbCursorRole.Text) { $cbCursorRole.Text } else { "idle" }
    $geminiRole = if ($cbGeminiRole.Text) { $cbGeminiRole.Text } else { "idle" }
    $issue = $txtIssueNum.Text.Trim()
    $issueRef = if ($issue) { "#$issue" } else { "none" }
    $timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    
    $humanNotes = if ($txtHumanNotes.Text.Trim()) { $txtHumanNotes.Text } else { "- Active steering notes." }
    $humanLabel = "**Human (Lead)**"
    $agent1Label = "**$s1**"
    $agent2Label = "**$s2**"
    $humanHeader = "### Human (Lead)"
    $agent1Header = "### $s1 Scratchpad"
    $agent2Header = "### $s2 Scratchpad"
    $cursorScratchpad = "- ($s1 updates here)"
    $geminiScratchpad = "- ($s2 updates here)"
    if (Test-Path $script:BlackboardPath) {
        try {
            $existing = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
            if ($existing -match '(?m)\|\s*\*\*([^*]+?\s+\(Lead\))\*\*\s*\|\s*`lead`') {
                $humanLabel = "**$($matches[1])**"
            }
            if ($existing -match '(?m)^(?:###|##)\s+([^\r\n]+?\s+\(Lead\))') {
                $humanHeader = "### $($matches[1])"
            }

            if (-not $clearScratchpads) {
                $padPath = if ($customPath) { $customPath } else { $script:BlackboardPath }
                $pads = Read-SaveScratchpads -Path $padPath -Seat1 $s1 -Seat2 $s2 -Clear $false
                $cursorScratchpad = $pads.Cursor
                $geminiScratchpad = $pads.Gemini
            }
        } catch {}
    }

    $objectiveBody = Remove-DanglingSeparators $txtPrompt.Text
    if ([string]::IsNullOrWhiteSpace($objectiveBody) -and $phase -ne "ready" -and $phase -ne "closed") {
        try {
            $disk = if (Test-Path $script:BlackboardPath) { [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8) } else { "" }
            $kept = Get-LastMarkdownBody $disk '##\s+Current Objective\s*&\s*Prompt'
            if (-not [string]::IsNullOrWhiteSpace($kept)) { $objectiveBody = $kept.Trim() }
        } catch {}
    }

    $signHuman = if ($chkSignHuman.IsChecked) { "[x]" } else { "[ ]" }
    $signCursor = if ($chkSignCursor.IsChecked) { "[x]" } else { "[ ]" }
    $signGemini = if ($chkSignGemini.IsChecked) { "[x]" } else { "[ ]" }

    $diskForAlign = ""
    if ($customPath -and (Test-Path -LiteralPath $customPath)) {
        try { $diskForAlign = [System.IO.File]::ReadAllText($customPath, [System.Text.Encoding]::UTF8) } catch { $diskForAlign = "" }
    }
    if (-not $clearScratchpads) {
        $objDecision = Resolve-ObjectiveSaveText -Textbox $objectiveBody -DiskRaw $diskForAlign
        if ($objDecision.Source -eq "conflict") {
            if ($txtStatus) { $txtStatus.Text = "Save skipped: Objective changed on disk and in the box." }
            return $false
        }
        $objectiveBody = $objDecision.Text
        if ($objDecision.Source -eq "disk" -and $txtPrompt) {
            $script:SuppressFormDirty = $true
            try { $txtPrompt.Text = $objectiveBody } finally { $script:SuppressFormDirty = $false }
        }
        $alignDecision = Resolve-AlignmentSaveText -Textbox $(if ($txtAlignment) { $txtAlignment.Text } else { "" }) -DiskRaw $diskForAlign
        if ($alignDecision.Source -eq "conflict") {
            if ($txtStatus) { $txtStatus.Text = "Save skipped: Alignment changed on disk and in the box." }
            return $false
        }
        $alignBody = $alignDecision.Text
        if ($alignDecision.Source -eq "disk" -and $txtAlignment) {
            $script:SuppressFormDirty = $true
            try { $txtAlignment.Text = $alignBody } finally { $script:SuppressFormDirty = $false }
        }
        $bugsDecision = Resolve-BugsSaveText -Textbox $(if ($txtBugs) { $txtBugs.Text } else { "" }) -DiskRaw $diskForAlign
        if ($bugsDecision.Source -eq "conflict") {
            if ($txtStatus) { $txtStatus.Text = "Save skipped: Bugs changed on disk and in the box." }
            return $false
        }
        $bugsBody = $bugsDecision.Text
        if ($bugsDecision.Source -eq "disk" -and $txtBugs) {
            $script:SuppressFormDirty = $true
            try { $txtBugs.Text = $bugsBody } finally { $script:SuppressFormDirty = $false }
        }
        $humanDecision = Resolve-HumanNotesSaveText -Textbox $humanNotes -DiskRaw $diskForAlign
        if ($humanDecision.Source -eq "conflict") {
            if ($txtStatus) { $txtStatus.Text = "Save skipped: Human notes changed on disk and in the box." }
            return $false
        }
        if ($humanDecision.Text) { $humanNotes = $humanDecision.Text }
        if ($humanDecision.Source -eq "disk" -and $txtHumanNotes) {
            $script:SuppressFormDirty = $true
            try { $txtHumanNotes.Text = $humanNotes } finally { $script:SuppressFormDirty = $false }
        }
    } else {
        $alignBody = ""
        $bugsBody = ""
    }

    $q = [char]96
    $padPath = if ($customPath) { $customPath } else { $script:BlackboardPath }
    $content = ""
    $padReadRaw = ""
    for ($padPass = 0; $padPass -lt 2; $padPass++) {
        if (-not $clearScratchpads) {
            $pads = Read-SaveScratchpads -Path $padPath -Seat1 $s1 -Seat2 $s2 -Clear $false
            $cursorScratchpad = $pads.Cursor
            $geminiScratchpad = $pads.Gemini
        }
    $extraHumanRows = @()
    $extraHumanPads = @()
    $refreshExtraHumans = {
        param([string]$sourceRaw)
        $rows = @()
        $padsOut = @()
        $extras = @(Get-BoardParticipants -Raw $sourceRaw | Where-Object { $_.kind -eq 'human' })
        foreach ($eh in $extras) {
            $ehSlotBox = $chkSignHuman2
            if ($eh.id -match '^human-(\d+)$') {
                $cInfo = Get-HumanControlSlot -Slot ([int]$Matches[1])
                if ($cInfo -and $cInfo.CheckBox) { $ehSlotBox = $cInfo.CheckBox }
            }
            $ehSign = if ($clearScratchpads) {
                "[ ]"
            } elseif ($ehSlotBox -and $ehSlotBox.Visibility -eq [System.Windows.Visibility]::Visible -and $ehSlotBox.Content -eq $eh.name) {
                if ($ehSlotBox.IsChecked) { "[x]" } else { "[ ]" }
            } else {
                if ($eh.signedOff) { "[x]" } else { "[ ]" }
            }
            $ehMeta = Format-ParticipantMetaComment -Id $eh.id -Color $eh.rawColor -Kind 'human'
            $rows += ("| **" + $eh.name + "** | " + $q + $eh.role + $q + " | " + $eh.status + " | " + $ehSign + " | $ehMeta")
            $ehHeadEsc = [regex]::Escape("### " + $eh.name)
            if ($clearScratchpads) {
                $padsOut += ""
                $padsOut += ("### " + $eh.name)
                $padsOut += ("- (" + $eh.name + " updates here)")
            } elseif ($sourceRaw -match "(?ms)^$ehHeadEsc\s*\r?\n(.*?)(?=\r?\n###\s|\z)") {
                $padsOut += ""
                $padsOut += ("### " + $eh.name)
                $padsOut += $Matches[1].TrimEnd("`r", "`n")
            }
        }
        return [PSCustomObject]@{ Rows = $rows; Pads = $padsOut }
    }
    $ehInit = & $refreshExtraHumans $diskForAlign
    $extraHumanRows = $ehInit.Rows
    $extraHumanPads = $ehInit.Pads
    $leadMetaPart = @(Get-BoardParticipants -Raw $diskForAlign | Where-Object { $_.kind -eq 'lead' }) | Select-Object -First 1
    $leadMetaSuffix = if ($leadMetaPart -and $leadMetaPart.rawColor) { " " + (Format-ParticipantMetaComment -Id $leadMetaPart.id -Color $leadMetaPart.rawColor -Kind 'lead') } else { "" }

    $buildLines = {
        $outLines = @(
        "# Dual-Session Agent Blackboard",
        "",
        ("> **Flow Control**: " + $q + $flow + $q),
        ("> **Project Phase**: " + $q + $phase + $q),
        ("> **Active Turn**: " + $txtActiveTurn.Text),
        ("> **GitHub Issue**: " + $issueRef),
        ("> **Enabled Phases**: " + $q + ($script:EnabledPhases -join ",") + $q),
        ("> **Implementation Scope**: " + $q + (Get-ImplementModeString) + $q),
        ("> **Last Updated**: " + $timestamp),
        "",
        "---",
        "",
        "## Agent Roles & Safety",
        "",
        "| Participant | Active Role | Status | Sign-off (Complete) |",
        "|-------------|-------------|--------|---------------------|",
        ("| " + $humanLabel + " | " + $q + "lead" + $q + " | Active | " + $signHuman + " |" + $leadMetaSuffix)
        )
        if ($extraHumanRows.Count -gt 0) { $outLines += $extraHumanRows }
        $aiCountSave = Get-SelectedAiCount
        $outLines += ("| " + $agent1Label + " | " + $q + $cursorRole + $q + " | Active | " + $signCursor + " |")
        if ($aiCountSave -ge 2) {
            $outLines += ("| " + $agent2Label + " | " + $q + $geminiRole + $q + " | Active | " + $signGemini + " |")
        }
        $extraAiPads = @()
        $emittedSeats = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        [void]$emittedSeats.Add($s1)
        if ($aiCountSave -ge 2) { [void]$emittedSeats.Add($s2) }
        foreach ($extraSlot in @(3, 4)) {
            $exName = Get-SeatClientBySlot -Slot $extraSlot
            if ([string]::IsNullOrWhiteSpace($exName) -or $emittedSeats.Contains($exName)) { continue }
            $exRoleCb = Get-SeatRoleCombo -Slot $extraSlot
            $exSignCb = Get-SeatSignCheck -Slot $extraSlot
            $exRole = if ($exRoleCb -and $exRoleCb.Text) { [string]$exRoleCb.Text } else { "idle" }
            $exSign = if ($clearScratchpads) { "[ ]" } elseif ($exSignCb -and $exSignCb.IsChecked) { "[x]" } else { "[ ]" }
            if ($aiCountSave -ge $extraSlot) {
                $outLines += ("| **" + $exName + "** | " + $q + $exRole + $q + " | Active | " + $exSign + " |")
            }
            $exHeadEsc = [regex]::Escape("### $exName Scratchpad")
            if ($clearScratchpads -and $aiCountSave -ge $extraSlot) {
                $extraAiPads += ""
                $extraAiPads += ("### $exName Scratchpad")
                $extraAiPads += ("- ($exName updates here)")
                [void]$emittedSeats.Add($exName)
            } elseif (-not $clearScratchpads -and $diskForAlign -match "(?ms)^$exHeadEsc\s*\r?\n(.*?)(?=\r?\n###\s|\z)") {
                # Non-destructive: preserve seat 3/4 scratchpad text even when aiCount is lowered.
                $extraAiPads += ""
                $extraAiPads += ("### $exName Scratchpad")
                $extraAiPads += $Matches[1].TrimEnd("`r", "`n")
                [void]$emittedSeats.Add($exName)
            } elseif ($aiCountSave -ge $extraSlot) {
                $extraAiPads += ""
                $extraAiPads += ("### $exName Scratchpad")
                $extraAiPads += ("- ($exName updates here)")
                [void]$emittedSeats.Add($exName)
            }
        }
        # Also preserve seat 2 scratchpad non-destructively when aiCount == 1
        $emitSeat2Pad = $true
        if ($aiCountSave -lt 2) {
            if ($clearScratchpads -or ($geminiScratchpad -eq "- ($s2 updates here)" -or [string]::IsNullOrWhiteSpace($geminiScratchpad))) {
                $emitSeat2Pad = $false
            }
        }
        $outLines += @(
        "",
        "> [!NOTE]",
        ("> **Safety Guard**: Only ONE agent may hold the " + $q + "implement" + $q + " role at any time. When one implements, the other must be " + $q + "review" + $q + ", " + $q + "advise" + $q + ", or " + $q + "idle" + $q + "."),
        "",
        "---",
        "",
        "## Current Objective & Prompt",
        "",
        $objectiveBody,
        "",
        "---",
        "",
        "## Alignment & Agreed Decisions",
        "",
        $alignBody,
        "",
        "---",
        "",
        "## Bugs",
        "",
        $(if ($bugsBody) { $bugsBody } else { "_None_" }),
        "",
        "---",
        "",
        "## Working Notes & Scratchpads",
        "",
        $humanHeader,
        $humanNotes,
        "",
        $agent1Header,
        $cursorScratchpad
        )
        if ($emitSeat2Pad) {
            $outLines += @(
            "",
            $agent2Header,
            $geminiScratchpad
            )
        }
        if ($extraAiPads.Count -gt 0) { $outLines += $extraAiPads }
        if ($extraHumanPads.Count -gt 0) { $outLines += $extraHumanPads }
        $outLines
    }
    $lines = & $buildLines

    if (-not $clearScratchpads) { $padReadRaw = $pads.Raw }
    $content = $lines -join [Environment]::NewLine
        if ($clearScratchpads) { break }
        $again = Read-SaveScratchpads -Path $padPath -Seat1 $s1 -Seat2 $s2 -Clear $false
        $padReadRaw = $again.Raw
        if ($again.Cursor -eq $cursorScratchpad -and $again.Gemini -eq $geminiScratchpad) { break }
    }
    if (-not (Lock-BoardLease $customPath)) {
        if ($txtStatus) { $txtStatus.Text = "Board lease is held by another machine." }
        return $false
    }
    $flowStickyBlocked = $false
    try {
        if (-not $clearScratchpads -and (Test-Path -LiteralPath $padPath)) {
            # Whole-file read inside the lease: enforce sticky PAUSE/ALL STOP, preserve concurrent Human 2
            # rows/pads, and protect Objective/Alignment/Bugs/Notes/scratchpads from stale overwrites.
            $diskNow = [System.IO.File]::ReadAllText($padPath, [System.Text.Encoding]::UTF8)
            if ($diskNow -match '>\s*\*\*Flow Control\*\*:\s*`([^`]+)`') {
                $diskFlow = $Matches[1]
                # One-shot post-stop confirmation: only resume if caller passed -ExplicitLeadResume OR
                # Lead clicked GO AFTER observing this exact board/stop (never a stale pre-stop GO click,
                # and never a click that predates a newer stop written while the click was pending).
                $leadExplicit = ([bool]$ExplicitLeadResume) -or (
                    [bool]$script:ExplicitLeadResumeForStop -and
                    $script:ExplicitLeadResumeForStop -eq $diskFlow -and
                    [bool]$script:ExplicitLeadResumeSnapshot -and
                    $script:ExplicitLeadResumeSnapshot -eq $diskNow
                )
                $saveActorKind = if ($script:ActiveClientIdentity -and $script:ActiveClientIdentity.ActorKind) { [string]$script:ActiveClientIdentity.ActorKind } else { 'lead' }
                $flowTx = Resolve-FlowControlTransition -DiskFlow $diskFlow -RequestedFlow $flow -ActorKind $saveActorKind -ExplicitLeadResume:$leadExplicit
                if ($flowTx.Blocked) {
                    $flow = $flowTx.Flow
                    $flowStickyBlocked = $true
                    $script:ObservedDiskStopFlow = $diskFlow
                    $script:ObservedDiskStopSnapshot = $diskNow
                    $script:ExplicitLeadResumeForStop = ""
                    $script:ExplicitLeadResumeSnapshot = ""
                }
            }
            $ehFresh = & $refreshExtraHumans $diskNow
            $extraHumanRows = $ehFresh.Rows
            $extraHumanPads = $ehFresh.Pads
            $leadMetaPart = @(Get-BoardParticipants -Raw $diskNow | Where-Object { $_.kind -eq 'lead' }) | Select-Object -First 1
            $leadMetaSuffix = if ($leadMetaPart -and $leadMetaPart.rawColor) { " " + (Format-ParticipantMetaComment -Id $leadMetaPart.id -Color $leadMetaPart.rawColor -Kind 'lead') } else { "" }
            if ($diskNow -ne $padReadRaw) {
                $objLate = Resolve-ObjectiveSaveText -Textbox $objectiveBody -DiskRaw $diskNow
                if ($objLate.Source -eq "conflict") {
                    if ($txtStatus) { $txtStatus.Text = "Save skipped: Objective changed on disk during save." }
                    return $false
                }
                $objectiveBody = $objLate.Text
                $alignLate = Resolve-AlignmentSaveText -Textbox $alignBody -DiskRaw $diskNow
                if ($alignLate.Source -eq "conflict") {
                    if ($txtStatus) { $txtStatus.Text = "Save skipped: Alignment changed on disk during save." }
                    return $false
                }
                $alignBody = $alignLate.Text
                $bugsLate = Resolve-BugsSaveText -Textbox $bugsBody -DiskRaw $diskNow
                if ($bugsLate.Source -eq "conflict") {
                    if ($txtStatus) { $txtStatus.Text = "Save skipped: Bugs changed on disk during save." }
                    return $false
                }
                $bugsBody = $bugsLate.Text
                $humanLate = Resolve-HumanNotesSaveText -Textbox $humanNotes -DiskRaw $diskNow
                if ($humanLate.Source -eq "conflict") {
                    if ($txtStatus) { $txtStatus.Text = "Save skipped: Human notes changed on disk during save." }
                    return $false
                }
                if ($humanLate.Text) { $humanNotes = $humanLate.Text }
                $pads = Read-SaveScratchpads -Path $padPath -Seat1 $s1 -Seat2 $s2 -Clear $false
                $cursorScratchpad = $pads.Cursor
                $geminiScratchpad = $pads.Gemini
            }
            $lines = & $buildLines
            $content = $lines -join [Environment]::NewLine
        }
        Write-TextAtomic -Path $customPath -Content $content
    } finally {
        Unlock-BoardLease $customPath
    }
    $script:LastObservedDiskFlow = $flow
    $script:ExplicitLeadResumeForStop = ""
    $script:ExplicitLeadResumeSnapshot = ""
    if (-not $flowStickyBlocked) {
        if ($flow -match 'STOP|PAUSE') {
            $script:ObservedDiskStopFlow = $flow
            $script:ObservedDiskStopSnapshot = $content
        } else {
            $script:ObservedDiskStopFlow = ""
            $script:ObservedDiskStopSnapshot = ""
        }
    } else {
        # Save updated the timestamp; the observed revision must be the file we just wrote.
        $script:ObservedDiskStopSnapshot = $content
        $prevSupFlow = $script:SuppressFormDirty
        $script:SuppressFormDirty = $true
        try {
            if ($flow -match 'STOP') { $rbStop.IsChecked = $true }
            elseif ($flow -match 'PAUSE') { $rbPause.IsChecked = $true }
            else { $rbGo.IsChecked = $true }
        } finally {
            $script:SuppressFormDirty = $prevSupFlow
        }
    }
    $script:FormDirty = $false
    $script:LastReadBlackboardText = $content
    $script:LastLoadedAlignment = $alignBody
    $script:AlignmentBaselineSet = $true
    $script:LastLoadedObjective = $objectiveBody.Trim()
    $script:ObjectiveBaselineSet = $true
    $script:LastLoadedBugs = $bugsBody.Trim()
    $script:BugsBaselineSet = $true
    $script:LastLoadedHumanNotes = $humanNotes.Trim()
    $script:HumanNotesBaselineSet = $true
    $txtLastSaved.Text = "Last write: " + (Get-Date -Format "HH:mm:ss")
    if ($flowStickyBlocked) {
        $txtStatus.Text = "Saved (kept disk $flow — use GO explicitly to resume)."
    } else {
        $txtStatus.Text = "Saved blackboard to: " + $customPath
    }
    Update-BlackboardViewer
    return $true
}

function Auto-ArchiveSnapshot {
    param([string]$customLabel)
    if (Test-Path $script:BlackboardPath) {
        $ts = (Get-Date).ToString("yyyyMMdd-HHmmss")
        $suffix = ""
        if ($customLabel) {
            $safe = ($customLabel.Trim() -replace '[^a-zA-Z0-9_-]', '')
            if ($safe) { $suffix = "-" + $safe }
        } else {
            try {
                $name = [Microsoft.VisualBasic.Interaction]::InputBox("Enter custom label for history snapshot (optional):", "Archive Snapshot", "")
                if ($name -and $name.Trim()) {
                    $safe = ($name.Trim() -replace '[^a-zA-Z0-9_-]', '')
                    if ($safe) { $suffix = "-" + $safe }
                }
            } catch {}
        }
        if (-not (Test-Path $script:HistoryDir)) {
            New-Item -ItemType Directory -Force -Path $script:HistoryDir | Out-Null
        }
        $archiveFile = Join-Path $script:HistoryDir ("blackboard-" + $ts + $suffix + ".md")
        Copy-Item -Path $script:BlackboardPath -Destination $archiveFile -Force
        $txtStatus.Text = "Archived snapshot: " + (Split-Path $archiveFile -Leaf)
        return $archiveFile
    }
}

$script:LastPasteStatus = ""

function Safe-SetClipboard([string]$text) {
    if ([string]::IsNullOrWhiteSpace($text)) {
        $script:LastPasteStatus = "clipboard text empty"
        return $false
    }
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            [System.Windows.Forms.Clipboard]::SetText($text)
            $script:LastPasteStatus = "ok"
            return $true
        } catch {
            try {
                [System.Windows.Clipboard]::SetText($text)
                $script:LastPasteStatus = "ok"
                return $true
            } catch {
                Start-Sleep -Milliseconds 40
            }
        }
    }
    $script:LastPasteStatus = "clipboard copy failed"
    return $false
}

$script:HeadlessSendKeysShim = $false
$script:SendKeysLog = [System.Collections.Generic.List[string]]::new()
$script:HeadlessFocusShim = $false
$script:HeadlessFocusOk = $true
$script:HeadlessClickShim = $false
$script:HeadlessClickOk = $true
$script:HeadlessClickCalls = 0
$script:HeadlessUiaFocusShim = $false
$script:HeadlessUiaFocusOk = $true
$script:HeadlessDshNewSessionShim = $false
$script:HeadlessDshNewSessionInvokeOk = $true
$script:HeadlessDshNewSessionOk = $true
$script:HeadlessDshNewSessionCalls = 0
$script:HeadlessDshCurrentSessionBlank = $false
$script:LastDshNewSessionButton = ""

function Get-DshSessionSnapshot {
    param([IntPtr]$hwnd)
    $snap = [PSCustomObject]@{
        Ok = $false
        Title = ""
        SelectedIds = @()
        SelectedNames = @()
        SessionCount = 0
        NewSessionCount = 0
    }
    if ($script:HeadlessDshNewSessionShim) {
        $snap.Ok = $true
        $snap.Title = "Headless"
        $snap.SelectedIds = @("headless-selected")
        $snap.SessionCount = 1
        if ($script:HeadlessDshCurrentSessionBlank) {
            $snap.SelectedNames = @("New Session")
            $snap.NewSessionCount = 1
        } else {
            $snap.SelectedNames = @("Headless session")
        }
        return $snap
    }
    if ($hwnd -eq [IntPtr]::Zero) { return $snap }
    try {
        Add-Type -AssemblyName UIAutomationClient -ErrorAction SilentlyContinue
        Add-Type -AssemblyName UIAutomationTypes -ErrorAction SilentlyContinue
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
        if ($null -eq $root) { return $snap }
        $snap.Title = [string]$root.Current.Name
        $treeCond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::TreeItem
        )
        $items = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $treeCond)
        if ($null -eq $items) { return $snap }
        $selectedIds = [System.Collections.Generic.List[string]]::new()
        $selectedNames = [System.Collections.Generic.List[string]]::new()
        $sessionCount = 0
        $newSessionCount = 0
        foreach ($el in $items) {
            try {
                $selPattern = $null
                if (-not $el.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$selPattern)) { continue }
                $name = [string]$el.Current.Name
                $sessionCount++
                if ($name -match '(?i)^new\s+session(?:\b|$)') { $newSessionCount++ }
                if ([bool]$selPattern.Current.IsSelected) {
                    $rid = @($el.GetRuntimeId() | ForEach-Object { [string]$_ })
                    $selectedIds.Add(($rid -join '.'))
                    $selectedNames.Add($name)
                }
            } catch {}
        }
        $snap.SessionCount = $sessionCount
        $snap.NewSessionCount = $newSessionCount
        $snap.SelectedIds = @($selectedIds.ToArray())
        $snap.SelectedNames = @($selectedNames.ToArray())
        $snap.Ok = ($sessionCount -gt 0)
        return $snap
    } catch {
        return $snap
    }
}

function Test-DshSessionChanged {
    param($Before, $After)
    if ($null -eq $Before -or $null -eq $After) { return $false }
    if (-not [bool]$Before.Ok -or -not [bool]$After.Ok) { return $false }
    $beforeIds = @($Before.SelectedIds | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Sort-Object)
    $afterIds = @($After.SelectedIds | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Sort-Object)
    if ($afterIds.Count -eq 0) { return $false }
    if (($afterIds -join '|') -ne ($beforeIds -join '|')) { return $true }
    $afterSelectedNew = @($After.SelectedNames | Where-Object { ([string]$_) -match '(?i)^new\s+session(?:\b|$)' }).Count -gt 0
    if ($afterSelectedNew -and ([int]$After.NewSessionCount -gt [int]$Before.NewSessionCount)) { return $true }
    return $false
}

function Test-DshBlankSessionSnapshot {
    param($Snapshot)
    if ($null -eq $Snapshot -or -not [bool]$Snapshot.Ok) { return $false }
    if ([int]$Snapshot.NewSessionCount -le 0) { return $false }
    foreach ($name in @($Snapshot.SelectedNames)) {
        if ([string]$name -match '(?i)^new\s+session(?:\b|$)') { return $true }
    }
    return $false
}

function Select-DshNewSessionButtonCandidate {
    param($Candidates)
    $best = $null
    $bestPreference = -1
    $bestTop = -1
    $bestRuntimeId = ""
    foreach ($c in @($Candidates)) {
        if ($null -eq $c) { continue }
        if (-not [bool]$c.IsEnabled -or [bool]$c.IsOffscreen -or -not [bool]$c.Invokable) { continue }
        if ([int]$c.Width -le 0 -or [int]$c.Height -le 0) { continue }
        $rid = [string]$c.RuntimeId
        if ([string]::IsNullOrWhiteSpace($rid)) { continue }
        $preference = if ([string]$c.ClassName -match '(?i)newSession') { 1 } else { 0 }
        $top = [int]$c.Top
        $better = $false
        if ($null -eq $best) { $better = $true }
        elseif ($preference -gt $bestPreference) { $better = $true }
        elseif ($preference -eq $bestPreference -and $top -gt $bestTop) { $better = $true }
        elseif ($preference -eq $bestPreference -and $top -eq $bestTop -and [string]::CompareOrdinal($rid, $bestRuntimeId) -lt 0) { $better = $true }
        if ($better) {
            $best = $c
            $bestPreference = $preference
            $bestTop = $top
            $bestRuntimeId = $rid
        }
    }
    return $best
}

function Invoke-DshNewSessionButton {
    param([IntPtr]$hwnd)
    $script:LastDshNewSessionButton = ""
    if ($script:HeadlessDshNewSessionShim) {
        $script:HeadlessDshNewSessionCalls++
        return [bool]$script:HeadlessDshNewSessionInvokeOk
    }
    if ($hwnd -eq [IntPtr]::Zero) { return $false }
    try {
        Add-Type -AssemblyName UIAutomationClient -ErrorAction SilentlyContinue
        Add-Type -AssemblyName UIAutomationTypes -ErrorAction SilentlyContinue
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
        if ($null -eq $root) { return $false }
        $condType = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::Button
        )
        $condName = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::NameProperty,
            "New session"
        )
        $cond = New-Object System.Windows.Automation.AndCondition($condType, $condName)
        $buttons = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)
        if ($null -eq $buttons) { return $false }
        $candidates = @()
        foreach ($b in $buttons) {
            try {
                $cur = $b.Current
                $rect = $cur.BoundingRectangle
                $invPattern = $null
                $invokable = $b.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$invPattern)
                $rid = @($b.GetRuntimeId() | ForEach-Object { [string]$_ }) -join '.'
                $candidates += [PSCustomObject]@{
                    Element = $b
                    Pattern = $invPattern
                    Name = [string]$cur.Name
                    ClassName = [string]$cur.ClassName
                    IsEnabled = [bool]$cur.IsEnabled
                    IsOffscreen = [bool]$cur.IsOffscreen
                    Width = [double]$rect.Width
                    Height = [double]$rect.Height
                    Top = [double]$rect.Top
                    RuntimeId = $rid
                    Invokable = [bool]$invokable
                }
            } catch {}
        }
        $chosen = Select-DshNewSessionButtonCandidate -Candidates $candidates
        if ($null -eq $chosen) { return $false }
        $script:LastDshNewSessionButton = "class=$($chosen.ClassName) runtimeId=$($chosen.RuntimeId)"
        $chosen.Pattern.Invoke()
        return $true
    } catch {
        return $false
    }
}

function Wait-DshNewSessionReady {
    param([IntPtr]$hwnd, $Before, [int]$TimeoutMs = 5000, [int]$IntervalMs = 250)
    if ($script:HeadlessDshNewSessionShim) { return [bool]$script:HeadlessDshNewSessionOk }
    if ($null -eq $Before -or -not [bool]$Before.Ok) { return $false }
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ($true) {
        $after = Get-DshSessionSnapshot -hwnd $hwnd
        if (Test-DshSessionChanged -Before $Before -After $after) { return $true }
        if ([DateTime]::UtcNow -ge $deadline) { return $false }
        Start-Sleep -Milliseconds $IntervalMs
    }
}

function Focus-DeepSeekComposer {
    param([IntPtr]$hwnd)
    $script:LastDeepSeekComposerElement = $null
    if ($script:HeadlessDshFocusShim) { return [bool]$script:HeadlessDshFocusOk }
    if ($hwnd -eq [IntPtr]::Zero) { return $false }
    try {
        Add-Type -AssemblyName UIAutomationClient -ErrorAction SilentlyContinue
        Add-Type -AssemblyName UIAutomationTypes -ErrorAction SilentlyContinue
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
        if ($null -eq $root) { return $false }
        $condType = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::Edit
        )
        $edits = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condType)
        if ($null -eq $edits -or $edits.Count -eq 0) { return $false }
        $best = $null
        $bestScore = -1
        foreach ($el in $edits) {
            $name = [string]$el.Current.Name
            # Negative guard (HUM24/HUM29): never select the sidebar session search box.
            if ($name -match '(?i)\bsearch\b') { continue }
            $rect = $el.Current.BoundingRectangle
            if ($rect.Width -lt 180) { continue }
            $score = [int]$rect.Width
            if ($name -match '(?i)(message|task|command|prompt)') { $score += 1000 }
            if ($score -gt $bestScore) {
                $bestScore = $score
                $best = $el
            }
        }
        if ($null -eq $best) { return $false }
        $best.SetFocus()
        Start-Sleep -Milliseconds 60
        $focused = [bool]$best.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::HasKeyboardFocusProperty)
        if ($focused) { $script:LastDeepSeekComposerElement = $best }
        return $focused
    } catch {
        return $false
    }
}

function Test-DeepSeekComposerContains {
    param([string]$Sentinel = "")
    if ($script:HeadlessDshValueShim) {
        $val = [string]$script:HeadlessDshValue
        if ([string]::IsNullOrWhiteSpace($val)) { return $false }
        if ($Sentinel) { return $val.Contains($Sentinel) }
        return $true
    }
    if ($null -eq $script:LastDeepSeekComposerElement) { return $false }
    try {
        $vp = $null
        if ($script:LastDeepSeekComposerElement.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) {
            $val = [string]$vp.Current.Value
            if ([string]::IsNullOrWhiteSpace($val)) { return $false }
            if ($Sentinel) { return $val.Contains($Sentinel) }
            return $true
        }
        return $false
    } catch {
        return $false
    }
}

function Focus-AntigravityComposer {
    param([IntPtr]$hwnd)
    if ($script:HeadlessUiaFocusShim) { return [bool]$script:HeadlessUiaFocusOk }
    if ($hwnd -eq [IntPtr]::Zero) { return $false }
    try {
        Add-Type -AssemblyName UIAutomationClient -ErrorAction SilentlyContinue
        Add-Type -AssemblyName UIAutomationTypes -ErrorAction SilentlyContinue
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
        if ($null -eq $root) { return $false }
        $condType = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::Edit
        )
        $condName = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::NameProperty,
            "Message"
        )
        $cond = New-Object System.Windows.Automation.AndCondition($condType, $condName)
        $edit = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
        if ($null -eq $edit) { return $false }
        $edit.SetFocus()
        Start-Sleep -Milliseconds 60
        return [bool]$edit.GetCurrentPropertyValue([System.Windows.Automation.AutomationElement]::HasKeyboardFocusProperty)
    } catch {
        return $false
    }
}

function Safe-SendKeys([string]$keys) {
    if ($script:HeadlessSendKeysShim) {
        [void]$script:SendKeysLog.Add($keys)
        return $true
    }
    try {
        [System.Windows.Forms.SendKeys]::SendWait($keys)
        return $true
    } catch {
        $script:LastPasteStatus = "SendKeys failed: $($_.Exception.Message)"
        return $false
    }
}

function Get-ClientNewChatConfig {
    param(
        [string]$ClientName,
        [string]$DefaultVia = "none",
        [string]$DefaultKeys = ""
    )
    $via = $DefaultVia
    $keys = $DefaultKeys
    if ($script:ClientConfig -and $script:ClientConfig.profiles -and $script:ClientConfig.profiles.PSObject.Properties[$ClientName]) {
        $prof = $script:ClientConfig.profiles.$ClientName
        if ($prof.PSObject.Properties['newChatVia'] -and -not [string]::IsNullOrWhiteSpace([string]$prof.newChatVia)) {
            $via = [string]$prof.newChatVia
        }
        if ($prof.PSObject.Properties['newChatKeys']) {
            $keys = [string]$prof.newChatKeys
        }
    }
    # A stale newChatKeys value is inert unless the configured mechanism is "keys".
    if ($via -ne "keys") { $keys = "" }
    return [PSCustomObject]@{ Via = $via; Keys = $keys }
}

function Get-ClientComposerGeometry {
    param(
        [string]$ClientName,
        [int]$DefaultYFromBottom = 110,
        [int]$DefaultWidthPercent = 50
    )
    $y = $DefaultYFromBottom
    $xPct = $DefaultWidthPercent
    if ($script:ClientConfig -and $script:ClientConfig.profiles -and $script:ClientConfig.profiles.PSObject.Properties[$ClientName]) {
        $prof = $script:ClientConfig.profiles.$ClientName
        if ($prof.PSObject.Properties['composerYFromBottom'] -and [int]$prof.composerYFromBottom -ge 24) {
            $y = [int]$prof.composerYFromBottom
        }
        if ($prof.PSObject.Properties['composerWidthPercent'] -and [int]$prof.composerWidthPercent -ge 5) {
            $xPct = [int]$prof.composerWidthPercent
        }
    }
    return [PSCustomObject]@{ YFromBottom = $y; WidthPercent = $xPct }
}

function Send-AgentChatPaste {
    param(
        [string]$clientName,
        [bool]$newChat = $false
    )
    $script:LastPasteStatus = ""
    
    $procName = ""
    if ($script:ClientConfig -and $script:ClientConfig.profiles) {
        $profiles = $script:ClientConfig.profiles
        if ($profiles.PSObject.Properties[$clientName]) {
            $procName = $profiles.$clientName.process
        }
    }
    if ([string]::IsNullOrWhiteSpace($procName)) {
        if ($clientName -eq "Cursor") { $procName = "Cursor" }
        elseif ($clientName -eq "Antigravity") { $procName = "Antigravity" }
        elseif ($clientName -eq "Windsurf") { $procName = "Windsurf" }
        elseif ($clientName -eq "VS Code") { $procName = "Code" }
        elseif ($clientName -eq "Terminal") { $procName = "WindowsTerminal" }
        elseif ($clientName -eq "Codex" -or $clientName -eq "ChatGPT") { $procName = "ChatGPT" }
        elseif ($clientName -eq "DeepSeek") { $procName = "DeepSeek Harness" }
        elseif ($clientName -eq "Hermes") { $procName = "Hermes Agent" }
    }
    
    if ([string]::IsNullOrWhiteSpace($procName)) {
        $script:LastPasteStatus = "no process configured for $clientName"
        return $false
    }
    
    $focused = if ($script:HeadlessFocusShim) { $script:HeadlessFocusOk } else { [WinHelper]::FocusProcess($procName) }
    if (-not $focused) {
        $script:LastPasteStatus = "window not found ($procName)"
        return $false
    }
    
    if (-not $script:HeadlessSendKeysShim) { Start-Sleep -Milliseconds 250 }
    
    switch ($clientName) {
        "Cursor" {
            [void](Safe-SendKeys "{ESC}")
            Start-Sleep -Milliseconds 80
            if ($newChat) {
                [void](Safe-SendKeys "^+p")
                Start-Sleep -Milliseconds 400
                [void](Safe-SendKeys "Chat: New Chat")
                Start-Sleep -Milliseconds 220
                [void](Safe-SendKeys "{ENTER}")
                Start-Sleep -Milliseconds 500
                [void](Safe-SendKeys "{ESC}")
                Start-Sleep -Milliseconds 120
            }
            [void](Safe-SendKeys "^l")
            Start-Sleep -Milliseconds 350
            [void](Safe-SendKeys "^a")
            Start-Sleep -Milliseconds 80
            if (-not (Safe-SendKeys "^v{ENTER}")) { return $false }
            $script:LastPasteStatus = "ok"
            return $true
        }
        "Antigravity" {
            # Do not send blind ^+i (toggle can close an already-open pane or miss the input).
            # Focus the UIA Edit "Message" element inside the Antigravity HWND, fall back to ClickLowerComposer,
            # and fail closed with zero keystrokes if neither can be verified.
            $agFocused = Focus-AntigravityComposer -hwnd ([WinHelper]::LastHwnd)
            if (-not $agFocused) {
                $geom = Get-ClientComposerGeometry -ClientName "Antigravity" -DefaultYFromBottom 80 -DefaultWidthPercent 75
                $agFocused = if ($script:HeadlessClickShim) { $script:HeadlessClickCalls++; $script:HeadlessClickOk } else { [WinHelper]::ClickLowerComposer([WinHelper]::LastHwnd, $geom.YFromBottom, $geom.WidthPercent) }
            }
            if (-not $agFocused) {
                $script:LastPasteStatus = "prompt box not focused (unverified)"
                return $false
            }
            if ($newChat) {
                if (-not (Safe-SendKeys "^+l")) { return $false }
                if (-not $script:HeadlessSendKeysShim) {
                    Start-Sleep -Milliseconds 700
                    $reFocus = Focus-AntigravityComposer -hwnd ([WinHelper]::LastHwnd)
                    if (-not $reFocus) {
                        $geom = Get-ClientComposerGeometry -ClientName "Antigravity" -DefaultYFromBottom 80 -DefaultWidthPercent 75
                        $reFocus = if ($script:HeadlessClickShim) { $script:HeadlessClickCalls++; $script:HeadlessClickOk } else { [WinHelper]::ClickLowerComposer([WinHelper]::LastHwnd, $geom.YFromBottom, $geom.WidthPercent) }
                    }
                    if (-not $reFocus) {
                        $script:LastPasteStatus = "prompt box not focused after new chat (unverified)"
                        return $false
                    }
                }
            } else {
                if (-not $script:HeadlessSendKeysShim) { Start-Sleep -Milliseconds 150 }
            }
            if (-not (Safe-SendKeys "^v")) { return $false }
            if (-not $script:HeadlessSendKeysShim) { Start-Sleep -Milliseconds 150 }
            if (-not (Safe-SendKeys "{ENTER}")) { return $false }
            $script:LastPasteStatus = "ok"
            return $true
        }
        "Windsurf" {
            # Keystroke automation unverified on this PC: window focused above, but blind keystrokes skipped for safety.
            $script:LastPasteStatus = "manual paste required"
            return $false
        }
        "VS Code" {
            # Keystroke automation unverified on this PC: window focused above, but blind keystrokes skipped for safety.
            $script:LastPasteStatus = "manual paste required"
            return $false
        }
        "Terminal" {
            # Terminal / Shell: Blind keystroke injection forbidden for command safety.
            $script:LastPasteStatus = "manual paste required"
            return $false
        }
        "Codex" {
            # Electron window: the composer is not in the UI Automation tree.
            if ($newChat) {
                $script:LastPasteStatus = "new chat unverified for Codex"
                return $false
            }
            $geom = Get-ClientComposerGeometry -ClientName "Codex" -DefaultYFromBottom 110 -DefaultWidthPercent 50
            if (-not [WinHelper]::ClickLowerComposer([WinHelper]::LastHwnd, $geom.YFromBottom, $geom.WidthPercent)) {
                $script:LastPasteStatus = "click not verified: $([WinHelper]::LastError)"
                return $false
            }
            Start-Sleep -Milliseconds 200
            if (-not (Safe-SendKeys "^v")) { return $false }
            Start-Sleep -Milliseconds 150
            if (-not (Safe-SendKeys "{ENTER}")) { return $false }
            $script:LastPasteStatus = "ok"
            return $true
        }
        "DeepSeek" {
            $nc = Get-ClientNewChatConfig -ClientName "DeepSeek" -DefaultVia "uia" -DefaultKeys ""
            if ($newChat) {
                if ($nc.Via -eq "uia") {
                    $dshBefore = Get-DshSessionSnapshot -hwnd ([WinHelper]::LastHwnd)
                    if (-not $dshBefore.Ok) {
                        $script:LastPasteStatus = "new session not verified for DeepSeek (session list unavailable)"
                        return $false
                    }
                    # DSH treats New session from an already-blank session as a no-op, so that
                    # session is already a fresh chat; otherwise invoke the button and prove
                    # that the selected session identity changed.
                    if (-not (Test-DshBlankSessionSnapshot -Snapshot $dshBefore)) {
                        if (-not (Invoke-DshNewSessionButton -hwnd ([WinHelper]::LastHwnd))) {
                            $script:LastPasteStatus = "new session not verified for DeepSeek (New session button not found)"
                            return $false
                        }
                        if (-not (Wait-DshNewSessionReady -hwnd ([WinHelper]::LastHwnd) -Before $dshBefore)) {
                            $script:LastPasteStatus = "new session not verified for DeepSeek (selected session did not change)"
                            return $false
                        }
                    }
                } elseif ($nc.Via -eq "keys" -and -not [string]::IsNullOrWhiteSpace($nc.Keys)) {
                    $dshBefore = Get-DshSessionSnapshot -hwnd ([WinHelper]::LastHwnd)
                    if (-not $dshBefore.Ok) {
                        $script:LastPasteStatus = "new session not verified for DeepSeek (session list unavailable)"
                        return $false
                    }
                    if (-not (Test-DshBlankSessionSnapshot -Snapshot $dshBefore)) {
                        if (-not (Safe-SendKeys $nc.Keys)) { return $false }
                        if (-not $script:HeadlessSendKeysShim) {
                            Start-Sleep -Milliseconds 700
                            if (-not [WinHelper]::FocusProcess($procName)) {
                                $script:LastPasteStatus = "window lost after new session ($procName)"
                                return $false
                            }
                        }
                        if (-not (Wait-DshNewSessionReady -hwnd ([WinHelper]::LastHwnd) -Before $dshBefore)) {
                            $script:LastPasteStatus = "new session not verified for DeepSeek (selected session did not change)"
                            return $false
                        }
                    }
                } else {
                    $script:LastPasteStatus = "new chat unverified for DeepSeek"
                    return $false
                }
            }
            # DeepSeek Harness DOES expose its composer Edit in UI Automation (excluding sidebar "Search session names").
            # Focus it via UIA, verify HasKeyboardFocus, paste, verify prompt value before ENTER, and fail closed otherwise.
            $dshFocused = Focus-DeepSeekComposer -hwnd ([WinHelper]::LastHwnd)
            if (-not $dshFocused) {
                $script:LastPasteStatus = "composer not focused (unverified)"
                return $false
            }
            if (-not $script:HeadlessSendKeysShim) { Start-Sleep -Milliseconds 150 }
            if (-not (Safe-SendKeys "^v")) { return $false }
            if (-not $script:HeadlessSendKeysShim) { Start-Sleep -Milliseconds 150 }
            $pasteSentinel = if ($script:HeadlessPasteSentinel) { $script:HeadlessPasteSentinel } else { "" }
            if (-not (Test-DeepSeekComposerContains -Sentinel $pasteSentinel)) {
                $script:LastPasteStatus = "paste not verified in composer"
                return $false
            }
            if (-not (Safe-SendKeys "{ENTER}")) { return $false }
            $script:LastPasteStatus = if ($newChat) { "ok (new session)" } else { "ok" }
            return $true
        }
        "Hermes" {
            # Hermes Agent (MSIX desktop app): composer sits ~50px above bottom (distinct from DeepSeek's 110px).
            # App-declared new-session shortcut is Ctrl+N ("New session Ctrl N"). Fail closed if unverified.
            $nc = Get-ClientNewChatConfig -ClientName "Hermes" -DefaultVia "keys" -DefaultKeys "^n"
            if ($newChat) {
                if ($nc.Via -ne "keys" -or [string]::IsNullOrWhiteSpace($nc.Keys)) {
                    $script:LastPasteStatus = "new chat unverified for Hermes"
                    return $false
                }
                if (-not (Safe-SendKeys $nc.Keys)) { return $false }
                if (-not $script:HeadlessSendKeysShim) {
                    Start-Sleep -Milliseconds 700
                    if (-not [WinHelper]::FocusProcess($procName)) {
                        $script:LastPasteStatus = "window lost after new session ($procName)"
                        return $false
                    }
                }
            }
            $geom = Get-ClientComposerGeometry -ClientName "Hermes" -DefaultYFromBottom 50 -DefaultWidthPercent 50
            $clicked = if ($script:HeadlessClickShim) { $script:HeadlessClickCalls++; $script:HeadlessClickOk } else { [WinHelper]::ClickLowerComposer([WinHelper]::LastHwnd, $geom.YFromBottom, $geom.WidthPercent) }
            if (-not $clicked) {
                $script:LastPasteStatus = "click not verified: $([WinHelper]::LastError)"
                return $false
            }
            if (-not $script:HeadlessSendKeysShim) { Start-Sleep -Milliseconds 200 }
            if (-not (Safe-SendKeys "^v")) { return $false }
            if (-not $script:HeadlessSendKeysShim) { Start-Sleep -Milliseconds 150 }
            if (-not (Safe-SendKeys "{ENTER}")) { return $false }
            $script:LastPasteStatus = if ($newChat) { "ok (new session)" } else { "ok" }
            return $true
        }
        default {
            $script:LastPasteStatus = "unsupported client ($clientName)"
            return $false
        }
    }
}

function Send-CursorChatPaste {
    param([bool]$newChat = $false)
    $s1 = Get-Seat1Client
    return Send-AgentChatPaste -clientName $s1 -newChat $newChat
}

function Send-GeminiChatPaste {
    param([bool]$newChat = $false)
    $s2 = Get-Seat2Client
    return Send-AgentChatPaste -clientName $s2 -newChat $newChat
}

function Complete-KickoffNewChatOneShot {
    param([bool]$didNew)
    if (-not $didNew) { return }
    if ($chkNewChatKickoff -and $chkNewChatKickoff.IsChecked) {
        $chkNewChatKickoff.IsChecked = $false
    }
}

function Clear-FormInMemory {
    $script:ClosingSignoffsCompleted = $false
    $txtPrompt.Text = ""
    $txtAlignment.Text = ""
    if ($txtBugs) { $txtBugs.Text = "" }
    $txtHumanNotes.Text = "- Active steering notes."
    $cbCursorRole.SelectedIndex = 5
    $cbGeminiRole.SelectedIndex = 5
    if ($cbSeat3Role) { $cbSeat3Role.SelectedIndex = 5 }
    if ($cbSeat4Role) { $cbSeat4Role.SelectedIndex = 5 }
    Set-Phase "ready"
    $chkSignHuman.IsChecked = $false
    foreach ($slot in 1..4) {
        $sCb = Get-SeatSignCheck -Slot $slot
        if ($sCb) { $sCb.IsChecked = $false }
    }
    foreach ($cbH in @($chkSignHuman2, $chkSignHuman3, $chkSignHuman4)) {
        if ($cbH) { $cbH.IsChecked = $false }
    }
    $txtActiveTurn.Text = "Human (Lead)"
    $txtIssueNum.Text = ""
    $txtIssueTitle.Text = ""
    if ($chkNewChatKickoff) { $chkNewChatKickoff.IsChecked = $false }
    $script:FormDirty = $true
    Check-Safety
}

$btnApply.add_Click({
    Save-BlackboardContent
})

$btnCloseProject.add_Click({
    Invoke-CloseProjectWorkflow -promptConfirm $true
})

$btnReset.add_Click({
    Auto-ArchiveSnapshot
    Clear-FormInMemory
    $rbGo.IsChecked = $true
    $resetOk = Save-BlackboardContent -clearScratchpads
    if ($resetOk) {
        $txtStatus.Text = "Reset blackboard (Archived previous state to .ai/history)."
    } elseif ($txtStatus -and ($txtStatus.Text -notmatch '^Save skipped|^Board lease')) {
        $txtStatus.Text = "Reset failed: blackboard could not be cleared (check status message)."
    }
})

# Workflow Preset Handler
function Apply-SelectedWorkflowPreset {
    $script:SuppressPresetSync = $true
    try {
        $s1 = Get-Seat1Client
        $s2 = Get-Seat2Client
        $item = $cbPresets.SelectedItem
        $preset = if ($item -and $item.Tag) { [string]$item.Tag } elseif ($item) { [string]$item.Content } else { "Discuss" }

        switch -Regex ($preset) {
            "Hotfix"   { $script:EnabledPhases = @("implement","test","debrief") }
            "Docs"     { $script:EnabledPhases = @("discuss","implement","test","debrief") }
            "Refactor" { $script:EnabledPhases = @("discuss","plan","implement","review","test","debrief") }
            "RFC"      { $script:EnabledPhases = @("pitch","discuss","debrief") }
            default    { $script:EnabledPhases = @("pitch","discuss","plan","implement","review","test","debrief") }
        }
        $script:FormDirty = $true
        $txtStatus.Text = "Task preset applied: $preset. Roles were not changed. Enabled phases: $($script:EnabledPhases -join ', ')"
        Check-Safety
        Update-UiActiveTurn -keepOverride
    } finally {
        $script:SuppressPresetSync = $false
    }
}

function Invoke-AdoptFolderDialog {
    if (-not (Confirm-DiscardUnsavedEdits -actionName "adopting a folder")) { return }
    $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
    $fbd.Description = "Select a folder to adopt. An existing board is left unchanged."
    $fbd.ShowNewFolderButton = $true
    if ($fbd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $root = Get-ProjectRootFromTarget $fbd.SelectedPath
    $adoptWasLead = Test-ActiveClientIsLead
    $adoptBoardPath = Get-ProjectBoardPath $root
    $adoptWasMissing = -not (Test-Path -LiteralPath $adoptBoardPath)
    $result = Initialize-AdoptedBoard $root
    if (-not $result) { return }
    Register-Project -Path $root | Out-Null
    if ($adoptWasMissing -and $adoptWasLead) {
        [void](Save-LocalHumanIdentity -BoardPath $adoptBoardPath -ParticipantId 'human-1')
    }
    Set-ActiveBlackboardPath -targetPath (Get-ProjectBoardPath $root)
    if ($adoptWasMissing -and $adoptWasLead) {
        $adoptLock = Enable-LeadBoardLock -BoardPath $script:BlackboardPath
        if ($adoptLock.Ok) {
            Load-BlackboardIntoUI
            if ($txtStatus) { $txtStatus.Text = "Adopted folder ($result); Lead role locked to this PC's key." }
        } elseif ($txtStatus) {
            $txtStatus.Text = "Adopted folder ($result); Lead lock not created: $($adoptLock.Reason)"
        }
    } elseif ($txtStatus) { $txtStatus.Text = "Adopted folder ($result)." }
}

if ($btnAdoptFolder) { $btnAdoptFolder.add_Click({ Invoke-AdoptFolderDialog }) }
if ($btnSubmitObjectiveItem) { $btnSubmitObjectiveItem.add_Click({ Invoke-SubmitObjectiveItem }) }
if ($btnSubmitNoteItem) { $btnSubmitNoteItem.add_Click({ Invoke-SubmitNoteItem }) }
if ($txtNewNoteItem) {
    $txtNewNoteItem.add_KeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
            Invoke-SubmitNoteItem
            $e.Handled = $true
        }
    })
}
if ($txtNewObjectiveItem) {
    $txtNewObjectiveItem.add_KeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
            Invoke-SubmitObjectiveItem
            $e.Handled = $true
        }
    })
}
if ($btnPromoteCode) { $btnPromoteCode.add_Click({ Invoke-PromoteItemCode }) }
if ($btnDemoteCode) { $btnDemoteCode.add_Click({ Invoke-DemoteItemCode }) }
Register-ItemCodeClick $rtbCursorLast
Register-ItemCodeClick $rtbGeminiLast
if ($cbPresets) {
    $cbPresets.add_SelectionChanged({
        if (-not $script:SuppressPresetSync) {
            Apply-SelectedWorkflowPreset
        }
    })
}

if ($btnApplyPreset) {
    $btnApplyPreset.add_Click({ Apply-SelectedWorkflowPreset })
}

# Kickoff Prompt Target & Button Handlers
function Step-KickoffAutoSwitch {
    if (-not $chkAutoSwitchSeat -or -not $chkAutoSwitchSeat.IsChecked -or -not $cbKickoffTarget) { return }
    $aiCount = Get-SelectedAiCount
    if ($aiCount -le 1) { return }
    $curTag = if ($cbKickoffTarget.SelectedItem -and $cbKickoffTarget.SelectedItem.Tag) { [string]$cbKickoffTarget.SelectedItem.Tag } else { "" }
    if ($curTag -eq "Both" -or $curTag -eq "All") { return }
    $curIdx = $cbKickoffTarget.SelectedIndex
    if ($curIdx -ge 0 -and $curIdx -lt $aiCount) {
        $cbKickoffTarget.SelectedIndex = ($curIdx + 1) % $aiCount
    }
}

function Invoke-CopyKickoffPrompt {
    if ($script:DiskScriptIsNewer) {
        if ($txtStatus) { $txtStatus.Text = "🔒 Controller script on disk is newer. Please click 'Relaunch' before prompting." }
        [System.Windows.MessageBox]::Show("scripts/blackboard-ui.ps1 has been updated on disk.`n`nPrompt dispatching is locked until the controller is relaunched.", "Relaunch Required", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
        return
    }
    if (Test-DualImplementBlocked) { return }
    try {
        Save-BlackboardContent
        $aiCount = Get-SelectedAiCount
        $target = if ($cbKickoffTarget -and $cbKickoffTarget.SelectedItem) {
            $item = $cbKickoffTarget.SelectedItem
            if ($item.Tag) { [string]$item.Tag } else { [string]$item.Content }
        } else { "Both" }

        if ($target -match '^Seat([1-4])$') {
            $slot = [int]$Matches[1]
            if ($slot -gt $aiCount) {
                $txtStatus.Text = "Seat $slot is inactive (aiCount=$aiCount). No kickoff."
                return
            }
            $sName = Get-SeatClientBySlot -Slot $slot
            $sRoleCb = Get-SeatRoleCombo -Slot $slot
            $sRole = if ($sRoleCb) { [string]$sRoleCb.Text } else { "idle" }
            if (Test-RoleNone $sRole) {
                $txtStatus.Text = "Seat $slot role is none. No kickoff."
                return
            }
            $kPrompt = Get-KickoffPromptForAgent -agentName $sName -role $sRole -seatId "seat$slot"
            Safe-SetClipboard $kPrompt
            Add-SeatStat -seat $sName -field "promptsCopied"
            $txtStatus.Text = "📋 Copied $sName Kickoff Prompt ($sRole) to clipboard."
            Step-KickoffAutoSwitch
        } else {
            $parts = @()
            for ($slot = 1; $slot -le $aiCount; $slot++) {
                $sName = Get-SeatClientBySlot -Slot $slot
                $sRoleCb = Get-SeatRoleCombo -Slot $slot
                $sRole = if ($sRoleCb) { [string]$sRoleCb.Text } else { "idle" }
                if (Test-RoleNone $sRole) { continue }
                $pAgent = Get-KickoffPromptForAgent -agentName $sName -role $sRole -seatId "seat$slot"
                $parts += "=== [$($sName.ToUpper()) KICKOFF PROMPT] ===" + [Environment]::NewLine + $pAgent
                Add-SeatStat -seat $sName -field "promptsCopied"
            }
            if ($parts.Count -eq 0) {
                $txtStatus.Text = "All active AI seats are none. No kickoff."
                return
            }
            Safe-SetClipboard ($parts -join ([Environment]::NewLine + [Environment]::NewLine))
            $txtStatus.Text = "Copied kickoff for occupied seats only."
        }
    } catch { $txtStatus.Text = "Error copying kickoff prompt: $_" }
}

function Invoke-SendKickoffPrompt {
    if ($script:DiskScriptIsNewer) {
        if ($txtStatus) { $txtStatus.Text = "🔒 Controller script on disk is newer. Please click 'Relaunch' before prompting." }
        [System.Windows.MessageBox]::Show("scripts/blackboard-ui.ps1 has been updated on disk.`n`nPrompt dispatching is locked until the controller is relaunched.", "Relaunch Required", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
        return
    }
    if (Test-DualImplementBlocked) { return }
    try {
        Save-BlackboardContent
        $s1 = Get-Seat1Client
        $s2 = Get-Seat2Client
        $doNew = [bool]($chkNewChatKickoff -and $chkNewChatKickoff.IsChecked)
        $target = if ($cbKickoffTarget -and $cbKickoffTarget.SelectedItem) {
            $item = $cbKickoffTarget.SelectedItem
            if ($item.Tag) { [string]$item.Tag } else { [string]$item.Content }
        } else { "Both" }

        if ($chkDryRunKickoff -and $chkDryRunKickoff.IsChecked) {
            $newNote = if ($doNew) { "New Chat armed" } else { "New Chat off" }
            $txtStatus.Text = "Dry run: target $target ($s1 / $s2), $newNote. No prompt copied or sent."
            return
        }

        switch -Regex ($target) {
            "Seat1" {
                if (Test-RoleNone $cbCursorRole.Text) {
                    $txtStatus.Text = "Seat 1 role is none. No kickoff."
                    return
                }
                $pAgent1 = Get-KickoffPromptForAgent -agentName $s1 -role $cbCursorRole.Text -seatId "seat1"
                if (-not (Safe-SetClipboard $pAgent1)) {
                    $txtStatus.Text = "⚠️ Failed to copy $s1 Kickoff to clipboard ($script:LastPasteStatus). Send aborted."
                    return
                }
                Add-SeatStat -seat $s1 -field "promptsCopied"
                if (Send-AgentChatPaste -clientName $s1 -newChat $doNew) {
                    Add-SeatStat -seat $s1 -field "runs"
                    Complete-KickoffNewChatOneShot -didNew $doNew
                    $chatNote = if ($doNew) { " (New Chat, then off)" } else { "" }
                    $txtStatus.Text = "Verified send for $s1$chatNote. Prompt is on the clipboard."
                } else {
                    $why = if ($script:LastPasteStatus) { $script:LastPasteStatus } else { "IDE window not found" }
                    $txtStatus.Text = if ($doNew) { "⚠️ No new $s1 chat was confirmed ($why); kickoff was not sent and New Chat remains armed." } else { "📋 Copied $s1 Kickoff to clipboard ($why). Focus $s1 and paste." }
                }
                Step-KickoffAutoSwitch
            }
            "Seat2" {
                if (Test-RoleNone $cbGeminiRole.Text) {
                    $txtStatus.Text = "Seat 2 role is none. No kickoff."
                    return
                }
                $pAgent2 = Get-KickoffPromptForAgent -agentName $s2 -role $cbGeminiRole.Text -seatId "seat2"
                if (-not (Safe-SetClipboard $pAgent2)) {
                    $txtStatus.Text = "⚠️ Failed to copy $s2 Kickoff to clipboard ($script:LastPasteStatus). Send aborted."
                    return
                }
                Add-SeatStat -seat $s2 -field "promptsCopied"
                if (Send-AgentChatPaste -clientName $s2 -newChat $doNew) {
                    Add-SeatStat -seat $s2 -field "runs"
                    Complete-KickoffNewChatOneShot -didNew $doNew
                    $chatNote = if ($doNew) { " (New Chat, then off)" } else { "" }
                    $txtStatus.Text = "Verified send for $s2$chatNote. Prompt is on the clipboard."
                } else {
                    $why = if ($script:LastPasteStatus) { $script:LastPasteStatus } else { "IDE window not found" }
                    $txtStatus.Text = if ($doNew) { "⚠️ No new $s2 chat was confirmed ($why); kickoff was not sent and New Chat remains armed." } else { "📋 Copied $s2 Kickoff to clipboard ($why). Focus $s2 and paste." }
                }
                Step-KickoffAutoSwitch
            }
            default {
                $skip1 = Test-RoleNone $cbCursorRole.Text
                $skip2 = Test-RoleNone $cbGeminiRole.Text
                if ($skip1 -and $skip2) {
                    $txtStatus.Text = "Both AI seats are none. No kickoff."
                    return
                }
                $pAgent1 = ""
                $pAgent2 = ""
                if (-not $skip1) {
                    $pAgent1 = Get-KickoffPromptForAgent -agentName $s1 -role $cbCursorRole.Text -seatId "seat1"
                    Add-SeatStat -seat $s1 -field "promptsCopied"
                }
                if (-not $skip2) {
                    $pAgent2 = Get-KickoffPromptForAgent -agentName $s2 -role $cbGeminiRole.Text -seatId "seat2"
                    Add-SeatStat -seat $s2 -field "promptsCopied"
                }

                $cFocused = $false
                $gFocused = $false
                $cWhy = ""
                $gWhy = ""
                if (-not $skip1) {
                    if (Safe-SetClipboard $pAgent1) {
                        $cFocused = Send-AgentChatPaste -clientName $s1 -newChat $doNew
                        if ($cFocused) { Add-SeatStat -seat $s1 -field "runs" }
                    }
                    $cWhy = $script:LastPasteStatus
                    if (-not $skip2) { Start-Sleep -Milliseconds 600 }
                }
                if (-not $skip2) {
                    if (Safe-SetClipboard $pAgent2) {
                        $gFocused = Send-AgentChatPaste -clientName $s2 -newChat $doNew
                        if ($gFocused) { Add-SeatStat -seat $s2 -field "runs" }
                    }
                    $gWhy = $script:LastPasteStatus
                }

                $bothNewOk = ($skip1 -or $cFocused) -and ($skip2 -or $gFocused)
                if ($bothNewOk) {
                    Complete-KickoffNewChatOneShot -didNew $doNew
                }
                if ($cFocused -and $gFocused) {
                    $chatNote = if ($doNew) { " (New Chat one-shot, now off)" } else { "" }
                    $txtStatus.Text = "Kicked off occupied seats $s1 and $s2.$chatNote"
                } elseif ($cFocused -or ($skip2 -and $cFocused)) {
                    $detail = if (-not $skip2 -and $gWhy) { " ($s2 skipped: $gWhy)" } else { "" }
                    $txtStatus.Text = "Kicked off $s1.$detail"
                } elseif ($gFocused) {
                    $detail = if (-not $skip1 -and $cWhy) { " ($s1 skipped: $cWhy)" } else { "" }
                    $txtStatus.Text = "Kicked off $s2.$detail"
                } else {
                    $clip = @()
                    if (-not $skip1) { $clip += "=== [$($s1.ToUpper()) KICKOFF PROMPT] ===" + [Environment]::NewLine + $pAgent1 }
                    if (-not $skip2) { $clip += "=== [$($s2.ToUpper()) KICKOFF PROMPT] ===" + [Environment]::NewLine + $pAgent2 }
                    [void](Safe-SetClipboard ($clip -join ([Environment]::NewLine + [Environment]::NewLine)))
                    $reasons = @()
                    if (-not $skip1 -and $cWhy) { $reasons += "$s1`: $cWhy" }
                    if (-not $skip2 -and $gWhy) { $reasons += "$s2`: $gWhy" }
                    $whyText = if ($reasons.Count -gt 0) { " (" + ($reasons -join "; ") + ")" } else { "" }
                    $txtStatus.Text = "Copied kickoff for occupied seats$whyText. Focus the IDE to paste."
                }
            }
        }
    } catch { $txtStatus.Text = "Error during kickoff: $_" }
}

if ($btnCopyKickoffPrompt) { $btnCopyKickoffPrompt.add_Click({ Invoke-CopyKickoffPrompt }) }
if ($btnSendKickoffPrompt) { $btnSendKickoffPrompt.add_Click({ Invoke-SendKickoffPrompt }) }
if ($btnStats) { $btnStats.add_Click({ Show-StatsWindow }) }
if ($cbKickoffTarget) { $cbKickoffTarget.add_SelectionChanged({ Update-KickoffButtonTooltips }) }

$btnOpenHistory.add_Click({
    try {
        Start-Process -FilePath "explorer.exe" -ArgumentList $script:HistoryDir
    } catch {}
})

$btnFetchIssue.add_Click({
    $num = $txtIssueNum.Text.Trim()
    if ($num) {
        $txtStatus.Text = "Fetching issue #" + $num + " via gh CLI..."
        try {
            $targetRepo = Get-TargetGitHubRepo
            $ghArgs = @("issue", "view", $num, "--json", "title,state,labels")
            if ($targetRepo) { $ghArgs += @("--repo", $targetRepo) }
            $json = & gh @ghArgs 2>$null | ConvertFrom-Json
            if ($json) {
                $labels = ($json.labels | ForEach-Object { $_.name }) -join ", "
                $txtIssueTitle.Text = $json.title + " [" + $json.state + "] (" + $labels + ")"
                $txtStatus.Text = "Fetched issue #" + $num + ": " + $json.title
            } else {
                $txtIssueTitle.Text = "Issue #" + $num + " not found"
            }
        } catch {
            $txtIssueTitle.Text = "gh CLI lookup failed"
        }
    }
})

$btnNewIssue.add_Click({
    try {
        $title = [Microsoft.VisualBasic.Interaction]::InputBox("Enter GitHub Issue Title:", "Create Issue", "[agent] ")
        if ($title) {
            $body = $txtPrompt.Text
            if ($txtAlignment -and $txtAlignment.SelectionLength -gt 0) { $body = $txtAlignment.SelectedText }
            try {
                $targetRepo = Get-TargetGitHubRepo
                $ghArgs = @("issue", "create", "--title", $title, "--body", $body, "--label", "agent-owned")
                if ($targetRepo) { $ghArgs += @("--repo", $targetRepo) }
                $createdUrl = & gh @ghArgs
                if ($createdUrl) {
                    $issueNo = ($createdUrl -split "/")[-1]
                    $txtIssueNum.Text = $issueNo
                    $txtIssueTitle.Text = "$title [OPEN]"
                    $txtStatus.Text = "Created issue #" + $issueNo + ": " + $createdUrl
                    Save-BlackboardContent
                }
            } catch {
                [System.Windows.MessageBox]::Show("Failed to create issue via gh CLI: $_", "Error", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error)
            }
        }
    } catch {}
})

function Trigger-AgentReprompt {
    param([string]$target)

    if ($script:DiskScriptIsNewer) {
        if ($txtStatus) { $txtStatus.Text = "🔒 Controller script on disk is newer. Please click 'Relaunch' before prompting." }
        [System.Windows.MessageBox]::Show("scripts/blackboard-ui.ps1 has been updated on disk.`n`nPrompt dispatching is locked until the controller is relaunched.", "Relaunch Required", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
        return
    }
    if (Test-DualImplementBlocked) { return }

    try {
        Save-BlackboardContent
        $s1 = Get-Seat1Client
        $s2 = Get-Seat2Client
        $pAgent1 = Get-RepromptPromptForAgent -agentName $s1 -role $cbCursorRole.Text -seatId "seat1"
        $pAgent2 = Get-RepromptPromptForAgent -agentName $s2 -role $cbGeminiRole.Text -seatId "seat2"
        $cFocused = $false
        $gFocused = $false
        $cWhy = ""
        $gWhy = ""

        if ($target -eq "Seat1" -or $target -eq "Cursor" -or $target -eq "Both") {
            if (Safe-SetClipboard $pAgent1) {
                Add-SeatStat -seat $s1 -field "promptsCopied"
                if (Send-AgentChatPaste -clientName $s1 -newChat $false) {
                    $cFocused = $true
                }
            }
            $cWhy = $script:LastPasteStatus
        }
        if ($target -eq "Both") {
            Start-Sleep -Milliseconds 600
        }
        if ($target -eq "Seat2" -or $target -eq "Gemini" -or $target -eq "Both") {
            if (Safe-SetClipboard $pAgent2) {
                Add-SeatStat -seat $s2 -field "promptsCopied"
                if (Send-AgentChatPaste -clientName $s2 -newChat $false) {
                    $gFocused = $true
                }
            }
            $gWhy = $script:LastPasteStatus
        }

        if ($cFocused -and $gFocused) {
            $txtStatus.Text = "⚡ Re-prompted $s1 & $s2 (role-aware)."
        } elseif ($target -eq "Both" -and $cFocused) {
            [void](Safe-SetClipboard $pAgent2)
            $why = if ($gWhy) { $gWhy } else { "$s2 not found" }
            $txtStatus.Text = "⚡ Re-prompted $s1. $s2 prompt copied ($why)."
        } elseif ($target -eq "Both" -and $gFocused) {
            [void](Safe-SetClipboard $pAgent1)
            $why = if ($cWhy) { $cWhy } else { "$s1 not found" }
            $txtStatus.Text = "⚡ Re-prompted $s2. $s1 prompt copied ($why)."
        } elseif ($cFocused -or $gFocused) {
            $who = if ($cFocused) { $s1 } else { $s2 }
            $txtStatus.Text = "⚡ Re-prompted $who (role-aware)."
        } else {
            if ($target -eq "Seat1" -or $target -eq "Cursor") { [void](Safe-SetClipboard $pAgent1) }
            elseif ($target -eq "Seat2" -or $target -eq "Gemini") { [void](Safe-SetClipboard $pAgent2) }
            else { [void](Safe-SetClipboard ("=== [$($s1.ToUpper())] ===" + [Environment]::NewLine + $pAgent1 + [Environment]::NewLine + [Environment]::NewLine + "=== [$($s2.ToUpper())] ===" + [Environment]::NewLine + $pAgent2)) }
            $why = if ($target -eq "Seat1" -or $target -eq "Cursor") { $cWhy } elseif ($target -eq "Seat2" -or $target -eq "Gemini") { $gWhy } else { "$s1`: $cWhy; $s2`: $gWhy" }
            $txtStatus.Text = "📋 Copied re-prompt ($why). Focus IDE to paste."
        }
    } catch { $txtStatus.Text = "Error during re-prompt: $_" }
}

function Trigger-CompareNotesReprompt {
    if ($script:DiskScriptIsNewer) {
        if ($txtStatus) { $txtStatus.Text = "🔒 Controller script on disk is newer. Please click 'Relaunch' before prompting." }
        [System.Windows.MessageBox]::Show("scripts/blackboard-ui.ps1 has been updated on disk.`n`nPrompt dispatching is locked until the controller is relaunched.", "Relaunch Required", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
        return
    }
    if (Test-DualImplementBlocked) { return }
    try {
        Save-BlackboardContent
        Show-CompareTurnsViewer
        $s1 = Get-Seat1Client
        $s2 = Get-Seat2Client
        $compareDirective = "Read $script:BlackboardPath again. Compare notes with the other agent's scratchpad: identify agreements, highlight key differences, and synthesize recommendations without replacing the Objective or Alignment. End your note with `- **Agreed**: <decision>` sentences, or a single `- **Agree**` if the other note is already right."
        $pAgent1 = Get-RepromptPromptForAgent -agentName $s1 -role $cbCursorRole.Text -seatId "seat1" -customDirective $compareDirective
        $pAgent2 = Get-RepromptPromptForAgent -agentName $s2 -role $cbGeminiRole.Text -seatId "seat2" -customDirective $compareDirective

        Safe-SetClipboard $pAgent1
        $cFocused = Send-AgentChatPaste -clientName $s1 -newChat $false
        Start-Sleep -Milliseconds 600

        Safe-SetClipboard $pAgent2
        $gFocused = Send-AgentChatPaste -clientName $s2 -newChat $false

        if ($cFocused -and $gFocused) {
            $txtStatus.Text = "⚖️ Compare Notes prompt dispatched to $s1 & $s2."
        } elseif ($cFocused) {
            Safe-SetClipboard $pAgent2
            $txtStatus.Text = "⚖️ Compare Notes sent to $s1. $s2 prompt copied ($s2 window not found)."
        } elseif ($gFocused) {
            Safe-SetClipboard $pAgent1
            $txtStatus.Text = "⚖️ Compare Notes sent to $s2. $s1 prompt copied ($s1 window not found)."
        } else {
            Safe-SetClipboard ("=== [$($s1.ToUpper()) COMPARE NOTES] ===" + [Environment]::NewLine + $pAgent1 + [Environment]::NewLine + [Environment]::NewLine + "=== [$($s2.ToUpper()) COMPARE NOTES] ===" + [Environment]::NewLine + $pAgent2)
            $txtStatus.Text = "⚖️ Copied Compare Notes prompts to clipboard (no IDE window focused)."
        }
    } catch { $txtStatus.Text = "Error dispatching Compare Notes: $_" }
}

$btnRepromptCursor.add_Click({ Trigger-AgentReprompt -target "Cursor" })
$btnRepromptGemini.add_Click({ Trigger-AgentReprompt -target "Gemini" })
$btnRepromptBoth.add_Click({ Trigger-AgentReprompt -target "Both" })
if ($btnCompareNotes) {
    $btnCompareNotes.add_Click({ Trigger-CompareNotesReprompt })
}

function Invoke-ControllerRelaunch {
    param([switch]$force)
    if (-not $force -and (Test-RelaunchScriptLocked)) {
        [System.Windows.MessageBox]::Show("An AI is actively updating the controller's code.`n`nPlease wait until the update finishes before relaunching.", "Relaunch Locked", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information)
        return
    }
    if (-not $force -and $script:FormDirty) {
        if (-not (Test-ActiveClientIsLead)) {
            if ($txtStatus) { $txtStatus.Text = "Read-only client identity: relaunching without saving shared board." }
        } else {
            $res = [System.Windows.MessageBox]::Show("You have unsaved changes in the Blackboard UI.`n`nDo you want to save before relaunching?`n`nYes = Save & Relaunch`nNo = Discard & Relaunch`nCancel = Stay here", "Unsaved Changes", [System.Windows.MessageBoxButton]::YesNoCancel, [System.Windows.MessageBoxImage]::Warning)
            if ($res -eq [System.Windows.MessageBoxResult]::Cancel) { return }
            if ($res -eq [System.Windows.MessageBoxResult]::Yes) { Save-BlackboardContent }
        }
    }
    
    $targetScript = if ($PSCommandPath) { $PSCommandPath } else { Join-Path $PSScriptRoot "blackboard-ui.ps1" }
    $psExe = if (Get-Command pwsh.exe -ErrorAction SilentlyContinue) { "pwsh.exe" } else { "powershell.exe" }
    $txtStatus.Text = "Relaunching controller..."
    $relaunchArgs = "-STA -NoProfile -ExecutionPolicy Bypass -File `"$targetScript`""
    if ($script:RepoRoot -and -not (Test-SameFullPath $script:RepoRoot $script:ControllerRoot)) {
        $relaunchArgs += " -TargetRepo `"$script:RepoRoot`""
    }
    Start-Process $psExe -ArgumentList $relaunchArgs -WorkingDirectory $script:ControllerRoot
    Start-Sleep -Milliseconds 250
    $window.Close()
}

function Invoke-ControllerUpdate {
    if (-not (Test-ActiveClientIsLead)) {
        if ($txtStatus) { $txtStatus.Text = "Read-only: only Human (Lead) may pull controller updates." }
        return
    }
    if ($script:FormDirty) {
        $res = [System.Windows.MessageBox]::Show("You have unsaved changes in the Blackboard UI.`n`nDo you want to save before checking for updates?`n`nYes = Save & Check`nNo = Discard & Check`nCancel = Abort", "Unsaved Changes", [System.Windows.MessageBoxButton]::YesNoCancel, [System.Windows.MessageBoxImage]::Warning)
        if ($res -eq [System.Windows.MessageBoxResult]::Cancel) { return }
        if ($res -eq [System.Windows.MessageBoxResult]::Yes) { Save-BlackboardContent }
    }

    $txtStatus.Text = "Checking online GitHub (origin/main) for controller updates..."
    try {
        git -C $script:ControllerRoot fetch origin main --quiet 2>$null
        if ($LASTEXITCODE -ne 0) {
            $txtStatus.Text = "Could not reach online GitHub (fetch failed / offline)."
            [System.Windows.MessageBox]::Show("Could not reach online GitHub (origin/main). Please check your network connection.", "Update Check Failed", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
            return
        }
        
        $localDirty = git -C $script:ControllerRoot status --porcelain scripts/blackboard-ui.ps1 2>$null
        if ($localDirty) {
            $dirtyWarn = [System.Windows.MessageBox]::Show("Warning: You have uncommitted local modifications in 'scripts/blackboard-ui.ps1'.`n`nRunning git pull may overwrite or conflict with your local edits.`n`nProceed with git pull anyway?", "Uncommitted Script Changes", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
            if ($dirtyWarn -ne [System.Windows.MessageBoxResult]::Yes) {
                $txtStatus.Text = "Update aborted: local modifications detected in scripts/blackboard-ui.ps1."
                return
            }
        }

        # Check if upstream commits exist behind current HEAD for controller
        $behindCount = 0
        $behindStr = git -C $script:ControllerRoot rev-list --count 'HEAD..origin/main' -- scripts/blackboard-ui.ps1 2>$null
        if ($LASTEXITCODE -eq 0 -and $behindStr) {
            $behindCount = [int]$behindStr
        }

        # Check if scripts/blackboard-ui.ps1 has diff against upstream
        $diffOut = git -C $script:ControllerRoot diff --stat 'HEAD..origin/main' -- scripts/blackboard-ui.ps1 2>$null

        if ($behindCount -eq 0 -or -not $diffOut) {
            $txtStatus.Text = "Controller is up-to-date with online GitHub ($script:AppVersion)."
            $btnUpdateController.Content = "🔄 Update App"
            $btnUpdateController.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#313244")
            $btnUpdateController.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#89B4FA")
            $btnUpdateController.FontWeight = [System.Windows.FontWeights]::SemiBold
            [System.Windows.MessageBox]::Show("Blackboard Controller is already up-to-date with online GitHub ($script:AppVersion).", "Controller Up-To-Date", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information)
            return
        }

        $confirm = [System.Windows.MessageBox]::Show("A newer version of the Blackboard Controller is available on online GitHub ($behindCount commit(s) ahead)!`n`nPull the latest changes and relaunch now?", "Update Available", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Question)
        if ($confirm -eq [System.Windows.MessageBoxResult]::Yes) {
            $txtStatus.Text = "Pulling latest changes from online GitHub..."
            git -C $script:ControllerRoot pull --ff-only origin main
            if ($LASTEXITCODE -ne 0) {
                $txtStatus.Text = "Error: git pull --ff-only failed with exit code $LASTEXITCODE. Relaunch cancelled."
                [System.Windows.MessageBox]::Show("git pull --ff-only encountered an issue (divergent history or merge conflict). Please resolve git state manually.", "Pull Failed", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error)
                return
            }
            $txtStatus.Text = "Updated to latest from online GitHub! Relaunching..."
            Invoke-ControllerRelaunch -force
        } else {
            $txtStatus.Text = "Update deferred."
        }
    } catch {
        $txtStatus.Text = "Update check failed: $_"
    }
}

function Start-StartupUpdateCheck {
    [System.Threading.Tasks.Task]::Run([Action]{
        try {
            git -C $script:ControllerRoot fetch origin main --quiet 2>$null
            if ($LASTEXITCODE -ne 0) { return }

            $behindCount = 0
            $behindStr = git -C $script:ControllerRoot rev-list --count 'HEAD..origin/main' -- scripts/blackboard-ui.ps1 2>$null
            if ($LASTEXITCODE -eq 0 -and $behindStr) {
                $behindCount = [int]$behindStr
            }

            $diffOut = git -C $script:ControllerRoot diff --stat 'HEAD..origin/main' -- scripts/blackboard-ui.ps1 2>$null
            $hasUpdate = ($behindCount -gt 0 -and $diffOut)

            $window.Dispatcher.Invoke([Action]{
                if ($hasUpdate) {
                    $btnUpdateController.Content = "🔔 Update Available!"
                    $btnUpdateController.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
                    $btnUpdateController.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
                    $btnUpdateController.FontWeight = [System.Windows.FontWeights]::Bold
                    $btnUpdateController.ToolTip = "Online GitHub has a newer controller ($behindCount commit(s) ahead). Click to pull and relaunch."
                    $txtStatus.Text = "🔔 Update available on online GitHub ($behindCount controller commit(s) ahead). Click 'Update Available' to pull and relaunch."
                }
            })
        } catch {}
    }) | Out-Null
}

$btnRelaunch.add_Click({ Invoke-ControllerRelaunch })
$btnUpdateController.add_Click({ Invoke-ControllerUpdate })

$script:LastReadBlackboardText = ""
$script:LastLoadedAlignment = ""
$script:AlignmentBaselineSet = $false
$script:LastLoadedObjective = ""
$script:ObjectiveBaselineSet = $false
$script:LastLoadedBugs = ""
$script:BugsBaselineSet = $false
$script:LastLoadedHumanNotes = ""
$script:HumanNotesBaselineSet = $false
$script:LastCursorPad = $null
$script:LastGeminiPad = $null
$script:ActiveTurnOverride = $null
$script:TurnCueExpiresAt = $null
$script:SuppressTurnReset = $false
$script:SuppressFormDirty = $false
$script:FormDirty = $false

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(2)
$timer.add_Tick({
    if (Test-Path $script:ScriptFilePath) {
        try {
            $diskTime = (Get-Item $script:ScriptFilePath).LastWriteTime
            $scriptChangedOnDisk = $false
            if ($diskTime -gt $script:LoadedScriptWriteTime) {
                $diskHash = try { (Get-FileHash -LiteralPath $script:ScriptFilePath -Algorithm SHA256).Hash } catch { "" }
                if ($script:LoadedScriptHash -and $diskHash -and ($diskHash -eq $script:LoadedScriptHash)) {
                    # Timestamp touch without byte change; do not latch prompt lock.
                    $script:LoadedScriptWriteTime = $diskTime
                } else {
                    $scriptChangedOnDisk = $true
                }
            }
            if ($scriptChangedOnDisk) {
                $script:DiskScriptIsNewer = $true
                if ($diskTime -ne $script:NewerScriptWriteTime) {
                    $script:NewerScriptWriteTime = $diskTime
                    $script:NewerScriptSinceUtc = [DateTime]::UtcNow
                }

                $aiActivelyUpdating = Test-RelaunchScriptLocked

                Update-PromptButtonsLockState -locked $true

                if ($btnRelaunch) {
                    if ($aiActivelyUpdating) {
                        $btnRelaunch.IsEnabled = $false
                        $btnRelaunch.Content = "🔒 Relaunch (AI Updating Code)"
                        $btnRelaunch.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#45475A")
                        $btnRelaunch.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6ADC8")
                        $btnRelaunch.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#313244")
                        $btnRelaunch.BorderThickness = New-Object System.Windows.Thickness(1)
                        $btnRelaunch.FontWeight = [System.Windows.FontWeights]::SemiBold
                        $btnRelaunch.ToolTip = "scripts/blackboard-ui.ps1 is actively being updated by an AI. Relaunch will unlock when write activity settles."
                    } else {
                        $btnRelaunch.IsEnabled = (Test-RelaunchButtonAllowed)
                        $script:RelaunchFlashToggle = -not $script:RelaunchFlashToggle
                        $flashBg = if ($script:RelaunchFlashToggle) { "#F9E2AF" } else { "#FAB387" }
                        $flashBorder = if ($script:RelaunchFlashToggle) { "#FAB387" } else { "#F9E2AF" }
                        $btnRelaunch.Content = "⏭️ Relaunch is needed"
                        $btnRelaunch.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($flashBg)
                        $btnRelaunch.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#11111B")
                        $btnRelaunch.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($flashBorder)
                        $btnRelaunch.BorderThickness = New-Object System.Windows.Thickness(2)
                        $btnRelaunch.FontWeight = [System.Windows.FontWeights]::Bold
                        $btnRelaunch.ToolTip = "scripts/blackboard-ui.ps1 on disk is newer ($($diskTime.ToString('HH:mm:ss'))). Click to relaunch controller."
                    }
                }
            } else {
                $script:NewerScriptSinceUtc = $null
                if ($script:DiskScriptIsNewer) {
                    $script:DiskScriptIsNewer = $false
                    Update-PromptButtonsLockState -locked $false
                    if ($btnRelaunch) {
                        $btnRelaunch.IsEnabled = (Test-RelaunchButtonAllowed)
                        $btnRelaunch.Content = "⏭️ Relaunch"
                        $btnRelaunch.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#313244")
                        $btnRelaunch.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#CDD6F4")
                        $btnRelaunch.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#45475A")
                        $btnRelaunch.BorderThickness = New-Object System.Windows.Thickness(1)
                        $btnRelaunch.FontWeight = [System.Windows.FontWeights]::Normal
                        $btnRelaunch.ToolTip = "Restart Blackboard UI to pick up code changes or reset state"
                    }
                }
            }
        } catch {}
    }
    Update-GitStatusSummary
    if ($badgeTurn) {
        if ($script:TurnCueExpiresAt -and [DateTime]::UtcNow -lt $script:TurnCueExpiresAt) {
            $badgeTurn.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
            $badgeTurn.BorderThickness = New-Object System.Windows.Thickness(2)
        } else {
            $badgeTurn.BorderThickness = New-Object System.Windows.Thickness(0)
            $badgeTurn.BorderBrush = $null
        }
    }
    if (Test-Path $script:BlackboardPath) {
        try {
            $text = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
            if ($text -ne $script:LastReadBlackboardText) {
                if ($script:FormDirty) {
                    $script:IncomingDiskChange = $true
                    if ($txtStatus) { $txtStatus.Text = "⚠️ Newer changes on disk while form is dirty — press F5/Refresh to reload." }
                } else {
                    $script:IncomingDiskChange = $false
                }
                $script:LastReadBlackboardText = $text
                Load-BlackboardIntoUI -fromTimer
            } elseif ($script:PendingAutoPromote) {
                [void](Invoke-ScopedAlignmentAutoPromote -BoardPath $script:BlackboardPath)
            }
            Update-BlackboardViewer
        } catch {}
    }
    # The join-request sidecar changes without touching blackboard.md; poll it on every timer tick so the Lead sees arrivals.
    Poll-JoinRequestsUi
    # Human proposals are another sidecar that can change without a board edit.
    Poll-HumanProposalUi
})
$timer.Start()

function Load-BlackboardIntoUI {
    param([switch]$fromTimer)
    if (Test-Path $script:BlackboardPath) {
        $script:SuppressTurnReset = $true
        $script:SuppressFormDirty = $true
        $script:SuppressPhaseAutoAdvance = $true
        $script:NewSignoffDuringLoad = $false
        try {
            $raw = [System.IO.File]::ReadAllText($script:BlackboardPath, [System.Text.Encoding]::UTF8)
            
            $diskFlowHeader = ""
            if ($raw -match '>\s*\*\*Flow Control\*\*:\s*`([^`]+)`') {
                $diskFlowHeader = $matches[1]
            }
            $flowChangedOnDisk = ($diskFlowHeader -and $diskFlowHeader -ne $script:LastObservedDiskFlow)
            if ($diskFlowHeader -and ((-not $fromTimer -or -not $script:FormDirty) -or $flowChangedOnDisk)) {
                if ($diskFlowHeader -match "STOP") { $rbStop.IsChecked = $true }
                elseif ($diskFlowHeader -match "PAUSE") { $rbPause.IsChecked = $true }
                else { $rbGo.IsChecked = $true }
                $script:LastObservedDiskFlow = $diskFlowHeader
            }
            Sync-Human2UiFromRaw -Raw $raw

            if (-not $fromTimer -or -not $script:FormDirty) {
                if ($raw -match '>\s*\*\*Project Phase\*\*:\s*`([^`]+)`') {
                    $p = $matches[1].Trim()
                    Set-Phase $p
                }
                
                if ($raw -match '>\s*\*\*GitHub Issue\*\*:\s*#?(\d+)') {
                    $txtIssueNum.Text = $matches[1].Trim()
                } else {
                    $txtIssueNum.Text = ""
                    $txtIssueTitle.Text = ""
                }
                if ($raw -match '>\s*\*\*Enabled Phases\*\*:\s*`([^`]+)`') {
                    $known = @("pitch","discuss","plan","implement","review","test","debrief","reconcile")
                    $script:EnabledPhases = @($matches[1].Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ -and ($known -contains $_) })
                    if ($script:EnabledPhases.Count -eq 0) { $script:EnabledPhases = @("pitch","discuss","plan","implement","review","test","debrief") }
                }
                if ($cbImplementMode -and $raw -match '>\s*\*\*(?:Implementation Scope|Implement Mode)\*\*:\s*`([^`]+)`') {
                    $mode = $matches[1].Trim()
                    for ($i = 0; $i -lt $cbImplementMode.Items.Count; $i++) {
                        if ([string]$cbImplementMode.Items[$i].Content -eq $mode) {
                            $cbImplementMode.SelectedIndex = $i
                            break
                        }
                    }
                }
                
                $s1 = Get-Seat1Client
                $s2 = Get-Seat2Client
                $s1Esc = [regex]::Escape($s1)
                $s2Esc = [regex]::Escape($s2)

                $preferSavedRoles = [bool]$script:PreferSavedRolesOnStartup
                if ($preferSavedRoles) { $script:PreferSavedRolesOnStartup = $false }

                $r1Set = $false
                if ($preferSavedRoles -and $script:ClientConfig -and $script:ClientConfig.PSObject.Properties['role1'] -and $script:ClientConfig.role1) {
                    for ($i = 0; $i -lt $cbCursorRole.Items.Count; $i++) {
                        if ($cbCursorRole.Items[$i].Content -eq [string]$script:ClientConfig.role1) {
                            $cbCursorRole.SelectedIndex = $i
                            $r1Set = $true
                            break
                        }
                    }
                }
                if (-not $r1Set -and $raw -match ('(?m)\|\s*\*\*(?:' + $s1Esc + '|Cursor|Agent\s*1|AI\s*1)\*\*\s*\|\s*`([^`]+)`')) {
                    $r = $matches[1].Trim()
                    for ($i = 0; $i -lt $cbCursorRole.Items.Count; $i++) {
                        if ($cbCursorRole.Items[$i].Content -eq $r) {
                            $cbCursorRole.SelectedIndex = $i
                            $r1Set = $true
                            break
                        }
                    }
                }
                if (-not $r1Set -and $script:ClientConfig -and $script:ClientConfig.PSObject.Properties['role1'] -and $script:ClientConfig.role1) {
                    for ($i = 0; $i -lt $cbCursorRole.Items.Count; $i++) {
                        if ($cbCursorRole.Items[$i].Content -eq [string]$script:ClientConfig.role1) {
                            $cbCursorRole.SelectedIndex = $i
                            break
                        }
                    }
                }
                
                $r2Set = $false
                if ($preferSavedRoles -and $script:ClientConfig -and $script:ClientConfig.PSObject.Properties['role2'] -and $script:ClientConfig.role2) {
                    for ($i = 0; $i -lt $cbGeminiRole.Items.Count; $i++) {
                        if ($cbGeminiRole.Items[$i].Content -eq [string]$script:ClientConfig.role2) {
                            $cbGeminiRole.SelectedIndex = $i
                            $r2Set = $true
                            break
                        }
                    }
                }
                if (-not $r2Set -and $raw -match ('(?m)\|\s*\*\*(?:' + $s2Esc + '|Gemini(?:\s+\(Antigravity\))?|Agent\s*2|AI\s*2)\*\*\s*\|\s*`([^`]+)`')) {
                    $r = $matches[1].Trim()
                    for ($i = 0; $i -lt $cbGeminiRole.Items.Count; $i++) {
                        if ($cbGeminiRole.Items[$i].Content -eq $r) {
                            $cbGeminiRole.SelectedIndex = $i
                            $r2Set = $true
                            break
                        }
                    }
                }
                if (-not $r2Set -and $script:ClientConfig -and $script:ClientConfig.PSObject.Properties['role2'] -and $script:ClientConfig.role2) {
                    for ($i = 0; $i -lt $cbGeminiRole.Items.Count; $i++) {
                        if ($cbGeminiRole.Items[$i].Content -eq [string]$script:ClientConfig.role2) {
                            $cbGeminiRole.SelectedIndex = $i
                            break
                        }
                    }
                }
                foreach ($exSlot in @(3, 4)) {
                    $exRoleCb = Get-SeatRoleCombo -Slot $exSlot
                    if (-not $exRoleCb) { continue }
                    $exName = Get-SeatClientBySlot -Slot $exSlot
                    $exEsc = [regex]::Escape($exName)
                    $exRoleVal = ""
                    if ($raw -match ('(?m)\|\s*\*\*' + $exEsc + '\*\*\s*\|\s*`([^`]+)`')) {
                        $exRoleVal = $matches[1].Trim()
                    } elseif ($script:ClientConfig -and $script:ClientConfig.PSObject.Properties["role$exSlot"]) {
                        $exRoleVal = [string]$script:ClientConfig."role$exSlot"
                    }
                    if ($exRoleVal) {
                        for ($i = 0; $i -lt $exRoleCb.Items.Count; $i++) {
                            if ($exRoleCb.Items[$i].Content -eq $exRoleVal) {
                                $exRoleCb.SelectedIndex = $i
                                break
                            }
                        }
                    }
                }
                if ((Get-PhaseString) -eq "pitch") { Ensure-PitchSeatsAdvise }
            }
            
            if ($script:DiskScriptIsNewer) {
                $txtLastSaved.Text = "⚠️ Script on disk is newer! Click Relaunch"
                $txtLastSaved.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F9E2AF")
            } elseif ($raw -match '>\s*\*\*Last Updated\*\*:\s*(.+)') {
                $txtLastSaved.Text = "File updated: " + $matches[1].Trim()
                $txtLastSaved.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#6C7086")
            }
            
            Sync-SignoffCheckboxes $raw

            $s1 = Get-Seat1Client
            $s2 = Get-Seat2Client
            $s1Esc = [regex]::Escape($s1)
            $s2Esc = [regex]::Escape($s2)

            $newCursorPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $s1 -OtherSeatName $s2 -Slot 1
            $newGeminiPad = Get-SeatScratchpadFromRaw -Raw $raw -SeatName $s2 -OtherSeatName $s1 -Slot 2
            Update-LastResponsePanes -cursorPad $newCursorPad -geminiPad $newGeminiPad
            
            if ($null -eq $script:LastCursorPad) {
                $script:LastCursorPad = $newCursorPad
                $script:LastGeminiPad = $newGeminiPad
                $script:ActiveTurnOverride = $null
            } else {
                $turnChanged = $false
                $autoOn = (Get-AutoStepMode) -ne "Off"
                $flowNow = Get-FlowControlString
                if ($newCursorPad -ne $script:LastCursorPad -and $newCursorPad -notmatch "(?i)^-\s*\((?:$s1Esc|Cursor|Agent\s*1|AI\s*1)\s+(?:updates?|scratchpad)" -and $newCursorPad.Trim()) {
                    $script:LastCursorPad = $newCursorPad
                    $script:ActiveTurnOverride = "$s1 responded at " + (Get-Date -Format "HH:mm")
                    $turnChanged = $true
                    if (Test-UnsignedTestRollback -phase (Get-PhaseString) -autoStep $autoOn -flow $flowNow -padChanged $true -pad $newCursorPad) {
                        $script:PendingUnsignedRollback = $true
                    }
                    Note-ReconcileTurn "seat1"
                }
                if ($newGeminiPad -ne $script:LastGeminiPad -and $newGeminiPad -notmatch "(?i)^-\s*\((?:$s2Esc|Gemini|Agent\s*2|AI\s*2)\s+(?:updates?|scratchpad)" -and $newGeminiPad.Trim()) {
                    $script:LastGeminiPad = $newGeminiPad
                    $script:ActiveTurnOverride = "$s2 responded at " + (Get-Date -Format "HH:mm")
                    $turnChanged = $true
                    if (Test-UnsignedTestRollback -phase (Get-PhaseString) -autoStep $autoOn -flow $flowNow -padChanged $true -pad $newGeminiPad) {
                        $script:PendingUnsignedRollback = $true
                    }
                    Note-ReconcileTurn "seat2"
                }
                if ($turnChanged) {
                    $script:TurnCueExpiresAt = [DateTime]::UtcNow.AddSeconds(6)
                    if ($badgeTurn) {
                        $badgeTurn.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#A6E3A1")
                        $badgeTurn.BorderThickness = New-Object System.Windows.Thickness(2)
                    }
                    if ($chkAudioCue -and $chkAudioCue.IsChecked) {
                        try { [System.Media.SystemSounds]::Asterisk.Play() } catch {}
                    }
                }
            }
            
            if (-not $fromTimer) {
                $promptLoaded = Remove-DanglingSeparators (Get-LastMarkdownBody $raw '##\s+Current Objective\s*&\s*Prompt')
                $txtPrompt.Text = $promptLoaded
                $script:LastLoadedObjective = $promptLoaded.Trim()
                $script:ObjectiveBaselineSet = $true
                $alignLoaded = Format-AlignmentIds (Remove-DanglingSeparators (Get-LastMarkdownBody $raw '##\s+Alignment\s*&\s*Agreed Decisions'))
                $txtAlignment.Text = $alignLoaded
                $script:LastLoadedAlignment = $alignLoaded.Trim()
                $script:AlignmentBaselineSet = $true
                $bugsLoaded = Remove-DanglingSeparators (Get-LastMarkdownBody $raw '##\s+Bugs')
                $bugsNorm = if ($bugsLoaded -and $bugsLoaded.Trim() -ne "_None_") { $bugsLoaded.Trim() } else { "" }
                $script:LastLoadedBugs = $bugsNorm
                $script:BugsBaselineSet = $true
                if ($txtBugs) {
                    $txtBugs.Text = $bugsNorm
                    Update-BugsVisibility
                    Enter-ReconcilePhase
                }
                $humanLoaded = Remove-DanglingSeparators (Get-LastMarkdownBody $raw '(?:###|##)\s+(?:Human(?:\s+\(Lead\))?|[^\r\n]+?\s+\(Lead\)|Lead)')
                $script:LastLoadedHumanNotes = if ($humanLoaded) { $humanLoaded.Trim() } else { "" }
                $script:HumanNotesBaselineSet = $true
                if ($humanLoaded) { $txtHumanNotes.Text = $humanLoaded }
                $script:FormDirty = $false
            } else {
                if (-not $script:FormDirty) {
                    $promptLoaded = Remove-DanglingSeparators (Get-LastMarkdownBody $raw '##\s+Current Objective\s*&\s*Prompt')
                    $script:LastLoadedObjective = $promptLoaded.Trim()
                    $script:ObjectiveBaselineSet = $true
                    if ($promptLoaded -and $promptLoaded -ne $txtPrompt.Text) {
                        $txtPrompt.Text = $promptLoaded
                    }
                    $alignLoaded = Format-AlignmentIds (Remove-DanglingSeparators (Get-LastMarkdownBody $raw '##\s+Alignment\s*&\s*Agreed Decisions'))
                    $script:LastLoadedAlignment = $alignLoaded.Trim()
                    $script:AlignmentBaselineSet = $true
                    if ($alignLoaded -ne $txtAlignment.Text) {
                        $txtAlignment.Text = $alignLoaded
                    }
                    $bugsLoaded = Remove-DanglingSeparators (Get-LastMarkdownBody $raw '##\s+Bugs')
                    $bugsNorm = if ($bugsLoaded -and $bugsLoaded.Trim() -ne "_None_") { $bugsLoaded.Trim() } else { "" }
                    $script:LastLoadedBugs = $bugsNorm
                    $script:BugsBaselineSet = $true
                    if ($txtBugs -and $bugsNorm -ne $txtBugs.Text.Trim()) {
                        $txtBugs.Text = $bugsNorm
                        Update-BugsVisibility
                    }
                    $humanLoaded = Remove-DanglingSeparators (Get-LastMarkdownBody $raw '(?:###|##)\s+(?:Human(?:\s+\(Lead\))?|[^\r\n]+?\s+\(Lead\)|Lead)')
                    $script:LastLoadedHumanNotes = if ($humanLoaded) { $humanLoaded.Trim() } else { "" }
                    $script:HumanNotesBaselineSet = $true
                    if ($humanLoaded -and $humanLoaded -ne $txtHumanNotes.Text) {
                        $txtHumanNotes.Text = $humanLoaded
                    }
                }
            }

            # Auto-promote via lease-protected scoped disk-Alignment write (HUM28):
            # works even while unrelated form fields are dirty, refreshes only Alignment/baseline on success,
            # and keeps $script:PendingAutoPromote set on failure so the timer retries.
            $currentPhase = if ($cbPhase -and $cbPhase.SelectedItem) { ([string]$cbPhase.SelectedItem.Content -split '\s+')[0].ToLowerInvariant() } else { "" }
            if ($currentPhase -and ($currentPhase -notmatch '^(?:ready|closed)$')) {
                [void](Invoke-ScopedAlignmentAutoPromote -BoardPath $script:BlackboardPath -Seat1 $s1 -Seat2 $s2 -Phase $currentPhase)
            }
            
            if ($script:DiskScriptIsNewer -and (-not $script:FormDirty)) {
                $txtStatus.Text = "⚠️ Controller script on disk is newer than this open window. Prompt buttons are locked until relaunched."
            } elseif (-not $fromTimer) {
                $txtStatus.Text = "Loaded blackboard from .ai/blackboard.md"
            } elseif (-not $script:FormDirty) {
                $txtStatus.Text = "Updated from disk"
            }
            Check-Safety
            Update-UiActiveTurn -keepOverride
            Update-BlackboardViewer
            if ($script:CompareViewerWindow -and $script:CompareViewerWindow.IsVisible) {
                Update-CompareTurnsViewer
            }
            Update-GitStatusSummary
        } catch {
            $txtStatus.Text = "Error loading blackboard: $_"
        } finally {
            $script:SuppressTurnReset = $false
            $script:SuppressFormDirty = $false
            $script:SuppressPhaseAutoAdvance = $false
        }
        $allSignedNow = Test-RequiredSignoffsMet
        $openDisagreement = (Get-PhaseString) -ne "reconcile" -and (Test-DisagreementText $(if ($txtBugs) { $txtBugs.Text } else { "" }))
        if ($openDisagreement) {
            Enter-ReconcilePhase
        } elseif ($allSignedNow) {
            $script:PendingUnsignedRollback = $false
            $script:NewSignoffDuringLoad = $false
            Check-PhaseAutoAdvance
        } elseif ($script:PendingUnsignedRollback) {
            $script:NewSignoffDuringLoad = $false
            Invoke-UnsignedTestRollback
        } elseif ($script:NewSignoffDuringLoad) {
            $script:NewSignoffDuringLoad = $false
            Check-PhaseAutoAdvance
        }
    } else {
        Save-BlackboardContent
    }
}

function Ensure-RepoBlackboardFile {
    param([string]$repo)
    $ai = Join-Path $repo ".ai"
    $bb = Join-Path $ai "blackboard.md"
    if (-not (Test-Path -LiteralPath $ai)) { New-Item -ItemType Directory -Force -Path $ai | Out-Null }
    foreach ($sub in @("history", "saved")) {
        $subPath = Join-Path $ai $sub
        if (-not (Test-Path -LiteralPath $subPath)) { New-Item -ItemType Directory -Force -Path $subPath | Out-Null }
    }
    if (-not (Test-Path -LiteralPath $bb)) {
        $example = Join-Path $script:ControllerAiDir "blackboard.example.md"
        if (Test-Path -LiteralPath $example) {
            Copy-Item -LiteralPath $example -Destination $bb
            Clear-BoardTemplatePlaceholders $bb | Out-Null
        }
    }
    return $bb
}

$script:PreferSavedRolesOnStartup = (-not $HeadlessTest)
if ($script:LaunchRepoRoot) {
    $launchBoard = Ensure-RepoBlackboardFile -repo $script:LaunchRepoRoot
    if (Test-Path -LiteralPath $launchBoard) {
        Set-ActiveBlackboardPath -targetPath $launchBoard
    } else {
        Load-BlackboardIntoUI
        Populate-RecentBoardsDropdown
    }
} elseif ($script:ClientConfig -and $script:ClientConfig.boardPath -and (Test-Path $script:ClientConfig.boardPath)) {
    Set-ActiveBlackboardPath -targetPath $script:ClientConfig.boardPath
} else {
    Load-BlackboardIntoUI
    Populate-RecentBoardsDropdown
}
if ($chkNewChatKickoff) { $chkNewChatKickoff.IsChecked = $false }
Update-KickoffButtonTooltips
if (-not $HeadlessTest) { Start-StartupUpdateCheck }

function Invoke-HeadlessUiTest {
    $fails = New-Object System.Collections.Generic.List[string]
    $log = Join-Path $env:TEMP "blackboard-ui-test-last.txt"
    try { [System.IO.File]::WriteAllText($log, "") } catch {}
    function Add-Fail([string]$msg) { [void]$fails.Add($msg); Add-Content $log "FAIL $msg"; Write-Output "FAIL $msg" }
    function Add-Pass([string]$msg) { Add-Content $log "PASS $msg"; Write-Output "PASS $msg" }

    # Pin baseline aiCount = 2 for legacy two-seat assertions (HUM39 tests 1/2/3/4 explicitly).
    $prevBaselineDirty = $script:SuppressFormDirty
    $script:SuppressFormDirty = $true
    try { Set-SelectedAiCount -Count 2 } finally { $script:SuppressFormDirty = $prevBaselineDirty }

    $joined = Join-TextWithSeparator -existing "A" -addition "B"
    if ($joined -match '(?m)^---\s*$') {
        Add-Fail "JOIN_SEPARATOR_STILL_EMITS_RULE"
    } else {
        Add-Pass "JOIN_SEPARATOR_HAS_NO_RULE"
    }
    $unc = Get-ResolvedFilesystemPath '\\10.0.0.183\Files'
    if (-not $unc) {
        Add-Pass "UNC_RESOLVE_SKIPPED"
    } elseif ($unc.StartsWith('\\') -and [System.IO.Path]::IsPathRooted($unc)) {
        Add-Pass "UNC_RESOLVE_STAYS_ROOTED"
    } else {
        Add-Fail "UNC_RESOLVE_NOT_ROOTED: $unc"
    }
    $staleLease = Test-BoardLeaseStale ([pscustomobject]@{ acquiredUtc = [datetime]::UtcNow.AddMinutes(-5).ToString("o"); ttlSeconds = 30 })
    $freshLease = Test-BoardLeaseStale ([pscustomobject]@{ acquiredUtc = [datetime]::UtcNow.ToString("o"); ttlSeconds = 120 })
    $blocks = Test-LeaseBlocksWriter ([pscustomobject]@{ holder = "OTHER|1"; acquiredUtc = [datetime]::UtcNow.ToString("o"); ttlSeconds = 120 })
    if ($staleLease -and -not $freshLease -and $blocks) { Add-Pass "LEASE_STALE_AND_HELD" } else { Add-Fail "LEASE_STALE_AND_HELD stale=$staleLease fresh=$freshLease blocks=$blocks" }
    $writtenUtc = [datetime]::UtcNow.AddMinutes(-5)
    $roundLease = (@{ acquiredUtc = $writtenUtc.ToString("o"); ttlSeconds = 30 } | ConvertTo-Json | ConvertFrom-Json)
    $roundGot = Get-LeaseAcquiredUtc $roundLease.acquiredUtc
    $roundDelta = [math]::Abs(($roundGot - $writtenUtc).TotalSeconds)
    $roundStale = Test-BoardLeaseStale $roundLease
    $freshRound = (@{ acquiredUtc = [datetime]::UtcNow.ToString("o"); ttlSeconds = 120 } | ConvertTo-Json | ConvertFrom-Json)
    $freshRoundStale = Test-BoardLeaseStale $freshRound
    if ($roundDelta -lt 2 -and $roundStale -and -not $freshRoundStale) {
        Add-Pass "LEASE_JSON_UTC_ROUNDTRIP"
    } else {
        Add-Fail "LEASE_JSON_UTC_ROUNDTRIP delta=$roundDelta stale=$roundStale freshStale=$freshRoundStale got=$($roundGot.ToString('o'))"
    }
    $leaseProbe = Join-Path $env:TEMP ("bb-lease-" + [guid]::NewGuid().ToString("N"))
    $leaseBoard = Join-Path $leaseProbe 'blackboard.md'
    New-Item -ItemType Directory -Path $leaseProbe -Force | Out-Null
    try {
        $held = Lock-BoardLease -BoardPath $leaseBoard -Holder 'WRITER-A' -ForceNetwork
        $refused = Lock-BoardLease -BoardPath $leaseBoard -Holder 'WRITER-B' -ForceNetwork
        $script:DriveUncMap['Z:'] = '\\10.0.0.183\Files'
        $canon = Get-CanonicalProjectPath 'Z:\workspaces\demo'
        $mapped = Test-NetworkBoardPath $canon
        if ($held -and -not $refused -and $mapped -and $canon.StartsWith('\\')) { Add-Pass "LEASE_EXCLUSIVE_CREATE" } else { Add-Fail "LEASE_EXCLUSIVE_CREATE held=$held refused=$refused mapped=$mapped canon=$canon" }
    } finally {
        if ($script:DriveUncMap.ContainsKey('Z:')) { $script:DriveUncMap.Remove('Z:') }
        Remove-Item -LiteralPath $leaseProbe -Recurse -Force -ErrorAction SilentlyContinue
    }
    $adoptDir = Join-Path $env:TEMP ("bb-adopt-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $adoptDir -Force | Out-Null
    $first = Initialize-AdoptedBoard $adoptDir
    $hash1 = (Get-FileHash -LiteralPath (Get-ProjectBoardPath $adoptDir) -Algorithm SHA256).Hash
    $second = Initialize-AdoptedBoard $adoptDir
    $hash2 = (Get-FileHash -LiteralPath (Get-ProjectBoardPath $adoptDir) -Algorithm SHA256).Hash
    if ($first -eq "created" -and $second -eq "existing" -and $hash1 -eq $hash2) { Add-Pass "ADOPT_DOES_NOT_OVERWRITE" } else { Add-Fail "ADOPT_DOES_NOT_OVERWRITE first=$first second=$second" }
    $giText = ""
    if (Test-Path -LiteralPath (Join-Path $adoptDir '.gitignore')) {
        $giText = [System.IO.File]::ReadAllText((Join-Path $adoptDir '.gitignore'), [System.Text.Encoding]::UTF8)
    }
    $giBoard = @($giText -split '\r?\n' | Where-Object { $_.Trim() -eq '.ai/blackboard.md' }).Count
    $giLease = @($giText -split '\r?\n' | Where-Object { $_.Trim() -eq '.ai/lease.json' }).Count
    $giAgain = Add-BoardGitignoreRules $adoptDir
    $existDir = Join-Path $env:TEMP ("bb-adopt-exist-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path (Join-Path $existDir '.ai') -Force | Out-Null
    $existBoard = Join-Path $existDir '.ai\blackboard.md'
    [System.IO.File]::WriteAllText($existBoard, "keep-me", [System.Text.Encoding]::UTF8)
    $existResult = Initialize-AdoptedBoard $existDir
    $existBody = [System.IO.File]::ReadAllText($existBoard, [System.Text.Encoding]::UTF8)
    $existGi = ""
    if (Test-Path -LiteralPath (Join-Path $existDir '.gitignore')) {
        $existGi = [System.IO.File]::ReadAllText((Join-Path $existDir '.gitignore'), [System.Text.Encoding]::UTF8)
    }
    $priorDir = Join-Path $env:TEMP ("bb-adopt-prior-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $priorDir -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $priorDir '.gitignore'), "README.md`n", [System.Text.Encoding]::UTF8)
    $priorResult = Add-BoardGitignoreRules $priorDir
    $priorGi = [System.IO.File]::ReadAllText((Join-Path $priorDir '.gitignore'), [System.Text.Encoding]::UTF8)
    $priorBoardCount = @($priorGi -split '\r?\n' | Where-Object { $_.Trim() -eq '.ai/blackboard.md' }).Count
    if ($giBoard -eq 1 -and $giLease -eq 1 -and $giAgain -eq 'present' -and $existResult -eq 'existing' -and $existBody -eq 'keep-me' -and $existGi.Contains('.ai/blackboard.md') -and $priorResult -eq 'appended' -and $priorGi.StartsWith('README.md') -and $priorBoardCount -eq 1) {
        Add-Pass "ADOPT_GITIGNORE"
    } else {
        Add-Fail "ADOPT_GITIGNORE board=$giBoard lease=$giLease again=$giAgain exist=$existResult body=$existBody prior=$priorResult priorCount=$priorBoardCount"
    }
    Remove-Item -LiteralPath $existDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $priorDir -Recurse -Force -ErrorAction SilentlyContinue
    $coverDir = Join-Path $env:TEMP ("bb-adopt-cover-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $coverDir -Force | Out-Null
    Initialize-AdoptedBoard $coverDir | Out-Null
    $coverAi = Join-Path $coverDir '.ai'
    foreach ($sub in @('history', 'saved')) {
        New-Item -ItemType Directory -Path (Join-Path $coverAi $sub) -Force | Out-Null
    }
    $coverGi = [System.IO.File]::ReadAllText((Join-Path $coverDir '.gitignore'), [System.Text.Encoding]::UTF8)
    $uncovered = New-Object System.Collections.Generic.List[string]
    foreach ($child in (Get-ChildItem -LiteralPath $coverAi -Force)) {
        if (-not (Test-AiChildCoveredByGitignore -GitignoreText $coverGi -ChildName $child.Name)) {
            [void]$uncovered.Add($child.Name)
        }
    }
    $hasHistory = @($coverGi -split '\r?\n' | Where-Object { $_.Trim() -eq '.ai/history/' }).Count -eq 1
    $hasSaved = @($coverGi -split '\r?\n' | Where-Object { $_.Trim() -eq '.ai/saved/' }).Count -eq 1
    if ($uncovered.Count -eq 0 -and $hasHistory -and $hasSaved) {
        Add-Pass "ADOPT_GITIGNORE_COVERS"
    } else {
        Add-Fail ("ADOPT_GITIGNORE_COVERS uncovered=" + ($uncovered -join ',') + " history=$hasHistory saved=$hasSaved")
    }
    Remove-Item -LiteralPath $coverDir -Recurse -Force -ErrorAction SilentlyContinue
    $oldRule = @($coverGi -split '\r?\n' | Where-Object { $_.Trim() -eq '.ai/blackboard.md.*.old' }).Count -eq 1
    $oldCovered = Test-AiChildCoveredByGitignore -GitignoreText $coverGi -ChildName 'blackboard.md.abc123.old'
    if ($oldRule -and $oldCovered) { Add-Pass "ADOPT_GITIGNORE_OLD" } else { Add-Fail "ADOPT_GITIGNORE_OLD rule=$oldRule covered=$oldCovered" }
    $placeholderDir = Join-Path $env:TEMP ("bb-adopt-ph-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $placeholderDir -Force | Out-Null
    $templatePathForAdopt = Join-Path $script:ControllerRoot ".ai\blackboard.example.md"
    $templateBody = ""
    if (Test-Path -LiteralPath $templatePathForAdopt) {
        $templateBody = [System.IO.File]::ReadAllText($templatePathForAdopt, [System.Text.Encoding]::UTF8)
    }
    $templateHash = ""
    if (Test-Path -LiteralPath $templatePathForAdopt) {
        $templateHash = (Get-FileHash -LiteralPath $templatePathForAdopt -Algorithm SHA256).Hash
    }
    Initialize-AdoptedBoard $placeholderDir | Out-Null
    $createdBody = ""
    $createdBoard = Get-ProjectBoardPath $placeholderDir
    if (Test-Path -LiteralPath $createdBoard) {
        $createdBody = [System.IO.File]::ReadAllText($createdBoard, [System.Text.Encoding]::UTF8)
    }
    $templateHashAfter = ""
    if (Test-Path -LiteralPath $templatePathForAdopt) {
        $templateHashAfter = (Get-FileHash -LiteralPath $templatePathForAdopt -Algorithm SHA256).Hash
    }
    $templateHas = $templateBody -match '(?m)^- Key design choice 1\s*$'
    $createdHas = $createdBody -match '(?m)^- Key design choice \d+\s*$'
    if ($templateHas -and -not $createdHas -and $templateHash -eq $templateHashAfter -and $createdBody.Length -gt 0) {
        Add-Pass "ADOPT_TEMPLATE_DECISIONS"
    } else {
        Add-Fail "ADOPT_TEMPLATE_DECISIONS templateHas=$templateHas createdHas=$createdHas hashSame=$($templateHash -eq $templateHashAfter) bodyLen=$($createdBody.Length)"
    }
    Remove-Item -LiteralPath $placeholderDir -Recurse -Force -ErrorAction SilentlyContinue
    $atomicDir = Join-Path $env:TEMP ("bb-atomic-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $atomicDir -Force | Out-Null
    $atomicFile = Join-Path $atomicDir "board.md"
    [System.IO.File]::WriteAllText($atomicFile, "old", [System.Text.Encoding]::UTF8)
    try {
        Write-TextAtomic -Path $atomicFile -Content "new"
        $atomicBody = [System.IO.File]::ReadAllText($atomicFile, [System.Text.Encoding]::UTF8)
        if ($atomicBody -eq "new") { Add-Pass "ATOMIC_REPLACE_EXISTING" } else { Add-Fail "ATOMIC_REPLACE_EXISTING body=$atomicBody" }
        $tmpLeft = @(Get-ChildItem -LiteralPath $atomicDir -Filter '*.tmp' -Force).Count
        if ($tmpLeft -eq 0) { Add-Pass "ATOMIC_NO_TEMP_LEFT" } else { Add-Fail "ATOMIC_NO_TEMP_LEFT count=$tmpLeft" }
        if (Test-Path -LiteralPath "$atomicFile.bak") { Add-Pass "ATOMIC_BACKUP_CREATED" } else { Add-Fail "ATOMIC_BACKUP_CREATED previous board was not preserved" }

        # Failure path: a failed write must leave the previous board intact and no sidecars.
        $atomicLocked = Join-Path $atomicDir "locked.md"
        [System.IO.File]::WriteAllText($atomicLocked, "old", [System.Text.Encoding]::UTF8)
        $hold = [System.IO.File]::Open($atomicLocked, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $threw = $false
        try { Write-TextAtomic -Path $atomicLocked -Content "new" } catch { $threw = $true }
        $leftover = @(Get-ChildItem -LiteralPath $atomicDir -Filter '*.tmp' -Force).Count
        $asides   = @(Get-ChildItem -LiteralPath $atomicDir -Filter '*.old' -Force).Count
        # Release the exclusive hold before reading, or the read itself throws and the
        # assert fails for a harness reason rather than a writer reason.
        $hold.Dispose()
        $survivor = ""
        try { $survivor = [System.IO.File]::ReadAllText($atomicLocked, [System.Text.Encoding]::UTF8) } catch { $survivor = "<unreadable>" }
        if ($threw -and $leftover -eq 0 -and $asides -eq 0 -and $survivor -eq "old") {
            Add-Pass "ATOMIC_FAILURE_KEEPS_ORIGINAL"
        } else {
            Add-Fail "ATOMIC_FAILURE_KEEPS_ORIGINAL threw=$threw tmpLeft=$leftover oldLeft=$asides body=$survivor"
        }
    } catch {
        Add-Fail "ATOMIC_REPLACE_EXISTING $_"
    } finally {
        Remove-Item -LiteralPath $atomicDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # Guard the defect class this round found: a second board write that bypasses the
    # atomic writer. Scan production code only — the headless test itself legitimately
    # writes fixture boards with WriteAllText.
    $srcAll = ""
    if ($script:ScriptFilePath -and (Test-Path -LiteralPath $script:ScriptFilePath)) { $srcAll = [System.IO.File]::ReadAllText($script:ScriptFilePath, [System.Text.Encoding]::UTF8) }
    $cut = $srcAll.IndexOf("function Invoke-HeadlessUiTest")
    $prod = if ($cut -gt 0) { $srcAll.Substring(0, $cut) } else { $srcAll }
    if ($prod -match 'WriteAllText\(\s*\$script:BlackboardPath' -or $prod -match 'WriteAllText\(\s*\$customPath') {
        Add-Fail "ATOMIC_ONLY_BOARD_WRITES a board write bypasses Write-TextAtomic"
    } else {
        Add-Pass "ATOMIC_ONLY_BOARD_WRITES"
    }

    # The data-loss hazard a review caught: deleting the live destination to make room for
    # the new bytes means a failed move destroys both copies. The writer must never remove
    # its own destination, only move it aside so it stays recoverable.
    $fnMatch = [regex]::Match($prod, '(?s)function Write-TextAtomic \{.*?\r?\n\}')
    if (-not $fnMatch.Success) {
        Add-Fail "ATOMIC_NEVER_DELETES_DESTINATION could not locate Write-TextAtomic"
    } elseif ($fnMatch.Value -match 'Remove-Item -LiteralPath \$Path') {
        Add-Fail "ATOMIC_NEVER_DELETES_DESTINATION writer deletes its own destination"
    } else {
        Add-Pass "ATOMIC_NEVER_DELETES_DESTINATION"
    }

    # The check-then-act race: choosing Move vs Replace from a Test-Path on the destination
    # loses when the destination appears in between, and the finally then throws away the
    # sidecar holding the new bytes. The writer must attempt and inspect the failure instead.
    if ($fnMatch.Success -and $fnMatch.Value -match 'Test-Path -LiteralPath \$Path') {
        Add-Fail "ATOMIC_NO_CHECK_THEN_ACT writer picks its branch from Test-Path on the destination"
    } else {
        Add-Pass "ATOMIC_NO_CHECK_THEN_ACT"
    }

    # The twin hazard: a finally that removes the aside copy destroys the only surviving
    # board when the restore itself fails. Walk the AST instead of a regex so a nested
    # block cannot hide the delete from the check.
    $fnAst = $null
    if ($fnMatch.Success) {
        $tok = $null; $astErr = $null
        $fnAst = [System.Management.Automation.Language.Parser]::ParseInput($fnMatch.Value, [ref]$tok, [ref]$astErr)
    }
    $asideDeletedInFinally = $false
    if ($fnAst) {
        $tryFinder = { param($n) $n -is [System.Management.Automation.Language.TryStatementAst] }
        foreach ($try in $fnAst.FindAll($tryFinder, $true)) {
            if (-not $try.Finally) { continue }
            $varFinder = { param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }
            foreach ($v in $try.Finally.FindAll($varFinder, $true)) {
                if ($v.VariablePath.UserPath -eq 'aside') { $asideDeletedInFinally = $true }
            }
        }
    }
    if (-not $fnAst) {
        Add-Fail "ATOMIC_KEEPS_FALLBACK_ON_FAILURE could not parse Write-TextAtomic"
    } elseif ($asideDeletedInFinally) {
        Add-Fail "ATOMIC_KEEPS_FALLBACK_ON_FAILURE a finally removes the fallback board copy"
    } else {
        Add-Pass "ATOMIC_KEEPS_FALLBACK_ON_FAILURE"
    }

    # A headless run must never reach a modal: MessageBox.Show waits for a click and blocks
    # the suite indefinitely. Every modal in the auto-step path needs a -HeadlessTest guard.
    $autoMatch = [regex]::Match($prod, '(?s)function Check-PhaseAutoAdvance \{.*?\r?\n\}')
    if (-not $autoMatch.Success) {
        Add-Fail "HEADLESS_NO_MODAL_AUTOSTEP could not locate Check-PhaseAutoAdvance"
    } else {
        $modalCount = ([regex]::Matches($autoMatch.Value, 'MessageBox\]::Show\(')).Count
        $guardCount = ([regex]::Matches($autoMatch.Value, '\$script:HeadlessTest')).Count
        if ($modalCount -eq 0 -or $guardCount -ge $modalCount) {
            Add-Pass "HEADLESS_NO_MODAL_AUTOSTEP"
        } else {
            Add-Fail "HEADLESS_NO_MODAL_AUTOSTEP modals=$modalCount guards=$guardCount"
        }
    }
    Remove-Item -LiteralPath $adoptDir -Recurse -Force -ErrorAction SilentlyContinue

    # P0 #8: adopt a real workspace on the shared root. Gated on reachability so the suite
    # still runs where the share is absent, and confined to a dedicated dot-folder that is
    # removed in finally so no test artifact is left in the production workspace root.
    $shareRoot = '\\10.0.0.183\Files\workspaces'
    if (-not (Test-Path -LiteralPath $shareRoot)) {
        Add-Pass "SHARED_WORKSPACE_ADOPT_SKIPPED"
    } else {
        $accRoot = Join-Path $shareRoot (".accept-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Path $accRoot -Force | Out-Null
            $accCreated = Initialize-AdoptedBoard $accRoot
            $accBoard = Get-ProjectBoardPath $accRoot
            $accResolved = Get-ResolvedFilesystemPath $accBoard
            $accRooted = $accResolved.StartsWith('\\') -and [System.IO.Path]::IsPathRooted($accResolved)
            $accReadable = Test-Path -LiteralPath $accBoard
            # The switcher sets $item.IsEnabled from Test-PathQuick, which short-circuits to
            # false under -HeadlessTest by design. Flip that guard off for this one call, on a
            # share already confirmed reachable, so the assert evaluates the real row predicate
            # (445 probe plus a real Test-Path) rather than a stand-in.
            $savedHeadless = $script:HeadlessTest
            try {
                $script:HeadlessTest = $false
                $accRowEnabled = Test-PathQuick $accBoard
            } finally {
                $script:HeadlessTest = $savedHeadless
            }
            $accHeld = Lock-BoardLease -BoardPath $accBoard -Holder 'ACCEPT|1'
            $accLease = Join-Path (Split-Path -Parent $accBoard) 'lease.json'
            $accWritten = Test-Path -LiteralPath $accLease
            Unlock-BoardLease -BoardPath $accBoard -Holder 'ACCEPT|1'
            $accReleased = -not (Test-Path -LiteralPath $accLease)
            # Cursor's open point: register the adopted folder for real and confirm the
            # persisted switcher row. The registry is redirected into its own temp directory,
            # and only ProjectsRegistryPath is moved, so Save-ProjectRegistry's headless guard
            # still permits the write while the operator's projects.json is never touched.
            $savedRegPath = $script:ProjectsRegistryPath
            $accRegDir = Join-Path $env:TEMP ("bb-acc-reg-" + [guid]::NewGuid().ToString("N"))
            $accHasRow = $false
            try {
                New-Item -ItemType Directory -Path $accRegDir -Force | Out-Null
                $script:ProjectsRegistryPath = Join-Path $accRegDir "projects.json"
                [void](Register-Project -Path $accRoot)
                $accReg = Get-ProjectRegistry
                $accCanonicalRoot = Get-CanonicalProjectPath $accRoot
                $accHasRow = @($accReg.projects | Where-Object {
                    $_ -and $_.path -and ([string]$_.path).ToLowerInvariant() -eq $accCanonicalRoot.ToLowerInvariant()
                }).Count -eq 1
            } catch {
                $accHasRow = $false
            } finally {
                $script:ProjectsRegistryPath = $savedRegPath
                try { Remove-Item -LiteralPath $accRegDir -Recurse -Force -ErrorAction Stop } catch { }
            }
            if ($accCreated -eq 'created' -and $accRooted -and $accReadable -and $accRowEnabled -and $accHasRow -and $accHeld -and $accWritten -and $accReleased) {
                Add-Pass "SHARED_WORKSPACE_ADOPT"
            } else {
                Add-Fail "SHARED_WORKSPACE_ADOPT created=$accCreated rooted=$accRooted readable=$accReadable row=$accRowEnabled registryRow=$accHasRow held=$accHeld written=$accWritten released=$accReleased resolved=$accResolved"
            }
        } catch {
            Add-Fail "SHARED_WORKSPACE_ADOPT $_"
        } finally {
            Remove-Item -LiteralPath $accRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # A hand edit of Alignment on disk must survive a save when the box still matches the last
    # load. v1.6.15 wrote the box and dropped that edit. If the box also changed, the save
    # skips so neither side is overwritten.
    $alignKeepDir = Join-Path $env:TEMP ("bb-align-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $alignKeepDir -Force | Out-Null
    $alignBoard = Join-Path $alignKeepDir "blackboard.md"
    $alignBaseline = "- **Agreed**: [AG-1] baseline decision"
    $alignHand = "- **Agreed**: [AG-1] baseline decision`r`n`r`n- **Agreed**: [AG-4] disk hand edit"
    $writeAlign = {
        param([string]$Body)
        $raw = "## Alignment & Agreed Decisions`r`n`r`n$Body`r`n`r`n## Bugs`r`n`r`n_None_`r`n"
        [System.IO.File]::WriteAllText($alignBoard, $raw, [System.Text.Encoding]::UTF8)
    }
    $savedAlignPath = $script:BlackboardPath
    $savedAlignBox = $txtAlignment.Text
    $savedAlignBase = $script:LastLoadedAlignment
    $savedAlignBaseSet = $script:AlignmentBaselineSet
    $savedAlignDirty = $script:FormDirty
    try {
        $script:BlackboardPath = $alignBoard
        & $writeAlign $alignBaseline
        $script:SuppressFormDirty = $true
        $txtAlignment.Text = $alignBaseline
        $script:SuppressFormDirty = $false
        $script:LastLoadedAlignment = (Format-AlignmentIds $alignBaseline).Trim()
        $script:AlignmentBaselineSet = $true
        $script:FormDirty = $true
        & $writeAlign $alignHand
        Save-BlackboardContent
        $keptDisk = [System.IO.File]::ReadAllText($alignBoard, [System.Text.Encoding]::UTF8)
        if ($keptDisk -match 'disk hand edit') { Add-Pass "ALIGN_DISK_EDIT_KEPT" } else { Add-Fail "ALIGN_DISK_EDIT_KEPT body missing the disk edit" }

        $script:LastLoadedAlignment = (Format-AlignmentIds $alignBaseline).Trim()
        $script:AlignmentBaselineSet = $true
        $script:SuppressFormDirty = $true
        $txtAlignment.Text = "- **Agreed**: [AG-2] box edit"
        $script:SuppressFormDirty = $false
        & $writeAlign $alignHand
        $beforeConflict = [System.IO.File]::ReadAllText($alignBoard, [System.Text.Encoding]::UTF8)
        Save-BlackboardContent
        $afterConflict = [System.IO.File]::ReadAllText($alignBoard, [System.Text.Encoding]::UTF8)
        $conflictStatus = if ($txtStatus) { [string]$txtStatus.Text } else { "" }
        if ($afterConflict -eq $beforeConflict -and $conflictStatus -match 'Save skipped: Alignment changed on disk and in the box') {
            Add-Pass "ALIGN_DISK_EDIT_CONFLICT"
        } else {
            Add-Fail "ALIGN_DISK_EDIT_CONFLICT status=[$conflictStatus] same=$($afterConflict -eq $beforeConflict)"
        }
    } catch {
        Add-Fail "ALIGN_DISK_EDIT_KEPT $_"
    } finally {
        $script:BlackboardPath = $savedAlignPath
        $script:SuppressFormDirty = $true
        $txtAlignment.Text = $savedAlignBox
        $script:SuppressFormDirty = $false
        $script:LastLoadedAlignment = $savedAlignBase
        $script:AlignmentBaselineSet = $savedAlignBaseSet
        $script:FormDirty = $savedAlignDirty
        Remove-Item -LiteralPath $alignKeepDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # Isolate operator blackboard in `$env:TEMP` with pre/post SHA256 integrity hash verification
    $origBoardPath = $script:BlackboardPath
    $origUserConfigDir = $script:UserConfigDir
    $origUserConfigPath = $script:UserConfigPath
    $origHash = ""
    if ($origBoardPath -and (Test-Path $origBoardPath)) {
        $origHash = (Get-FileHash -Path $origBoardPath -Algorithm SHA256).Hash
    }

    $tempBoardDir = Join-Path $env:TEMP ("bb-test-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tempBoardDir -Force | Out-Null
    $tempBoardPath = Join-Path $tempBoardDir "blackboard.md"
    $tempUserConfigDir = Join-Path $tempBoardDir "user-config"
    New-Item -ItemType Directory -Path $tempUserConfigDir -Force | Out-Null
    $script:UserConfigDir = $tempUserConfigDir
    $script:UserConfigPath = Join-Path $tempUserConfigDir "config.json"

    $origClientsConfigPath = $script:ClientsConfigPath
    $script:ClientsConfigPath = Join-Path $tempUserConfigDir "clients.json"
    $origProjectsRegistryPath = $script:ProjectsRegistryPath
    $script:ProjectsRegistryPath = Join-Path $tempUserConfigDir "projects.json"
    $templatePath = Join-Path $script:ControllerRoot ".ai\blackboard.example.md"
    if (Test-Path $templatePath) {
        Copy-Item -Path $templatePath -Destination $tempBoardPath -Force
    } else {
        [System.IO.File]::WriteAllText($tempBoardPath, "# Dual-Session Agent Blackboard`n`n> **Flow Control**: ``🟢 GO```n> **Project Phase**: ``ready```n> **Active Turn**: 👤 Waiting on Human (Lead)`n> **GitHub Issue**: none`n> **Enabled Phases**: ``pitch,discuss,plan,implement,review,test,debrief```n> **Implementation Scope**: ``Code```n`n---`n`n## Agent Roles & Safety`n`n| Participant | Active Role | Status | Sign-off (Complete) |`n|---|---|---|---|`n| **Human (Lead)** | ``lead`` | Active | [ ] |`n| **Cursor** | ``idle`` | Active | [ ] |`n| **AI 2** | ``idle`` | Active | [ ] |`n`n---`n`n## Current Objective & Prompt`n`n`n`n---`n`n## Alignment & Agreed Decisions`n`n`n`n---`n`n## Bugs`n`n`n`n---`n`n## Working Notes & Scratchpads`n`n### Human (Lead)`n- Active steering notes.`n`n### Cursor Scratchpad`n- (Cursor updates here)`n`n### AI 2 Scratchpad`n- (AI 2 updates here)`n")
    }

    $script:BlackboardPath = $tempBoardPath
    Load-BlackboardIntoUI

    try {
        $fixture = @"
- **Agreed**: [A23] Disagreements jump to
``reconcile`` later.

- **Agreed**: [A1] is Cursor and [A2] is Antigravity.

- **Agreed**: Keep the latest decision only.

- **Agreed**: Keep the latest decision only.
"@
        $formatted = Format-AlignmentIds $fixture
        if ($formatted -match '\[A23\]') { Add-Fail "wrapped [A23] survived" } else { Add-Pass "A23" }
        if ($formatted -notmatch '\[A1\] is Cursor') { Add-Fail "seat id [A1] was dropped" } else { Add-Pass "SEAT" }
        $latest = @($formatted -split "`n" | Where-Object { $_ -match 'latest decision' })
        if ($latest.Count -ne 1) { Add-Fail "repeated Alignment line count $($latest.Count)" } else { Add-Pass "TRIM" }

        # Ids are identities, not positions. A row that already carries [AG-n] must come back
        # with the same id after a save, and adding a decision must not renumber the rows above
        # it — otherwise Demote can act on a different decision than the one the operator read.
        $idFixture = "- **Agreed**: [AG-5] older decision`r`n`r`n- **Agreed**: [AG-9] newest decision"
        $idFormatted = Format-AlignmentIds $idFixture
        $keptFive = [bool]($idFormatted -match '\[AG-5\] older decision')
        $keptNine = [bool]($idFormatted -match '\[AG-9\] newest decision')
        $idAdded = Format-AlignmentIds ($idFixture + "`r`n`r`n- **Agreed**: brand new decision")
        $newId = if ($idAdded -match '\[AG-(\d+)\] brand new decision') { [int]$Matches[1] } else { 0 }
        if ($keptFive -and $keptNine -and $newId -gt 9) {
            Add-Pass "AG_IDS_STABLE"
        } else {
            Add-Fail "AG_IDS_STABLE five=$keptFive nine=$keptNine newId=$newId formatted=[$idFormatted]"
        }

        # HUM23: a retired id must never be re-issued. With an archived snapshot carrying [AG-10]
        # and only AG-1..AG-3 live, a brand-new decision must land on AG-11, not AG-4.
        $hwDir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-hum23-" + [guid]::NewGuid().ToString('N'))
        $hwHist = Join-Path $hwDir "history"
        New-Item -ItemType Directory -Force -Path $hwHist | Out-Null
        $hwUtf8 = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Join-Path $hwHist "arch.md"), "- **Agreed**: [AG-10] archived decision", $hwUtf8)
        $hwBoard = Join-Path $hwDir "blackboard.md"
        [System.IO.File]::WriteAllText($hwBoard, "# board", $hwUtf8)
        $hwSavedBoard = $script:BlackboardPath
        $script:BlackboardPath = $hwBoard
        $hwOut = Format-AlignmentIds ("- **Agreed**: [AG-1] a`r`n`r`n- **Agreed**: [AG-2] b`r`n`r`n- **Agreed**: [AG-3] c`r`n`r`n- **Agreed**: brand new decision")
        $script:BlackboardPath = $hwSavedBoard
        $hwNewId = if ($hwOut -match '\[AG-(\d+)\] brand new decision') { [int]$Matches[1] } else { 0 }
        if ($hwNewId -eq 11) { Add-Pass "HUM23_NO_ID_REUSE" } else { Add-Fail "HUM23_NO_ID_REUSE newId=$hwNewId out=[$hwOut]" }

        # Sidecar source: with no archive at all, an id issued earlier on this board must not be
        # re-used once retired — the persisted watermark keeps the counter above it.
        $hwDir2 = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-hum23b-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $hwDir2 | Out-Null
        $hwBoard2 = Join-Path $hwDir2 "blackboard.md"
        [System.IO.File]::WriteAllText($hwBoard2, "# board", $hwUtf8)
        $script:BlackboardPath = $hwBoard2
        $null = Format-AlignmentIds "- **Agreed**: [AG-1] a`r`n`r`n- **Agreed**: [AG-2] b`r`n`r`n- **Agreed**: [AG-3] c"
        $hwOut2 = Format-AlignmentIds "- **Agreed**: [AG-1] a`r`n`r`n- **Agreed**: [AG-2] b`r`n`r`n- **Agreed**: retired then new"
        $script:BlackboardPath = $hwSavedBoard
        $hwNewId2 = if ($hwOut2 -match '\[AG-(\d+)\] retired then new') { [int]$Matches[1] } else { 0 }
        if ($hwNewId2 -eq 4) { Add-Pass "HUM23_NO_ID_REUSE_SIDECAR" } else { Add-Fail "HUM23_NO_ID_REUSE_SIDECAR newId=$hwNewId2 out=[$hwOut2]" }
        Remove-Item -LiteralPath $hwDir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $hwDir2 -Recurse -Force -ErrorAction SilentlyContinue

        $token = "ROUNDTRIP-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        $txtPrompt.Text = $token
        Save-BlackboardContent
        $txtPrompt.Text = ""
        Load-BlackboardIntoUI
        if ($txtPrompt.Text -notmatch [regex]::Escape($token)) { Add-Fail "prompt did not round-trip" } else { Add-Pass "ROUNDTRIP" }

        $diskToken = "DISK-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        $raw = [System.IO.File]::ReadAllText($script:BlackboardPath)
        $raw2 = $raw -replace [regex]::Escape($token), $diskToken
        [System.IO.File]::WriteAllText($script:BlackboardPath, $raw2)
        $script:FormDirty = $false
        $btnReloadBoard.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($txtPrompt.Text -notmatch [regex]::Escape($diskToken)) { Add-Fail "Refresh click did not load disk" } else { Add-Pass "REFRESH" }

        $f5Token = "F5-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        $raw = [System.IO.File]::ReadAllText($script:BlackboardPath)
        $raw3 = $raw -replace [regex]::Escape($diskToken), $f5Token
        [System.IO.File]::WriteAllText($script:BlackboardPath, $raw3)
        $script:FormDirty = $false
        $src = [System.Windows.PresentationSource]::FromVisual($window)
        if (-not $src) { Add-Fail "F5 has no presentation source" }
        else {
            $key = [System.Windows.Input.KeyEventArgs]::new([System.Windows.Input.Keyboard]::PrimaryDevice, $src, 0, [System.Windows.Input.Key]::F5)
            $key.RoutedEvent = [System.Windows.Input.Keyboard]::PreviewKeyDownEvent
            $window.RaiseEvent($key)
            if ($txtPrompt.Text -notmatch [regex]::Escape($f5Token)) { Add-Fail "F5 did not reload disk" } else { Add-Pass "F5" }
        }

        $txtItemCode.Text = "CUR1"
        $script:LastCursorPad = "- CUR1 test suggestion"
        $btnPromoteCode.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($txtAlignment.Text -notmatch 'CUR1') { Add-Fail "Promote did not add CUR1" } else { Add-Pass "PROMOTE" }
        $btnDemoteCode.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($txtAlignment.Text -match 'CUR1') { Add-Fail "Demote left CUR1 in Alignment" } else { Add-Pass "DEMOTE" }

        # The CUR1 pass above proves the button for a code shape Alignment never emits. This
        # fixture is built from the real one, AG-n, which Format-AlignmentIds writes, and it
        # fails on any revision whose token parser does not accept AG.
        $savedAlignText = $txtAlignment.Text
        $savedItemCode = if ($txtItemCode) { $txtItemCode.Text } else { "" }
        try {
            $txtAlignment.Text = "- **Agreed**: [AG-1] first decision`r`n`r`n- **Agreed**: [AG-2] second decision"
            $txtItemCode.Text = "AG-1"
            Invoke-DemoteItemCode
            if ($txtAlignment.Text -notmatch 'first decision' -and $txtAlignment.Text -match 'second decision') {
                Add-Pass "DEMOTE_AG_ID"
            } else {
                Add-Fail "DEMOTE_AG_ID remaining=[$($txtAlignment.Text)]"
            }
        } finally {
            $txtAlignment.Text = $savedAlignText
            if ($txtItemCode) { $txtItemCode.Text = $savedItemCode }
            Save-BlackboardContent
        }

        # The one residual of the id scheme: nothing in the board records an id once its row is
        # gone, so removing the highest-numbered decision frees that id. Silent reuse would let
        # a quoted AG-n drift onto a different decision, so the demote must announce it.
        $reuseSavedAlign = $txtAlignment.Text
        $reuseSavedCode = if ($txtItemCode) { $txtItemCode.Text } else { "" }
        try {
            $txtAlignment.Text = "- **Agreed**: [AG-1] first`r`n`r`n- **Agreed**: [AG-2] second"
            $txtItemCode.Text = "AG-2"
            Invoke-DemoteItemCode
            $reuseStatus = if ($txtStatus) { [string]$txtStatus.Text } else { "" }
            if ($reuseStatus -match 'reuse AG-2') {
                Add-Pass "DEMOTE_MAX_ID_WARNS"
            } else {
                Add-Fail "DEMOTE_MAX_ID_WARNS status=[$reuseStatus]"
            }
            # A gap must not claim the freed id is next. Removing AG-9 while AG-5 remains
            # leaves the next id at AG-6. The v1.6.14 warning said "reuse AG-9" here.
            $txtAlignment.Text = "- **Agreed**: [AG-5] older`r`n`r`n- **Agreed**: [AG-9] newest"
            $txtItemCode.Text = "AG-9"
            Invoke-DemoteItemCode
            $gapStatus = if ($txtStatus) { [string]$txtStatus.Text } else { "" }
            if ($gapStatus -notmatch 'reuse AG-9' -and $gapStatus -match 'Demoted AG9 from Alignment') {
                Add-Pass "DEMOTE_GAP_ID_NO_REUSE_WARN"
            } else {
                Add-Fail "DEMOTE_GAP_ID_NO_REUSE_WARN status=[$gapStatus]"
            }
        } finally {
            $txtAlignment.Text = $reuseSavedAlign
            if ($txtItemCode) { $txtItemCode.Text = $reuseSavedCode }
            Save-BlackboardContent
        }

        # A promoted decision must keep every backtick it was written with. Two shapes matter:
        # one that merely begins with a code span, and one that both begins and ends with one,
        # because a "strip a wrapping pair" rule corrupts exactly that second shape while the
        # first still passes.
        $btLeading = @(Get-AgreedSentences "- **Agreed**: ``Invoke-DemoteItemCode`` cannot remove any entry.")
        $btBoth    = @(Get-AgreedSentences "- **Agreed**: ``Get-ItemCodeToken`` parses ``AG-4``")
        $btLeadingOk = ($btLeading.Count -eq 1 -and $btLeading[0].StartsWith('`') -and $btLeading[0].EndsWith('.'))
        $btBothOk    = ($btBoth.Count -eq 1 -and $btBoth[0].StartsWith('`') -and $btBoth[0].EndsWith('`') -and $btBoth[0] -match 'parses')
        if ($btLeadingOk -and $btBothOk) {
            Add-Pass "AGREED_BACKTICK_KEPT"
        } else {
            Add-Fail "AGREED_BACKTICK_KEPT leading=[$($btLeading -join '|')] both=[$($btBoth -join '|')]"
        }

        # DeepSeek Profile Assert
        $exampleProfile = Join-Path $script:ControllerRoot ".ai\clients.example.json"
        $exampleRaw = if (Test-Path $exampleProfile) { Get-Content $exampleProfile -Raw -Encoding UTF8 } else { "" }
        if ($exampleRaw -notmatch '"DeepSeek Harness"') {
            Add-Fail "DeepSeek example profile is not DeepSeek Harness"
        } else {
            Add-Pass "DEEPSEEK_PROFILE"
        }

        # HUM13: Alignment no-fuzzy-drop, empty-box guard, review-phase auto-promote, and paraphrased Agreed matching
        $fuzzyInput = "- **Agreed**: [AG-1] HUM6 roundtrip check on scripts and fail-closed board-append`r`n`r`n- **Agreed**: [AG-2] HUM7 roundtrip check on scripts and fail-closed smoke-live-smb-paste"
        $fuzzyPass1 = Format-AlignmentIds $fuzzyInput
        $fuzzyPass2 = Format-AlignmentIds $fuzzyPass1
        if (($fuzzyPass2 -match '\[AG-1\]') -and ($fuzzyPass2 -match '\[AG-2\]')) {
            Add-Pass "ALIGNMENT_NO_FUZZY_DROP"
        } else {
            Add-Fail "ALIGNMENT_NO_FUZZY_DROP out=[$fuzzyPass2]"
        }

        $savedAlignGuardBase = $script:AlignmentBaselineSet
        try {
            $script:AlignmentBaselineSet = $false
            $guardRes = Resolve-AlignmentSaveText -Textbox "" -DiskRaw "## Alignment & Agreed Decisions`r`n`r`n- **Agreed**: [AG-1] Keep this decision`r`n`r`n## Bugs`r`n"
            if ($guardRes.Source -eq "conflict" -and ($guardRes.Text -match 'Keep this decision')) {
                Add-Pass "ALIGNMENT_EMPTY_BOX_GUARD"
            } else {
                Add-Fail "ALIGNMENT_EMPTY_BOX_GUARD src=$($guardRes.Source) text=$($guardRes.Text)"
            }
        } finally {
            $script:AlignmentBaselineSet = $savedAlignGuardBase
        }

        $paraLeft  = "- **Agreed**: HUM10's four gates are adopted in PROTOCOL.md."
        $paraRight = "- **Agreed**: HUM10's four gates are adopted: -Verify mutation test, git archive HEAD checkout, env-qualified counts, and live smoke log."
        $paraShared = @(Get-SharedAgreedLines $paraLeft $paraRight)
        if ($paraShared.Count -eq 1 -and ($paraShared[0] -match 'HUM10')) {
            Add-Pass "HUM13_AGREED_PARAPHRASE"
        } else {
            Add-Fail "HUM13_AGREED_PARAPHRASE count=$($paraShared.Count)"
        }

        $revBoardPath = Join-Path $env:TEMP ("blackboard-hum13-rev-" + [guid]::NewGuid().ToString("N") + ".md")
        $revSavedBoard = $script:BlackboardPath
        $revSavedAlign = $txtAlignment.Text
        $revSavedDirty = $script:FormDirty
        $revSavedPhase = Get-PhaseString
        $revSavedS1 = $cbSeat1Client.SelectedItem
        $revSavedS2 = $cbSeat2Client.SelectedItem
        try {
            $cbSeat1Client.SelectedItem = "Antigravity"
            $cbSeat2Client.SelectedItem = "Hermes"
            $revContent = @(
                "# Dual-Session Agent Blackboard",
                "",
                "> **Flow Control**: ``🟢 GO``",
                "> **Project Phase**: ``review``",
                "",
                "## Agent Roles & Safety",
                "",
                "| Participant | Active Role | Status | Sign-off (Complete) |",
                "|-------------|-------------|--------|---------------------|",
                "| **Human (Lead)** | ``lead`` | Active | [ ] |",
                "| **Antigravity** | ``review`` | Active | [ ] |",
                "| **Hermes** | ``implement`` | Active | [ ] |",
                "",
                "## Current Objective & Prompt",
                "",
                "HUM13 review promote test",
                "",
                "## Alignment & Agreed Decisions",
                "",
                "",
                "",
                "## Bugs",
                "",
                "_None_",
                "",
                "## Working Notes & Scratchpads",
                "",
                "### Human (Lead)",
                "- Active steering notes.",
                "",
                "### Antigravity Scratchpad",
                "- **Agreed**: HUM13 review-phase decision lands in Alignment.",
                "",
                "### Hermes Scratchpad",
                "- **Agree**"
            ) -join "`r`n"
            [System.IO.File]::WriteAllText($revBoardPath, $revContent, (New-Object System.Text.UTF8Encoding($false)))
            $script:BlackboardPath = $revBoardPath
            $script:FormDirty = $false
            $txtAlignment.Text = ""
            Load-BlackboardIntoUI -fromTimer:$false
            $revCount1 = @(Get-AgreedSentences $txtAlignment.Text).Count
            Load-BlackboardIntoUI -fromTimer:$false
            $revCount2 = @(Get-AgreedSentences $txtAlignment.Text).Count
            if ($txtAlignment.Text -match 'HUM13 review-phase decision') {
                Add-Pass "ALIGN_PROMOTE_IN_REVIEW"
            } else {
                Add-Fail "ALIGN_PROMOTE_IN_REVIEW align=[$($txtAlignment.Text)]"
            }

            # Widened PROMOTE_IDEMPOTENT: populated Alignment against two-pad paraphrases (trailing parentheticals + cell keys) must stay constant across two loads.
            $popContent = @(
                "# Dual-Session Agent Blackboard",
                "",
                "> **Flow Control**: ``🟢 GO``",
                "> **Project Phase**: ``discuss``",
                "",
                "## Agent Roles & Safety",
                "",
                "| Participant | Active Role | Status | Sign-off (Complete) |",
                "|-------------|-------------|--------|---------------------|",
                "| **Human (Lead)** | ``lead`` | Active | [ ] |",
                "| **Antigravity** | ``advise`` | Active | [ ] |",
                "| **Hermes** | ``advise`` | Active | [ ] |",
                "",
                "## Current Objective & Prompt",
                "",
                "HUM20 populated Alignment idempotency test",
                "",
                "## Alignment & Agreed Decisions",
                "",
                "- **Agreed**: [AG-20] the ``hum12_stats_disposition`` cell is updated to ``Fix, keep stats …`` decided by ``Hermes + Antigravity``; it is no longer an open question.",
                "",
                "- **Agreed**: [AG-25] the Alignment section is restored from the 19:41:04 archive as part of this change, not left empty. (lands after the dedupe fix is green and survives two load/save cycles).",
                "",
                "## Bugs",
                "",
                "_None_",
                "",
                "## Working Notes & Scratchpads",
                "",
                "### Human (Lead)",
                "- Active steering notes.",
                "",
                "### Antigravity Scratchpad",
                "- **Agreed**: ``hum12_stats_disposition`` is ``Fix, keep stats (wire `$btnStats click + filter/totals + kickoff attribution)`` (``Hermes + Antigravity``).",
                "- **Agreed**: the Alignment section is restored from the 19:41:04 archive as part of this change, not left empty.",
                "",
                "### Hermes Scratchpad",
                "- **Agree**"
            ) -join "`r`n"
            [System.IO.File]::WriteAllText($revBoardPath, $popContent, (New-Object System.Text.UTF8Encoding($false)))
            $txtAlignment.Text = ""
            Load-BlackboardIntoUI -fromTimer:$false
            $popCount1 = @(Get-AgreedSentences $txtAlignment.Text).Count
            Load-BlackboardIntoUI -fromTimer:$false
            $popCount2 = @(Get-AgreedSentences $txtAlignment.Text).Count
            if ($revCount1 -eq 1 -and $revCount2 -eq 1 -and $popCount1 -eq 2 -and $popCount2 -eq 2) {
                Add-Pass "PROMOTE_IDEMPOTENT"
            } else {
                Add-Fail "PROMOTE_IDEMPOTENT rev=$revCount1/$revCount2 pop=$popCount1/$popCount2"
            }
        } finally {
            $cbSeat1Client.SelectedItem = $revSavedS1
            $cbSeat2Client.SelectedItem = $revSavedS2
            $script:BlackboardPath = $revSavedBoard
            $txtAlignment.Text = $revSavedAlign
            $script:FormDirty = $revSavedDirty
            if ($revSavedPhase) { Set-Phase $revSavedPhase }
            if ($revSavedBoard -and (Test-Path -LiteralPath $revSavedBoard)) { Load-BlackboardIntoUI -fromTimer:$false }
            if (Test-Path -LiteralPath $revBoardPath) { Remove-Item -LiteralPath $revBoardPath -Force -ErrorAction SilentlyContinue }
        }

        # HUM20: a decision already promoted in an earlier round (present in a history archive) must
        # not be re-promoted when its live Alignment row is retired — the promote treats archived
        # decisions as already present, so the section stops re-growing on every load.
        $archDir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-hum20-" + [guid]::NewGuid().ToString('N'))
        $archUtf8 = New-Object System.Text.UTF8Encoding($false)
        New-Item -ItemType Directory -Force -Path (Join-Path $archDir "history") | Out-Null
        $archLine = "HUM20 archived decision must not re-promote"
        [System.IO.File]::WriteAllText((Join-Path $archDir "history\arch.md"), ("## Alignment & Agreed Decisions`r`n`r`n`r`n## Bugs`r`n`r`n_None_`r`n`r`n## Working Notes & Scratchpads`r`n`r`n### Antigravity Scratchpad`r`n- **Agreed**: [AG-1] $archLine`r`n"), $archUtf8)
        $archBoard = Join-Path $archDir "blackboard.md"
        $archBoardText = @(
            "# Dual-Session Agent Blackboard","",
            "> **Flow Control**: ``🟢 GO``","> **Project Phase**: ``review``","",
            "## Alignment & Agreed Decisions","","",
            "## Bugs","","_None_","",
            "## Working Notes & Scratchpads","",
            "### Human (Lead)","",
            "### Antigravity Scratchpad","- **Agreed**: $archLine","",
            "### Hermes Scratchpad","- **Agreed**: $archLine"
        ) -join "`r`n"
        [System.IO.File]::WriteAllText($archBoard, $archBoardText, $archUtf8)
        $archSavedBoard = $script:BlackboardPath
        $archSavedAlign = $txtAlignment.Text
        $archSavedDirty = $script:FormDirty
        try {
            $script:BlackboardPath = $archBoard
            $script:FormDirty = $false
            $txtAlignment.Text = ""
            Load-BlackboardIntoUI -fromTimer:$false
            if ($txtAlignment.Text -match [regex]::Escape($archLine)) {
                Add-Fail "HUM20_NO_REPROMOTE_ARCHIVED align=[$($txtAlignment.Text)]"
            } else {
                Add-Pass "HUM20_NO_REPROMOTE_ARCHIVED"
            }
        } finally {
            $script:BlackboardPath = $archSavedBoard
            $txtAlignment.Text = $archSavedAlign
            $script:FormDirty = $archSavedDirty
            if ($archSavedBoard -and (Test-Path -LiteralPath $archSavedBoard)) { Load-BlackboardIntoUI -fromTimer:$false }
            Remove-Item -LiteralPath $archDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        # HUM1: Hermes Profile & Geometry Assert
        if ($exampleRaw -notmatch '"Hermes Agent"' -or $exampleRaw -notmatch 'NousResearchInc\.HermesAgent_sznbd6dv1j3v4!HermesBundled') {
            Add-Fail "HERMES_PROFILE example missing Hermes Agent or AUMID"
        } else {
            $hCfg = Get-ClientConfiguration
            $hGeom = Get-ClientComposerGeometry -ClientName "Hermes" -DefaultYFromBottom 50 -DefaultWidthPercent 50
            $dGeom = Get-ClientComposerGeometry -ClientName "DeepSeek" -DefaultYFromBottom 110 -DefaultWidthPercent 50
            if ($hCfg.profiles.PSObject.Properties['Hermes'] -and $hGeom.YFromBottom -eq 50 -and $hGeom.YFromBottom -ne $dGeom.YFromBottom) {
                Add-Pass "HERMES_PROFILE"
            } else {
                Add-Fail "HERMES_PROFILE cfg=$($null -ne $hCfg.profiles.PSObject.Properties['Hermes']) hY=$($hGeom.YFromBottom) dY=$($dGeom.YFromBottom)"
            }
        }

        # HUM2: Seat identity from board role table + suffix-tolerant round-trip + duplicate collapse
        $hum2Path = Join-Path $env:TEMP ("blackboard-hum2-" + [guid]::NewGuid().ToString("N") + ".md")
        $hum2SavedS1 = $cbSeat1Client.SelectedItem
        $hum2SavedS2 = $cbSeat2Client.SelectedItem
        $hum2SavedBoard = $script:BlackboardPath
        try {
            $hum2Board = @(
                "# Dual-Session Agent Blackboard",
                "",
                "> **Flow Control**: ``🟢 GO``",
                "> **Project Phase**: ``discuss``",
                "",
                "## Agent Roles & Safety",
                "",
                "| Participant | Active Role | Status | Sign-off (Complete) |",
                "|-------------|-------------|--------|---------------------|",
                "| **Human (Lead)** | ``lead`` | Active | [ ] |",
                "| **Antigravity** | ``advise`` | Active | [ ] |",
                "| **DeepSeek** | ``advise`` | Active | [ ] |",
                "",
                "## Current Objective & Prompt",
                "",
                "HUM2 roundtrip test",
                "",
                "## Alignment & Agreed Decisions",
                "",
                "## Bugs",
                "",
                "_None_",
                "",
                "## Working Notes & Scratchpads",
                "",
                "### Human (Lead)",
                "- Active steering notes.",
                "",
                "### Antigravity Scratchpad",
                "- Seat 1 Antigravity note alpha",
                "",
                "### DeepSeek Scratchpad",
                "- (DeepSeek updates here)",
                "",
                "### DeepSeek Scratchpad",
                "- Seat 2 DeepSeek note beta",
                "",
                "### DeepSeek Scratchpad — discuss turn 2",
                "- Seat 2 decorated heading note gamma"
            ) -join "`r`n"
            [System.IO.File]::WriteAllText($hum2Path, $hum2Board, [System.Text.Encoding]::UTF8)

            $parsedSeats = Get-BoardSeatsFromFile -Path $hum2Path
            if ($parsedSeats.Seat1 -eq "Antigravity" -and $parsedSeats.Seat2 -eq "DeepSeek") {
                Add-Pass "HUM2_SEAT_TABLE_TRUTH"
            } else {
                Add-Fail "HUM2_SEAT_TABLE_TRUTH s1=[$($parsedSeats.Seat1)] s2=[$($parsedSeats.Seat2)]"
            }

            $cbSeat1Client.SelectedItem = "Antigravity"
            $cbSeat2Client.SelectedItem = "DeepSeek"
            $script:BlackboardPath = $hum2Path
            $script:ObjectiveBaselineSet = $false
            $script:AlignmentBaselineSet = $false
            Save-BlackboardContent -customPath $hum2Path
            $after1 = [System.IO.File]::ReadAllText($hum2Path, [System.Text.Encoding]::UTF8)
            $p1After1 = Get-SeatScratchpadFromRaw -Raw $after1 -SeatName "Antigravity" -OtherSeatName "DeepSeek" -Slot 1
            $p2After1 = Get-SeatScratchpadFromRaw -Raw $after1 -SeatName "DeepSeek" -OtherSeatName "Antigravity" -Slot 2

            Save-BlackboardContent -customPath $hum2Path
            $after2 = [System.IO.File]::ReadAllText($hum2Path, [System.Text.Encoding]::UTF8)
            $p1After2 = Get-SeatScratchpadFromRaw -Raw $after2 -SeatName "Antigravity" -OtherSeatName "DeepSeek" -Slot 1
            $p2After2 = Get-SeatScratchpadFromRaw -Raw $after2 -SeatName "DeepSeek" -OtherSeatName "Antigravity" -Slot 2

            $h1Count = ([regex]::Matches($after2, '(?m)^###\s+Antigravity\s+Scratchpad')).Count
            $h2Count = ([regex]::Matches($after2, '(?m)^###\s+DeepSeek\s+Scratchpad')).Count
            $roundOk = ($h1Count -eq 1) -and ($h2Count -eq 1) -and
                       ($p1After1 -eq $p1After2) -and ($p2After1 -eq $p2After2) -and
                       ($p1After2 -match 'Seat 1 Antigravity note alpha') -and
                       ($p2After2 -notmatch 'Seat 1 Antigravity note alpha') -and
                       ($p2After2 -match 'Seat 2 DeepSeek note beta') -and
                       ($p2After2 -match 'Seat 2 decorated heading note gamma')
            if ($roundOk) {
                Add-Pass "HUM2_ROUNDTRIP_DUPLICATE_AND_SUFFIX"
            } else {
                Add-Fail "HUM2_ROUNDTRIP_DUPLICATE_AND_SUFFIX h1=$h1Count h2=$h2Count p1=[$p1After2] p2=[$p2After2]"
            }
        } finally {
            $script:BlackboardPath = $hum2SavedBoard
            if ($hum2SavedS1) { $cbSeat1Client.SelectedItem = $hum2SavedS1 }
            if ($hum2SavedS2) { $cbSeat2Client.SelectedItem = $hum2SavedS2 }
            if (Test-Path -LiteralPath $hum2Path) { Remove-Item -LiteralPath $hum2Path -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath "$hum2Path.bak") { Remove-Item -LiteralPath "$hum2Path.bak" -Force -ErrorAction SilentlyContinue }
        }

        # HUM3: Manual phase override while Auto-Step L3 is active
        $hum3SavedAuto = Get-AutoStepMode
        $hum3SavedPhase = Get-PhaseString
        try {
            Set-AutoStepMode "Off"
            Set-Phase "discuss"
            Set-RolesForPhase "discuss"
            Set-AutoStepMode "L3"
            $cbPhaseEnabledInL3 = [bool]$cbPhase.IsEnabled
            $script:SuppressPhaseAutoAdvance = $true
            $script:SuppressFormDirty = $true
            $chkSignHuman.IsChecked = $true
            $chkSignCursor.IsChecked = $true
            $chkSignGemini.IsChecked = $true
            $script:SuppressPhaseAutoAdvance = $false
            $script:SuppressFormDirty = $false
            $script:SuppressRoleDefault = $false
            $script:PhaseAdvanceGateLatched = $false
            # Simulate human manually picking 'implement' in the ComboBox
            for ($pi = 0; $pi -lt $cbPhase.Items.Count; $pi++) {
                $pToken = (([string]$cbPhase.Items[$pi].Content) -split " ")[0].ToLower()
                if ($pToken -eq "implement") {
                    $cbPhase.SelectedIndex = $pi
                    break
                }
            }
            $phaseAfterManual = Get-PhaseString
            $latchedAfterManual = [bool]$script:PhaseAdvanceGateLatched
            $signsCleared = (-not $chkSignHuman.IsChecked) -and (-not $chkSignCursor.IsChecked) -and (-not $chkSignGemini.IsChecked)
            $rolesApplied = ($cbCursorRole.Text -eq "review" -and $cbGeminiRole.Text -eq "review")
            Check-PhaseAutoAdvance
            $phaseAfterCheck = Get-PhaseString
            # Recovery assertion: after manual override, checking all 3 sign-offs must release the latch and advance once.
            $script:SuppressPhaseAutoAdvance = $false
            $chkSignHuman.IsChecked = $true
            $chkSignCursor.IsChecked = $true
            $chkSignGemini.IsChecked = $true
            $phaseAfterSignoff = Get-PhaseString
            $latchAfterSignoff = [bool]$script:PhaseAdvanceGateLatched
            if ($cbPhaseEnabledInL3 -and $phaseAfterManual -eq "implement" -and $phaseAfterCheck -eq "implement" -and $latchedAfterManual -and $signsCleared -and $rolesApplied -and $phaseAfterSignoff -eq "review" -and -not $latchAfterSignoff) {
                Add-Pass "PHASE_MANUAL_OVERRIDE_L3"
            } else {
                Add-Fail "PHASE_MANUAL_OVERRIDE_L3 enabled=$cbPhaseEnabledInL3 p1=$phaseAfterManual p2=$phaseAfterCheck p3=$phaseAfterSignoff latch=$latchedAfterManual latchAfter=$latchAfterSignoff cleared=$signsCleared roles=$rolesApplied ($($cbCursorRole.Text)/$($cbGeminiRole.Text))"
            }
        } finally {
            Set-AutoStepMode $hum3SavedAuto
            Set-Phase $hum3SavedPhase
        }

        # HUM4: Verified clipboard & click-target failure reporting
        $clipEmptyOk = (-not (Safe-SetClipboard "")) -and ($script:LastPasteStatus -match 'empty')
        $clickNullOk = (-not ([WinHelper]::ClickLowerComposer([IntPtr]::Zero, 110, 50))) -and (-not [string]::IsNullOrWhiteSpace([WinHelper]::LastError))
        if ($clipEmptyOk -and $clickNullOk) {
            Add-Pass "HUM4_PASTE_VERIFY_SAFE"
        } else {
            Add-Fail "HUM4_PASTE_VERIFY_SAFE clipEmpty=$clipEmptyOk clickNull=$clickNullOk err=[$([WinHelper]::LastError)]"
        }

        # HUM9: Hermes & DeepSeek new-chat handling via headless SendKeysLog shim (no desktop side effects)
        $origHermesVia = $script:ClientConfig.profiles.Hermes.newChatVia
        $origHermesKeys = $script:ClientConfig.profiles.Hermes.newChatKeys
        $origDsVia = $script:ClientConfig.profiles.DeepSeek.newChatVia
        $origDsKeys = $script:ClientConfig.profiles.DeepSeek.newChatKeys
        $origDshFocusShim = $script:HeadlessDshFocusShim
        $origDshFocusOk = $script:HeadlessDshFocusOk
        $origDshValShim = $script:HeadlessDshValueShim
        $origDshVal = $script:HeadlessDshValue
        $origDsSentinel = $script:HeadlessPasteSentinel
        $origDshNewSessionShim = $script:HeadlessDshNewSessionShim
        $origDshNewSessionInvokeOk = $script:HeadlessDshNewSessionInvokeOk
        $origDshNewSessionOk = $script:HeadlessDshNewSessionOk
        $origDshNewSessionCalls = $script:HeadlessDshNewSessionCalls
        $origDshCurrentSessionBlank = $script:HeadlessDshCurrentSessionBlank
        $origClientsPath = $script:ClientsConfigPath
        try {
            $script:HeadlessSendKeysShim = $true
            $script:HeadlessFocusShim = $true
            $script:HeadlessFocusOk = $true
            $script:HeadlessClickShim = $true
            $script:HeadlessClickOk = $true
            $script:HeadlessDshFocusShim = $true
            $script:HeadlessDshFocusOk = $true
            $script:HeadlessDshValueShim = $true
            $script:HeadlessDshValue = "kickoff HUM36-SENTINEL text"
            $script:HeadlessPasteSentinel = "HUM36-SENTINEL"
            $script:HeadlessDshNewSessionShim = $true
            $script:HeadlessDshNewSessionInvokeOk = $true
            $script:HeadlessDshNewSessionOk = $true
            $script:HeadlessDshNewSessionCalls = 0
            $script:HeadlessDshCurrentSessionBlank = $false

            # (a) Fail-closed path: explicit newChatVia = "none" must return $false, send nothing, and never click
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:ClientConfig.profiles.Hermes.newChatVia = "none"
            $failClosedOk = -not (Send-AgentChatPaste -clientName "Hermes" -newChat $true)
            $failClosedStatusOk = $script:LastPasteStatus -match 'new chat unverified'
            $failClosedNoKeys = $script:SendKeysLog.Count -eq 0
            $failClosedNoClick = $script:HeadlessClickCalls -eq 0

            # Also verify DeepSeek explicit newChatVia = "none" fails closed when newChat = $true
            $script:SendKeysLog.Clear()
            $script:HeadlessDshNewSessionCalls = 0
            $script:ClientConfig.profiles.DeepSeek.newChatVia = "none"
            $script:ClientConfig.profiles.DeepSeek.newChatKeys = ""
            $dsFailClosed = -not (Send-AgentChatPaste -clientName "DeepSeek" -newChat $true)
            $dsFailStatus = $script:LastPasteStatus -match 'new chat unverified'
            $dsFailNoKeys = $script:SendKeysLog.Count -eq 0
            $dsFailNoInvoke = $script:HeadlessDshNewSessionCalls -eq 0

            # (b) DeepSeek UIA path: token-by-token equivalent is the visible New session button;
            # stale ^n in the profile must be ignored when newChatVia is "uia".
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:HeadlessDshNewSessionCalls = 0
            $script:HeadlessDshCurrentSessionBlank = $false
            $script:ClientConfig.profiles.DeepSeek.newChatVia = "uia"
            $script:ClientConfig.profiles.DeepSeek.newChatKeys = "^n"
            $script:HeadlessDshNewSessionInvokeOk = $true
            $script:HeadlessDshNewSessionOk = $true
            $dsCfg = Get-ClientNewChatConfig -ClientName "DeepSeek" -DefaultVia "uia" -DefaultKeys ""
            $dsStaleKeysIgnored = ($dsCfg.Via -eq "uia") -and ($dsCfg.Keys -eq "")
            $dsOk = Send-AgentChatPaste -clientName "DeepSeek" -newChat $true
            $dsStatusOk = $script:LastPasteStatus -match 'new session'
            $dsOrderOk = (($script:SendKeysLog -join ',') -eq '^v,{ENTER}') -and ($script:HeadlessDshNewSessionCalls -eq 1) -and ($script:HeadlessClickCalls -eq 0)

            # (b2) UIA invoke failure MUST abort before ^v/{ENTER}
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:HeadlessDshNewSessionCalls = 0
            $script:HeadlessDshNewSessionInvokeOk = $false
            $dsInvokeFailOk = -not (Send-AgentChatPaste -clientName "DeepSeek" -newChat $true)
            $dsInvokeFailStatus = $script:LastPasteStatus -match 'New session button not found'
            $dsInvokeFailNoKeys = ($script:SendKeysLog.Count -eq 0) -and ($script:HeadlessDshNewSessionCalls -eq 1) -and ($script:HeadlessClickCalls -eq 0)
            $script:HeadlessDshNewSessionInvokeOk = $true

            # (b3) DeepSeek fresh-session verification failure MUST abort before ^v/{ENTER}
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:HeadlessDshNewSessionCalls = 0
            $script:HeadlessDshNewSessionOk = $false
            $dsUnverifiedOk = -not (Send-AgentChatPaste -clientName "DeepSeek" -newChat $true)
            $dsUnverifiedStatus = $script:LastPasteStatus -match 'selected session did not change'
            $dsUnverifiedNoKeys = ($script:SendKeysLog.Count -eq 0) -and ($script:HeadlessDshNewSessionCalls -eq 1)
            $script:HeadlessDshNewSessionOk = $true

            # (b4) An already-blank DSH session is already fresh. DSH's New session button
            # is a no-op there live, so do not invoke it or wait for an identity change.
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:HeadlessDshNewSessionCalls = 0
            $script:HeadlessDshCurrentSessionBlank = $true
            $dsBlankOk = Send-AgentChatPaste -clientName "DeepSeek" -newChat $true
            $dsBlankStatusOk = $script:LastPasteStatus -match 'new session'
            $dsBlankNoInvoke = ($script:HeadlessDshNewSessionCalls -eq 0) -and (($script:SendKeysLog -join ',') -eq '^v,{ENTER}') -and ($script:HeadlessClickCalls -eq 0)
            $script:HeadlessDshCurrentSessionBlank = $false

            # (c) Hermes Ctrl+N path: newChatVia = "keys", newChatKeys = "^n"
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:ClientConfig.profiles.Hermes.newChatVia = "keys"
            $script:ClientConfig.profiles.Hermes.newChatKeys = "^n"
            $hermesOk = Send-AgentChatPaste -clientName "Hermes" -newChat $true
            $hermesStatusOk = $script:LastPasteStatus -match 'new session'
            $idxN = $script:SendKeysLog.IndexOf("^n")
            $idxV = $script:SendKeysLog.IndexOf("^v")
            $hermesOrderOk = ($idxN -ge 0) -and ($idxV -gt $idxN) -and ($script:HeadlessClickCalls -eq 1)

            if ($failClosedOk -and $failClosedStatusOk -and $failClosedNoKeys -and $failClosedNoClick -and $dsFailClosed -and $dsFailStatus -and $dsFailNoKeys -and $dsFailNoInvoke -and $dsStaleKeysIgnored -and $dsOk -and $dsStatusOk -and $dsOrderOk -and $dsInvokeFailOk -and $dsInvokeFailStatus -and $dsInvokeFailNoKeys -and $dsUnverifiedOk -and $dsUnverifiedStatus -and $dsUnverifiedNoKeys -and $dsBlankOk -and $dsBlankStatusOk -and $dsBlankNoInvoke -and $hermesOk -and $hermesStatusOk -and $hermesOrderOk) {
                Add-Pass "HUM9_HERMES_NEWCHAT"
            } else {
                Add-Fail "HUM9_HERMES_NEWCHAT fc=$failClosedOk/$failClosedStatusOk/keys=$($script:SendKeysLog.Count)/clk=$($script:HeadlessClickCalls) dsFc=$dsFailClosed/$dsFailStatus/$dsFailNoKeys/$dsFailNoInvoke stale=$dsStaleKeysIgnored dsOk=$dsOk/$dsStatusOk/$dsOrderOk dsInv=$dsInvokeFailOk/$dsInvokeFailStatus/$dsInvokeFailNoKeys dsUnv=$dsUnverifiedOk/$dsUnverifiedStatus/$dsUnverifiedNoKeys dsBlank=$dsBlankOk/$dsBlankStatusOk/$dsBlankNoInvoke hm=$hermesOk/$hermesStatusOk/ord=$hermesOrderOk"
            }

            # HUM38: selected-session identity is the readiness proof; window title is ignored.
            $idBefore = [PSCustomObject]@{ Ok = $true; Title = "Old chat — DeepSeek Harness"; SelectedIds = @("42.1.100"); SelectedNames = @("Old chat"); SessionCount = 5; NewSessionCount = 0 }
            $idAfterBlankNew = [PSCustomObject]@{ Ok = $true; Title = "DeepSeek Harness"; SelectedIds = @("42.1.201"); SelectedNames = @("New Session now"); SessionCount = 6; NewSessionCount = 1 }
            $idChanged = Test-DshSessionChanged -Before $idBefore -After $idAfterBlankNew
            $idBeforeBlank = [PSCustomObject]@{ Ok = $true; Title = "DeepSeek Harness"; SelectedIds = @("42.1.100"); SelectedNames = @("New Session now"); SessionCount = 6; NewSessionCount = 1 }
            $idBlankToBlank = Test-DshSessionChanged -Before $idBeforeBlank -After $idAfterBlankNew
            $idAfterTitleOnly = [PSCustomObject]@{ Ok = $true; Title = "Auto title arrived — DeepSeek Harness"; SelectedIds = @("42.1.100"); SelectedNames = @("Old chat"); SessionCount = 5; NewSessionCount = 0 }
            $idTitleOnlyIgnored = -not (Test-DshSessionChanged -Before $idBefore -After $idAfterTitleOnly)
            $idAfterCountOnly = [PSCustomObject]@{ Ok = $true; Title = "DeepSeek Harness"; SelectedIds = @("42.1.100"); SelectedNames = @("Old chat"); SessionCount = 6; NewSessionCount = 1 }
            $idCountOnlyRejected = -not (Test-DshSessionChanged -Before $idBefore -After $idAfterCountOnly)
            $idAfterInvalid = [PSCustomObject]@{ Ok = $false; Title = "DeepSeek Harness"; SelectedIds = @("42.1.201"); SelectedNames = @("New Session now"); SessionCount = 6; NewSessionCount = 1 }
            $idInvalidRejected = -not (Test-DshSessionChanged -Before $idBefore -After $idAfterInvalid)
            $idBlankDetected = (Test-DshBlankSessionSnapshot -Snapshot $idBeforeBlank) -and (-not (Test-DshBlankSessionSnapshot -Snapshot $idBefore))
            if ($idChanged -and $idBlankToBlank -and $idTitleOnlyIgnored -and $idCountOnlyRejected -and $idInvalidRejected -and $idBlankDetected) {
                Add-Pass "HUM38_UIA_SESSION_IDENTITY"
            } else {
                Add-Fail "HUM38_UIA_SESSION_IDENTITY changed=$idChanged blank=$idBlankToBlank titleIgnored=$idTitleOnlyIgnored countOnlyRejected=$idCountOnlyRejected invalidRejected=$idInvalidRejected blankDetected=$idBlankDetected"
            }

            # HUM38: deterministic choice among the two visible "New session" buttons.
            $btnBrand = [PSCustomObject]@{ ClassName = "wtg9ga_brand wtg9ga_wide"; IsEnabled = $true; IsOffscreen = $false; Invokable = $true; Width = 264; Height = 24; Top = 321; RuntimeId = "42.788868.4.4.1.1245" }
            $btnSidebar = [PSCustomObject]@{ ClassName = "wtg9ga_newSession"; IsEnabled = $true; IsOffscreen = $false; Invokable = $true; Width = 256; Height = 38; Top = 359; RuntimeId = "42.788868.4.4.1.1257" }
            $btnDisabled = [PSCustomObject]@{ ClassName = "wtg9ga_newSession"; IsEnabled = $false; IsOffscreen = $false; Invokable = $true; Width = 256; Height = 38; Top = 0; RuntimeId = "42.788868.4.4.1.0001" }
            $btnTieA = [PSCustomObject]@{ ClassName = "css_newSession"; IsEnabled = $true; IsOffscreen = $false; Invokable = $true; Width = 100; Height = 20; Top = 400; RuntimeId = "42.1.002" }
            $btnTieB = [PSCustomObject]@{ ClassName = "css_newSession"; IsEnabled = $true; IsOffscreen = $false; Invokable = $true; Width = 100; Height = 20; Top = 400; RuntimeId = "42.1.001" }
            $btnChoice = Select-DshNewSessionButtonCandidate -Candidates @($btnBrand, $btnDisabled, $btnSidebar)
            $btnTieChoice = Select-DshNewSessionButtonCandidate -Candidates @($btnTieA, $btnTieB)
            $btnEmptyChoice = Select-DshNewSessionButtonCandidate -Candidates @($btnDisabled)
            $btnOk = ($null -ne $btnChoice) -and ($btnChoice.RuntimeId -eq $btnSidebar.RuntimeId)
            $btnTieOk = ($null -ne $btnTieChoice) -and ($btnTieChoice.RuntimeId -eq $btnTieB.RuntimeId)
            $btnEmptyOk = ($null -eq $btnEmptyChoice)
            if ($btnOk -and $btnTieOk -and $btnEmptyOk) {
                Add-Pass "HUM38_UIA_BUTTON_SELECTION"
            } else {
                Add-Fail "HUM38_UIA_BUTTON_SELECTION sidebar=$btnOk tie=$btnTieOk empty=$btnEmptyOk"
            }

            # HUM36/HUM38: DeepSeek config migrations (legacy none -> new UIA default; old keys/^n -> uia)
            $migTmp = Join-Path ([System.IO.Path]::GetTempPath()) ("hum36-mig-" + [System.Guid]::NewGuid().ToString("N"))
            New-Item -ItemType Directory -Path $migTmp -Force | Out-Null
            try {
                # Legacy pair: none + ""
                $legacyFile = Join-Path $migTmp "legacy.json"
                [System.IO.File]::WriteAllText($legacyFile, '{"profiles":{"DeepSeek":{"process":"DeepSeek Harness","newChatVia":"none","newChatKeys":""}}}', [System.Text.Encoding]::UTF8)
                $script:ClientsConfigPath = $legacyFile
                $migCfg = Get-ClientConfiguration
                $upgradedOk = ($migCfg.profiles.DeepSeek.newChatVia -eq "uia") -and ($migCfg.profiles.DeepSeek.newChatKeys -eq "") -and ($migCfg.profiles.DeepSeek.newChatMigrated -eq $true) -and ([int]$migCfg.profiles.DeepSeek.newChatSchemaVersion -eq 2)

                # Legacy shape with missing newChatKeys property
                $missingKeysFile = Join-Path $migTmp "missing-keys.json"
                [System.IO.File]::WriteAllText($missingKeysFile, '{"profiles":{"DeepSeek":{"process":"DeepSeek Harness","newChatVia":"none"}}}', [System.Text.Encoding]::UTF8)
                $script:ClientsConfigPath = $missingKeysFile
                $missingKeysCfg = Get-ClientConfiguration
                $missingKeysOk = ($missingKeysCfg.profiles.DeepSeek.newChatVia -eq "uia") -and ($missingKeysCfg.profiles.DeepSeek.newChatKeys -eq "") -and ($missingKeysCfg.profiles.DeepSeek.newChatMigrated -eq $true) -and ([int]$missingKeysCfg.profiles.DeepSeek.newChatSchemaVersion -eq 2)

                # Previous release default (keys/^n plus the old boolean marker) must once become UIA.
                $keysDefaultFile = Join-Path $migTmp "keys-default.json"
                [System.IO.File]::WriteAllText($keysDefaultFile, '{"profiles":{"DeepSeek":{"process":"DeepSeek Harness","newChatVia":"keys","newChatKeys":"^n","newChatMigrated":true}}}', [System.Text.Encoding]::UTF8)
                $script:ClientsConfigPath = $keysDefaultFile
                $keysDefaultCfg = Get-ClientConfiguration
                $keysDefaultOk = ($keysDefaultCfg.profiles.DeepSeek.newChatVia -eq "uia") -and ($keysDefaultCfg.profiles.DeepSeek.newChatKeys -eq "") -and ([int]$keysDefaultCfg.profiles.DeepSeek.newChatSchemaVersion -eq 2)

                # Persistence round-trip: save migrated config, reload, confirm uia/""/v2 persist
                $rtFile = Join-Path $migTmp "roundtrip.json"
                [System.IO.File]::WriteAllText($rtFile, ($migCfg | ConvertTo-Json -Depth 10), [System.Text.Encoding]::UTF8)
                $script:ClientsConfigPath = $rtFile
                $rtCfg = Get-ClientConfiguration
                $rtMigOk = ($rtCfg.profiles.DeepSeek.newChatVia -eq "uia") -and ($rtCfg.profiles.DeepSeek.newChatKeys -eq "") -and ($rtCfg.profiles.DeepSeek.newChatMigrated -eq $true) -and ([int]$rtCfg.profiles.DeepSeek.newChatSchemaVersion -eq 2)

                # Explicit opt-out round-trip: set none/"" at schema v2, save, reload, confirm opt-out sticks
                $rtCfg.profiles.DeepSeek.newChatVia = "none"
                $rtCfg.profiles.DeepSeek.newChatKeys = ""
                [System.IO.File]::WriteAllText($rtFile, ($rtCfg | ConvertTo-Json -Depth 10), [System.Text.Encoding]::UTF8)
                $optCfg = Get-ClientConfiguration
                $optOutOk = ($optCfg.profiles.DeepSeek.newChatVia -eq "none") -and ($optCfg.profiles.DeepSeek.newChatKeys -eq "") -and ([int]$optCfg.profiles.DeepSeek.newChatSchemaVersion -eq 2)

                # A pre-versioned explicit opt-out (migrated=true, none) must stay none and gain v2.
                $legacyOptOutFile = Join-Path $migTmp "legacy-optout.json"
                [System.IO.File]::WriteAllText($legacyOptOutFile, '{"profiles":{"DeepSeek":{"process":"DeepSeek Harness","newChatVia":"none","newChatKeys":"","newChatMigrated":true}}}', [System.Text.Encoding]::UTF8)
                $script:ClientsConfigPath = $legacyOptOutFile
                $legacyOptOutCfg = Get-ClientConfiguration
                $legacyOptOutOk = ($legacyOptOutCfg.profiles.DeepSeek.newChatVia -eq "none") -and ($legacyOptOutCfg.profiles.DeepSeek.newChatKeys -eq "") -and ([int]$legacyOptOutCfg.profiles.DeepSeek.newChatSchemaVersion -eq 2)

                # A deliberate keys/^n override at schema v2 is preserved (migration runs only once).
                $explicitKeysFile = Join-Path $migTmp "explicit-keys.json"
                [System.IO.File]::WriteAllText($explicitKeysFile, '{"profiles":{"DeepSeek":{"process":"DeepSeek Harness","newChatVia":"keys","newChatKeys":"^n","newChatMigrated":true,"newChatSchemaVersion":2}}}', [System.Text.Encoding]::UTF8)
                $script:ClientsConfigPath = $explicitKeysFile
                $explicitKeysCfg = Get-ClientConfiguration
                $explicitKeysOk = ($explicitKeysCfg.profiles.DeepSeek.newChatVia -eq "keys") -and ($explicitKeysCfg.profiles.DeepSeek.newChatKeys -eq "^n") -and ([int]$explicitKeysCfg.profiles.DeepSeek.newChatSchemaVersion -eq 2)

                if ($upgradedOk -and $missingKeysOk -and $keysDefaultOk -and $rtMigOk -and $optOutOk -and $legacyOptOutOk -and $explicitKeysOk) {
                    Add-Pass "HUM36_DEEPSEEK_MIGRATION"
                } else {
                    Add-Fail "HUM36_DEEPSEEK_MIGRATION upgraded=$upgradedOk missingKeys=$missingKeysOk keysDefault=$keysDefaultOk rtMig=$rtMigOk optOut=$optOutOk legacyOptOut=$legacyOptOutOk explicitKeys=$explicitKeysOk"
                }
            } finally {
                $script:ClientsConfigPath = $origClientsPath
                Remove-Item -LiteralPath $migTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        } finally {
            $script:HeadlessSendKeysShim = $false
            $script:HeadlessFocusShim = $false
            $script:HeadlessClickShim = $false
            $script:HeadlessDshFocusShim = $origDshFocusShim
            $script:HeadlessDshFocusOk = $origDshFocusOk
            $script:HeadlessDshValueShim = $origDshValShim
            $script:HeadlessDshValue = $origDshVal
            $script:HeadlessPasteSentinel = $origDsSentinel
            $script:HeadlessDshNewSessionShim = $origDshNewSessionShim
            $script:HeadlessDshNewSessionInvokeOk = $origDshNewSessionInvokeOk
            $script:HeadlessDshNewSessionOk = $origDshNewSessionOk
            $script:HeadlessDshNewSessionCalls = $origDshNewSessionCalls
            $script:HeadlessDshCurrentSessionBlank = $origDshCurrentSessionBlank
            $script:ClientsConfigPath = $origClientsPath
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:ClientConfig.profiles.Hermes.newChatVia = $origHermesVia
            $script:ClientConfig.profiles.Hermes.newChatKeys = $origHermesKeys
            $script:ClientConfig.profiles.DeepSeek.newChatVia = $origDsVia
            $script:ClientConfig.profiles.DeepSeek.newChatKeys = $origDsKeys
        }

        # HUM11: Antigravity prompt-box focus verification (UIA Edit "Message" -> geometry fallback -> fail closed)
        try {
            $script:HeadlessSendKeysShim = $true
            $script:HeadlessFocusShim = $true
            $script:HeadlessFocusOk = $true
            $script:HeadlessClickShim = $true
            $script:HeadlessUiaFocusShim = $true

            # (a) Fail closed: UIA focus false and geometry click false -> returns $false, zero keystrokes, non-ok status
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:HeadlessUiaFocusOk = $false
            $script:HeadlessClickOk = $false
            $agFailOk = -not (Send-AgentChatPaste -clientName "Antigravity" -newChat $false)
            $agFailStatus = $script:LastPasteStatus -match 'not focused|unverified'
            $agFailNoKeys = $script:SendKeysLog.Count -eq 0

            # (b) UIA focus succeeds -> pastes without geometry click
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:HeadlessUiaFocusOk = $true
            $script:HeadlessClickOk = $false
            $agUiaOk = (Send-AgentChatPaste -clientName "Antigravity" -newChat $false) -and ($script:LastPasteStatus -eq "ok") -and ($script:HeadlessClickCalls -eq 0) -and ($script:SendKeysLog.IndexOf("^v") -ge 0) -and ($script:SendKeysLog.IndexOf("{ENTER}") -gt $script:SendKeysLog.IndexOf("^v"))

            # (c) UIA focus fails, geometry click succeeds -> clicks once and pastes
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
            $script:HeadlessUiaFocusOk = $false
            $script:HeadlessClickOk = $true
            $agGeomOk = (Send-AgentChatPaste -clientName "Antigravity" -newChat $false) -and ($script:LastPasteStatus -eq "ok") -and ($script:HeadlessClickCalls -eq 1) -and ($script:SendKeysLog.IndexOf("^v") -ge 0)

            if ($agFailOk -and $agFailStatus -and $agFailNoKeys -and $agUiaOk -and $agGeomOk) {
                Add-Pass "HUM11_AG_FOCUS"
            } else {
                Add-Fail "HUM11_AG_FOCUS fc=$agFailOk/$agFailStatus/keys=$($script:SendKeysLog.Count) uia=$agUiaOk geom=$agGeomOk"
            }
        } finally {
            $script:HeadlessSendKeysShim = $false
            $script:HeadlessFocusShim = $false
            $script:HeadlessClickShim = $false
            $script:HeadlessUiaFocusShim = $false
            $script:HeadlessUiaFocusOk = $true
            $script:HeadlessClickOk = $true
            $script:SendKeysLog.Clear()
            $script:HeadlessClickCalls = 0
        }

        # HUM2 fenced-code heading edge + HUM5 Bugs clobber check
        $fencedBoard = @(
            "### Antigravity Scratchpad",
            "- Real Antigravity note",
            "``````markdown",
            "### DeepSeek Scratchpad",
            "- Quoted inside fence",
            "``````",
            "- Still Antigravity note",
            "",
            "### DeepSeek Scratchpad",
            "- Real DeepSeek note"
        ) -join "`n"
        $fencedA = Get-SeatScratchpadFromRaw -Raw $fencedBoard -SeatName "Antigravity" -OtherSeatName "DeepSeek" -Slot 1
        $fencedD = Get-SeatScratchpadFromRaw -Raw $fencedBoard -SeatName "DeepSeek" -OtherSeatName "Antigravity" -Slot 2
        if (($fencedA -match 'Still Antigravity note') -and ($fencedD -eq '- Real DeepSeek note')) {
            Add-Pass "HUM2_FENCED_HEADING_SAFE"
        } else {
            Add-Fail "HUM2_FENCED_HEADING_SAFE a=[$fencedA] d=[$fencedD]"
        }

        # HUM5: Lease clock-skew tolerance & whole-file Objective/Bugs/Human clobber protection
        $savedBugsBase = $script:LastLoadedBugs
        $savedBugsSet = $script:BugsBaselineSet
        $savedHumanBase = $script:LastLoadedHumanNotes
        $savedHumanSet = $script:HumanNotesBaselineSet
        try {
            $script:LastLoadedBugs = ""
            $script:BugsBaselineSet = $true
            $script:LastLoadedHumanNotes = "- Active steering notes."
            $script:HumanNotesBaselineSet = $true
            $diskExtraRaw = "## Bugs`r`n`r`n- Disk bug 1`r`n`r`n---`r`n`r`n### Human (Lead)`r`n- Updated steering`r`n`r`n### Antigravity Scratchpad`r`n- note"
            $bugsDisk = Resolve-BugsSaveText -Textbox "" -DiskRaw $diskExtraRaw
            $bugsConf = Resolve-BugsSaveText -Textbox "- Box bug 2" -DiskRaw $diskExtraRaw
            $humanDisk = Resolve-HumanNotesSaveText -Textbox "- Active steering notes." -DiskRaw $diskExtraRaw
            $humanConf = Resolve-HumanNotesSaveText -Textbox "- Box steering" -DiskRaw $diskExtraRaw
            if ($bugsDisk.Source -eq "disk" -and $bugsDisk.Text -eq "- Disk bug 1" -and $bugsConf.Source -eq "conflict" -and $humanDisk.Source -eq "disk" -and $humanConf.Source -eq "conflict") {
                Add-Pass "HUM5_BUGS_AND_HUMAN_CLOBBER"
            } else {
                Add-Fail "HUM5_BUGS_AND_HUMAN_CLOBBER bD=$($bugsDisk.Source) bC=$($bugsConf.Source) hD=$($humanDisk.Source) hC=$($humanConf.Source)"
            }
        } finally {
            $script:LastLoadedBugs = $savedBugsBase
            $script:BugsBaselineSet = $savedBugsSet
            $script:LastLoadedHumanNotes = $savedHumanBase
            $script:HumanNotesBaselineSet = $savedHumanSet
        }
        $skewFresh = -not (Test-BoardLeaseStale ([pscustomobject]@{ acquiredUtc = [datetime]::UtcNow.AddSeconds(-40).ToString("o"); ttlSeconds = 30 }))
        $skewStale = Test-BoardLeaseStale ([pscustomobject]@{ acquiredUtc = [datetime]::UtcNow.AddMinutes(-5).ToString("o"); ttlSeconds = 30 })
        $savedObjBase = $script:LastLoadedObjective
        $savedObjSet = $script:ObjectiveBaselineSet
        try {
            $script:LastLoadedObjective = "HUM1: original"
            $script:ObjectiveBaselineSet = $true
            $diskChangedRaw = "## Current Objective & Prompt`r`n`r`nHUM1: updated on disk`r`n`r`n---"
            $resDiskWins = Resolve-ObjectiveSaveText -Textbox "HUM1: original" -DiskRaw $diskChangedRaw
            $resConflict = Resolve-ObjectiveSaveText -Textbox "HUM1: edited in UI" -DiskRaw $diskChangedRaw
            if ($skewFresh -and $skewStale -and $resDiskWins.Source -eq "disk" -and $resDiskWins.Text -eq "HUM1: updated on disk" -and $resConflict.Source -eq "conflict") {
                Add-Pass "HUM5_UNC_SKEW_AND_CLOBBER"
            } else {
                Add-Fail "HUM5_UNC_SKEW_AND_CLOBBER skewFresh=$skewFresh skewStale=$skewStale disk=$($resDiskWins.Source) conflict=$($resConflict.Source)"
            }
        } finally {
            $script:LastLoadedObjective = $savedObjBase
            $script:ObjectiveBaselineSet = $savedObjSet
        }

        # Objective Submit & Item Code Generation Assert
        $txtPrompt.Text = ""
        $txtNewObjectiveItem.Text = "First human issue"
        $btnSubmitObjectiveItem.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($txtPrompt.Text -notmatch 'HUM1:\s*First human issue') { Add-Fail "Objective submit did not add HUM1" } else { Add-Pass "OBJ_SUBMIT_1" }
        $txtNewObjectiveItem.Text = "Second human issue"
        $btnSubmitObjectiveItem.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($txtPrompt.Text -notmatch 'HUM2:\s*Second human issue') { Add-Fail "Objective submit did not add HUM2" } else { Add-Pass "OBJ_SUBMIT_2" }

        $txtHumanNotes.Text = "existing note"
        $txtNewNoteItem.Text = "shared workspace note"
        $btnSubmitNoteItem.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($txtHumanNotes.Text -notmatch 'shared workspace note') {
            Add-Fail "NOTE_SUBMIT_MISSING"
        } elseif ($txtHumanNotes.Text -match '(?m)^---\s*$') {
            Add-Fail "NOTE_SUBMIT_INJECTED_SEPARATOR"
        } else {
            Add-Pass "NOTE_SUBMIT_PLAIN"
        }

        # Debrief Empty Objective Guard Assert
        $txtPrompt.Text = ""
        Set-Phase "debrief"
        if ((Get-PhaseString) -eq "debrief") { Add-Fail "Set-Phase debrief allowed switch on empty prompt" } else { Add-Pass "DEBRIEF_EMPTY_OBJ_REFUSED" }
        $txtPrompt.Text = "HUM1: Active task retained for debrief"
        Set-Phase "debrief"
        if ((Get-PhaseString) -ne "debrief") { Add-Fail "Set-Phase debrief failed on non-empty prompt" } else { Add-Pass "DEBRIEF_NONEMPTY_OBJ_ALLOWED" }

        Set-AutoStepMode "L1"
        $chkGateSeat1.IsChecked = $true
        $chkGateSeat2.IsChecked = $false
        $chkSignHuman.IsChecked = $true
        $chkSignCursor.IsChecked = $false
        $chkSignGemini.IsChecked = $false
        if (Test-RequiredSignoffsMet -Mode "L1") { Add-Fail "L1 advanced with seat 1 gate on and unsigned" } else { Add-Pass "L1_GATE_ON_BLOCKS" }
        $chkGateSeat1.IsChecked = $false
        if (-not (Test-RequiredSignoffsMet -Mode "L1")) { Add-Fail "L1 blocked when seat 1 gate was off" } else { Add-Pass "L1_GATE_OFF_ALLOWS" }
        $chkGateSeat1.IsChecked = $true
        $chkGateSeat2.IsChecked = $true

        # Close Project 3-Signoff Guard & AI Gate Check Assert
        $chkGateSeat1.IsChecked = $true
        $chkGateSeat2.IsChecked = $true
        $chkSignHuman.IsChecked = $false
        $chkSignCursor.IsChecked = $true
        $chkSignGemini.IsChecked = $true
        $closeRes = Invoke-CloseProjectWorkflow -promptConfirm $false
        if ($closeRes -ne $false) { Add-Fail "Close Project permitted close without human sign-off" } else { Add-Pass "CLOSE_HUMAN_REQUIRED" }

        # AI Gate OFF does not require that seat. Do not run the full close workflow here.
        $chkSignHuman.IsChecked = $true
        $chkSignCursor.IsChecked = $false
        $chkSignGemini.IsChecked = $true
        $chkGateSeat1.IsChecked = $false
        $need1 = Test-SeatRequired $cbCursorRole (Get-Seat1Client) $chkGateSeat1
        if ($need1 -or -not $chkSignHuman.IsChecked) { Add-Fail "Close Project failed when Gate 1 was OFF" } else { Add-Pass "CLOSE_AI_GATE1_OFF_BYPASS" }

        # Restore gates
        $chkGateSeat1.IsChecked = $true
        $chkGateSeat2.IsChecked = $true
        $chkSignHuman.IsChecked = $false
        $chkSignCursor.IsChecked = $false
        $chkSignGemini.IsChecked = $false

        $seat2Name = Get-Seat2Client
        $qTick = [char]96
        $tickBoard = @"
## Agent Roles & Safety

| Participant | Active Role | Status | Sign-off (Complete) |
|-------------|-------------|--------|---------------------|
| **Human (Lead)** | ${qTick}lead${qTick} | Active | [ ] |
| **Cursor** | ${qTick}implement${qTick} | Active | [x] |
| **$seat2Name** | ${qTick}review${qTick} | Active | [x] |

### Cursor Scratchpad
- Role notes with no sign-off token.

### $seat2Name Scratchpad
- Role notes with no sign-off token.
"@
        $chkSignCursor.IsChecked = $false
        $chkSignGemini.IsChecked = $false
        Sync-SignoffCheckboxes $tickBoard
        $cursorKept = [bool]$chkSignCursor.IsChecked
        $seat2Kept = [bool]$chkSignGemini.IsChecked
        $cursorMark = if ($chkSignCursor.IsChecked) { "[x]" } else { "[ ]" }
        $seat2Mark = if ($chkSignGemini.IsChecked) { "[x]" } else { "[ ]" }
        if ($cursorKept -and $seat2Kept -and $cursorMark -eq "[x]" -and $seat2Mark -eq "[x]") {
            Add-Pass "SIGNOFF_TABLE_SURVIVES"
        } else {
            Add-Fail "SIGNOFF_TABLE_SURVIVES cursor=$cursorMark seat2=$seat2Mark"
        }
        $chkSignCursor.IsChecked = $false
        $chkSignGemini.IsChecked = $false

        $clearBoard = @"
## Agent Roles & Safety

| Participant | Active Role | Status | Sign-off (Complete) |
|-------------|-------------|--------|---------------------|
| **Human (Lead)** | ${qTick}lead${qTick} | Active | [ ] |
| **Cursor** | ${qTick}implement${qTick} | Active | [ ] |
| **$seat2Name** | ${qTick}review${qTick} | Active | [ ] |

### Cursor Scratchpad

### $seat2Name Scratchpad
"@
        $chkSignCursor.IsChecked = $true
        $chkSignGemini.IsChecked = $true
        Sync-SignoffCheckboxes $clearBoard
        $cursorCleared = -not [bool]$chkSignCursor.IsChecked
        $seat2Cleared = -not [bool]$chkSignGemini.IsChecked
        if ($cursorCleared -and $seat2Cleared) {
            Add-Pass "SIGNOFF_TABLE_CLEARS"
        } else {
            Add-Fail "SIGNOFF_TABLE_CLEARS cursor=$([bool]$chkSignCursor.IsChecked) seat2=$([bool]$chkSignGemini.IsChecked)"
        }
        $chkSignCursor.IsChecked = $false
        $chkSignGemini.IsChecked = $false

        # Implement Phase Default Roles Assert
        Set-RolesForPhase "implement"
        $r1 = Get-NormalizedRole $cbCursorRole.Text
        $r2 = Get-NormalizedRole $cbGeminiRole.Text
        if (-not ($r1 -eq "review" -and $r2 -eq "review")) {
            Add-Fail "implement phase default roles invalid ($r1, $r2)"
        } else {
            Add-Pass "IMPLEMENT_DEFAULT_ROLES"
        }

        # Dual Implement Refusal Assert
        Set-ComboToRole $cbCursorRole "implement"
        Set-ComboToRole $cbGeminiRole "implement"
        Check-Safety
        if (-not (Test-DualImplementBlocked)) {
            Add-Fail "Dual implement role combination not flagged as blocked"
        } else {
            Add-Pass "DUAL_IMPLEMENT_DETECTED"
        }
        Invoke-CopyKickoffPrompt
        if ($txtStatus.Text -notmatch "Refused: Dual implement seats forbidden") {
            Add-Fail "Invoke-CopyKickoffPrompt did not refuse dual implement prompt"
        } else {
            Add-Pass "DUAL_IMPLEMENT_COPY_REFUSED"
        }

        # Gate Persistence & Implementation Scope Roundtrip Assert
        $origScope = [string]$cbImplementMode.Text
        $testScope = if ($origScope -match "Issue") { "Code" } else { "Submit GitHub Issues" }
        for ($i = 0; $i -lt $cbImplementMode.Items.Count; $i++) {
            if ([string]$cbImplementMode.Items[$i].Content -eq $testScope) {
                $cbImplementMode.SelectedIndex = $i
                break
            }
        }
        Set-ComboToRole $cbCursorRole "none"
        Save-BlackboardContent
        Load-BlackboardIntoUI
        if ($chkGateSeat1.IsChecked -ne $false) { Add-Fail "GateSeat1 did not persist false for none role" } else { Add-Pass "GATE_PERSIST" }
        if ([string]$cbImplementMode.Text -notmatch [regex]::Escape($testScope)) { Add-Fail "ImplementationScope did not roundtrip" } else { Add-Pass "SCOPE_ROUNDTRIP" }
        Set-ComboToRole $cbCursorRole "review"
        Set-ComboToRole $cbGeminiRole "review"
        $chkGateSeat1.IsChecked = $true
        $chkGateSeat2.IsChecked = $true
        Save-BlackboardContent

        # Workflow Presets & Implementation Scope Separation Assert
        $scopeBefore = [string]$cbImplementMode.Text
        for ($i = 0; $i -lt $cbPresets.Items.Count; $i++) {
            if ([string]$cbPresets.Items[$i].Tag -eq "Refactor") { $cbPresets.SelectedIndex = $i; break }
        }
        Apply-SelectedWorkflowPreset
        if ($script:EnabledPhases -notcontains "plan" -or $script:EnabledPhases -contains "pitch" -or $script:EnabledPhases -contains "closing") {
            Add-Fail "Refactor preset enabled phases incorrect: $($script:EnabledPhases -join ',')"
        } else {
            Add-Pass "PRESET_REFACTOR_PHASES"
        }
        if ([string]$cbImplementMode.Text -ne $scopeBefore) {
            Add-Fail "Preset changed Implementation Scope unexpectedly"
        } else {
            Add-Pass "PRESET_SCOPE_SEPARATION"
        }

        # Auto Step L1-L3 Assert. Gates that are on still count, including at L1 and L2.
        $script:SuppressPhaseAutoAdvance = $true
        try {
            Set-AutoStepMode "L1"
            if ((Get-AutoStepMode) -ne "L1") { Add-Fail "Set-AutoStepMode L1 failed" } else { Add-Pass "AUTOSTEP_L1_SET" }
            $chkGateSeat1.IsChecked = $false
            $chkGateSeat2.IsChecked = $false
            $chkSignHuman.IsChecked = $true
            $chkSignCursor.IsChecked = $false
            $chkSignGemini.IsChecked = $false
            if (-not (Test-RequiredSignoffsMet "L1")) { Add-Fail "L1 sign-off check failed with human signed" } else { Add-Pass "AUTOSTEP_L1_CHECK" }
            $chkGateSeat1.IsChecked = $true
            if (Test-RequiredSignoffsMet "L2") { Add-Fail "L2 sign-off check should be false without Seat 1" } else { Add-Pass "AUTOSTEP_L2_CHECK_FALSE" }
            $chkSignCursor.IsChecked = $true
            $chkGateSeat2.IsChecked = $false
            if (-not (Test-RequiredSignoffsMet "L2")) { Add-Fail "L2 sign-off check failed with Seat 1 signed" } else { Add-Pass "AUTOSTEP_L2_CHECK_TRUE" }
            $chkGateSeat2.IsChecked = $true
            if (Test-RequiredSignoffsMet "L3") { Add-Fail "L3 sign-off check should be false without Seat 2" } else { Add-Pass "AUTOSTEP_L3_CHECK_FALSE" }
            $chkSignGemini.IsChecked = $true
            if (-not (Test-RequiredSignoffsMet "L3")) { Add-Fail "L3 sign-off check failed with all signed" } else { Add-Pass "AUTOSTEP_L3_CHECK_TRUE" }
        } finally {
            $script:SuppressPhaseAutoAdvance = $false
        }

        # Kickoff Auto-Switch Assert
        $chkAutoSwitchSeat.IsChecked = $true
        $cbKickoffTarget.SelectedIndex = 0
        Step-KickoffAutoSwitch
        if ($cbKickoffTarget.SelectedIndex -ne 1) { Add-Fail "AutoSwitch did not switch 0 -> 1" } else { Add-Pass "AUTOSWITCH_0_TO_1" }
        Step-KickoffAutoSwitch
        if ($cbKickoffTarget.SelectedIndex -ne 0) { Add-Fail "AutoSwitch did not switch 1 -> 0" } else { Add-Pass "AUTOSWITCH_1_TO_0" }
        $cbKickoffTarget.SelectedIndex = 4
        Step-KickoffAutoSwitch
        if ($cbKickoffTarget.SelectedIndex -ne 4) { Add-Fail "AutoSwitch modified Both (4)" } else { Add-Pass "AUTOSWITCH_BOTH_UNCHANGED" }

        # Reconcile Auto Step Assert
        Set-AutoStepMode "L3"
        $txtBugs.Text = "**Disagreed**: headless check"
        Enter-ReconcilePhase
        if ((Get-PhaseString) -ne "reconcile") { Add-Fail "Auto Step did not open reconcile" } else { Add-Pass "RECONCILE" }

        # Multiline Objective Prompt Assert
        $txtPrompt.Text = "Line 1: Primary task`nLine 2: Secondary requirement`nLine 3: Safety check"
        $kp = Get-KickoffPromptForAgent -agentName "Cursor" -role "implement" -seatId "seat1"
        if ($kp -notmatch "Line 1: Primary task" -or $kp -notmatch "Line 3: Safety check") {
            Add-Fail "Kickoff prompt truncated multiline objective"
        } else {
            Add-Pass "MULTILINE_OBJECTIVE_PROMPT"
        }

        # Stats Recording & Phase Ready Switch Assert
        $testSeat = Get-Seat1Client
        if (-not $testSeat -or $testSeat -eq "None") { $testSeat = "Cursor" }
        Set-ComboToRole $cbCursorRole "implement"
        Set-ComboToRole $cbGeminiRole "review"
        # Manual index changes record a run only when Auto Step is Off.
        Set-AutoStepMode "Off"
        $script:SuppressRoleDefault = $false
        $script:SuppressPhaseAutoAdvance = $false

        # Switch to discuss first to establish non-ready baseline.
        # Item text is "discuss (Discussion & Debate)", so match the first token.
        for ($i = 0; $i -lt $cbPhase.Items.Count; $i++) {
            $token = (([string]$cbPhase.Items[$i].Content) -split " ")[0].ToLower()
            if ($token -eq "discuss") {
                $cbPhase.SelectedIndex = $i
                break
            }
        }
        Set-ComboToRole $cbCursorRole "implement"

        $statsFile = Join-Path $script:UserConfigDir "stats.json"
        $beforeRuns = 0
        if (Test-Path $statsFile) {
            try {
                $p = Get-Content $statsFile -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($p.$testSeat -and $p.$testSeat.runs) { $beforeRuns = [int]$p.$testSeat.runs }
            } catch {}
        }

        # Simulate manual $cbPhase.SelectedIndex switch to ready
        $readyIndex = -1
        for ($i = 0; $i -lt $cbPhase.Items.Count; $i++) {
            $token = (([string]$cbPhase.Items[$i].Content) -split " ")[0].ToLower()
            if ($token -eq "ready") {
                $readyIndex = $i
                break
            }
        }
        if ($readyIndex -ge 0) {
            $cbPhase.SelectedIndex = $readyIndex
        } else {
            Add-Fail "Could not find ready phase in cbPhase items"
        }

        if (-not (Test-Path $statsFile)) {
            Add-Fail "stats.json was not created on switch to ready"
        } else {
            $parsedStats = Get-Content $statsFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $afterRuns = if ($parsedStats.$testSeat -and $parsedStats.$testSeat.runs) { [int]$parsedStats.$testSeat.runs } else { 0 }
            $delta = $afterRuns - $beforeRuns
            if ($delta -ne 1) {
                Add-Fail "Switching to ready did not increment runs by 1 for $testSeat (delta=$delta, before=$beforeRuns, after=$afterRuns)"
            } else {
                Add-Pass "READY_PHASE_INCREMENTED_RUNS"
            }
        }

        # HUM12: STATS_ATTRIBUTION (no Human fallback on empty implementer; filter/totals/timestamp; btnStats click wired)
        $origLastImpl = $script:LastImplementerSeat
        try {
            Set-ComboToRole $cbCursorRole "advise"
            Set-ComboToRole $cbGeminiRole "advise"
            $script:LastImplementerSeat = ""
            $humanBefore = 0
            if (Test-Path $statsFile) {
                $pPre = Get-Content $statsFile -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($pPre.Human -and $null -ne $pPre.Human.runs) { $humanBefore = [int]$pPre.Human.runs }
            }
            Record-RunCompletion
            $humanAfter = 0
            if (Test-Path $statsFile) {
                $pPost = Get-Content $statsFile -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($pPost.Human -and $null -ne $pPost.Human.runs) { $humanAfter = [int]$pPost.Human.runs }
            }
            $noHumanFallbackOk = ($humanAfter -eq $humanBefore)

            # Retired seat key must be filtered out of Format-StatsSummaryText; Total and As of must be present
            Add-SeatStat -seat "RetiredSeatXYZ" -field "runs" -amount 9
            $summaryText = Format-StatsSummaryText
            $filterOk = ($summaryText -notmatch 'RetiredSeatXYZ') -and ($summaryText -match 'As of:') -and ($summaryText -match '(?m)^Total\s+')

            # btnStats click handler wired
            $clickWired = $false
            if ($btnStats) {
                $ehStoreProp = [System.Windows.UIElement].GetProperty("EventHandlersStore", [System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic)
                if ($ehStoreProp) {
                    $store = $ehStoreProp.GetValue($btnStats)
                    if ($store) {
                        $handlers = $store.GetRoutedEventHandlers([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)
                        $clickWired = ($handlers -and $handlers.Length -gt 0)
                    }
                }
            }

            if ($noHumanFallbackOk -and $filterOk -and $clickWired) {
                Add-Pass "STATS_ATTRIBUTION"
            } else {
                Add-Fail "STATS_ATTRIBUTION noHuman=$noHumanFallbackOk filter=$filterOk click=$clickWired"
            }
        } finally {
            $script:LastImplementerSeat = $origLastImpl
        }

        # AG-5: layout and pop-out wiring assertions
        $gridR = $window.FindName("gridResponses")
        if (-not $gridR -or $gridR.ColumnDefinitions.Count -ne 3) { Add-Fail "Response pane splitter column missing" } else { Add-Pass "SPLITTER_COLUMN" }
        $popItems = @()
        if ($txtPrompt -and $txtPrompt.ContextMenu) {
            $popItems = @($txtPrompt.ContextMenu.Items | Where-Object { $_ -is [System.Windows.Controls.MenuItem] -and [string]$_.Header -eq "Open in resizable window" })
        }
        if ($popItems.Count -ne 1) { Add-Fail "Objective pop-out menu item missing" } else { Add-Pass "POPOUT_MENU" }

        # P0 Offline Retention & 8-Cap Removal Assert
        $dummyOffline = @()
        for ($i = 1; $i -le 12; $i++) {
            $dummyOffline += "\\bogus-server\share\proj$i\.ai\blackboard.md"
        }
        $testCfg = [PSCustomObject]@{
            recentBoards = $dummyOffline
            boardSeats   = [PSCustomObject]@{}
            profiles     = @()
        }
        foreach ($p in $dummyOffline) {
            $testCfg.boardSeats | Add-Member -NotePropertyName $p -NotePropertyValue ([PSCustomObject]@{ seat1 = "Cursor"; seat2 = "Antigravity" }) -Force
        }
        $script:ClientConfig = $testCfg
        Save-ClientConfiguration
        if (Test-Path $script:ClientsConfigPath) {
            $savedCfg = Get-Content $script:ClientsConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if (-not $savedCfg.recentBoards -or $savedCfg.recentBoards.Count -lt 12) {
                Add-Fail "P0: 12 offline recentBoards were capped or dropped (count=$($savedCfg.recentBoards.Count))"
            } else {
                Add-Pass "P0_NOCAP_OFFLINE_RETENTION"
            }
            if (-not $savedCfg.workspaces -or $savedCfg.workspaces.Count -lt 12) {
                Add-Fail "P0: 12 offline workspaces were dropped (count=$($savedCfg.workspaces.Count))"
            } else {
                Add-Pass "P0_WORKSPACES_OFFLINE_RETENTION"
            }
        } else {
            Add-Fail "P0: clients.json was not written during test"
        }

        $script:DriveUncMap['Z:'] = '\\srv\share'
        $canonMapped = Get-CanonicalProjectPath 'Z:\projects\foo'
        $canonUnc = Get-CanonicalProjectPath '\\srv\share\projects\foo'
        if ($canonMapped -ne $canonUnc) {
            Add-Fail "P1: canonicalizer did not match mapped drive to UNC ($canonMapped vs $canonUnc)"
        } else {
            Add-Pass "P1_CANONICAL_PATH"
        }
        $localCanon = Get-CanonicalProjectPath 'C:\local\proj'
        if ($localCanon -ne 'C:\local\proj') {
            Add-Fail "P1: local path was rewritten ($localCanon)"
        } else {
            Add-Pass "P1_LOCAL_PATH_UNCHANGED"
        }
        # Use a drive that is not yet cached so the counter is proven live, then repeat the
        # call and require that it issues no second lookup.
        $null = $script:DriveUncMap.Remove('R:')
        $script:DriveUncQueryCount = 0
        Get-CanonicalProjectPath 'R:\proj\x' | Out-Null
        $queriesFirstCall = $script:DriveUncQueryCount
        $script:DriveUncQueryCount = 0
        Get-CanonicalProjectPath 'R:\proj\x' | Out-Null
        $queriesSecondCall = $script:DriveUncQueryCount
        $null = $script:DriveUncMap.Remove('R:')
        if ($queriesFirstCall -lt 1) {
            Add-Fail "P1: uncached drive issued no lookup, so the memoization counter is not wired"
        } elseif ($queriesSecondCall -ne 0) {
            Add-Fail "P1: cached drive re-queried $queriesSecondCall time(s)"
        } else {
            Add-Pass "P1_DRIVE_MAP_MEMOIZED"
        }

        $entryA = Register-Project -Path 'Z:\projects\foo'
        $entryB = Register-Project -Path '\\srv\share\projects\foo'
        $regNow = Get-ProjectRegistry
        $foo = @($regNow.projects | Where-Object { $_.path -eq '\\srv\share\projects\foo' })
        if ($foo.Count -ne 1 -or [string]$entryA.id -ne [string]$entryB.id) {
            Add-Fail "P1: mapped drive and UNC registered as $($foo.Count) entries"
        } else {
            Add-Pass "P1_ONE_ENTRY_PER_FOLDER"
        }
        $offline = Register-Project -Path '\\bigdog\does-not-exist'
        if (-not $offline) {
            Add-Fail "P1: offline project was not registered"
        } else {
            Add-Pass "P1_OFFLINE_REGISTERED"
        }
    }
    finally {
        $script:BlackboardPath = $origBoardPath
        $script:UserConfigDir = $origUserConfigDir
        $script:UserConfigPath = $origUserConfigPath
        $script:ClientsConfigPath = $origClientsConfigPath
        if ($origProjectsRegistryPath) { $script:ProjectsRegistryPath = $origProjectsRegistryPath }
        if (Test-Path $tempBoardDir) {
            try {
                if (Test-Path $tempBoardPath) { Remove-Item -Path $tempBoardPath -Force -ErrorAction SilentlyContinue }
                Remove-Item -Path $tempBoardDir -Recurse -Force -ErrorAction SilentlyContinue
            } catch {}
        }
        if ($origHash -and (Test-Path $origBoardPath)) {
            $postHash = (Get-FileHash -Path $origBoardPath -Algorithm SHA256).Hash
            if ($origHash -ne $postHash) {
                Add-Fail "LIVE_BOARD_MUTATED: Live blackboard file was modified during headless test execution!"
            } else {
                Add-Pass "LIVE_BOARD_INTEGRITY_VERIFIED"
            }
        }
    }

    $padSample = "### Cursor Scratchpad`ncursor-keep`n### DeepSeek Scratchpad`ndeep-keep`n### DeepSeek Scratchpad (reconcile turn 2)`ndeep-extra`n#### inside`n"
$padCursor = Get-SeatScratchpadBody -Raw $padSample -HeadingPattern @('Cursor\s+Scratchpad')
$padDeep = Get-SeatScratchpadBody -Raw $padSample -HeadingPattern @('DeepSeek\s+Scratchpad')
if ($padCursor -eq 'cursor-keep' -and $padDeep.Contains('deep-keep') -and $padDeep.Contains('deep-extra') -and $padDeep.Contains('#### inside')) {
    Add-Pass "SCRATCHPAD_KEEPS_LATER_HEADING"
} else {
    Add-Fail "SCRATCHPAD_KEEPS_LATER_HEADING cursor=$padCursor deep=$padDeep"
}
# The pre-write guard must compare bytes. Same length plus an unchanged timestamp
# granularity is the case a stat compare cannot see.
$saveGuardDir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-save-guard-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $saveGuardDir -Force | Out-Null
$saveGuardPath = Join-Path $saveGuardDir 'board.md'
[System.IO.File]::WriteAllText($saveGuardPath, "### Cursor Scratchpad`nAAAA`n### DeepSeek Scratchpad`nBBBB`n", (New-Object System.Text.UTF8Encoding($false)))
$firstRead = Read-SaveScratchpads -Path $saveGuardPath -Seat1 'Cursor' -Seat2 'DeepSeek' -Clear $false
[System.IO.File]::WriteAllText($saveGuardPath, "### Cursor Scratchpad`nCCCC`n### DeepSeek Scratchpad`nDDDD`n", (New-Object System.Text.UTF8Encoding($false)))
$secondRead = Read-SaveScratchpads -Path $saveGuardPath -Seat1 'Cursor' -Seat2 'DeepSeek' -Clear $false
$sameLength = ([System.IO.File]::ReadAllText($saveGuardPath)).Length -eq $firstRead.Raw.Length
$guardSees = $secondRead.Raw -ne $firstRead.Raw
if ($saveGuardDir -and (Test-Path -LiteralPath $saveGuardDir)) { Remove-Item -LiteralPath $saveGuardDir -Recurse -Force -ErrorAction SilentlyContinue }
if ($guardSees -and $sameLength) {
    Add-Pass "SAVE_GUARD_COMPARES_BYTES"
} else {
    Add-Fail "SAVE_GUARD_COMPARES_BYTES sees=$guardSees sameLength=$sameLength"
}

# HUM6: Promoted RT_* two-cycle full-UI + scratchpad round-trip checks on isolated temp board
$rtOrigBoardPath = $script:BlackboardPath
$rtOrigSeat1 = $cbSeat1Client.SelectedItem
$rtOrigSeat2 = $cbSeat2Client.SelectedItem
$rtOrigObjBase = $script:DiskObjectiveBaseline
$rtOrigAlignBase = $script:DiskAlignmentBaseline
$rtOrigBugsBase = $script:DiskBugsBaseline
$rtOrigHumanBase = $script:DiskHumanNotesBaseline
$rtOrigPadBytesBase = $script:DiskScratchpadBytesBaseline
$rtLiveHashBefore = if ($rtOrigBoardPath -and (Test-Path -LiteralPath $rtOrigBoardPath)) {
    (Get-FileHash -LiteralPath $rtOrigBoardPath -Algorithm SHA256).Hash
} else { "" }

$rtDir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-rt-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $rtDir -Force | Out-Null
$rtBoard = Join-Path $rtDir "blackboard.md"
$rtSeed = @(
    "# Dual-Session Agent Blackboard",
    "",
    "> **Flow Control**: ``🟢 GO``",
    "> **Project Phase**: ``ready``",
    "> **Active Turn**: Human (Lead)",
    "> **GitHub Issue**: none",
    "> **Enabled Phases**: ``pitch,discuss,plan,implement,review,test,debrief``",
    "> **Implementation Scope**: ``Code``",
    "> **Last Updated**: 2026-01-01 00:00:00",
    "",
    "---",
    "",
    "## Agent Roles & Safety",
    "",
    "| Participant | Active Role | Status | Sign-off (Complete) |",
    "|-------------|-------------|--------|---------------------|",
    "| **Human (Lead)** | ``lead`` | Active | [ ] |",
    "| **Antigravity** | ``idle`` | Active | [ ] |",
    "| **Hermes** | ``idle`` | Active | [ ] |",
    "",
    "---",
    "",
    "## Current Objective & Prompt",
    "",
    "",
    "---",
    "",
    "## Alignment & Agreed Decisions",
    "",
    "",
    "---",
    "",
    "## Bugs",
    "",
    "_None_",
    "",
    "---",
    "",
    "## Working Notes & Scratchpads",
    "",
    "### Human (Lead)",
    "- Active steering notes.",
    "",
    "### Antigravity Scratchpad",
    "- (Antigravity updates here)",
    "",
    "### Hermes Scratchpad",
    "- (Hermes updates here)"
) -join "`r`n"
[System.IO.File]::WriteAllText($rtBoard, $rtSeed, (New-Object System.Text.UTF8Encoding($false)))

try {
    $script:BlackboardPath = $rtBoard
    Load-BlackboardIntoUI

    $script:SuppressRoleDefault = $true
    $script:SuppressPhaseAutoAdvance = $true

    $setScope = {
        param([string]$scopeVal)
        if (-not $cbImplementMode) { return }
        for ($i = 0; $i -lt $cbImplementMode.Items.Count; $i++) {
            if ([string]$cbImplementMode.Items[$i].Content -eq $scopeVal) {
                $cbImplementMode.SelectedIndex = $i
                break
            }
        }
    }
    $clearAllControls = {
        $script:SuppressTurnReset = $true
        $script:SuppressFormDirty = $true
        try {
            $rbGo.IsChecked = $true
            Set-Phase "ready"
            $txtIssueNum.Text = ""
            $txtIssueTitle.Text = ""
            & $setScope "Code"
            $cbCursorRole.SelectedIndex = 5
            $cbGeminiRole.SelectedIndex = 5
            $chkSignHuman.IsChecked = $false
            $chkSignCursor.IsChecked = $false
            $chkSignGemini.IsChecked = $false
            $txtPrompt.Text = ""
            if ($txtAlignment) { $txtAlignment.Text = "" }
            if ($txtBugs) { $txtBugs.Text = "" }
            $txtHumanNotes.Text = ""
        } finally {
            $script:SuppressTurnReset = $false
            $script:SuppressFormDirty = $false
        }
    }

    # --- Cycle 1 ---
    $c1Obj = "RT-OBJ-C1-901"
    $c1Align = "- **Agreed**: [AG-1] RT-ALIGN-C1-901"
    $c1Bugs = "RT-BUG-C1-901"
    $c1Notes = "- RT-NOTE-C1-901"

    $cbSeat1Client.SelectedItem = "Antigravity"
    $cbSeat2Client.SelectedItem = "Hermes"
    $rbPause.IsChecked = $true
    Set-Phase "discuss"
    $txtIssueNum.Text = "101"
    & $setScope "Submit GitHub Issues"
    Set-ComboToRole $cbCursorRole "advise"
    Set-ComboToRole $cbGeminiRole "advise"
    $chkSignHuman.IsChecked = $true
    $chkSignCursor.IsChecked = $false
    $chkSignGemini.IsChecked = $true
    $txtPrompt.Text = $c1Obj
    if ($txtAlignment) { $txtAlignment.Text = $c1Align }
    if ($txtBugs) { $txtBugs.Text = $c1Bugs }
    $txtHumanNotes.Text = $c1Notes

    Save-BlackboardContent -customPath $rtBoard
    & $clearAllControls
    Load-BlackboardIntoUI

    $c1Disk = [System.IO.File]::ReadAllText($rtBoard, [System.Text.Encoding]::UTF8)
    $c1Ok = ($c1Disk -match [regex]::Escape($c1Obj)) -and
            ($c1Disk -match [regex]::Escape("RT-ALIGN-C1-901")) -and
            ($c1Disk -match [regex]::Escape($c1Bugs)) -and
            ($c1Disk -match [regex]::Escape($c1Notes)) -and
            ($c1Disk -match '\*\*GitHub Issue\*\*:\s*#101') -and
            ($c1Disk -match '\*\*Implementation Scope\*\*:\s*`Submit GitHub Issues`') -and
            ($rbPause.IsChecked -eq $true) -and
            ((Get-PhaseString) -eq "discuss") -and
            ($txtIssueNum.Text.Trim() -eq "101") -and
            (([string]$cbImplementMode.SelectedItem.Content) -eq "Submit GitHub Issues") -and
            ($cbCursorRole.Text -eq "advise") -and
            ($cbGeminiRole.Text -eq "advise") -and
            ([bool]$chkSignHuman.IsChecked -eq $true) -and
            ([bool]$chkSignCursor.IsChecked -eq $false) -and
            ([bool]$chkSignGemini.IsChecked -eq $true) -and
            ($txtPrompt.Text.Trim() -eq $c1Obj) -and
            ($txtAlignment.Text -match [regex]::Escape("RT-ALIGN-C1-901")) -and
            ($txtBugs.Text.Trim() -eq $c1Bugs) -and
            ($txtHumanNotes.Text.Trim() -eq $c1Notes)

    if ($c1Ok) {
        Add-Pass "RT_CYCLE1_ROUNDTRIP"
    } else {
        Add-Fail "RT_CYCLE1_ROUNDTRIP diskObj=$($c1Disk -match [regex]::Escape($c1Obj)) diskAlign=$($c1Disk -match 'RT-ALIGN-C1-901') diskBugs=$($c1Disk -match [regex]::Escape($c1Bugs)) diskNotes=$($c1Disk -match [regex]::Escape($c1Notes)) scope=$([string]$cbImplementMode.SelectedItem.Content) r1=$($cbCursorRole.Text) r2=$($cbGeminiRole.Text) sH=$($chkSignHuman.IsChecked) s1=$($chkSignCursor.IsChecked) s2=$($chkSignGemini.IsChecked) uiAlign=$($txtAlignment.Text) uiBugs=$($txtBugs.Text) uiNotes=$($txtHumanNotes.Text)"
    }

    # --- Cycle 2: Distinct sentinels must supersede Cycle 1 on both disk and controls ---
    $c2Obj = "RT-OBJ-C2-902"
    $c2Align = "- **Agreed**: [AG-2] RT-ALIGN-C2-902"
    $c2Bugs = "RT-BUG-C2-902"
    $c2Notes = "- RT-NOTE-C2-902"

    $cbSeat1Client.SelectedItem = "Cursor"
    $cbSeat2Client.SelectedItem = "DeepSeek"
    $rbStop.IsChecked = $true
    Set-Phase "plan"
    $txtIssueNum.Text = "202"
    & $setScope "Code"
    Set-ComboToRole $cbCursorRole "implement"
    Set-ComboToRole $cbGeminiRole "review"
    $chkSignHuman.IsChecked = $false
    $chkSignCursor.IsChecked = $true
    $chkSignGemini.IsChecked = $false
    $txtPrompt.Text = $c2Obj
    if ($txtAlignment) { $txtAlignment.Text = $c2Align }
    if ($txtBugs) { $txtBugs.Text = $c2Bugs }
    $txtHumanNotes.Text = $c2Notes

    Save-BlackboardContent -customPath $rtBoard
    & $clearAllControls
    Load-BlackboardIntoUI

    $c2Disk = [System.IO.File]::ReadAllText($rtBoard, [System.Text.Encoding]::UTF8)
    $c1Absent = ($c2Disk -notmatch [regex]::Escape($c1Obj)) -and
                ($c2Disk -notmatch [regex]::Escape("RT-ALIGN-C1-901")) -and
                ($c2Disk -notmatch [regex]::Escape($c1Bugs)) -and
                ($c2Disk -notmatch [regex]::Escape($c1Notes)) -and
                ($c2Disk -notmatch '\*\*GitHub Issue\*\*:\s*#101') -and
                ($c2Disk -notmatch '\*\*Implementation Scope\*\*:\s*`Submit GitHub Issues`')
    $c2Ok = $c1Absent -and
            ($c2Disk -match [regex]::Escape($c2Obj)) -and
            ($c2Disk -match [regex]::Escape("RT-ALIGN-C2-902")) -and
            ($c2Disk -match [regex]::Escape($c2Bugs)) -and
            ($c2Disk -match [regex]::Escape($c2Notes)) -and
            ($c2Disk -match '\*\*GitHub Issue\*\*:\s*#202') -and
            ($c2Disk -match '\*\*Implementation Scope\*\*:\s*`Code`') -and
            ($rbStop.IsChecked -eq $true) -and
            ((Get-PhaseString) -eq "plan") -and
            ($txtIssueNum.Text.Trim() -eq "202") -and
            (([string]$cbImplementMode.SelectedItem.Content) -eq "Code") -and
            ($cbCursorRole.Text -eq "implement") -and
            ($cbGeminiRole.Text -eq "review") -and
            ([bool]$chkSignHuman.IsChecked -eq $false) -and
            ([bool]$chkSignCursor.IsChecked -eq $true) -and
            ([bool]$chkSignGemini.IsChecked -eq $false) -and
            ($txtPrompt.Text.Trim() -eq $c2Obj) -and
            ($txtAlignment.Text -match [regex]::Escape("RT-ALIGN-C2-902")) -and
            ($txtBugs.Text.Trim() -eq $c2Bugs) -and
            ($txtHumanNotes.Text.Trim() -eq $c2Notes)

    if ($c2Ok) {
        Add-Pass "RT_CYCLE2_SUPERSEDES_CYCLE1"
    } else {
        Add-Fail "RT_CYCLE2_SUPERSEDES_CYCLE1 absent=$c1Absent phase=$(Get-PhaseString) issue=$($txtIssueNum.Text) stop=$($rbStop.IsChecked) obj=$($txtPrompt.Text)"
    }

    # --- Scratchpad + Cross-Seat Isolation + Fenced Heading Round-Trip ---
    $padS1Sentinel = "RT-PAD-S1-UNIQUE-771"
    $padS2Sentinel = "RT-PAD-S2-UNIQUE-882"
    $padBoardRaw = $c2Disk
    $s1Idx = $padBoardRaw.IndexOf("### Cursor Scratchpad")
    $s2Idx = $padBoardRaw.IndexOf("### DeepSeek Scratchpad")
    if ($s1Idx -ge 0 -and $s2Idx -gt $s1Idx) {
        $eolRt = if ($padBoardRaw.Contains("`r`n")) { "`r`n" } else { "`n" }
        $newPadSection1 = @(
            "### Cursor Scratchpad",
            "- $padS1Sentinel",
            '```markdown',
            "### DeepSeek Scratchpad",
            "- fenced-quote-should-not-split",
            '```'
        ) -join $eolRt
        $newPadSection2 = @(
            "### DeepSeek Scratchpad",
            "- $padS2Sentinel"
        ) -join $eolRt
        $rebuiltPadBoard = $padBoardRaw.Substring(0, $s1Idx) + $newPadSection1 + $eolRt + $eolRt + $newPadSection2 + $eolRt
        [System.IO.File]::WriteAllText($rtBoard, $rebuiltPadBoard, (New-Object System.Text.UTF8Encoding($false)))
        $script:DiskScratchpadBytesBaseline = $null
        Load-BlackboardIntoUI

        $loadedS1Ok = ($script:LastCursorPad -match [regex]::Escape($padS1Sentinel)) -and ($script:LastCursorPad -notmatch [regex]::Escape($padS2Sentinel))
        $loadedS2Ok = ($script:LastGeminiPad -match [regex]::Escape($padS2Sentinel)) -and ($script:LastGeminiPad -notmatch [regex]::Escape($padS1Sentinel))

        # Control-driven save must preserve both pads and not split on fenced heading
        $txtIssueNum.Text = "203"
        Save-BlackboardContent -customPath $rtBoard
        & $clearAllControls
        Load-BlackboardIntoUI
        $afterPadDisk = [System.IO.File]::ReadAllText($rtBoard, [System.Text.Encoding]::UTF8)

        $savedS1Ok = ($script:LastCursorPad -match [regex]::Escape($padS1Sentinel)) -and ($script:LastCursorPad -match 'fenced-quote-should-not-split') -and ($script:LastCursorPad -notmatch [regex]::Escape($padS2Sentinel))
        $savedS2Ok = ($script:LastGeminiPad -match [regex]::Escape($padS2Sentinel)) -and ($script:LastGeminiPad -notmatch [regex]::Escape($padS1Sentinel))
        $h1Count = ([regex]::Matches($afterPadDisk, '(?m)^###\s+Cursor\s+Scratchpad')).Count
        $h2Count = 0
        $inF = $false
        foreach ($ln in ($afterPadDisk -split '\r?\n')) {
            if ($ln -match '^\s*(?:```|~~~)') { $inF = -not $inF; continue }
            if (-not $inF -and $ln -match '^###\s+DeepSeek\s+Scratchpad') { $h2Count++ }
        }
        if ($loadedS1Ok -and $loadedS2Ok -and $savedS1Ok -and $savedS2Ok -and $h1Count -eq 1 -and $h2Count -eq 1) {
            Add-Pass "RT_SCRATCHPAD_AND_FENCE_ROUNDTRIP"
        } else {
            Add-Fail "RT_SCRATCHPAD_AND_FENCE_ROUNDTRIP l1=$loadedS1Ok l2=$loadedS2Ok s1=$savedS1Ok s2=$savedS2Ok h1=$h1Count h2=$h2Count"
        }
    } else {
        Add-Fail "RT_SCRATCHPAD_AND_FENCE_ROUNDTRIP missing scratchpad headings in temp board"
    }
} catch {
    Add-Fail "RT_EXCEPTION: $($_.Exception.Message)"
} finally {
    $script:SuppressRoleDefault = $false
    $script:SuppressPhaseAutoAdvance = $false
    $script:BlackboardPath = $rtOrigBoardPath
    $cbSeat1Client.SelectedItem = $rtOrigSeat1
    $cbSeat2Client.SelectedItem = $rtOrigSeat2
    $script:DiskObjectiveBaseline = $rtOrigObjBase
    $script:DiskAlignmentBaseline = $rtOrigAlignBase
    $script:DiskBugsBaseline = $rtOrigBugsBase
    $script:DiskHumanNotesBaseline = $rtOrigHumanBase
    $script:DiskScratchpadBytesBaseline = $rtOrigPadBytesBase
    if ($rtDir -and (Test-Path -LiteralPath $rtDir)) {
        Remove-Item -LiteralPath $rtDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($rtOrigBoardPath -and (Test-Path -LiteralPath $rtOrigBoardPath)) {
        Load-BlackboardIntoUI
    }
}

$rtLiveHashAfter = if ($rtOrigBoardPath -and (Test-Path -LiteralPath $rtOrigBoardPath)) {
    (Get-FileHash -LiteralPath $rtOrigBoardPath -Algorithm SHA256).Hash
} else { "" }
if ($rtLiveHashBefore -eq $rtLiveHashAfter) {
    Add-Pass "RT_NO_LIVE_BOARD_MUTATION"
} else {
    Add-Fail "RT_NO_LIVE_BOARD_MUTATION live board hash changed during RT_* tests"
}

# HUM8: Verify scripts/board-append.ps1 preserves section EOL and blank-line separator on a mixed-EOL board
$baScript = Join-Path $PSScriptRoot "board-append.ps1"
$baDir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-ba-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $baDir -Force | Out-Null
$baBoard = Join-Path $baDir "blackboard.md"
try {
    # Prefix is LF-heavy so file-wide dominant EOL is LF, while Antigravity pad is CRLF with a trailing blank line
    $mixedPrefix = "# Dual-Session Agent Blackboard`n`n> **Flow Control**: ``GO```n`n| **Antigravity** | ``advise`` | Active | [ ] |`n`n"
    $agPad = "### Antigravity Scratchpad`r`n- existing crlf line`r`n`r`n"
    $hermesPad = "### Hermes Scratchpad`r`n- keep me intact`r`n"
    [System.IO.File]::WriteAllText($baBoard, ($mixedPrefix + $agPad + $hermesPad), (New-Object System.Text.UTF8Encoding($false)))

    $baNoteFile = Join-Path $baDir "note.txt"
    [System.IO.File]::WriteAllText($baNoteFile, "- appended line", (New-Object System.Text.UTF8Encoding($false)))
    $baOut = & pwsh -NoProfile -ExecutionPolicy Bypass -File $baScript -Board $baBoard -Seat "Antigravity" -TextFile $baNoteFile -SignOff -Verify 2>&1
    $baExit = $LASTEXITCODE
    $baAfter = [System.IO.File]::ReadAllText($baBoard, [System.Text.Encoding]::UTF8)

    $expectedPrefix = $mixedPrefix.Replace("[ ]", "[x]")
    $expectedAgPad = "### Antigravity Scratchpad`r`n- existing crlf line`r`n- appended line`r`n`r`n"
    $expectedAll = $expectedPrefix + $expectedAgPad + $hermesPad
    if ($baExit -eq 0 -and ($baAfter -ceq $expectedAll)) {
        Add-Pass "HUM8_BOARD_APPEND_VERIFY"
    } else {
        Add-Fail "HUM8_BOARD_APPEND_VERIFY exit=$baExit eq=$($baAfter -ceq $expectedAll) out=$($baOut -join ' ')"
    }

    # HUM10: mutation self-test proving -Verify fails when untouched suffix bytes are corrupted
    $mutScript = Join-Path $baDir "board-append-mut.ps1"
    $mutSrc = [System.IO.File]::ReadAllText($baScript, [System.Text.Encoding]::UTF8)
    $mutSrc = $mutSrc.Replace('$newRaw = $newPrefix + $newSection + $newSuffix', '$newRaw = $newPrefix + $newSection + $newSuffix + "CORRUPT"')
    [System.IO.File]::WriteAllText($mutScript, $mutSrc, (New-Object System.Text.UTF8Encoding($false)))
    $mutOut = & pwsh -NoProfile -ExecutionPolicy Bypass -File $mutScript -Board $baBoard -Seat "Antigravity" -TextFile $baNoteFile -Verify 2>&1
    $mutExit = $LASTEXITCODE
    if ($mutExit -ne 0 -and (($mutOut -join ' ') -match 'VERIFY FAIL')) {
        Add-Pass "HUM10_VERIFY_MUTATION"
    } else {
        Add-Fail "HUM10_VERIFY_MUTATION exit=$mutExit out=$($mutOut -join ' ')"
    }

    # HUM22: exercise board-append.ps1 lease fallback (corrupt JSON + backdated LastWriteTimeUtc) and live-lease timeout diagnostics
    $baLease = Join-Path $baDir "lease.json"
    [System.IO.File]::WriteAllText($baLease, "{corrupt-json", (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::SetLastWriteTimeUtc($baLease, [DateTime]::UtcNow.AddSeconds(-90))
    $staleOut = & pwsh -NoProfile -ExecutionPolicy Bypass -File $baScript -Board $baBoard -Seat "Antigravity" -TextFile $baNoteFile -Verify 2>&1
    $staleExit = $LASTEXITCODE

    $liveLeaseJson = (@{ holder = "HUM22-LIVE"; acquiredUtc = [DateTime]::UtcNow.ToString("o"); ttlSeconds = 30 } | ConvertTo-Json -Compress)
    [System.IO.File]::WriteAllText($baLease, $liveLeaseJson, (New-Object System.Text.UTF8Encoding($false)))
    # Speed hack: shorten only the 10s deadline to 1s; the timeout diagnostic block (existing/raw/delErr) is identical to production.
    $fastDiagScript = Join-Path $baDir "board-append-fastdiag.ps1"
    $fastDiagSrc = [System.IO.File]::ReadAllText($baScript, [System.Text.Encoding]::UTF8).Replace('AddSeconds(10)', 'AddSeconds(1)')
    [System.IO.File]::WriteAllText($fastDiagScript, $fastDiagSrc, (New-Object System.Text.UTF8Encoding($false)))
    $diagOut = & pwsh -NoProfile -ExecutionPolicy Bypass -File $fastDiagScript -Board $baBoard -Seat "Antigravity" -TextFile $baNoteFile -Verify 2>&1
    $diagExit = $LASTEXITCODE
    $diagStr = $diagOut -join ' '
    if ($staleExit -eq 0 -and ($staleOut -join ' ') -match 'PASS: board-append verified' -and $diagExit -ne 0 -and $diagStr -match 'existing=live' -and $diagStr -match 'raw=\[') {
        Add-Pass "HUM22_BOARD_APPEND_LEASE_DIAG"
    } else {
        Add-Fail "HUM22_BOARD_APPEND_LEASE_DIAG staleExit=$staleExit diagExit=$diagExit diag=[$diagStr]"
    }
} finally {
    if ($baDir -and (Test-Path -LiteralPath $baDir)) {
        Remove-Item -LiteralPath $baDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# FALLBACK_PATH: verify fallbackPath registration, failover resolution, no duplicate rows, and UI indicator/toggle
$fbTmpRoot = Join-Path $env:TEMP ("acc-fallback-test-" + [guid]::NewGuid().ToString("N"))
$fbPrimary = Join-Path $fbTmpRoot "primary"
$fbStandby = Join-Path $fbTmpRoot "standby"
$origRepoRoot = $script:RepoRoot
$origRegPath  = $script:ProjectsRegistryPath
try {
    New-Item -ItemType Directory -Force -Path (Join-Path $fbPrimary ".ai"), (Join-Path $fbStandby ".ai") | Out-Null
    $fbPrimaryBoard = Join-Path $fbPrimary ".ai\blackboard.md"
    $fbStandbyBoard = Join-Path $fbStandby ".ai\blackboard.md"
    [System.IO.File]::WriteAllText($fbStandbyBoard, "# standby", [System.Text.Encoding]::UTF8)

    $tempRegPath = Join-Path $fbTmpRoot "projects.json"
    $script:ProjectsRegistryPath = $tempRegPath
    $seedReg = [PSCustomObject]@{
        schemaVersion   = 1
        activeProjectId = "fb-test-1"
        projects        = @(
            [PSCustomObject]@{
                id            = "fb-test-1"
                name          = "primary"
                path          = $fbPrimary
                kind          = "folder"
                pinned        = $false
                lastOpenedUtc = ""
                seats         = [PSCustomObject]@{ seat1 = ""; seat2 = "" }
            }
        )
    }
    Save-ProjectRegistry $seedReg
    $setOk = Set-ProjectFallbackPath -PrimaryPath $fbPrimary -FallbackPath $fbStandby

    # Registering the fallback path must NOT create a duplicate project row
    $null = Register-Project -Path $fbStandby
    $regAfter = Get-ProjectRegistry
    $rowCount = @($regAfter.projects).Count

    $statePrimary = Get-ProjectSourceState -RepoPath $fbPrimary
    $stateFallback = Get-ProjectSourceState -RepoPath $fbStandby
    $failoverHit = Resolve-BoardFailoverTarget -BoardPath $fbPrimaryBoard

    # Missing fallback board must return $null
    Remove-Item -LiteralPath $fbStandbyBoard -Force
    $failoverMiss = Resolve-BoardFailoverTarget -BoardPath $fbPrimaryBoard
    [System.IO.File]::WriteAllText($fbStandbyBoard, "# standby", [System.Text.Encoding]::UTF8)

    if ($setOk -and $rowCount -eq 1 -and $statePrimary.ActiveSource -eq "primary" -and $statePrimary.HasFallback -and $stateFallback.ActiveSource -eq "fallback" -and $failoverHit -eq $fbStandbyBoard -and $null -eq $failoverMiss) {
        Add-Pass "FALLBACK_PATH_ROUNDTRIP"
    } else {
        Add-Fail "FALLBACK_PATH_ROUNDTRIP set=$setOk rows=$rowCount p=$($statePrimary.ActiveSource) f=$($stateFallback.ActiveSource) hit=[$failoverHit] miss=[$failoverMiss]"
    }

    # UI badge & toggle button states
    $script:RepoRoot = $fbPrimary
    Update-BoardSourceIndicator
    $onPrimaryOk = ($bdrFallbackBadge.Visibility -eq [System.Windows.Visibility]::Collapsed) -and ($btnSwitchBoardSource.Visibility -eq [System.Windows.Visibility]::Visible) -and ($btnSwitchBoardSource.Content -eq "⇄ Use Fallback")

    $script:RepoRoot = $fbStandby
    Update-BoardSourceIndicator
    $onFallbackOk = ($bdrFallbackBadge.Visibility -eq [System.Windows.Visibility]::Visible) -and ($btnSwitchBoardSource.Visibility -eq [System.Windows.Visibility]::Visible) -and ($btnSwitchBoardSource.Content -eq "⇄ Use Primary")

    $null = Set-ProjectFallbackPath -PrimaryPath $fbPrimary -FallbackPath ""
    $script:RepoRoot = $fbPrimary
    Update-BoardSourceIndicator
    $noFbOk = ($bdrFallbackBadge.Visibility -eq [System.Windows.Visibility]::Collapsed) -and ($btnSwitchBoardSource.Visibility -eq [System.Windows.Visibility]::Collapsed)

    if ($onPrimaryOk -and $onFallbackOk -and $noFbOk) {
        Add-Pass "FALLBACK_UI_INDICATOR"
    } else {
        Add-Fail "FALLBACK_UI_INDICATOR primary=$onPrimaryOk fallback=$onFallbackOk noFb=$noFbOk"
    }
} finally {
    $script:RepoRoot = $origRepoRoot
    $script:ProjectsRegistryPath = $origRegPath
    Update-BoardSourceIndicator
    if (Test-Path -LiteralPath $fbTmpRoot) {
        Remove-Item -LiteralPath $fbTmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# HUM29: DeepSeek Harness composer focus & insertion verification
$origFocusShim = $script:HeadlessFocusShim
$origFocusOk = $script:HeadlessFocusOk
$origSendShim = $script:HeadlessSendKeysShim
$origClickShim = $script:HeadlessClickShim
$origDshFocusShim = $script:HeadlessDshFocusShim
$origDshValShim = $script:HeadlessDshValueShim
$origDshVal = $script:HeadlessDshValue
$origSentinel = $script:HeadlessPasteSentinel
try {
    $script:HeadlessFocusShim = $true
    $script:HeadlessFocusOk = $true
    $script:HeadlessSendKeysShim = $true
    $script:HeadlessClickShim = $true
    $script:HeadlessDshFocusShim = $true
    $script:HeadlessDshValueShim = $true

    # HUM29_DSH_FOCUS: focus failure => zero keystrokes, non-ok status
    $script:SendKeysLog = New-Object System.Collections.Generic.List[string]
    $script:HeadlessClickCalls = 0
    $script:HeadlessDshFocusOk = $false
    $script:HeadlessDshValue = ""
    $okFocus = Send-AgentChatPaste -ClientName "DeepSeek" -newChat $false
    if (-not $okFocus -and $script:SendKeysLog.Count -eq 0 -and $script:LastPasteStatus -match 'composer not focused' -and $script:HeadlessClickCalls -eq 0) {
        Add-Pass "HUM29_DSH_FOCUS"
    } else {
        Add-Fail "HUM29_DSH_FOCUS ok=$okFocus keys=$($script:SendKeysLog.Count) clicks=$($script:HeadlessClickCalls) status=$($script:LastPasteStatus)"
    }

    # HUM29_DSH_PASTE_VERIFIED: focused, but empty composer value after ^v => NO ENTER, non-ok status
    $script:SendKeysLog = New-Object System.Collections.Generic.List[string]
    $script:HeadlessDshFocusOk = $true
    $script:HeadlessDshValue = ""
    $script:HeadlessPasteSentinel = "HUM29-SENTINEL"
    $okEmpty = Send-AgentChatPaste -ClientName "DeepSeek" -newChat $false
    $sentEnterEmpty = $script:SendKeysLog -contains "{ENTER}"
    if (-not $okEmpty -and -not $sentEnterEmpty -and $script:LastPasteStatus -match 'paste not verified') {
        Add-Pass "HUM29_DSH_PASTE_VERIFIED"
    } else {
        Add-Fail "HUM29_DSH_PASTE_VERIFIED ok=$okEmpty enter=$sentEnterEmpty status=$($script:LastPasteStatus)"
    }

    # HUM29_DSH_FIRST_PROMPT: focused (independent of y-110 geometry) + value contains sentinel => sends ^v then {ENTER}, status ok
    $script:SendKeysLog = New-Object System.Collections.Generic.List[string]
    $script:HeadlessClickCalls = 0
    $script:HeadlessClickOk = $false
    $script:HeadlessDshFocusOk = $true
    $script:HeadlessDshValue = "kickoff HUM29-SENTINEL text"
    $script:HeadlessPasteSentinel = "HUM29-SENTINEL"
    $okFirst = Send-AgentChatPaste -ClientName "DeepSeek" -newChat $false
    if ($okFirst -and $script:HeadlessClickCalls -eq 0 -and ($script:SendKeysLog -join ',') -eq '^v,{ENTER}' -and $script:LastPasteStatus -eq 'ok') {
        Add-Pass "HUM29_DSH_FIRST_PROMPT"
    } else {
        Add-Fail "HUM29_DSH_FIRST_PROMPT ok=$okFirst clicks=$($script:HeadlessClickCalls) keys=$($script:SendKeysLog -join ',') status=$($script:LastPasteStatus)"
    }
} finally {
    $script:HeadlessFocusShim = $origFocusShim
    $script:HeadlessFocusOk = $origFocusOk
    $script:HeadlessSendKeysShim = $origSendShim
    $script:HeadlessClickShim = $origClickShim
    $script:HeadlessDshFocusShim = $origDshFocusShim
    $script:HeadlessDshValueShim = $origDshValShim
    $script:HeadlessDshValue = $origDshVal
    $script:HeadlessPasteSentinel = $origSentinel
}

# HUM28: Scoped disk-Alignment auto-promote while dirty + pending retry
$h28Dir = Join-Path $env:TEMP ("acc-hum28-test-" + [guid]::NewGuid().ToString("N"))
$origH28Prompt = $txtPrompt.Text
$origH28Human  = $txtHumanNotes.Text
$origH28Align  = $txtAlignment.Text
$origH28Dirty  = $script:FormDirty
$origH28Pend   = $script:PendingAutoPromote
$origH28Fail   = $script:HeadlessPromoteFailLease
try {
    New-Item -ItemType Directory -Force -Path $h28Dir | Out-Null
    $h28Board = Join-Path $h28Dir "blackboard.md"
    $h28Raw = @'
# Dual-Session Agent Blackboard

> **Flow Control**: `🟢 GO`
> **Project Phase**: `discuss`
> **Active Turn**: Human (Lead)
> **GitHub Issue**: none
> **Last Updated**: 2026-12-24 23:00:00

---

## Agent Roles & Safety

| Participant | Active Role | Status | Sign-off (Complete) |
|-------------|-------------|--------|---------------------|
| **Human (Lead)** | `lead` | Active | [ ] |
| **Antigravity** | `advise` | Active | [ ] |
| **DeepSeek** | `advise` | Active | [ ] |

---

## Current Objective & Prompt

DISK-OBJECTIVE-UNTOUCHED

---

## Alignment & Agreed Decisions

- **Agreed**: [AG-1] Existing disk decision stays intact.

---

## Bugs

_None_

---

## Working Notes & Scratchpads

### Human (Lead)
DISK-HUMAN-UNTOUCHED

### Antigravity Scratchpad
- **Agreed**: HUM28 scoped promotion works while the form is dirty and leaves unrelated boxes untouched.

### DeepSeek Scratchpad
- **Agree**
'@
    [System.IO.File]::WriteAllText($h28Board, $h28Raw, (New-Object System.Text.UTF8Encoding($false)))

    # Simulate dirty form with empty Alignment box (the live HUM28 trap)
    $txtPrompt.Text = "UNSAVED-OBJECTIVE"
    $txtHumanNotes.Text = "UNSAVED-HUMAN-NOTES"
    $txtAlignment.Text = ""
    $script:FormDirty = $true

    # HUM28_PENDING_RETRY: lease failure keeps pending; next call succeeds
    $script:HeadlessPromoteFailLease = $true
    $rFail = Invoke-ScopedAlignmentAutoPromote -BoardPath $h28Board -Seat1 "Antigravity" -Seat2 "DeepSeek" -Phase "discuss"
    $pendSet = ($rFail.Pending -eq $true -and $script:PendingAutoPromote -eq $true)
    $script:HeadlessPromoteFailLease = $false
    $rOk = Invoke-ScopedAlignmentAutoPromote -BoardPath $h28Board -Seat1 "Antigravity" -Seat2 "DeepSeek" -Phase "discuss"
    $h28After = [System.IO.File]::ReadAllText($h28Board, [System.Text.Encoding]::UTF8)

    if ($pendSet -and $rOk.Promoted -ge 1 -and -not $script:PendingAutoPromote) {
        Add-Pass "HUM28_PENDING_RETRY"
    } else {
        Add-Fail "HUM28_PENDING_RETRY pendSet=$pendSet promoted=$($rOk.Promoted) pend=$($script:PendingAutoPromote) reason=$($rOk.Reason)"
    }

    # HUM28_PROMOTE_WHILE_DIRTY: disk Alignment gained the row; disk Objective/Human & dirty UI boxes untouched
    $diskOk = ($h28After -match 'HUM28 scoped promotion works while the form is dirty') -and ($h28After -match 'DISK-OBJECTIVE-UNTOUCHED') -and ($h28After -match 'DISK-HUMAN-UNTOUCHED') -and ($h28After -match '\[AG-1\] Existing disk decision stays intact')
    $uiOk   = ($txtPrompt.Text -eq "UNSAVED-OBJECTIVE") -and ($txtHumanNotes.Text -eq "UNSAVED-HUMAN-NOTES") -and ($script:FormDirty -eq $true) -and ($txtAlignment.Text -match 'HUM28 scoped promotion')
    if ($diskOk -and $uiOk) {
        Add-Pass "HUM28_PROMOTE_WHILE_DIRTY"
    } else {
        Add-Fail "HUM28_PROMOTE_WHILE_DIRTY diskOk=$diskOk uiOk=$uiOk"
    }
} finally {
    $txtPrompt.Text = $origH28Prompt
    $txtHumanNotes.Text = $origH28Human
    $txtAlignment.Text = $origH28Align
    $script:FormDirty = $origH28Dirty
    $script:PendingAutoPromote = $origH28Pend
    $script:HeadlessPromoteFailLease = $origH28Fail
    if (Test-Path -LiteralPath $h28Dir) { Remove-Item -LiteralPath $h28Dir -Recurse -Force -ErrorAction SilentlyContinue }
}

# HUM27: Generic participant model, sticky PAUSE/STOP, 3-way merge, scoped Human 2 save
$h27Dir = Join-Path $env:TEMP ("acc-hum27-test-" + [guid]::NewGuid().ToString("N"))
try {
    New-Item -ItemType Directory -Force -Path $h27Dir | Out-Null
    $h27Board = Join-Path $h27Dir "blackboard.md"
    $h27Solo = @'
# Dual-Session Agent Blackboard

> **Flow Control**: `🟢 GO`
> **Project Phase**: `discuss`

## Agent Roles & Safety

| Participant | Active Role | Status | Sign-off (Complete) |
|-------------|-------------|--------|---------------------|
| **Human (Lead)** | `lead` | Active | [ ] |
| **Antigravity** | `advise` | Active | [ ] |
| **DeepSeek** | `advise` | Active | [ ] |

## Current Objective & Prompt

SOLO-OBJECTIVE

## Working Notes & Scratchpads

### Human (Lead)
LEAD-NOTE

### Antigravity Scratchpad
AG-PAD-UNCHANGED

### DeepSeek Scratchpad
DS-PAD-UNCHANGED
'@
    # HUM27_SOLO_BACKCOMPAT
    if (-not (Test-HasExtraHumanParticipant -Raw $h27Solo) -and @(Get-BoardParticipants -Raw $h27Solo).Count -eq 3) {
        Add-Pass "HUM27_SOLO_BACKCOMPAT"
    } else {
        Add-Fail "HUM27_SOLO_BACKCOMPAT"
    }

    # HUM27_SCOPED_HUMAN2_SAVE + HUM27_GENERIC_PARTICIPANTS + HUM27_STOP_STICKY
    [System.IO.File]::WriteAllText($h27Board, $h27Solo, (New-Object System.Text.UTF8Encoding($false)))
    $resH2 = Save-Human2ParticipantUpdate -BoardPath $h27Board -ParticipantId 'human-2' -DisplayName 'Human 2' -Role 'co-reviewer' -Notes 'H2 review note' -SignedOff $true -RequestedFlow '🔴 ALL STOP'
    $h27After = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
    $parts = @(Get-BoardParticipants -Raw $h27After)
    $h2Part = $parts | Where-Object { $_.id -eq 'human-2' } | Select-Object -First 1

    if ($resH2.Ok -and ($h27After -match 'SOLO-OBJECTIVE') -and ($h27After -match 'LEAD-NOTE') -and ($h27After -match 'AG-PAD-UNCHANGED') -and ($h27After -match 'DS-PAD-UNCHANGED') -and ($h27After -match 'H2 review note')) {
        Add-Pass "HUM27_SCOPED_HUMAN2_SAVE"
    } else {
        Add-Fail "HUM27_SCOPED_HUMAN2_SAVE ok=$($resH2.Ok) reason=$($resH2.Reason)"
    }

    if ((Test-HasExtraHumanParticipant -Raw $h27After) -and $parts.Count -eq 4 -and $h2Part -and $h2Part.kind -eq 'human' -and $h2Part.signedOff -eq $true) {
        Add-Pass "HUM27_GENERIC_PARTICIPANTS"
    } else {
        Add-Fail "HUM27_GENERIC_PARTICIPANTS count=$($parts.Count)"
    }

    $resNonLeadResume    = Resolve-FlowControlTransition -DiskFlow '🔴 ALL STOP' -RequestedFlow '🟢 GO' -ActorKind 'human'
    $resNonLeadDowngrade = Resolve-FlowControlTransition -DiskFlow '🔴 ALL STOP' -RequestedFlow '🟡 PAUSE' -ActorKind 'human'
    $resStaleLeadGo      = Resolve-FlowControlTransition -DiskFlow '🔴 ALL STOP' -RequestedFlow '🟢 GO' -ActorKind 'lead'
    $resLeadResume       = Resolve-FlowControlTransition -DiskFlow '🔴 ALL STOP' -RequestedFlow '🟢 GO' -ActorKind 'lead' -ExplicitLeadResume
    $resNonLeadStop      = Save-Human2ParticipantUpdate -BoardPath $h27Board -ParticipantId 'human-2' -DisplayName 'Human 2' -RequestedFlow '🟢 GO'
    $resNonLeadPause     = Save-Human2ParticipantUpdate -BoardPath $h27Board -ParticipantId 'human-2' -DisplayName 'Human 2' -RequestedFlow '🟡 PAUSE'
    if ($resNonLeadResume.Blocked -and $resNonLeadDowngrade.Blocked -and $resStaleLeadGo.Blocked -and (-not $resLeadResume.Blocked) -and $resNonLeadStop.FlowBlocked -and $resNonLeadPause.FlowBlocked -and ($h27After -match 'ALL STOP')) {
        Add-Pass "HUM27_STOP_STICKY"
    } else {
        Add-Fail "HUM27_STOP_STICKY nr=$($resNonLeadResume.Blocked) nd=$($resNonLeadDowngrade.Blocked) sl=$($resStaleLeadGo.Blocked) lr=$($resLeadResume.Blocked) ns=$($resNonLeadStop.FlowBlocked) np=$($resNonLeadPause.FlowBlocked)"
    }

    # HUM27_CONCURRENT_MERGE
    $mOk = Merge-BoardFieldsThreeWay -Base @{ a='1'; b='2' } -Disk @{ a='1-disk'; b='2' } -Local @{ a='1'; b='2-local' }
    $mCf = Merge-BoardFieldsThreeWay -Base @{ a='1' } -Disk @{ a='1-disk' } -Local @{ a='1-local' }
    if ($mOk.Conflicts.Count -eq 0 -and $mOk.Merged['a'] -eq '1-disk' -and $mOk.Merged['b'] -eq '2-local' -and ($mCf.Conflicts -contains 'a')) {
        Add-Pass "HUM27_CONCURRENT_MERGE"
    } else {
        Add-Fail "HUM27_CONCURRENT_MERGE"
    }

    # HUM27_UI_PATH_WIRING: solo keeps chkSignHuman2 collapsed; extra human makes it visible and gates sign-off; Lead save preserves H2 row/notes
    $origH2Path = $script:BlackboardPath
    $origH2LeadSign = [bool]$chkSignHuman.IsChecked
    $origH2C1Sign = [bool]$chkSignCursor.IsChecked
    $origH2C2Sign = [bool]$chkSignGemini.IsChecked
    try {
        Sync-Human2UiFromRaw -Raw $h27Solo
        $soloCollapsed = ($btnHuman2 -ne $null) -and ($chkSignHuman2 -ne $null) -and ($chkSignHuman2.Visibility -eq [System.Windows.Visibility]::Collapsed)
        $chkSignHuman.IsChecked = $true; $chkSignCursor.IsChecked = $true; $chkSignGemini.IsChecked = $true
        $soloSignOk = (Test-RequiredSignoffsMet -Mode "L3")

        Sync-Human2UiFromRaw -Raw $h27After
        $h2Visible = ($chkSignHuman2.Visibility -eq [System.Windows.Visibility]::Visible) -and ([bool]$chkSignHuman2.IsChecked -eq $true)
        $chkSignHuman2.IsChecked = $false
        $h2Blocks = -not (Test-RequiredSignoffsMet -Mode "L3")
        $chkSignHuman2.IsChecked = $true
        $h2Passes = (Test-RequiredSignoffsMet -Mode "L3")

        $script:BlackboardPath = $h27Board
        Save-BlackboardContent -customPath $h27Board
        $afterLeadSave = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
        $h2Preserved = ($afterLeadSave -match '<!-- id:human-2 -->') -and ($afterLeadSave -match 'H2 review note')

        if ($soloCollapsed -and $soloSignOk -and $h2Visible -and $h2Blocks -and $h2Passes -and $h2Preserved) {
            Add-Pass "HUM27_UI_PATH_WIRING"
        } else {
            Add-Fail "HUM27_UI_PATH_WIRING solo=$soloCollapsed/$soloSignOk vis=$h2Visible blk=$h2Blocks pass=$h2Passes keep=$h2Preserved"
        }
    } finally {
        $script:BlackboardPath = $origH2Path
        $chkSignHuman.IsChecked = $origH2LeadSign
        $chkSignCursor.IsChecked = $origH2C1Sign
        $chkSignGemini.IsChecked = $origH2C2Sign
        Sync-Human2UiFromRaw -Raw $h27Solo
    }

    # HUM27_SAVE_STICKY_AND_RENAME: Save-BlackboardContent enforces disk ALL STOP on stale Lead GO, clears on explicit Lead resume, and releases lease; rename updates by id without duplicating
    $origH2SavePath = $script:BlackboardPath
    $origRbGo = [bool]$rbGo.IsChecked
    $origObsStop = [string]$script:ObservedDiskStopFlow
    $origExplFor = [string]$script:ExplicitLeadResumeForStop
    $origObsSnap = [string]$script:ObservedDiskStopSnapshot
    $origExplSnap = [string]$script:ExplicitLeadResumeSnapshot
    $origH2SaveObj = $txtPrompt.Text
    $origH2SaveLastObj = $script:LastLoadedObjective
    $origH2SaveObjBase = $script:ObjectiveBaselineSet
    $origH2SaveAlign = $txtAlignment.Text
    $origH2SaveLastAlign = $script:LastLoadedAlignment
    $origH2SaveAlignBase = $script:AlignmentBaselineSet
    $origH2SaveBugs = $txtBugs.Text
    $origH2SaveLastBugs = $script:LastLoadedBugs
    $origH2SaveBugsBase = $script:BugsBaselineSet
    $origH2SaveHuman = $txtHumanNotes.Text
    $origH2SaveLastHuman = $script:LastLoadedHumanNotes
    $origH2SaveHumanBase = $script:HumanNotesBaselineSet
    try {
        $script:BlackboardPath = $h27Board
        $script:SuppressFormDirty = $true
        $txtPrompt.Text = 'SOLO-OBJECTIVE'
        $script:LastLoadedObjective = 'SOLO-OBJECTIVE'
        $script:ObjectiveBaselineSet = $true
        $txtAlignment.Text = ''
        $script:LastLoadedAlignment = ''
        $script:AlignmentBaselineSet = $true
        $txtBugs.Text = ''
        $script:LastLoadedBugs = ''
        $script:BugsBaselineSet = $true
        $txtHumanNotes.Text = 'LEAD-NOTE'
        $script:LastLoadedHumanNotes = 'LEAD-NOTE'
        $script:HumanNotesBaselineSet = $true
        $rbGo.IsChecked = $true
        $script:SuppressFormDirty = $false
        # Simulate Lead clicking GO BEFORE H2 writes ALL STOP: must NOT arm post-stop resume.
        $script:ObservedDiskStopFlow = ""
        $script:ObservedDiskStopSnapshot = ""
        $script:ExplicitLeadResumeForStop = ""
        $script:ExplicitLeadResumeSnapshot = ""
        & $armExplicitLeadResume
        Save-BlackboardContent -customPath $h27Board
        $afterStaleSave = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
        $keptStop = ($afterStaleSave -match 'ALL STOP')
        $leaseReleased = -not (Test-Path -LiteralPath (Join-Path $h27Dir "lease.json"))

        # A click on GO against STOP-A arms for that exact revision. If H2 writes a newer
        # STOP-B before the Lead saves, STOP-A consent must not clear STOP-B.
        $obsArmed = ($script:ObservedDiskStopFlow -match 'ALL STOP') -and ($script:ObservedDiskStopSnapshot -eq $afterStaleSave)
        & $armExplicitLeadResume
        $consentArmed = [bool]$script:ExplicitLeadResumeSnapshot -and ($script:ExplicitLeadResumeSnapshot -eq $afterStaleSave)
        $newerStop = $afterStaleSave.TrimEnd("`r", "`n") + "`r`n`r`n<!-- newer stop after lead confirmation -->`r`n"
        [System.IO.File]::WriteAllText($h27Board, $newerStop, (New-Object System.Text.UTF8Encoding($false)))
        Save-BlackboardContent -customPath $h27Board
        $afterNewerStop = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
        $keptNewerStop = ($afterNewerStop -match 'ALL STOP')

        # Now, after observing the newer disk STOP (the blocked save truthfully kept rbStop checked),
        # clicking GO must deliberately resume.
        $rbGo.IsChecked = $true
        & $armExplicitLeadResume
        Save-BlackboardContent -customPath $h27Board
        $afterResume = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
        $resumedGo = ($afterResume -match '🟢 GO') -and ($script:ObservedDiskStopFlow -eq '')

        $null = Save-Human2ParticipantUpdate -BoardPath $h27Board -ParticipantId 'human-2' -DisplayName 'Co-Rev Alice' -Role 'co-reviewer' -Notes 'Alice updated note' -SignedOff $true
        $afterRename = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
        $h2Rows = @(Get-BoardParticipants -Raw $afterRename | Where-Object { $_.id -eq 'human-2' })
        $renameOk = ($h2Rows.Count -eq 1) -and ($h2Rows[0].name -eq 'Co-Rev Alice') -and ($afterRename -match '### Co-Rev Alice') -and ($afterRename -notmatch '### Human 2\r?\n')

        if ($keptStop -and $leaseReleased -and $obsArmed -and $consentArmed -and $keptNewerStop -and $resumedGo -and $renameOk) {
            Add-Pass "HUM27_SAVE_STICKY_AND_RENAME"
        } else {
            $flLine = if ($afterResume -match '>\s*\*\*Flow Control\*\*:\s*`([^`]+)`') { $Matches[1] } else { 'none' }
            $rowNames = ($h2Rows | ForEach-Object { $_.name }) -join ','
            $hasAlice = [bool]($afterRename -match '### Co-Rev Alice')
            $hasOldH2 = [bool]($afterRename -match '### Human 2\r?\n')
            Add-Fail "HUM27_SAVE_STICKY_AND_RENAME keptStop=$keptStop lease=$leaseReleased obs=$obsArmed cons=$consentArmed newerStop=$keptNewerStop go=$resumedGo(flow=$flLine) rename=$renameOk rows=$($h2Rows.Count)[$rowNames] alice=$hasAlice oldH2=$hasOldH2"
        }
    } finally {
        $script:BlackboardPath = $origH2SavePath
        $script:SuppressFormDirty = $true
        $txtPrompt.Text = $origH2SaveObj
        $script:LastLoadedObjective = $origH2SaveLastObj
        $script:ObjectiveBaselineSet = $origH2SaveObjBase
        $txtAlignment.Text = $origH2SaveAlign
        $script:LastLoadedAlignment = $origH2SaveLastAlign
        $script:AlignmentBaselineSet = $origH2SaveAlignBase
        $txtBugs.Text = $origH2SaveBugs
        $script:LastLoadedBugs = $origH2SaveLastBugs
        $script:BugsBaselineSet = $origH2SaveBugsBase
        $txtHumanNotes.Text = $origH2SaveHuman
        $script:LastLoadedHumanNotes = $origH2SaveLastHuman
        $script:HumanNotesBaselineSet = $origH2SaveHumanBase
        $rbGo.IsChecked = $origRbGo
        $script:SuppressFormDirty = $false
        $script:ObservedDiskStopFlow = $origObsStop
        $script:ExplicitLeadResumeForStop = $origExplFor
        $script:ObservedDiskStopSnapshot = $origObsSnap
        $script:ExplicitLeadResumeSnapshot = $origExplSnap
    }

    # HUM28_LATEST_DECISION_WINS: explicit-key draft->final replaces; withdrawn/superseded excluded; two distinct HUM28 decisions both preserved
    $pDraft = @"
- **Agreed**: [DEC-28] old draft seat drift hypothesis.
- **Agreed**: [DEC-28] final reconciled scoped disk writer.
- **Agreed**: HUM28 distinct decision alpha.
- **Agreed**: HUM28 distinct decision beta.
- **Agreed**: HUM29 ~~withdrawn draft wording~~
- **Agreed**: HUM29 superseded note
"@
    $pAgree = "- **Agree**"
    $sharedLatest = @(Get-SharedAgreedLines $pDraft $pAgree)
    $hasFinal = ($sharedLatest | Where-Object { $_ -match 'final reconciled' }).Count -eq 1
    $hasOld = ($sharedLatest | Where-Object { $_ -match 'old draft' }).Count -gt 0
    $hasAlpha = ($sharedLatest | Where-Object { $_ -match 'distinct decision alpha' }).Count -eq 1
    $hasBeta = ($sharedLatest | Where-Object { $_ -match 'distinct decision beta' }).Count -eq 1
    $hasWithdrawn = ($sharedLatest | Where-Object { $_ -match 'withdrawn|superseded' }).Count -gt 0
    if ($hasFinal -and -not $hasOld -and $hasAlpha -and $hasBeta -and -not $hasWithdrawn) {
        Add-Pass "HUM28_LATEST_DECISION_WINS"
    } else {
        Add-Fail "HUM28_LATEST_DECISION_WINS count=$($sharedLatest.Count) vals=$($sharedLatest -join ' | ')"
    }

    # HUM28_NO_STALE_DRAFT_PROMOTE: real multi-turn pad where Turn 1 has disproven HUM28 drafts and Turn 3 reconciles;
    # a bare **Agree** in the other pad must NOT retroactively promote the Turn 1 drafts.
    $pRealTurns = @"
- **Discuss (Antigravity — advise, Turn 1, HUM28)**
- **Agreed**: HUM28 is caused primarily by seat/pad drift and the write-only PendingAutoPromote queue.
- **Agreed**: Fix HUM28 by draining PendingAutoPromote after dirty clears and caching archive scans.
- **Discuss (Antigravity — advise, Turn 3, HUM28 — Reconcile)**
- **Agreed**: Scoped lease-protected disk-Alignment promotion while unrelated form fields are dirty.
"@
    $sharedReal = @(Get-SharedAgreedLines $pRealTurns "- **Agree**")
    $realHasFinal = ($sharedReal | Where-Object { $_ -match 'Scoped lease-protected' }).Count -eq 1
    $realHasDrift = ($sharedReal | Where-Object { $_ -match 'seat/pad drift' }).Count -gt 0
    $realHasDrain = ($sharedReal | Where-Object { $_ -match 'Fix HUM28 by draining' }).Count -gt 0
    if ($realHasFinal -and -not $realHasDrift -and -not $realHasDrain) {
        Add-Pass "HUM28_NO_STALE_DRAFT_PROMOTE"
    } else {
        Add-Fail "HUM28_NO_STALE_DRAFT_PROMOTE count=$($sharedReal.Count) vals=$($sharedReal -join ' | ')"
    }

    # HUM27_FLOW_SYNC_WHILE_DIRTY: Flow Control changes on disk must sync even when FormDirty is true,
    # while preserving a pending local click when disk flow has NOT changed.
    $origFlowPath = $script:BlackboardPath
    $origFlowDirty = [bool]$script:FormDirty
    $origFlowLast = [string]$script:LastObservedDiskFlow
    $origFlowObs = [string]$script:ObservedDiskStopFlow
    $origFlowSnap = [string]$script:ObservedDiskStopSnapshot
    $origFlowGo = [bool]$rbGo.IsChecked
    try {
        $script:BlackboardPath = $h27Board
        $script:FormDirty = $false
        $script:LastObservedDiskFlow = ''
        $fGoRaw = ($h27Solo -replace '>\s*\*\*Flow Control\*\*:\s*`[^`]+`', '> **Flow Control**: `🟢 GO`')
        $fStopRaw = ($h27Solo -replace '>\s*\*\*Flow Control\*\*:\s*`[^`]+`', '> **Flow Control**: `🔴 ALL STOP`')
        [System.IO.File]::WriteAllText($h27Board, $fGoRaw, (New-Object System.Text.UTF8Encoding($false)))
        Load-BlackboardIntoUI -fromTimer
        $initGoOk = ([bool]$rbGo.IsChecked -eq $true)

        # Form becomes dirty (e.g. user clicked a radio or edited text); disk now changes to ALL STOP.
        $script:FormDirty = $true
        [System.IO.File]::WriteAllText($h27Board, $fStopRaw, (New-Object System.Text.UTF8Encoding($false)))
        Load-BlackboardIntoUI -fromTimer
        $dirtyStopSynced = ([bool]$rbStop.IsChecked -eq $true) -and ($script:ObservedDiskStopFlow -match 'ALL STOP')

        # User clicks GO locally (disk still ALL STOP); timer tick must NOT snap back to STOP.
        $rbGo.IsChecked = $true
        Load-BlackboardIntoUI -fromTimer
        $pendingLocalKept = ([bool]$rbGo.IsChecked -eq $true)

        # Disk later changes back to GO; timer tick syncs it cleanly.
        [System.IO.File]::WriteAllText($h27Board, $fGoRaw, (New-Object System.Text.UTF8Encoding($false)))
        Load-BlackboardIntoUI -fromTimer
        $dirtyGoSynced = ([bool]$rbGo.IsChecked -eq $true) -and ($script:ObservedDiskStopFlow -eq '')

        if ($initGoOk -and $dirtyStopSynced -and $pendingLocalKept -and $dirtyGoSynced) {
            Add-Pass "HUM27_FLOW_SYNC_WHILE_DIRTY"
        } else {
            Add-Fail "HUM27_FLOW_SYNC_WHILE_DIRTY init=$initGoOk stop=$dirtyStopSynced pending=$pendingLocalKept go=$dirtyGoSynced"
        }
    } finally {
        $script:BlackboardPath = $origFlowPath
        $script:FormDirty = $origFlowDirty
        $script:LastObservedDiskFlow = $origFlowLast
        $script:ObservedDiskStopFlow = $origFlowObs
        $script:ObservedDiskStopSnapshot = $origFlowSnap
        $script:SuppressFormDirty = $true
        $rbGo.IsChecked = $origFlowGo
        $script:SuppressFormDirty = $false
    }

    # HUM27_HUMAN_COUNT_AND_ROLE_PERSIST: dropdown 1..4 controls H2-H4 button/checkbox visibility,
    # Remove-HumanParticipant cleans row & pad, and Save-ClientConfiguration saves role1/role2/humanCount.
    $origHcCount = Get-SelectedHumanCount
    $origCfgHc = $script:ClientConfig.humanCount
    $origCfgR1 = $script:ClientConfig.role1
    $origCfgR2 = $script:ClientConfig.role2
    try {
        Set-SelectedHumanCount -Count 1
        Update-HumanSlotVisibility -Count 1
        $soloHidden = ($btnHuman2.Visibility -eq [System.Windows.Visibility]::Collapsed) -and ($btnHuman3.Visibility -eq [System.Windows.Visibility]::Collapsed) -and ($btnHuman4.Visibility -eq [System.Windows.Visibility]::Collapsed)

        Set-SelectedHumanCount -Count 3
        Update-HumanSlotVisibility -Count 3
        $threeOk = ($btnHuman2.Visibility -eq [System.Windows.Visibility]::Visible) -and ($btnHuman3.Visibility -eq [System.Windows.Visibility]::Visible) -and ($btnHuman4.Visibility -eq [System.Windows.Visibility]::Collapsed)

        $null = Save-Human2ParticipantUpdate -BoardPath $h27Board -ParticipantId 'human-3' -DisplayName 'Human 3' -Role 'co-reviewer' -Notes 'H3 test note' -SignedOff $false
        $rmRes = Remove-HumanParticipant -BoardPath $h27Board -ParticipantId 'human-3'
        $afterRm = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
        $rmOk = $rmRes.Ok -and ($afterRm -notmatch '<!-- id:human-3 -->') -and ($afterRm -notmatch '### Human 3')

        $origCfgPathTest = $script:ClientsConfigPath
        $tmpCfgTest = Join-Path $h27Dir "clients.test.json"
        $script:ClientsConfigPath = $tmpCfgTest
        try {
            Save-ClientConfiguration
            $savedCfg = Get-Content -LiteralPath $tmpCfgTest -Raw -Encoding UTF8 | ConvertFrom-Json
            $cfgOk = ([int]$savedCfg.humanCount -eq 3) -and ($savedCfg.PSObject.Properties['role1'] -ne $null) -and ($savedCfg.PSObject.Properties['role2'] -ne $null)
        } finally {
            $script:ClientsConfigPath = $origCfgPathTest
        }

        $immOk = Save-FlowControlImmediate -BoardPath $h27Board -RequestedFlow '🟡 PAUSE (Wait for Human)'
        $afterImm = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
        $immOk = $immOk -and ($afterImm -match 'PAUSE') -and ($afterImm -match 'SOLO-OBJECTIVE') -and (-not (Test-Path -LiteralPath (Join-Path $h27Dir "lease.json")))

        # Immediate flow-save security + integrity checks (a40805f review blockers):
        # 1) Non-Lead cannot downgrade STOP->PAUSE or clear STOP->GO via Save-FlowControlImmediate
        # 2) Stale Lead GO without matching snapshot cannot clear disk ALL STOP
        # 3) Anchored header replace must NOT touch quoted Flow Control lines inside scratchpads (CRLF)
        # 4) Save-FlowControlImmediate must NOT advance LastReadBlackboardText over unseen disk edits
        $quoteRaw = ($h27Solo -replace "\r?\n", "`r`n") + "`r`n> **Flow Control**: ``QUOTED-STAY-UNTOUCHED```r`n"
        $quoteRaw = ([regex]'(?m)^>\s*\*\*Flow Control\*\*:\s*`[^`]+`(?=\r?$)').Replace($quoteRaw, '> **Flow Control**: `🔴 ALL STOP`', 1)
        [System.IO.File]::WriteAllText($h27Board, $quoteRaw, (New-Object System.Text.UTF8Encoding($false)))
        $origLR = $script:LastReadBlackboardText
        $script:LastReadBlackboardText = "OLD-BEFORE-CONCURRENT-EDIT"
        $script:ObservedDiskStopFlow = ""
        $script:ObservedDiskStopSnapshot = ""
        $script:ExplicitLeadResumeForStop = ""
        $script:ExplicitLeadResumeSnapshot = ""

        $blkNonLeadGo = -not (Save-FlowControlImmediate -BoardPath $h27Board -RequestedFlow '🟢 GO' -ActorKind 'human')
        $blkNonLeadPause = -not (Save-FlowControlImmediate -BoardPath $h27Board -RequestedFlow '🟡 PAUSE (Wait for Human)' -ActorKind 'human')
        $blkStaleLead = -not (Save-FlowControlImmediate -BoardPath $h27Board -RequestedFlow '🟢 GO' -ActorKind 'lead')

        # Now Lead deliberately resumes exact observed snapshot
        & $armExplicitLeadResume
        $resOk = Save-FlowControlImmediate -BoardPath $h27Board -RequestedFlow '🟢 GO' -ActorKind 'lead'
        $afterQuote = [System.IO.File]::ReadAllText($h27Board, [System.Text.Encoding]::UTF8)
        $quotedKept = ($afterQuote -match 'QUOTED-STAY-UNTOUCHED')
        $headerIsGo = ($afterQuote -match '(?m)^>\s*\*\*Flow Control\*\*:\s*`🟢 GO`(?=\r?$)')
        $lastReadPreserved = ($script:LastReadBlackboardText -eq "OLD-BEFORE-CONCURRENT-EDIT")
        $script:LastReadBlackboardText = $origLR

        if ($soloHidden -and $threeOk -and $rmOk -and $cfgOk -and $immOk -and $blkNonLeadGo -and $blkNonLeadPause -and $blkStaleLead -and $resOk -and $quotedKept -and $headerIsGo -and $lastReadPreserved) {
            Add-Pass "HUM27_HUMAN_COUNT_AND_ROLE_PERSIST"
        } else {
            Add-Fail "HUM27_HUMAN_COUNT_AND_ROLE_PERSIST solo=$soloHidden three=$threeOk rm=$rmOk cfg=$cfgOk imm=$immOk blk=$blkNonLeadGo/$blkNonLeadPause/$blkStaleLead res=$resOk quote=$quotedKept hdr=$headerIsGo lr=$lastReadPreserved"
        }
    } finally {
        Set-SelectedHumanCount -Count $origHcCount
        Update-HumanSlotVisibility -Count $origHcCount
        $script:ClientConfig.humanCount = $origCfgHc
        $script:ClientConfig.role1 = $origCfgR1
        $script:ClientConfig.role2 = $origCfgR2
        Save-ClientConfiguration
    }

    # Both pads carrying the same old Turn 1 wording must not re-promote it when
    # their latest Turn 3 blocks agree on the corrected decision.
    $pRealPeer = @"
- **Discuss (Antigravity — advise, Turn 1, HUM28)**
- **Agreed**: HUM28 is caused primarily by seat/pad drift and the write-only PendingAutoPromote queue.
- **Agreed**: Fix HUM28 by draining PendingAutoPromote after dirty clears and caching archive scans.
- **Discuss (Antigravity — advise, Turn 3, HUM28 — Reconcile)**
- **Agreed**: Scoped lease-protected disk-Alignment promotion while unrelated form fields are dirty.
"@
    $sharedHistoryPair = @(Get-SharedAgreedLines $pRealTurns $pRealPeer)
    $historyPairFinal = ($sharedHistoryPair | Where-Object { $_ -match 'Scoped lease-protected' }).Count -eq 1
    $historyPairStale = ($sharedHistoryPair | Where-Object { $_ -match 'seat/pad drift|Fix HUM28 by draining' }).Count -gt 0
    if ($historyPairFinal -and -not $historyPairStale) {
        Add-Pass "HUM28_HISTORY_MATCH_NOT_PROMOTED"
    } else {
        Add-Fail "HUM28_HISTORY_MATCH_NOT_PROMOTED count=$($sharedHistoryPair.Count) vals=$($sharedHistoryPair -join ' | ')"
    }
    # HUM1: Debrief guidance allows AI sign-off without waiting for Human Lead; Close Project honors visible H2-H4.
    $prevPhaseIdx = if ($cbPhase) { $cbPhase.SelectedIndex } else { -1 }
    $debriefIdx = -1
    if ($cbPhase) {
        for ($pi = 0; $pi -lt $cbPhase.Items.Count; $pi++) {
            $pt = if ($cbPhase.Items[$pi] -is [System.Windows.Controls.ComboBoxItem]) { [string]$cbPhase.Items[$pi].Content } else { [string]$cbPhase.Items[$pi] }
            if ($pt -match '^debrief\b') { $debriefIdx = $pi; break }
        }
        if ($debriefIdx -ge 0) { $cbPhase.SelectedIndex = $debriefIdx }
    }
    $debriefGuide = Get-RoleGuidance "advise"
    if ($cbPhase -and $prevPhaseIdx -ge 0) { $cbPhase.SelectedIndex = $prevPhaseIdx }
    if ($debriefGuide -notmatch 'Sign off after the Human Lead' -and $debriefGuide -match 'do not wait for the Human Lead') {
        Add-Pass "HUM1_DEBRIEF_GUIDANCE"
    } else {
        Add-Fail "HUM1_DEBRIEF_GUIDANCE guide=$debriefGuide"
    }

    $prevSH  = $chkSignHuman.IsChecked
    $prevSH2 = $chkSignHuman2.IsChecked
    $prevSH2Vis = $chkSignHuman2.Visibility
    $prevSC  = $chkSignCursor.IsChecked
    $prevSG  = $chkSignGemini.IsChecked
    try {
        $chkSignHuman.IsChecked  = $true
        $chkSignCursor.IsChecked = $true
        $chkSignGemini.IsChecked = $true
        $chkSignHuman2.Visibility = [System.Windows.Visibility]::Visible
        $chkSignHuman2.Content    = "TestH2"
        $chkSignHuman2.IsChecked  = $false
        $closeBlockedH2 = -not (Invoke-CloseProjectWorkflow -promptConfirm $false)
        $chkSignHuman2.IsChecked  = $true
        $closeAllowedH2 = [bool](Invoke-CloseProjectWorkflow -promptConfirm $false)
        if ($closeBlockedH2 -and $closeAllowedH2) {
            Add-Pass "HUM1_CLOSE_GATE_EXTRA_HUMAN"
        } else {
            Add-Fail "HUM1_CLOSE_GATE_EXTRA_HUMAN blocked=$closeBlockedH2 allowed=$closeAllowedH2"
        }
    } finally {
        $chkSignHuman.IsChecked   = $prevSH
        $chkSignHuman2.IsChecked  = $prevSH2
        $chkSignHuman2.Visibility = $prevSH2Vis
        $chkSignCursor.IsChecked  = $prevSC
        $chkSignGemini.IsChecked  = $prevSG
    }

    # HUM2: Curated color validation, board metadata round-trip, UI badge sync, and no markdown leak.
    $cOk   = (Resolve-HumanColor -Color '#89b4fa' -Kind 'human') -eq '#89B4FA'
    $cBad1 = (Resolve-HumanColor -Color '#123456' -Kind 'human') -eq '#CBA6F7'
    $cBad2 = (Resolve-HumanColor -Color '#89B4FA" onclick="x' -Kind 'lead') -eq '#F9E2AF'
    if ($cOk -and $cBad1 -and $cBad2) {
        Add-Pass "HUM2_COLOR_VALIDATION"
    } else {
        Add-Fail "HUM2_COLOR_VALIDATION ok=$cOk bad1=$cBad1 bad2=$cBad2"
    }

    $hum2Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-hum2-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $hum2Dir -Force | Out-Null
    try {
        $hum2Board = Join-Path $hum2Dir "blackboard.md"
        $hum2Seed = @(
            "# Dual-Session Agent Blackboard",
            "",
            '> **Flow Control**: `🟢 GO`',
            '> **Project Phase**: `discuss`',
            "",
            "## Agent Roles & Safety",
            "",
            "| Participant | Active Role | Status | Sign-off (Complete) |",
            "|-------------|-------------|--------|---------------------|",
            '| **Alice (Lead)** | `lead` | Active | [ ] |',
            '| **Cursor** | `advise` | Active | [ ] |',
            '| **Gemini** | `advise` | Active | [ ] |',
            "",
            "## Working Notes & Scratchpads",
            "",
            "### Alice (Lead)",
            "- Clean lead note."
        ) -join "`r`n"
        [System.IO.File]::WriteAllText($hum2Board, $hum2Seed, (New-Object System.Text.UTF8Encoding($false)))
        $rLead = Rename-HumanLeadParticipant -BoardPath $hum2Board -DisplayName "Alice" -Color "#A6E3A1"
        $rH2   = Save-Human2ParticipantUpdate -BoardPath $hum2Board -ParticipantId "human-2" -DisplayName "Bob" -Role "co-reviewer" -Notes "Clean Bob note." -SignedOff $false -Color "#89B4FA"
        $rH2Keep = Save-Human2ParticipantUpdate -BoardPath $hum2Board -ParticipantId "human-2" -DisplayName "Bobby" -Role "co-reviewer" -Notes "Clean Bob note." -SignedOff $true
        # Full Save-BlackboardContent round-trip must preserve both Lead and H2 colors.
        $origHum2Path = $script:BlackboardPath
        try {
            $script:BlackboardPath = $hum2Board
            Save-BlackboardContent -customPath $hum2Board
        } finally {
            $script:BlackboardPath = $origHum2Path
        }
        $afterHum2 = [System.IO.File]::ReadAllText($hum2Board, [System.Text.Encoding]::UTF8)
        $partsHum2 = @(Get-BoardParticipants -Raw $afterHum2)
        $pLead = $partsHum2 | Where-Object { $_.kind -eq 'lead' } | Select-Object -First 1
        $pBob  = $partsHum2 | Where-Object { $_.id -eq 'human-2' } | Select-Object -First 1
        $noLeak = ($afterHum2 -notmatch '\[Alice\]:|\[Bobby\]:') -and ($afterHum2 -match 'Clean Bob note\.') -and ($afterHum2 -match 'color:#A6E3A1') -and ($afterHum2 -match 'color:#89B4FA')
        $prevSupH2 = $script:SuppressFormDirty
        $script:SuppressFormDirty = $true
        try {
            Sync-Human2UiFromRaw -Raw $afterHum2
            $leadFg = if ($lblHumanNotesBadge -and $lblHumanNotesBadge.Foreground -is [System.Windows.Media.SolidColorBrush]) { $lblHumanNotesBadge.Foreground.Color.ToString() } else { "" }
            $h2Fg   = if ($btnHuman2 -and $btnHuman2.Foreground -is [System.Windows.Media.SolidColorBrush]) { $btnHuman2.Foreground.Color.ToString() } else { "" }
            $badgeOk = ($lblHumanNotesBadge -and $lblHumanNotesBadge.Text -eq 'Alice') -and ($leadFg -match 'A6E3A1$') -and ($h2Fg -match '89B4FA$')
        } finally {
            $script:SuppressFormDirty = $prevSupH2
        }
        if ($rLead.Ok -and $rH2.Ok -and $rH2Keep.Ok -and $pLead.color -eq '#A6E3A1' -and $pBob.color -eq '#89B4FA' -and $noLeak -and $badgeOk) {
            Add-Pass "HUM2_COLOR_ROUNDTRIP_AND_NO_LEAK"
        } else {
            Add-Fail "HUM2_COLOR_ROUNDTRIP_AND_NO_LEAK lead=$($pLead.color) bob=$($pBob.color) noLeak=$noLeak badge=$badgeOk leadFg=$leadFg h2Fg=$h2Fg"
        }
    } finally {
        if (Test-Path -LiteralPath $hum2Dir) { Remove-Item -LiteralPath $hum2Dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    # AG-94: Both pads having bare Agree + paraphrased Agreed lines must not emit duplicates.
    $ag94Left = @"
- **Discuss** (Antigravity, Turn 2):
- **Agree**
- **Agreed**: HUM1 lets AI seats sign off immediately after writing complete debrief answers; Lead still gates Close Project.
- **Agreed**: HUM2 adds a curated high-contrast color picker persisted in Agent Roles metadata with UI-only name tags.
- **Agreed**: HUM3 adds no blocking client-update prompt before automated headless tests.
- **Agreed**: HUM4 top three are conflict-safe per-section diff, dispatch stall indicator, and structured event log.
"@
    $ag94Right = @"
- **Discuss** (DeepSeek, Turn 2):
- **Agree**
- **Agreed**: HUM1 lets an AI seat tick its own sign-off immediately after writing complete debrief answers; Human Lead sign-off stays mandatory for Close Project.
- **Agreed**: HUM2 uses a validated high-contrast color palette persisted in each human's Agent Roles metadata, with UI-only name tags.
- **Agreed**: HUM3 adds no blocking client-update prompt before automated tests; headless test is fresh and isolated.
- **Agreed**: HUM4 top three are conflict-safe per-section save/diff, per-seat dispatch activity/stall indicator, and a structured operator-readable run/event log.
"@
    $ag94Shared = @(Get-SharedAgreedLines $ag94Left $ag94Right)
    $ag94H1 = @($ag94Shared | Where-Object { $_ -match '^HUM1\b' })
    $ag94H2 = @($ag94Shared | Where-Object { $_ -match '^HUM2\b' })
    $ag94H3 = @($ag94Shared | Where-Object { $_ -match '^HUM3\b' })
    $ag94H4 = @($ag94Shared | Where-Object { $_ -match '^HUM4\b' })
    $ag94Pref = ($ag94H1.Count -eq 1) -and ($ag94H1[0] -match 'Human Lead sign-off stays mandatory') -and
                ($ag94H2.Count -eq 1) -and ($ag94H2[0] -match 'validated high-contrast color palette') -and
                ($ag94H3.Count -eq 1) -and ($ag94H3[0] -match 'fresh and isolated') -and
                ($ag94H4.Count -eq 1) -and ($ag94H4[0] -match 'operator-readable run/event log')
    if ($ag94Shared.Count -eq 4 -and $ag94Pref) {
        Add-Pass "AG94_BOTH_BARES_DEDUPE"
    } else {
        Add-Fail "AG94_BOTH_BARES_DEDUPE count=$($ag94Shared.Count) pref=$ag94Pref vals=$($ag94Shared -join ' | ')"
    }

    # HUM18: Local per-client human identity (two simulated local configs, H2 guards, stale fail-closed, preserve config, rename/color survival).
    $hum18Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-hum18-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $hum18Dir -Force | Out-Null
    $origUCDir   = $script:UserConfigDir
    $origUCPath  = $script:UserConfigPath
    $origActiveI = $script:ActiveClientIdentity
    $origSuppressSave = $script:SuppressConfigSave
    $origPromptEn  = $txtPrompt.IsEnabled
    $origAlignEn   = $txtAlignment.IsEnabled
    $origCloseEn   = $btnCloseProject.IsEnabled
    $origH1BtnEn   = $btnHuman1.IsEnabled
    $origGoEn      = $rbGo.IsEnabled
    $origPauseEn   = $rbPause.IsEnabled
    $origStopEn    = $rbStop.IsEnabled
    try {
        $script:SuppressConfigSave = $false
        $h18Board = Join-Path $hum18Dir "blackboard.md"
        $h18Seed = @(
            "# Dual-Session Agent Blackboard",
            "",
            '> **Flow Control**: `🔴 ALL STOP`',
            '> **Project Phase**: `implement`',
            "",
            "## Agent Roles & Safety",
            "",
            "| Participant | Active Role | Status | Sign-off (Complete) |",
            "|-------------|-------------|--------|---------------------|",
            '| **Steven (Lead)** | `lead` | Active | [ ] | <!-- id:human-1 color:#F9E2AF -->',
            '| **nick** | `co-reviewer` | Active | [ ] | <!-- id:human-2 color:#89B4FA -->',
            '| **Cursor** | `implement` | Active | [ ] |',
            '| **Gemini** | `review` | Active | [ ] |',
            "",
            "## Working Notes & Scratchpads",
            "",
            "### Steven (Lead)",
            "- Lead note.",
            "",
            "### nick",
            "Nick note."
        ) -join "`r`n"
        [System.IO.File]::WriteAllText($h18Board, $h18Seed, (New-Object System.Text.UTF8Encoding($false)))

        $pc1Dir = Join-Path $hum18Dir "pc1"; New-Item -ItemType Directory -Path $pc1Dir -Force | Out-Null
        $pc2Dir = Join-Path $hum18Dir "pc2"; New-Item -ItemType Directory -Path $pc2Dir -Force | Out-Null

        # PC1 chooses Lead (human-1); PC2 chooses nick (human-2)
        $script:UserConfigDir  = $pc1Dir
        $script:UserConfigPath = Join-Path $pc1Dir "config.json"
        $s1Ok = Save-LocalHumanIdentity -BoardPath $h18Board -ParticipantId "human-1"
        Save-LastOpenedRepo -repoPath "C:\Temp\FakeRepo"
        $cfg1After = Get-UserBlackboardConfig
        $id1 = Resolve-ActiveClientIdentity -BoardPath $h18Board -Raw $h18Seed

        $script:UserConfigDir  = $pc2Dir
        $script:UserConfigPath = Join-Path $pc2Dir "config.json"
        $s2Ok = Save-LocalHumanIdentity -BoardPath $h18Board -ParticipantId "human-2"
        $id2 = Resolve-ActiveClientIdentity -BoardPath $h18Board -Raw $h18Seed

        $boardAfter = [System.IO.File]::ReadAllText($h18Board, [System.Text.Encoding]::UTF8)
        $noBoardLeak = ($boardAfter -notmatch 'myHumanId')
        $twoCfgOk = $s1Ok -and $s2Ok -and ($id1.State -eq 'lead') -and ($id2.State -eq 'human') -and ($id2.Name -eq 'nick') -and ($id2.Color -eq '#89B4FA') -and $noBoardLeak
        $preserveOk = ($cfg1After.lastOpenedRepo -eq "C:\Temp\FakeRepo") -and ((Get-LocalIdentityBoardKey -BoardPath $h18Board) -and (Get-Content (Join-Path $pc1Dir "config.json") -Raw | ConvertFrom-Json).myHumanIds.PSObject.Properties.Count -ge 1)

        if ($twoCfgOk -and $preserveOk) {
            Add-Pass "HUM18_TWO_LOCAL_CONFIGS_AND_PRESERVE"
        } else {
            Add-Fail "HUM18_TWO_LOCAL_CONFIGS_AND_PRESERVE two=$twoCfgOk preserve=$preserveOk id1=$($id1.State) id2=$($id2.State)/$($id2.Name)/$($id2.Color)"
        }

        # Apply H2 identity: Lead-only controls disabled (incl. Reset/Apply/Lead+AI signoffs/other H slots), own H2 + PAUSE/STOP/identity enabled, GO resume blocked.
        Apply-ClientIdentityUiState -Identity $id2
        $h2GuardOk = (-not $txtPrompt.IsEnabled) -and (-not $txtAlignment.IsEnabled) -and (-not $btnCloseProject.IsEnabled) -and
                     (-not $btnApply.IsEnabled) -and (-not $btnReset.IsEnabled) -and
                     (-not $btnSendKickoffPrompt.IsEnabled) -and (-not $btnCopyKickoffPrompt.IsEnabled) -and (-not $btnCompareNotes.IsEnabled) -and
                     (-not $btnNewBoard.IsEnabled) -and (-not $btnAdoptFolder.IsEnabled) -and (-not $txtBugs.IsEnabled) -and
                     (-not $chkSignHuman.IsEnabled) -and (-not $chkSignCursor.IsEnabled) -and (-not $chkSignGemini.IsEnabled) -and
                     (-not $btnHuman1.IsEnabled) -and (-not $btnHuman3.IsEnabled) -and (-not $btnHuman4.IsEnabled) -and
                     $btnHuman2.IsEnabled -and $chkSignHuman2.IsEnabled -and
                     (-not $rbGo.IsEnabled) -and
                     $rbPause.IsEnabled -and $rbStop.IsEnabled -and $btnClientIdentity.IsEnabled -and
                     ([string]$btnClientIdentity.Content -match 'nick')
        $resumeBlocked = -not (Save-FlowControlImmediate -BoardPath $h18Board -RequestedFlow '🟢 GO')
        $afterTryGo = [System.IO.File]::ReadAllText($h18Board, [System.Text.Encoding]::UTF8)
        $stillStop = ($afterTryGo -match 'ALL STOP')
        # Also verify full Save-BlackboardContent uses the active H2 actorKind and cannot clear STOP.
        $origH18Bp = $script:BlackboardPath
        $origGoChecked = $rbGo.IsChecked
        try {
            $script:BlackboardPath = $h18Board
            $prevS = $script:SuppressFormDirty; $script:SuppressFormDirty = $true
            $rbGo.IsChecked = $true
            $script:SuppressFormDirty = $prevS
            Save-BlackboardContent -customPath $h18Board
        } finally {
            $script:BlackboardPath = $origH18Bp
            $prevS = $script:SuppressFormDirty; $script:SuppressFormDirty = $true
            $rbGo.IsChecked = $origGoChecked
            $script:SuppressFormDirty = $prevS
        }
        $afterFullSave = [System.IO.File]::ReadAllText($h18Board, [System.Text.Encoding]::UTF8)
        $fullSaveStillStop = ($afterFullSave -match 'ALL STOP')
        if ($h2GuardOk -and $resumeBlocked -and $stillStop -and $fullSaveStillStop) {
            Add-Pass "HUM18_H2_CONTROLS_AND_FLOW"
        } else {
            Add-Fail "HUM18_H2_CONTROLS_AND_FLOW guard=$h2GuardOk blocked=$resumeBlocked stillStop=$stillStop fullSaveStop=$fullSaveStillStop"
        }

        # Rename & recolor human-2 -> identity still matches and reflects new name/color.
        $rn = Save-Human2ParticipantUpdate -BoardPath $h18Board -ParticipantId "human-2" -DisplayName "NickR" -Role "co-reviewer" -Notes "Nick note." -SignedOff $false -Color "#A6E3A1"
        $id2After = Resolve-ActiveClientIdentity -BoardPath $h18Board
        Apply-ClientIdentityUiState -Identity $id2After
        if ($rn.Ok -and $id2After.State -eq 'human' -and $id2After.Name -eq 'NickR' -and $id2After.Color -eq '#A6E3A1' -and ([string]$btnClientIdentity.Content -match 'NickR')) {
            Add-Pass "HUM18_SURVIVES_RENAME_COLOR"
        } else {
            Add-Fail "HUM18_SURVIVES_RENAME_COLOR ok=$($rn.Ok) state=$($id2After.State) name=$($id2After.Name) color=$($id2After.Color)"
        }

        # Stale identity fails closed (never defaults to Lead; disables all mutation controls incl. Reset/Apply/H2-H4).
        [void](Save-LocalHumanIdentity -BoardPath $h18Board -ParticipantId "human-99")
        $idStale = Resolve-ActiveClientIdentity -BoardPath $h18Board
        Apply-ClientIdentityUiState -Identity $idStale
        $staleOk = ($idStale.State -eq 'stale') -and ($idStale.ActorKind -eq 'none') -and
                   (-not $txtPrompt.IsEnabled) -and (-not $btnCloseProject.IsEnabled) -and
                   (-not $btnApply.IsEnabled) -and (-not $btnReset.IsEnabled) -and
                   (-not $btnSendKickoffPrompt.IsEnabled) -and (-not $btnCopyKickoffPrompt.IsEnabled) -and (-not $btnCompareNotes.IsEnabled) -and
                   (-not $btnNewBoard.IsEnabled) -and (-not $btnAdoptFolder.IsEnabled) -and (-not $txtBugs.IsEnabled) -and
                   (-not $chkSignHuman.IsEnabled) -and (-not $chkSignCursor.IsEnabled) -and (-not $chkSignGemini.IsEnabled) -and
                   (-not $btnHuman2.IsEnabled) -and (-not $btnHuman3.IsEnabled) -and (-not $btnHuman4.IsEnabled) -and
                   (-not $rbGo.IsEnabled) -and (-not $rbPause.IsEnabled) -and (-not $rbStop.IsEnabled) -and
                   $btnClientIdentity.IsEnabled -and ([string]$btnClientIdentity.Content -match 'Stale')
        if ($staleOk) {
            Add-Pass "HUM18_STALE_FAIL_CLOSED"
        } else {
            Add-Fail "HUM18_STALE_FAIL_CLOSED state=$($idStale.State) actor=$($idStale.ActorKind) content=$($btnClientIdentity.Content)"
        }

        # HUM26: Lead-approved join requests (Submit -> Approve next free slot -> auto-promote local id; Deny; full slots).
        $jr1 = Submit-JoinRequest -BoardPath $h18Board -DisplayName "Alex" -Color "#F5C2E7"
        $jr2 = Submit-JoinRequest -BoardPath $h18Board -DisplayName "Jordan" -Color "#94E2D5"
        $jrPend = @(Get-PendingJoinRequests -BoardPath $h18Board)
        $app1 = Approve-JoinRequest -BoardPath $h18Board -RequestId $jr1.RequestId
        $deny2 = Deny-JoinRequest -BoardPath $h18Board -RequestId $jr2.RequestId
        $afterJrBoard = [System.IO.File]::ReadAllText($h18Board, [System.Text.Encoding]::UTF8)
        $pAlex = @(Get-BoardParticipants -Raw $afterJrBoard | Where-Object { $_.id -eq 'human-3' }) | Select-Object -First 1
        $alexAccess = Get-HumanAccessLevel -BoardPath $h18Board -ParticipantId 'human-3'
        # Simulate Alex's client polling after approval: auto-promotes local pendingJoinRequestId -> human-3.
        $pc3Dir = Join-Path $hum18Dir "pc3"; New-Item -ItemType Directory -Path $pc3Dir -Force | Out-Null
        $script:UserConfigDir  = $pc3Dir
        $script:UserConfigPath = Join-Path $pc3Dir "config.json"
        Save-LocalPendingJoinRequest -BoardPath $h18Board -RequestId $jr1.RequestId
        Sync-JoinRequestsUi -BoardPath $h18Board
        $alexId = Resolve-ActiveClientIdentity -BoardPath $h18Board
        # Fill human-4 and verify a 5th human fails with no_free_slots.
        $jr3 = Submit-JoinRequest -BoardPath $h18Board -DisplayName "Sam" -Color "#FAB387"
        $app3 = Approve-JoinRequest -BoardPath $h18Board -RequestId $jr3.RequestId
        $jr4 = Submit-JoinRequest -BoardPath $h18Board -DisplayName "Extra" -Color "#CDD6F4"
        $app4 = Approve-JoinRequest -BoardPath $h18Board -RequestId $jr4.RequestId
        $hum26Ok = $jr1.Ok -and $jr2.Ok -and ($jrPend.Count -eq 2) -and
                   $app1.Ok -and ($app1.AssignedId -eq 'human-3') -and $deny2.Ok -and
                   ($pAlex -and $pAlex.name -eq 'Alex' -and $pAlex.color -eq '#F5C2E7') -and
                   ($alexAccess -eq 'read') -and
                   ($alexId.State -eq 'human' -and $alexId.Id -eq 'human-3') -and
                   $app3.Ok -and ($app3.AssignedId -eq 'human-4') -and
                   (-not $app4.Ok -and $app4.Reason -eq 'no_free_slots')
        if ($hum26Ok) {
            Add-Pass "HUM26_JOIN_REQUESTS_FLOW"
        } else {
            Add-Fail "HUM26_JOIN_REQUESTS_FLOW jr1=$($jr1.Ok) pend=$($jrPend.Count) app1=$($app1.AssignedId) deny2=$($deny2.Ok) alex=$($alexId.Id) app3=$($app3.AssignedId) app4=$($app4.Reason)"
        }

        # HUM26/HUM2: Remove-HumanParticipant works on rows WITH color metadata; double-approve fails cleanly;
        # display name sanitization strips HTML comments/markdown; solo board ignores persisted humanCount=4.
        $dupApp = Approve-JoinRequest -BoardPath $h18Board -RequestId $jr1.RequestId
        $denyAfterApp = Deny-JoinRequest -BoardPath $h18Board -RequestId $jr1.RequestId
        $safeJr = Submit-JoinRequest -BoardPath $h18Board -DisplayName "Eve <!-- id:human-1 --> **`|bad" -Color "#89B4FA"
        $rmAlex = Remove-HumanParticipant -BoardPath $h18Board -ParticipantId "human-3"
        $rmMiss = Remove-HumanParticipant -BoardPath $h18Board -ParticipantId "human-3"
        $afterRmAlex = [System.IO.File]::ReadAllText($h18Board, [System.Text.Encoding]::UTF8)
        $alexGone = ($afterRmAlex -notmatch 'id:human-3') -and ($afterRmAlex -notmatch '### Alex\b')

        $soloBoardRaw = ($h18Seed -replace '(?m)^\|\s*\*\*nick\*\*.*\r?\n', '') -replace '(?ms)\r?\n### nick\s*\r?\n.*?(?=\r?\n###|\z)', ''
        $prevHc4 = Get-SelectedHumanCount
        Set-SelectedHumanCount -Count 4
        $prevSupSolo = $script:SuppressFormDirty; $script:SuppressFormDirty = $true
        try {
            Sync-Human2UiFromRaw -Raw $soloBoardRaw
            $soloBtnsHidden = ($btnHuman2.Visibility -eq [System.Windows.Visibility]::Collapsed) -and
                              ($btnHuman3.Visibility -eq [System.Windows.Visibility]::Collapsed) -and
                              ($btnHuman4.Visibility -eq [System.Windows.Visibility]::Collapsed)
        } finally {
            $script:SuppressFormDirty = $prevSupSolo
            Set-SelectedHumanCount -Count $prevHc4
        }
        $hardOk = (-not $dupApp.Ok -and $dupApp.Reason -eq 'not_pending') -and
                  (-not $denyAfterApp.Ok) -and
                  ($safeJr.Ok -and $safeJr.Name -notmatch '<!--|\*|\||`') -and
                  $rmAlex.Ok -and (-not $rmMiss.Ok) -and $alexGone -and $soloBtnsHidden
        if ($hardOk) {
            Add-Pass "HUM26_REMOVE_ATOMIC_SANITIZE_AND_SOLO"
        } else {
            Add-Fail "HUM26_REMOVE_ATOMIC_SANITIZE_AND_SOLO dup=$($dupApp.Reason) safe=$($safeJr.Name) rm=$($rmAlex.Ok)/$($rmMiss.Ok) gone=$alexGone solo=$soloBtnsHidden"
        }

        # HUM27: Shared XAML-inventory default-deny allowlist & 5-state IsEnabled assertions.
        $invNames = @(Get-MainWindowInteractiveControlNames)
        $pol = Get-ClientIdentityControlPolicy
        $unclassified = @($invNames | Where-Object { -not $pol.ContainsKey($_) })
        $mustBeLead = @('btnRepromptCursor','btnRepromptGemini','btnRepromptBoth','btnPromoteSeat1','btnPromoteSeat2','cbPhase','cbPresets','btnUpdateController')
        $leadClassOk = (@($mustBeLead | Where-Object { $pol[$_] -ne 'lead_only' }).Count -eq 0)
        $stateMismatches = [System.Collections.Generic.List[string]]::new()
        $testStates = @(
            [PSCustomObject]@{ Label='lead';   Id=[PSCustomObject]@{ State='lead';  Id='human-1'; Name='Steven (Lead)'; Color='#F9E2AF'; ActorKind='lead' } },
            [PSCustomObject]@{ Label='human2'; Id=[PSCustomObject]@{ State='human'; Id='human-2'; Name='nick';          Color='#89B4FA'; ActorKind='human' } },
            [PSCustomObject]@{ Label='human3'; Id=[PSCustomObject]@{ State='human'; Id='human-3'; Name='alex';          Color='#F5C2E7'; ActorKind='human' } },
            [PSCustomObject]@{ Label='unset';  Id=[PSCustomObject]@{ State='unset'; Id='';        Name='';              Color='#F9E2AF'; ActorKind='none' } },
            [PSCustomObject]@{ Label='stale';  Id=[PSCustomObject]@{ State='stale'; Id='human-9'; Name='';              Color='#F38BA8'; ActorKind='none' } }
        )
        foreach ($st in $testStates) {
            Apply-ClientIdentityUiState -Identity $st.Id
            foreach ($n in $invNames) {
                $ctl = $window.FindName($n)
                if (-not $ctl) { continue }
                $bucket = if ($pol.ContainsKey($n)) { $pol[$n] } else { 'unknown' }
                $expected = switch ($bucket) {
                    'always_safe_readonly' { $true }
                    'local_ui_only'        { $true }
                    'lead_only'            { ($st.Id.State -eq 'lead') }
                    'relaunch_safe'        { ($st.Id.State -eq 'lead' -or $st.Id.State -eq 'human') }
                    'board_navigation'     { $true }
                    'human_slot_or_escalate' {
                        if ($n -eq 'rbPause' -or $n -eq 'rbStop') {
                            ($st.Id.State -eq 'lead' -or $st.Id.State -eq 'human')
                        } elseif ($n -match '^(?:btnHuman|chkSignHuman)([2-4])$') {
                            ($st.Id.State -eq 'lead') -or ($st.Id.State -eq 'human' -and $st.Id.Id -eq "human-$($Matches[1])")
                        } else { $false }
                    }
                    default { $false }
                }
                if ([bool]$ctl.IsEnabled -ne [bool]$expected) {
                    [void]$stateMismatches.Add("$($st.Label):$n=$($ctl.IsEnabled)/exp=$expected")
                }
            }
        }
        # Verify unchanged sync does NOT toggle txtPrompt.IsEnabled (no focus drop on 2s timer).
        $leadIdentityObj = [PSCustomObject]@{ State='lead'; Id='human-1'; Name='Steven (Lead)'; Color='#F9E2AF'; ActorKind='lead' }
        Apply-ClientIdentityUiState -Identity $leadIdentityObj
        $toggleCount = 0
        $toggleHandler = [System.Windows.DependencyPropertyChangedEventHandler]{ param($s, $e) $script:Hum27ToggleCount++ }
        $script:Hum27ToggleCount = 0
        $txtPrompt.add_IsEnabledChanged($toggleHandler)
        try {
            Apply-ClientIdentityUiState -Identity $leadIdentityObj
            Apply-ClientIdentityUiState -Identity $leadIdentityObj
        } finally {
            $txtPrompt.remove_IsEnabledChanged($toggleHandler)
        }
        $noFocusDropOk = ($script:Hum27ToggleCount -eq 0)
        # Verify context-menu Promote items disable for non-Lead and Promote-SelectedBulletToAlignment refuses writes.
        $humanIdentityObj = [PSCustomObject]@{ State='human'; Id='human-2'; Name='nick'; Color='#89B4FA'; ActorKind='human' }
        Apply-ClientIdentityUiState -Identity $humanIdentityObj
        $ctxDisabled = $true
        foreach ($rtb in @($rtbCursorLast, $rtbGeminiLast)) {
            if ($rtb -and $rtb.ContextMenu) {
                foreach ($mi in $rtb.ContextMenu.Items) {
                    if ($mi -and $mi.IsEnabled) { $ctxDisabled = $false }
                }
            }
        }
        $prevAlignText = $txtAlignment.Text
        Promote-SelectedBulletToAlignment -rtbSource $rtbCursorLast -seatName "Cursor"
        $promoteRefused = ($txtAlignment.Text -eq $prevAlignText)
        # Verify feature setters cannot re-enable Lead-only controls for non-Lead, and feature locks survive identity round-trips.
        $origDiskNewerForH27 = $script:DiskScriptIsNewer
        $origNewerSinceForH27 = $script:NewerScriptSinceUtc
        $origNewerWriteForH27 = $script:NewerScriptWriteTime
        $origKickoffIdxForH27 = $cbKickoffTarget.SelectedIndex
        $origSeat1IdxForH27 = $cbSeat1Client.SelectedIndex
        $origClientsPathForH27 = $script:ClientsConfigPath
        $humanFeatureSetterOk = $false
        $relaunchLockOk = $false
        $codexTargetLockOk = $false
        try {
            $script:ClientsConfigPath = Join-Path $hum18Dir "clients-h27.json"
            # Current identity is human here. Feature branches must keep Lead-only controls disabled.
            $script:DiskScriptIsNewer = $false
            $script:NewerScriptSinceUtc = $null
            Sync-CodexNewChatState -seat1 'Cursor' -seat2 'Antigravity' -target 'Both'
            $humanFeatureSetterOk = (-not $chkNewChatKickoff.IsEnabled) -and (Test-RelaunchButtonAllowed)

            # Lead + active AI script write lock: Apply must keep btnRelaunch disabled, including across an identity round-trip.
            Apply-ClientIdentityUiState -Identity $leadIdentityObj
            $script:DiskScriptIsNewer = $true
            $script:NewerScriptSinceUtc = [DateTime]::UtcNow
            Apply-ClientIdentityUiState -Identity $leadIdentityObj
            $leadLocked = -not $btnRelaunch.IsEnabled
            Apply-ClientIdentityUiState -Identity $humanIdentityObj
            Apply-ClientIdentityUiState -Identity $leadIdentityObj
            $roundTripLocked = -not $btnRelaunch.IsEnabled
            $script:DiskScriptIsNewer = $false
            $script:NewerScriptSinceUtc = $null
            Apply-ClientIdentityUiState -Identity $leadIdentityObj
            Apply-ClientIdentityUiState -Identity $humanIdentityObj
            $humanRelaunchUnlocked = $btnRelaunch.IsEnabled -and (Test-RelaunchButtonAllowed)
            Apply-ClientIdentityUiState -Identity $leadIdentityObj
            $relaunchLockOk = $leadLocked -and $roundTripLocked -and $btnRelaunch.IsEnabled -and $humanRelaunchUnlocked

            # Lead + Codex kickoff target: Apply must keep chkNewChatKickoff disabled, including after an identity round-trip.
            $codexIdxForH27 = $cbSeat1Client.Items.IndexOf('Codex')
            if ($codexIdxForH27 -ge 0) {
                $cbKickoffTarget.SelectedIndex = 0
                $cbSeat1Client.SelectedIndex = $codexIdxForH27
                Apply-ClientIdentityUiState -Identity $leadIdentityObj
                $codexLeadDisabled = -not $chkNewChatKickoff.IsEnabled
                Apply-ClientIdentityUiState -Identity $humanIdentityObj
                Apply-ClientIdentityUiState -Identity $leadIdentityObj
                $codexTargetLockOk = $codexLeadDisabled -and (-not $chkNewChatKickoff.IsEnabled)
            }
        } finally {
            $script:DiskScriptIsNewer = $origDiskNewerForH27
            $script:NewerScriptSinceUtc = $origNewerSinceForH27
            $script:NewerScriptWriteTime = $origNewerWriteForH27
            $cbKickoffTarget.SelectedIndex = $origKickoffIdxForH27
            $cbSeat1Client.SelectedIndex = $origSeat1IdxForH27
            Apply-ClientIdentityUiState -Identity $leadIdentityObj
            $script:ClientsConfigPath = $origClientsPathForH27
        }
        if ($invNames.Count -ge 70 -and $unclassified.Count -eq 0 -and $leadClassOk -and $stateMismatches.Count -eq 0 -and $noFocusDropOk -and $ctxDisabled -and $promoteRefused -and $humanFeatureSetterOk -and $relaunchLockOk -and $codexTargetLockOk) {
            Add-Pass "HUM27_CONTROL_INVENTORY_ALLOWLIST"
        } else {
            Add-Fail "HUM27_CONTROL_INVENTORY_ALLOWLIST inv=$($invNames.Count) unclass=$($unclassified -join ',') leadClass=$leadClassOk mis=$($stateMismatches -join ';') toggles=$($script:Hum27ToggleCount) ctxDisabled=$ctxDisabled promoteRefused=$promoteRefused humanFeature=$humanFeatureSetterOk relaunchLock=$relaunchLockOk codexLock=$codexTargetLockOk"
        }

        # HUM28: Join-request per-client supersede/dedupe, pending cap, bounded history, and transition-only Lead toast.
        $j28Dir = Join-Path $hum18Dir "hum28-jr"; New-Item -ItemType Directory -Path $j28Dir -Force | Out-Null
        $j28Board = Join-Path $j28Dir "blackboard.md"
        [System.IO.File]::WriteAllText($j28Board, $h18Seed, [System.Text.Encoding]::UTF8)
        $rA1 = Submit-JoinRequest -BoardPath $j28Board -DisplayName "ClientA-Old" -Color "#89B4FA" -ClientId "cli-aaaaaaaaaaaa"
        $rA2 = Submit-JoinRequest -BoardPath $j28Board -DisplayName "ClientA-New" -Color "#A6E3A1" -ClientId "cli-aaaaaaaaaaaa"
        $allAfterA = @(Get-JoinRequests -BoardPath $j28Board)
        $pendAfterA = @(Get-PendingJoinRequests -BoardPath $j28Board)
        $a1Row = @($allAfterA | Where-Object { $_.id -eq $rA1.RequestId }) | Select-Object -First 1
        # Fill remaining pending slots up to $script:MaxPendingJoinRequests, verify next unique client hits pending_limit.
        $capHit = $false
        for ($k = 2; $k -le ($script:MaxPendingJoinRequests + 1); $k++) {
            $rk = Submit-JoinRequest -BoardPath $j28Board -DisplayName "User$k" -Color "#CDD6F4" -ClientId ("cli-{0:D12}" -f $k)
            if (-not $rk.Ok -and $rk.Reason -eq 'pending_limit') { $capHit = $true }
        }
        # Bound history: exceed MaxJoinRequestHistory with repeated supersedes from one client.
        for ($h = 1; $h -le ($script:MaxJoinRequestHistory + 5); $h++) {
            [void](Submit-JoinRequest -BoardPath $j28Board -DisplayName "Hist$h" -Color "#F5C2E7" -ClientId "cli-aaaaaaaaaaaa")
        }
        $resolvedAfter = @(Get-JoinRequests -BoardPath $j28Board | Where-Object { $_.status -ne 'pending' })
        # Transition-only Lead toast: fires once on arrival, NOT on repeat sync tick.
        Apply-ClientIdentityUiState -Identity ([PSCustomObject]@{ State='lead'; Id='human-1'; Name='Steven (Lead)'; Color='#F9E2AF'; ActorKind='lead' })
        $script:LastSeenPendingJoinRequestIds = @{}
        $script:JoinToastFireCount = 0
        Poll-JoinRequestsUi -BoardPath $j28Board
        $toast1 = $script:JoinToastFireCount
        Poll-JoinRequestsUi -BoardPath $j28Board
        $toast2 = $script:JoinToastFireCount
        $j28Ok = $rA1.Ok -and $rA2.Ok -and ($rA2.SupersededCount -eq 1) -and
                 ($a1Row -and $a1Row.status -eq 'superseded') -and ($pendAfterA.Count -eq 1) -and
                 $capHit -and ($resolvedAfter.Count -le $script:MaxJoinRequestHistory) -and
                 ($toast1 -eq 1) -and ($toast2 -eq 1)
        if ($j28Ok) {
            Add-Pass "HUM28_JOIN_DEDUPE_CAP_HISTORY_TOAST"
        } else {
            Add-Fail "HUM28_JOIN_DEDUPE_CAP_HISTORY_TOAST sup=$($rA2.SupersededCount) a1=$($a1Row.status) pend=$($pendAfterA.Count) cap=$capHit res=$($resolvedAfter.Count) t1=$toast1 t2=$toast2"
        }
    } finally {
        $script:UserConfigDir        = $origUCDir
        $script:UserConfigPath       = $origUCPath
        $script:ActiveClientIdentity = $origActiveI
        $script:SuppressConfigSave   = $origSuppressSave
        if ($txtPrompt)       { $txtPrompt.IsEnabled       = $origPromptEn }
        if ($txtAlignment)    { $txtAlignment.IsEnabled    = $origAlignEn }
        if ($btnCloseProject) { $btnCloseProject.IsEnabled = $origCloseEn }
        if ($btnHuman1)       { $btnHuman1.IsEnabled       = $origH1BtnEn }
        if ($rbGo)            { $rbGo.IsEnabled            = $origGoEn }
        if ($rbPause)         { $rbPause.IsEnabled         = $origPauseEn }
        if ($rbStop)          { $rbStop.IsEnabled          = $origStopEn }
        if (Test-Path -LiteralPath $hum18Dir) { Remove-Item -LiteralPath $hum18Dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
} finally {
    if (Test-Path -LiteralPath $h27Dir) { Remove-Item -LiteralPath $h27Dir -Recurse -Force -ErrorAction SilentlyContinue }
}

    # HUM30: a second human submits prompt/steering proposals; only a Lead approval appends to the board.
    $hum30Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-hum30-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $hum30Dir -Force | Out-Null
    try {
        $hum30Board = Join-Path $hum30Dir "blackboard.md"
        $hum30Seed = @(
            "# Dual-Session Agent Blackboard",
            "",
            '> **Flow Control**: `🟢 GO`',
            '> **Project Phase**: `discuss`',
            "",
            "## Agent Roles & Safety",
            "",
            "| Participant | Active Role | Status | Sign-off (Complete) |",
            "|-------------|-------------|--------|---------------------|",
            '| **Alice (Lead)** | `lead` | Active | [ ] | <!-- id:human-1 -->',
            '| **Bob** | `co-reviewer` | Active | [ ] | <!-- id:human-2 -->',
            '| **Cursor** | `advise` | Active | [ ] |',
            '| **Antigravity** | `advise` | Active | [ ] |',
            "",
            "## Current Objective & Prompt",
            "",
            "Existing prompt.",
            "",
            "---",
            "",
            "## Alignment & Agreed Decisions",
            "",
            "- **Agreed**: [AG-1] Keep this alignment.",
            "",
            "---",
            "",
            "## Bugs",
            "",
            "_None_",
            "",
            "---",
            "",
            "## Working Notes & Scratchpads",
            "",
            "### Alice (Lead)",
            "- Existing steering note.",
            "",
            "### Cursor Scratchpad",
            "- Keep cursor pad.",
            "",
            "### Bob",
            "- Keep Bob pad."
        ) -join "`r`n"
        [System.IO.File]::WriteAllText($hum30Board, $hum30Seed, (New-Object System.Text.UTF8Encoding($false)))
        $hum30Before = [System.IO.File]::ReadAllText($hum30Board, [System.Text.Encoding]::UTF8)

        $hum30Prompt = Submit-HumanProposal -BoardPath $hum30Board -Kind 'prompt' -Text "Approve this prompt.`nSecond prompt line." -ParticipantId 'human-2' -ClientId 'cli-hum30'
        $hum30Steer = Submit-HumanProposal -BoardPath $hum30Board -Kind 'steering' -Text "Approve this steering note." -ParticipantId 'human-2' -ClientId 'cli-hum30'
        $hum30Lead = Submit-HumanProposal -BoardPath $hum30Board -Kind 'prompt' -Text "Lead cannot be an author." -ParticipantId 'human-1' -ClientId 'cli-hum30'
        $hum30Duplicate = Submit-HumanProposal -BoardPath $hum30Board -Kind 'prompt' -Text "Approve this prompt.`nSecond prompt line." -ParticipantId 'human-2' -ClientId 'cli-hum30'
        $hum30Pending = @(Get-PendingHumanProposals -BoardPath $hum30Board)
        $hum30SubmittedOnly = ([System.IO.File]::ReadAllText($hum30Board, [System.Text.Encoding]::UTF8) -eq $hum30Before)
        $hum30SubmitOk = $hum30Prompt.Ok -and $hum30Steer.Ok -and (-not $hum30Lead.Ok) -and ($hum30Lead.Reason -eq 'invalid_author') -and
            $hum30Duplicate.Ok -and ($hum30Duplicate.Reason -eq 'duplicate') -and ($hum30Duplicate.ProposalId -eq $hum30Prompt.ProposalId) -and
            ($hum30Pending.Count -eq 2) -and $hum30SubmittedOnly -and
            (@($hum30Pending | Where-Object { $_.authorName -eq 'Bob' -and $_.kind -eq 'prompt' }).Count -eq 1)

        $hum30ApprovePrompt = Approve-HumanProposal -BoardPath $hum30Board -RequestId $hum30Prompt.ProposalId
        $hum30ApproveSteer = Approve-HumanProposal -BoardPath $hum30Board -RequestId $hum30Steer.ProposalId
        $hum30After = [System.IO.File]::ReadAllText($hum30Board, [System.Text.Encoding]::UTF8)
        $hum30PromptBody = Get-LastMarkdownBody $hum30After '##\s+Current Objective\s*&\s*Prompt'
        $hum30SteerBody = Get-LastMarkdownBody $hum30After '###\s+Alice\s+\(Lead\)'
        $hum30DupApprove = Approve-HumanProposal -BoardPath $hum30Board -RequestId $hum30Prompt.ProposalId
        $hum30DupDeny = Deny-HumanProposal -BoardPath $hum30Board -RequestId $hum30Steer.ProposalId
        $hum30ApproveOk = $hum30ApprovePrompt.Ok -and $hum30ApproveSteer.Ok -and
            ($hum30PromptBody -match 'Existing prompt\.') -and ($hum30PromptBody -match 'Approve this prompt\.') -and ($hum30PromptBody -match 'Second prompt line\.') -and
            ($hum30SteerBody -match 'Existing steering note\.') -and ($hum30SteerBody -match 'Approve this steering note\.') -and
            ($hum30PromptBody -notmatch 'Approve this steering note\.') -and ($hum30SteerBody -notmatch 'Approve this prompt\.') -and
            ($hum30After -match 'Keep cursor pad\.') -and ($hum30After -match 'Keep Bob pad\.') -and
            ($hum30After -match '(?m)^\|\s*\*\*Bob\*\*\s*\|\s*`co-reviewer`') -and
            ($hum30After.Contains("`r`n") -and ($hum30After -notmatch '(?<!\r)\n')) -and
            (-not $hum30DupApprove.Ok) -and ($hum30DupApprove.Reason -eq 'not_pending') -and (-not $hum30DupDeny.Ok) -and
            (@(Get-PendingHumanProposals -BoardPath $hum30Board).Count -eq 0)
        if ($hum30SubmitOk -and $hum30ApproveOk) {
            Add-Pass "HUM30_HUMAN_PROPOSAL_APPROVAL"
        } else {
            Add-Fail "HUM30_HUMAN_PROPOSAL_APPROVAL submit=$hum30SubmitOk approve=$hum30ApproveOk pendingBefore=$($hum30Pending.Count) lead=$($hum30Lead.Reason) dup=$($hum30Duplicate.Reason) promptApprove=$($hum30ApprovePrompt.Reason) steerApprove=$($hum30ApproveSteer.Reason) dupApprove=$($hum30DupApprove.Reason)"
        }

        $hum30DenySubmit = Submit-HumanProposal -BoardPath $hum30Board -Kind 'steering' -Text "DO NOT ADD THIS STEERING NOTE" -ParticipantId 'human-2' -ClientId 'cli-hum30'
        $hum30Deny = Deny-HumanProposal -BoardPath $hum30Board -RequestId $hum30DenySubmit.ProposalId
        $hum30AfterDeny = [System.IO.File]::ReadAllText($hum30Board, [System.Text.Encoding]::UTF8)
        $hum30DenyOk = $hum30DenySubmit.Ok -and $hum30Deny.Ok -and ($hum30AfterDeny -eq $hum30After) -and ($hum30AfterDeny -notmatch 'DO NOT ADD THIS') -and
            (@(Get-PendingHumanProposals -BoardPath $hum30Board).Count -eq 0)
        $hum30CapSubmits = @()
        for ($hum30i = 1; $hum30i -le $script:MaxPendingHumanProposals; $hum30i++) {
            $hum30CapSubmits += Submit-HumanProposal -BoardPath $hum30Board -Kind 'prompt' -Text "Cap test proposal $hum30i" -ParticipantId 'human-2' -ClientId 'cli-hum30'
        }
        $hum30CapHit = Submit-HumanProposal -BoardPath $hum30Board -Kind 'prompt' -Text "Cap overflow proposal" -ParticipantId 'human-2' -ClientId 'cli-hum30'
        $hum30Policy = Get-ClientIdentityControlPolicy
        $hum30Button = $window.FindName("btnHumanProposals")
        $hum30GiDir = Join-Path $hum30Dir "gitignore-target"
        New-Item -ItemType Directory -Path $hum30GiDir -Force | Out-Null
        [void](Add-BoardGitignoreRules $hum30GiDir)
        $hum30GiText = [System.IO.File]::ReadAllText((Join-Path $hum30GiDir ".gitignore"), [System.Text.Encoding]::UTF8)
        $hum30GiOk = ($hum30GiText -match '(?m)^\.ai/human-proposals\.json\s*$') -and ($hum30GiText -match '(?m)^\.ai/human-proposals\.json\.bak\s*$')
        $hum30CapOk = (@($hum30CapSubmits | Where-Object { -not $_.Ok }).Count -eq 0) -and (-not $hum30CapHit.Ok) -and ($hum30CapHit.Reason -eq 'pending_limit') -and
            ($hum30Policy['btnHumanProposals'] -eq 'lead_only') -and ($hum30Button -ne $null) -and $hum30GiOk
        if ($hum30DenyOk -and $hum30CapOk) {
            Add-Pass "HUM30_HUMAN_PROPOSAL_DENY_CAP_AND_POLICY"
        } else {
            Add-Fail "HUM30_HUMAN_PROPOSAL_DENY_CAP_AND_POLICY deny=$hum30DenyOk cap=$hum30CapOk hit=$($hum30CapHit.Reason) submits=$($hum30CapSubmits.Count)"
        }
    } finally {
        if (Test-Path -LiteralPath $hum30Dir) { Remove-Item -LiteralPath $hum30Dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    # HUM31: Lead-controlled human access levels and optional Lead-role key lock.
    $hum31Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-hum31-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $hum31Dir -Force | Out-Null
    $origH31UcDir = $script:UserConfigDir
    $origH31UcPath = $script:UserConfigPath
    $origH31Identity = $script:ActiveClientIdentity
    try {
        $hum31Board = Join-Path $hum31Dir "blackboard.md"
        [System.IO.File]::WriteAllText($hum31Board, $hum30Seed, (New-Object System.Text.UTF8Encoding($false)))
        $hum31PromptBase = Remove-DanglingSeparators (Get-LastMarkdownBody $hum30Seed '##\s+Current Objective\s*&\s*Prompt')
        $hum31SteerBase = Get-LastMarkdownBody $hum30Seed '###\s+Alice\s+\(Lead\)'

        $hum31ReadSet = Set-HumanAccessLevel -BoardPath $hum31Board -ParticipantId 'human-2' -Level 'read'
        $hum31ReadSubmit = Submit-HumanProposal -BoardPath $hum31Board -Kind 'prompt' -Text "Read access must not submit." -ParticipantId 'human-2'
        $hum31ReadEdit = Save-HumanManagedEdits -BoardPath $hum31Board -ParticipantId 'human-2' -PromptText $hum31PromptBase -SteeringText $hum31SteerBase -ExpectedPrompt $hum31PromptBase -ExpectedSteering $hum31SteerBase
        $hum31ReadOk = $hum31ReadSet.Ok -and ($hum31ReadSubmit.Reason -eq 'access_denied') -and ($hum31ReadEdit.Reason -eq 'access_denied')

        $hum31ApprovalSet = Set-HumanAccessLevel -BoardPath $hum31Board -ParticipantId 'human-2' -Level 'approval'
        $hum31ApprovalSubmit = Submit-HumanProposal -BoardPath $hum31Board -Kind 'prompt' -Text "Approval access can submit." -ParticipantId 'human-2'
        $hum31ApprovalEdit = Save-HumanManagedEdits -BoardPath $hum31Board -ParticipantId 'human-2' -PromptText "No direct edit yet." -SteeringText $hum31SteerBase -ExpectedPrompt $hum31PromptBase -ExpectedSteering $hum31SteerBase
        $hum31ApprovalOk = $hum31ApprovalSet.Ok -and $hum31ApprovalSubmit.Ok -and ($hum31ApprovalEdit.Reason -eq 'access_denied')

        $hum31EditSet = Set-HumanAccessLevel -BoardPath $hum31Board -ParticipantId 'human-2' -Level 'edit'
        $hum31BeforeDirectRaw = [System.IO.File]::ReadAllText($hum31Board, [System.Text.Encoding]::UTF8)
        $hum31BeforePrompt = Remove-DanglingSeparators (Get-LastMarkdownBody $hum31BeforeDirectRaw '##\s+Current Objective\s*&\s*Prompt')
        $hum31BeforeSteer = Get-LastMarkdownBody $hum31BeforeDirectRaw '###\s+Alice\s+\(Lead\)'
        $hum31Direct = Save-HumanManagedEdits -BoardPath $hum31Board -ParticipantId 'human-2' -PromptText "Edited prompt for Bob.`nSecond line." -SteeringText "Edited steering for Bob." -ExpectedPrompt $hum31PromptBase -ExpectedSteering $hum31SteerBase
        $hum31AfterDirect = [System.IO.File]::ReadAllText($hum31Board, [System.Text.Encoding]::UTF8)
        $hum31DirectPrompt = Remove-DanglingSeparators (Get-LastMarkdownBody $hum31AfterDirect '##\s+Current Objective\s*&\s*Prompt')
        $hum31DirectSteer = Get-LastMarkdownBody $hum31AfterDirect '###\s+Alice\s+\(Lead\)'
        $hum31Conflict = Save-HumanManagedEdits -BoardPath $hum31Board -ParticipantId 'human-2' -PromptText "Stale overwrite." -SteeringText "Stale overwrite." -ExpectedPrompt $hum31PromptBase -ExpectedSteering $hum31SteerBase
        $hum31DirectOk = $hum31EditSet.Ok -and $hum31Direct.Ok -and
            ($hum31DirectPrompt -match 'Edited prompt for Bob\.') -and ($hum31DirectPrompt -match 'Second line\.') -and
            ($hum31DirectSteer -match 'Edited steering for Bob\.') -and
            ($hum31AfterDirect -match 'Keep Bob pad\.') -and ($hum31AfterDirect -match 'Keep cursor pad\.') -and
            (-not $hum31Conflict.Ok) -and ($hum31Conflict.Reason -eq 'conflict')
        if ($hum31ReadOk -and $hum31ApprovalOk -and $hum31DirectOk) {
            Add-Pass "HUM31_HUMAN_ACCESS_LEVELS"
        } else {
            Add-Fail "HUM31_HUMAN_ACCESS_LEVELS read=$hum31ReadOk approval=$hum31ApprovalOk direct=$hum31DirectOk readSubmit=$($hum31ReadSubmit.Reason) readEdit=$($hum31ReadEdit.Reason) approvalEdit=$($hum31ApprovalEdit.Reason) directReason=$($hum31Direct.Reason) conflict=$($hum31Conflict.Reason) promptMatch=$($hum31DirectPrompt -match 'Edited prompt for Bob\.') steerMatch=$($hum31DirectSteer -match 'Edited steering for Bob\.') pEq=$($hum31PromptBase -eq $hum31BeforePrompt) sEq=$($hum31SteerBase -eq $hum31BeforeSteer) pBaseLen=$($hum31PromptBase.Length) pNowLen=$($hum31BeforePrompt.Length) sBaseLen=$($hum31SteerBase.Length) sNowLen=$($hum31BeforeSteer.Length)"
        }

        $hum31Home = Join-Path $hum31Dir "home"
        New-Item -ItemType Directory -Path $hum31Home -Force | Out-Null
        $script:UserConfigDir = $hum31Home
        $script:UserConfigPath = Join-Path $hum31Home "config.json"
        [void](Save-LocalHumanIdentity -BoardPath $hum31Board -ParticipantId 'human-1')
        $hum31LegacyState = (Resolve-ActiveClientIdentity -BoardPath $hum31Board -Raw $hum30Seed).State
        $script:ActiveClientIdentity = [PSCustomObject]@{ State='human'; Id='human-2'; Name='Bob'; Color='#89B4FA'; ActorKind='human' }
        $hum31NotLead = Enable-LeadBoardLock -BoardPath $hum31Board
        $script:ActiveClientIdentity = [PSCustomObject]@{ State='lead'; Id='human-1'; Name='Alice (Lead)'; Color='#F9E2AF'; ActorKind='lead' }
        $hum31Create = Enable-LeadBoardLock -BoardPath $hum31Board
        $hum31LockState = Read-LeadBoardLock -BoardPath $hum31Board
        $hum31LocalKey = Get-LocalLeadKey -BoardPath $hum31Board
        $hum31LockRaw = [System.IO.File]::ReadAllText((Get-LeadLockPath -BoardPath $hum31Board), [System.Text.Encoding]::UTF8)
        $hum31KeyValid = Test-LeadBoardKey -BoardPath $hum31Board -Key $hum31LocalKey
        $hum31KeyWrong = Test-LeadBoardKey -BoardPath $hum31Board -Key 'not-the-key'
        $hum31Again = Enable-LeadBoardLock -BoardPath $hum31Board
        $hum31AfterLock = (Resolve-ActiveClientIdentity -BoardPath $hum31Board -Raw $hum30Seed).State
        $hum31NoSecretInShared = ($hum31LocalKey.Length -gt 20) -and ($hum31LockRaw -notmatch [regex]::Escape($hum31LocalKey)) -and ($hum31LockRaw -match '"verifier"')

        $hum31Home2 = Join-Path $hum31Dir "home2"
        New-Item -ItemType Directory -Path $hum31Home2 -Force | Out-Null
        $script:UserConfigDir = $hum31Home2
        $script:UserConfigPath = Join-Path $hum31Home2 "config.json"
        [void](Save-LocalHumanIdentity -BoardPath $hum31Board -ParticipantId 'human-1')
        $hum31NoKeyState = (Resolve-ActiveClientIdentity -BoardPath $hum31Board -Raw $hum30Seed).State
        $hum31Import = Set-LocalLeadKey -BoardPath $hum31Board -BoardId ([string]$hum31LockState.Lock.boardId) -Key $hum31LocalKey
        $hum31WithKeyState = (Resolve-ActiveClientIdentity -BoardPath $hum31Board -Raw $hum30Seed).State
        $hum31LockOk = ($hum31LegacyState -eq 'lead') -and (-not $hum31NotLead.Ok -and $hum31NotLead.Reason -eq 'lead_only') -and
            $hum31Create.Ok -and $hum31LockState.Exists -and $hum31LockState.Valid -and $hum31KeyValid -and (-not $hum31KeyWrong) -and
            (-not $hum31Again.Ok -and $hum31Again.Reason -eq 'already_locked') -and ($hum31AfterLock -eq 'lead') -and
            $hum31NoSecretInShared -and ($hum31NoKeyState -eq 'stale') -and $hum31Import -and ($hum31WithKeyState -eq 'lead')
        if ($hum31LockOk) {
            Add-Pass "HUM31_LEAD_KEY_LOCK_AND_LEGACY_UPGRADE"
        } else {
            Add-Fail "HUM31_LEAD_KEY_LOCK_AND_LEGACY_UPGRADE legacy=$hum31LegacyState notLead=$($hum31NotLead.Reason) create=$($hum31Create.Reason) valid=$($hum31LockState.Valid) key=$hum31KeyValid wrong=$hum31KeyWrong again=$($hum31Again.Reason) after=$hum31AfterLock secret=$hum31NoSecretInShared noKey=$hum31NoKeyState import=$hum31Import withKey=$hum31WithKeyState"
        }
    } finally {
        $script:UserConfigDir = $origH31UcDir
        $script:UserConfigPath = $origH31UcPath
        $script:ActiveClientIdentity = $origH31Identity
        if (Test-Path -LiteralPath $hum31Dir) { Remove-Item -LiteralPath $hum31Dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    # --- HUM34: Close Project / Reset clears populated board ---
    $hum34Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("bb-hum34-" + [guid]::NewGuid().ToString("N"))
    $origH34Board = $script:BlackboardPath
    $origH34HistDir = $script:HistoryDir
    $origH34LastObj = $script:LastLoadedObjective
    $origH34ObjSet = $script:ObjectiveBaselineSet
    $origH34LastAlign = $script:LastLoadedAlignment
    $origH34AlignSet = $script:AlignmentBaselineSet
    $origH34LastBugs = $script:LastLoadedBugs
    $origH34BugsSet = $script:BugsBaselineSet
    $origH34LastNotes = $script:LastLoadedHumanNotes
    $origH34NotesSet = $script:HumanNotesBaselineSet
    $origH34Prompt = $txtPrompt.Text
    $origH34Align = $txtAlignment.Text
    $origH34Bugs = $txtBugs.Text
    $origH34Notes = $txtHumanNotes.Text
    $origH34SignH = $chkSignHuman.IsChecked
    $origH34Sign1 = $chkSignCursor.IsChecked
    $origH34Sign2 = $chkSignGemini.IsChecked
    $origH34SignH2 = if ($chkSignHuman2) { $chkSignHuman2.IsChecked } else { $false }
    $origH34SignH2Vis = if ($chkSignHuman2) { $chkSignHuman2.Visibility } else { [System.Windows.Visibility]::Collapsed }
    $origH34SignH2Content = if ($chkSignHuman2) { $chkSignHuman2.Content } else { "" }
    $origH34Status = $txtStatus.Text
    $origH34Phase = Get-PhaseString
    $origH34S1 = Get-Seat1Client
    $origH34S2 = Get-Seat2Client
    try {
        $hum34AiDir = Join-Path $hum34Dir ".ai"
        $hum34HistDir = Join-Path $hum34AiDir "history"
        New-Item -ItemType Directory -Path $hum34HistDir -Force | Out-Null
        $hum34Board = Join-Path $hum34AiDir "blackboard.md"
        $hum34Seed = @(
            "# Dual-Session Agent Blackboard",
            "",
            "> **Flow Control**: ``🟢 GO``",
            "> **Project Phase**: ``debrief``",
            "> **Active Turn**: Human (Lead)",
            "> **GitHub Issue**: none",
            "> **Enabled Phases**: ``pitch,discuss,plan,implement,review,test,debrief``",
            "> **Implementation Scope**: ``Code``",
            "> **Last Updated**: 2026-12-25 18:00:00",
            "",
            "---",
            "",
            "## Agent Roles & Safety",
            "",
            "| Participant | Active Role | Status | Sign-off (Complete) |",
            "|-------------|-------------|--------|---------------------|",
            "| **Steven (Lead)** | ``lead`` | Active | [x] | <!-- id:human-1 color:#F9E2AF -->",
            "| **Bob** | ``co-reviewer`` | Active | [x] | <!-- id:human-2 color:#89B4FA -->",
            "| **$origH34S1** | ``advise`` | Active | [x] |",
            "| **$origH34S2** | ``advise`` | Active | [x] |",
            "",
            "---",
            "",
            "## Current Objective & Prompt",
            "",
            "HUM34 old objective",
            "",
            "---",
            "",
            "## Alignment & Agreed Decisions",
            "",
            "- **Agreed**: [AG-1] Old alignment decision",
            "",
            "---",
            "",
            "## Bugs",
            "",
            "- Old bug entry",
            "",
            "---",
            "",
            "## Working Notes & Scratchpads",
            "",
            "### Steven (Lead)",
            "- Old lead steering note",
            "",
            "### $origH34S1 Scratchpad",
            "- Old seat1 note",
            "",
            "### $origH34S2 Scratchpad",
            "- Old seat2 note",
            "",
            "### Bob",
            "- Old Bob note"
        ) -join [Environment]::NewLine
        [System.IO.File]::WriteAllText($hum34Board, $hum34Seed, [System.Text.UTF8Encoding]::new($false))
        $script:BlackboardPath = $hum34Board
        $script:HistoryDir = $hum34HistDir
        $script:LastLoadedObjective = "HUM34 old objective"
        $script:ObjectiveBaselineSet = $true
        $script:LastLoadedAlignment = "- **Agreed**: [AG-1] Old alignment decision"
        $script:AlignmentBaselineSet = $true
        $script:LastLoadedBugs = "- Old bug entry"
        $script:BugsBaselineSet = $true
        $script:LastLoadedHumanNotes = "- Old lead steering note"
        $script:HumanNotesBaselineSet = $true

        $txtPrompt.Text = "HUM34 old objective"
        $txtAlignment.Text = "- **Agreed**: [AG-1] Old alignment decision"
        $txtBugs.Text = "- Old bug entry"
        $txtHumanNotes.Text = "- Old lead steering note"
        $chkSignHuman.IsChecked = $true
        $chkSignCursor.IsChecked = $true
        $chkSignGemini.IsChecked = $true
        if ($chkSignHuman2) {
            $chkSignHuman2.Content = "Bob"
            $chkSignHuman2.Visibility = [System.Windows.Visibility]::Visible
            $chkSignHuman2.IsChecked = $true
        }

        # Case 1: Normal non-clear save with blank Alignment must still return $false (conflict guard preserved).
        $txtAlignment.Text = ""
        $hum34BlockedOk = (-not (Save-BlackboardContent -customPath $hum34Board))
        $hum34StillHasAlign = ([System.IO.File]::ReadAllText($hum34Board, [System.Text.Encoding]::UTF8) -match '\[AG-1\] Old alignment decision')

        # Case 2: Clear mode (with archive first) clears all sections, resets H2/AI sign-offs, preserves roles & metadata.
        $hum34Archive = Auto-ArchiveSnapshot -customLabel "hum34-test"
        $hum34ArchiveOk = (-not [string]::IsNullOrWhiteSpace($hum34Archive)) -and (Test-Path -LiteralPath $hum34Archive) -and
            $hum34Archive.StartsWith($hum34HistDir, [System.StringComparison]::OrdinalIgnoreCase) -and
            ([System.IO.File]::ReadAllText($hum34Archive, [System.Text.Encoding]::UTF8) -match '\[AG-1\] Old alignment decision')
        Clear-FormInMemory
        $hum34FormCleared = ([string]::IsNullOrEmpty($txtPrompt.Text)) -and ([string]::IsNullOrEmpty($txtAlignment.Text)) -and
            ([string]::IsNullOrEmpty($txtBugs.Text)) -and (-not $chkSignHuman2.IsChecked)
        Set-Phase "ready"
        $rbGo.IsChecked = $true
        $hum34SaveOk = (Save-BlackboardContent -customPath $hum34Board -clearScratchpads)
        $hum34After = [System.IO.File]::ReadAllText($hum34Board, [System.Text.Encoding]::UTF8)
        $hum34ObjCleared = ([string]::IsNullOrWhiteSpace((Get-ObjectiveBodyFromRaw $hum34After)))
        $hum34AlignCleared = ([string]::IsNullOrWhiteSpace((Get-AlignmentBodyFromRaw $hum34After)))
        $hum34BugsCleared = ([string]::IsNullOrWhiteSpace((Get-BugsBodyFromRaw $hum34After))) -and ($hum34After -match '_None_')
        $hum34NotesCleared = ((Get-HumanNotesBodyFromRaw $hum34After) -eq '- Active steering notes.')
        $hum34PadsCleared = ($hum34After -notmatch 'Old seat1 note') -and ($hum34After -notmatch 'Old seat2 note') -and ($hum34After -notmatch 'Old Bob note')
        $hum34BobRow = ($hum34After -match '\*\*Bob\*\*.*\|\s*\[\s\]\s*\|\s*<!-- id:human-2 color:#89B4FA -->')
        $hum34LeadRow = ($hum34After -match '\*\*Steven \(Lead\)\*\*.*\|\s*\[\s\]\s*\|')
        $hum34NoChecked = ($hum34After -notmatch '\|\s*\[x\]\s*\|')
        $hum34RolesKept = $hum34BobRow -and $hum34LeadRow -and $hum34NoChecked
        $hum34BaselinesReset = ($script:LastLoadedObjective -eq '') -and ($script:LastLoadedAlignment -eq '') -and ($script:LastLoadedBugs -eq '') -and ($script:LastLoadedHumanNotes -eq '- Active steering notes.')

        # Case 3: Disk modified after last load still clears in clear mode.
        $hum34Drifted = $hum34Seed -replace 'HUM34 old objective', 'HUM34 drifted objective' -replace 'Old bug entry', 'Drifted bug' -replace 'Old lead steering note', 'Drifted note'
        [System.IO.File]::WriteAllText($hum34Board, $hum34Drifted, [System.Text.UTF8Encoding]::new($false))
        $script:LastLoadedObjective = "HUM34 old objective"
        $script:LastLoadedAlignment = "- **Agreed**: [AG-1] Old alignment decision"
        $script:LastLoadedBugs = "- Old bug entry"
        $script:LastLoadedHumanNotes = "- Old lead steering note"
        Clear-FormInMemory
        Set-Phase "ready"
        $rbGo.IsChecked = $true
        $hum34DriftSaveOk = (Save-BlackboardContent -customPath $hum34Board -clearScratchpads)
        $hum34DriftAfter = [System.IO.File]::ReadAllText($hum34Board, [System.Text.Encoding]::UTF8)
        $hum34DriftCleared = ($hum34DriftAfter -notmatch 'HUM34 drifted objective') -and ($hum34DriftAfter -notmatch 'Drifted bug') -and ($hum34DriftAfter -notmatch 'Drifted note')

        $hum34AllOk = $hum34BlockedOk -and $hum34StillHasAlign -and $hum34ArchiveOk -and $hum34FormCleared -and
            $hum34SaveOk -and $hum34ObjCleared -and $hum34AlignCleared -and $hum34BugsCleared -and
            $hum34NotesCleared -and $hum34PadsCleared -and $hum34RolesKept -and $hum34BaselinesReset -and
            $hum34DriftSaveOk -and $hum34DriftCleared
        if ($hum34AllOk) {
            Add-Pass "HUM34_CLOSE_RESET_CLEARS_BOARD"
        } else {
            Add-Fail "HUM34_CLOSE_RESET_CLEARS_BOARD blocked=$hum34BlockedOk stillAlign=$hum34StillHasAlign archive=$hum34ArchiveOk form=$hum34FormCleared save=$hum34SaveOk obj=$hum34ObjCleared align=$hum34AlignCleared bugs=$hum34BugsCleared notes=$hum34NotesCleared pads=$hum34PadsCleared bob=$hum34BobRow lead=$hum34LeadRow noX=$hum34NoChecked base=$hum34BaselinesReset driftSave=$hum34DriftSaveOk drift=$hum34DriftCleared"
        }
    } finally {
        $script:BlackboardPath = $origH34Board
        $script:HistoryDir = $origH34HistDir
        $script:LastLoadedObjective = $origH34LastObj
        $script:ObjectiveBaselineSet = $origH34ObjSet
        $script:LastLoadedAlignment = $origH34LastAlign
        $script:AlignmentBaselineSet = $origH34AlignSet
        $script:LastLoadedBugs = $origH34LastBugs
        $script:BugsBaselineSet = $origH34BugsSet
        $script:LastLoadedHumanNotes = $origH34LastNotes
        $script:HumanNotesBaselineSet = $origH34NotesSet
        $txtPrompt.Text = $origH34Prompt
        $txtAlignment.Text = $origH34Align
        $txtBugs.Text = $origH34Bugs
        $txtHumanNotes.Text = $origH34Notes
        $chkSignHuman.IsChecked = $origH34SignH
        $chkSignCursor.IsChecked = $origH34Sign1
        $chkSignGemini.IsChecked = $origH34Sign2
        if ($chkSignHuman2) {
            $chkSignHuman2.Content = $origH34SignH2Content
            $chkSignHuman2.Visibility = $origH34SignH2Vis
            $chkSignHuman2.IsChecked = $origH34SignH2
        }
        $txtStatus.Text = $origH34Status
        Set-Phase $origH34Phase
        if (Test-Path -LiteralPath $hum34Dir) { Remove-Item -LiteralPath $hum34Dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    # --- HUM39: 1-4 AI seat count selector, visibility, safety guard, sign-off gate, non-destructive save ---
    $hum39Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("hum39-" + [System.Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $hum39Dir -Force | Out-Null
    $origH39AiCount = Get-SelectedAiCount
    $origH39Board = $script:BlackboardPath
    $origH39R1 = $cbCursorRole.SelectedIndex
    $origH39R2 = $cbGeminiRole.SelectedIndex
    $origH39R3 = if ($cbSeat3Role) { $cbSeat3Role.SelectedIndex } else { 5 }
    $origH39R4 = if ($cbSeat4Role) { $cbSeat4Role.SelectedIndex } else { 5 }
    $origH39SH = $chkSignHuman.IsChecked
    $origH39S1 = $chkSignCursor.IsChecked
    $origH39S2 = $chkSignGemini.IsChecked
    $origH39S3 = if ($chkSignSeat3) { $chkSignSeat3.IsChecked } else { $false }
    $origH39S4 = if ($chkSignSeat4) { $chkSignSeat4.IsChecked } else { $false }
    $origH39G1 = $chkGateSeat1.IsChecked
    $origH39G2 = $chkGateSeat2.IsChecked
    $origH39G3 = if ($chkGateSeat3) { $chkGateSeat3.IsChecked } else { $true }
    $origH39G4 = if ($chkGateSeat4) { $chkGateSeat4.IsChecked } else { $true }
    $origH39AutoSw = if ($chkAutoSwitchSeat) { $chkAutoSwitchSeat.IsChecked } else { $false }
    $origH39AutoSwEn = if ($chkAutoSwitchSeat) { $chkAutoSwitchSeat.IsEnabled } else { $true }
    $origH39KtIdx = if ($cbKickoffTarget) { $cbKickoffTarget.SelectedIndex } else { 4 }
    $origH39CfgAi = if ($script:ClientConfig -and $script:ClientConfig.PSObject.Properties['aiCount']) { $script:ClientConfig.aiCount } else { 2 }
    $origH39SuppressDirty = $script:SuppressFormDirty
    $origH39ClientsPath = $script:ClientsConfigPath
    $script:SuppressFormDirty = $true
    $script:ClientsConfigPath = Join-Path $hum39Dir "isolated-clients.json"
    try {
        # (1) Default missing aiCount = 2
        $legacyCfgPath = Join-Path $hum39Dir "legacy-clients.json"
        [System.IO.File]::WriteAllText($legacyCfgPath, '{"seat1":"AI 1","seat2":"AI 2","profiles":{"AI 1":{"process":""},"AI 2":{"process":""}}}', [System.Text.Encoding]::UTF8)
        $origH39Clients = $script:ClientsConfigPath
        $script:ClientsConfigPath = $legacyCfgPath
        try {
            $loadedLegacy = Get-ClientConfiguration
            $defOk = ([int]$loadedLegacy.aiCount -eq 2) -and ($loadedLegacy.profiles.PSObject.Properties['AI 3'] -ne $null) -and ($loadedLegacy.profiles.PSObject.Properties['AI 4'] -ne $null)
        } finally {
            $script:ClientsConfigPath = $origH39Clients
        }

        # (2) Visibility & AutoSwitch for counts 1, 2, 3, 4
        $vis = [System.Windows.Visibility]::Visible
        $col = [System.Windows.Visibility]::Collapsed
        Set-SelectedAiCount -Count 1
        $v1Ok = ($panelSeat2Role.Visibility -eq $col) -and ($panelSeat3Role.Visibility -eq $col) -and ($panelSeat4Role.Visibility -eq $col) -and (-not $chkAutoSwitchSeat.IsEnabled) -and ($cbiKickoffBoth.Visibility -eq $col)
        Set-SelectedAiCount -Count 2
        $v2Ok = ($panelSeat2Role.Visibility -eq $vis) -and ($panelSeat3Role.Visibility -eq $col) -and ($panelSeat4Role.Visibility -eq $col) -and ($cbiKickoffBoth.Content -eq "Both")
        Set-SelectedAiCount -Count 3
        $v3Ok = ($panelSeat2Role.Visibility -eq $vis) -and ($panelSeat3Role.Visibility -eq $vis) -and ($panelSeat4Role.Visibility -eq $col) -and ($cbiKickoffBoth.Content -eq "All (3)")
        Set-SelectedAiCount -Count 4
        $v4Ok = ($panelSeat2Role.Visibility -eq $vis) -and ($panelSeat3Role.Visibility -eq $vis) -and ($panelSeat4Role.Visibility -eq $vis) -and ($cbiKickoffBoth.Content -eq "All (4)")

        # (3) Single-implement guard across all 4 active seats
        Set-ComboToRole $cbCursorRole "implement"
        Set-ComboToRole $cbGeminiRole "review"
        Set-ComboToRole $cbSeat3Role "advise"
        Set-ComboToRole $cbSeat4Role "implement"
        $dualBlockedAt4 = (Test-DualImplementBlocked)
        Set-SelectedAiCount -Count 2
        $notBlockedAt2 = -not (Test-DualImplementBlocked)
        Set-SelectedAiCount -Count 4
        Set-ComboToRole $cbSeat4Role "idle"
        $singleOkAt4 = -not (Test-DualImplementBlocked)

        # (4) Sign-off gate requires all active gated seats
        $chkGateSeat1.IsChecked = $true; $chkGateSeat2.IsChecked = $true
        $chkGateSeat3.IsChecked = $true; $chkGateSeat4.IsChecked = $true
        $chkSignHuman.IsChecked = $true; $chkSignCursor.IsChecked = $true; $chkSignGemini.IsChecked = $true
        $chkSignSeat3.IsChecked = $true; $chkSignSeat4.IsChecked = $false
        $gateBlocksSeat4 = -not (Test-RequiredSignoffsMet -Mode "L3")
        Set-SelectedAiCount -Count 3
        $gatePassesAt3 = (Test-RequiredSignoffsMet -Mode "L3")
        Set-SelectedAiCount -Count 4
        $chkSignSeat4.IsChecked = $true
        $gatePassesAt4 = (Test-RequiredSignoffsMet -Mode "L3")

        # (5) Save emits 4 seats, lowering to 2 preserves seat 3/4 scratchpad text non-destructively
        $h39Board = Join-Path $hum39Dir "blackboard.md"
        $script:BlackboardPath = $h39Board
        Save-BlackboardContent -customPath $h39Board -clearScratchpads | Out-Null
        $raw4 = [System.IO.File]::ReadAllText($h39Board, [System.Text.Encoding]::UTF8)
        $s3Name = Get-SeatClientBySlot -Slot 3
        $s4Name = Get-SeatClientBySlot -Slot 4
        $emit4Ok = ($raw4 -match [regex]::Escape("| **$s3Name** |")) -and ($raw4 -match [regex]::Escape("| **$s4Name** |")) -and ($raw4 -match [regex]::Escape("### $s3Name Scratchpad")) -and ($raw4 -match [regex]::Escape("### $s4Name Scratchpad"))
        $raw4WithNote = $raw4 -replace [regex]::Escape("- ($s3Name updates here)"), "- KEEP-SEAT3-NOTE"
        [System.IO.File]::WriteAllText($h39Board, $raw4WithNote, [System.Text.Encoding]::UTF8)
        Set-SelectedAiCount -Count 2
        Save-BlackboardContent -customPath $h39Board | Out-Null
        $raw2 = [System.IO.File]::ReadAllText($h39Board, [System.Text.Encoding]::UTF8)
        $loweredOk = ($raw2 -notmatch [regex]::Escape("| **$s3Name** |")) -and ($raw2 -match "KEEP-SEAT3-NOTE")

        # (6) Test-CodexNewChatTargeted supports seats 3/4 & All + Sync-CodexNewChatState
        $codex4Ok = (Test-CodexNewChatTargeted -Seat1 "AI 1" -Seat2 "AI 2" -Seat3 "Codex" -Seat4 "AI 4" -AiCount 4 -Target "Seat3") -and
                    (Test-CodexNewChatTargeted -Seat1 "AI 1" -Seat2 "AI 2" -Seat3 "Codex" -Seat4 "AI 4" -AiCount 4 -Target "All") -and
                    (-not (Test-CodexNewChatTargeted -Seat1 "AI 1" -Seat2 "AI 2" -Seat3 "Codex" -Seat4 "AI 4" -AiCount 2 -Target "Seat3"))
        $origNcEn = $chkNewChatKickoff.IsEnabled
        $origNcChk = $chkNewChatKickoff.IsChecked
        $origLastCx = $script:LastCodexTargeted
        $origActId = $script:ActiveClientIdentity
        try {
            $script:ActiveClientIdentity = [PSCustomObject]@{ State = 'lead'; Id = 'human-1'; Name = 'Lead'; Color = '#F9E2AF'; ActorKind = 'human' }
            Sync-CodexNewChatState -seat1 "AI 1" -seat2 "AI 2" -seat3 "Codex" -seat4 "AI 4" -aiCount 4 -target "Seat3"
            $syncCxDisables = (-not $chkNewChatKickoff.IsEnabled) -and $script:LastCodexTargeted
            Sync-CodexNewChatState -seat1 "AI 1" -seat2 "AI 2" -seat3 "Codex" -seat4 "AI 4" -aiCount 4 -target "Seat1"
            $syncCxEnables = ($chkNewChatKickoff.IsEnabled) -and (-not $script:LastCodexTargeted)
            $codexSyncOk = $syncCxDisables -and $syncCxEnables
        } finally {
            $script:ActiveClientIdentity = $origActId
            $chkNewChatKickoff.IsEnabled = $origNcEn
            $chkNewChatKickoff.IsChecked = $origNcChk
            $script:LastCodexTargeted = $origLastCx
        }

        # (7) Clear-SignoffBoxesForPhaseChange clears seats 3/4 at aiCount=4
        Set-SelectedAiCount -Count 4
        $chkSignHuman.IsChecked = $true; $chkSignCursor.IsChecked = $true; $chkSignGemini.IsChecked = $true
        $chkSignSeat3.IsChecked = $true; $chkSignSeat4.IsChecked = $true
        Clear-SignoffBoxesForPhaseChange
        $clearAll4Ok = (-not $chkSignHuman.IsChecked) -and (-not $chkSignCursor.IsChecked) -and (-not $chkSignGemini.IsChecked) -and (-not $chkSignSeat3.IsChecked) -and (-not $chkSignSeat4.IsChecked)

        # (8) Two-board per-board aiCount + seat3/seat4 round-trip via Populate-SeatClientDropdowns
        $boardA = Join-Path $hum39Dir "boardA.md"
        $boardB = Join-Path $hum39Dir "boardB.md"
        [System.IO.File]::WriteAllText($boardA, "# Dual-Session Agent Blackboard`r`n", [System.Text.Encoding]::UTF8)
        [System.IO.File]::WriteAllText($boardB, "# Dual-Session Agent Blackboard`r`n", [System.Text.Encoding]::UTF8)
        $resA = Get-ResolvedFilesystemPath $boardA
        if (-not $resA) { $resA = [System.IO.Path]::GetFullPath($boardA) }
        $resB = Get-ResolvedFilesystemPath $boardB
        if (-not $resB) { $resB = [System.IO.Path]::GetFullPath($boardB) }
        $bsMap = [PSCustomObject]@{}
        $bsMap | Add-Member -NotePropertyName $resA -NotePropertyValue ([PSCustomObject]@{ seat1 = "AI 1"; seat2 = "AI 2"; seat3 = "Codex"; seat4 = "Hermes"; aiCount = 4 }) -Force
        $bsMap | Add-Member -NotePropertyName $resB -NotePropertyValue ([PSCustomObject]@{ seat1 = "AI 1"; seat2 = "AI 2"; aiCount = 2 }) -Force
        $twoProfiles = [PSCustomObject]@{
            "AI 1"   = [PSCustomObject]@{ process = "" }
            "AI 2"   = [PSCustomObject]@{ process = "" }
            "AI 3"   = [PSCustomObject]@{ process = "" }
            "AI 4"   = [PSCustomObject]@{ process = "" }
            "Codex"  = [PSCustomObject]@{ process = "ChatGPT" }
            "Hermes" = [PSCustomObject]@{ process = "Hermes Agent" }
        }
        $twoCfg = [PSCustomObject]@{
            seat1 = "AI 1"; seat2 = "AI 2"; seat3 = "AI 3"; seat4 = "AI 4"; aiCount = 2
            boardPath = $boardB; recentBoards = @(); workspaces = @()
            boardSeats = $bsMap
            profiles = $twoProfiles
        }
        [System.IO.File]::WriteAllText($script:ClientsConfigPath, ($twoCfg | ConvertTo-Json -Depth 10), [System.Text.Encoding]::UTF8)
        $script:BlackboardPath = $boardA
        Populate-SeatClientDropdowns -forceFromBoard
        $gotACnt = Get-SelectedAiCount; $gotAS3 = Get-SeatClientBySlot -Slot 3; $gotAS4 = Get-SeatClientBySlot -Slot 4
        $rtAOk = ($gotACnt -eq 4) -and ($gotAS3 -eq "Codex") -and ($gotAS4 -eq "Hermes")
        $script:BlackboardPath = $boardB
        Populate-SeatClientDropdowns -forceFromBoard
        $gotBCnt = Get-SelectedAiCount
        $rtBOk = ($gotBCnt -eq 2)
        $perBoardOk = $rtAOk -and $rtBOk

        # (9) Legacy 2-AI board with NO per-board aiCount must NOT inherit global top-level aiCount=4
        $boardLeg = Join-Path $hum39Dir "boardLegacy.md"
        $legText = @(
            "# Dual-Session Agent Blackboard",
            "",
            "## Agent Roles & Safety",
            "",
            "| Participant | Active Role | Status | Sign-off (Complete) |",
            "|-------------|-------------|--------|---------------------|",
            "| **Human (Lead)** | ``lead`` | Active | [ ] |",
            "| **AI 1** | ``advise`` | Active | [ ] |",
            "| **AI 2** | ``advise`` | Active | [ ] |"
        ) -join "`r`n"
        [System.IO.File]::WriteAllText($boardLeg, $legText, [System.Text.Encoding]::UTF8)
        $resLeg = Get-ResolvedFilesystemPath $boardLeg
        if (-not $resLeg) { $resLeg = [System.IO.Path]::GetFullPath($boardLeg) }
        $bsMapLeg = [PSCustomObject]@{}
        $bsMapLeg | Add-Member -NotePropertyName $resLeg -NotePropertyValue ([PSCustomObject]@{ seat1 = "AI 1"; seat2 = "AI 2" }) -Force
        $legCfg = [PSCustomObject]@{
            seat1 = "AI 1"; seat2 = "AI 2"; seat3 = "AI 3"; seat4 = "AI 4"; aiCount = 4
            boardPath = $boardLeg; recentBoards = @(); workspaces = @()
            boardSeats = $bsMapLeg
            profiles = $twoProfiles
        }
        [System.IO.File]::WriteAllText($script:ClientsConfigPath, ($legCfg | ConvertTo-Json -Depth 10), [System.Text.Encoding]::UTF8)
        $script:BlackboardPath = $boardLeg
        Populate-SeatClientDropdowns -forceFromBoard
        $legacyNoLeakOk = ((Get-SelectedAiCount) -eq 2)

        # (10) Changing cbAiCount persists aiCount to disk without closing the window
        $persistCfgPath = Join-Path $hum39Dir "persist-clients.json"
        [System.IO.File]::WriteAllText($persistCfgPath, ($legCfg | ConvertTo-Json -Depth 10), [System.Text.Encoding]::UTF8)
        $script:ClientsConfigPath = $persistCfgPath
        $script:ClientConfig = Get-ClientConfiguration
        $prevDirtyP = $script:SuppressFormDirty
        $prevSeatP = $script:SuppressSeatSave
        $script:SuppressFormDirty = $false
        $script:SuppressSeatSave = $false
        try {
            $cbAiCount.SelectedIndex = 2 # "3"
            $reloadedP = Get-Content $persistCfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $persistOnChangeOk = ([int]$reloadedP.aiCount -eq 3)
        } finally {
            $script:SuppressFormDirty = $prevDirtyP
            $script:SuppressSeatSave = $prevSeatP
        }

        if ($defOk -and $v1Ok -and $v2Ok -and $v3Ok -and $v4Ok -and $dualBlockedAt4 -and $notBlockedAt2 -and $singleOkAt4 -and $gateBlocksSeat4 -and $gatePassesAt3 -and $gatePassesAt4 -and $emit4Ok -and $loweredOk -and $codex4Ok -and $codexSyncOk -and $clearAll4Ok -and $perBoardOk -and $legacyNoLeakOk -and $persistOnChangeOk) {
            Add-Pass "HUM39_AI_COUNT_SEATS"
        } else {
            $dbgKeys = if ($script:ClientConfig -and $script:ClientConfig.boardSeats) { (@($script:ClientConfig.boardSeats.PSObject.Properties | ForEach-Object { $_.Name }) -join ';') } else { 'NULL' }
            $dbgCfgAi = if ($script:ClientConfig) { [string]$script:ClientConfig.aiCount } else { 'NULL' }
            $dbgA = if ($script:ClientConfig -and $script:ClientConfig.boardSeats -and $script:ClientConfig.boardSeats.$resA) { "OK($($script:ClientConfig.boardSeats.$resA.aiCount))" } else { 'MISS' }
            Add-Fail "HUM39_AI_COUNT_SEATS def=$defOk v=$v1Ok/$v2Ok/$v3Ok/$v4Ok guard=$dualBlockedAt4/$notBlockedAt2/$singleOkAt4 gate=$gateBlocksSeat4/$gatePassesAt3/$gatePassesAt4 emit4=$emit4Ok lowered=$loweredOk codex4=$codex4Ok codexSync=$codexSyncOk clear4=$clearAll4Ok perBoard=$perBoardOk(A=$gotACnt/$gotAS3/$gotAS4 B=$gotBCnt cfgAi=$dbgCfgAi resA=$resA aRec=$dbgA keys=$dbgKeys) legacyNoLeak=$legacyNoLeakOk persistOnChange=$persistOnChangeOk"
        }
    } finally {
        $script:BlackboardPath = $origH39Board
        Set-SelectedAiCount -Count $origH39AiCount
        if ($script:ClientConfig) { $script:ClientConfig | Add-Member -NotePropertyName "aiCount" -NotePropertyValue $origH39CfgAi -Force }
        $cbCursorRole.SelectedIndex = $origH39R1
        $cbGeminiRole.SelectedIndex = $origH39R2
        if ($cbSeat3Role) { $cbSeat3Role.SelectedIndex = $origH39R3 }
        if ($cbSeat4Role) { $cbSeat4Role.SelectedIndex = $origH39R4 }
        $chkSignHuman.IsChecked = $origH39SH
        $chkSignCursor.IsChecked = $origH39S1
        $chkSignGemini.IsChecked = $origH39S2
        if ($chkSignSeat3) { $chkSignSeat3.IsChecked = $origH39S3 }
        if ($chkSignSeat4) { $chkSignSeat4.IsChecked = $origH39S4 }
        $chkGateSeat1.IsChecked = $origH39G1
        $chkGateSeat2.IsChecked = $origH39G2
        if ($chkGateSeat3) { $chkGateSeat3.IsChecked = $origH39G3 }
        if ($chkGateSeat4) { $chkGateSeat4.IsChecked = $origH39G4 }
        if ($chkAutoSwitchSeat) { $chkAutoSwitchSeat.IsChecked = $origH39AutoSw; $chkAutoSwitchSeat.IsEnabled = $origH39AutoSwEn }
        if ($cbKickoffTarget) { $cbKickoffTarget.SelectedIndex = $origH39KtIdx }
        $script:ClientsConfigPath = $origH39ClientsPath
        $script:SuppressFormDirty = $origH39SuppressDirty
        if (Test-Path -LiteralPath $hum39Dir) { Remove-Item -LiteralPath $hum39Dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

if ($fails.Count -eq 0) { Add-Pass "ALL"; return 0 }
    Add-Fail ("count " + $fails.Count)
    return 1
}

# --- AG-5: pop-out text surfaces -------------------------------------------------------------
# A pop-out hosts the SAME control instance: it is moved into a resizable window and returned to
# its original grid cell when that window closes. Nothing is copied, so there is still a single
# source of truth and every getter that reads these controls keeps working while it is open.
$script:PopoutWindows = @{}
function Open-ControlPopout {
    param($Control, [string]$Title)
    if (-not $Control) { return }
    $key = if ($Control.Name) { [string]$Control.Name } else { [guid]::NewGuid().ToString("N") }
    if ($script:PopoutWindows.ContainsKey($key)) {
        $open = $script:PopoutWindows[$key]
        if ($open -and $open.IsVisible) { $open.Activate(); return }
    }
    $parent = $Control.Parent
    if (-not $parent) { return }
    $origMargin = $Control.Margin
    if ($parent -is [System.Windows.Controls.Panel]) { [void]$parent.Children.Remove($Control) }
    elseif ($parent -is [System.Windows.Controls.Decorator]) { $parent.Child = $null }

    $pop = New-Object System.Windows.Window
    $pop.Title = "AI Collab Controller - $Title"
    $pop.Width = 820
    $pop.Height = 500
    $pop.MinWidth = 360
    $pop.MinHeight = 220
    $pop.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterScreen
    $pop.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#181825")

    $dock = New-Object System.Windows.Controls.DockPanel
    $btnReturn = New-Object System.Windows.Controls.Button
    $btnReturn.Content = "Return to controller"
    $btnReturn.Padding = New-Object System.Windows.Thickness(10,4,10,4)
    $btnReturn.Margin = New-Object System.Windows.Thickness(8,8,8,4)
    $btnReturn.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Left
    [System.Windows.Controls.DockPanel]::SetDock($btnReturn, [System.Windows.Controls.Dock]::Top)
    $btnReturn.add_Click({ $pop.Close() }.GetNewClosure())
    [void]$dock.Children.Add($btnReturn)

    $Control.Margin = New-Object System.Windows.Thickness(8,0,8,8)
    [void]$dock.Children.Add($Control)
    $pop.Content = $dock

    $pop.add_Closing({
        try {
            [void]$dock.Children.Remove($Control)
            $Control.Margin = $origMargin
            if ($parent -is [System.Windows.Controls.Panel]) { [void]$parent.Children.Add($Control) }
            elseif ($parent -is [System.Windows.Controls.Decorator]) { $parent.Child = $Control }
        } catch {}
        [void]$script:PopoutWindows.Remove($key)
    }.GetNewClosure())

    $script:PopoutWindows[$key] = $pop
    $pop.Show()
}

function Add-PopoutMenu {
    param($Control, [string]$Title)
    if (-not $Control) { return }
    $menu = New-Object System.Windows.Controls.ContextMenu
    foreach ($entry in @(
            @{ Header = "Cut";        Command = [System.Windows.Input.ApplicationCommands]::Cut },
            @{ Header = "Copy";       Command = [System.Windows.Input.ApplicationCommands]::Copy },
            @{ Header = "Paste";      Command = [System.Windows.Input.ApplicationCommands]::Paste },
            @{ Header = "Select All"; Command = [System.Windows.Input.ApplicationCommands]::SelectAll })) {
        $mi = New-Object System.Windows.Controls.MenuItem
        $mi.Header = $entry.Header
        $mi.Command = $entry.Command
        [void]$menu.Items.Add($mi)
    }
    [void]$menu.Items.Add((New-Object System.Windows.Controls.Separator))
    $popItem = New-Object System.Windows.Controls.MenuItem
    $popItem.Header = "Open in resizable window"
    $target = $Control
    $label = $Title
    $popItem.add_Click({ Open-ControlPopout -Control $target -Title $label }.GetNewClosure())
    [void]$menu.Items.Add($popItem)
    $Control.ContextMenu = $menu
}

# The standard edit items are re-added because assigning a ContextMenu replaces the built-in one.
try {
    Add-PopoutMenu -Control $txtPrompt     -Title "Objective & Prompt"
    Add-PopoutMenu -Control $txtAlignment  -Title "Alignment & Decisions"
    Add-PopoutMenu -Control $txtBugs       -Title "Bugs / disagreement"
    Add-PopoutMenu -Control $txtHumanNotes -Title "Human Steering Notes"
    Add-PopoutMenu -Control ($window.FindName("rtbCursorLast")) -Title "Seat 1 last response"
    Add-PopoutMenu -Control ($window.FindName("rtbGeminiLast")) -Title "Seat 2 last response"
} catch {
    Write-Warning "Pop-out menu registration failed: $_"
}

if ($HeadlessTest) {
    $window.WindowState = [System.Windows.WindowState]::Minimized
    $window.ShowInTaskbar = $false
    $window.Visibility = [System.Windows.Visibility]::Hidden
    $window.Show()
    $cfgGuardPath = $script:LiveClientsConfigPath
    $cfgHashBefore = $script:HeadlessConfigHashBefore
    $headlessResult = @(Invoke-HeadlessUiTest)
    $script:HeadlessExitCode = 1
    if ($headlessResult.Count -gt 0) {
        $last = $headlessResult[$headlessResult.Count - 1]
        if ($last -eq 0 -or $last -eq 1) { $script:HeadlessExitCode = [int]$last }
    }
    # The window's Closing handler saves the client config. The in-memory config was built
    # against the redirected temp path, so suppress that save and never let it reach the live file.
    $script:SuppressConfigSave = $true
    $window.Close()
    $script:SuppressConfigSave = $false
    $liveLog = Join-Path $env:TEMP "blackboard-ui-test-last.txt"
    if ($cfgGuardPath -and (Test-Path -LiteralPath $cfgGuardPath)) {
        $cfgHashAfter = (Get-FileHash -LiteralPath $cfgGuardPath -Algorithm SHA256).Hash
        if ($cfgHashBefore -ne $cfgHashAfter) {
            Add-Content -LiteralPath $liveLog -Value "FAIL LIVE_CONFIG_MUTATED: Live clients.json was modified during headless test execution!"
            Write-Output "FAIL LIVE_CONFIG_MUTATED"
            $script:HeadlessExitCode = 1
        } else {
            Add-Content -LiteralPath $liveLog -Value "PASS LIVE_CONFIG_INTEGRITY_VERIFIED"
            Write-Output "PASS LIVE_CONFIG_INTEGRITY_VERIFIED"
        }
    }
    $projGuard = $script:LiveProjectsRegistryPath
    $projBefore = $script:HeadlessProjectsHashBefore
    if ($projGuard -and (Test-Path -LiteralPath $projGuard)) {
        $projAfter = (Get-FileHash -LiteralPath $projGuard -Algorithm SHA256).Hash
        if ($projBefore -ne $projAfter) {
            Add-Content -LiteralPath $liveLog -Value "FAIL LIVE_PROJECTS_MUTATED"
            Write-Output "FAIL LIVE_PROJECTS_MUTATED"
            $script:HeadlessExitCode = 1
        } else {
            Add-Content -LiteralPath $liveLog -Value "PASS LIVE_PROJECTS_INTEGRITY_VERIFIED"
            Write-Output "PASS LIVE_PROJECTS_INTEGRITY_VERIFIED"
        }
    }
    exit $script:HeadlessExitCode
}

$window.ShowDialog() | Out-Null

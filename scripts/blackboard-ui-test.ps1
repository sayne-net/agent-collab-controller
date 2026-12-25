#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Automated Headless Test Runner for AI Collab Controller.
.DESCRIPTION
    Executes blackboard-ui.ps1 with -HeadlessTest asserting DeepSeek profile,
    implement->review default roles, gate persistence, Implementation Scope,
    Auto Step levels, Kickoff Auto-Switch, and dual-implement refusal with
    full test isolation on temporary blackboard instances.
#>
[CmdletBinding()]
param(
    [Alias("summary-only")]
    [switch]$SummaryOnly
)

$scriptPath = Join-Path $PSScriptRoot "blackboard-ui.ps1"
if (-not (Test-Path $scriptPath)) {
    Write-Error "Controller script not found at $scriptPath"
    exit 1
}

function Get-ProcessTreeInfo {
    param([int]$RootId)
    $all = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    $byId = @{}
    foreach ($p in $all) { $byId[[int]$p.ProcessId] = $p }
    $ids = [System.Collections.Generic.HashSet[int]]::new()
    $meta = @{}
    [void]$ids.Add($RootId)
    $changed = $true
    while ($changed) {
        $changed = $false
        foreach ($p in $all) {
            $procId = [int]$p.ProcessId
            $parent = [int]$p.ParentProcessId
            if ($ids.Contains($parent) -and -not $ids.Contains($procId)) {
                [void]$ids.Add($procId)
                $meta[$procId] = [PSCustomObject]@{
                    Id          = $procId
                    Name        = [string]$p.Name
                    CommandLine = [string]$p.CommandLine
                    Creation    = $p.CreationDate
                }
                $changed = $true
            }
        }
    }
    return $meta
}

function Get-SurvivingTrackedChildren {
    param([hashtable]$SeenMeta, [int]$RootId)
    $alive = @()
    foreach ($id in @($SeenMeta.Keys)) {
        if ($id -eq $RootId) { continue }
        $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
        if (-not $proc) { continue }
        $m = $SeenMeta[$id]
        # Guard against PID reuse: verify process name still matches (and creation time when available).
        try {
            $cur = Get-CimInstance Win32_Process -Filter "ProcessId = $id" -ErrorAction SilentlyContinue
            if (-not $cur) { continue }
            if ($m.Name -and [string]$cur.Name -ne $m.Name) { continue }
            if ($m.Creation -and $cur.CreationDate -and $cur.CreationDate -ne $m.Creation) { continue }
        } catch {}
        $alive += $m
    }
    return @($alive)
}

$proc = Start-Process -FilePath "pwsh" -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$scriptPath`"", "-HeadlessTest" -PassThru -NoNewWindow
$seenMeta = @{}
$deadline = [DateTime]::UtcNow.AddSeconds(120)
while (-not $proc.HasExited -and [DateTime]::UtcNow -lt $deadline) {
    $tree = Get-ProcessTreeInfo -RootId $proc.Id
    foreach ($k in $tree.Keys) {
        if (-not $seenMeta.ContainsKey($k)) { $seenMeta[$k] = $tree[$k] }
    }
    Start-Sleep -Milliseconds 200
}
if (-not $proc.HasExited) {
    & taskkill.exe /PID $proc.Id /T /F | Out-Null
    Write-Error "FAIL: headless run exceeded 120s and was killed."
    exit 1
}
# Give closing descendants up to 2000ms to finish OS teardown before declaring a straggler.
$reapDeadline = [DateTime]::UtcNow.AddMilliseconds(2000)
$left = @()
do {
    $left = @(Get-SurvivingTrackedChildren -SeenMeta $seenMeta -RootId $proc.Id)
    if ($left.Count -eq 0) { break }
    Start-Sleep -Milliseconds 200
} while ([DateTime]::UtcNow -lt $reapDeadline)
if ($left.Count -gt 0) {
    $desc = ($left | ForEach-Object { "$($_.Id):$($_.Name) [$($_.CommandLine)]" }) -join "; "
    foreach ($item in $left) { & taskkill.exe /PID $item.Id /T /F | Out-Null }
    $still = @(Get-SurvivingTrackedChildren -SeenMeta $seenMeta -RootId $proc.Id)
    if ($still.Count -gt 0) {
        $stillDesc = ($still | ForEach-Object { "$($_.Id):$($_.Name)" }) -join ", "
        Write-Error "FAIL: headless child still running: $stillDesc"
        exit 1
    }
    Write-Error "FAIL: headless child outlived the test (2s grace) and was killed: $desc"
    exit 1
}
$log = Join-Path $env:TEMP "blackboard-ui-test-last.txt"
$logFail = $false
$logPassAll = $false
if (Test-Path $log) {
    $logFail = [bool](Select-String -Path $log -Pattern "^FAIL " -Quiet)
    $logPassAll = [bool](Select-String -Path $log -Pattern "^PASS ALL" -Quiet)
}
if ($logPassAll -and -not $logFail) {
    Write-Host "PASS: All blackboard UI headless checks passed." -ForegroundColor Green
    exit 0
}
$code = if ($proc.ExitCode -and $proc.ExitCode -ne 0) { $proc.ExitCode } else { 1 }
if (Test-Path $log) {
    Get-Content $log | Where-Object { $_ -match '^FAIL ' } | ForEach-Object { Write-Host $_ -ForegroundColor Red }
}
Write-Error "FAIL: Blackboard UI headless checks failed with exit code $code."
exit $code

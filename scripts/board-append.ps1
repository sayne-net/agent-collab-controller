#!/usr/bin/env pwsh
<#
.SYNOPSIS
    EOL-preserving, pad-scoped blackboard scratchpad appender (HUM8).
.DESCRIPTION
    Appends text under a specific seat's scratchpad heading in .ai/blackboard.md
    using that section's own line endings, preserving trailing blank-line
    separators, and leaving every byte outside the target seat's section
    (and optionally that seat's Sign-off cell) untouched.
    -Verify performs a non-tautological post-write byte check against the
    original file bytes.
#>
[CmdletBinding()]
param(
    [string]$Board = "",
    [Parameter(Mandatory = $true)]
    [string]$Seat,
    [string]$Text = "",
    [string]$TextFile = "",
    [switch]$SignOff,
    [switch]$Verify
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not $Board) {
    $Board = Join-Path (Split-Path -Parent $PSScriptRoot) ".ai\blackboard.md"
}
if (-not (Test-Path -LiteralPath $Board)) {
    Write-Error "Board file not found: $Board"
    exit 1
}

if ($TextFile) {
    if (-not (Test-Path -LiteralPath $TextFile)) {
        Write-Error "TextFile not found: $TextFile"
        exit 1
    }
    $Text = [System.IO.File]::ReadAllText($TextFile, [System.Text.Encoding]::UTF8)
}

if (-not $Text -and -not $SignOff) {
    Write-Error "Provide -Text, -TextFile, or -SignOff."
    exit 1
}

function Get-DominantEol([string]$TextSlice, [string]$Fallback = "`r`n") {
    $crlf = ([regex]::Matches($TextSlice, "`r`n")).Count
    $lf = ([regex]::Matches($TextSlice, "(?<!`r)`n")).Count
    if ($crlf -eq 0 -and $lf -eq 0) { return $Fallback }
    if ($crlf -ge $lf) { return "`r`n" }
    return "`n"
}

function Find-ScratchpadSectionSpan {
    param([string]$Raw, [string]$SeatName)
    $escaped = [regex]::Escape($SeatName.Trim())
    $targetRx = "^###\s+$escaped\s+Scratchpad(?:\b.*)?$"
    $anyHeadingRx = "^###\s+\S"
    $fenceRx = "^\s*(?:```|~~~)"

    $lines = [regex]::Split($Raw, "(?<=\r?\n)")
    $offset = 0
    $inFence = $false
    $sectionStart = -1
    $sectionEnd = $Raw.Length

    foreach ($chunk in $lines) {
        if ($chunk.Length -eq 0) { continue }
        $lineBody = $chunk -replace "\r?\n$", ""
        if ($lineBody -match $fenceRx) {
            $inFence = -not $inFence
        } elseif (-not $inFence) {
            if ($sectionStart -lt 0) {
                if ($lineBody -match $targetRx) {
                    $sectionStart = $offset
                }
            } else {
                if ($lineBody -match $anyHeadingRx) {
                    $sectionEnd = $offset
                    break
                }
            }
        }
        $offset += $chunk.Length
    }

    if ($sectionStart -lt 0) {
        throw "Scratchpad heading not found for seat '$SeatName'."
    }
    return [pscustomobject]@{ Start = $sectionStart; End = $sectionEnd }
}

$boardDir = Split-Path -Parent $Board
$leasePath = Join-Path $boardDir "lease.json"
$leaseAcquired = $false
$holder = "board-append|$PID"
$deadline = [DateTime]::UtcNow.AddSeconds(10)

try {
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $fs = [System.IO.File]::Open($leasePath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try {
                $leaseObj = @{
                    holder      = $holder
                    acquiredUtc = [DateTime]::UtcNow.ToString("o")
                    ttlSeconds  = 30
                } | ConvertTo-Json -Compress
                $leaseBytes = [System.Text.Encoding]::UTF8.GetBytes($leaseObj)
                $fs.Write($leaseBytes, 0, $leaseBytes.Length)
                $leaseAcquired = $true
            } finally {
                $fs.Dispose()
            }
            break
        } catch [System.IO.IOException] {
            try {
                if (Test-Path -LiteralPath $leasePath) {
                    $ttl = 30
                    $acq = $null
                    try {
                        $existing = Get-Content -LiteralPath $leasePath -Raw | ConvertFrom-Json
                        if ($existing.ttlSeconds) { $ttl = [int]$existing.ttlSeconds }
                        if ($existing.acquiredUtc) { $acq = [DateTime]::Parse($existing.acquiredUtc).ToUniversalTime() }
                    } catch {}
                    if ($null -eq $acq) {
                        $acq = (Get-Item -LiteralPath $leasePath).LastWriteTimeUtc
                    }
                    # 30s clock-skew tolerance matching Test-BoardLeaseStale
                    if (([DateTime]::UtcNow - $acq).TotalSeconds -gt ($ttl + 30)) {
                        Remove-Item -LiteralPath $leasePath -Force -ErrorAction SilentlyContinue
                        continue
                    }
                }
            } catch {}
            Start-Sleep -Milliseconds 100
        }
    }
    if (-not $leaseAcquired) {
        $diag = ""
        try {
            if (Test-Path -LiteralPath $leasePath) {
                $rawLease = (Get-Content -LiteralPath $leasePath -Raw -ErrorAction SilentlyContinue)
                $lTtl = 30; $lAcq = $null
                try {
                    $lo = $rawLease | ConvertFrom-Json
                    if ($lo.ttlSeconds) { $lTtl = [int]$lo.ttlSeconds }
                    if ($lo.acquiredUtc) { $lAcq = [DateTime]::Parse($lo.acquiredUtc).ToUniversalTime() }
                } catch {}
                if ($null -eq $lAcq) { $lAcq = (Get-Item -LiteralPath $leasePath).LastWriteTimeUtc }
                $lState = if (([DateTime]::UtcNow - $lAcq).TotalSeconds -gt ($lTtl + 30)) { "stale" } else { "live" }
                $delErr = ""
                try { Remove-Item -LiteralPath $leasePath -Force -ErrorAction Stop } catch { $delErr = $_.Exception.Message }
                $diag = " existing=$lState raw=[$rawLease] delErr=[$delErr]"
            }
        } catch {}
        throw "Could not acquire board lease at $leasePath within 10s.$diag"
    }

    $origBytes = [System.IO.File]::ReadAllBytes($Board)
    $hasBom = ($origBytes.Length -ge 3 -and $origBytes[0] -eq 0xEF -and $origBytes[1] -eq 0xBB -and $origBytes[2] -eq 0xBF)
    $utf8 = New-Object System.Text.UTF8Encoding($hasBom)
    $raw = if ($hasBom) {
        [System.Text.Encoding]::UTF8.GetString($origBytes, 3, $origBytes.Length - 3)
    } else {
        [System.Text.Encoding]::UTF8.GetString($origBytes)
    }

    $span = Find-ScratchpadSectionSpan -Raw $raw -SeatName $Seat
    $origPrefix = $raw.Substring(0, $span.Start)
    $origSection = $raw.Substring($span.Start, $span.End - $span.Start)
    $origSuffix = $raw.Substring($span.End)

    # Detect EOL from the target section's own lines first, falling back to file-wide EOL only if section has none.
    $fileEol = Get-DominantEol -TextSlice $raw -Fallback "`r`n"
    $sectionEol = Get-DominantEol -TextSlice $origSection -Fallback $fileEol

    $newSection = $origSection
    if ($Text) {
        $normText = ($Text -replace "\r?\n", $sectionEol).TrimEnd("`r", "`n")
        $mTrail = [regex]::Match($origSection, '(?s)^(.*?)((?:\r?\n)*)$')
        $contentPart = $mTrail.Groups[1].Value
        $trailingPart = $mTrail.Groups[2].Value
        if ($trailingPart.Length -eq 0 -and $origSuffix.Length -gt 0) {
            $trailingPart = $sectionEol
        }
        $sep = if ($contentPart.Length -gt 0) { $sectionEol } else { "" }
        $newSection = $contentPart + $sep + $normText + $trailingPart
    }

    $newPrefix = $origPrefix
    $newSuffix = $origSuffix
    $signOffOffsetInPrefix = -1
    if ($SignOff) {
        $seatEsc = [regex]::Escape($Seat.Trim())
        $rowRx = "(?m)^(\|\s*\*\*$seatEsc\*\*\s*\|[^|\r\n]*\|[^|\r\n]*\|\s*)\[ \](\s*\|)"
        $mPre = [regex]::Match($origPrefix, $rowRx)
        if ($mPre.Success) {
            $boxStart = $mPre.Index + $mPre.Groups[1].Length
            $signOffOffsetInPrefix = $boxStart
            $newPrefix = $origPrefix.Substring(0, $boxStart) + "[x]" + $origPrefix.Substring($boxStart + 3)
        } else {
            $mSuf = [regex]::Match($origSuffix, $rowRx)
            if ($mSuf.Success) {
                $boxStart = $mSuf.Index + $mSuf.Groups[1].Length
                $newSuffix = $origSuffix.Substring(0, $boxStart) + "[x]" + $origSuffix.Substring($boxStart + 3)
            }
        }
    }

    $newRaw = $newPrefix + $newSection + $newSuffix

    $tmpPath = Join-Path $boardDir (".blackboard.tmp." + [guid]::NewGuid().ToString("N"))
    [System.IO.File]::WriteAllText($tmpPath, $newRaw, $utf8)
    try {
        [System.IO.File]::Replace($tmpPath, $Board, $null)
    } catch {
        Move-Item -LiteralPath $tmpPath -Destination $Board -Force
    }

    if ($Verify) {
        $postBytes = [System.IO.File]::ReadAllBytes($Board)
        $postHasBom = ($postBytes.Length -ge 3 -and $postBytes[0] -eq 0xEF -and $postBytes[1] -eq 0xBB -and $postBytes[2] -eq 0xBF)
        if ($postHasBom -ne $hasBom) {
            throw "VERIFY FAIL: UTF-8 BOM presence changed."
        }
        $postRaw = if ($postHasBom) {
            [System.Text.Encoding]::UTF8.GetString($postBytes, 3, $postBytes.Length - 3)
        } else {
            [System.Text.Encoding]::UTF8.GetString($postBytes)
        }

        # Non-tautological check against ORIGINAL prefix and suffix slices
        if ($postRaw.Length -lt ($origPrefix.Length + $origSuffix.Length)) {
            throw "VERIFY FAIL: Written file is shorter than original untouched prefix+suffix."
        }
        $postPrefix = $postRaw.Substring(0, $origPrefix.Length)
        $postSuffix = $postRaw.Substring($postRaw.Length - $origSuffix.Length)

        if (-not $SignOff) {
            if ($postPrefix -cne $origPrefix) {
                throw "VERIFY FAIL: Untouched prefix bytes before target scratchpad changed."
            }
            if ($postSuffix -cne $origSuffix) {
                throw "VERIFY FAIL: Untouched suffix bytes after target scratchpad changed."
            }
        } else {
            if ($signOffOffsetInPrefix -ge 0) {
                $preA = $origPrefix.Substring(0, $signOffOffsetInPrefix)
                $preB = $origPrefix.Substring($signOffOffsetInPrefix + 3)
                $postA = $postPrefix.Substring(0, $signOffOffsetInPrefix)
                $postMid = $postPrefix.Substring($signOffOffsetInPrefix, 3)
                $postB = $postPrefix.Substring($signOffOffsetInPrefix + 3)
                if ($postA -cne $preA -or $postB -cne $preB -or $postMid -cne "[x]") {
                    throw "VERIFY FAIL: Prefix bytes outside the seat's Sign-off cell changed."
                }
            } elseif ($postPrefix -cne $origPrefix) {
                throw "VERIFY FAIL: Untouched prefix bytes before target scratchpad changed."
            }
            if ($postSuffix -cne $newSuffix) {
                throw "VERIFY FAIL: Suffix bytes after target scratchpad changed."
            }
        }

        # Verify appended text inside the section used sectionEol exclusively (no foreign EOLs introduced)
        $postSection = $postRaw.Substring($origPrefix.Length, $postRaw.Length - $origPrefix.Length - $origSuffix.Length)
        if ($Text) {
            $addedLen = $postSection.Length - $origSection.Length
            if ($addedLen -gt 0) {
                $contentLen = [regex]::Match($origSection, '(?s)^(.*?)((?:\r?\n)*)$').Groups[1].Value.Length
                $addedSlice = $postSection.Substring($contentLen, $addedLen)
                if ($sectionEol -eq "`r`n" -and ($addedSlice -match "(?<!`r)`n")) {
                    throw "VERIFY FAIL: Bare LF introduced into CRLF section."
                }
                if ($sectionEol -eq "`n" -and ($addedSlice -match "`r`n")) {
                    throw "VERIFY FAIL: CRLF introduced into LF section."
                }
            }
        }

        Write-Output "PASS: board-append verified (sectionEOL=$($sectionEol -replace "`r",'\r' -replace "`n",'\n'), seat=$Seat)"
    } else {
        Write-Output "OK: board-append updated seat=$Seat"
    }
} finally {
    if ($leaseAcquired -and (Test-Path -LiteralPath $leasePath)) {
        Remove-Item -LiteralPath $leasePath -Force -ErrorAction SilentlyContinue
    }
}

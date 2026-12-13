#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Manual / opt-in live SMB and desktop-paste smoke test (HUM7).
.DESCRIPTION
    Excluded from blackboard-ui-test.ps1 and CI.
    -Smb   : Tests read/write, lease acquire/steal, board-append -Verify, and atomic
             replace on a temporary scratch folder under \\10.0.0.183\Files.
             Reports PASS, FAIL, or SKIP (exit 0) if the share is unreachable.
    -Paste : Discovers DeepSeek Harness / Hermes Agent windows, focuses, clicks
             the composer, pastes a harmless sentinel (NO ENTER), logs HWND and
             process, asks for human eye-check, clears the composer (^a{DEL}),
             and reports SMOKE MANUAL OK / SMOKE MANUAL ABORTED.
#>
[CmdletBinding()]
param(
    [switch]$Smb,
    [switch]$Paste,
    [string]$ShareRoot = "\\10.0.0.183\Files",
    [string[]]$Clients = @("DeepSeek", "Hermes"),
    [switch]$NewSession
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not $Smb -and -not $Paste) {
    Write-Host "Usage: pwsh .\scripts\smoke-live-smb-paste.ps1 [-Smb] [-Paste] [-NewSession] [-ShareRoot '\\10.0.0.183\Files'] [-Clients DeepSeek,Hermes]" -ForegroundColor Yellow
    exit 0
}

$overallExit = 0

if ($Smb) {
    Write-Host "=== HUM7 SMB Smoke ($ShareRoot) ===" -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $ShareRoot)) {
        Write-Host "SKIP: SMB share unreachable ($ShareRoot)" -ForegroundColor Yellow
    } else {
        $scratchRoot = Join-Path $ShareRoot ("smoke-smb-" + [guid]::NewGuid().ToString("N"))
        $scratchAi = Join-Path $scratchRoot ".ai"
        $boardAppend = Join-Path $PSScriptRoot "board-append.ps1"
        try {
            New-Item -ItemType Directory -Path $scratchAi -Force | Out-Null
            $board = Join-Path $scratchAi "blackboard.md"
            $lease = Join-Path $scratchAi "lease.json"
            $initRaw = "# Dual-Session Agent Blackboard`r`n`r`n### Antigravity Scratchpad`r`n- init`r`n`r`n### Hermes Scratchpad`r`n- keep`r`n"
            [System.IO.File]::WriteAllText($board, $initRaw, (New-Object System.Text.UTF8Encoding($false)))

            # 1. Lease acquire & contention check
            $fs = [System.IO.File]::Open($lease, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try {
                $staleObj = @{ holder = "SMOKE-A"; acquiredUtc = [DateTime]::UtcNow.AddMinutes(-5).ToString("o"); ttlSeconds = 30 } | ConvertTo-Json -Compress
                $b = [System.Text.Encoding]::UTF8.GetBytes($staleObj)
                $fs.Write($b, 0, $b.Length)
            } finally {
                $fs.Dispose()
            }
            $contended = $false
            try {
                $fs2 = [System.IO.File]::Open($lease, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                $fs2.Dispose()
            } catch [System.IO.IOException] {
                $contended = $true
            }
            if (-not $contended) { throw "SMB lease CreateNew did not block second writer." }

            # 2. Stale lease steal + board-append -Verify over SMB
            if (-not (Test-Path -LiteralPath $boardAppend)) { throw "Missing $boardAppend" }
            $appendOut = & pwsh -NoProfile -ExecutionPolicy Bypass -File $boardAppend -Board $board -Seat "Antigravity" -Text "- smb-smoke-append" -Verify
            if ($LASTEXITCODE -ne 0) { throw "board-append -Verify failed over SMB: $appendOut" }

            # 3. Atomic replace & read-back
            $after = [System.IO.File]::ReadAllText($board, [System.Text.Encoding]::UTF8)
            if (-not $after.Contains("- smb-smoke-append") -or -not $after.Contains("### Hermes Scratchpad`r`n- keep`r`n")) {
                throw "SMB read-back mismatch."
            }
            Write-Host "PASS: SMB smoke (lease, stale-steal, board-append -Verify, atomic replace)" -ForegroundColor Green
        } catch {
            $shareUp = Test-Path -LiteralPath $ShareRoot
            $leaseInfo = if (Test-Path -LiteralPath $lease) {
                try { Get-Content -LiteralPath $lease -Raw -ErrorAction SilentlyContinue } catch { "<unreadable>" }
            } else { "<none>" }
            Write-Host "FAIL: SMB smoke failed (shareReachable=$shareUp lease=[$leaseInfo]): $($_.Exception.Message)" -ForegroundColor Red
            $overallExit = 1
        } finally {
            if (Test-Path -LiteralPath $scratchRoot) {
                Remove-Item -LiteralPath $scratchRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

if ($Paste) {
    Write-Host "=== HUM7 Paste Smoke (manual eye-check, NO ENTER) ===" -ForegroundColor Cyan
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public static class SmokeWinHelper {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X, Y; }

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT pt);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hWnd, uint gaFlags);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);

    public static IntPtr FindWindow(string procName, string titleSub) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            if (!IsWindowVisible(h)) return true;
            uint pid;
            GetWindowThreadProcessId(h, out pid);
            try {
                var p = Process.GetProcessById((int)pid);
                if (!string.IsNullOrEmpty(procName) && p.ProcessName.IndexOf(procName, StringComparison.OrdinalIgnoreCase) >= 0) {
                    found = h; return false;
                }
            } catch {}
            if (!string.IsNullOrEmpty(titleSub)) {
                var sb = new StringBuilder(512);
                GetWindowText(h, sb, sb.Capacity);
                if (sb.ToString().IndexOf(titleSub, StringComparison.OrdinalIgnoreCase) >= 0) {
                    found = h; return false;
                }
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static bool ClickComposer(IntPtr hWnd, int yFromBottom, int widthPercent, out string detail) {
        detail = "";
        if (hWnd == IntPtr.Zero) { detail = "null HWND"; return false; }
        if (IsIconic(hWnd)) ShowWindow(hWnd, 9);
        SetForegroundWindow(hWnd);
        System.Threading.Thread.Sleep(150);
        RECT r;
        if (!GetWindowRect(hWnd, out r)) { detail = "GetWindowRect failed"; return false; }
        int x = r.Left + ((r.Right - r.Left) * widthPercent / 100);
        int y = r.Bottom - yFromBottom;
        POINT pt = new POINT { X = x, Y = y };
        IntPtr hit = WindowFromPoint(pt);
        IntPtr hitRoot = GetAncestor(hit, 2);
        if (hit != hWnd && hitRoot != hWnd) {
            detail = string.Format("occluded at ({0},{1}) hit=0x{2:X}", x, y, hit.ToInt64());
            return false;
        }
        SetCursorPos(x, y);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        detail = string.Format("clicked ({0},{1})", x, y);
        return true;
    }
}
"@

    $profiles = @{
        "DeepSeek" = @{ proc = "DeepSeek Harness"; title = "DeepSeek"; yFromBottom = 110; widthPct = 50; newKeys = "" }
        "Hermes"   = @{ proc = "Hermes Agent";     title = "Hermes";   yFromBottom = 50;  widthPct = 50; newKeys = "^n" }
    }

    foreach ($client in $Clients) {
        if (-not $profiles.ContainsKey($client)) {
            Write-Host "SKIP: Unknown smoke client '$client'" -ForegroundColor Yellow
            continue
        }
        $cfg = $profiles[$client]
        $hwnd = [SmokeWinHelper]::FindWindow($cfg.proc, $cfg.title)
        if ($hwnd -eq [IntPtr]::Zero) {
            Write-Host "SMOKE MANUAL ABORTED [$client]: window not found (proc='$($cfg.proc)', title~'$($cfg.title)')" -ForegroundColor Yellow
            continue
        }
        $hwndHex = "0x{0:X}" -f $hwnd.ToInt64()
        $sentinel = "SMOKE-SENTINEL-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        [System.Windows.Forms.Clipboard]::SetText($sentinel)
        $clipCheck = [System.Windows.Forms.Clipboard]::GetText()
        if ($clipCheck -ne $sentinel) {
            Write-Host "SMOKE MANUAL ABORTED [$client]: clipboard verification failed (HWND=$hwndHex)" -ForegroundColor Red
            $overallExit = 1
            continue
        }

        if ($NewSession -and $cfg.newKeys) {
            [SmokeWinHelper]::SetForegroundWindow($hwnd) | Out-Null
            Start-Sleep -Milliseconds 150
            [System.Windows.Forms.SendKeys]::SendWait($cfg.newKeys)
            Start-Sleep -Milliseconds 700
        }

        $detail = ""
        if (-not [SmokeWinHelper]::ClickComposer($hwnd, $cfg.yFromBottom, $cfg.widthPct, [ref]$detail)) {
            Write-Host "SMOKE MANUAL ABORTED [$client]: HWND=$hwndHex proc='$($cfg.proc)' click failed ($detail)" -ForegroundColor Red
            $overallExit = 1
            continue
        }
        Start-Sleep -Milliseconds 200
        [System.Windows.Forms.SendKeys]::SendWait("^v")
        Start-Sleep -Milliseconds 150

        Write-Host "LOG: client=$client HWND=$hwndHex proc='$($cfg.proc)' $detail clipboard='$sentinel'" -ForegroundColor Gray
        Write-Host "VERIFY BY EYE: composer for $client ($hwndHex) should now contain $sentinel" -ForegroundColor Cyan
        $ans = Read-Host "Does composer show '$sentinel'? [y/N]"

        # Clear composer without submitting
        [SmokeWinHelper]::SetForegroundWindow($hwnd) | Out-Null
        Start-Sleep -Milliseconds 100
        [System.Windows.Forms.SendKeys]::SendWait("^a{DEL}")

        if ($ans -match '^[yY]') {
            Write-Host "SMOKE MANUAL OK [$client] (HWND=$hwndHex, proc='$($cfg.proc)')" -ForegroundColor Green
        } else {
            Write-Host "SMOKE MANUAL ABORTED [$client] (HWND=$hwndHex, proc='$($cfg.proc)')" -ForegroundColor Yellow
            $overallExit = 1
        }
    }
}

exit $overallExit

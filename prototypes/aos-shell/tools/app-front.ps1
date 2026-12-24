# app-front.ps1 — a taskbar launch from AFOS that ends with the program's window in front (CFG-1729; aos/apps.py Apps.launch).
# The user 2026-12-23: "applications started through the bottom afos taskbar ... dont come to forground at or after launch".
# Started per click by the taskbar mirror (locally, or by the PC's helper for AFOS on the Z8), from a process that does not own
# the foreground — so Windows' foreground lock would leave a new window behind the one in front, or only flash its button.
#   -Path <shortcut> [-Exe <its target>]   Start-Process on the shortcut, then (up to -WaitMs) the first NEW top-level window of
#                                          the started process, else of a program with that exe name (Chrome hands a new window to
#                                          its running process); none new after 4 s: that program's window that was already there
#                                          (a single-instance app that only showed itself)
#   -ProcessId <pid>                       a running window's taskbar entry: that process's window
# Front: a minimized window restored (SW_RESTORE), then the input of this thread attached to the foreground window's thread
# (AttachThreadInput — the documented way around the lock), BringWindowToTop + SetForegroundWindow, detached again.
# It reads, writes and closes nothing; it never touches a window that was there before unless it is that program's own.
param([string]$Path = "", [string]$Exe = "", [int]$ProcessId = 0, [int]$WaitMs = 15000)
$ErrorActionPreference = "Stop"
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class AfosFront {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    const int SW_RESTORE = 9;
    const uint GW_OWNER = 4;
    // the windows one can switch to: visible, top-level, unowned, with a title
    public static List<IntPtr> Tops() {
        List<IntPtr> list = new List<IntPtr>();
        EnumWindows(delegate (IntPtr h, IntPtr l) {
            if (IsWindowVisible(h) && GetWindow(h, GW_OWNER) == IntPtr.Zero && GetWindowTextLength(h) > 0) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }
    public static uint Pid(IntPtr h) { uint pid; GetWindowThreadProcessId(h, out pid); return pid; }
    public static bool Front(IntPtr h) {
        if (IsIconic(h)) ShowWindow(h, SW_RESTORE);
        IntPtr fg = GetForegroundWindow();
        uint ignored, fgt = fg == IntPtr.Zero ? 0 : GetWindowThreadProcessId(fg, out ignored), me = GetCurrentThreadId();
        bool attached = fgt != 0 && fgt != me && AttachThreadInput(me, fgt, true);
        try { BringWindowToTop(h); return SetForegroundWindow(h); }
        finally { if (attached) AttachThreadInput(me, fgt, false); }
    }
}
"@
function ExeName($h) {
    $p = Get-Process -Id ([AfosFront]::Pid($h)) -ErrorAction SilentlyContinue
    if (-not $p) { return "" }
    try { return [IO.Path]::GetFileName("$($p.Path)") } catch { return "" }
}
if ($ProcessId -gt 0) {
    $hit = @([AfosFront]::Tops() | Where-Object { [AfosFront]::Pid($_) -eq $ProcessId }) | Select-Object -First 1
    if ($hit) { [AfosFront]::Front($hit) | Out-Null }
    exit 0
}
if (-not $Path) { exit 2 }
$before = @{}
foreach ($h in [AfosFront]::Tops()) { $before["$h"] = $true }
$proc = $null
try { $proc = Start-Process -FilePath $Path -PassThru } catch { $proc = $null }
$name = if ($Exe) { [IO.Path]::GetFileName($Exe) } else { "" }
$t0 = Get-Date
while (((Get-Date) - $t0).TotalMilliseconds -lt $WaitMs) {
    Start-Sleep -Milliseconds 250
    $new = @([AfosFront]::Tops() | Where-Object { -not $before.ContainsKey("$_") })
    $hit = @($new | Where-Object { $proc -and [AfosFront]::Pid($_) -eq $proc.Id }) | Select-Object -First 1
    if (-not $hit -and $name) { $hit = @($new | Where-Object { (ExeName $_) -ieq $name }) | Select-Object -First 1 }
    if (-not $hit -and -not $name -and -not $proc) { $hit = $new | Select-Object -First 1 }   # a Store app: the window that came
    if (-not $hit -and $name -and ((Get-Date) - $t0).TotalMilliseconds -gt 4000) {
        $hit = @([AfosFront]::Tops() | Where-Object { (ExeName $_) -ieq $name }) | Select-Object -First 1
    }
    if ($hit) { [AfosFront]::Front($hit) | Out-Null; exit 0 }
}
exit 0

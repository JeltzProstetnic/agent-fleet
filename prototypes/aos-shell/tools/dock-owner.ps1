# dock-owner.ps1 -Popup <marker> -Owner <AFOS page title> — makes the AFOS window the owner of a docked website's Chrome
# window (CFG-1328, the DEV Q-1328-9: docked windows "owned by the AFOS window": an owned window stays above its owner, never above
# other apps, hides when AFOS is minimized and never shows up anywhere else). Called by the AFOS server (aos/dock.py) right
# after the afos-hands extension opened the window on its marker page, whose title carries the one-time marker; the AFOS
# window is the visible Chrome window whose title is the AFOS page's title ("AFOS 0.2 - Google Chrome"), the topmost one in
# z-order when there are several. Run from a /mnt/c cwd through powershell.exe, never from \\wsl.localhost.
# It also switches DWM's minimize/restore animation off for the docked window (DWMWA_TRANSITIONS_FORCEDISABLED; the DEV: "the
# useless windows animation … switch off"), reported as "transitions": "off".
# And it locks the docked window (CFG-1399, the DEV: "tabbed chrome windows should not be moveable by the user, nor maximizable or
# minimizable"): the minimize box off its style (WS_MINIMIZEBOX: Windows' Win+Down), Move out of its system menu (Alt+Space; a
# title-bar drag asks Windows for SC_MOVE) — reported as "locked": what Windows took, ["minbox","move"]. Minimize stays in the
# menu: AFOS's own fallback hide (the extension minimizes when the server has no handle) goes through that same Windows
# command. CFG-1409 (the DEV: "maximizing (p3) should pseudo maximize the chrome tab ... within afos, so that only top and bottom bar
# remain visible"): maximize is no longer taken — WS_MAXIMIZEBOX is set and the system menu reset to Windows' default before
# Move goes, so Win+Up, a double-click on the caption and the menu's Maximize all reach the extension, which turns each into
# AFOS's pseudo-maximize (and the next one back). Chrome draws its own caption buttons; whether they honour the style shows
# only live — the extension puts the window back after any change of his anyway. Its resizing frame stays (the measured frame
# insets depend on it); a resize is put back too. The docked window is found by its marker title also when AFOS's helper has
# it hidden (an AFOS restart tells several docked windows apart that way, CFG-1401 part 2); the AFOS window only when visible.
# Prints one JSON line: {"ok":true,"owner":"0x…","popup":"0x…","insets":[l,t,r,b],"transitions":"off","locked":[…]} — insets =
# the popup's invisible resize frame in DIPs (GetWindowRect vs DWM's visible frame), which the page adds around the slot — or
# {"ok":false,"error":…}. Apart from the owner link, the animation switch and the lock it moves, sizes, shows or closes nothing.
param([string]$Popup = "", [string]$Owner = "AFOS alpha 0.1", [int]$WaitMs = 6000)
$ErrorActionPreference = "Stop"
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class AfosDock {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] static extern IntPtr SetWindowLongPtr(IntPtr h, int i, IntPtr v);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr h, int i);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int size);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int size);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetSystemMenu(IntPtr h, bool revert);
    [DllImport("user32.dll")] static extern bool RemoveMenu(IntPtr m, uint id, uint flags);
    [DllImport("user32.dll")] static extern int GetMenuState(IntPtr m, uint id, uint flags);
    const int GWLP_HWNDPARENT = -8, GWL_STYLE = -16, DWMWA_EXTENDED_FRAME_BOUNDS = 9, DWMWA_TRANSITIONS_FORCEDISABLED = 3;
    const long WS_MINIMIZEBOX = 0x20000, WS_MAXIMIZEBOX = 0x10000;
    const uint SC_MOVE = 0xF010, MF_BYCOMMAND = 0;
    const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10, SWP_FRAMECHANGED = 0x20;
    // CFG-1399: the minimize box off the style, Move out of the system menu → what Windows took (read back). CFG-1409: maximize
    // is no longer taken (SC_MAXIMIZE stays in the menu, WS_MAXIMIZEBOX is set) — AFOS's pseudo-maximize answers it; the menu is
    // reset to Windows' default first, so a window an older owner step locked gets its Maximize back when it is owned again
    public static string[] Lock(IntPtr h) {
        List<string> got = new List<string>();
        long s = GetWindowLongPtr(h, GWL_STYLE).ToInt64();
        SetWindowLongPtr(h, GWL_STYLE, new IntPtr((s & ~WS_MINIMIZEBOX) | WS_MAXIMIZEBOX));
        SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
        long now = GetWindowLongPtr(h, GWL_STYLE).ToInt64();
        if ((now & WS_MINIMIZEBOX) == 0) got.Add("minbox");
        GetSystemMenu(h, true);   // Windows' default system menu again (returns nothing)
        IntPtr m = GetSystemMenu(h, false);
        if (m != IntPtr.Zero) {
            RemoveMenu(m, SC_MOVE, MF_BYCOMMAND);
            if (GetMenuState(m, SC_MOVE, MF_BYCOMMAND) == -1) got.Add("move");
        }
        return got.ToArray();
    }
    // the DEV: "changing tab and reopening it shows the useless windows animation … switch off" — DWM's minimize/restore
    // transitions off for this one window (it holds for the window's life); true when DWM took it
    public static bool NoTransitions(IntPtr h) { int on = 1; return DwmSetWindowAttribute(h, DWMWA_TRANSITIONS_FORCEDISABLED, ref on, 4) == 0; }

    // physical pixels from both GetWindowRect and DWM (a DPI-unaware PowerShell would get scaled ones from the first)
    public static void PerMonitor() { try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch (Exception) { } }
    static string Read(IntPtr h, bool cls) {
        StringBuilder s = new StringBuilder(512);
        if (cls) GetClassName(h, s, 512); else GetWindowText(h, s, 512);
        return s.ToString();
    }
    // the top-level Chrome windows, topmost first: the visible ones (the AFOS window is one), or all — a docked window AFOS's
    // helper hid (SW_HIDE) is found by its marker title too (CFG-1401 part 2: an AFOS restart tells its windows apart that way)
    public static List<IntPtr> Chrome(bool hiddenToo) {
        List<IntPtr> list = new List<IntPtr>();
        EnumWindows(delegate (IntPtr h, IntPtr l) {
            if ((hiddenToo || IsWindowVisible(h)) && Read(h, true) == "Chrome_WidgetWin_1") list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }
    public static bool Visible(IntPtr h) { return IsWindowVisible(h); }
    public static string Title(IntPtr h) { return Read(h, false); }
    public static void Own(IntPtr popup, IntPtr owner) { SetWindowLongPtr(popup, GWLP_HWNDPARENT, owner); }
    public static IntPtr OwnerOf(IntPtr h) { return GetWindowLongPtr(h, GWLP_HWNDPARENT); }
    public static double[] Insets(IntPtr h) {
        RECT w, f;
        if (!GetWindowRect(h, out w)) return null;
        if (DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, out f, Marshal.SizeOf(typeof(RECT))) != 0) return null;
        double s = GetDpiForWindow(h) / 96.0;
        if (s <= 0) s = 1;
        return new double[] { (f.L - w.L) / s, (f.T - w.T) / s, (w.R - f.R) / s, (w.B - f.B) / s };
    }
}
"@
function Say($o) { $o | ConvertTo-Json -Compress }
if (-not $Popup) { Say ([ordered]@{ ok = $false; error = "no marker given" }); exit 0 }
[AfosDock]::PerMonitor()
$none = [IntPtr]::Zero
$popupH = $none; $ownerH = $none
$deadline = (Get-Date).AddMilliseconds($WaitMs)
do {   # the marker page may still be loading its title: look again for a few seconds
    foreach ($h in [AfosDock]::Chrome($true)) {   # the docked window by its one-time marker, hidden or not; the AFOS window visible
        $t = [AfosDock]::Title($h)
        if ($popupH -eq $none -and $t.Contains($Popup)) { $popupH = $h }
        elseif ($ownerH -eq $none -and [AfosDock]::Visible($h) -and ($t -eq $Owner -or $t.StartsWith("$Owner - "))) { $ownerH = $h }
    }
    if ($popupH -ne $none -and $ownerH -ne $none) { break }
    Start-Sleep -Milliseconds 150
} while ((Get-Date) -lt $deadline)
if ($popupH -eq $none) { Say ([ordered]@{ ok = $false; error = "no docked window titled $Popup" }); exit 0 }
if ($ownerH -eq $none) { Say ([ordered]@{ ok = $false; error = "no AFOS window titled $Owner" }); exit 0 }
[AfosDock]::Own($popupH, $ownerH)
if ([AfosDock]::OwnerOf($popupH) -ne $ownerH) { Say ([ordered]@{ ok = $false; error = "Windows did not take the owner" }); exit 0 }
$locked = @([AfosDock]::Lock($popupH))   # CFG-1399: what Windows lets us take off it — before the frame is measured
$ins = [AfosDock]::Insets($popupH)
$tr = if ([AfosDock]::NoTransitions($popupH)) { "off" } else { "unchanged" }   # no minimize/restore animation for the docked window
$out = [ordered]@{ ok = $true; owner = ('0x{0:x}' -f $ownerH.ToInt64()); popup = ('0x{0:x}' -f $popupH.ToInt64()); transitions = $tr; locked = $locked }
if ($ins) { $out.insets = @($ins | ForEach-Object { [math]::Round($_) }) }
Say $out

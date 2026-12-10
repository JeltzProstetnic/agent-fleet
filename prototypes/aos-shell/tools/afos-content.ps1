# afos-content.ps1 -Owner <AFOS page title> [-Width <DIP> -Height <DIP>] — where the AFOS page itself sits on the screen
# (CFG-1328, the DEV's live test 2 of the docked browser: inferring Chrome's frame from outer − inner put the window ~100 px left
# and ~90 px high — a side panel made the difference uneven, and the tab strip, toolbar and bookmarks bar sit on top). The
# AFOS window is the visible Chrome window titled "<Owner> - …" (the topmost if several); the page is its visible
# Chrome_RenderWidgetHostHWND child — the one closest to Width × Height (the page's inner size × zoom, DIPs) when given, else
# the largest (a side panel or DevTools has its own, smaller one). Called by the AFOS server (aos/dock.py Measurer) when the
# page's inner size changes; run from a /mnt/c cwd through powershell.exe, never from \\wsl.localhost. Read-only.
# Prints one JSON line: {"ok":true,"window":{left,top,width,height},"content":{…},"scale":1.25,"candidates":2} in physical
# pixels (the server divides by scale), or {"ok":false,"error":…}.
# -Dock 0x… (the docked window's handle, as dock-owner.ps1 printed it): that window's rect, DWM's visible frame of it
# (DWMWA_EXTENDED_FRAME_BOUNDS) and its page child, so the server knows its real invisible frame once it has settled (live
# test 3: the frame measured at its birth was thinner) → "dock": {window, frame, content, scale}.
param([string]$Owner = "AFOS alpha 0.1", [int]$Width = 0, [int]$Height = 0, [string]$Dock = "")
$ErrorActionPreference = "Stop"
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class AfosContent {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc f, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int size);
    // the docked window's visible frame (DWMWA_EXTENDED_FRAME_BOUNDS = 9) → {l, t, w, h}, or null
    public static int[] Frame(IntPtr h) {
        RECT r;
        if (!IsWindow(h) || DwmGetWindowAttribute(h, 9, out r, Marshal.SizeOf(typeof(RECT))) != 0) return null;
        return new int[] { r.L, r.T, r.R - r.L, r.B - r.T };
    }
    public static bool Alive(IntPtr h) { return IsWindow(h); }

    // physical pixels everywhere (a DPI-unaware PowerShell would get scaled rects)
    public static void PerMonitor() { try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch (Exception) { } }
    static string Read(IntPtr h, bool cls) {
        StringBuilder s = new StringBuilder(512);
        if (cls) GetClassName(h, s, 512); else GetWindowText(h, s, 512);
        return s.ToString();
    }
    // the visible Chrome window whose title is the AFOS page's, topmost first
    public static IntPtr FindOwner(string title) {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate (IntPtr h, IntPtr l) {
            if (found != IntPtr.Zero || !IsWindowVisible(h) || Read(h, true) != "Chrome_WidgetWin_1") return true;
            string t = Read(h, false);
            if (t == title || t.StartsWith(title + " - ")) found = h;
            return true;
        }, IntPtr.Zero);
        return found;
    }
    // its visible page windows: the tab's content, a side panel's, DevTools'
    public static List<IntPtr> Pages(IntPtr top) {
        List<IntPtr> list = new List<IntPtr>();
        EnumChildWindows(top, delegate (IntPtr h, IntPtr l) {
            if (IsWindowVisible(h) && Read(h, true) == "Chrome_RenderWidgetHostHWND") list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }
    public static int[] Rect(IntPtr h) {
        RECT r;
        if (!GetWindowRect(h, out r)) return null;
        return new int[] { r.L, r.T, r.R - r.L, r.B - r.T };
    }
    public static double Scale(IntPtr h) { double s = GetDpiForWindow(h) / 96.0; return s > 0 ? s : 1; }
    // the page window: the one closest to ew × eh physical pixels when given, else the largest → {l, t, w, h, candidates}
    public static int[] Page(IntPtr top, double ew, double eh) {
        int[] best = null; double score = double.MaxValue; int n = 0;
        foreach (IntPtr h in Pages(top)) {
            int[] r = Rect(h);
            if (r == null) continue;
            n++;
            double s = ew > 0 && eh > 0 ? Math.Abs(r[2] - ew) + Math.Abs(r[3] - eh) : -1.0 * r[2] * r[3];
            if (s < score) { score = s; best = r; }
        }
        if (best == null) return null;
        return new int[] { best[0], best[1], best[2], best[3], n };
    }
}
"@
function Say($o) { $o | ConvertTo-Json -Compress -Depth 4 }
function Box($r) { [ordered]@{ left = $r[0]; top = $r[1]; width = $r[2]; height = $r[3] } }
[AfosContent]::PerMonitor()
$top = [AfosContent]::FindOwner($Owner)
if ($top -eq [IntPtr]::Zero) { Say ([ordered]@{ ok = $false; error = "no AFOS window titled $Owner" }); exit 0 }
$scale = [AfosContent]::Scale($top)
$win = [AfosContent]::Rect($top)
$page = [AfosContent]::Page($top, $Width * $scale, $Height * $scale)   # selected in C#: PowerShell would unroll the int[] rects
if ($null -eq $win -or $null -eq $page) { Say ([ordered]@{ ok = $false; error = "no page window inside the AFOS window" }); exit 0 }
$out = [ordered]@{ ok = $true; window = (Box $win); content = (Box $page); scale = $scale; candidates = $page[4] }
if ($Dock -match '^0x[0-9a-f]{1,16}$') {   # the docked window, settled: its rect, DWM's visible frame, its page child
    $dh = [IntPtr][Convert]::ToInt64($Dock.Substring(2), 16)
    if ([AfosContent]::Alive($dh)) {
        $dw = [AfosContent]::Rect($dh); $df = [AfosContent]::Frame($dh); $dp = [AfosContent]::Page($dh, 0, 0)
        if ($null -ne $dw -and $null -ne $df) {
            $out.dock = [ordered]@{ window = (Box $dw); frame = (Box $df); content = $(if ($null -ne $dp) { Box $dp } else { $null }); scale = [AfosContent]::Scale($dh) }
        }
    }
}
Say $out

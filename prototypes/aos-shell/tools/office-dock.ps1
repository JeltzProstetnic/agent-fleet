# office-dock.ps1 — the persistent Windows helper of LibreOffice docked in AFOS (CFG-1348; aos/office.py Driver). One
# powershell.exe, started once from a /mnt/c cwd, the C# below compiled once; it reads one JSON command per line on stdin and
# writes one JSON line back. Window handles travel as "0x…" hex. Commands:
#   find {prefix, suffix}    visible LibreOffice frames (class SALFRAME) titled "<prefix> - …" → {windows: [{hwnd, title}]}; with a
#                            suffix (CFG-1469: a new blank document) those titled "… - <suffix>" or exactly <suffix> (the Start
#                            Center's bare "LibreOffice"); an empty prefix matches every title
#   adopt {hwnd, owner}      the AFOS window (the visible Chrome window titled "<owner> - …") becomes its owner (GWLP_HWNDPARENT),
#                            DWM's minimize/restore animation off (DWMWA_TRANSITIONS_FORCEDISABLED), restored if maximized,
#                            hidden until AFOS shows it at the slot
#   measure {hwnd, owner, inner, dpr}  the AFOS page's own window (its Chrome_RenderWidgetHostHWND, the one of inner × dpr
#                            physical px), the LibreOffice window's rect and DWM's visible frame of it (DWMWA_EXTENDED_FRAME_BOUNDS)
#   setpos {hwnd, left, top, width, height}  SetWindowPos — shown, not activated, asynchronous (SWP_ASYNCWINDOWPOS: a busy
#                            LibreOffice cannot stall AFOS) → {actual}
#   hide {hwnd} · close {hwnd} (WM_CLOSE: LibreOffice asks about unsaved changes) · release {hwnd} (unowned, shown where it is)
#   alive {hwnds}            → {windows: {hwnd: title or null}}
#   front {hwnd}             (CFG-1729) the window to the foreground — restored if minimized, this thread's input attached to the
#                            foreground window's thread (AttachThreadInput: Windows' foreground lock), SetForegroundWindow
# The docked BROWSER's window too (CFG-1389, aos/dock.py — one helper process for every docked window). The DEV: "the bottom left
# of afos shows a strange gray box when chrome windows are in background" — a minimized window AFOS owns has no taskbar
# button, so Windows draws its caption stub there; hidden, it draws nothing:
#   dockhide {hwnd}          SW_HIDE · dockshow {hwnd}  SW_SHOWNOACTIVATE (shown where the extension placed it, not activated)
#                            — only a docked browser window (IsDocked), else {ok: false, gone: true}
#   docked                   every docked browser window → {windows: [hwnd]} (a restarted AFOS server finds its own again)
# A docked browser window: a top-level Chrome_WidgetWin_1 with a resizing frame (WS_THICKFRAME — Chrome's own bubbles and
# menus have none) owned by another Chrome window: only AFOS makes those. Never by the AFOS window's title: that is its active
# tab's, and a hide comes exactly when another of its tabs is in front. The system-wide minimized-window arrangement is never
# touched.
# Physical pixels throughout (per-monitor DPI aware). It never reads, writes or saves a document.
$ErrorActionPreference = "Stop"
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class AfosOffice {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc f, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint flags);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] static extern IntPtr SetWindowLongPtr(IntPtr h, int i, IntPtr v);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr h, int i);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int size);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int size);
    const int GWLP_HWNDPARENT = -8, GWL_STYLE = -16, DWMWA_EXTENDED_FRAME_BOUNDS = 9, DWMWA_TRANSITIONS_FORCEDISABLED = 3;
    const long WS_THICKFRAME = 0x40000;
    const int SW_HIDE = 0, SW_SHOWNOACTIVATE = 4, SW_RESTORE = 9;
    const uint SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10, SWP_SHOWWINDOW = 0x40, SWP_ASYNCWINDOWPOS = 0x4000, WM_CLOSE = 0x10;

    public static void PerMonitor() { try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch (Exception) { } }
    static string Read(IntPtr h, bool cls) {
        StringBuilder s = new StringBuilder(512);
        if (cls) GetClassName(h, s, 512); else GetWindowText(h, s, 512);
        return s.ToString();
    }
    public static IntPtr Parse(string hex) { return new IntPtr(Convert.ToInt64(hex.Substring(2), 16)); }
    public static string Hex(IntPtr h) { return "0x" + h.ToInt64().ToString("x"); }
    // visible LibreOffice frames titled "<prefix> - …" and/or "… - <suffix>" (or exactly <suffix>): "0x…<TAB>title" lines
    public static List<string> Find(string prefix, string suffix) {
        List<string> list = new List<string>();
        EnumWindows(delegate (IntPtr h, IntPtr l) {
            if (!IsWindowVisible(h) || Read(h, true) != "SALFRAME") return true;
            string t = Read(h, false);
            bool pre = prefix == "" || t == prefix || t.StartsWith(prefix + " - ");
            bool suf = suffix == "" || t == suffix || t.EndsWith(" - " + suffix);
            if (pre && suf) list.Add(Hex(h) + "\t" + t);
            return true;
        }, IntPtr.Zero);
        return list;
    }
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
    public static int[] Rect(IntPtr h) {
        RECT r;
        if (!GetWindowRect(h, out r)) return null;
        return new int[] { r.L, r.T, r.R - r.L, r.B - r.T };
    }
    public static int[] Frame(IntPtr h) {
        RECT r;
        if (DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, out r, Marshal.SizeOf(typeof(RECT))) != 0) return null;
        return new int[] { r.L, r.T, r.R - r.L, r.B - r.T };
    }
    // the AFOS page's own window: the visible Chrome_RenderWidgetHostHWND child closest to ew × eh physical px
    public static int[] Page(IntPtr top, double ew, double eh) {
        int[] best = null; double score = double.MaxValue;
        List<IntPtr> kids = new List<IntPtr>();
        EnumChildWindows(top, delegate (IntPtr h, IntPtr l) {
            if (IsWindowVisible(h) && Read(h, true) == "Chrome_RenderWidgetHostHWND") kids.Add(h);
            return true;
        }, IntPtr.Zero);
        foreach (IntPtr h in kids) {
            int[] r = Rect(h);
            if (r == null) continue;
            double s = Math.Abs(r[2] - ew) + Math.Abs(r[3] - eh);
            if (s < score) { score = s; best = r; }
        }
        return best;
    }
    public static bool Adopt(IntPtr h, IntPtr owner) {
        SetWindowLongPtr(h, GWLP_HWNDPARENT, owner);
        int on = 1;
        DwmSetWindowAttribute(h, DWMWA_TRANSITIONS_FORCEDISABLED, ref on, 4);
        if (IsZoomed(h) || IsIconic(h)) ShowWindow(h, SW_RESTORE);   // a maximized window would not take the slot's size
        return ShowWindowAsync(h, SW_HIDE);
    }
    public static bool SetPos(IntPtr h, int x, int y, int w, int hh) {
        return SetWindowPos(h, IntPtr.Zero, x, y, w, hh, SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_ASYNCWINDOWPOS);
    }
    public static bool Hide(IntPtr h) { return ShowWindowAsync(h, SW_HIDE); }
    public static bool Close(IntPtr h) { return PostMessage(h, WM_CLOSE, IntPtr.Zero, IntPtr.Zero); }
    public static bool Release(IntPtr h) { SetWindowLongPtr(h, GWLP_HWNDPARENT, IntPtr.Zero); return ShowWindowAsync(h, SW_SHOWNOACTIVATE); }
    public static string Title(IntPtr h) { return IsWindow(h) ? Read(h, false) : null; }
    // the docked browser (CFG-1389): a top-level Chrome window with a resizing frame that another Chrome window owns
    public static bool IsDocked(IntPtr h) {
        if (!IsWindow(h) || Read(h, true) != "Chrome_WidgetWin_1") return false;
        if ((GetWindowLongPtr(h, GWL_STYLE).ToInt64() & WS_THICKFRAME) == 0) return false;
        IntPtr o = GetWindowLongPtr(h, GWLP_HWNDPARENT);
        return o != IntPtr.Zero && IsWindow(o) && Read(o, true) == "Chrome_WidgetWin_1";
    }
    public static List<string> Docked() {
        List<string> list = new List<string>();
        EnumWindows(delegate (IntPtr h, IntPtr l) { if (IsDocked(h)) list.Add(Hex(h)); return true; }, IntPtr.Zero);
        return list;
    }
    public static bool Show(IntPtr h) { return ShowWindowAsync(h, SW_SHOWNOACTIVATE); }
    public static bool Front(IntPtr h) {
        if (!IsWindow(h)) return false;
        if (IsIconic(h)) ShowWindow(h, SW_RESTORE);
        IntPtr fg = GetForegroundWindow();
        uint ignored, fgt = fg == IntPtr.Zero ? 0 : GetWindowThreadProcessId(fg, out ignored), me = GetCurrentThreadId();
        bool attached = fgt != 0 && fgt != me && AttachThreadInput(me, fgt, true);
        try { BringWindowToTop(h); return SetForegroundWindow(h); }
        finally { if (attached) AttachThreadInput(me, fgt, false); }
    }
}
"@
[Console]::InputEncoding = [Text.Encoding]::UTF8
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
[AfosOffice]::PerMonitor()
function Box($r) { if ($null -eq $r) { return $null }; [ordered]@{ left = $r[0]; top = $r[1]; width = $r[2]; height = $r[3] } }
function Hwnd($s) { if ("$s" -notmatch '^0x[0-9a-f]{1,16}$') { throw "a window handle, please" }; [AfosOffice]::Parse("$s") }
function Run($c) {
    switch ("$($c.cmd)") {
        "find" {
            $w = @([AfosOffice]::Find("$($c.prefix)", "$($c.suffix)") | ForEach-Object { $p = $_ -split "`t", 2; [ordered]@{ hwnd = $p[0]; title = $p[1] } })
            return [ordered]@{ ok = $true; windows = $w }
        }
        "adopt" {
            $o = [AfosOffice]::FindOwner("$($c.owner)")
            if ($o -eq [IntPtr]::Zero) { return [ordered]@{ ok = $false; error = "no AFOS window titled $($c.owner)" } }
            return [ordered]@{ ok = [AfosOffice]::Adopt((Hwnd $c.hwnd), $o) }
        }
        "measure" {
            $o = [AfosOffice]::FindOwner("$($c.owner)")
            if ($o -eq [IntPtr]::Zero) { return [ordered]@{ ok = $false; error = "no AFOS window titled $($c.owner)" } }
            $h = Hwnd $c.hwnd
            $page = [AfosOffice]::Page($o, [double]$c.inner.width * [double]$c.dpr, [double]$c.inner.height * [double]$c.dpr)
            if ($null -eq $page) { return [ordered]@{ ok = $false; error = "no page window inside the AFOS window" } }
            return [ordered]@{ ok = $true; page = (Box $page); window = (Box ([AfosOffice]::Rect($h))); frame = (Box ([AfosOffice]::Frame($h))) }
        }
        "setpos" {
            $h = Hwnd $c.hwnd
            $ok = [AfosOffice]::SetPos($h, [int]$c.left, [int]$c.top, [int]$c.width, [int]$c.height)
            Start-Sleep -Milliseconds 30   # asynchronous: give it a moment before reading back what Windows did
            return [ordered]@{ ok = $ok; actual = (Box ([AfosOffice]::Rect($h))) }
        }
        "hide" { return [ordered]@{ ok = [AfosOffice]::Hide((Hwnd $c.hwnd)) } }
        "close" { return [ordered]@{ ok = [AfosOffice]::Close((Hwnd $c.hwnd)) } }
        "release" { return [ordered]@{ ok = [AfosOffice]::Release((Hwnd $c.hwnd)) } }
        "alive" {
            $m = [ordered]@{}
            foreach ($s in @($c.hwnds)) { $m["$s"] = [AfosOffice]::Title((Hwnd $s)) }
            return [ordered]@{ ok = $true; windows = $m }
        }
        "dockhide" {
            $h = Hwnd $c.hwnd
            if (-not [AfosOffice]::IsDocked($h)) { return [ordered]@{ ok = $false; gone = $true; error = "not a docked browser window" } }
            return [ordered]@{ ok = [AfosOffice]::Hide($h) }
        }
        "dockshow" {
            $h = Hwnd $c.hwnd
            if (-not [AfosOffice]::IsDocked($h)) { return [ordered]@{ ok = $false; gone = $true; error = "not a docked browser window" } }
            return [ordered]@{ ok = [AfosOffice]::Show($h) }
        }
        "docked" { return [ordered]@{ ok = $true; windows = @([AfosOffice]::Docked()) } }
        "front" { return [ordered]@{ ok = [AfosOffice]::Front((Hwnd $c.hwnd)) } }
        default { return [ordered]@{ ok = $false; error = "unknown command" } }
    }
}
while ($null -ne ($line = [Console]::In.ReadLine())) {
    try { $r = Run ($line | ConvertFrom-Json) } catch { $r = [ordered]@{ ok = $false; error = "$($_.Exception.Message)" } }
    [Console]::Out.WriteLine(($r | ConvertTo-Json -Compress -Depth 5))
    [Console]::Out.Flush()
}

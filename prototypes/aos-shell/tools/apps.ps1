# apps.ps1 -IconDir <dir> — the Windows taskbar and Start menu as JSON for aos-shell (UN-062/063).
# Pinned taskbar shortcuts, every Start-menu shortcut, and the windows that are open now; each with its icon written as
# a PNG into IconDir (named by a hash of the file it came from, so a second run reuses it). Then the tray entries, the
# paths of running programs and the network's profile name (see below). Read-only: launches nothing.
param([string]$IconDir = "$env:TEMP\aos-icons")
$ErrorActionPreference = "SilentlyContinue"
Add-Type -AssemblyName System.Drawing
New-Item -ItemType Directory -Force -Path $IconDir | Out-Null
$sh = New-Object -ComObject WScript.Shell
$sha = [System.Security.Cryptography.SHA1]::Create()

function Icon($path) {
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return "" }
    $h = ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($path.ToLower())) | % { $_.ToString("x2") }) -join ""
    $h = $h.Substring(0, 16)
    $f = Join-Path $IconDir "$h.png"
    if (-not (Test-Path -LiteralPath $f)) {
        $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($path)
        if (-not $ico) { return "" }
        $ico.ToBitmap().Save($f, [System.Drawing.Imaging.ImageFormat]::Png)
    }
    return $h
}

function Lnk($file, $group, $folder) {
    $l = $sh.CreateShortcut($file.FullName)
    $src = if ($l.TargetPath -and (Test-Path -LiteralPath $l.TargetPath)) { $l.TargetPath } else { $file.FullName }
    if ($l.IconLocation -and $l.IconLocation -notmatch '^,') {
        $loc = ($l.IconLocation -split ',')[0]
        if ($loc -and (Test-Path -LiteralPath $loc) -and $loc -notmatch '\.ico$') { $src = $loc }
    }
    [pscustomobject]@{ group = $group; name = $file.BaseName; lnk = $file.FullName; target = $l.TargetPath;
                       folder = $folder; icon = (Icon $src) }
}

$out = @()
$pin = "$env:APPDATA\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar"
$out += Get-ChildItem -LiteralPath $pin -Filter *.lnk | % { Lnk $_ "pinned" "" }
foreach ($root in @("$env:ProgramData\Microsoft\Windows\Start Menu\Programs", "$env:APPDATA\Microsoft\Windows\Start Menu\Programs")) {
    $out += Get-ChildItem -LiteralPath $root -Recurse -Filter *.lnk |
        ? { $_.BaseName -notmatch 'uninstall|deinstall|readme|help$' } |
        % { Lnk $_ "start" ($_.DirectoryName.Substring($root.Length).Trim('\')) }
}
$skip = 'ApplicationFrameHost|TextInputHost|SystemSettings|ShellExperienceHost|StartMenuExperienceHost|SearchHost|LockApp'
$out += Get-Process | ? { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -and $_.ProcessName -notmatch $skip } | % {
    [pscustomobject]@{ group = "running"; name = $_.ProcessName; pid = $_.Id; title = $_.MainWindowTitle;
                       target = $_.Path; icon = (Icon $_.Path) }
}
# The notification area (UN-066): Windows 11 keeps every tray icon it has seen, with a PNG snapshot and IsPromoted (1 =
# on the taskbar, else behind "^"). Every entry goes out with the paths of the programs that run now; aos/apps.py keeps
# one icon per running program and splits bar and overflow (tray_split). Same hash naming as the icons above.
# ExecutablePath is stored with known-folder GUIDs ({6D809377-…}\VideoLAN\…); the common ones are resolved here.
$known = @{ "{6D809377-6AF0-444B-8957-A3773F02200E}" = $env:ProgramW6432; "{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}" = ${env:ProgramFiles(x86)};
    "{905E63B6-C1BF-494E-B29C-65B732D3D21A}" = $env:ProgramFiles; "{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}" = [Environment]::GetFolderPath("System");
    "{D65231B0-B2F1-4857-A4CE-A8E7C6EA7D27}" = [Environment]::GetFolderPath("SystemX86"); "{F38BF404-1D43-42F2-9305-67DE0B28FC23}" = $env:windir;
    "{F1B32785-6FBA-4FCF-9D55-7B8E7F157091}" = $env:LOCALAPPDATA; "{3EB685DB-65F9-4CF6-A03A-E3EF65729F3D}" = $env:APPDATA;
    "{62AB5D82-FDC1-4DC3-A9DD-070D1D495D97}" = $env:ProgramData; "{5E6C858F-0E22-4760-9AFE-EA3317B67173}" = $env:USERPROFILE }
$out += Get-ChildItem "HKCU:\Control Panel\NotifyIconSettings" | ForEach-Object { Get-ItemProperty $_.PSPath } |
    Where-Object { $_.ExecutablePath } | ForEach-Object {
        $exe = $_.ExecutablePath
        if ($exe -match '^(\{[0-9A-Fa-f-]{36}\})(\\.*)$' -and $known[$Matches[1].ToUpper()]) { $exe = $known[$Matches[1].ToUpper()] + $Matches[2] }
        $tip = if ($_.InitialTooltip) { $_.InitialTooltip.Trim() } else { "" }
        $icon = ""
        if ($_.IconSnapshot) {
            $k = ($_.ExecutablePath + "|" + $tip + "|" + $_.PSChildName).ToLower()
            $h = (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("tray|" + $k)) | % { $_.ToString("x2") }) -join "").Substring(0, 16)
            [IO.File]::WriteAllBytes((Join-Path $IconDir "$h.png"), [byte[]]$_.IconSnapshot)
            $icon = $h
        }
        [pscustomobject]@{ group = "tray"; name = $tip; exe = $exe; promoted = ($_.IsPromoted -eq 1); icon = $icon; key = $_.PSChildName }
    }
# This script's own PowerShell is not a running program: a tray entry of powershell.exe must find ANOTHER one.
$out += Get-Process | Where-Object { $_.Path -and $_.Id -ne $PID } | ForEach-Object { $_.Path } | Sort-Object -Unique |
    ForEach-Object { [pscustomobject]@{ group = "proc"; exe = $_ } }
$net = Get-NetConnectionProfile | Select-Object -First 1
if ($net -and $net.Name) { $out += [pscustomobject]@{ group = "net"; name = $net.Name } }
$out | ConvertTo-Json -Depth 3 -Compress

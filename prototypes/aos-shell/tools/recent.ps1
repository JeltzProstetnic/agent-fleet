# recent.ps1 — the user's Windows "Recent Items" (the .lnk files Explorer keeps), newest first, as JSON.
# Read-only. Called by aos-shell (aos/recent.py) through powershell.exe from a /mnt cwd.
param([int]$Limit = 60)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$shell = New-Object -ComObject WScript.Shell
$dir = Join-Path $env:APPDATA 'Microsoft\Windows\Recent'
$out = @()
Get-ChildItem -Path $dir -Filter *.lnk -File -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First ($Limit * 2) | ForEach-Object {
        try {
            $t = $shell.CreateShortcut($_.FullName).TargetPath
            if ($t -and (Test-Path -LiteralPath $t)) {
                $out += [pscustomobject]@{
                    target = $t
                    folder = [bool](Test-Path -LiteralPath $t -PathType Container)
                    when   = $_.LastWriteTime.ToUniversalTime().ToString('o')
                }
            }
        } catch { }
    }
$out | Select-Object -First $Limit | ConvertTo-Json -Compress

# tray-click.ps1 -Tip <tooltip> -Exe <program path> — click a tray icon for aos-shell's taskbar mirror (UN-066).
# Finds the real button in the Windows notification area through UI Automation (by its tooltip, else the program's
# name) and invokes it, which is a left click; when no button is found it starts the program, which brings a running
# single-instance app forward. Called with an id the shell resolved itself — never with a path from the browser.
param([string]$Tip = "", [string]$Exe = "")
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$root = [System.Windows.Automation.AutomationElement]::RootElement
$cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ClassNameProperty, "Shell_TrayWnd")
$bar = $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $cond)
$name = [IO.Path]::GetFileNameWithoutExtension($Exe)
$want = @($Tip, $name) | Where-Object { $_ }
if ($bar) {
    $buttons = $bar.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::Button)))
    foreach ($w in $want) {
        foreach ($b in $buttons) {
            if ($b.Current.Name -and $b.Current.Name -like "*$w*") {
                $p = $null
                if ($b.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$p)) { $p.Invoke(); "invoked: $($b.Current.Name)"; exit 0 }
            }
        }
    }
}
if ($Exe -and (Test-Path -LiteralPath $Exe)) { Start-Process -FilePath $Exe; "started: $name"; exit 0 }
"not found: $Tip"; exit 1

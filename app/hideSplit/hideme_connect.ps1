$ErrorActionPreference = 'SilentlyContinue'
$logPath = 'C:\ProgramData\hideSplit\hideme_connect.log'
function L($m) { Add-Content -Path $logPath -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $m) }

function Ensure-Split {
    $hb = 'C:\ProgramData\hideSplit\split_heartbeat.txt'
    if (Test-Path $hb) {
        $age = ((Get-Date) - (Get-Item $hb).LastWriteTime).TotalSeconds
        if ($age -lt 90) { return }
    }
    Start-Process 'C:\Windows\System32\wscript.exe' -ArgumentList '//nologo','C:\ProgramData\hideSplit\run_split.vbs' -WindowStyle Hidden
    L 'split_tunnel started (heartbeat stale or missing)'
}
Ensure-Split
L '--- connect helper start ---'
$exe = 'C:\Program Files\hidemy.name VPN 3.0\hidemy.name VPN 3.0.exe'
$proc = Get-Process -Name 'hidemy.name VPN 3.0' | Select-Object -First 1
if (-not $proc) {
    Start-Process $exe
    L 'app started'
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Seconds 2
        $proc = Get-Process -Name 'hidemy.name VPN 3.0' | Select-Object -First 1
        if ($proc -and $proc.MainWindowHandle -ne 0) { break }
    }
}
if (-not $proc) { L 'app not running, abort'; exit }
L ('app pid=' + $proc.Id + ' hwnd=' + $proc.MainWindowHandle)

function TapUp {
    $a = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -eq 'TAP-Windows Adapter V9' } | Select-Object -First 1
    if (-not $a -or $a.Status -ne 'Up') { return $false }
    $ip = (Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).IPAddress
    if ($ip -and $ip -notlike '169.254.*') { return $true }
    return $false
}

# wait for the app to settle and for possible built-in autoconnect
for ($i = 0; $i -lt 15; $i++) {
    if (TapUp) { L 'tunnel already up (built-in autoconnect), done'; exit }
    Start-Sleep -Seconds 2
}

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]

$root = $null
for ($i = 0; $i -lt 15; $i++) {
    $proc.Refresh()
    if ($proc.MainWindowHandle -ne 0) { $root = $AE::FromHandle($proc.MainWindowHandle); if ($root) { break } }
    Start-Sleep -Seconds 2
}
if (-not $root) { L 'no window, abort'; exit }

$btn = $null
for ($i = 0; $i -lt 15; $i++) {
    $btn = $root.FindFirst($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($AE::AutomationIdProperty, 'PART_Button')))
    if ($btn -and $btn.Current.IsEnabled) { break }
    Start-Sleep -Milliseconds 1500
}
if (-not $btn) { L 'PART_Button not found, abort'; exit }
L ('button name length=' + $btn.Current.Name.Length + ' enabled=' + $btn.Current.IsEnabled)

if (TapUp) { L 'tunnel up before click, done'; exit }

try {
    $btn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    L 'clicked main button'
} catch {
    L ('click failed: ' + $_.Exception.Message)
    exit
}

for ($i = 0; $i -lt 45; $i++) {
    Start-Sleep -Seconds 2
    if (TapUp) { L 'tunnel up'; exit }
}
L 'tunnel did NOT come up'

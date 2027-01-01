#Requires -Version 5.1
$ErrorActionPreference = 'Continue'

$dst    = 'C:\ProgramData\hideSplit'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

function Step($m) { Write-Host ''; Write-Host ('>> ' + $m) -ForegroundColor Cyan }

Step 'Остановка задач и процессов'
foreach ($t in 'hide.me VPN autostart','hide.me VPN watchdog','hide.me VPN update') {
    if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $t -Confirm:$false; Write-Host ('Удалена задача: ' + $t) }
}
Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" |
    Where-Object { $_.CommandLine -match 'hideSplit' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process -Name 'ciadpi','byedpi_helper','discord_start' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

Step 'Удаление маршрутов'
foreach ($f in 'media_ips.txt','afk_ips.txt','telegram_routes.txt','youtube_routes.txt') {
    $p = Join-Path $dst $f
    if (Test-Path $p) {
        Get-Content $p | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+(/\d+)?$' } | ForEach-Object {
            $prefix = if ($_ -match '/') { $_ } else { "$_/32" }
            Remove-NetRoute -DestinationPrefix $prefix -Confirm:$false -ErrorAction SilentlyContinue
        }
    }
}

Step 'Удаление автозапуска и файлов'
Remove-ItemProperty -Path $runKey -Name 'hideSplit Discord' -ErrorAction SilentlyContinue
if (Test-Path $dst) { Remove-Item $dst -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host 'Готово. Приложение hide.me VPN 3.0 не удалялось.'


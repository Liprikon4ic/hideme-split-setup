#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

$src    = Join-Path $PSScriptRoot 'app'
$dst    = 'C:\ProgramData\hideSplit'
$hideme = @('C:\Program Files\hidemy.name VPN 3.0\hidemy.name VPN 3.0.exe',
            'C:\Program Files (x86)\hidemy.name VPN 3.0\hidemy.name VPN 3.0.exe')
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

function Step($m) { Write-Host ''; Write-Host ('>> ' + $m) -ForegroundColor Cyan }

Step 'Проверка системы'
if ([Environment]::OSVersion.Version.Major -lt 10) { throw 'Нужна Windows 10 или 11.' }

$exe = $hideme | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $exe) {
    throw 'Не найден hide.me VPN 3.0 (hidemy.name VPN 3.0). Сначала установите клиент hide.me 3.0 с TAP-адаптером, войдите в аккаунт и запустите установку снова.'
}
Write-Host ('hide.me найден: ' + $exe)

$user = (Get-CimInstance Win32_ComputerSystem).UserName
if (-not $user) { throw 'Не удалось определить текущего пользователя.' }
Write-Host ('Пользователь: ' + $user)

Step 'Остановка старой версии (если была)'
foreach ($t in 'hide.me VPN autostart','hide.me VPN watchdog','hide.me VPN update') {
    if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $t -Confirm:$false }
}
Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" |
    Where-Object { $_.CommandLine -match 'hideSplit' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process -Name 'ciadpi','byedpi_helper','discord_start' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

Step 'Копирование файлов'
New-Item -ItemType Directory -Force $dst | Out-Null
Copy-Item (Join-Path $src 'hideSplit\*') $dst -Force
$byedpi = Join-Path $dst 'byedpi'
New-Item -ItemType Directory -Force $byedpi | Out-Null
Copy-Item (Join-Path $src 'byedpi\*') $byedpi -Force
Get-ChildItem $dst -Recurse -File | Unblock-File
Write-Host ('Установлено в ' + $dst)

Step 'Задачи планировщика'
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest

$act1 = New-ScheduledTaskAction -Execute 'C:\Windows\System32\wscript.exe' -Argument ('//nologo "' + (Join-Path $dst 'run_hidden.vbs') + '"')
$trg1 = New-ScheduledTaskTrigger -AtLogOn -User $user
$trg1.Delay = 'PT20S'
$set1 = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable -Hidden
Register-ScheduledTask -TaskName 'hide.me VPN autostart' -Action $act1 -Trigger $trg1 -Principal $principal -Settings $set1 -Description 'Запуск hide.me VPN при входе в систему (без окон).' -Force | Out-Null

$act2 = New-ScheduledTaskAction -Execute 'C:\Windows\System32\wscript.exe' -Argument ('//nologo "' + (Join-Path $dst 'run_hidden.vbs') + '"')
$trg2 = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) -RepetitionInterval (New-TimeSpan -Minutes 10) -RepetitionDuration (New-TimeSpan -Days 3650)
$set2 = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -MultipleInstances IgnoreNew -StartWhenAvailable -Hidden
Register-ScheduledTask -TaskName 'hide.me VPN watchdog' -Action $act2 -Trigger $trg2 -Principal $principal -Settings $set2 -Description 'Каждые 10 мин: поднять туннель hide.me, если он упал.' -Force | Out-Null
$act3 = New-ScheduledTaskAction -Execute 'C:\Windows\System32\wscript.exe' -Argument ('//nologo "' + (Join-Path $dst 'run_update.vbs') + '"')
$trg3a = New-ScheduledTaskTrigger -AtLogOn -User $user
$trg3a.Delay = 'PT2M'
$trg3b = New-ScheduledTaskTrigger -Daily -At '12:00'
$set3 = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew -StartWhenAvailable -Hidden
Register-ScheduledTask -TaskName 'hide.me VPN update' -Action $act3 -Trigger @($trg3a,$trg3b) -Principal $principal -Settings $set3 -Description 'Проверка обновлений сборки на GitHub (без окон).' -Force | Out-Null
Write-Host 'Задачи зарегистрированы'

Step 'Автозапуск Discord (через ByeDPI)'
Set-ItemProperty -Path $runKey -Name 'hideSplit Discord' -Value ('wscript.exe //nologo "' + (Join-Path $dst 'run_discord.vbs') + '"')
Write-Host 'Запись в автозапуске создана'

Step 'Готово'
Write-Host 'Перезагрузите компьютер или войдите в систему заново.'
Write-Host 'Туннель поднимется автоматически через ~20 секунд после входа.'
Write-Host 'Подробности и проверка: см. README.txt'

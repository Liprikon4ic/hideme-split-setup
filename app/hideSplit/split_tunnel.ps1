$ErrorActionPreference = 'SilentlyContinue'

$dir        = 'C:\ProgramData\hideSplit'
$logPath    = Join-Path $dir 'split.log'
$statePath  = Join-Path $dir 'media_ips.txt'
$afkState   = Join-Path $dir 'afk_ips.txt'
$tgState    = Join-Path $dir 'telegram_routes.txt'
$ytState    = Join-Path $dir 'youtube_routes.txt'
$heartbeat  = Join-Path $dir 'split_heartbeat.txt'
$ovpnLog    = (Get-ChildItem 'C:\ProgramData\hidemy.name VPN 3.0' -Recurse -Filter 'OpenVPN.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName)
$discordLog = Join-Path $env:APPDATA 'discord\logs\renderer_js.log'

# Подсети Telegram (DC + инфраструктура) — через VPN
$staticRoutes = @(
  '91.108.4.0/22',
  '91.108.8.0/22',
  '91.108.12.0/22',
  '91.108.16.0/22',
  '91.108.20.0/22',
  '91.108.56.0/22',
  '149.154.160.0/20',
  '185.76.151.0/24',
  '194.221.250.50/32'
)

# Подсети Google/YouTube — через VPN (иначе провайдер душит видеопоток)
$youtubeRoutes = @(
  # GGC-узлы Google, на которые отдаётся видео при нашем VPN-IP
  '87.245.0.0/16',
  '64.233.160.0/19',
  '66.102.0.0/20',
  '72.14.192.0/18',
  '74.125.0.0/16',
  '108.177.0.0/16',
  '142.250.0.0/15',
  '172.217.0.0/16',
  '172.253.0.0/16',
  '173.194.0.0/16',
  '192.178.0.0/15',
  '208.65.152.0/22',
  '209.85.128.0/17',
  '216.58.0.0/16',
  '216.239.32.0/19'
)

$afkHosts = @(
  'igame-cdn-second.farlightgames.com',
  'igame-cdn-first.farlightgames.com'
)

function Write-Log($msg) {
  $line = "{0}  {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg
  Add-Content -Path $logPath -Value $line -Encoding UTF8
  $f = Get-Item $logPath -ErrorAction SilentlyContinue
  if ($f -and $f.Length -gt 300KB) {
    Get-Content $logPath | Select-Object -Last 400 | Set-Content $logPath -Encoding UTF8
  }
}

function Get-TapInfo {
  $tap = Get-NetAdapter -ErrorAction SilentlyContinue |
    Where-Object { $_.InterfaceDescription -eq 'TAP-Windows Adapter V9' -and $_.Status -eq 'Up' } |
    Select-Object -First 1
  if (-not $tap) { return $null }
  $ip = Get-NetIPAddress -InterfaceIndex $tap.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $ip) { return $null }

  $gw = $null
  $m = Select-String -Path $ovpnLog -Pattern 'route-gateway ([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)' -ErrorAction SilentlyContinue | Select-Object -Last 1
  if ($m) { $gw = $m.Matches[0].Groups[1].Value }
  if (-not $gw) {
    $r = Get-NetRoute -DestinationPrefix '0.0.0.0/1' -ErrorAction SilentlyContinue |
      Where-Object { $_.InterfaceIndex -eq $tap.ifIndex } | Select-Object -First 1
    if ($r) { $gw = $r.NextHop }
  }
  if (-not $gw) { $gw = '10.111.192.1' }

  return [PSCustomObject]@{ IfIndex = $tap.ifIndex; IP = $ip.IPAddress; Gateway = $gw }
}

function Get-DiscordMediaIps {
  if (-not (Test-Path $discordLog)) { return @() }
  $lines = Get-Content $discordLog -Tail 3000 -Encoding UTF8 -ErrorAction SilentlyContinue
  $ips = foreach ($l in $lines) {
    if ($l -match '(Creating connection to|RTC connected to media server:) ([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+):[0-9]+') { $matches[2] }
  }
  return @($ips | Select-Object -Last 40 -Unique)
}

function Update-DiscordVoiceRoutes($ifIdx, $gw) {
  $tracked = @()
  if (Test-Path $statePath) { $tracked = @(Get-Content $statePath -ErrorAction SilentlyContinue | Where-Object { $_ -match '^(104\.29\.|35\.217\.|66\.22\.|162\.159\.)' }) }
  $media  = @($tracked + (Get-DiscordMediaIps) | Select-Object -Unique | Select-Object -Last 20)
  $wanted = @()
  foreach ($ip in $media) {
    $route = Get-NetRoute -DestinationPrefix "$ip/32" -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $ifIdx }
    if ($route -and $route.NextHop -eq $gw) {
      $wanted += $ip
    }
    else {
      if ($route) { Remove-NetRoute -DestinationPrefix "$ip/32" -Confirm:$false -ErrorAction SilentlyContinue }
      $null = New-NetRoute -DestinationPrefix "$ip/32" -InterfaceIndex $ifIdx -NextHop $gw -RouteMetric 1 -ErrorAction SilentlyContinue
      if ($?) { Write-Log "added discord voice route $ip -> $gw" }
      $wanted += $ip
    }
  }
  Set-Content -Path $statePath -Value ($wanted -join "`r`n") -Encoding UTF8
}

$lastState = ''
$lastLink = ''

# Полная сверка маршрутов — раз в 15 с; снятие half-default маршрутов OpenVPN — каждую секунду,
# чтобы окно «полного туннеля» после переподключения VPN сократить до ~1 с.
$fullInterval = 15
$pollMs       = 1000
$lastFull     = [datetime]::MinValue
$lastFastKey  = ''
$tapIfCache   = @{}
$lastTapIf    = $null
$lastTapGw    = $null
$lastMediaIds = ''

function Get-FastTap {
  # Быстрое определение TAP через .NET (без CIM): ~10-20 мс
  foreach ($ni in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
    if ($ni.Description -eq 'TAP-Windows Adapter V9' -and $ni.OperationalStatus -eq 'Up') {
      $ip = ($ni.GetIPProperties().UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1).Address.IPAddressToString
      return [PSCustomObject]@{ Name = $ni.Name; IP = $ip }
    }
  }
  return $null
}

# один экземпляр watchdog-а
try { $mutex = New-Object System.Threading.Mutex($false, 'Local\hideSplitTunnel') } catch { exit }
if (-not $mutex.WaitOne(0)) { exit }

$helperExe = Join-Path $dir 'byedpi\byedpi_helper.exe'
$lastHelperCheck = (Get-Date).AddSeconds(-60)

while ($true) {
  Set-Content -Path $heartbeat -Value (Get-Date -Format 'o') -Encoding ASCII

  if (((Get-Date) - $lastHelperCheck).TotalSeconds -ge 20) {
    $lastHelperCheck = Get-Date
    if ((Test-Path $helperExe) -and -not (Get-NetTCPConnection -LocalPort 1081 -State Listen -ErrorAction SilentlyContinue)) {
      Start-Process -FilePath $helperExe -WorkingDirectory (Split-Path $helperExe) -WindowStyle Hidden
      Write-Log 'byedpi_helper not listening on 1081, restarted'
    }
  }

  # ---------- быстрый цикл: сразу снимаем half-default маршруты OpenVPN ----------
  $fastTap = Get-FastTap
  if ($fastTap) {
    if (-not $tapIfCache.ContainsKey($fastTap.Name)) {
      $ad = Get-NetAdapter -Name $fastTap.Name -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($ad) { $tapIfCache[$fastTap.Name] = $ad.ifIndex }
    }
    $tapIfIdx = $tapIfCache[$fastTap.Name]
    if ($tapIfIdx) {
      foreach ($pfx in @('0.0.0.0/1', '128.0.0.0/1')) {
        $half = Get-NetRoute -DestinationPrefix $pfx -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $tapIfIdx }
        if ($half) {
          $half | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
          Write-Log "removed default route $pfx (VPN)"
        }
      }
    }
  }

  $fastKey = if ($fastTap) { $fastTap.Name + '|' + $fastTap.IP } else { 'down' }
  $fullDue = ((Get-Date) - $lastFull).TotalSeconds -ge $fullInterval
  if ($fastKey -eq $lastFastKey -and -not $fullDue) {
    if ($fastTap -and $lastTapIf) {
      $mediaIds = (Get-DiscordMediaIps) -join ','
      if ($mediaIds -ne $lastMediaIds) {
        $lastMediaIds = $mediaIds
        Update-DiscordVoiceRoutes $lastTapIf $lastTapGw
      }
    }
    Start-Sleep -Milliseconds $pollMs
    continue
  }
  # TAP поднялся/опустился/сменил IP или подошло время плановой сверки — делаем полный проход сразу
  $lastFastKey = $fastKey
  $lastFull = Get-Date

  $tap = Get-TapInfo

  if (-not $tap) {
    foreach ($sf in @($statePath, $afkState)) {
      if (Test-Path $sf) {
        $list = @(Get-Content $sf -ErrorAction SilentlyContinue | Where-Object { $_ -match '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' })
        foreach ($ip in $list) { Remove-NetRoute -DestinationPrefix "$ip/32" -Confirm:$false -ErrorAction SilentlyContinue }
        if ($list.Count -gt 0) { Set-Content -Path $sf -Value '' -Encoding UTF8 }
      }
    }
    $tgTracked = @()
    if (Test-Path $tgState) { $tgTracked = @(Get-Content $tgState -ErrorAction SilentlyContinue | Where-Object { $_ -match '/' }) }
    foreach ($p in $tgTracked) {
      Remove-NetRoute -DestinationPrefix $p -Confirm:$false -ErrorAction SilentlyContinue
    }
    if ($tgTracked.Count -gt 0) {
      Set-Content -Path $tgState -Value '' -Encoding UTF8
      Write-Log "TAP down: removed $($tgTracked.Count) static route(s)"
    }
    $ytTracked = @()
    if (Test-Path $ytState) { $ytTracked = @(Get-Content $ytState -ErrorAction SilentlyContinue | Where-Object { $_ -match '/' }) }
    foreach ($p in $ytTracked) {
      Remove-NetRoute -DestinationPrefix $p -Confirm:$false -ErrorAction SilentlyContinue
    }
    if ($ytTracked.Count -gt 0) {
      Set-Content -Path $ytState -Value '' -Encoding UTF8
      Write-Log "TAP down: removed $($ytTracked.Count) YouTube route(s)"
    }
    $lastState = 'down'
    $lastTapIf = $null
    continue
  }

  # ---------- 0. Приоритет интерфейсов: Ethernet всегда главный ----------
  # Физический адаптер = тот, у которого есть обычный маршрут по умолчанию (не TAP)
  $ethRoute = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Where-Object { $_.InterfaceIndex -ne $tap.IfIndex } | Sort-Object RouteMetric | Select-Object -First 1
  $ethIf = $null
  if ($ethRoute) { $ethIf = Get-NetIPInterface -InterfaceIndex $ethRoute.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue }

  if ($ethIf -and $ethIf.InterfaceMetric -ne 10) {
    Set-NetIPInterface -InterfaceIndex $ethIf.InterfaceIndex -AddressFamily IPv4 -InterfaceMetric 10 -ErrorAction SilentlyContinue
    Write-Log "set $($ethIf.InterfaceAlias) InterfaceMetric=10"
  }
  $tapIf = Get-NetIPInterface -InterfaceIndex $tap.IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
  if ($tapIf -and $tapIf.InterfaceMetric -lt 200) {
    Set-NetIPInterface -InterfaceIndex $tap.IfIndex -AddressFamily IPv4 -InterfaceMetric 500 -ErrorAction SilentlyContinue
    ipconfig.exe /flushdns | Out-Null
    Write-Log 'set TAP InterfaceMetric=500'
  }

  # ---------- 1. Убираем дефолтные маршруты VPN (полный туннель -> split) ----------
  $def1 = Get-NetRoute -DestinationPrefix '0.0.0.0/1' -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $tap.IfIndex }
  $def2 = Get-NetRoute -DestinationPrefix '128.0.0.0/1' -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $tap.IfIndex }
  if ($def1) {
    Remove-NetRoute -DestinationPrefix '0.0.0.0/1' -InterfaceIndex $tap.IfIndex -Confirm:$false -ErrorAction SilentlyContinue
    Write-Log 'removed default route 0.0.0.0/1 (VPN)'
  }
  if ($def2) {
    Remove-NetRoute -DestinationPrefix '128.0.0.0/1' -InterfaceIndex $tap.IfIndex -Confirm:$false -ErrorAction SilentlyContinue
    Write-Log 'removed default route 128.0.0.0/1 (VPN)'
  }

  # ---------- 2. Маршруты для медиасерверов голоса Discord ----------
  $lastTapIf = $tap.IfIndex
  $lastTapGw = $tap.Gateway
  Update-DiscordVoiceRoutes $tap.IfIndex $tap.Gateway
  $lastMediaIds = (Get-DiscordMediaIps) -join ','

  # ---------- 3. Маршруты CDN для AFK Journey (ТОЛЬКО пока запущена AFK Journey.exe) ----------
  $afkRunning = Get-Process 'AFK Journey' -ErrorAction SilentlyContinue
  $afkTracked = @()
  if (Test-Path $afkState) { $afkTracked = @(Get-Content $afkState -ErrorAction SilentlyContinue | Where-Object { $_ -match '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' }) }
  if ($afkRunning) {
    $afkIps = @('34.126.227.28','23.73.2.89','23.73.2.95')
    foreach ($h in $afkHosts) {
      $dns = Resolve-DnsName $h -Type A -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress }
      if ($dns) { $afkIps += $dns.IPAddress }
    }
    $afkWanted = @($afkTracked + $afkIps | Select-Object -Unique | Select-Object -Last 12)
    foreach ($ip in $afkWanted) {
      $route = Get-NetRoute -DestinationPrefix "$ip/32" -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $tap.IfIndex }
      if (-not ($route -and $route.NextHop -eq $tap.Gateway)) {
        if ($route) { Remove-NetRoute -DestinationPrefix "$ip/32" -Confirm:$false -ErrorAction SilentlyContinue }
        $null = New-NetRoute -DestinationPrefix "$ip/32" -InterfaceIndex $tap.IfIndex -NextHop $tap.Gateway -RouteMetric 1 -ErrorAction SilentlyContinue
        if ($?) { Write-Log "added AFK CDN route $ip -> $($tap.Gateway)" }
      }
    }
    Set-Content -Path $afkState -Value ($afkWanted -join "`r`n") -Encoding UTF8
  }
  elseif ($afkTracked.Count -gt 0) {
    foreach ($ip in $afkTracked) {
      Remove-NetRoute -DestinationPrefix "$ip/32" -Confirm:$false -ErrorAction SilentlyContinue
    }
    Set-Content -Path $afkState -Value '' -Encoding UTF8
    Write-Log "AFK Journey closed: cleaned $($afkTracked.Count) AFK CDN route(s)"
  }

  # ---------- 4. Маршруты Telegram ----------
  foreach ($p in $staticRoutes) {
    $route = Get-NetRoute -DestinationPrefix $p -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $tap.IfIndex }
    if (-not ($route -and $route.NextHop -eq $tap.Gateway)) {
      if ($route) { Remove-NetRoute -DestinationPrefix $p -Confirm:$false -ErrorAction SilentlyContinue }
      $null = New-NetRoute -DestinationPrefix $p -InterfaceIndex $tap.IfIndex -NextHop $tap.Gateway -RouteMetric 1 -ErrorAction SilentlyContinue
      if ($?) { Write-Log "added telegram route $p -> $($tap.Gateway)" }
    }
  }
  Set-Content -Path $tgState -Value ($staticRoutes -join "`r`n") -Encoding UTF8

  # ---------- 5. Маршруты Google/YouTube ----------
  foreach ($p in $youtubeRoutes) {
    $route = Get-NetRoute -DestinationPrefix $p -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $tap.IfIndex }
    if (-not ($route -and $route.NextHop -eq $tap.Gateway)) {
      if ($route) { Remove-NetRoute -DestinationPrefix $p -Confirm:$false -ErrorAction SilentlyContinue }
      $null = New-NetRoute -DestinationPrefix $p -InterfaceIndex $tap.IfIndex -NextHop $tap.Gateway -RouteMetric 1 -ErrorAction SilentlyContinue
      if ($?) { Write-Log "added youtube route $p -> $($tap.Gateway)" }
    }
  }
  Set-Content -Path $ytState -Value ($youtubeRoutes -join "`r`n") -Encoding UTF8

  if ($lastState -ne 'up') { Write-Log "TAP up: ip=$($tap.IP) gw=$($tap.Gateway) if=$($tap.IfIndex)" }
  $lastState = 'up'
}

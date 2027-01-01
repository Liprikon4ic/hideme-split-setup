param(
  [string]$Root = 'C:\ProgramData\hideSplit',
  [string]$Manifest = 'https://raw.githubusercontent.com/Liprikon4ic/hideme-split-setup/main/version.json',
  [switch]$NoRestart
)
$ErrorActionPreference = 'Stop'
$log     = Join-Path $Root 'update.log'
$verFile = Join-Path $Root 'version.txt'
$keep    = @('media_ips.txt','afk_ips.txt','telegram_routes.txt','youtube_routes.txt','porn_routes.txt')

function Log($m) { Add-Content -Path $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $m) -Encoding ASCII }
function FileHash($p) { if (Test-Path $p) { (Get-FileHash $p -Algorithm SHA256).Hash } else { '' } }

New-Item -ItemType Directory -Force $Root | Out-Null
if ((Test-Path $log) -and (Get-Item $log).Length -gt 512KB) { Remove-Item $log -Force }

$mutex = New-Object System.Threading.Mutex($false, 'Local\hideSplitUpdate')
if (-not $mutex.WaitOne(0)) { exit }
try {
  try {
    $raw = (Invoke-WebRequest -Uri $Manifest -UseBasicParsing -TimeoutSec 30).Content
    $m = ([string]$raw).TrimStart([char]0xFEFF) | ConvertFrom-Json

    $local = '0.0.0'
    if (Test-Path $verFile) { $local = (Get-Content $verFile -Raw).Trim() }
    if ([version]$m.version -le [version]$local) { Log "up to date ($local)"; return }
    Log "new version $($m.version) (local $local), downloading"

    $tmp = Join-Path $env:TEMP ('hm_upd_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $tmp | Out-Null
    try {
      $zip = Join-Path $tmp 'pkg.zip'
      Invoke-WebRequest -Uri $m.zip -OutFile $zip -UseBasicParsing -TimeoutSec 300
      $h = (Get-FileHash $zip -Algorithm SHA256).Hash
      if ($h -ne $m.sha256.ToUpper()) { throw "sha256 mismatch: $h" }

      $x = Join-Path $tmp 'x'
      Expand-Archive -Path $zip -DestinationPath $x -Force
      $srcSplit = Join-Path $x 'app\hideSplit'
      $srcBye   = Join-Path $x 'app\byedpi'
      if (-not (Test-Path (Join-Path $srcSplit 'split_tunnel.ps1'))) { throw 'bad package layout' }

      $bakRoot = Join-Path $Root 'backup'
      $bak = Join-Path $bakRoot $local
      if (Test-Path $bak) { Remove-Item $bak -Recurse -Force }
      New-Item -ItemType Directory $bak -Force | Out-Null
      Get-ChildItem $Root -File | Copy-Item -Destination $bak
      if (Test-Path (Join-Path $Root 'byedpi')) { Copy-Item (Join-Path $Root 'byedpi') (Join-Path $bak 'byedpi') -Recurse -Force }
      Get-ChildItem $bakRoot -Directory | Sort-Object Name -Descending | Select-Object -Skip 3 | Remove-Item -Recurse -Force
      Log "backup saved to $bak"

      $changedSplit = $false
      $changedBye   = $false
      foreach ($f in Get-ChildItem $srcSplit -File) {
        if ($keep -contains $f.Name) { continue }
        $target = Join-Path $Root $f.Name
        if ((FileHash $f.FullName) -ne (FileHash $target)) {
          Copy-Item $f.FullName $target -Force
          Unblock-File $target
          if ($f.Name -eq 'split_tunnel.ps1') { $changedSplit = $true }
          Log "updated $($f.Name)"
        }
      }

      $byeDst = Join-Path $Root 'byedpi'
      New-Item -ItemType Directory $byeDst -Force | Out-Null
      foreach ($f in Get-ChildItem $srcBye -File) {
        $target = Join-Path $byeDst $f.Name
        if ((FileHash $f.FullName) -ne (FileHash $target)) {
          Copy-Item $f.FullName $target -Force
          Unblock-File $target
          $changedBye = $true
          Log "updated byedpi\$($f.Name)"
        }
      }

      if (-not $NoRestart) {
        if ($changedBye) {
          Get-Process -Name 'ciadpi','byedpi_helper','discord_start' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
          Start-Process 'C:\Windows\System32\wscript.exe' -ArgumentList '//nologo',(Join-Path $Root 'run_discord.vbs') -WindowStyle Hidden
          Log 'restarted ByeDPI stack'
        }
        if ($changedSplit) {
          Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
            Where-Object { $_.CommandLine -match 'split_tunnel\.ps1' } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
          Start-Process 'C:\Windows\System32\wscript.exe' -ArgumentList '//nologo',(Join-Path $Root 'run_split.vbs') -WindowStyle Hidden
          Log 'restarted split_tunnel'
        }
      }

      Set-Content -Path $verFile -Value $m.version -Encoding ASCII
      Log "updated $local -> $($m.version)"
    }
    finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
  }
  catch { Log ('error: ' + $_.Exception.Message) }
}
finally { $mutex.ReleaseMutex(); $mutex.Dispose() }

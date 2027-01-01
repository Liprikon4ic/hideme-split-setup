param(
  [Parameter(Mandatory = $true)][string]$Version,
  [string]$Source = 'C:\Users\tatan\Desktop\hideme-split-setup-for_dima',
  [string]$Repo = 'Liprikon4ic/hideme-split-setup',
  [switch]$DryRun
)
$ErrorActionPreference = 'Continue'
$gh = 'C:\Program Files\GitHub CLI\gh.exe'
$zipName = 'hideme-split-setup-for_dima.zip'
$work = Join-Path $env:TEMP ('hm_release_' + $Version)
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Step($m) { Write-Host ('>> ' + $m) }

if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "bad version format: $Version" }

Step 'check remote version'
$curJson = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((& $gh api "repos/$Repo/contents/version.json" --jq .content)))
$cur = ([string]$curJson).TrimStart([char]0xFEFF) | ConvertFrom-Json
if ([version]$Version -le [version]$cur.version) { throw "version $Version must be newer than remote $($cur.version)" }
& $gh api "repos/$Repo/releases/tags/v$Version" *> $null
if ($LASTEXITCODE -eq 0) { throw "release v$Version already exists" }

Step 'check scripts'
Get-ChildItem $Source -Recurse -Filter *.ps1 | ForEach-Object {
  $tok = $null; $err = $null
  [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tok, [ref]$err) | Out-Null
  if (@($err).Count -gt 0) { throw "parse error in $($_.Name)" }
}

Step 'build package'
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory $work | Out-Null
$stage = Join-Path $work 'stage'
Copy-Item $Source $stage -Recurse
Set-Content -Path (Join-Path $stage 'app\hideSplit\version.txt') -Value $Version -Encoding ASCII
$zip = Join-Path $work $zipName
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip, [System.IO.Compression.CompressionLevel]::Optimal, $false, [System.Text.Encoding]::UTF8)
$sha = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
Write-Host ('zip size=' + (Get-Item $zip).Length + ' sha256=' + $sha)

$manifest = [ordered]@{
  version = $Version
  zip     = "https://github.com/$Repo/releases/download/v$Version/$zipName"
  sha256  = $sha
} | ConvertTo-Json
$vjson = Join-Path $work 'version.json'
[IO.File]::WriteAllText($vjson, $manifest, $utf8)

if ($DryRun) { Step 'dry run: nothing published'; return }

Set-Content -Path (Join-Path $Source 'app\hideSplit\version.txt') -Value $Version -Encoding ASCII

function Put-RepoFile($rel, $localPath) {
  $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($localPath))
  $body = @{ message = "release $Version : $rel"; content = $b64 }
  $existing = & $gh api "repos/$Repo/contents/$rel" --jq .sha 2>$null
  if ($LASTEXITCODE -eq 0 -and $existing) { $body.sha = ($existing | Out-String).Trim() }
  $tmp = Join-Path $work 'putbody.json'
  [IO.File]::WriteAllText($tmp, ($body | ConvertTo-Json -Compress), $utf8)
  & $gh api --method PUT "repos/$Repo/contents/$rel" --input $tmp *> $null
  if ($LASTEXITCODE -ne 0) { throw "upload failed: $rel" }
  Write-Host ('  put ' + $rel)
}

Step 'create release'
& $gh release create "v$Version" $zip --repo $Repo --title "v$Version" --notes "Сборка без Pornhub, версия $Version." *> $null
if ($LASTEXITCODE -ne 0) { throw 'release create failed' }

Step 'upload repo files'
Get-ChildItem $stage -Recurse -File | Where-Object { $_.Name -ne 'version.json' } | ForEach-Object {
  $rel = $_.FullName.Substring($stage.Length + 1).Replace('\', '/')
  Put-RepoFile $rel $_.FullName
}

Step 'update version.json (last)'
Put-RepoFile 'version.json' $vjson

Step 'verify'
$check = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((& $gh api "repos/$Repo/contents/version.json" --jq .content)))
$ver = (([string]$check).TrimStart([char]0xFEFF) | ConvertFrom-Json).version
Write-Host ('remote version.json now: ' + $ver)
Write-Host "done: https://github.com/$Repo/releases/tag/v$Version"

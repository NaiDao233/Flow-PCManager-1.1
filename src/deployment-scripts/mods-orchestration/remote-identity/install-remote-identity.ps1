#requires -Version 5.1
# Preserve the shipped identity binaries; service lifecycle belongs to the parent installer.
[CmdletBinding()]
param(
  [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
  [string]$BasicServiceDir = 'C:\Program Files\Huawei\BasicService',
  [string]$StateDir = 'C:\ProgramData\HwPcMod\remote-identity'
)
$ErrorActionPreference = 'Stop'
$pf = Join-Path $PcManagerDir 'config\product_adapter\ProductFeature.xml'
if (-not (Test-Path -LiteralPath $PcManagerDir -PathType Container)) { throw 'PCManager directory missing' }
if (-not (Test-Path -LiteralPath $pf -PathType Leaf)) { throw 'ProductFeature.xml missing' }
$bytes = [IO.File]::ReadAllBytes($pf)
$hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191
$text = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
[xml]$xml = $text
$matches = [regex]::Matches($text, '(?s)<remotePowerOn>\s*<support>(.*?)</support>\s*</remotePowerOn>')
if ($matches.Count -ne 1) { throw 'Expected exactly one remotePowerOn/support section' }
$m = $matches[0]
$inside = $m.Groups[1].Value.Trim()
foreach ($model in @('HookeG','VanGoghH','VGHH-XX','HKFG-XX')) {
  if ($model -notin @($inside -split ';' | ForEach-Object { $_.Trim() })) { $inside = $inside.TrimEnd(';') + ';' + $model + ';' }
}
$text = $text.Substring(0,$m.Groups[1].Index) + $inside + $text.Substring($m.Groups[1].Index + $m.Groups[1].Length)
[xml]$validated = $text
$files = @(
  @{ path = (Join-Path $PcManagerDir 'version.dll'); name = 'PCManager.version.dll'; source = (Join-Path $PSScriptRoot 'version.dll') },
  @{ path = (Join-Path $PcManagerDir 'HwPcModHook.dll'); name = 'PCManager.HwPcModHook.dll'; source = (Join-Path $PSScriptRoot 'HwPcModHook.dll') },
  @{ path = $pf; name = 'ProductFeature.xml'; source = $null }
)
if (Test-Path -LiteralPath $BasicServiceDir -PathType Container) {
  $files += @{ path = (Join-Path $BasicServiceDir 'version.dll'); name = 'BasicService.version.dll'; source = (Join-Path $PSScriptRoot 'version.dll') }
} else { Write-Warning 'BasicService absent; optional identity target skipped.' }
foreach ($f in $files) {
  if ($f.source -and -not (Test-Path -LiteralPath $f.source -PathType Leaf)) { throw ('Identity payload missing: ' + $f.source) }
}
$statePath = Join-Path $StateDir 'state.json'
function New-IdentityState([string]$LegacyBackup) {
  $backup = Join-Path $StateDir ('backup-' + [guid]::NewGuid().ToString('N'))
  $null = New-Item -ItemType Directory -Path $backup
  $records = foreach ($f in $files) {
    $sourceFile = $null
    if ($LegacyBackup) {
      $candidate = Join-Path $LegacyBackup $f.name
      if (Test-Path -LiteralPath $candidate -PathType Leaf) { $sourceFile = $candidate }
    }
    if (-not $sourceFile -and (Test-Path -LiteralPath $f.path -PathType Leaf)) { $sourceFile = $f.path }
    $exists = $null -ne $sourceFile
    $hash = $null
    if ($exists) {
      $hash = (Get-FileHash -LiteralPath $sourceFile -Algorithm SHA256).Hash
      Copy-Item -LiteralPath $sourceFile -Destination (Join-Path $backup $f.name)
      if ((Get-FileHash -LiteralPath (Join-Path $backup $f.name) -Algorithm SHA256).Hash -ne $hash) { throw 'Backup hash mismatch' }
    }
    [ordered]@{ path = $f.path; name = $f.name; existed = $exists; sha256 = $hash }
  }
  $registry = foreach ($r in @(
    @{ path = 'HKLM:\SOFTWARE\Huawei\PCManager'; name = 'SetupType' },
    @{ path = 'HKCU:\Software\Huawei\PCManager\setting'; name = 'RemotePCStart' }
  )) {
    $key = Get-Item -LiteralPath $r.path -ErrorAction SilentlyContinue
    $exists = $null -ne $key -and $r.name -in $key.GetValueNames()
    [ordered]@{ path = $r.path; name = $r.name; keyExisted = ($null -ne $key); existed = $exists; kind = $(if ($exists) { $key.GetValueKind($r.name).ToString() } else { $null }); value = $(if ($exists) { $key.GetValue($r.name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } else { $null }) }
  }
  $state = [ordered]@{ schemaVersion = 2; pcManagerDir = [IO.Path]::GetFullPath($PcManagerDir); basicServiceDir = [IO.Path]::GetFullPath($BasicServiceDir); backup = $backup; files = @($records); registry = @($registry) }
  # Commit complete recovery information before the first target or registry write.
  $temp = Join-Path $StateDir ([guid]::NewGuid().ToString('N') + '.tmp')
  $state | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $temp -Encoding UTF8
  Move-Item -LiteralPath $temp -Destination $statePath -Force
  return $state
}
if (Test-Path -LiteralPath $statePath) {
  $st = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
  if ($st.schemaVersion -eq 2 -and $st.pcManagerDir -eq [IO.Path]::GetFullPath($PcManagerDir) -and $st.basicServiceDir -eq [IO.Path]::GetFullPath($BasicServiceDir)) {
    foreach ($f in $files) { if ($f.path -notin @($st.files.path)) { throw 'Targets changed since first install; restore first.' } }
    foreach ($f in $st.files) {
      if ($f.existed -and ((Get-FileHash -LiteralPath (Join-Path $st.backup $f.name) -Algorithm SHA256).Hash -ne $f.sha256)) { throw 'First backup integrity failure' }
    }
  } else {
    $archive = Join-Path $StateDir ('state.legacy-' + [guid]::NewGuid().ToString('N') + '.json')
    Copy-Item -LiteralPath $statePath -Destination $archive -Force
    $legacyBackup = if ($st.PSObject.Properties['backup']) { [string]$st.backup } else { $null }
    if ($legacyBackup -and -not (Test-Path -LiteralPath $legacyBackup -PathType Container)) { $legacyBackup = $null }
    $st = New-IdentityState $legacyBackup
    Write-Warning ('Legacy identity state archived; official backups imported where available: ' + $archive)
  }
} else {
  $st = New-IdentityState $null
}
foreach ($f in $files) {
  if ($f.source) {
    Copy-Item -LiteralPath $f.source -Destination $f.path -Force
    if ((Get-FileHash -LiteralPath $f.source -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $f.path -Algorithm SHA256).Hash) { throw 'Deployed identity hash mismatch' }
  }
}
[IO.File]::WriteAllText($pf, $text, (New-Object Text.UTF8Encoding($hasBom)))
foreach ($r in @(@{ path = 'HKLM:\SOFTWARE\Huawei\PCManager'; name = 'SetupType'; value = 2 }, @{ path = 'HKCU:\Software\Huawei\PCManager\setting'; name = 'RemotePCStart'; value = 1 })) {
  $null = New-Item -Path $r.path -Force
  $null = New-ItemProperty -LiteralPath $r.path -Name $r.name -Value $r.value -PropertyType DWord -Force
}
Write-Output 'Remote identity deployed. Parent installer must perform restore/post-start. Hardware/firmware wake support, network reachability and official account authorization remain required; no BIOS or account binding changes are made.'

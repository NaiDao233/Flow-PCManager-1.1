#requires -Version 5.1
[CmdletBinding()]
param(
  [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
  [string]$BasicServiceDir = 'C:\Program Files\Huawei\BasicService',
  [string]$StateDir = 'C:\ProgramData\HwPcMod\remote-identity'
)
$ErrorActionPreference = 'Stop'
$statePath = Join-Path $StateDir 'state.json'
if (-not (Test-Path -LiteralPath $statePath)) { Write-Output 'No component recovery state; nothing will be deleted.'; return }
$st = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
if ($st.schemaVersion -ne 2) { throw 'Legacy state lacks original registry/absence evidence; refusing destructive restore.' }
if ($st.pcManagerDir -ne [IO.Path]::GetFullPath($PcManagerDir) -or $st.basicServiceDir -ne [IO.Path]::GetFullPath($BasicServiceDir)) { throw 'Restore paths differ from first install' }
# Validate every original before any restore; never overwrite the first backup.
foreach ($f in $st.files) {
  if ($f.existed -and ((Get-FileHash -LiteralPath (Join-Path $st.backup $f.name) -Algorithm SHA256).Hash -ne $f.sha256)) { throw ('Original backup missing/corrupt: ' + $f.name) }
}
foreach ($f in $st.files) {
  if ($f.existed) {
    Copy-Item -LiteralPath (Join-Path $st.backup $f.name) -Destination $f.path -Force
    if ((Get-FileHash -LiteralPath $f.path -Algorithm SHA256).Hash -ne $f.sha256) { throw 'Restored file hash mismatch' }
  } elseif (Test-Path -LiteralPath $f.path -PathType Leaf) { Remove-Item -LiteralPath $f.path -Force }
}
foreach ($r in $st.registry) {
  if ($r.existed) {
    $null = New-Item -Path $r.path -Force
    $value = $r.value
    if ($r.kind -eq 'Binary') { $value = [byte[]]$value }
    if ($r.kind -eq 'MultiString') { $value = [string[]]$value }
    $null = New-ItemProperty -LiteralPath $r.path -Name $r.name -Value $value -PropertyType $r.kind -Force
  } elseif (Test-Path -LiteralPath $r.path) {
    $key = Get-Item -LiteralPath $r.path
    if ($r.name -in $key.GetValueNames()) { Remove-ItemProperty -LiteralPath $r.path -Name $r.name }
    $key = Get-Item -LiteralPath $r.path
    if (-not $r.keyExisted -and $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) { Remove-Item -LiteralPath $r.path }
  }
}
Write-Output 'First-install originals restored; service/account lifecycle remains with parent installer.'

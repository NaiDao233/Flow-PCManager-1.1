# Install-ColorFieldFix.ps1 — HwPcMod v3.1.3 colorfield-fix component (elevated by installer)
#  - restore official HwLcdEnhancement\Util_WPF.dll if it is the v2 patched-soft one (3F217CE0) — patched Util_WPF
#    HIDES the CC "professional color" tile under identity-v3.1 (VanGoghH) per feature-gap 2026-10-25.
#  - deploy extended colorfield ICC set (11 ICC + digest.sha 4628A757) to system spool + HwLcdEnhancement config\icc\{HookeG,VanGoghH}
#  - write %ProgramData%\Comms\HwLcdEnhancement\IccFileUpdate.xml isIccFileUpdated=1
#  - deploy component MachineTypeList.dat patches (HwLcdEnhancement E2A7D3B3, HwSmartAudio 1EA513CC) if target dirs exist
#  - backup everything; state json for Restore-ColorFieldFix.ps1 (undoScript)
param(
  [string]$PackageDir = (Split-Path -Parent $PSScriptRoot)
)
$ErrorActionPreference = 'Stop'
function Log([string]$m) { Write-Host ('[colorfield] ' + $m) }
$files = Join-Path $PackageDir 'files'
$HwLcd = 'C:\Program Files\Huawei\HwLcdEnhancement'
$HwAudio = 'C:\Program Files\Huawei\HwSmartAudio'
$Spool = 'C:\Windows\System32\spool\drivers\color'
$Comm = 'C:\ProgramData\Comms\HwLcdEnhancement'
$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$stateRoot = 'C:\ProgramData\HwPcMod\colorfield-fix'
$state = Join-Path $stateRoot ('state-' + $ts)
$backup = Join-Path $state 'backup'
$null = New-Item -ItemType Directory -Force -Path $backup
$IccSha = '4628A757AD0D3365A13E028C1528D43A7E07B9AD09309138791F8DE62C7470E4'
$MtlLcdSha = '38C2256FDE55EDA569448C9BBD86697257712E833C1BB876851E93A1BDBA5678'
$MtlAudioSha = '5CCE73DD6B9387701B57ED5F31EFA14F3B51F5AD52CF248D1D5D835E6C5C0859'
$UtilWpfPatchedSha = '3F217CE031E0BEF49734B0224B7025E3EE7E2CAEB1014DC4AA0FAAA59D55EA57'
$UtilWpfOfficialSha = 'D79E9D9E406BA917EE62BE2F1216974E997A9F2FE6A5E9B8DE47CD74F1578A1A'
$actions = @()
function Save-Backup([string]$Path, [string]$Tag) {
  try {
    if (Test-Path -LiteralPath $Path) {
      $b = Join-Path $backup ($Tag + '_' + (Split-Path $Path -Leaf))
      Copy-Item -LiteralPath $Path -Destination $b -Force
      return $b
    }
  } catch { Log ('backup failed: ' + $Path + ' - ' + $_.Exception.Message) }
  return $null
}
function Get-Sha([string]$p) { try { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash } catch { return $null } }
Log ('PackageDir=' + $PackageDir + '; state=' + $state)
Get-Process MonitorManage,MonitorManageStart -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600

# 1) restore official Util_WPF.dll if currently patched-soft (hides CC tile under VanGoghH)
#    NOTE: official PCManager 14.0.7.310 installer does NOT bundle HwLcdEnhancement; it is a component-channel download.
#    If the dir is absent, skip all HwLcd-dependent steps (installer must not fail; functionality returns after component download + re-run).
$hwLcdPresent = Test-Path -LiteralPath $HwLcd
if (-not $hwLcdPresent) { Log 'HwLcdEnhancement dir absent (official component not downloaded yet) -> skip Util_WPF/ICC-in-HwLcd/MTL parts; deploy spool ICC + IccFileUpdate only' }
$uw = Join-Path $HwLcd 'Util_WPF.dll'
$officialUw = Join-Path $files 'official\Util_WPF.dll'
if ($hwLcdPresent -and (Test-Path -LiteralPath $uw) -and (Test-Path -LiteralPath $officialUw)) {
  $cur = Get-Sha $uw
  if ($cur -eq $UtilWpfPatchedSha) {
    $b = Save-Backup $uw 'Util_WPF'
    Copy-Item -LiteralPath $officialUw -Destination $uw -Force
    $actions += [ordered]@{ action = 'restore-official'; file = $uw; backup = $b; before = $cur; after = (Get-Sha $uw) }
    Log ('restored official Util_WPF.dll (was patched-soft) -> ' + (Get-Sha $uw))
  } else { Log ('Util_WPF.dll not patched-soft, keep as-is: ' + $cur) }
}

# 2) deploy extended ICC set to spool + config\icc\{HookeG,VanGoghH}
$iccSrc = Join-Path $files 'icc'
$dirs = @($Spool, (Join-Path $HwLcd 'config\icc\HookeG'), (Join-Path $HwLcd 'config\icc\VanGoghH'))
$null = New-Item -ItemType Directory -Force -Path $Spool
if ($hwLcdPresent) { foreach ($d in @((Join-Path $HwLcd 'config\icc\HookeG'), (Join-Path $HwLcd 'config\icc\VanGoghH'))) { $null = New-Item -ItemType Directory -Force -Path $d } }
# backup related existing files
$iccDirs = @($Spool)
if ($hwLcdPresent) { $iccDirs += @((Join-Path $HwLcd 'config\icc\HookeG'), (Join-Path $HwLcd 'config\icc\VanGoghH')) }
foreach ($d in @($iccDirs)) {
  $tag = 'icc_' + (($d -replace '[^a-zA-Z0-9]', '_').TrimEnd('_').Substring([Math]::Max(0, ($d -replace '[^a-zA-Z0-9]', '_').TrimEnd('_').Length - 20)))
  foreach ($f in @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.icc', '.icm' -or $_.Name -eq 'digest.sha' })) { $null = Save-Backup $f.FullName ($tag + '_' + $f.Name) }
}
foreach ($f in @(Get-ChildItem -LiteralPath $iccSrc -File)) {
  Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $Spool $f.Name) -Force
  if ($hwLcdPresent) {
    Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $HwLcd ('config\icc\HookeG\' + $f.Name)) -Force
    Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $HwLcd ('config\icc\VanGoghH\' + $f.Name)) -Force
  }
}
$spoolDigest = Get-Sha (Join-Path $Spool 'digest.sha')
$actions += [ordered]@{ action = 'icc-extended'; spool = $Spool; digest = 'digest.sha'; digestSha = $spoolDigest; files = @(Get-ChildItem -LiteralPath $iccSrc -File | ForEach-Object { $_.Name }) }
Log ('ICC deployed: ' + (@(Get-ChildItem -LiteralPath $iccSrc -File).Count) + ' files; spool digest=' + $spoolDigest)

# 3) IccFileUpdate.xml = 1
$iccXml = Join-Path $Comm 'IccFileUpdate.xml'
$bakXml = Save-Backup $iccXml 'IccFileUpdate'
$null = New-Item -ItemType Directory -Force -Path $Comm
@'
<?xml version="1.0" encoding="UTF-8"?>
<config>
  <isIccFileUpdated>1</isIccFileUpdated>
</config>
'@ | Set-Content -LiteralPath $iccXml -Encoding UTF8
$actions += [ordered]@{ action = 'icc-file-update'; file = $iccXml; backup = $bakXml }
Log 'IccFileUpdate.xml isIccFileUpdated=1'

# 4) component MachineTypeList patches
#    v3.2 修正：目标为 config\product_adapter\MachineTypeList.dat（官方实际读取路径）；root 副本保留兼容，不冲突。
#    原文件（15040B）备份到 state backup；部署后重启 HwSmartAudio 进程使其重新加载（AI 字幕/语音连接依赖该 MTL）。
$mtlTargets = @()
$mtlTargets += @{ dir = $HwLcd; rel = 'config\product_adapter\MachineTypeList.dat'; src = 'MTL.HwLcdEnhancement.dat'; sha = $MtlLcdSha; tag = 'MTL-HwLcd-ProductAdapter'; required = $true }
$mtlTargets += @{ dir = $HwLcd; rel = 'config\MachineTypeList.dat'; src = 'MTL.HwLcdEnhancement.dat'; sha = $MtlLcdSha; tag = 'MTL-HwLcd-Root'; required = $false }
$mtlTargets += @{ dir = $HwAudio; rel = 'config\product_adapter\MachineTypeList.dat'; src = 'MTL.HwSmartAudio.dat'; sha = $MtlAudioSha; tag = 'MTL-HwSmartAudio-ProductAdapter'; required = $true }
$mtlTargets += @{ dir = $HwAudio; rel = 'config\MachineTypeList.dat'; src = 'MTL.HwSmartAudio.dat'; sha = $MtlAudioSha; tag = 'MTL-HwSmartAudio-Root'; required = $false }
foreach ($m in $mtlTargets) {
  $dst = Join-Path $m.dir $m.rel
  $srcPath = Join-Path $files $m.src
  if (-not (Test-Path -LiteralPath $m.dir)) { Log ('skip (component dir missing): ' + $m.dir); continue }
  $parent = Split-Path $dst -Parent
  if (-not (Test-Path -LiteralPath $parent)) {
    if ($m.required) { $null = New-Item -ItemType Directory -Path $parent -Force }
    else { Log ('skip (dir missing): ' + $dst); continue }
  }
  if (-not (Test-Path -LiteralPath $srcPath)) { throw ('missing payload: ' + $srcPath) }
  $b = Save-Backup $dst $m.tag
  Copy-Item -LiteralPath $srcPath -Destination $dst -Force
  $h = Get-Sha $dst
  $actions += [ordered]@{ action = 'mtl'; file = $dst; backup = $b; sha256 = $h; expect = $m.sha; note = $m.tag }
  Log ('MTL deployed: ' + $dst + ' sha=' + $h + ' (backup=' + $b + ')')
}
# 4b) 重启 HwSmartAudio 进程（MTL 生效需要重新加载）；HwLcdEnhancement 相关服务如有则重启
try {
  $smartProcs = @(Get-Process HwSmartAudio -ErrorAction SilentlyContinue)
  if ($smartProcs.Count -gt 0) {
    $smartProcs | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    Log ('HwSmartAudio restarted (stopped ' + $smartProcs.Count + ' instance(s); 将按需重新拉起)')
    $actions += [ordered]@{ action = 'process-restart'; file = 'HwSmartAudio'; note = 'restarted after MTL deploy' }
  }
} catch { Log ('HwSmartAudio restart warning: ' + $_.Exception.Message) }
try {
  $svc = Get-Service -Name 'HwLcdEnhancement' -ErrorAction SilentlyContinue
  if ($svc) { Restart-Service -Name 'HwLcdEnhancement' -Force -ErrorAction SilentlyContinue; Log 'HwLcdEnhancement service restarted' }
} catch { }

# 5) verify + state
$fail = 0
if ($spoolDigest -ne $IccSha) { Log ('FAIL spool digest: ' + $spoolDigest); $fail++ }
if ($hwLcdPresent) {
  $hookDigest = Get-Sha (Join-Path $HwLcd 'config\icc\HookeG\digest.sha')
  if ($hookDigest -ne $IccSha) { Log ('FAIL HookeG digest: ' + $hookDigest); $fail++ }
}
foreach ($m in $mtlTargets) {
  $dst = Join-Path $m.dir $m.rel
  if (Test-Path -LiteralPath $dst) {
    $h = Get-Sha $dst
    if ($h -ne $m.sha) { Log ('FAIL mtl ' + $dst + ': ' + $h); $fail++ }
  } elseif ($m.required) { Log ('FAIL mtl missing: ' + $dst); $fail++ }
}
$stateObj = [ordered]@{ Kind = 'hwpcmod-colorfield-fix'; Timestamp = (Get-Date).ToString('o'); StateDir = $state; BackupDir = $backup; HwLcdPresent = [bool]$hwLcdPresent; Actions = @($actions); Failures = $fail }
$json = $stateObj | ConvertTo-Json -Depth 8
[IO.File]::WriteAllText((Join-Path $state 'state.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
[IO.File]::WriteAllText((Join-Path $stateRoot 'last-state.txt'), $state + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
Log ('DONE state=' + $state + ' failures=' + $fail)
if ($fail -gt 0) { exit 1 }
exit 0

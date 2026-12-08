# Restore-ColorFieldFix.ps1 — undo for colorfield-fix component (mods engine undoScript)
# Restores everything recorded by Install-ColorFieldFix.ps1 from the newest state dir.
param(
  [string]$StateDir = ''
)
$ErrorActionPreference = 'Stop'
function Log([string]$m) { Write-Host ('[colorfield-restore] ' + $m) }
$stateRoot = 'C:\ProgramData\HwPcMod\colorfield-fix'
if ([string]::IsNullOrWhiteSpace($StateDir)) {
  $ptr = Join-Path $stateRoot 'last-state.txt'
  if (Test-Path -LiteralPath $ptr) { $StateDir = (Get-Content -LiteralPath $ptr -Raw -Encoding UTF8).Trim().Split("`r`n")[0].Trim() }
}
if ([string]::IsNullOrWhiteSpace($StateDir) -or -not (Test-Path -LiteralPath (Join-Path $StateDir 'state.json'))) {
  Log 'no state found; nothing to restore'
  exit 0
}
$st = Get-Content -LiteralPath (Join-Path $StateDir 'state.json') -Raw -Encoding UTF8 | ConvertFrom-Json
Get-Process MonitorManage,MonitorManageStart -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500
$restored = 0; $removed = 0; $failed = 0
foreach ($a in @($st.Actions)) {
  try {
    switch ([string]$a.action) {
      'restore-official' {
        if ($a.backup -and (Test-Path -LiteralPath $a.backup)) { Copy-Item -LiteralPath $a.backup -Destination $a.file -Force; $restored++; Log ('restored ' + $a.file) }
      }
      'mtl' {
        if ($a.backup -and (Test-Path -LiteralPath $a.backup)) { Copy-Item -LiteralPath $a.backup -Destination $a.file -Force; $restored++; Log ('restored ' + $a.file) }
        elseif (Test-Path -LiteralPath $a.file) { Remove-Item -LiteralPath $a.file -Force -ErrorAction SilentlyContinue; $removed++; Log ('removed added ' + $a.file) }
      }
      'icc-file-update' {
        if ($a.backup -and (Test-Path -LiteralPath $a.backup)) { Copy-Item -LiteralPath $a.backup -Destination $a.file -Force; $restored++; Log 'restored IccFileUpdate.xml' }
        elseif (Test-Path -LiteralPath $a.file) { Remove-Item -LiteralPath $a.file -Force -ErrorAction SilentlyContinue; $removed++; Log 'removed IccFileUpdate.xml (newly added)' }
      }
      'icc-extended' {
        # restore pre-existing ICC/digest from backups (matched by filename suffix), otherwise remove files we added
        $names = @($a.files)
        $bakDir = Join-Path $StateDir 'backup'
        $targetDirs = @($a.spool)
        $hwLcd = 'C:\Program Files\Huawei\HwLcdEnhancement'
        if (Test-Path -LiteralPath $hwLcd) { $targetDirs += @((Join-Path $hwLcd 'config\icc\HookeG'), (Join-Path $hwLcd 'config\icc\VanGoghH')) }
        foreach ($n in $names) {
          $bak = @(Get-ChildItem -LiteralPath $bakDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name.EndsWith('_' + $n, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
          foreach ($dir in $targetDirs) {
            $tp = Join-Path $dir $n
            if ($bak.Count -gt 0) {
              try { Copy-Item -LiteralPath $bak[0].FullName -Destination $tp -Force; $restored++ } catch { Log ('restore icc failed: ' + $tp) }
            } elseif (Test-Path -LiteralPath $tp) {
              Remove-Item -LiteralPath $tp -Force -ErrorAction SilentlyContinue; $removed++
            }
          }
        }
        Log ('extended ICC restore/remove done; names=' + @($names).Count)
      }
    }
  } catch { $failed++; Log ('restore item failed: ' + $a.action + ' - ' + $_.Exception.Message) }
}
Log ('DONE restored=' + $restored + ' removed=' + $removed + ' failed=' + $failed + '; state=' + $StateDir)
exit 0

# FINAL-19 in-place MBAInstallPre compatibility watcher.
# 官方安装器运行前启动；每 100ms 扫描 PCManager 目录（含 tmp）与 %TEMP%，发现 MBAInstallPre.exe 为 original hash
# 时原地覆盖为 patched（同路径同名），不写任何注册表/BIOS；官方安装器结束后由 Install-V2 停止并恢复 original。
param([Parameter(Mandatory = $true)][string]$StopFile)
$ErrorActionPreference = 'SilentlyContinue'
$origHash = 'B2E12B5EBA2BA837DD5C1B8D1A44BA247B14633536AB3E6E261803C0E358AE0C'
$patchedHash = 'EA06EF285EEBD2606C27E0A1A15DF05BD14FE671C51DF7A6D6788758937F830A'
$patchedSrc = Join-Path $PSScriptRoot 'MBAInstallPre.patched.exe'
$logDir = 'C:\ProgramData\HwPcMod\compat'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$logFile = Join-Path $logDir 'watch-mbainstallpre.log'
function Log([string]$m) { try { Add-Content -Path $logFile -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') + '] ' + $m) -Encoding UTF8 } catch { } }
if (-not (Test-Path -LiteralPath $patchedSrc)) { Log 'ERROR: patched exe missing'; exit 2 }
$roots = @('C:\Program Files\Huawei\PCManager\tmp', 'C:\Program Files\Huawei', $env:TEMP, $env:TMP, 'C:\Windows\Temp', 'C:\Windows\SystemTemp', (Join-Path $env:LOCALAPPDATA 'Temp')) | Where-Object { $_ } | Select-Object -Unique
Log ('WATCH start roots=' + ($roots -join ';'))
$patchedCount = 0
while (-not (Test-Path -LiteralPath $StopFile)) {
    foreach ($root in $roots) {
        foreach ($f in @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter 'MBAInstallPre.exe' -ErrorAction SilentlyContinue)) {
            try {
                $h = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
                if ($h -eq $origHash) {
                    Copy-Item -LiteralPath $patchedSrc -Destination $f.FullName -Force -ErrorAction Stop
                    $h2 = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
                    if ($h2 -eq $patchedHash) { $patchedCount++; Log ('PATCHED ' + $f.FullName) }
                }
            } catch { }
        }
    }
    Start-Sleep -Milliseconds 100
}
Log ('SUMMARY patched=' + $patchedCount)
exit 0

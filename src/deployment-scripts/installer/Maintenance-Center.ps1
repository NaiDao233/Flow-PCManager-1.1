#requires -Version 5.1
# 兼容入口：直接无缝拉起原生流光版维护中心 HwPcModMaintenance.exe
param([string]$AppDir = $PSScriptRoot)
$exe = Join-Path $PSScriptRoot 'HwPcModMaintenance.exe'
if (-not (Test-Path -LiteralPath $exe)) { $exe = Join-Path $AppDir 'HwPcModMaintenance.exe' }
if (Test-Path -LiteralPath $exe) {
    Start-Process -FilePath $exe -ArgumentList ('--appdir "' + $AppDir.TrimEnd('\') + '"')
    exit 0
}
Write-Error '未找到原生维护中心 HwPcModMaintenance.exe'
exit 1

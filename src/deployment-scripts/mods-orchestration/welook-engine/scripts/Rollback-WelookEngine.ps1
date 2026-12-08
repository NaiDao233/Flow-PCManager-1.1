# Rollback-WelookEngine.ps1 - restore pre-HwPcMod WeLook recording stack (R3 aware)
# Restores %LOCALAPPDATA%\HwPcMod\welook_cfr.dll / HwPcModRec.exe and machine HwrecSettings.exe
# from newest backup-<ts>; removes files when no backup copy exists. WeLook must be closed.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File .\Rollback-WelookEngine.ps1 [-BackupDir <dir>] [-Force]
param(
    [string]$BackupDir = '',
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$dst = Join-Path $env:LOCALAPPDATA 'HwPcMod'
Write-Host "target: $dst"
$running = @()
$running += @(Get-Process -Name WeLook -ErrorAction SilentlyContinue)
$running += @(Get-Process -Name HwrecSettings -ErrorAction SilentlyContinue)
if ($running.Count -gt 0) {
    if (-not $Force) { throw 'WeLook.exe/HwrecSettings.exe is running; close it first (or pass -Force).' }
    $running | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}

if ([string]::IsNullOrEmpty($BackupDir)) {
    $cand = Get-ChildItem $dst -Directory -Filter 'backup-*' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($cand) { $BackupDir = $cand.FullName }
}
if ([string]::IsNullOrEmpty($BackupDir) -or -not (Test-Path -LiteralPath $BackupDir)) {
    Write-Host 'no backup folder found; removing R3 engine files (official behaviour returns after deleting welook.ini).'
    Remove-Item (Join-Path $dst 'HwPcModRec.exe') -Force -ErrorAction SilentlyContinue
    Write-Host 'NOTE: welook_cfr.dll left in place (gear fix only). Delete it to return to 100% official UI.'
    exit 0
}

foreach ($name in @('welook_cfr.dll', 'HwPcModRec.exe')) {
    $bakFile = Join-Path $BackupDir $name
    $cur = Join-Path $dst $name
    if (Test-Path -LiteralPath $bakFile) {
        Copy-Item $bakFile $cur -Force
        Write-Host ("restored {0,-18} {1,8}" -f $name, (Get-Item $cur).Length)
    } else {
        if (Test-Path -LiteralPath $cur) { Remove-Item $cur -Force -ErrorAction SilentlyContinue; Write-Host ("removed " + $name + " (no backup copy)") }
    }
}

$machineGuiBak = Join-Path $BackupDir 'HwrecSettings.exe.machine'
$machineGui = Join-Path ($env:ProgramFiles + '\Huawei\PCManager\HwPcMod') 'HwrecSettings.exe'
if (Test-Path -LiteralPath $machineGuiBak) {
    Copy-Item $machineGuiBak $machineGui -Force
    Write-Host ("restored machine HwrecSettings.exe ({0}B)" -f (Get-Item $machineGui).Length)
} elseif (Test-Path -LiteralPath $machineGui) {
    Remove-Item $machineGui -Force -ErrorAction SilentlyContinue
    Write-Host 'removed machine HwrecSettings.exe (no backup copy; official gear behaviour returns)'
}

Write-Host ''
Write-Host "DONE. restored from: $BackupDir"
Write-Host 'for 100% official recording add "engine=native" to welook.ini, or delete welook.ini.'

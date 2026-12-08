#requires -Version 5.1
# 用 HwPcMod 的 MBAInstallPre 兼容方案运行官方 PCManager 安装包，避免“此电脑不支持安装”弹窗
param(
    [Parameter(Mandatory=$true)][string]$SetupPath,
    [Parameter(Mandatory=$true)][string]$PackageDir,
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [switch]$DryRun
)
$ErrorActionPreference = 'Continue'
$compat = Join-Path $PackageDir 'compat'
$watcher = Join-Path $compat 'watch-mbainstallpre.ps1'
$patched = Join-Path $compat 'MBAInstallPre.patched.exe'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $SetupPath)) { Write-Host 'SETUP_MISSING'; exit 2 }
if (-not (Test-Path -LiteralPath $patched)) {
    Write-Host 'COMPAT_PATCHED_EXE_MISSING; refuse raw official setup (would show compatibility dialog)'
    exit 3
}
if ($DryRun) { Write-Host ('[DryRun] compat setup ' + $SetupPath); exit 0 }

$lock = $null
$stop = Join-Path $env:TEMP ('hwpcmod-compat-stop-' + [guid]::NewGuid().ToString('N') + '.txt')
try {
    # 预置 patched MBAInstallPre：官方安装器会优先运行 $INSTDIR\tmp\MBAInstallPre.exe。
    # 同时用 FileShare.Read 锁住，官方安装器 SetOverwrite try 会跳过覆盖。
    $tmp = Join-Path $PcManagerDir 'tmp'
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $dst = Join-Path $tmp 'MBAInstallPre.exe'
    if (Test-Path -LiteralPath $dst) { try { (Get-Item -LiteralPath $dst).IsReadOnly = $false } catch {} }
    Copy-Item -LiteralPath $patched -Destination $dst -Force
    try { (Get-Item -LiteralPath $dst).IsReadOnly = $true } catch {}
    $lock = [IO.File]::Open($dst, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    Write-Host ('preseeded patched MBAInstallPre: ' + $dst)
} catch {
    Write-Host ('preseed failed: ' + $_.Exception.Message)
}

$w = $null
if (Test-Path -LiteralPath $watcher) {
    Remove-Item -LiteralPath $stop -Force -ErrorAction SilentlyContinue
    $w = Start-Process -FilePath $ps -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$watcher,'-StopFile',$stop) -WindowStyle Hidden -PassThru
    Start-Sleep -Milliseconds 500
}
$code = 1
try {
    $p = Start-Process -FilePath $SetupPath -ArgumentList '/S' -Wait -PassThru -WindowStyle Hidden
    $code = [int]$p.ExitCode
    Write-Host ('official setup exit=' + $code)
} catch {
    Write-Host ('official setup failed: ' + $_.Exception.Message)
} finally {
    if ($w) {
        New-Item -ItemType File -Path $stop -Force | Out-Null
        try { $w.WaitForExit(5000) | Out-Null } catch {}
        try { if (-not $w.HasExited) { Stop-Process -Id $w.Id -Force -ErrorAction SilentlyContinue } } catch {}
        Remove-Item -LiteralPath $stop -Force -ErrorAction SilentlyContinue
    }
    if ($lock) { try { $lock.Dispose() } catch {} }
    try { if (Test-Path -LiteralPath $dst) { (Get-Item -LiteralPath $dst).IsReadOnly = $false } } catch {}
}
exit $code

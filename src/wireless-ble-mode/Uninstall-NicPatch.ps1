#requires -Version 5.1
<#
.SYNOPSIS
    HwPcMod 1.1 卸载集成钩子 -> HwNicPatch 还原（由内层卸载器 [UninstallRun] 在删除 {app} 之前调用）。

.DESCRIPTION
    调用同目录 payload\uninstall.ps1：停华为服务 -> 还原原厂 RealtekBTHuawei.dll ->
    把（若被旧版 v2 磁盘补丁改过的）HiConnectivityService.exe 还原为华为原版 -> 恢复服务。

    任何失败都只写日志并返回 0，绝不阻断 HwPcMod 自身的卸载。

.NOTES
    本文件必须保存为 UTF-8 with BOM（Windows PowerShell 5.1 解析中文注释需要）。
    退出码：恒为 0。
#>
[CmdletBinding()]
param(
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$LogDir = 'C:\ProgramData\HwNicPatch'
)
$ErrorActionPreference = 'Continue'
$logPath = ''
function Write-HookLog {
    param([string]$Message)
    $line = ('[{0}] {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message)
    if ($logPath) { try { Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch { } }
    Write-Host ('[HwNicPatch] ' + $Message)
}
try {
    if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null }
    $logPath = Join-Path $LogDir 'hwpcmod-integration.log'
} catch { }
try {
    $payload = Join-Path $PSScriptRoot 'payload'
    $uninstaller = Join-Path $payload 'uninstall.ps1'
    Write-HookLog ('HwPcMod 卸载钩子启动: PcManagerDir=' + $PcManagerDir)
    if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
        Write-HookLog 'WARN: payload\uninstall.ps1 缺失，跳过网卡补丁还原。'
        exit 0
    }
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argLine = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $uninstaller + '"' +
        ' -PcManagerDir "' + $PcManagerDir + '" -LogDir "' + $LogDir + '" -Elevated'
    Write-HookLog ('调用: ' + $psExe + ' ' + $argLine)
    $proc = Start-Process -FilePath $psExe -ArgumentList $argLine -Wait -PassThru -WindowStyle Hidden
    $code = [int]$proc.ExitCode
    Write-HookLog ('payload\uninstall.ps1 退出码=' + $code)
    if ($code -ne 0) { Write-HookLog ('WARN: 网卡补丁还原未完全成功（退出码 ' + $code + '），HwPcMod 卸载继续；详见 ' + (Join-Path $LogDir 'uninstall.log')) }
    else { Write-HookLog '网卡补丁还原成功。' }
} catch {
    Write-HookLog ('WARN: 卸载钩子异常: ' + $_.Exception.Message)
}
exit 0
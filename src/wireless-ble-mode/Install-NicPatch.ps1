#requires -Version 5.1
<#
.SYNOPSIS
    HwPcMod 1.1 安装包 -> HwNicPatch 集成钩子（主安装完成后由内层安装引擎 [Run] 调用）。

.DESCRIPTION
    在 HwPcMod 主安装成功（[Run] 的 Check: NicPatchShouldRun 已保证）之后，调用同目录
    payload\install.ps1 安装网卡补丁（代理 DLL 内存补丁架构；磁盘 exe 保持华为原版）。

    设计约束：
      * 任何失败（缺 DLL、电脑管家不存在、服务恢复失败、健康检查失败）都只写日志并返回 0，
        绝不阻断 HwPcMod 主安装，也绝不把主安装判成失败。
      * 详细诊断在 payload\install.ps1 自己的 install.log 与本钩子的 hwpcmod-integration.log。
      * 安装引擎以管理员权限运行，因此这里传 -Elevated 避免二次 UAC。

.NOTES
    本文件必须保存为 UTF-8 with BOM（Windows PowerShell 5.1 解析中文注释需要）。
    退出码：恒为 0（只在日志/stdout 中标记结果）。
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
    $installer = Join-Path $payload 'install.ps1'
    $dllPath = Join-Path $payload 'RealtekBTHuawei.dll'
    Write-HookLog ('HwPcMod 集成钩子启动: PcManagerDir=' + $PcManagerDir + '; payload=' + $payload)
    if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        Write-HookLog 'WARN: payload\install.ps1 缺失，跳过网卡补丁。'
        exit 0
    }
    if (-not (Test-Path -LiteralPath $dllPath -PathType Leaf)) {
        Write-HookLog 'WARN: payload\RealtekBTHuawei.dll 缺失，跳过网卡补丁。'
        exit 0
    }
    try { Write-HookLog ('payload DLL SHA256=' + (Get-FileHash -LiteralPath $dllPath -Algorithm SHA256).Hash) } catch { }
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argLine = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $installer + '"' +
        ' -PcManagerDir "' + $PcManagerDir + '" -DllPath "' + $dllPath + '" -LogDir "' + $LogDir + '" -Elevated'
    Write-HookLog ('调用: ' + $psExe + ' ' + $argLine)
    $proc = Start-Process -FilePath $psExe -ArgumentList $argLine -Wait -PassThru -WindowStyle Hidden
    $code = [int]$proc.ExitCode
    Write-HookLog ('payload\install.ps1 退出码=' + $code)
    if ($code -ne 0) {
        Write-HookLog ('WARN: 网卡补丁未成功安装（退出码 ' + $code + '），HwPcMod 主安装不受影响；详见 ' + (Join-Path $LogDir 'install.log'))
    } else {
        Write-HookLog '网卡补丁安装成功。'
    }
} catch {
    Write-HookLog ('WARN: 集成钩子异常: ' + $_.Exception.Message)
}
exit 0
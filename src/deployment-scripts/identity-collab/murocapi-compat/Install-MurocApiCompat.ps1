#requires -Version 5.1
<#
.SYNOPSIS
    为 Intel Wi-Fi 机器补齐 PCManager 需要的 MurocApi 兼容层。
.DESCRIPTION
    - 不安装完整 Intel PROSet
    - 使用 PCManager 自带的 murocapi.dll
    - 放到 C:\Program Files\Intel\WiFi\bin\MurocApi.dll
    - 补齐 HKLM\SOFTWARE\Intel\Wireless 的 PROSetBinDir
    - 不覆盖已有原厂 MurocApi
    - 只记录 192.168.137.1 残留，不默认删除（可用 -CleanSoftAp 明确清理）
#>
param(
    [switch]$CleanSoftAp
)
$ErrorActionPreference = 'Continue'
$logDir = 'C:\ProgramData\HwPcMod\murocapi-compat'
$log = Join-Path $logDir 'install.log'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
function L([string]$m) {
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m
    try { Add-Content -LiteralPath $log -Value $line -Encoding UTF8 } catch {}
    Write-Host $line
}

$pcmDir = 'C:\Program Files\Huawei\PCManager'
$source = Join-Path $pcmDir 'murocapi.dll'
$intelDir = 'C:\Program Files\Intel\WiFi\bin'
$target = Join-Path $intelDir 'MurocApi.dll'
$expected = '78342F3F52EE1B5E5A91E134BC594FC100394F365B128053DAA45495EA82A7C2'

L ('start admin=' + ((New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)))

# 非 Intel 机器直接跳过（同时匹配 VEN_8086 以兼容 Killer AX1675i / Killer BE1750x 与 OEM 命名 Intel 网卡）
$isIntel = Test-Path -LiteralPath $intelDir
if (-not $isIntel) {
    $wlan = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -ne 'Not Present' -and (
            $_.InterfaceDescription -match 'Intel\(R\) Wi-Fi|Intel\(R\) Dual Band Wireless|Intel\(R\) Wireless|Killer\(R\) Wi-Fi' -or
            (
                $_.PnPDeviceID -match '(?i)VEN_8086' -and
                ($_.PhysicalMediaType -match '802\.11' -or $_.MediaType -match '802\.11' -or $_.InterfaceDescription -match '(?i)Wi-?Fi|Wireless|WLAN|802\.11|AX\d{3}|BE\d{3}')
            )
        )
    } | Select-Object -First 1
    if ($wlan) { $isIntel = $true }
}
if (-not $isIntel) { L 'non-Intel WLAN; skip'; exit 0 }

if (-not (Test-Path -LiteralPath $source)) { L ('source missing: ' + $source); exit 2 }
$srcHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
L ('source hash=' + $srcHash)

New-Item -ItemType Directory -Force -Path $intelDir | Out-Null
$action = 'none'
if (Test-Path -LiteralPath $target) {
    $oldHash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
    L ('existing target hash=' + $oldHash)
    if ($oldHash -eq $srcHash) {
        $action = 'already compatible'
    } elseif ($oldHash -eq $expected) {
        $action = 'existing shim (same expected hash)'
    } else {
        # 原厂 PROSet 文件，保留，避免覆盖正式版本
        $action = 'keep existing non-shim MurocApi'
        L 'keep existing non-shim MurocApi; not overwriting'
    }
} else {
    try {
        Copy-Item -LiteralPath $source -Destination $target -Force -ErrorAction Stop
        $action = 'copied'
        L ('copied ' + $source + ' -> ' + $target)
    } catch {
        L ('copy failed: ' + $_.Exception.Message)
        exit 3
    }
}

# 补齐 Intel PROSetBinDir；已有原厂值时仅记录
foreach ($rk in @('HKLM:\SOFTWARE\Intel\Wireless','HKLM:\SOFTWARE\WOW6432Node\Intel\Wireless')) {
    try {
        if (-not (Test-Path -LiteralPath $rk)) { New-Item -Path $rk -Force | Out-Null }
        $cur = (Get-ItemProperty -LiteralPath $rk -Name PROSetBinDir -ErrorAction SilentlyContinue).PROSetBinDir
        if ([string]::IsNullOrWhiteSpace($cur)) {
            Set-ItemProperty -LiteralPath $rk -Name PROSetBinDir -Value ($intelDir.TrimEnd('\') + '\') -Type String
            L ('registry set: ' + $rk + '\PROSetBinDir=' + $intelDir + '\')
        } else {
            L ('registry exists: ' + $rk + '\PROSetBinDir=' + $cur)
        }
    } catch {
        L ('registry update failed: ' + $rk + ' ' + $_.Exception.Message)
    }
}

# 只记录 SoftAP 残留；默认不删除，避免误删正常配置
try {
    $residual = @(Get-NetIPAddress -IPAddress '192.168.137.1' -ErrorAction SilentlyContinue)
    if ($residual.Count -gt 0) {
        L ('SoftAP residual 192.168.137.1 count=' + $residual.Count)
        if ($CleanSoftAp) {
            foreach ($ip in $residual) {
                try { Remove-NetIPAddress -IPAddress '192.168.137.1' -InterfaceIndex $ip.InterfaceIndex -Confirm:$false -ErrorAction Stop; L ('removed residual on if=' + $ip.InterfaceIndex) } catch { L ('remove residual failed: ' + $_.Exception.Message) }
            }
        }
    } else {
        L 'SoftAP residual 192.168.137.1: none'
    }
} catch { L ('SoftAP residual check failed: ' + $_.Exception.Message) }

# 让 HiConnectivityService 重新加载 MurocApi
foreach ($s in @('HwDistributedMainService','HiConnectivityService')) {
    try { Restart-Service -Name $s -Force -ErrorAction Stop; L ('restarted ' + $s) } catch { L ('restart ' + $s + ' skipped: ' + $_.Exception.Message) }
}
L ('done action=' + $action)
exit 0

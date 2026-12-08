#requires -Version 5.1
# 安装收尾：把需要上传的日志统一汇总到桌面一个目录。
# 不自动上传，不收集账号/密钥/SSID；只汇总本机诊断文件。
param(
    [string]$PackageDir,
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager'
)
$ErrorActionPreference = 'Continue'
$desk = [Environment]::GetFolderPath('Desktop')
if (-not $desk -or -not (Test-Path -LiteralPath $desk)) { $desk = Join-Path $env:PUBLIC 'Desktop' }
$bundle = 'C:\ProgramData\HwPcMod\beta'
New-Item -ItemType Directory -Force -Path $bundle | Out-Null
$enc = New-Object Text.UTF8Encoding($true)
function W([string]$name, [string[]]$lines) { [IO.File]::WriteAllText((Join-Path $bundle $name), (($lines -join "`r`n") + "`r`n"), $enc) }
function CopyIf([string]$src, [string]$dst) {
    if ($src -and (Test-Path -LiteralPath $src -PathType Leaf)) {
        try { Copy-Item -LiteralPath $src -Destination (Join-Path $bundle $dst) -Force; return $true } catch {}
    }
    return $false
}
function Prune([string]$dir, [string]$filter, [int]$keep) {
    try {
        $files = @(Get-ChildItem -LiteralPath $dir -File -Filter $filter -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
        if ($files.Count -gt $keep) {
            $files | Select-Object -Skip $keep | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
        }
    } catch {}
}
$now = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$session = Get-Date -Format 'yyyyMMdd-HHmmss'

# 00：上传说明
W '00-反馈说明.txt' @(
    'HwPcMod Beta 反馈目录',
    ('生成时间: ' + $now),
    '',
    '这个目录里只放需要反馈的日志。',
    '不会自动上传，是否发送由你决定。',
    '',
    '建议上传：',
    '  01-安装结果.txt',
    '  02-无线能力.txt / 02-无线能力.json',
        '  04-P2P修复.log / 04-P2P状态.json',
    '  05-发现测试/（如果运行过发现测试）',
    '',
    '不会默认包含：',
    '  华为账号、密码、认证密钥、SSID、Wi-Fi 密码、手机序列号',
    '',
    '如果只需要普通反馈，把本目录打包成 zip 即可。',
    '当前会话: ' + $session
)

# 01：安装结果
$resultLines = @('--- 安装结果 ---')
$exitFile = Join-Path $PackageDir 'install-v2-exit.txt'
if (Test-Path -LiteralPath $exitFile) {
    try { $resultLines += (Get-Content -LiteralPath $exitFile -Encoding UTF8) } catch {}
} else {
    $resultLines += '安装回执文件暂不存在（安装程序结束时会写入）'
}
$resultLines += ''
$resultLines += '--- 安装包 ---'
$resultLines += ('PackageDir: ' + $PackageDir)
$resultLines += ('PcManagerDir: ' + $PcManagerDir)
W '01-安装结果.txt' $resultLines

# 02：无线能力（P2P 修复之后重新采集）
$cap = Join-Path $PackageDir 'extras\diag\Get-WirelessCapability.ps1'
if (Test-Path -LiteralPath $cap) {
    try {
        $capOut = Join-Path $bundle '_cap'
        & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $cap -OutDir $capOut 2>&1 | Out-Null
        CopyIf (Join-Path $capOut 'wireless-capability.txt') '02-无线能力.txt' | Out-Null
        CopyIf (Join-Path $capOut 'wireless-capability.json') '02-无线能力.json' | Out-Null
        Remove-Item -LiteralPath $capOut -Recurse -Force -ErrorAction SilentlyContinue
    } catch {}
}

# 04：P2P 修复与 HardwareHal 补丁
$logRoot = Join-Path $env:ProgramData 'HwPcMod'
CopyIf (Join-Path $logRoot 'p2p\p2p-repair.log') '04-P2P修复.log' | Out-Null
CopyIf (Join-Path $logRoot 'p2p\p2p-state.json') '04-P2P状态.json' | Out-Null
CopyIf (Join-Path $logRoot 'p2p\set-mode.log') '04-P2P模式切换.log' | Out-Null
CopyIf (Join-Path $logRoot 'p2p\proxy.log') '04-P2P代理运行.log' | Out-Null
CopyIf (Join-Path $logRoot 'p2p\auto-state.json') '04-P2P自动决策.json' | Out-Null
CopyIf (Join-Path $logRoot 'hwmirror-patch\hardwarehal-patch.log') '04-HardwareHal补丁.log' | Out-Null

# 05：发现测试报告（只复制最近的几份，不上传旧样本）
$discoveryDir = Join-Path $bundle '05-发现测试'
New-Item -ItemType Directory -Force -Path $discoveryDir | Out-Null
$sources = @(
    (Join-Path $bundle '05-发现测试'),
    (Join-Path $env:LOCALAPPDATA 'HwPcMod\DiscoveryReports')
)
$seen = @{}
foreach ($src in $sources) {
    if (-not (Test-Path -LiteralPath $src -PathType Container)) { continue }
    Get-ChildItem -LiteralPath $src -File -Filter 'Discovery-*.json' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 5 |
        ForEach-Object {
            if ($seen[$_.Name]) { return }
            $seen[$_.Name] = $true
            if ($_.FullName -ne (Join-Path $discoveryDir $_.Name)) {
                Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $discoveryDir $_.Name) -Force -ErrorAction SilentlyContinue
            }
        }
}

# 06：完整诊断入口：把现有采集器复制到桌面，避免用户找不到安装目录
$srcWireless = Join-Path $PackageDir 'Wireless'
if (Test-Path -LiteralPath $srcWireless -PathType Container) {
    $diagDir = Join-Path $bundle '06-完整诊断工具'
    New-Item -ItemType Directory -Force -Path $diagDir | Out-Null
    Copy-Item -Path (Join-Path $srcWireless '*') -Destination $diagDir -Recurse -Force -ErrorAction SilentlyContinue
}

# 07：安装日志摘要，不复制大日志
$logs = Join-Path $env:ProgramData 'HwPcMod\logs'
if (Test-Path -LiteralPath $logs) {
    $latest = Get-ChildItem -LiteralPath $logs -File -Filter '*install*console*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($latest) {
        $tail = @(Get-Content -LiteralPath $latest.FullName -Encoding UTF8 -Tail 120 -ErrorAction SilentlyContinue)
        W '07-安装日志摘要.txt' (@('来源: ' + $latest.FullName, '') + $tail)
    }
}

# 保留策略：安装日志只留最近 3 个，Beta 目录不无限增长
Prune $logs 'modern-setup-*.log' 3
Prune $logs '*console*.log' 3
Prune $discoveryDir 'Discovery-*.json' 5

# 旧桌面诊断目录不再生成；如果存在旧目录，只在说明里提示，不自动删除用户文件
$legacyDesktop = Join-Path $desk 'HwPcMod Beta 诊断'
if (Test-Path -LiteralPath $legacyDesktop) {
    W '99-旧日志提示.txt' @(
        '检测到旧版桌面日志目录：' + $legacyDesktop,
        '本版不再向该目录写入日志。',
        '如果不需要旧日志，可以手动删除。'
    )
}
Write-Host ('Beta 反馈目录: ' + $bundle)
exit 0

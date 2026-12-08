#requires -Version 5.1
<#
.SYNOPSIS
    Setup 安装前环境预检：检测 .NET 8 运行时、VB-CABLE 虚拟声卡、系统盘空间、已装电脑管家版本，
    写入 {PackageDir}\preflight.txt（Key=Value，UTF-8 BOM）供 Inno [Code] 在完成页给出清晰提示。

.DESCRIPTION
    由 Inno [Run] 在 Install-V2 之前执行（runhidden）。本脚本只读取系统信息 + 写 1 个状态文件，
    不安装/不修改任何系统设置；任何探测失败都降级为 0（未知），永远 exit 0，不阻断安装。

    FINAL-49 背景（审计 P1-S5）：HUAWEI SOUND 组件依赖：
      - VB-CABLE（第三方 VB-Audio Virtual Cable 驱动，license 禁止捆绑，缺失时 sound 组件跳过）；
      - .NET 8 运行时（HwSoundDsp.exe 为 net8.0 framework-dependent，缺失时 DSP 无法启动）。
    干净机上缺任一项时，安装器此前无任何提示。本预检 + setup 完成页提示 + 安装报告字段解决该问题。
#>
[CmdletBinding()]
param(
    [string]$PackageDir = '',
    [string]$OutFile = ''
)
$ErrorActionPreference = 'Continue'
if ([string]::IsNullOrWhiteSpace($PackageDir)) { $PackageDir = $PSScriptRoot }
$PackageDir = [System.IO.Path]::GetFullPath($PackageDir).TrimEnd('\')
if ([string]::IsNullOrWhiteSpace($OutFile)) { $OutFile = Join-Path $PackageDir 'preflight.txt' }
$OutFile = [System.IO.Path]::GetFullPath($OutFile)

function Write-Log { param([string]$m) Write-Host ('[preflight] ' + $m) }

function Test-DotNet8Runtime {
    $found = @()
    # 1) dotnet 安装目录 shared runtime
    foreach ($base in @((Join-Path $env:ProgramFiles 'dotnet\shared\Microsoft.NETCore.App'),
                        (Join-Path ${env:ProgramFiles(x86)} 'dotnet\shared\Microsoft.NETCore.App'))) {
        if ($base -and (Test-Path -LiteralPath $base)) {
            try { $found += @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^8\.' } | ForEach-Object { $_.Name }) } catch { }
        }
    }
    # 2) 注册表（x64 framework-dependent 运行时清单）
    foreach ($rk in @('HKLM:\SOFTWARE\dotnet\Setup\InstalledVersions\x64\sharedfx\Microsoft.NETCore.App',
                      'HKLM:\SOFTWARE\WOW6432Node\dotnet\Setup\InstalledVersions\x86\sharedfx\Microsoft.NETCore.App')) {
        if (Test-Path -LiteralPath $rk) {
            try {
                $p = Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue
                if ($p) { $found += @($p.PSObject.Properties | Where-Object { $_.Name -match '^8\.' } | ForEach-Object { $_.Name }) }
            } catch { }
        }
    }
    # 3) dotnet CLI（若存在）
    $dotnetExe = Join-Path $env:ProgramFiles 'dotnet\dotnet.exe'
    if (Test-Path -LiteralPath $dotnetExe) {
        try { $found += @((& $dotnetExe --list-runtimes 2>$null | Select-String 'Microsoft\.NETCore\.App 8\.') | ForEach-Object { ([string]$_) -replace '.*Microsoft\.NETCore\.App\s+', '' } | ForEach-Object { ($_ -split '\s+')[0] }) } catch { }
    }
    $versions = @($found | Where-Object { $_ } | Select-Object -Unique)
    return [pscustomobject]@{ Present = ($versions.Count -gt 0); Versions = $versions }
}

function Test-VbCableDevice {
    try {
        $dev = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match '(?i)VB-Audio Virtual Cable' -and $_.Status -eq 'OK' })
        if ($dev.Count -gt 0) { return $true }
    } catch { }
    try {
        foreach ($kind in @('Render', 'Capture')) {
            $root = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\' + $kind
            if (-not (Test-Path -LiteralPath $root)) { continue }
            foreach ($k in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
                $props = Join-Path $k.PSPath 'Properties'
                if (-not (Test-Path -LiteralPath $props)) { continue }
                try { $v = [string](Get-ItemProperty -LiteralPath $props -ErrorAction Stop).'{a45c254e-df1c-4efd-8020-67d146a850e0},2'; if ($v -match '(?i)CABLE (Input|Output)') { return $true } } catch { }
            }
        }
    } catch { }
    return $false
}

function Get-PcManagerInfo {
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        try {
            foreach ($k in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
                try {
                    $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction Stop
                    $dn = [string]$p.DisplayName
                    if ([string]::IsNullOrWhiteSpace($dn)) { continue }
                    if ($dn -match '(?i)(增强包|HwPcMod)') { continue }
                    if ($dn -match '(?i)(PC ?Manager|Huawei.*PC|电脑管家)') {
                        return [pscustomobject]@{ Version = [string]$p.DisplayVersion; InstallLocation = [string]$p.InstallLocation }
                    }
                } catch { }
            }
        } catch { }
    }
    return $null
}

$dotnet = [pscustomobject]@{ Present = $false; Versions = @() }
$vb = $false
$freeGB = ''
$pcmInfo = $null
$pcmDir = ''
$pcmVersion = ''
try { $dotnet = Test-DotNet8Runtime } catch { $dotnet = [pscustomobject]@{ Present = $false; Versions = @() } }
try { $vb = Test-VbCableDevice } catch { $vb = $false }
try {
    $sysDrive = (Get-Item $env:SystemDrive).PSDrive
    $free = (Get-PSDrive -Name $sysDrive.Name -ErrorAction SilentlyContinue).Free
    if ($free) { $freeGB = [math]::Round($free / 1GB, 1) }
} catch { }
try { $pcmInfo = Get-PcManagerInfo } catch { $pcmInfo = $null }
if ($pcmInfo) {
    $pcmVersion = [string]$pcmInfo.Version
    $pcmDir = [string]$pcmInfo.InstallLocation
    if ([string]::IsNullOrWhiteSpace($pcmDir)) {
        foreach ($c in @((Join-Path $env:ProgramFiles 'Huawei\PCManager'), 'C:\Program Files\Huawei\PCManager')) {
            if ($c -and (Test-Path -LiteralPath (Join-Path $c 'PCManager.exe'))) { $pcmDir = $c; break }
        }
    }
}

$lines = @(
    ('DotNet8=' + $(if ($dotnet.Present) { 1 } else { 0 })),
    ('DotNet8Versions=' + (($dotnet.Versions | Select-Object -First 3) -join '|')),
    ('VbCable=' + $(if ($vb) { 1 } else { 0 })),
    ('SystemDriveFreeGB=' + $freeGB),
    ('PcManagerVersion=' + $pcmVersion),
    ('PcManagerDir=' + $pcmDir),
    ('PreflightAt=' + (Get-Date).ToString('o')),
    ('ComputerName=' + $env:COMPUTERNAME),
    ('OSVersion=' + [string][Environment]::OSVersion.Version)
)
$text = (($lines -join "`r`n") + "`r`n")
try {
    $dir = Split-Path -Parent $OutFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    [System.IO.File]::WriteAllText($OutFile, $text, (New-Object System.Text.UTF8Encoding($true)))
    Write-Log ('已写入: ' + $OutFile)
} catch { Write-Log ('写入失败（忽略，不阻断安装）: ' + $_.Exception.Message) }
try {
    $pd = 'C:\ProgramData\HwPcMod'
    if (-not (Test-Path -LiteralPath $pd)) { $null = New-Item -ItemType Directory -Path $pd -Force }
    [System.IO.File]::WriteAllText((Join-Path $pd 'preflight-last.txt'), $text, (New-Object System.Text.UTF8Encoding($true)))
} catch { }

Write-Log ('DotNet8={0}（{1}）；VbCable={2}；系统盘剩余={3}GB；PCManager={4} @ {5}' -f [bool]$dotnet.Present, (($dotnet.Versions | Select-Object -First 2) -join ','), $vb, $freeGB, $(if ($pcmVersion) { $pcmVersion } else { '未安装' }), $(if ($pcmDir) { $pcmDir } else { '无' }))
exit 0

<#
.SYNOPSIS
    Deploys HwStarRiverWorker.exe (seamless Huawei Share compatibility channel daemon)
    and registers a silent user-logon scheduled task (HwPcMod-ShareCompat).
    Zero hardware whitelist: runs in zero-socket standby unless runtime BLE HCI fails,
    physical Wi-Fi/BT is absent, or the user selects compat mode in Maintenance Center.
#>
[CmdletBinding()]
param(
    [string]$PCManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$Mode = '',
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

$InstallDir    = Join-Path $PCManagerDir 'HwPcMod'
$TargetExe     = Join-Path $InstallDir 'HwStarRiverWorker.exe'
$TargetNotice  = Join-Path $InstallDir 'LICENSE-THIRD-PARTY.txt'
$ChannelDir    = 'C:\ProgramData\HwPcMod\share-channel'
$ModeCfgPath   = Join-Path $ChannelDir 'mode.cfg'
$TaskName      = 'HwPcMod-ShareCompat'

function Stop-ShareCompatWorker {
    try {
        if (Test-Path -LiteralPath $TargetExe) {
            Start-Process -FilePath $TargetExe -ArgumentList '--stop' -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null
            Start-Sleep -Milliseconds 350
        }
    } catch {}
    Get-Process -Name 'HwStarRiverWorker' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

if ($Uninstall) {
    Stop-ShareCompatWorker
    try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue } catch {}
    try { & schtasks.exe /Delete /TN $TaskName /F 2>$null | Out-Null } catch {}
    Remove-Item -LiteralPath $TargetExe -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $TargetNotice -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $ChannelDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath 'C:\ProgramData\HwPcMod\starriver' -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host '[HwPcMod] 华为分享兼容通道已卸载清理完成。'
    exit 0
}

$SourceExe    = Join-Path $PSScriptRoot 'HwStarRiverWorker.exe'
$SourceNotice = Join-Path $PSScriptRoot 'LICENSE-THIRD-PARTY.txt'
if (-not (Test-Path -LiteralPath $SourceExe)) {
    throw "未找到 HwStarRiverWorker.exe: $SourceExe"
}

New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
New-Item -ItemType Directory -Path $ChannelDir -Force | Out-Null

# Only stop & replace if binary changed or not yet deployed
$needCopy = $true
if (Test-Path -LiteralPath $TargetExe) {
    try {
        $srcHash = (Get-FileHash -LiteralPath $SourceExe -Algorithm SHA256).Hash
        $dstHash = (Get-FileHash -LiteralPath $TargetExe -Algorithm SHA256).Hash
        if ($srcHash -eq $dstHash) { $needCopy = $false }
    } catch {}
}

if ($needCopy) {
    Stop-ShareCompatWorker
    Start-Sleep -Milliseconds 300
    Copy-Item -LiteralPath $SourceExe -Destination $TargetExe -Force
}

if (Test-Path -LiteralPath $SourceNotice) {
    Copy-Item -LiteralPath $SourceNotice -Destination $TargetNotice -Force
}

# Initialize default mode.cfg = auto (only if missing or explicitly specified)
if (-not [string]::IsNullOrWhiteSpace($Mode)) {
    $norm = $Mode.Trim().ToLowerInvariant()
    if ($norm -notin @('auto', 'native', 'compat')) { $norm = 'auto' }
    [System.IO.File]::WriteAllText($ModeCfgPath, $norm, (New-Object System.Text.UTF8Encoding($false)))
} elseif (-not (Test-Path -LiteralPath $ModeCfgPath)) {
    [System.IO.File]::WriteAllText($ModeCfgPath, 'auto', (New-Object System.Text.UTF8Encoding($false)))
}

# Register interactive logon scheduled task (runs as logged-in user so HKCU HwshareSwitchValue & toast/UI work!)
try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue } catch {}
try {
    $action    = New-ScheduledTaskAction -Execute $TargetExe -Argument '--daemon'
    $trigger   = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Seconds 0)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'HwPcMod Huawei Share Seamless Compat Channel Daemon' -Force | Out-Null
} catch {
    Write-Warning "[HwPcMod] 注册计划任务 $TaskName 失败: $($_.Exception.Message)"
}

# Start immediately in current interactive user session if not already running
$running = Get-Process -Name 'HwStarRiverWorker' -ErrorAction SilentlyContinue
if (-not $running) {
    try {
        Start-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    } catch {
        try { Start-Process -FilePath $TargetExe -ArgumentList '--daemon' -WindowStyle Hidden -ErrorAction SilentlyContinue } catch {}
    }
}

Write-Host "[HwPcMod] 华为分享无缝兼容通道已部署（模式：$(Get-Content -LiteralPath $ModeCfgPath -Raw -ErrorAction SilentlyContinue)）。"
exit 0

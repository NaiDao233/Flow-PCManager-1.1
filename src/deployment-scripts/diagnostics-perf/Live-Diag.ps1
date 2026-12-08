#requires -Version 5.1
# 后台监听超级终端 / 华为分享 / 多屏协同 / 靠近发现活动（SYSTEM 权限运行）
# 桌面只维护唯一一份固定文件 HwPcMod诊断日志.zip，在原文件上自动更新完整日志（含 PCManager admin 日志）
param([string]$LogDir = 'C:\ProgramData\HwPcMod\live-diag')

$ErrorActionPreference = 'Continue'
$log = Join-Path $LogDir 'live-diag.log'
$lockFile = 'C:\ProgramData\HwPcMod\installer.lock'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
function L([string]$m) {
    try { Add-Content -LiteralPath $log -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
}
function Test-InstallLockActive {
    if (-not (Test-Path -LiteralPath $lockFile)) { return $false }
    try {
        if (((Get-Date) - (Get-Item -LiteralPath $lockFile).LastWriteTime).TotalMinutes -gt 30) { return $false }
        return $true
    } catch { return $false }
}
function Resolve-DesktopPath {
    try {
        $exp = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($exp) {
            $sidRes = Invoke-CimMethod -InputObject $exp -MethodName GetOwnerSid -ErrorAction SilentlyContinue
            $sid = [string]$sidRes.Sid
            if ($sid -and $sid -match '^S-1-5-21-') {
                $prof = (Get-ItemProperty -LiteralPath ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\" + $sid) -Name ProfileImagePath -ErrorAction SilentlyContinue).ProfileImagePath
                $usf = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
                $raw = (Get-ItemProperty -LiteralPath $usf -Name Desktop -ErrorAction SilentlyContinue).Desktop
                if ($raw) {
                    $expanded = if ($prof) { $raw -replace '(?i)%USERPROFILE%', $prof } else { [Environment]::ExpandEnvironmentVariables($raw) }
                    if ($expanded -and (Test-Path -LiteralPath $expanded -PathType Container)) { return $expanded }
                }
                if ($prof) {
                    $cand = Join-Path $prof 'Desktop'
                    if (Test-Path -LiteralPath $cand -PathType Container) { return $cand }
                }
            }
        }
    } catch {}
    $hint = Join-Path $LogDir 'desktop-target.txt'
    if (Test-Path -LiteralPath $hint) {
        try {
            $saved = (Get-Content -LiteralPath $hint -Raw -Encoding UTF8).Trim()
            if ($saved -and (Test-Path -LiteralPath $saved -PathType Container)) { return $saved }
        } catch {}
    }
    return $null
}
function Start-BundleUpdate([string]$Reason, [int]$DelaySeconds) {
    try {
        $bundleScript = Join-Path $PSScriptRoot 'Collect-DesktopBundle.ps1'
        $silentExe = 'C:\ProgramData\HwPcMod\tools\HwPcModSilentRun.exe'
        if (-not (Test-Path -LiteralPath $bundleScript)) { return }
        # 避免并发重复采集
        $busy = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match 'Collect-DesktopBundle\.ps1' })
        if ($busy.Count -gt 0) {
            L ('bundle already running; skip trigger=' + $Reason)
            return
        }
        $safeReason = ($Reason -replace '[^a-zA-Z0-9_\-\.,]', '_')
        if ($safeReason.Length -gt 80) { $safeReason = $safeReason.Substring(0, 80) }
        if (Test-Path -LiteralPath $silentExe) {
            Start-Process -FilePath $silentExe -ArgumentList @($bundleScript, '-Auto', '-DelaySeconds', [string]$DelaySeconds, '-Reason', $safeReason) -WindowStyle Hidden
        } else {
            Start-Process -FilePath 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -ArgumentList @('-NoLogo','-NoProfile','-NonInteractive','-WindowStyle','Hidden','-ExecutionPolicy','Bypass','-File',$bundleScript,'-Auto','-DelaySeconds',[string]$DelaySeconds,'-Reason',$safeReason) -WindowStyle Hidden
        }
        L ('desktop single-zip update started (delay=' + $DelaySeconds + 's, reason=' + $safeReason + ')')
    } catch { L ('collector launch failed: ' + $_.Exception.Message) }
}
function Write-TriggerNote([string]$Reason) {
    try {
        $outText = Join-Path $LogDir '00-最近触发.txt'
        $sb = New-Object Text.StringBuilder
        [void]$sb.AppendLine('华为电脑管家增强版 1.1beta6 最近诊断触发')
        [void]$sb.AppendLine('时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        [void]$sb.AppendLine('触发原因: ' + $Reason)
        [void]$sb.AppendLine('模式: 桌面单文件就地更新（HwPcMod诊断日志.zip，SYSTEM 完整权限）')
        [IO.File]::WriteAllText($outText, $sb.ToString(), (New-Object Text.UTF8Encoding($true)))
    } catch {}
}

L 'watcher start (1.1beta6 SYSTEM single-zip)'
$targets = @('HwshareUI','HwMirror','HwExScreen','HwMirrorDragDropWnd')
$watchLogs = @(
    @{ Path='C:\ProgramData\Comms\PCManager\log\admin\HiViewSynergy.log';        MinDelta=2048 },
    @{ Path='C:\ProgramData\Comms\PCManager\log\admin\HiViewSoftbus.log';        MinDelta=32768 },
    @{ Path='C:\ProgramData\Comms\PCManager\log\admin\HiConnectivityService.log';MinDelta=32768 },
    @{ Path='C:\ProgramData\Comms\PCManager\log\admin\HwshareUI.log';            MinDelta=2048 },
    @{ Path='C:\ProgramData\Comms\PCManager\log\usr\HwshareUI.log';              MinDelta=2048 },
    @{ Path='C:\ProgramData\Comms\PCManager\log\usr\HwMirror.log';               MinDelta=2048 },
    @{ Path='C:\ProgramData\Comms\PCManager\log\usr\HwExScreen.log';             MinDelta=2048 },
    @{ Path='C:\ProgramData\Comms\PCManager\log\usr\HilinkSdkServer.log';        MinDelta=2048 }
)
$seen = @{}
$logBaseline = @{}
function Sync-LogBaselines {
    foreach ($entry in $watchLogs) {
        $wl = $entry.Path
        if (Test-Path -LiteralPath $wl) {
            try { $logBaseline[$wl] = (Get-Item -LiteralPath $wl).Length } catch { $logBaseline[$wl] = 0L }
        } else { $logBaseline[$wl] = 0L }
    }
}
Sync-LogBaselines

$procCooldownUntil = Get-Date
$logCooldownUntil = (Get-Date).AddSeconds(60)
$initialChecked = $false
$tick = 0

while ($true) {
    try {
        if (Test-InstallLockActive) {
            Start-Sleep -Seconds 3
            continue
        }
        # 发布版策略：默认不在桌面自动生成/覆盖 HwPcMod诊断日志.zip，保持用户桌面整洁；
        # 仅当用户在维护中心开启“排障持续自动记录模式”（continuous-desktop-diag.flag）时才启用后台自动采集。
        if (-not (Test-Path -LiteralPath (Join-Path $LogDir 'continuous-desktop-diag.flag'))) {
            Start-Sleep -Seconds 5
            continue
        }
        $nowDt = Get-Date
        $tick++

        # A) 启动后确认桌面已存在唯一一份 HwPcMod诊断日志.zip（没有则静默补建一次）
        if (-not $initialChecked -and $tick -ge 5) {
            $deskPath = Resolve-DesktopPath
            if ($deskPath) {
                $initialChecked = $true
                $singleZip = Join-Path $deskPath 'HwPcMod诊断日志.zip'
                if (-not (Test-Path -LiteralPath $singleZip)) {
                    Write-TriggerNote 'initial-ensure'
                    Start-BundleUpdate -Reason 'initial-ensure' -DelaySeconds 5
                    Sync-LogBaselines
                    $procCooldownUntil = $nowDt.AddSeconds(90)
                    $logCooldownUntil = $nowDt.AddSeconds(300)
                }
            }
        }

        # B) 协同/分享前端进程启动触发（精准捕获用户打开多屏协同/华为分享/平板协同）
        $running = @{}
        foreach ($n in $targets) {
            if (Get-Process -Name $n -ErrorAction SilentlyContinue) { $running[$n] = $true }
        }
        $trigger = @()
        foreach ($n in $targets) {
            $isNow = [bool]$running[$n]
            $was = [bool]$seen[$n]
            if ($isNow -and -not $was) { $trigger += $n }
            $seen[$n] = $isNow
        }
        if ($trigger.Count -gt 0 -and $nowDt -gt $procCooldownUntil) {
            $procCooldownUntil = $nowDt.AddSeconds(90)
            $logCooldownUntil = $nowDt.AddSeconds(300)
            $reason = 'proc:' + ($trigger -join ',')
            L ('trigger: ' + $reason)
            Write-TriggerNote $reason
            Start-BundleUpdate -Reason $reason -DelaySeconds 25
            Sync-LogBaselines
        } elseif (($tick % 5) -eq 0 -and $nowDt -gt $logCooldownUntil -and $nowDt -gt $procCooldownUntil) {
            # C) 底层日志活跃触发（每 10 秒检查一次；捕获未拉起 HwMirror 就失败的 BE211/P2P/靠近发现/华为分享接收）
            $grown = @()
            foreach ($entry in $watchLogs) {
                $wl = $entry.Path
                $minDelta = [long]$entry.MinDelta
                if (-not (Test-Path -LiteralPath $wl)) { continue }
                try {
                    $len = (Get-Item -LiteralPath $wl).Length
                    $prev = if ($logBaseline.ContainsKey($wl)) { [long]$logBaseline[$wl] } else { 0L }
                    if ($len -lt $prev) {
                        $logBaseline[$wl] = $len
                        $grown += ([IO.Path]::GetFileNameWithoutExtension($wl) + '(rot)')
                    } elseif (($len - $prev) -ge $minDelta) {
                        $logBaseline[$wl] = $len
                        $grown += [IO.Path]::GetFileNameWithoutExtension($wl)
                    }
                } catch {}
            }
            if ($grown.Count -gt 0) {
                $logCooldownUntil = $nowDt.AddSeconds(300)
                $procCooldownUntil = $nowDt.AddSeconds(90)
                $reason = 'log:' + (($grown | Select-Object -Unique) -join ',')
                L ('trigger: ' + $reason)
                Write-TriggerNote $reason
                Start-BundleUpdate -Reason $reason -DelaySeconds 25
                Sync-LogBaselines
            }
        }
    } catch { L ('watch loop error: ' + $_.Exception.Message) }
    Start-Sleep -Seconds 2
}

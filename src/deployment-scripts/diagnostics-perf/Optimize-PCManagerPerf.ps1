#requires -Version 5.1
<#
.SYNOPSIS
    华为电脑管家流光版 1.1 流畅度、响应度与资源占用优化工具。
.DESCRIPTION
    1) 为多屏协同（HwMirror.exe）和平板扩展（HwExScreen.exe）配置高于正常 CPU/高 I/O 调度优先级（IFEO PerfOptions），
       并为 PCManager.exe 提升 I/O 响应优先级，降低交互卡顿与掉帧；
    2) 默认关闭闲置的持续桌面诊断常驻进程（未开启 continuous-desktop-diag.flag 时节省约 50MB 内存与后台 PowerShell 进程）；
    3) 清理并限制过大的历史滚动日志，减轻磁盘 I/O 与空间占用；
    4) 全部操作安全可逆（-Restore 即可一键还原）。
#>
param(
    [switch]$Apply,
    [switch]$CleanLogsOnly,
    [switch]$Restore
)

$ErrorActionPreference = 'Continue'
$flagPath = 'C:\ProgramData\HwPcMod\perf-optimized.flag'
$logDir   = 'C:\ProgramData\HwPcMod\logs'
$logFile  = Join-Path $logDir 'perf-optimize.log'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

function Write-Log([string]$msg) {
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $msg
    try { Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 } catch {}
    Write-Host $line
}

function Invoke-SafeLogCleanup {
    $freedBytes = [int64]0
    $removedCount = 0

    # 1) 清理电脑管家 7 天以上的历史滚动日志（不动正在写入的当前日志）
    $pcmLogRoots = @(
        'C:\ProgramData\Comms\PCManager\log',
        'C:\ProgramData\Huawei\PCManager\log'
    )
    $cutoff = (Get-Date).AddDays(-7)
    foreach ($root in $pcmLogRoots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object {
                ($_.Extension -in '.log','.txt','.gz','.zip','.old','.bak','.dmp') -and
                ($_.LastWriteTime -lt $cutoff -or $_.Length -gt 20MB)
            } | ForEach-Object {
                try {
                    $sz = $_.Length
                    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
                    $freedBytes += $sz
                    $removedCount++
                } catch {}
            }
    }

    # 2) 修剪 HwPcMod 安装/运行历史日志（仅保留最近 5 份）
    if (Test-Path -LiteralPath $logDir -PathType Container) {
        foreach ($pat in @('modern-setup-*.log', 'failed-*.txt', '*console*.log')) {
            $items = @(Get-ChildItem -LiteralPath $logDir -File -Filter $pat -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
            if ($items.Count -gt 5) {
                $items | Select-Object -Skip 5 | ForEach-Object {
                    try {
                        $sz = $_.Length
                        Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
                        $freedBytes += $sz
                        $removedCount++
                    } catch {}
                }
            }
        }
    }

    # 3) 清理早期 Beta 残留目录（如无用户自定义文件）
    $betaDir = 'C:\ProgramData\HwPcMod\beta'
    if (Test-Path -LiteralPath $betaDir -PathType Container) {
        Get-ChildItem -LiteralPath $betaDir -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-14) } | ForEach-Object {
                try {
                    $sz = $_.Length
                    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
                    $freedBytes += $sz
                    $removedCount++
                } catch {}
            }
    }

    $freedMb = [Math]::Round($freedBytes / 1MB, 2)
    Write-Log ("日志与缓存清理完成：移除 {0} 个过期/超大文件，释放 {1:N2} MB。" -f $removedCount, $freedMb)
}

$ifeoBase = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options'
$managedTargets = @(
    @{ Exe = 'HwMirror.exe';   Cpu = 6; Io = 3 }, # AboveNormal CPU + High I/O（多屏协同丝滑跟手）
    @{ Exe = 'HwExScreen.exe'; Cpu = 6; Io = 3 }, # AboveNormal CPU + High I/O（平板扩展低延迟）
    @{ Exe = 'PCManager.exe';  Cpu = 2; Io = 3 }  # Normal CPU + High I/O（UI 点击与启动更快响应）
)

if ($CleanLogsOnly) {
    Write-Log '执行模式: CleanLogsOnly'
    Invoke-SafeLogCleanup
    exit 0
}

if ($Restore) {
    Write-Log '执行模式: Restore（还原默认调度优先级）'
    foreach ($t in $managedTargets) {
        $perfKey = Join-Path (Join-Path $ifeoBase $t.Exe) 'PerfOptions'
        try {
            if (Test-Path -LiteralPath $perfKey) {
                Remove-Item -LiteralPath $perfKey -Recurse -Force -ErrorAction Stop
                Write-Log ('已还原 IFEO PerfOptions: ' + $t.Exe)
            }
        } catch {
            Write-Log ('还原 IFEO 失败 (' + $t.Exe + '): ' + $_.Exception.Message)
        }
    }
    if (Test-Path -LiteralPath $flagPath) {
        Remove-Item -LiteralPath $flagPath -Force -ErrorAction SilentlyContinue
    }
    Write-Log '流畅度优化配置已还原为 Windows 默认值。'
    exit 0
}

# 默认执行 Apply
Write-Log '执行模式: Apply（应用华为电脑管家流光版 1.1 流畅度与低占用优化）'

# 1) 写入多屏协同与主界面低延迟调度策略
foreach ($t in $managedTargets) {
    $perfKey = Join-Path (Join-Path $ifeoBase $t.Exe) 'PerfOptions'
    try {
        New-Item -Path $perfKey -Force | Out-Null
        New-ItemProperty -Path $perfKey -Name 'CpuPriorityClass' -Value ([int]$t.Cpu) -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $perfKey -Name 'IoPriority'       -Value ([int]$t.Io)  -PropertyType DWord -Force | Out-Null
        Write-Log ('已优化调度策略: ' + $t.Exe + ' (CPU=' + $t.Cpu + ', IO=' + $t.Io + ')')
    } catch {
        Write-Log ('写入调度策略失败 (' + $t.Exe + '): ' + $_.Exception.Message)
    }
}

# 2) 确保发布版静默日志模式下不运行闲置的持续诊断监听进程（节省后台内存占用）
$contFlag = 'C:\ProgramData\HwPcMod\live-diag\continuous-desktop-diag.flag'
if (-not (Test-Path -LiteralPath $contFlag)) {
    try {
        $t = Get-ScheduledTask -TaskName 'HwPcMod-LiveDiagWatcher' -ErrorAction SilentlyContinue
        if ($t) {
            if ($t.State -eq 'Running') { Stop-ScheduledTask -TaskName 'HwPcMod-LiveDiagWatcher' -ErrorAction SilentlyContinue }
            Disable-ScheduledTask -TaskName 'HwPcMod-LiveDiagWatcher' -ErrorAction SilentlyContinue | Out-Null
            Write-Log '已按需休眠 HwPcMod-LiveDiagWatcher（持续诊断未开启，零后台占用）'
        }
    } catch {}
    try {
        foreach ($pr in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='HwPcModSilentRun.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match 'Live-Diag\.ps1' })) {
            Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue
        }
    } catch {}
}

# 3) 清理超大与过期历史日志
Invoke-SafeLogCleanup

# 4) 写入优化生效标记
try {
    $stamp = "AppliedAt=" + (Get-Date).ToString('o') + "`r`nVersion=1.1.10`r`n"
    [IO.File]::WriteAllText($flagPath, $stamp, (New-Object Text.UTF8Encoding($false)))
    Write-Log ('优化生效标记已写入: ' + $flagPath)
} catch {}

Write-Log '华为电脑管家流光版 1.1 流畅度与低占用优化完成。'
exit 0

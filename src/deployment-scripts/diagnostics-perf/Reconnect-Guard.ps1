#requires -Version 5.1
# 断连/服务崩溃/休眠唤醒恢复守护：
#   1. 监控华为协同核心服务，异常停止时按顺序重启并记录
#   2. 检测系统睡眠/休眠唤醒（墙钟跃迁 > 45 秒），若检测到残留僵尸 192.168.137.1 SoftAP 且无活跃投屏/扩展屏，安全重置 HiConnectivityService
#   3. 安装/维护期间检测到 installer.lock 时自动退避，绝不与补丁替换抢文件锁
param([int]$IntervalSeconds = 5, [int]$CooldownSeconds = 20)
$ErrorActionPreference = 'Continue'
$services = @('HiConnectivityService','HwDistributedMainService','HwPCCoreService')
$stateDir = 'C:\ProgramData\HwPcMod\reconnect-guard'
$lockFile = 'C:\ProgramData\HwPcMod\installer.lock'
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
$log = Join-Path $stateDir 'reconnect-guard.log'
function L([string]$m) { try { Add-Content -LiteralPath $log -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {} }
function DesktopLog([string]$m) {
    try {
        Add-Content -LiteralPath (Join-Path $stateDir '服务恢复.log') -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8
    } catch {}
}
function Test-InstallLockActive {
    if (-not (Test-Path -LiteralPath $lockFile)) { return $false }
    try {
        $age = ((Get-Date) - (Get-Item -LiteralPath $lockFile).LastWriteTime).TotalMinutes
        if ($age -gt 30) {
            Remove-Item -LiteralPath $lockFile -Force -ErrorAction SilentlyContinue
            return $false
        }
        return $true
    } catch { return $false }
}
function Test-HasActiveCollabSession {
    try {
        $p = Get-Process -Name 'HwMirror','HwExScreen' -ErrorAction SilentlyContinue
        return ($null -ne $p -and @($p).Count -gt 0)
    } catch { return $false }
}
function Test-HasZombieSoftAp {
    try {
        $ip = Get-NetIPAddress -IPAddress '192.168.137.1' -AddressFamily IPv4 -ErrorAction SilentlyContinue
        if (-not $ip) { return $false }
        # 仅当没有活跃 HwMirror / HwExScreen 时才判定为休眠残留的僵尸 SoftAP
        if (Test-HasActiveCollabSession) { return $false }
        return $true
    } catch { return $false }
}

L 'guard start (SYSTEM silent, wakeup + zombie-SoftAP enabled)'
$lastRestart = (Get-Date).AddSeconds(-$CooldownSeconds)
$lastTick = Get-Date

while ($true) {
    try {
        $now = Get-Date
        $tickDelta = ($now - $lastTick).TotalSeconds
        $lastTick = $now

        if (Test-InstallLockActive) {
            Start-Sleep -Seconds $IntervalSeconds
            continue
        }

        # 休眠/睡眠唤醒检测：单次 5s 轮询间隔超过 45 秒视为系统刚从休眠/现代待机唤醒
        if ($tickDelta -gt 45) {
            L ("system resume detected (gap={0:N0}s); waiting 4s for Wi-Fi/BT settle" -f $tickDelta)
            Start-Sleep -Seconds 4
            if (-not (Test-InstallLockActive) -and (Test-HasZombieSoftAp) -and ((Get-Date) - $lastRestart).TotalSeconds -ge $CooldownSeconds) {
                $lastRestart = Get-Date
                L 'post-resume zombie 192.168.137.1 SoftAP detected (no HwMirror/HwExScreen); restarting HiConnectivityService'
                DesktopLog '休眠唤醒后检测到残留 Wi-Fi Direct SoftAP (192.168.137.1)，正在重置连接服务以防重连卡死'
                try {
                    Restart-Service -Name 'HiConnectivityService' -Force -ErrorAction SilentlyContinue
                    L 'post-resume HiConnectivityService restart complete'
                } catch { L ('post-resume restart failed: ' + $_.Exception.Message) }
            }
        }

        $bad = @()
        foreach ($n in $services) {
            $s = Get-Service -Name $n -ErrorAction SilentlyContinue
            if ($s -and $s.Status -ne 'Running') { $bad += ($n + '=' + $s.Status) }
        }
        if ($bad.Count -gt 0 -and ((Get-Date) - $lastRestart).TotalSeconds -ge $CooldownSeconds) {
            if (Test-InstallLockActive) {
                Start-Sleep -Seconds $IntervalSeconds
                continue
            }
            $lastRestart = Get-Date
            L ('detected: ' + ($bad -join ', ') + '; restarting')
            DesktopLog ('检测到服务异常: ' + ($bad -join ', '))
            foreach ($n in $services) {
                try {
                    if (Test-InstallLockActive) { break }
                    $s = Get-Service -Name $n -ErrorAction SilentlyContinue
                    if ($s -and $s.Status -ne 'Running') {
                        Start-Service -Name $n -ErrorAction SilentlyContinue
                        for ($i = 0; $i -lt 20; $i++) {
                            Start-Sleep -Milliseconds 500
                            $s.Refresh()
                            if ($s.Status -eq 'Running') { break }
                        }
                        L ($n + ' -> ' + $s.Status)
                        DesktopLog ($n + ' -> ' + $s.Status)
                    }
                } catch { L ('restart ' + $n + ' failed: ' + $_.Exception.Message) }
            }
        }
    } catch { L ('loop error: ' + $_.Exception.Message) }
    Start-Sleep -Seconds $IntervalSeconds
}

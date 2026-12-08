#requires -Version 5.1
<#
.SYNOPSIS
    Inno 文件安装后 / Install-V2 运行前的预停止脚本：停华为服务、结束华为应用，避免 [Run] 阶段进程重新拉起后锁住 version.dll。
    以 setup 提权令牌（管理员）执行；失败只 WARN，不阻断安装。
#>
$ErrorActionPreference = 'Continue'
function Log { param([string]$m) Write-Host ('[preinstall-stop] ' + $m) }
Log '开始停止华为服务/应用...'
$known = @('HwPCCoreService','HiConnectivityService','HwDistributedMainService','PCManagerService','HwMdcService','HwSoundService','HwShareService','HwOs2EcService','MateBookService')
$disc = @()
try {
    $disc = @(Get-Service -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'Running' -and ($_.Name -match '(?i)^(Hw|Hi[A-Z]|MateBook|PCManager)' -or $_.DisplayName -match '(?i)Huawei|华为')
    } | ForEach-Object { $_.Name })
} catch { }
$services = @($known + $disc | Select-Object -Unique | Where-Object { $_ })
foreach ($svc in $services) {
    try {
        $s = Get-Service -Name $svc -ErrorAction Stop
        if ($s.Status -eq 'Running') { Stop-Service -Name $svc -Force -ErrorAction Stop; Log ('已停止服务: ' + $svc) }
    } catch { Log ('停止服务失败(继续): ' + $svc + ' - ' + $_.Exception.Message) }
}
try {
    schtasks /End /TN 'HwPcMod-HwSound' 2>$null | Out-Null
    Log '已停止 HwPcMod-HwSound 任务（保留，安装后重建/启动）'
} catch { }
$names = @('PCManager','HwMdcUI','HwMdcCenter','HwSoundUI','HwSoundDsp','HwSettings','WeLook','MessageCenterUI','HwMdcTool','MateBookService','HiCenter','HwShareUI','MonitorManage','MonitorManageStart','igfxext','HwrecSettings','PCManagerTray')
$emptyStreak = 0
for ($i = 1; $i -le 5; $i++) {
    foreach ($n in $names) {
        foreach ($p in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { }
        }
    }
    Start-Sleep -Seconds 1
    $left = @($names | ForEach-Object { @(Get-Process -Name $_ -ErrorAction SilentlyContinue) } | Where-Object { $_ })
    if ($left.Count -eq 0) { $emptyStreak++; Log ('进程为空（连续 {0}/2，尝试 {1}/5）' -f $emptyStreak, $i) }
    else { $emptyStreak = 0; Log ('仍有 {0} 个进程，重试 {1}/5...' -f $left.Count, $i) }
    if ($emptyStreak -ge 2) { Log '预停止完成（连续 2 次为空）'; exit 0 }
}
Log '预停止完成但仍有进程未退出（Install-V2 会再次 stop-loop）'
exit 0

#requires -Version 5.1
# 安装/更新超级终端/华为分享后台诊断监听任务（SYSTEM 权限，完整采集 admin 日志，桌面仅维护唯一一份 HwPcMod诊断日志.zip）
# 全部通过无窗口 GUI 启动器 HwPcModSilentRun.exe（CreateNoWindow=true）启动，杜绝 Windows 11 弹出黑色终端窗
param([switch]$NoPause)
$ErrorActionPreference = 'Continue'
$dir = 'C:\ProgramData\HwPcMod\live-diag'
$toolsDst = 'C:\ProgramData\HwPcMod\tools'
New-Item -ItemType Directory -Force -Path $dir, $toolsDst | Out-Null

# 先停旧任务与旧常驻进程（含 HwPcModSilentRun.exe），防止覆盖更新时出现文件占用 IOException
foreach ($oldTask in @('HwPcMod-LiveDiagWatcher','HwPcMod-ReconnectGuard')) {
    try { Stop-ScheduledTask -TaskName $oldTask -ErrorAction SilentlyContinue } catch {}
}
try {
    foreach ($pr in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='HwPcModSilentRun.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'Live-Diag\.ps1|Reconnect-Guard\.ps1|Collect-DesktopBundle\.ps1' })) {
        try { Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
    }
} catch {}

$src = Join-Path $PSScriptRoot 'Live-Diag.ps1'
$dst = Join-Path $dir 'Live-Diag.ps1'
if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination $dst -Force }
foreach ($name in @('Collect-DesktopBundle.ps1','Reconnect-Guard.ps1','Collect-Diag.ps1')) {
    $s = Join-Path $PSScriptRoot $name
    if (Test-Path -LiteralPath $s) { Copy-Item -LiteralPath $s -Destination (Join-Path $dir $name) -Force }
}

$silentSrc = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools\HwPcModSilentRun.exe'
$silentExe = Join-Path $toolsDst 'HwPcModSilentRun.exe'
if (Test-Path -LiteralPath $silentSrc) {
    $needCopySilent = $true
    if (Test-Path -LiteralPath $silentExe) {
        try {
            $hSrc = (Get-FileHash -LiteralPath $silentSrc -Algorithm SHA256).Hash
            $hDst = (Get-FileHash -LiteralPath $silentExe -Algorithm SHA256).Hash
            if ($hSrc -eq $hDst) { $needCopySilent = $false }
        } catch {}
    }
    if ($needCopySilent) {
        try { Copy-Item -LiteralPath $silentSrc -Destination $silentExe -Force -ErrorAction Stop } catch {}
    }
}
$useSilent = (Test-Path -LiteralPath $silentExe)

$guardScript = Join-Path $dir 'Reconnect-Guard.ps1'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$log = Join-Path $dir 'install.log'
function L([string]$m) { try { Add-Content -LiteralPath $log -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {} }
L ('install watcher silentLauncher=' + $useSilent)

# 解析当前交互登录用户的真实桌面目录（兼容 OneDrive 桌面重定向与管理员提权环境），写入兜底目标文件
function Resolve-UserDesktopPath {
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
                    if ($expanded -and (Test-Path -LiteralPath $expanded -PathType Container)) {
                        return $expanded
                    }
                }
                if ($prof) {
                    $cand = Join-Path $prof 'Desktop'
                    if (Test-Path -LiteralPath $cand -PathType Container) { return $cand }
                }
            }
        }
    } catch {}
    $d = [Environment]::GetFolderPath('Desktop')
    if ($d -and (Test-Path -LiteralPath $d -PathType Container) -and $d -notmatch '(?i)\\systemprofile\\') { return $d }
    return (Join-Path $env:PUBLIC 'Desktop')
}

$targetDesktop = Resolve-UserDesktopPath
try {
    [IO.File]::WriteAllText((Join-Path $dir 'desktop-target.txt'), $targetDesktop, (New-Object Text.UTF8Encoding($false)))
    L ('saved desktop target: ' + $targetDesktop)
} catch { L ('save desktop target failed: ' + $_.Exception.Message) }

# 先停旧任务与旧的 powershell 常驻进程，防止升级后残留旧版进程
foreach ($oldTask in @('HwPcMod-LiveDiagWatcher','HwPcMod-ReconnectGuard')) {
    try { Stop-ScheduledTask -TaskName $oldTask -ErrorAction SilentlyContinue } catch {}
}
try {
    foreach ($pr in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'Live-Diag\.ps1|Reconnect-Guard\.ps1|Collect-DesktopBundle\.ps1' })) {
        try { Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
    }
} catch {}

# 1) 诊断监听任务：以 SYSTEM 最高权限运行，零黑窗、零 UAC 弹窗、完整读取 PCManager\log\admin
# 发布版低占用策略：仅当用户开启了 continuous-desktop-diag.flag 时才开机自启并常驻；默认按需待机（0 MB 内存占用）
$contDiagFlag = Join-Path $dir 'continuous-desktop-diag.flag'
$contDiagOn = Test-Path -LiteralPath $contDiagFlag
try {
    if ($useSilent) {
        $action = New-ScheduledTaskAction -Execute $silentExe -Argument ('--wait "' + $dst + '"')
    } else {
        $action = New-ScheduledTaskAction -Execute $ps -Argument ('-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $dst + '"')
    }
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    $task = New-ScheduledTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'HwPcMod: silent single-file desktop diagnostics updater (SYSTEM)'
    Register-ScheduledTask -TaskName 'HwPcMod-LiveDiagWatcher' -InputObject $task -Force -ErrorAction Stop | Out-Null
    if ($contDiagOn) {
        Enable-ScheduledTask -TaskName 'HwPcMod-LiveDiagWatcher' -ErrorAction SilentlyContinue | Out-Null
        L ('live-diag task registered & enabled (continuous flag ON, silent=' + $useSilent + ')')
        try { Start-ScheduledTask -TaskName 'HwPcMod-LiveDiagWatcher' -ErrorAction SilentlyContinue; L 'live-diag task started' } catch {}
    } else {
        Disable-ScheduledTask -TaskName 'HwPcMod-LiveDiagWatcher' -ErrorAction SilentlyContinue | Out-Null
        L ('live-diag task registered in zero-footprint standby (continuous flag OFF, silent=' + $useSilent + ')')
    }
} catch {
    L ('live-diag task register failed: ' + $_.Exception.Message)
}

# 2) 服务恢复守护：以 SYSTEM 服务账号运行，完全脱离用户桌面会话（零窗口、不与安装锁冲突）
try {
    if ($useSilent) {
        $guardAction = New-ScheduledTaskAction -Execute $silentExe -Argument ('--wait "' + $guardScript + '"')
    } else {
        $guardAction = New-ScheduledTaskAction -Execute $ps -Argument ('-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $guardScript + '"')
    }
    $guardTrigger = New-ScheduledTaskTrigger -AtStartup
    $guardPrincipal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $guardSettings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName 'HwPcMod-ReconnectGuard' -Action $guardAction -Trigger $guardTrigger -Principal $guardPrincipal -Settings $guardSettings -Description 'HwPcMod: silent collaboration service guard (SYSTEM)' -Force -ErrorAction Stop | Out-Null
    try { Start-ScheduledTask -TaskName 'HwPcMod-ReconnectGuard' -ErrorAction SilentlyContinue } catch {}
    L ('reconnect guard registered (SYSTEM, silent=' + $useSilent + ')')
} catch { L ('reconnect guard register failed: ' + $_.Exception.Message) }

try {
    # 只保留“一键卸载”入口；诊断不创建桌面快捷方式
    foreach ($desk in @($targetDesktop, [Environment]::GetFolderPath('Desktop'), (Join-Path $env:PUBLIC 'Desktop')) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique) {
        foreach ($name in @('HwPcMod-诊断日志.lnk','HwPcMod-立即收集诊断.lnk')) {
            $lnkPath = Join-Path $desk $name
            if (Test-Path -LiteralPath $lnkPath) { Remove-Item -LiteralPath $lnkPath -Force -ErrorAction SilentlyContinue }
        }
    }
    L 'desktop diagnostic shortcuts removed'
} catch { L ('desktop shortcut cleanup failed: ' + $_.Exception.Message) }
if (-not $NoPause) { Read-Host '按回车关闭' }

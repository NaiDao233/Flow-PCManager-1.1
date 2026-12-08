#requires -Version 5.1
# 华为电脑管家 - 综合诊断日志收集（精简可靠版）
# Collect-Diag.ps1              -> 当前用户桌面 + 暂停
# Collect-Diag.ps1 -NoPause     -> 当前用户桌面 + 不暂停（一键安装后自动调用）
# Collect-Diag.ps1 -Auto        -> 静默后台调用（传 -OutZip 时直接输出到指定路径，不写桌面临时文件）
param([switch]$Auto,[switch]$NoPause,[string]$OutZip = '',[string]$ActiveUserSid = '')

$ErrorActionPreference = 'Continue'
# 交互模式自动 UAC 提权，确保能收集 C:\ProgramData\Comms\PCManager\log\admin 完整日志
if (-not $Auto -and -not $NoPause) {
    $isAdminCheck = $false
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $isAdminCheck = (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {}
    if (-not $isAdminCheck) {
        Write-Host '正在请求管理员权限以收集完整 PCManager 管理员日志...'
        try {
            $arg = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'
            Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $arg | Out-Null
            exit 0
        } catch {
            Write-Host ('管理员权限请求取消或失败，将以当前权限继续采集: ' + $_.Exception.Message)
        }
    }
}
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$hostName = $env:COMPUTERNAME
if ($OutZip) {
    $zipBase = $OutZip -replace '\.zip$', ''
    $work = Join-Path $env:TEMP ("HwPcMod-Diag-work-$stamp-" + [guid]::NewGuid().ToString('N').Substring(0,6))
} else {
    $zipBase = Join-Path ([Environment]::GetFolderPath('Desktop')) ("HwPcMod-Diag-$hostName-$stamp")
    if ($Auto) { $zipBase = Join-Path (Join-Path $env:PUBLIC 'Desktop') ("HwPcMod-Diag-$hostName-$stamp") }
    $work = $zipBase + '-files'
}
New-Item -ItemType Directory -Force -Path $work | Out-Null
$progress = Join-Path $work 'collector-progress.txt'
function P([string]$m) {
    try { Add-Content -LiteralPath $progress -Value ('[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {}
}
function Rel([string]$rel) {
    $p = Join-Path $work $rel
    New-Item -ItemType Directory -Force -Path (Split-Path $p -Parent) | Out-Null
    return $p
}
function SaveText([string]$rel, [string]$text) {
    try { [IO.File]::WriteAllText((Rel $rel), $text, (New-Object Text.UTF8Encoding($true))) } catch { P ('write fail ' + $rel) }
}
function SaveCmd([string]$rel, [string]$exe, [string]$arguments) {
    $tmp = $null
    try {
        $p = Rel $rel
        $tmp = [IO.Path]::GetTempFileName()
        $cmdLine = '"' + $exe + '" ' + $arguments + ' > "' + $tmp + '" 2>&1'
        & cmd.exe /d /s /c $cmdLine | Out-Null
        $bytes = [IO.File]::ReadAllBytes($tmp)
        $strictUtf8 = New-Object Text.UTF8Encoding($false, $true)
        try { $text = $strictUtf8.GetString($bytes) }
        catch {
            $oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
            $text = $oem.GetString($bytes)
        }
        [IO.File]::WriteAllText($p, ('##### ' + $exe + ' ' + $arguments + "`r`n" + $text), (New-Object Text.UTF8Encoding($true)))
    } catch { P ('cmd fail ' + $rel + ': ' + $_.Exception.Message) }
    finally { if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}
function CopyLog([string]$src, [string]$rel, [int]$tail = 0) {
    try {
        if (-not (Test-Path -LiteralPath $src -ErrorAction SilentlyContinue)) { return }
        $fi = Get-Item -LiteralPath $src -ErrorAction Stop
        $dest = Rel $rel
        if ($fi.Length -gt 10MB -and $tail -gt 0) {
            $content = Get-Content -LiteralPath $src -Encoding UTF8 -Tail $tail -ErrorAction Stop
            [IO.File]::WriteAllText($dest, ('##### ' + $src + ' size=' + $fi.Length + "`r`n" + ($content -join "`r`n")), (New-Object Text.UTF8Encoding($true)))
        } else {
            Copy-Item -LiteralPath $src -Destination $dest -Force -ErrorAction Stop
        }
    } catch { P ('copy fail ' + $src + ': ' + $_.Exception.Message) }
}
function CopyDirLogs([string]$srcDir, [string]$relDir, [string]$filter = '*.log', [int]$maxSizeMB = 60) {
    try {
        if (-not (Test-Path -LiteralPath $srcDir)) { return }
        New-Item -ItemType Directory -Force -Path (Rel $relDir) | Out-Null
        Get-ChildItem -LiteralPath $srcDir -File -Filter $filter -ErrorAction SilentlyContinue |
            Where-Object { $_.Length -lt ($maxSizeMB * 1MB) } |
            ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Rel ($relDir + '\' + $_.Name)) -Force -ErrorAction SilentlyContinue }
    } catch { P ('dir fail ' + $srcDir) }
}

P 'start'
$summary = New-Object Text.StringBuilder
[void]$summary.AppendLine('HwPcMod 诊断摘要  ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
[void]$summary.AppendLine('主机=' + $hostName + ' 用户=' + $env:USERNAME + ' Auto=' + $Auto)

# ---------- 0. 网卡识别（放最前面，方便一眼看到型号） ----------
$nicLines = New-Object System.Collections.ArrayList
try {
    P 'detect NIC'
    [void]$nicLines.Add('===== 网卡识别（自动采集） =====')
    [void]$nicLines.Add('采集时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    $allNet = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)
    $wifi = @($allNet | Where-Object { $_.InterfaceDescription -match '(?i)Wi-Fi|Wireless|WLAN|802\.11|MT7|MT79|AX2|BE2|RTL8|8852|FastConnect' })
    if ($wifi.Count -eq 0) {
        $wifi = @($allNet)
    }
    [void]$nicLines.Add('')
    [void]$nicLines.Add('---- 无线网卡 ----')
    foreach ($a in $wifi) {
        [void]$nicLines.Add('名称: ' + $a.Name)
        [void]$nicLines.Add('型号描述: ' + $a.InterfaceDescription)
        [void]$nicLines.Add('状态: ' + $a.Status + '   驱动版本: ' + $a.DriverVersion + '   驱动日期: ' + $a.DriverDate)
        [void]$nicLines.Add('MAC: ' + $a.MacAddress + '   PnP: ' + $a.PnPDeviceID)
        [void]$nicLines.Add('')
    }
    # 厂商推断
    $vendor = 'Unknown'
    $model = 'Unknown'
    $descAll = ($wifi | ForEach-Object { $_.InterfaceDescription }) -join ' | '
    $pnpAll = ($wifi | ForEach-Object { $_.PnPDeviceID }) -join ' | '
    if ($descAll -match '(?i)MediaTek|MT79|MT7[0-9]|RZ6\d\d|RZ7\d\d|13D3|0489' -or $pnpAll -match '(?i)VEN_14C3') { $vendor = 'MediaTek' }
    elseif ($descAll -match '(?i)Realtek|RTL|8852|0BDA' -or $pnpAll -match '(?i)VEN_10EC') { $vendor = 'Realtek' }
    elseif ($descAll -match '(?i)Intel|AX2|BE2|8087' -or $pnpAll -match '(?i)VEN_8086') { $vendor = 'Intel' }
    elseif ($descAll -match '(?i)Qualcomm|FastConnect|QCN|17CB' -or $pnpAll -match '(?i)VEN_17CB') { $vendor = 'Qualcomm' }
    foreach ($pat in @('MT\d{4}', 'RZ\d{3}', 'AX\d{3}', 'BE\d{3}', 'AC\s*\d{4}', 'RTL\d{4}[A-Z]*', '\b8852[BCDE]*\b', '\b\d{4}(CE|BE)\b', 'QCN\d{4}', 'FastConnect\s*\d+')) {
        $m = [regex]::Match($descAll, $pat, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($m.Success) { $model = $m.Value; break }
    }
    [void]$nicLines.Add('---- 结论 ----')
    [void]$nicLines.Add('无线网卡厂商: ' + $vendor)
    [void]$nicLines.Add('无线网卡型号: ' + $model)
    [void]$nicLines.Add('无线网卡描述: ' + $descAll)
    [void]$nicLines.Add('')

    # 蓝牙适配器（过滤掉微软枚举器/服务）
    $btAll = @(Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue)
    $btReal = @($btAll | Where-Object {
        $_.InstanceId -match '^(USB|PCI|SDIO)\\' -and
        $_.FriendlyName -match '(?i)Bluetooth|蓝牙' -and
        $_.FriendlyName -notmatch '(?i)Microsoft|RFCOMM|Transport|LE 通用|设备信息|通用访问|通用属性|Bluetooth LE 枚举器'
    })
    if ($btReal.Count -eq 0) {
        try {
            $btReal = @(Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue | Where-Object {
                $_.PNPDeviceID -match '^(USB|PCI|SDIO)\\' -and
                $_.Name -match '(?i)Bluetooth|蓝牙' -and
                $_.Name -notmatch '(?i)Microsoft|RFCOMM|Transport|LE 通用|设备信息|通用访问|通用属性|Bluetooth LE 枚举器'
            } | ForEach-Object { [pscustomobject]@{ FriendlyName=$_.Name; Status=$_.Status; InstanceId=$_.PNPDeviceID } })
        } catch {}
    }
    [void]$nicLines.Add('---- 蓝牙适配器 ----')
    if ($btReal.Count -eq 0) { [void]$nicLines.Add('未检测到独立蓝牙适配器') }
    foreach ($b in $btReal) {
        [void]$nicLines.Add('名称: ' + $b.FriendlyName + '   状态: ' + $b.Status)
        [void]$nicLines.Add('实例: ' + $b.InstanceId)
        $vidpid = [regex]::Match([string]$b.InstanceId, '(?i)VID_([0-9A-F]{4})&PID_([0-9A-F]{4})')
        if ($vidpid.Success) { [void]$nicLines.Add('VID/PID: ' + $vidpid.Groups[1].Value + '/' + $vidpid.Groups[2].Value) }
        [void]$nicLines.Add('')
    }
    # PCManager wifiType（从 HiConnectivityService 日志最新记录提取）
    $hiLog = 'C:\ProgramData\Comms\PCManager\log\admin\HiConnectivityService.log'
    $wifiType = '未找到'
    $wifiTypeSource = '日志'
    try {
        if (Test-Path -LiteralPath $hiLog) {
            $tail = Get-Content -LiteralPath $hiLog -Encoding UTF8 -Tail 3000 -ErrorAction SilentlyContinue
            $typeMatches = [regex]::Matches(($tail -join "`n"), 'wifiType:(\d+)')
            if ($typeMatches.Count -gt 0) { $wifiType = $typeMatches[$typeMatches.Count - 1].Groups[1].Value }
        }
    } catch {}
    if ($wifiType -eq '未找到') {
        $wifiType = switch ($vendor) {
            'Intel' { '0' }
            'Realtek' { '1' }
            'Qualcomm' { '3' }
            'MediaTek' { '4' }
            default { '未找到' }
        }
        if ($wifiType -ne '未找到') { $wifiTypeSource = '网卡厂商兜底' }
    }
    [void]$nicLines.Add('---- PCManager 内部识别 ----')
    [void]$nicLines.Add('wifiType: ' + $wifiType + '（0=Intel 1=Realtek 3=Qualcomm 4=未知/MTK；来源=' + $wifiTypeSource + '）')
    $bleCfg = 'C:\ProgramData\HwPcMod\ble-mode.json'
    $bleMode = '未设置'
    try {
        if (Test-Path -LiteralPath $bleCfg) { $bleMode = [string](Get-Content -LiteralPath $bleCfg -Raw -Encoding UTF8 | ConvertFrom-Json).mode }
    } catch { $bleMode = '读取失败' }
    $btDll = 'C:\Program Files\Huawei\PCManager\RealtekBTHuawei.dll'
    $btOrig = 'C:\Program Files\Huawei\PCManager\RealtekBTHuawei.orig.dll'
    $btHash = if (Test-Path -LiteralPath $btDll) { (Get-FileHash -LiteralPath $btDll -Algorithm SHA256).Hash } else { 'missing' }
    $btOrigHash = if (Test-Path -LiteralPath $btOrig) { (Get-FileHash -LiteralPath $btOrig -Algorithm SHA256).Hash } else { 'missing' }
    [void]$nicLines.Add('---- HwPcMod 蓝牙广播 ----')
    [void]$nicLines.Add('广播模式: ' + $bleMode)
    [void]$nicLines.Add('RealtekBTHuawei.dll: ' + $btHash)
    [void]$nicLines.Add('RealtekBTHuawei.orig.dll: ' + $btOrigHash)
    # Windows 移动热点 / Wi-Fi Direct 虚拟网卡冲突检测
    [void]$nicLines.Add('---- Windows 移动热点 / P2P 虚拟网卡冲突检查 ----')
    $hotspotConflict = $false
    try {
        $icssvc = Get-Service -Name 'icssvc' -ErrorAction SilentlyContinue
        if ($icssvc) { [void]$nicLines.Add('icssvc (Windows 移动热点服务): ' + $icssvc.Status) }
        $wfdIps = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
            $_.IPAddress -like '192.168.137.*'
        })
        foreach ($wip in $wfdIps) {
            $adp = Get-NetAdapter -InterfaceIndex $wip.InterfaceIndex -ErrorAction SilentlyContinue
            $desc = if ($adp) { $adp.InterfaceDescription + ' (' + $adp.Status + ')' } else { 'ifIndex=' + $wip.InterfaceIndex }
            [void]$nicLines.Add('192.168.137.x 占用: ' + $wip.IPAddress + ' -> ' + $desc)
            if ($icssvc -and $icssvc.Status -eq 'Running' -and $adp -and $adp.Status -eq 'Up') {
                $hotspotConflict = $true
            }
        }
        if ($hotspotConflict) {
            [void]$nicLines.Add('[告警] 检测到 Windows 移动热点正在占用 192.168.137.x / Wi-Fi Direct 虚拟网卡！这会导致多屏协同建链或视频流中断，请关闭「设置 -> 网络和 Internet -> 移动热点」后重试。')
        } elseif ($wfdIps.Count -eq 0) {
            [void]$nicLines.Add('未检测到 192.168.137.x 提前占用（正常）')
        }
    } catch { [void]$nicLines.Add('热点冲突检查异常: ' + $_.Exception.Message) }
    $wtsDll = 'C:\Program Files\Huawei\PCManager\wtsapi32.dll'
    $wtsHash = if (Test-Path -LiteralPath $wtsDll) { (Get-FileHash -LiteralPath $wtsDll -Algorithm SHA256).Hash } else { 'missing' }
    [void]$nicLines.Add('wtsapi32.dll: ' + $wtsHash)
    [void]$nicLines.Add('lan-first.flag: ' + (Test-Path -LiteralPath 'C:\ProgramData\HwPcMod\net-guard\lan-first.flag'))
    [void]$nicLines.Add('no-lan-ip.flag: ' + (Test-Path -LiteralPath 'C:\ProgramData\HwPcMod\net-guard\no-lan-ip.flag'))
} catch { [void]$nicLines.Add('网卡识别失败: ' + $_.Exception.Message) }
$nicText = ($nicLines -join "`r`n")
SaveText '00-网卡信息.txt' $nicText
foreach ($line in $nicLines) { [void]$summary.AppendLine($line) }
[void]$summary.AppendLine('')

# ---------- 1. 补丁/Mod 日志 ----------
P 'HwPcMod logs'
CopyDirLogs 'C:\ProgramData\HwPcMod\logs' 'HwPcMod\logs' '*.log' 60
foreach ($f in @('C:\ProgramData\HwPcMod\install-progress.txt','C:\ProgramData\HwPcMod\HwMdcMod.camera.log',
                 'C:\ProgramData\HwPcMod\synergy-guard\guard.log','C:\ProgramData\HwPcMod\nfcqr\install.log')) {
    $rel = $f.Replace('C:\ProgramData\', '')
    CopyLog $f $rel 3000
}
# 三模式 / P2P / HardwareHal / 实验模式数据
CopyLog 'C:\ProgramData\HwPcMod\ble-mode.json' 'ble-mode\ble-mode.json' 0
CopyLog 'C:\ProgramData\HwPcMod\ble-mode\set-mode.log' 'ble-mode\set-mode.log' 3000
CopyLog 'C:\ProgramData\HwPcMod\ble-mode\proxy.log' 'ble-mode\proxy.log' 5000
CopyLog 'C:\ProgramData\HwNicPatch\nicpatch.log' 'ble-mode\proxy-legacy.log' 5000
CopyLog 'C:\ProgramData\HwPcMod\p2p\set-mode.log' 'p2p\set-mode.log' 3000
CopyLog 'C:\ProgramData\HwPcMod\p2p\proxy.log' 'p2p\proxy.log' 5000
CopyLog 'C:\ProgramData\HwPcMod\p2p\auto-state.json' 'p2p\auto-state.json' 0
CopyLog 'C:\ProgramData\HwPcMod\tablet-gpu\inmem-bypass.log' 'tablet-gpu\inmem-bypass.log' 5000
CopyLog 'C:\ProgramData\HwPcMod\tablet-gpu\gpu-bypass.log' 'tablet-gpu\gpu-bypass.log' 2000
CopyLog 'C:\ProgramData\HwPcMod\hwmirror-patch\hardwarehal-patch.log' 'hwmirror-patch\hardwarehal-patch.log' 3000
CopyLog 'C:\ProgramData\HwPcMod\identity-v3\unified-identity.log' 'identity-v3\unified-identity.log' 3000
CopyDirLogs 'C:\ProgramData\HwPcMod\net-guard' 'net-guard' '*.*' 10
CopyDirLogs 'C:\ProgramData\HwPcMod\live-diag' 'live-diag' '*.log' 10
CopyLog 'C:\ProgramData\HwPcMod\live-diag\00-最近触发.txt' 'live-diag\00-最近触发.txt' 0
CopyDirLogs 'C:\ProgramData\HwPcMod\reconnect-guard' 'reconnect-guard' '*.log' 10
CopyDirLogs 'C:\ProgramData\HwPcMod\lab' 'HwPcMod-Lab' '*.jsonl' 20
CopyDirLogs 'C:\ProgramData\HwPcMod\lab' 'HwPcMod-Lab' '*.txt' 20
try {
    $labSrc = 'C:\ProgramData\HwPcMod\lab'
    if (Test-Path -LiteralPath $labSrc) {
        $labDst = Rel 'HwPcMod-Lab'
        New-Item -ItemType Directory -Force -Path $labDst | Out-Null
        Copy-Item -Path (Join-Path $labSrc '*') -Destination $labDst -Recurse -Force -ErrorAction SilentlyContinue
    }
} catch { }
if (Test-Path 'C:\ProgramData\HwPcMod\backup\mod-installer') {
    Get-ChildItem 'C:\ProgramData\HwPcMod\backup\mod-installer' -Directory -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 5 | ForEach-Object {
            foreach ($n in @('INSTALL-V2-REPORT.md','INSTALL-ERROR.md')) {
                $src = Join-Path $_.FullName $n
                if (Test-Path -LiteralPath $src) { CopyLog $src ('HwPcMod\' + $_.Name + '-' + $n) 0 }
            }
        }
}

# ---------- 2. PCManager 日志 ----------
P 'PCManager admin logs'
$admin = 'C:\ProgramData\Comms\PCManager\log\admin'
foreach ($n in @('HiConnectivityService.log','HiConnectivityService.1.log',
                 'HiViewSoftbus.log','HiViewSoftbus.1.log','HiViewSoftbus.2.log','HiViewSoftbus.3.log','HiViewSoftbus.4.log',
                 'HiViewConnectivity.log','HiViewConnectivity.1.log','HiViewConnectivity.2.log',
                 'HiViewSynergy.log','HiViewSynergy.1.log','HwMdcCenter.log','HwMdcCenter.1.log',
                 'HwDistributedMainService.log','HwDistributedMainService.1.log','HwPCCoreService.log',
                 'HiCenter.log','InstallLog.log','HwshareUI.log','HwExScreen.log','HwMirror.log')) {
    CopyLog (Join-Path $admin $n) ('PCManager-admin\' + $n) 20000
}
P 'PCManager usr logs'
$usr = 'C:\ProgramData\Comms\PCManager\log\usr'
foreach ($n in @('HwMdcUI.log','HwMdcUI.1.log','HiCenter.log','HwMirror.log','HiViewMirror.log',
                 'HwSettings.log','HilinkSdkServer.log','HilinkSdkServer.1.log',
                 'HwshareUI.log','HwMdcCenterHelper.log','ShareMenu.log','HwExScreen.log','HwTransferStation.log')) {
    CopyLog (Join-Path $usr $n) ('PCManager-usr\' + $n) 20000
}

# ---------- 3. 系统/设备 ----------
P 'system info'
try {
    [void]$summary.AppendLine('')
    [void]$summary.AppendLine('===== OS =====')
    [void]$summary.AppendLine((Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,BuildNumber,OSArchitecture | Format-List | Out-String))
    [void]$summary.AppendLine('===== 物理网卡 =====')
    [void]$summary.AppendLine((Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Select-Object Name,InterfaceDescription,Status,LinkSpeed,DriverVersion,DriverDate,MacAddress,PnPDeviceID | Format-List | Out-String))
    [void]$summary.AppendLine('===== 蓝牙 =====')
    [void]$summary.AppendLine((Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Select-Object Status,FriendlyName,InstanceId | Format-List | Out-String))
    [void]$summary.AppendLine('===== NFC =====')
    [void]$summary.AppendLine((Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.Class -match 'NFC|Proximity' -or $_.FriendlyName -match 'NFC|Near Field' } | Select-Object Status,Class,FriendlyName,InstanceId | Format-List | Out-String))
    [void]$summary.AppendLine('===== 服务 =====')
    [void]$summary.AppendLine((Get-Service HiConnectivityService,HwDistributedMainService,HwPCCoreService,MBAMainService,HMSCoreService -ErrorAction SilentlyContinue | Select-Object Name,Status,StartType | Format-List | Out-String))
    [void]$summary.AppendLine('===== PCManager 版本/补丁文件 =====')
    foreach ($f in @('C:\Program Files\Huawei\PCManager\PCManager.exe','C:\Program Files\Huawei\PCManager\HiConnectivityService.exe')) {
        if (Test-Path -LiteralPath $f) {
            $vi = (Get-Item -LiteralPath $f).VersionInfo
            [void]$summary.AppendLine($f + '  FileVersion=' + $vi.FileVersion + '  SHA256=' + (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash)
        }
    }
    [void]$summary.AppendLine('===== 计划任务 =====')
    try {
        foreach ($t in @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -match 'HwPcMod|SynergyGuard|NFC-QR|DiagCollector' })) {
            [void]$summary.AppendLine($t.TaskName + ' state=' + $t.State)
        }
    } catch {}
    SaveText '00-摘要.txt' $summary.ToString()
} catch { P ('summary fail ' + $_.Exception.Message) }
SaveCmd 'system\netadapter-advanced.txt' 'powershell.exe' '-NoProfile -Command "Get-NetAdapter -Physical | ForEach-Object { Get-NetAdapterAdvancedProperty -Name $_.Name -ErrorAction SilentlyContinue } | Format-List *"'
SaveCmd 'system\netsh-wlan-interfaces.txt' 'netsh.exe' 'wlan show interfaces'
SaveCmd 'system\netsh-wlan-drivers.txt' 'netsh.exe' 'wlan show drivers'
SaveCmd 'system\reg-nic-class.txt' 'reg.exe' 'query "HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}" /s'
SaveCmd 'system\reg-pcmanager.txt' 'reg.exe' 'query "HKLM\SOFTWARE\Huawei\PCManager" /s'
SaveCmd 'system\reg-hishare.txt' 'reg.exe' 'query "HKCU\SOFTWARE\Huawei\PCManager\HiShare" /s'

# ---------- 3b. Wi-Fi Direct / P2P 专项 ----------
P 'wifi direct / p2p'
try {
    $wd = New-Object System.Collections.ArrayList
    [void]$wd.Add('===== Wi-Fi Direct / P2P 专项 =====')
    [void]$wd.Add('采集时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    [void]$wd.Add('')
    [void]$wd.Add('--- Get-NetAdapter -IncludeHidden（含隐藏的 P2P 虚拟适配器）---')
    try {
        $hidden = @(Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Select-Object Name,InterfaceDescription,Status,DriverVersion,DriverDate,MacAddress,InterfaceIndex,InterfaceGuid,PnPDeviceID)
        [void]$wd.Add(($hidden | Format-List | Out-String))
    } catch { [void]$wd.Add('Get-NetAdapter -IncludeHidden 失败: ' + $_.Exception.Message) }
    [void]$wd.Add('--- PnP 网络设备中的 Wi-Fi Direct/P2P 项 ---')
    try {
        $p2p = @(Get-PnpDevice -PresentOnly:$false -Class Net -ErrorAction SilentlyContinue | Where-Object {
            $_.FriendlyName -match '(?i)Wi-Fi Direct|WiFi Direct|P2P|虚拟' -or $_.InstanceId -match '(?i)MS_?WIFIDIRECT|WIFIDIRECT'
        } | Select-Object Status,Class,FriendlyName,InstanceId)
        if ($p2p.Count -eq 0) { [void]$wd.Add('未找到 Wi-Fi Direct P2P 设备对象') } else { [void]$wd.Add(($p2p | Format-List | Out-String)) }
    } catch { [void]$wd.Add('Get-PnpDevice P2P 查询失败: ' + $_.Exception.Message) }
    [void]$wd.Add('--- netsh wlan show drivers（原样）---')
    [void]$wd.Add((& cmd.exe /d /s /c 'netsh.exe wlan show drivers' 2>&1 | Out-String))
    [void]$wd.Add('--- netsh wlan show interfaces ---')
    [void]$wd.Add((& cmd.exe /d /s /c 'netsh.exe wlan show interfaces' 2>&1 | Out-String))
    [void]$wd.Add('--- netsh wlan show hostednetwork ---')
    [void]$wd.Add((& cmd.exe /d /s /c 'netsh.exe wlan show hostednetwork' 2>&1 | Out-String))
    [void]$wd.Add('--- netsh wlan show settings ---')
    [void]$wd.Add((& cmd.exe /d /s /c 'netsh.exe wlan show settings' 2>&1 | Out-String))
    SaveText 'system\wifi-p2p-summary.txt' ($wd -join "`r`n")
} catch { P ('wifi p2p summary fail ' + $_.Exception.Message) }

try {
    $files = @(
        'C:\Program Files\Intel\WiFi\bin\MurocApi.dll',
        'C:\Program Files\Huawei\PCManager\murocapi.dll',
        'C:\Program Files\Huawei\PCManager\RealtekWiFi.dll',
    'C:\Program Files\Huawei\PCManager\RealtekBTHuawei.dll',
    'C:\Program Files\Huawei\PCManager\RealtekBTHuawei.orig.dll',
                        'C:\Program Files\Huawei\PCManager\HardwareHal.dll',
        'C:\Program Files\Huawei\PCManager\HwMirror.exe',
        'C:\Program Files\Huawei\PCManager\HwMirrorDragDropWnd.exe',
        'C:\Program Files\Huawei\PCManager\HiConnectivityService.exe',
        'C:\Program Files\Huawei\PCManager\PCManager.exe'
    )
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('===== 关键文件版本/哈希 =====')
    foreach ($f in $files) {
        if (Test-Path -LiteralPath $f) {
            $it = Get-Item -LiteralPath $f
            [void]$lines.Add($f)
            [void]$lines.Add('  Length=' + $it.Length + '  Version=' + $it.VersionInfo.FileVersion + '  SHA256=' + (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash)
        } else { [void]$lines.Add($f + '  <不存在>') }
    }
    SaveText 'system\key-files.txt' ($lines -join "`r`n")
} catch { P ('key files fail ' + $_.Exception.Message) }

SaveCmd 'system\netsh-wlan-drivers.txt' 'netsh.exe' 'wlan show drivers'
SaveCmd 'system\netsh-wlan-interfaces.txt' 'netsh.exe' 'wlan show interfaces'
SaveCmd 'system\netsh-wlan-hostednetwork.txt' 'netsh.exe' 'wlan show hostednetwork'
SaveCmd 'system\reg-intel-wireless.txt' 'reg.exe' 'query "HKLM\SOFTWARE\Intel\Wireless" /s'
SaveCmd 'system\reg-intel-wireless-wow64.txt' 'reg.exe' 'query "HKLM\SOFTWARE\WOW6432Node\Intel\Wireless" /s'
SaveCmd 'system\reg-pcmanager-full.txt' 'reg.exe' 'query "HKLM\SOFTWARE\Huawei\PCManager" /s'
SaveCmd 'system\reg-pcmanager-system.txt' 'reg.exe' 'query "HKU\S-1-5-18\Software\Huawei\PCManager" /s'
if (-not $ActiveUserSid) {
    try {
        $expProc = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($expProc) {
            $sidOut = Invoke-CimMethod -InputObject $expProc -MethodName GetOwnerSid -ErrorAction SilentlyContinue
            if ($sidOut -and $sidOut.Sid -match '^S-1-5-21-') { $ActiveUserSid = [string]$sidOut.Sid }
        }
    } catch {}
}
if ($ActiveUserSid) {
    SaveCmd 'system\reg-hishare.txt' 'reg.exe' ('query "HKU\' + $ActiveUserSid + '\SOFTWARE\Huawei\PCManager\HiShare" /s')
} else {
    SaveCmd 'system\reg-hishare.txt' 'reg.exe' 'query "HKCU\SOFTWARE\Huawei\PCManager\HiShare" /s'
}
SaveCmd 'system\reg-nic-class.txt' 'reg.exe' 'query "HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}" /s'
SaveCmd 'system\netsh-wlan-capabilities.txt' 'netsh.exe' 'wlan show wirelesscapabilities'

# ---------- 3c. 网络 / VPN / 防火墙 / 校园网路由深度诊断 ----------
P 'network vpn firewall'
try {
    $nv = New-Object System.Collections.ArrayList
    [void]$nv.Add('===== 网络 / VPN / 防火墙 / 校园网深度诊断 =====')
    [void]$nv.Add('采集时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    [void]$nv.Add('')
    [void]$nv.Add('--- 网络配置文件（Public 可能导致华为分享/多屏协同被防火墙拦截）---')
    try { [void]$nv.Add((Get-NetConnectionProfile -ErrorAction SilentlyContinue | Select-Object Name,InterfaceAlias,InterfaceIndex,NetworkCategory,IPv4Connectivity,IPv6Connectivity | Format-Table -AutoSize | Out-String)) } catch {}
    [void]$nv.Add('--- WcmSvc fMinimizeConnections（防插网线/连热点断 Wi-Fi 策略）---')
    try {
        $fmc = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WcmSvc\GroupPolicy' -Name 'fMinimizeConnections' -ErrorAction SilentlyContinue).fMinimizeConnections
        [void]$nv.Add('fMinimizeConnections = ' + $(if ($null -eq $fmc) { '<未设置/系统默认>' } else { [string]$fmc }))
    } catch {}
    [void]$nv.Add('')
    [void]$nv.Add('--- 疑似 VPN / TUN / 虚拟网卡检测 ---')
    try {
        $vpnAdapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
            $_.InterfaceDescription -match '(?i)Wintun|TUN|TAP|WireGuard|Tailscale|ZeroTier|Clash|Mihomo|sing-box|EasyTier|aTrust|Sangfor|OpenVPN|VMware|Hyper-V|vEthernet|VirtualBox|WSL|Radmin|Hamachi' -or
            $_.Name -match '(?i)Clash|Mihomo|sing-box|Meta|Tailscale|ZeroTier|EasyTier|WireGuard|VPN|TUN|vEthernet|VMware'
        })
        if ($vpnAdapters.Count -eq 0) { [void]$nv.Add('未检测到明显 VPN/TUN/虚拟网卡') }
        else { [void]$nv.Add(($vpnAdapters | Select-Object Name,InterfaceDescription,Status,InterfaceIndex,MacAddress | Format-Table -AutoSize | Out-String)) }
    } catch {}
    [void]$nv.Add('--- Windows 防火墙状态 ---')
    [void]$nv.Add((& cmd.exe /d /s /c 'netsh.exe advfirewall show allprofiles' 2>&1 | Out-String))
    [void]$nv.Add('--- 华为相关防火墙规则 ---')
    try {
        $fwRules = @(Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object {
            $_.DisplayName -match '(?i)Huawei|PCManager|HwMirror|HwMdc|HwDistributed|HiConnectivity|Hwshare|SoftBus|Synergy'
        } | Select-Object DisplayName,Direction,Action,Enabled,Profile)
        if ($fwRules.Count -eq 0) { [void]$nv.Add('未找到华为相关防火墙规则') }
        else { [void]$nv.Add(($fwRules | Format-Table -AutoSize | Out-String)) }
    } catch {}
    [void]$nv.Add('--- ipconfig /all ---')
    [void]$nv.Add((& cmd.exe /d /s /c 'ipconfig.exe /all' 2>&1 | Out-String))
    [void]$nv.Add('--- route print -4 ---')
    [void]$nv.Add((& cmd.exe /d /s /c 'route.exe print -4' 2>&1 | Out-String))
    SaveText 'system\network-vpn-firewall.txt' ($nv -join "`r`n")
} catch { P ('network vpn firewall fail ' + $_.Exception.Message) }

# ---------- 3d. Wi-Fi 7 (BE211/BE200) / WiFiCx / 蓝牙驱动底层 PnP 深度属性 ----------
P 'wifi bt deep'
try {
    $wb = New-Object System.Collections.ArrayList
    [void]$wb.Add('===== Wi-Fi / 蓝牙底层 PnP 与驱动深度信息 =====')
    [void]$wb.Add('采集时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    [void]$wb.Add('')
    $signedAll = @(Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue | Where-Object { $_.DeviceClass -in @('NET','BLUETOOTH') })
    [void]$wb.Add('--- 物理无线网卡驱动与 HardwareID 详情 ---')
    foreach ($na in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -match '(?i)Wi-?Fi|Wireless|WLAN|802\.11|MT7|AX2|BE2|RTL8|8852|8922|FastConnect|Killer' })) {
        [void]$wb.Add('Adapter: ' + $na.Name + ' | ' + $na.InterfaceDescription + ' | Status=' + $na.Status + ' | LinkSpeed=' + $na.LinkSpeed + ' | NdisVersion=' + $na.NdisVersion)
        [void]$wb.Add('  PnP=' + $na.PnPDeviceID)
        $sd = $signedAll | Where-Object { $_.DeviceID -eq $na.PnPDeviceID } | Select-Object -First 1
        if ($sd) {
            [void]$wb.Add('  HardWareID=' + $sd.HardWareID)
            [void]$wb.Add('  DriverVersion=' + $sd.DriverVersion + ' | DriverDate=' + $sd.DriverDate + ' | InfName=' + $sd.InfName + ' | Provider=' + $sd.DriverProviderName)
        }
        [void]$wb.Add('')
    }
    [void]$wb.Add('--- 物理蓝牙适配器驱动与 HardwareID 详情 ---')
    foreach ($sd in @($signedAll | Where-Object {
        $_.DeviceClass -eq 'BLUETOOTH' -and $_.DeviceID -match '^(USB|PCI|SDIO)\\' -and $_.DeviceName -notmatch '(?i)Microsoft|RFCOMM|Transport|枚举器|通用'
    })) {
        [void]$wb.Add('BT: ' + $sd.DeviceName + ' | DeviceID=' + $sd.DeviceID)
        [void]$wb.Add('  HardWareID=' + $sd.HardWareID)
        [void]$wb.Add('  DriverVersion=' + $sd.DriverVersion + ' | DriverDate=' + $sd.DriverDate + ' | InfName=' + $sd.InfName + ' | Provider=' + $sd.DriverProviderName)
        [void]$wb.Add('')
    }
    SaveText 'system\wifi-bt-deep.txt' ($wb -join "`r`n")
} catch { P ('wifi bt deep fail ' + $_.Exception.Message) }

# ---------- 3e. r21 一机一码身份与 NFC 一致性审计（脱敏） ----------
P 'identity nfc audit'
try {
    $ida = New-Object System.Collections.ArrayList
    [void]$ida.Add('===== r21 统一唯一 SN 与 NFC 一致性审计（已脱敏）=====')
    [void]$ida.Add('采集时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    $maskSn = {
        param([string]$s)
        if (-not $s) { return '<空>' }
        if ($s.Length -ge 12) { return ($s.Substring(0, 7) + '****' + $s.Substring($s.Length - 4)) }
        return ($s.Substring(0, [Math]::Min(3, $s.Length)) + '****')
    }
    $idJson = 'C:\ProgramData\HwPcMod\identity-v3\machine-identity.json'
    $expectedSn = $null
    if (Test-Path -LiteralPath $idJson) {
        try {
            $obj = Get-Content -LiteralPath $idJson -Raw -Encoding UTF8 | ConvertFrom-Json
            $expectedSn = [string]$obj.sn
            [void]$ida.Add('machine-identity.json: 存在')
            [void]$ida.Add('  SN(脱敏): ' + (& $maskSn $expectedSn) + ' (len=' + $expectedSn.Length + ')')
            if ($obj.udid) {
                $u = [string]$obj.udid
                $uMask = if ($u.Length -ge 12) { $u.Substring(0, 6) + '...' + $u.Substring($u.Length - 6) } else { $u }
                [void]$ida.Add('  UDID(脱敏): ' + $uMask)
            }
            if ($obj.createdAt) { [void]$ida.Add('  createdAt: ' + $obj.createdAt) }
        } catch { [void]$ida.Add('machine-identity.json 读取失败: ' + $_.Exception.Message) }
    } else {
        [void]$ida.Add('machine-identity.json: <不存在（可能是 r20 或更早版本）>')
    }
    $latin1 = [Text.Encoding]::GetEncoding('ISO-8859-1')
    function Count-StringFast([string]$hay, [string]$needle) {
        if (-not $hay -or -not $needle) { return 0 }
        return [regex]::Matches($hay, [regex]::Escape($needle)).Count
    }
    [void]$ida.Add('')
    [void]$ida.Add('--- 未签名身份 DLL 扫描 ---')
    foreach ($dllPath in @(
        'C:\Program Files\Huawei\PCManager\version.dll',
        'C:\Program Files\Huawei\PCManager\HwPcModHook.dll',
        'C:\Program Files\Huawei\PCManager\components\PCOptimization\version.dll'
    )) {
        if (-not (Test-Path -LiteralPath $dllPath)) { [void]$ida.Add($dllPath + ' : <不存在>'); continue }
        try {
            $rawB = [IO.File]::ReadAllBytes($dllPath)
            $sA = $latin1.GetString($rawB)
            $sW = [Text.Encoding]::Unicode.GetString($rawB)
            $o1 = (Count-StringFast $sA '5EKPM18320000397') + (Count-StringFast $sW '5EKPM18320000397')
            $o2 = (Count-StringFast $sA 'JGHPM23515001668') + (Count-StringFast $sW 'JGHPM23515001668')
            $nA = if ($expectedSn) { Count-StringFast $sA $expectedSn } else { -1 }
            $nW = if ($expectedSn) { Count-StringFast $sW $expectedSn } else { -1 }
            [void]$ida.Add($dllPath + ' : newA=' + $nA + ' newW=' + $nW + ' legacy5EK=' + $o1 + ' legacyJGH=' + $o2)
        } catch { [void]$ida.Add($dllPath + ' : 扫描异常 ' + $_.Exception.Message) }
    }
    [void]$ida.Add('')
    [void]$ida.Add('--- NFC 二维码配置检查 ---')
    $nfcCandidates = @(
        'C:\ProgramData\HwPcMod\nfcqr\src\bin\Release\net8.0-windows\nfcqr.ini',
        'C:\ProgramData\HwPcMod\nfcqr\nfcqr.ini',
        'C:\Program Files\Huawei\PCManager\nfcqr\nfcqr.ini',
        'C:\Program Files\Huawei\PCManager\nfcqr.ini',
        'C:\Program Files\HwPcMod Full 2.0\nfcqr\nfcqr.ini'
    )
    foreach ($ini in $nfcCandidates) {
        if (-not (Test-Path -LiteralPath $ini)) { continue }
        try {
            $txt = Get-Content -LiteralPath $ini -Raw -Encoding UTF8
            $snM = [regex]::Match($txt, '(?im)^\s*sn\s*=\s*([^\r\n]+)')
            $macM = [regex]::Match($txt, '(?im)^\s*mac\s*=\s*([^\r\n]+)')
            $iniSn = if ($snM.Success) { $snM.Groups[1].Value.Trim() } else { '' }
            $iniMac = if ($macM.Success) { $macM.Groups[1].Value.Trim() } else { '' }
            $matchStr = if ($expectedSn -and $iniSn -eq $expectedSn) { 'MATCH' } elseif (-not $expectedSn) { 'NO_EXPECTED' } else { 'MISMATCH' }
            [void]$ida.Add($ini + ' : sn=' + (& $maskSn $iniSn) + ' (' + $matchStr + ') | mac=' + $(if ($iniMac.Length -ge 6) { $iniMac.Substring(0,6) + '******' } else { $iniMac }))
        } catch {}
    }
    SaveText 'system\identity-nfc-audit.txt' ($ida -join "`r`n")
} catch { P ('identity nfc audit fail ' + $_.Exception.Message) }

# ---------- 3f. 华为进程加载模块（验证 wtsapi32/代理是否注入）与官方签名审计 ----------
P 'process modules and signatures'
try {
    $pm = New-Object System.Collections.ArrayList
    [void]$pm.Add('===== 华为运行进程与关键 DLL 注入状态 =====')
    [void]$pm.Add('采集时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    $watchDlls = @('wtsapi32.dll','RealtekBTHuawei.dll','RealtekWiFi.dll','MultiMediaCodec.dll','version.dll','HwPcModHook.dll','HardwareHal.dll','murocapi.dll','libsoftbus_server.dll','SynergyService.dll')
    foreach ($pname in @('PCManager','HwMdcCenter','HwDistributedMainService','HiConnectivityService','HwMirror','HwExScreen','HwshareUI','HwPCCoreService','MBAMainService')) {
        $procs = @(Get-Process -Name $pname -ErrorAction SilentlyContinue)
        if ($procs.Count -eq 0) {
            [void]$pm.Add($pname + ' : <未运行>')
            continue
        }
        foreach ($pr in $procs) {
            try {
                $mods = @($pr.Modules | Where-Object { $watchDlls -contains $_.ModuleName } | ForEach-Object { $_.ModuleName + '(' + $_.FileName + ')' })
                [void]$pm.Add($pname + ' (PID=' + $pr.Id + ') : ' + $(if ($mods.Count -gt 0) { $mods -join ' | ' } else { '<无目标模块>' }))
            } catch {
                [void]$pm.Add($pname + ' (PID=' + $pr.Id + ') : <读取模块受限: ' + $_.Exception.Message + '>')
            }
        }
    }
    [void]$pm.Add('')
    [void]$pm.Add('===== 关键文件 Authenticode 签名与哈希审计 =====')
    foreach ($sf in @(
        'C:\Program Files\Huawei\PCManager\PCManager.exe',
        'C:\Program Files\Huawei\PCManager\MultiMediaCodec.dll',
        'C:\Program Files\Huawei\PCManager\libdeviceauth_service.dll',
        'C:\Program Files\Huawei\PCManager\plugins\SynergyService.dll',
        'C:\Program Files\Huawei\PCManager\libsoftbus_server.dll',
        'C:\Program Files\Huawei\PCManager\RealtekBTHuawei.dll',
        'C:\Program Files\Huawei\PCManager\RealtekWiFi.dll',
        'C:\Program Files\Huawei\PCManager\HardwareHal.dll',
        'C:\Program Files\Huawei\PCManager\wtsapi32.dll',
        'C:\Program Files\Huawei\PCManager\version.dll',
        'C:\Program Files\Huawei\PCManager\HwPcModHook.dll'
    )) {
        if (-not (Test-Path -LiteralPath $sf)) { [void]$pm.Add($sf + ' : <不存在>'); continue }
        try {
            $sig = Get-AuthenticodeSignature -LiteralPath $sf -ErrorAction SilentlyContinue
            $subj = if ($sig -and $sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { '<无签名>' }
            $h = (Get-FileHash -LiteralPath $sf -Algorithm SHA256).Hash.Substring(0, 16)
            [void]$pm.Add(([IO.Path]::GetFileName($sf)).PadRight(28) + ' Status=' + ([string]$sig.Status).PadRight(12) + ' SHA256=' + $h + '... Signer=' + $subj)
        } catch { [void]$pm.Add($sf + ' : 检查失败 ' + $_.Exception.Message) }
    }
    SaveText 'system\process-modules-sig.txt' ($pm -join "`r`n")
} catch { P ('process modules sig fail ' + $_.Exception.Message) }

try {
    $osg = New-Object System.Collections.ArrayList
    [void]$osg.Add('===== OS / 区域 / 显卡 / 无线服务 =====')
    [void]$osg.Add((Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,BuildNumber,OSArchitecture,Locale, MUILanguages | Format-List | Out-String))
    [void]$osg.Add('--- Get-WinSystemLocale ---')
    [void]$osg.Add((Get-WinSystemLocale | Format-List | Out-String))
    [void]$osg.Add('--- Get-WinUserLanguageList ---')
    [void]$osg.Add((Get-WinUserLanguageList | Format-List | Out-String))
    [void]$osg.Add('--- 显卡 ---')
    [void]$osg.Add((Get-CimInstance Win32_VideoController | Select-Object Name,DriverVersion,DriverDate,VideoProcessor,AdapterRAM,Status | Format-List | Out-String))
    [void]$osg.Add('--- 无线/P2P 相关服务 ---')
    [void]$osg.Add((Get-Service WlanSvc,WiFiDirect,HiConnectivityService,HwDistributedMainService,HwPCCoreService,MBAMainService,HMSCoreService,HmdfsPcSvc_HwMae,HmdfsPhoneSvc_HwMae,HmdfsOfficeSvc_HwMae -ErrorAction SilentlyContinue | Select-Object Name,Status,StartType | Format-List | Out-String))
    SaveText 'system\os-locale-gpu-services.txt' ($osg -join "`r`n")
} catch { P ('osg fail ' + $_.Exception.Message) }
# ---------- 4. 事件日志 ----------
P 'event logs'
try {
    $start = (Get-Date).AddDays(-4)
    $ev = Get-WinEvent -FilterHashtable @{LogName='Application';StartTime=$start} -MaxEvents 3000 -ErrorAction SilentlyContinue |
        Where-Object { $_.ProviderName -match 'Application Error|Windows Error Reporting|\.NET Runtime' -or $_.Message -match 'HiConnectivity|HwDistributed|PCManager|HwMdc|NFC|Huawei|Realtek|MediaTek|HwMirror|HardwareHal|WiFiDirect|P2P' } |
        Select-Object TimeCreated,Id,ProviderName,LevelDisplayName,Message
    SaveText 'events\application.txt' (($ev | Format-List | Out-String))
} catch { P 'app events fail' }
try {
    $ev = Get-WinEvent -FilterHashtable @{LogName='System';StartTime=(Get-Date).AddDays(-4)} -MaxEvents 3000 -ErrorAction SilentlyContinue |
        Where-Object { $_.Id -in @(7000,7009,7011,7031,7034,7036) -or $_.Message -match 'HiConnectivity|HwDistributed|PCManager|HwMdc|Huawei' } |
        Select-Object TimeCreated,Id,ProviderName,LevelDisplayName,Message
    SaveText 'events\system.txt' (($ev | Format-List | Out-String))
} catch { P 'sys events fail' }
try {
    $ev = Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-WLAN-AutoConfig/Operational';StartTime=(Get-Date).AddDays(-3)} -MaxEvents 1000 -ErrorAction SilentlyContinue |
        Select-Object TimeCreated,Id,LevelDisplayName,Message
    SaveText 'events\wlan-autoconfig.txt' (($ev | Format-List | Out-String))
} catch { P 'wlan events fail' }

# ---------- 5. WER ----------
P 'WER'
try {
    $dest = Rel 'WER'
    $n = 0
    foreach ($base in @((Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive'),(Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue'))) {
        if (-not (Test-Path $base)) { continue }
        Get-ChildItem $base -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-7) -and $_.Name -match 'HiConnectivity|HwMdc|PCManager|Huawei|NFC|Bth|Wlan|Realtek|MediaTek|HwMirror|HardwareHal|HwMirrorDragDropWnd|PcOptimization' } |
            Select-Object -First 20 | ForEach-Object {
                if ($n -lt 30) { try { Copy-Item $_.FullName -Destination (Join-Path $dest $_.Name) -Recurse -Force -ErrorAction SilentlyContinue; $n++ } catch {} }
            }
    }
} catch { P 'wer fail' }

# ---------- 6. 打包 ----------
P 'zip'
try {
    $zip = $zipBase + '.zip'
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path (Join-Path $work '*') -DestinationPath $zip -CompressionLevel Optimal -Force
    P ('done ' + $zip)
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host ''
    Write-Host ('[完成] 诊断日志：' + $zip) -ForegroundColor Green
    if (-not $Auto) { try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $zip + '"') } catch {} }
} catch {
    P ('zip fail ' + $_.Exception.Message)
    Write-Host ('[提示] 日志目录：' + $work) -ForegroundColor Yellow
}
if (-not $Auto -and -not $NoPause) { Read-Host '按回车键退出' }
exit 0

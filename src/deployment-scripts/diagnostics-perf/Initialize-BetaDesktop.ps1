#requires -Version 5.1
# Beta 桌面诊断目录初始化：只生成一个固定目录，不生成散落 zip
param([string]$PackageDir, [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager')
$ErrorActionPreference = 'Continue'
$desk = [Environment]::GetFolderPath('Desktop')
if (-not $desk -or -not (Test-Path -LiteralPath $desk)) { $desk = Join-Path $env:PUBLIC 'Desktop' }
$bundle = 'C:\ProgramData\HwPcMod\beta'
New-Item -ItemType Directory -Force -Path $bundle | Out-Null
$enc = New-Object Text.UTF8Encoding($true)
function W([string]$name, [string[]]$lines) { [IO.File]::WriteAllText((Join-Path $bundle $name), (($lines -join "`r`n") + "`r`n"), $enc) }
$now = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
W '00-安装报告.txt' @(
    '华为电脑管家增强版 1.1beta6 诊断',
    ('生成时间: ' + $now),
    ('安装包目录: ' + $PackageDir),
    ('电脑管家目录: ' + $PcManagerDir),
    '',
    '状态文件：',
    ('安装退出文件: ' + (Join-Path $PackageDir 'install-v2-exit.txt')),
    ('失败摘要: ' + (Join-Path 'C:\ProgramData\HwPcMod\logs' 'install-v2-LAST-FAILURE.txt')),
    '',
    '说明：本目录只用于 Beta 反馈；正式版不会生成桌面日志。'
)
$sys = @()
$sys += '--- 系统 ---'
try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop; $sys += ($os.Caption + ' ' + $os.Version + ' build ' + $os.BuildNumber) } catch {}
try { $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop; $sys += ($cs.Manufacturer + ' / ' + $cs.Model) } catch {}
try { Get-CimInstance Win32_BIOS -ErrorAction Stop | ForEach-Object { $sys += ('BIOS: ' + $_.Manufacturer + ' ' + $_.SMBIOSBIOSVersion) } } catch {}
$sys += ''
$sys += '--- 无线网卡 ---'
try { Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object InterfaceDescription -match '(?i)Wi-?Fi|Wireless|WLAN|802\.11|8852|8822|8821|8922' | ForEach-Object { $sys += ($_.InterfaceDescription + ' | ' + $_.Status + ' | ' + $_.DriverVersion + ' | ' + $_.PnPDeviceID) } } catch {}
$sys += ''
$sys += '--- 蓝牙 ---'
try { Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Where-Object Status -eq 'OK' | ForEach-Object { $sys += ($_.FriendlyName + ' | ' + $_.InstanceId) } } catch {}
$sys += ''
$sys += '--- 服务 ---'
try { Get-Service HiConnectivityService,HwDistributedMainService,HwPCCoreService,MBAMainService,HMSCoreService -ErrorAction SilentlyContinue | ForEach-Object { $sys += ($_.Name + '=' + $_.Status) } } catch {}
$sys += ''
$sys += '--- 计划任务 ---'
try { Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object TaskName -match 'HwPcMod' | ForEach-Object { $sys += ($_.TaskName + ' | ' + $_.State) } } catch {}
W '01-系统信息.txt' $sys
$comp = Join-Path $bundle '03-组件状态.txt'
$lines = @('--- HwPcMod 组件 ---')
try {
    Get-ChildItem 'C:\Program Files\Huawei\PCManager' -File -ErrorAction SilentlyContinue | Where-Object Name -match '^HwPcMod' | ForEach-Object {
        $lines += ($_.Name + ' | ' + $_.Length + ' | ' + $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm') + ' | ' + (Get-FileHash $_.FullName -Algorithm SHA256).Hash)
    }
} catch {}
$lines += ''
$lines += '--- HwPcMod Full 2.0 ---'
try {
    $app = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs\HwPcMod Full 2.0'
    if (Test-Path $app) { Get-ChildItem $app -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $lines += ($_.FullName.Substring($app.Length+1) + ' | ' + $_.Length + ' | ' + $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm')) } }
} catch {}
W '03-组件状态.txt' $lines
Write-Host ('Beta 诊断目录: ' + $bundle)
exit 0

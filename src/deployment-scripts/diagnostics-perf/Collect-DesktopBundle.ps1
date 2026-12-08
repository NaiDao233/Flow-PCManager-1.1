#requires -Version 5.1
# 桌面只维护唯一一份可直接上传的完整诊断包：HwPcMod诊断日志.zip（在原文件上自动更新）
param(
    [string]$AppDir = '',
    [switch]$Auto,
    [switch]$NoCollector,
    [int]$DelaySeconds = 0,
    [string]$Reason = 'manual'
)
$ErrorActionPreference = 'Continue'
if ($DelaySeconds -gt 0) {
    Start-Sleep -Seconds $DelaySeconds
}

# 解析交互登录用户的真实桌面目录与 SID（兼容 SYSTEM 计划任务与 OneDrive 桌面重定向）
function Resolve-InteractiveUserContext {
    $sid = ''
    $desk = ''
    try {
        $exp = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($exp) {
            $sidRes = Invoke-CimMethod -InputObject $exp -MethodName GetOwnerSid -ErrorAction SilentlyContinue
            if ($sidRes -and $sidRes.Sid -match '^S-1-5-21-') {
                $sid = [string]$sidRes.Sid
                $prof = (Get-ItemProperty -LiteralPath ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\" + $sid) -Name ProfileImagePath -ErrorAction SilentlyContinue).ProfileImagePath
                $usf = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
                $raw = (Get-ItemProperty -LiteralPath $usf -Name Desktop -ErrorAction SilentlyContinue).Desktop
                if ($raw) {
                    $expanded = if ($prof) { $raw -replace '(?i)%USERPROFILE%', $prof } else { [Environment]::ExpandEnvironmentVariables($raw) }
                    if ($expanded -and (Test-Path -LiteralPath $expanded -PathType Container)) { $desk = $expanded }
                }
                if (-not $desk -and $prof) {
                    $cand = Join-Path $prof 'Desktop'
                    if (Test-Path -LiteralPath $cand -PathType Container) { $desk = $cand }
                }
            }
        }
    } catch {}
    if (-not $desk) {
        $hint = 'C:\ProgramData\HwPcMod\live-diag\desktop-target.txt'
        if (Test-Path -LiteralPath $hint) {
            try {
                $saved = (Get-Content -LiteralPath $hint -Raw -Encoding UTF8).Trim()
                if ($saved -and (Test-Path -LiteralPath $saved -PathType Container)) { $desk = $saved }
            } catch {}
        }
    }
    if (-not $desk) {
        $d = [Environment]::GetFolderPath('Desktop')
        if ($d -and (Test-Path -LiteralPath $d -PathType Container) -and $d -notmatch '(?i)\\systemprofile\\') { $desk = $d }
    }
    if (-not $desk) { $desk = Join-Path $env:PUBLIC 'Desktop' }
    return @{ Sid = $sid; Desktop = $desk }
}

$ctx = Resolve-InteractiveUserContext
$desk = $ctx.Desktop
$activeSid = $ctx.Sid
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$finalZip = Join-Path $desk 'HwPcMod诊断日志.zip'
$stageZip = Join-Path $env:TEMP ('HwPcModDiag-stage-' + $stamp + '.zip')
$work = Join-Path $env:TEMP ('HwPcModDiag-' + $stamp)
Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $stageZip -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $work | Out-Null
$status = @()
function L([string]$m) { $script:status += $m; try { Add-Content -LiteralPath (Join-Path $work '00-采集过程.log') -Value ('[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {} }

L ('start 华为电脑管家流光版 1.1 (1.1.10) single-zip target=' + $finalZip + ' auto=' + [bool]$Auto + ' delay=' + $DelaySeconds + ' reason=' + $Reason + ' sid=' + $activeSid)
$zip = $null
if (-not $NoCollector) {
    $collector = Join-Path $PSScriptRoot 'Collect-Diag.ps1'
    if (-not (Test-Path -LiteralPath $collector) -and $AppDir) {
        $collector = Join-Path $AppDir 'extras\diag\Collect-Diag.ps1'
    }
    if (Test-Path -LiteralPath $collector) {
        try {
            $collectorZip = Join-Path $env:TEMP ('HwPcMod-Diag-inner-' + $stamp + '.zip')
            Remove-Item -LiteralPath $collectorZip -Force -ErrorAction SilentlyContinue
            $cArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$collector,'-Auto','-NoPause','-OutZip',$collectorZip)
            if ($activeSid) { $cArgs += @('-ActiveUserSid', $activeSid) }
            & powershell.exe @cArgs 2>&1 | Out-Null
            if (Test-Path -LiteralPath $collectorZip -PathType Leaf) {
                $zip = $collectorZip
            }
            L ('collector done zip=' + $zip)
        } catch { L ('collector failed: ' + $_.Exception.Message) }
    } else { L 'collector missing' }
} else { L 'collector skipped' }

$collectorDir = Join-Path $work '_collector'
$adminLogCount = 0
if ($zip -and (Test-Path -LiteralPath $zip)) {
    try {
        Expand-Archive -LiteralPath $zip -DestinationPath $collectorDir -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
        $adminDir = Join-Path $collectorDir 'PCManager-admin'
        if (Test-Path -LiteralPath $adminDir) {
            $adminLogCount = @(Get-ChildItem -LiteralPath $adminDir -File -ErrorAction SilentlyContinue).Count
        }
        L ('collector zip extracted; PCManager-admin files=' + $adminLogCount)
    } catch { L ('collector zip extract failed: ' + $_.Exception.Message) }
}

# 把安装/运行期状态放进 zip，不依赖桌面文件夹
try {
    foreach ($item in @(
        @{ Source='C:\ProgramData\HwPcMod\beta'; Dest='HwPcMod-状态\beta' },
        @{ Source='C:\ProgramData\HwPcMod\live-diag'; Dest='HwPcMod-状态\live-diag' },
        @{ Source='C:\ProgramData\HwPcMod\reconnect-guard'; Dest='HwPcMod-状态\reconnect-guard' },
        @{ Source='C:\ProgramData\HwPcMod\p2p'; Dest='HwPcMod-状态\p2p' },
        @{ Source='C:\ProgramData\HwPcMod\ble-mode'; Dest='HwPcMod-状态\ble-mode' },
        @{ Source='C:\ProgramData\HwPcMod\hwmirror-patch'; Dest='HwPcMod-状态\hwmirror-patch' },
        @{ Source='C:\ProgramData\HwPcMod\tablet-gpu'; Dest='HwPcMod-状态\tablet-gpu' },
        @{ Source='C:\ProgramData\HwPcMod\net-guard'; Dest='HwPcMod-状态\net-guard' },
        @{ Source='C:\ProgramData\HwPcMod\share-channel'; Dest='HwPcMod-状态\share-channel' },
        @{ Source='C:\ProgramData\HwPcMod\starriver'; Dest='HwPcMod-状态\starriver' },
        @{ Source='C:\ProgramData\HwPcMod\compat'; Dest='HwPcMod-状态\compat' }
    )) {
        if (Test-Path -LiteralPath $item.Source) {
            $dest = Join-Path $work $item.Dest
            New-Item -ItemType Directory -Force -Path $dest | Out-Null
            Get-ChildItem -LiteralPath $item.Source -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Length -lt 20MB } |
                ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $dest $_.Name) -Force -ErrorAction SilentlyContinue }
        }
    }
    $stateRoot = Join-Path $work 'HwPcMod-状态'
    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    foreach ($single in @(
        @{ Source='C:\ProgramData\HwPcMod\ble-mode.json'; Name='ble-mode.json' },
        @{ Source='C:\ProgramData\HwPcMod\identity-v3\unified-identity.log'; Name='unified-identity.log' },
        @{ Source='C:\ProgramData\HwPcMod\cleanup-legacy.log'; Name='cleanup-legacy.log' },
        @{ Source='C:\ProgramData\HwPcMod\logs\install-v2-console-LAST.log'; Name='install-v2-console-LAST.log' },
        @{ Source='C:\ProgramData\HwPcMod\logs\install-v2-exit-LAST.txt'; Name='install-v2-exit-LAST.txt' },
        @{ Source='C:\ProgramData\HwPcMod\logs\install-v2-LAST-FAILURE.txt'; Name='install-v2-LAST-FAILURE.txt' }
    )) {
        if (Test-Path -LiteralPath $single.Source -PathType Leaf) {
            try {
                if ((Get-Item -LiteralPath $single.Source).Length -lt 20MB) {
                    Copy-Item -LiteralPath $single.Source -Destination (Join-Path $stateRoot $single.Name) -Force -ErrorAction SilentlyContinue
                }
            } catch {}
        }
    }
} catch { L ('state copy failed: ' + $_.Exception.Message) }

function Get-DllTag([string]$Path, [hashtable]$KnownMap) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 'MISSING' }
    try {
        $h = (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash.ToUpperInvariant()
        $tag = if ($KnownMap.ContainsKey($h)) { $KnownMap[$h] } else { 'unknown' }
        return ($h.Substring(0, 12) + '... [' + $tag + ']')
    } catch { return 'READ_ERROR' }
}

# 概览放在 zip 根目录
$pcmDir = 'C:\Program Files\Huawei\PCManager'
$sb = New-Object Text.StringBuilder
[void]$sb.AppendLine('华为电脑管家流光版 1.1（1.1.10）诊断日志')
[void]$sb.AppendLine('最近更新: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' | 触发原因: ' + $Reason)
[void]$sb.AppendLine('计算机: ' + $env:COMPUTERNAME + ' | 采集账号: ' + $env:USERNAME + ' | 桌面目录: ' + $desk)
$isAdminNow = $false
try {
    $idNow = [Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdminNow = (New-Object Security.Principal.WindowsPrincipal($idNow)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {}
[void]$sb.AppendLine('模式: ' + $(if ($Auto) { 'auto-single-zip' } else { 'manual-single-zip' }) + ' | 管理员/SYSTEM: ' + $isAdminNow + ' | 采集器: ' + $(if ($NoCollector) { 'skipped' } elseif ($zip) { 'ok' } else { 'missing/failed' }) + ' | PCManager-admin日志数: ' + $adminLogCount)
[void]$sb.AppendLine('')
[void]$sb.AppendLine('--- 核心补丁指纹速览 ---')
[void]$sb.AppendLine('RealtekWiFi.dll      : ' + (Get-DllTag (Join-Path $pcmDir 'RealtekWiFi.dll') @{
    'C1598BA4BBD6073A3FC86B8D282D468C2BA4527EE3F9376FD3DE40CAF5AA1DC1' = 'official'
    '0473D3A5E7EB47648DD76E2ABBBBE1AFA913DA78D664773F03CF125C411DBC58' = 'beta6r22-wificx+be211pcie+qca+fd54-proxy'
    'AFF3437041D4AB80BBF478791494A3F0D6B57DC845D14BAEF5C0669D272AA240' = 'beta6r21-wificx+mtk+intelble-clean-proxy'
    '2564AF6FF8ADA40DCB3A9B7CD87DB4CB9C45EB19CB7DB5917CF6736DB2327318' = 'beta6r21-wificx+mtk+intelble-scanrsp-proxy'
    'E13955B044F5D851DE1F8362E3527134DA3CB996A7414F632922D5EA1095F151' = 'beta6r4-wificx+mtk+intelble-proxy'
    '3C2A0E74629FAF96E6BE92B1AA4CF64B44850D83A29876D697A64C5942A19272' = 'beta6r3-wificx+mtk-proxy'
    'C6B98B51F62C4EF43815E888DB0A665758026786E7B17EADF062217CDD3B6EF9' = 'beta6r2-wificx+mtk-proxy'
    '5D0D48874BCE469E0B91BC9F67D6FDCE5AD78FB93AA5AB1797568D91791D8105' = 'beta6-universal-wificx-proxy'
    'FECC485EC6F9902FD33DD2CAF74CFD7FED47378486258DFF15390E331A329CE4' = 'legacy-beta5-FECC-proxy'
}))
[void]$sb.AppendLine('RealtekWiFi_orig.dll : ' + (Get-DllTag (Join-Path $pcmDir 'RealtekWiFi_orig.dll') @{
    'C1598BA4BBD6073A3FC86B8D282D468C2BA4527EE3F9376FD3DE40CAF5AA1DC1' = 'official-backup'
}))
[void]$sb.AppendLine('RealtekBTHuawei.dll  : ' + (Get-DllTag (Join-Path $pcmDir 'RealtekBTHuawei.dll') @{
    'BCD3FBC6F4F46B9712D26B12CBCE9FE4A4FEBE6029CB23164DB2F3EA37AD148B' = 'official'
    'A1DAF3966A468D231AC3B8C6D54C278A0D11E4AFD94FD59E2999090662FD19AF' = 'beta6r22-ble-fd54+winrt-proxy'
    '21CE3A1FF32130313F51919AC7D38C1A176116551C81AF34F89179F3C223C21C' = 'beta6r21-ble-winrt-clean-proxy'
    'D68C09D31258D24ECC914B5433305A1D66061BDD035265598C0D9337772B3EB6' = 'beta6r21-ble-winrt-extadv+scanrsp-proxy'
    '776F484BC8D8FD875BF21E18B72EACAFC91FF638F7166982B9AA7FF907229CAB' = 'beta6r20-ble-winrt-extadv-proxy'
    'DF3C0FAACA6BAD078930082964C67B23BFB49EC8959D2C75656C069D378E95EE' = 'beta6r19-ble-winrt-proxy'
    '6F42BF951A1CEB8825AD326D14A71F8FC08D1B5AB7F7BFEFECEF19E0C2EF785A' = 'beta6r4-ble-winrt-proxy'
    '260B4DD76CDA4CDCE0BDDBE7F3C2DB5C831667B814AB53B5A53F6AA037F4BC78' = 'legacy-r3-ble-proxy'
}))
[void]$sb.AppendLine('wtsapi32.dll         : ' + (Get-DllTag (Join-Path $pcmDir 'wtsapi32.dll') @{
    '5F53E01B7213BC14FA82B51D0FC2AD41D279F3A23E2647C48F3B30A36815514E' = 'beta6r22-inmem-wificx+sharecompat+lanfirst'
    '3221E90922CBA24B7A1C0FE78AEFCA4FA3CA7A0488DC105067D7F1206C34349A' = 'beta6r21-inmem-wificx+hwshareui+lanfirst'
    '63ED3CC2AC9A6706C4E03E4BAD99930A2DEA06780CAC4AAC14A4511761DEA226' = 'beta6r20-inmem-cursorfix+lanfirst'
    '1567869B5D715E6465762F8E2AF9355FB915BDFD9BDA7E003A79EBE429D5ABDB' = 'beta6r19-inmem-proxy'
}))
[void]$sb.AppendLine('HwStarRiverWorker    : ' + (Get-DllTag (Join-Path $pcmDir 'HwPcMod\HwStarRiverWorker.exe') @{
    'A4292044F199FE300628A90FF420F228E1BD86F2E62C26D647C4FFFFC93EDC09' = 'liuguang-1.1.10-gdi-officialui-mdcsync'
    '86D4F91554E940E6C03005B74705CF2E42ABDA3C5C9B29E139B288D901252C46' = 'liuguang-1.1.10-officialui-darkicon-trimmed'
    '1C2EAFC0F343249734E3E7F0D016035E1A128F7FC666747B412C3535CAB5C64B' = 'liuguang-1.1.10-officialui-trimmed'
    'C4E00C9C0916E4DF95758073E354E703CC0D3AC1E6CCEBD4E7572F33DD123026' = 'beta6r22-share-compat-worker'
}))
[void]$sb.AppendLine('HardwareHal.dll      : ' + (Get-DllTag (Join-Path $pcmDir 'HardwareHal.dll') @{
    '6B2AFCE3884B8CED8ACB90F5053FA97F36D3DB6FBE4846919B3A1FDC9D546892' = 'official'
    'C45B85BF9F2F2485F6A57DAED6DD4D420033EC9D800D655DC553FC0E348F4DAC' = 'legacy-1site-patch'
    'B05AB329652E26F1382F72E9BC46F3739B957CE7210F68C2CB1F7E43BFBB3094' = 'beta6-3site-smbios-patch'
}))
[void]$sb.AppendLine('MultiMediaCodec.dll  : ' + (Get-DllTag (Join-Path $pcmDir 'MultiMediaCodec.dll') @{
    'BCDC76CF0C26B5900EEDF91B53EF819CEA91E99FD8F84E88DBBC751A3887F04F' = 'official'
    '312E8B0A969981D4E533FCBCEC8D63338EEA4FC3BB7A20148E84750D96AC3A36' = 'tablet-gpu-bypass'
}))
if (Test-Path -LiteralPath 'C:\ProgramData\HwPcMod\ble-mode.json') {
    try {
        $cfgRaw = (Get-Content -LiteralPath 'C:\ProgramData\HwPcMod\ble-mode.json' -Raw -Encoding UTF8).Trim()
        [void]$sb.AppendLine('ble-mode.json        : ' + ($cfgRaw -replace '\r?\n', ' '))
    } catch {}
}
if (Test-Path -LiteralPath 'C:\ProgramData\HwPcMod\identity-v3\machine-identity.json') {
    try {
        $idObj = Get-Content -LiteralPath 'C:\ProgramData\HwPcMod\identity-v3\machine-identity.json' -Raw -Encoding UTF8 | ConvertFrom-Json
        $sn = [string]$idObj.sn
        $snMask = if ($sn.Length -ge 12) { $sn.Substring(0,7) + '****' + $sn.Substring($sn.Length-4) } else { '<empty>' }
        [void]$sb.AppendLine('identity-v3          : active | SN=' + $snMask)
    } catch { [void]$sb.AppendLine('identity-v3          : parse-error') }
} else {
    [void]$sb.AppendLine('identity-v3          : MISSING')
}
[void]$sb.AppendLine('')
[void]$sb.AppendLine('--- 无线网卡 ---')
try {
    Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -match '(?i)Wi-?Fi|Wireless|WLAN|802\.11|8852|8822|8821|8922|AX2|BE2|MT7|FastConnect' } |
        ForEach-Object { [void]$sb.AppendLine($_.InterfaceDescription + ' | ' + $_.Status + ' | ' + $_.DriverVersion + ' | ' + $_.PnPDeviceID) }
} catch {}
[void]$sb.AppendLine('')
[void]$sb.AppendLine('--- 蓝牙 ---')
try {
    Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'OK' -and $_.InstanceId -match '^(USB|PCI|SDIO)\\' } |
        ForEach-Object { [void]$sb.AppendLine($_.FriendlyName + ' | ' + $_.InstanceId) }
} catch {}
[void]$sb.AppendLine('')
[void]$sb.AppendLine('--- 华为分享通道与防火墙 ---')
try {
    if (Test-Path -LiteralPath 'C:\ProgramData\HwPcMod\share-channel\active-status.ini') {
        Get-Content -LiteralPath 'C:\ProgramData\HwPcMod\share-channel\active-status.ini' -Encoding UTF8 -ErrorAction SilentlyContinue |
            ForEach-Object { [void]$sb.AppendLine('share-channel: ' + $_) }
    } else {
        [void]$sb.AppendLine('share-channel: runtime-ble-fallback=' + (Test-Path -LiteralPath 'C:\ProgramData\HwPcMod\share-channel\runtime-ble-fallback.flag'))
    }
    $fwCnt = @(Get-NetFirewallRule -DisplayName 'HwPcMod-*' -ErrorAction SilentlyContinue).Count
    [void]$sb.AppendLine('firewall HwPcMod-* rules: ' + $fwCnt)
} catch {}
[void]$sb.AppendLine('')
[void]$sb.AppendLine('--- 华为服务 ---')
try {
    Get-Service HiConnectivityService,HwDistributedMainService,HwPCCoreService,MBAMainService,HMSCoreService -ErrorAction SilentlyContinue |
        ForEach-Object { [void]$sb.AppendLine($_.Name + '=' + $_.Status) }
} catch {}
[void]$sb.AppendLine('')
[void]$sb.AppendLine('--- 说明 ---')
[void]$sb.AppendLine('桌面仅保留唯一一份 HwPcMod诊断日志.zip，并在使用多屏协同/华为分享后自动就地更新。')
[void]$sb.AppendLine('反馈问题时直接把桌面这一份 zip 发给开发者即可（已含完整 PCManager-admin 底层日志、Wi-Fi/蓝牙/网络与身份审计，不含账号密码与 Wi-Fi 密码）。')
[IO.File]::WriteAllText((Join-Path $work '00-概览.txt'), $sb.ToString(), (New-Object Text.UTF8Encoding($true)))

try {
    Compress-Archive -Path (Join-Path $work '*') -DestinationPath $stageZip -CompressionLevel Optimal -Force
    # 使用 Copy-Item（而非 Move-Item）以继承桌面目录权限，再 icacls /reset 确保普通用户始终可读、可拖拽上传、可删除
    Copy-Item -LiteralPath $stageZip -Destination $finalZip -Force -ErrorAction Stop
    try { & icacls.exe $finalZip /reset 2>&1 | Out-Null } catch {}
    L ('updated single desktop zip: ' + $finalZip)
    # 自动清理旧版带时间戳的桌面诊断 zip，保证桌面永远只有唯一一份 HwPcMod诊断日志.zip
    foreach ($d in @($desk, (Join-Path $env:PUBLIC 'Desktop')) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique) {
        try {
            Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^HwPcMod诊断日志-\d{8}-\d{6}\.zip$' -or $_.Name -match '^HwPcMod-Diag-.+\.zip$' } |
                ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
        } catch {}
    }
} catch {
    L ('single zip update failed (may be locked by user): ' + $_.Exception.Message)
} finally {
    Remove-Item -LiteralPath $stageZip -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
if (-not $Auto) { Write-Host ('诊断日志 zip: ' + $finalZip) -ForegroundColor Green }
exit 0

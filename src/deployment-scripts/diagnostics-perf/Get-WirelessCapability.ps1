#requires -Version 5.1
# 被动采集无线/协同能力，不启动 SoftAP，不创建 P2P 会话
param([string]$OutDir)
$ErrorActionPreference = 'Continue'
if (-not $OutDir) {
    $desk = [Environment]::GetFolderPath('Desktop')
    if ([string]::IsNullOrWhiteSpace($desk) -or -not (Test-Path -LiteralPath $desk)) { $desk = Join-Path $env:PUBLIC 'Desktop' }
    $OutDir = Join-Path $desk 'HwPcMod Beta 诊断\02-无线能力'
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$result = [ordered]@{
    schema = 1
    collectedAt = (Get-Date).ToString('o')
    host = $env:COMPUTERNAME
    wlan = @()
    bluetooth = @()
    p2p = @()
    services = @()
    ipv4 = @()
    duplicates = @()
    thirdPartyAdapters = @()
    hwmirror = @()
    verdict = 'unknown'
}
try {
    $wlan = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -match '(?i)Wi-Fi|Wireless|WLAN|802\.11' })
    foreach ($a in $wlan) {
        $result.wlan += [ordered]@{
            name = $a.Name; description = $a.InterfaceDescription; status = [string]$a.Status
            driverVersion = [string]$a.DriverVersion; driverDate = [string]$a.DriverDate
            mac = [string]$a.MacAddress; pnp = [string]$a.PnPDeviceID
        }
    }
} catch {}
try {
    $result.bluetooth = @(Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'OK' } | ForEach-Object {
        [ordered]@{ name = $_.FriendlyName; status = [string]$_.Status; instanceId = [string]$_.InstanceId }
    })
} catch {}
try {
    $allNet = @(Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue)
    $result.p2p = @($allNet | Where-Object { $_.InterfaceDescription -match '(?i)Wi-Fi Direct|Microsoft Wi-Fi Direct|SoftAP' } | ForEach-Object {
        [ordered]@{ name = $_.Name; description = $_.InterfaceDescription; status = [string]$_.Status; ifIndex = $_.ifIndex }
    })
    $result.thirdPartyAdapters = @($allNet | Where-Object { $_.InterfaceDescription -match '(?i)VMware|VirtualBox|Hyper-V|TAP|Tailscale|ZeroTier|WireGuard|ToDesk|GameViewer|MuMu|VPN|Radmin|Wintun|Npcap' } | ForEach-Object {
        [ordered]@{ name = $_.Name; description = $_.InterfaceDescription; status = [string]$_.Status }
    })
} catch {}
try {
    $result.services = @(Get-Service WlanSvc,HwPCCoreService,HwDistributedMainService,HiConnectivityService,HMSCoreService,MBAMainService,bthserv -ErrorAction SilentlyContinue | ForEach-Object {
        [ordered]@{ name = $_.Name; status = [string]$_.Status; startType = [string]$_.StartType }
    })
} catch {}
try {
    $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notmatch '^127\.' })
    $result.ipv4 = @($ips | ForEach-Object { [ordered]@{ ip = $_.IPAddress; prefix = $_.PrefixLength; ifIndex = $_.InterfaceIndex; alias = $_.InterfaceAlias } })
    $result.duplicates = @($ips | Group-Object IPAddress | Where-Object Count -gt 1 | ForEach-Object { $_.Name })
} catch {}
try {
    $hw = 'C:\Program Files\Huawei\PCManager\HardwareHal.dll'
    if (Test-Path -LiteralPath $hw) {
        $i = Get-Item -LiteralPath $hw
        $result.hwmirror += [ordered]@{ path = $hw; length = $i.Length; version = $i.VersionInfo.FileVersion; sha256 = (Get-FileHash $hw -Algorithm SHA256).Hash }
    }
    $hm = 'C:\Program Files\Huawei\PCManager\HwMirror.exe'
    if (Test-Path -LiteralPath $hm) {
        $i = Get-Item -LiteralPath $hm
        $result.hwmirror += [ordered]@{ path = $hm; length = $i.Length; version = $i.VersionInfo.FileVersion; sha256 = (Get-FileHash $hm -Algorithm SHA256).Hash }
    }
} catch {}
$hasBle = @($result.bluetooth).Count -gt 0
$hasP2P = @($result.p2p).Count -gt 0
if ($hasBle -and $hasP2P) { $result.verdict = 'ble+p2p-adapter' }
elseif ($hasBle) { $result.verdict = 'ble-discovery-only' }
elseif ($hasP2P) { $result.verdict = 'p2p-only' }
else { $result.verdict = 'no-ble-no-p2p-passive' }
$json = $result | ConvertTo-Json -Depth 6
[IO.File]::WriteAllText((Join-Path $OutDir 'wireless-capability.json'), $json, (New-Object Text.UTF8Encoding($false)))
$lines = @()
$lines += 'HwPcMod 无线能力探测'
$lines += '时间: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
$lines += '结论: ' + $result.verdict
$lines += ''
$lines += '--- WLAN ---'
$result.wlan | ForEach-Object { $lines += ($_.description + ' | ' + $_.status + ' | ' + $_.driverVersion + ' | ' + $_.pnp) }
$lines += ''
$lines += '--- Bluetooth ---'
$result.bluetooth | ForEach-Object { $lines += ($_.name + ' | ' + $_.instanceId) }
$lines += ''
$lines += '--- P2P / Wi-Fi Direct ---'
if (@($result.p2p).Count -eq 0) { $lines += '(被动探测未发现虚拟适配器；不代表会话时不会创建)' }
$result.p2p | ForEach-Object { $lines += ($_.description + ' | ' + $_.status) }
$lines += ''
$lines += '--- 第三方虚拟网卡 ---'
$result.thirdPartyAdapters | ForEach-Object { $lines += ($_.description + ' | ' + $_.status) }
$lines += ''
$lines += '--- IPv4 / 重复 ---'
$result.ipv4 | ForEach-Object { $lines += ($_.ip + '/' + $_.prefix + ' | ' + $_.alias) }
$lines += ('duplicates=' + (@($result.duplicates) -join ','))
[IO.File]::WriteAllText((Join-Path $OutDir 'wireless-capability.txt'), (($lines -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($true)))
Write-Output (Join-Path $OutDir 'wireless-capability.json')

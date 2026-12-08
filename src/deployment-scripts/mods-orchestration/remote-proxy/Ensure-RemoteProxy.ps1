[CmdletBinding()]
param(
    [string]$RemotePcDir,
    [string]$StateRoot = 'C:\Program Files\HwPcMod\remote-proxy',
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$PayloadRoot = (Join-Path $PSScriptRoot 'payload')
)
. "$PSScriptRoot\..\remote-reboot-guard\RemoteComponent.Common.ps1"
$nativeHash = 'EF5FD3E46361D9C2E43548AD877A95780A929D85CE77B574A3BEA40F3773BCFB'
$proxyHash = '87D8E0BE7DF4ED270DD10E505EA7B709929AC185E3441819EBD1A2BECDC294C9'
$module = Assert-PcManager $PcManagerDir
$RemotePcDir = Resolve-RemotePcDirectory $RemotePcDir
$native = Join-Path $PayloadRoot 'winHilinkSdkClient.native.dll'
$proxy = Join-Path $PayloadRoot 'winHilinkSdkClient.proxy.dll'
# Both payloads are mandatory even when the deployed main already is the proxy.
Assert-Hash $native @($nativeHash) | Out-Null
Assert-Hash $proxy @($proxyHash) | Out-Null
$main = Join-Path $RemotePcDir 'winHilinkSdkClient.dll'
$orig = Join-Path $RemotePcDir 'winHilinkSdkClient_orig.dll'
Assert-NoReparse $main
Assert-NoReparse $orig
# Missing main is repairable, but neither an unknown main nor unknown native is.
if (Test-Path -LiteralPath $main) { Assert-Hash $main @($nativeHash,$proxyHash) | Out-Null }
if (Test-Path -LiteralPath $orig) { Assert-Hash $orig @($nativeHash) | Out-Null }
$StateRoot = [IO.Path]::GetFullPath($StateRoot)
Assert-NoReparse $StateRoot
$statePath = Join-Path $StateRoot 'component-state.json'
$backupDir = Join-Path $StateRoot 'first-snapshot'
if (Test-Path -LiteralPath $statePath) {
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Component -ne 'remote-proxy' -or $state.Version -ne 1 -or $state.RemotePcDir -ne $RemotePcDir) {
        # 旧版本/上次失败留下的 state 与本机不匹配：归档旧 state 后重建，避免重装死循环
        $staleState = $statePath + '.stale-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
        Move-Item -LiteralPath $statePath -Destination $staleState -Force
        Write-Output ('WARN: stale component state archived: ' + $staleState)
        $state = $null
    } else {
        foreach ($record in @($state.First.Files)) { Assert-SnapshotFile $record }
    }
} else { $state = $null }
$changes = @()
if (-not (Test-Path -LiteralPath $orig) -or (Get-ExactHash $orig) -ne $nativeHash) { $changes += $orig }
if (-not (Test-Path -LiteralPath $main) -or (Get-ExactHash $main) -ne $proxyHash) { $changes += $main }
# RemotePC_Service 可能刚被 remote-server 安装/启动并占用目标 DLL：先停服务，再重试文件占用检查
$svcWasRunning = $false
$svc = Get-Service -Name 'RemotePC_Service' -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq 'Running') {
    try {
        $svcWasRunning = $true
        Stop-Service -Name 'RemotePC_Service' -Force -ErrorAction Stop
        Start-Sleep -Milliseconds 800
    } catch {
        Write-Output ('WARN: stop RemotePC_Service failed: ' + $_.Exception.Message)
    }
}
$filesUnlocked = $false
for ($attempt = 0; $attempt -lt 6 -and -not $filesUnlocked; $attempt++) {
    try {
        Assert-FilesUnlocked $changes
        $filesUnlocked = $true
    } catch {
        if ($attempt -ge 5) { throw }
        Start-Sleep -Milliseconds 700
    }
}
Protect-ComponentDirectory $StateRoot
Protect-ComponentDirectory $backupDir
if (-not $state) {
    $files = @(
        (Save-OriginalFile $main (Join-Path $backupDir 'winHilinkSdkClient.dll'))
        (Save-OriginalFile $orig (Join-Path $backupDir 'winHilinkSdkClient_orig.dll'))
    )
    $state = [pscustomobject]@{
        Component='remote-proxy'; Version=1; RemotePcDir=$RemotePcDir; Module=$module
        First=[pscustomobject]@{ At=[DateTime]::UtcNow.ToString('o'); Files=$files }
        NativeHash=$nativeHash; ProxyHash=$proxyHash; Status='prepared'
    }
    Write-ComponentJson $statePath $state
}
# File-only recovery; no service or process lifecycle operations and no new timer.
# A lock/race throws to the main installer; prepared state/backups survive retries.
Set-ManagedFile $native $orig $nativeHash
Set-ManagedFile $proxy $main $proxyHash
$state.Status = 'installed'
$state.Module = $module
Write-ComponentJson $statePath $state
if ($svcWasRunning) {
    try { Start-Service -Name 'RemotePC_Service' -ErrorAction Stop }
    catch { Write-Output ('WARN: restore RemotePC_Service failed: ' + $_.Exception.Message) }
}
Write-Output 'Remote proxy files verified; no service/process restart or identity migration.'

#requires -Version 5.1
# Removes only the RemotePC server files/service that install-remote-server.ps1 created.
[CmdletBinding()]
param(
    [string]$TargetDir = 'C:\Program Files\Huawei\RemotePC',
    [string]$StateDir = 'C:\ProgramData\HwPcMod\remote-server',
    [switch]$TestMode
)
$ErrorActionPreference = 'Stop'
$serviceName = 'RemotePC_Service'
$registryPath = 'HKLM:\SOFTWARE\Huawei\RemotePC'
$TargetDir = [IO.Path]::GetFullPath($TargetDir).TrimEnd('\')
$StateDir = [IO.Path]::GetFullPath($StateDir).TrimEnd('\')
$statePath = Join-Path $StateDir 'state.json'
if (-not (Test-Path -LiteralPath $statePath)) { Write-Output 'No remote-server state; no changes.'; return }
$state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($state.Component -ne 'remote-server' -or [string]$state.TargetDir -ine $TargetDir) { throw 'RemotePC server state ownership mismatch' }
if ($TestMode) { Write-Output 'TESTMODE: remote-server state present; no changes.'; return }

function Remove-Tree([string]$Path) {
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop }
}
function Copy-TreeContents([string]$Source,[string]$Destination) {
    if (-not (Test-Path -LiteralPath $Destination)) { $null = New-Item -ItemType Directory -Path $Destination -Force }
    foreach ($item in @(Get-ChildItem -LiteralPath $Source -Force)) {
        Copy-Item -LiteralPath $item.FullName -Destination $Destination -Recurse -Force
    }
}

try {
    # Stop only processes whose executable is inside the managed target.
    $prefix = $TargetDir + '\'
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        if ($p.Id -eq $PID) { continue }
        try {
            $path = [string]$p.Path
            if ($path -and $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
        } catch { }
    }
    $svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Stopped') { try { Stop-Service -Name $serviceName -Force -ErrorAction Stop } catch { } }
    if ([bool]$state.ServiceCreated) {
        & sc.exe delete $serviceName 2>$null | Out-Null
    } elseif ([bool]$state.ServiceReconfigured -and $state.OriginalServicePath) {
        & sc.exe config $serviceName binPath= $state.OriginalServicePath start= auto obj= LocalSystem 2>$null | Out-Null
    }
    if ($state.OriginalServiceStartType -and [bool]$state.ServiceExisted) {
        try { Set-Service -Name $serviceName -StartupType ([string]$state.OriginalServiceStartType) -ErrorAction SilentlyContinue } catch { }
    }
    if ([bool]$state.RegistryValueExisted) {
        if (Test-Path -LiteralPath $registryPath) { Set-ItemProperty -LiteralPath $registryPath -Name 'RemotePCServiceVersion' -Value ([string]$state.RegistryValuePrevious) -Type String -Force -ErrorAction SilentlyContinue }
    } elseif (Test-Path -LiteralPath $registryPath) {
        Remove-ItemProperty -LiteralPath $registryPath -Name 'RemotePCServiceVersion' -Force -ErrorAction SilentlyContinue
    }
    if (-not [bool]$state.RegistryKeyExisted -and (Test-Path -LiteralPath $registryPath)) {
        $remaining = @(Get-ChildItem -LiteralPath $registryPath -ErrorAction SilentlyContinue)
        if (-not $remaining.Count) { Remove-Item -LiteralPath $registryPath -Force -ErrorAction SilentlyContinue }
    }
    if ([bool]$state.TargetExisted) {
        if (-not $state.BackupDir -or -not (Test-Path -LiteralPath ([string]$state.BackupDir))) { throw 'RemotePC backup missing; refusing to delete target' }
        Remove-Tree $TargetDir
        $null = New-Item -ItemType Directory -Path $TargetDir -Force
        Copy-TreeContents ([string]$state.BackupDir) $TargetDir
    } elseif ([bool]$state.TargetCreated) {
        Remove-Tree $TargetDir
    }
    if ([bool]$state.ServiceExisted -and [string]$state.OriginalServiceStatus -eq 'Running') {
        $svcNow = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
        if ($svcNow -and $svcNow.Status -ne 'Running') { Start-Service -Name $serviceName -ErrorAction Stop }
    }
    Remove-Item -LiteralPath $statePath -Force -ErrorAction Stop
    Write-Output 'RemotePC server changes reverted.'
} catch {
    throw ('RemotePC server uninstall failed: ' + $_.Exception.Message)
}

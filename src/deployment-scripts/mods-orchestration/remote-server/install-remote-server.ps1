#requires -Version 5.1
# Installs the official Huawei RemotePC server tree from a sanitized payload and
# registers RemotePC_Service. Existing healthy server is left untouched.
[CmdletBinding()]
param(
    [string]$TargetDir = 'C:\Program Files\Huawei\RemotePC',
    [string]$StateDir = 'C:\ProgramData\HwPcMod\remote-server',
    [switch]$TestMode
)
$ErrorActionPreference = 'Stop'
$zip = Join-Path $PSScriptRoot 'RemotePC_1.1.0.48.zip'
$expectedZipHash = '9714F420B244E31C1D85ED5C5EEBAA0C17C21E65783FE9E748926C7A64472DD2'
$serviceName = 'RemotePC_Service'
$registryPath = 'HKLM:\SOFTWARE\Huawei\RemotePC'
$expectedVersion = [version]'1.1.0.48'
$registryVersionText = '1.1.0.048'

function Convert-RemoteVersion([string]$Text) {
    $m = [regex]::Match([string]$Text, '^\s*(\d+)\.(\d+)\.(\d+)\.(\d+)')
    if (-not $m.Success) { return $null }
    try { return [version]::new([int]$m.Groups[1].Value,[int]$m.Groups[2].Value,[int]$m.Groups[3].Value,[int]$m.Groups[4].Value) } catch { return $null }
}
function Get-RemoteFileVersion([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try { return Convert-RemoteVersion ([Diagnostics.FileVersionInfo]::GetVersionInfo($Path).FileVersion) } catch { return $null }
}
function Get-ServiceBinary([string]$Name) {
    $svc = Get-CimInstance Win32_Service -Filter ("Name='" + $Name + "'") -ErrorAction SilentlyContinue
    if (-not $svc) { return $null }
    $command = [Environment]::ExpandEnvironmentVariables([string]$svc.PathName).Trim()
    if ($command -match '^"([^"]+\.exe)"') { $binary = $Matches[1] }
    elseif ($command -match '^(.*?\.exe)(?:\s|$)') { $binary = $Matches[1] }
    else { $binary = '' }
    [pscustomobject]@{ Service = $svc; Command = $command; Binary = $binary }
}
function Test-ServiceBinary([string]$Name,[string]$Expected) {
    $row = Get-ServiceBinary $Name
    if (-not $row -or -not $row.Binary) { return $false }
    try { return ([IO.Path]::GetFullPath($row.Binary) -ieq [IO.Path]::GetFullPath($Expected)) } catch { return $false }
}
function Test-RemoteServerHealthy([string]$Dir) {
    $exe = Join-Path $Dir 'RemotePC_Service.exe'
    $fileVer = Get-RemoteFileVersion $exe
    if (-not $fileVer -or $fileVer -lt $expectedVersion) { return $false }
    if ((Get-AuthenticodeSignature -LiteralPath $exe).Status -ne 'Valid') { return $false }
    if (-not (Test-ServiceBinary $serviceName $exe)) { return $false }
    try {
        $registered = (Get-ItemProperty -LiteralPath $registryPath -Name 'RemotePCServiceVersion' -ErrorAction Stop).RemotePCServiceVersion
        $regVer = Convert-RemoteVersion ([string]$registered)
        if (-not $regVer -or $regVer -ne $fileVer) { return $false }
    } catch { return $false }
    return $true
}
function Copy-TreeContents([string]$Source,[string]$Destination) {
    if (-not (Test-Path -LiteralPath $Destination)) { $null = New-Item -ItemType Directory -Path $Destination -Force }
    foreach ($item in @(Get-ChildItem -LiteralPath $Source -Force)) {
        Copy-Item -LiteralPath $item.FullName -Destination $Destination -Recurse -Force
    }
}
function Remove-Tree([string]$Path) {
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop }
}
function Save-State([string]$Path,[object]$State) {
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    $temp = $Path + '.tmp'
    [IO.File]::WriteAllText($temp, ($State | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $temp -Destination $Path -Force
}

$TargetDir = [IO.Path]::GetFullPath($TargetDir).TrimEnd('\')
$StateDir = [IO.Path]::GetFullPath($StateDir).TrimEnd('\')
if (Test-RemoteServerHealthy $TargetDir) {
    Write-Output 'RemotePC server already healthy; existing installation preserved.'
    return
}
if (-not (Test-Path -LiteralPath $zip)) { throw ('RemotePC payload missing: ' + $zip) }
if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ine $expectedZipHash) { throw 'RemotePC payload hash mismatch' }

# Validate the archive before touching the system.
$checkDir = Join-Path $env:TEMP ('remotepc-check-' + [guid]::NewGuid().ToString('N'))
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $checkDir)
    $checkExe = Join-Path (Join-Path $checkDir 'RemotePC') 'RemotePC_Service.exe'
    $checkVer = Get-RemoteFileVersion $checkExe
    if (-not $checkVer -or $checkVer -ne $expectedVersion) { throw 'RemotePC archive server version mismatch' }
    if ((Get-AuthenticodeSignature -LiteralPath $checkExe).Status -ne 'Valid') { throw 'RemotePC archive server signature invalid' }
} finally { if (Test-Path -LiteralPath $checkDir) { Remove-Item -LiteralPath $checkDir -Recurse -Force -ErrorAction SilentlyContinue } }

if ($TestMode) {
    Write-Output 'TESTMODE: RemotePC 1.1.0.48 payload valid; no files/service changes.'
    return
}

$statePath = Join-Path $StateDir 'state.json'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$targetExisted = Test-Path -LiteralPath $TargetDir
$backupDir = $null
$serviceRow = Get-ServiceBinary $serviceName
$serviceExisted = [bool]$serviceRow
$originalServicePath = if ($serviceRow) { [string]$serviceRow.Command } else { '' }
$originalStartType = $null
$originalServiceStatus = $null
if ($serviceRow) {
    try {
        $svcObject = Get-Service -Name $serviceName -ErrorAction Stop
        $originalStartType = [string]$svcObject.StartType
        $originalServiceStatus = [string]$svcObject.Status
    } catch { $originalStartType = $null; $originalServiceStatus = $null }
}
$keyExisted = Test-Path -LiteralPath $registryPath
$registryExisted = $false
$registryPrevious = $null
if ($keyExisted) {
    try {
        $prop = Get-ItemProperty -LiteralPath $registryPath -Name 'RemotePCServiceVersion' -ErrorAction Stop
        $registryExisted = $true
        $registryPrevious = [string]$prop.RemotePCServiceVersion
    } catch { $registryExisted = $false }
}
$serviceCreated = $false
$serviceReconfigured = $false
$targetCreated = (-not $targetExisted)
$staging = Join-Path $StateDir ('staging-' + [guid]::NewGuid().ToString('N'))

try {
    if (-not (Test-Path -LiteralPath $StateDir)) { $null = New-Item -ItemType Directory -Path $StateDir -Force }
    if ($targetExisted) {
        $backupDir = Join-Path $StateDir ('backup-' + $stamp)
        $null = New-Item -ItemType Directory -Path $backupDir -Force
        Copy-TreeContents $TargetDir $backupDir
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $staging)
    $sourceTree = Join-Path $staging 'RemotePC'
    if (-not (Test-Path -LiteralPath $sourceTree)) { throw 'RemotePC archive root missing' }
    if (-not $targetExisted) {
        $parent = Split-Path -Parent $TargetDir
        if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
        Move-Item -LiteralPath $sourceTree -Destination $TargetDir -Force
    } else {
        Copy-TreeContents $sourceTree $TargetDir
    }
    $serverExe = Join-Path $TargetDir 'RemotePC_Service.exe'
    if (-not (Get-RemoteFileVersion $serverExe) -or (Get-RemoteFileVersion $serverExe) -ne $expectedVersion) { throw 'Deployed RemotePC server version mismatch' }
    if ((Get-AuthenticodeSignature -LiteralPath $serverExe).Status -ne 'Valid') { throw 'Deployed RemotePC server signature invalid' }

    if (-not (Test-Path -LiteralPath $registryPath)) { $null = New-Item -Path $registryPath -Force }
    Set-ItemProperty -LiteralPath $registryPath -Name 'RemotePCServiceVersion' -Value $registryVersionText -Type String -Force -ErrorAction Stop

    if ($serviceExisted) {
        if (-not (Test-ServiceBinary $serviceName $serverExe)) {
            $out = & sc.exe config $serviceName binPath= ('"' + $serverExe + '"') start= auto obj= LocalSystem 2>&1
            if ($LASTEXITCODE -ne 0) { throw ('sc config failed: ' + ($out -join ' ')) }
            $serviceReconfigured = $true
        }
        Set-Service -Name $serviceName -StartupType Automatic -ErrorAction Stop
    } else {
        $out = & sc.exe create $serviceName binPath= ('"' + $serverExe + '"') start= auto DisplayName= RemotePC_Service obj= LocalSystem 2>&1
        if ($LASTEXITCODE -ne 0) { throw ('sc create failed: ' + ($out -join ' ')) }
        $serviceCreated = $true
    }

    $state = [ordered]@{
        SchemaVersion = 1; Component = 'remote-server'; InstalledAt = (Get-Date).ToString('o')
        TargetDir = $TargetDir; TargetExisted = [bool]$targetExisted; TargetCreated = [bool]$targetCreated; BackupDir = $backupDir
        ServiceExisted = [bool]$serviceExisted; ServiceCreated = [bool]$serviceCreated; ServiceReconfigured = [bool]$serviceReconfigured
        OriginalServicePath = $originalServicePath; OriginalServiceStartType = $originalStartType
        OriginalServiceStatus = $originalServiceStatus
        RegistryKeyExisted = [bool]$keyExisted; RegistryValueExisted = [bool]$registryExisted; RegistryValuePrevious = $registryPrevious
        ZipSha256 = $expectedZipHash; Status = 'installed'
    }
    Save-State $statePath $state
    Write-Output 'RemotePC server files and service registered (service left stopped until post-start).'
} catch {
    $failure = $_.Exception.Message
    try {
        if ($serviceCreated) { try { Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue } catch { }; & sc.exe delete $serviceName 2>$null | Out-Null }
        elseif ($serviceReconfigured -and $originalServicePath) { & sc.exe config $serviceName binPath= $originalServicePath start= auto obj= LocalSystem 2>$null | Out-Null }
        if ($originalStartType -and $serviceExisted) { try { Set-Service -Name $serviceName -StartupType $originalStartType -ErrorAction SilentlyContinue } catch { } }
        if ($registryExisted) { Set-ItemProperty -LiteralPath $registryPath -Name 'RemotePCServiceVersion' -Value $registryPrevious -Type String -Force -ErrorAction SilentlyContinue }
        elseif (Test-Path -LiteralPath $registryPath) { Remove-ItemProperty -LiteralPath $registryPath -Name 'RemotePCServiceVersion' -Force -ErrorAction SilentlyContinue }
        if ($targetExisted -and $backupDir -and (Test-Path -LiteralPath $backupDir)) {
            Remove-Tree $TargetDir
            $null = New-Item -ItemType Directory -Path $TargetDir -Force
            Copy-TreeContents $backupDir $TargetDir
        } elseif ($targetCreated -and (Test-Path -LiteralPath $TargetDir)) { Remove-Tree $TargetDir }
    } catch { }
    throw ('RemotePC server install failed: ' + $failure)
} finally {
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue }
}

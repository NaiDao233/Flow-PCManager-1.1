#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('apply','restore','status','verify')][string]$Action = 'status',
    [ValidateSet('L1','L2')][string]$Level = 'L2',
    [string]$InstallDir = 'C:\Program Files\Huawei\PCManager',
    [string]$StateDir = (Join-Path $env:ProgramData 'HwPcMod\update-lock'),
    [switch]$DryRun,
    [switch]$NoRegistry
)
$ErrorActionPreference = 'Stop'
$statePath = Join-Path $StateDir 'update-lock-state.json'
$common = Join-Path $InstallDir 'config\commoncfg.xml'
$repair = Join-Path $InstallDir 'RepairPCManager.exe'
$repairBackup = $repair + '.killupd.bak'
$key = 'HKCU:\Software\Huawei\PCManager\setting'
$state = $null
function Save-State($Value) {
    $temporary = $statePath + '.tmp'
    [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($true)))
    Move-Item -LiteralPath $temporary -Destination $statePath -Force
}
function Migrate-LegacyState {
    $archive = $statePath + '.legacy-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    Copy-Item -LiteralPath $statePath -Destination $archive -Force
    if ((Test-Path -LiteralPath $repairBackup) -and -not (Test-Path -LiteralPath $repair)) {
        Move-Item -LiteralPath $repairBackup -Destination $repair
        Write-Output 'Legacy repair entry restored from previous update-lock state'
    }
    Remove-Item -LiteralPath $statePath -Force
    Write-Output ('Legacy update state archived: ' + $archive)
}
function Test-LegacyFastFailConfig([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    try {
        $text = [IO.File]::ReadAllText($Path)
        return [bool]($text -match '<BLHicenterHostURL>\s*http://(?:127(?:\.\d+){3}|localhost|\[?::1\]?|0\.0\.0\.0):9/')
    } catch { return $false }
}
function Restore-State($State) {
    if ($State.InstallDir -ne $InstallDir) { throw 'Update preference state belongs to another installation' }
    if ($State.CommonBackup -and (Test-Path -LiteralPath $State.CommonBackup)) {
        # Never reintroduce the old package's loopback fastfail during rollback/uninstall.
        if ((Test-LegacyFastFailConfig $State.CommonBackup) -and -not (Test-LegacyFastFailConfig $common)) {
            Write-Output 'Skipped restoring legacy fastfail commoncfg backup; current network config preserved'
        } else {
            Copy-Item -LiteralPath $State.CommonBackup -Destination $common -Force
        }
    }
    if ($State.RepairMoved -and (Test-Path -LiteralPath $repairBackup)) {
        if (Test-Path -LiteralPath $repair) { throw 'Both repair files exist; refusing to overwrite either file' }
        Move-Item -LiteralPath $repairBackup -Destination $repair
    }
    foreach ($entry in @($State.Registry)) {
        if ($entry.Existed) {
            New-Item -Path $key -Force | Out-Null
            New-ItemProperty -Path $key -Name $entry.Name -Value $entry.Value -PropertyType $entry.Kind -Force | Out-Null
        } elseif (Test-Path -LiteralPath $key) {
            Remove-ItemProperty -Path $key -Name $entry.Name -ErrorAction SilentlyContinue
        }
    }
}
try {
    $state = if (Test-Path -LiteralPath $statePath) { Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
    if ($state -and -not $state.PSObject.Properties['NetworkPolicy'] -and -not $DryRun -and $Action -in @('apply','restore')) {
        Migrate-LegacyState
        $state = $null
    }
    if ($Action -eq 'status') {
        [pscustomobject]@{ Mode='application-preferences-only'; Installed=[bool]$state; NetworkSettingsChanged=$false; InstallDir=$InstallDir }
        exit 0
    }
    if ($DryRun) {
        Write-Output ('[DryRun] ' + $Action + ': application update preferences and optional repair entry; no hosts, DNS, proxy, firewall, drivers or adapters changed')
        exit 0
    }
    if ($Action -eq 'restore') {
        if (-not $state) { Write-Output 'No update preference state; nothing changed'; exit 0 }
        Restore-State $state
        $state.Status = 'restored'
        Save-State $state
        exit 0
    }
    if ($Action -eq 'verify') {
        if (-not $state -or $state.Status -ne 'applied') { throw 'Update preference component is not applied' }
        if (-not (Test-Path -LiteralPath $common)) { throw 'Application configuration missing' }
        if ([IO.File]::ReadAllText($common) -notmatch '<AutoUpdate>\s*0\s*</AutoUpdate>') { throw 'AutoUpdate preference verification failed' }
        Write-Output 'PASS application preferences; no network changes'
        exit 0
    }
    if (-not (Test-Path -LiteralPath $common)) { throw ('Required configuration missing: ' + $common) }
    New-Item -ItemType Directory -Path $StateDir -Force | Out-Null
    if (-not $state) {
        $registry = if ($NoRegistry) { @() } else { foreach ($name in @('AutoUpdate','AutoRepair')) {
            $item = Get-Item -LiteralPath $key -ErrorAction SilentlyContinue
            $exists = $item -and ($item.GetValueNames() -contains $name)
            [ordered]@{ Name=$name; Existed=[bool]$exists; Value=$(if($exists){$item.GetValue($name)}else{$null}); Kind=$(if($exists){[string]$item.GetValueKind($name)}else{'DWord'}) }
        } }
        $backup = Join-Path $StateDir 'commoncfg.original.xml'
        Copy-Item -LiteralPath $common -Destination $backup
        $state = [pscustomobject][ordered]@{
            Status='prepared'; InstallDir=$InstallDir; NetworkPolicy='untouched'; CommonBackup=$backup
            RepairMoved=$false; Registry=@($registry); Actions=@(); InstalledAt=(Get-Date).ToString('o')
        }
        Save-State $state
    }
    $text = [IO.File]::ReadAllText($common, [Text.Encoding]::UTF8)
    if ($text -notmatch '<AutoUpdate>\s*\d+\s*</AutoUpdate>') { throw 'AutoUpdate preference entry missing' }
    $text = [regex]::Replace($text, '<AutoUpdate>\s*\d+\s*</AutoUpdate>', '<AutoUpdate>0</AutoUpdate>')
    [IO.File]::WriteAllText($common, $text, (New-Object Text.UTF8Encoding($false)))
    if (-not $NoRegistry) {
        New-Item -Path $key -Force | Out-Null
        foreach ($name in @('AutoUpdate','AutoRepair')) { New-ItemProperty -Path $key -Name $name -Value 0 -PropertyType DWord -Force | Out-Null }
    }
    if ($Level -eq 'L2' -and (Test-Path -LiteralPath $repair)) {
        if (Test-Path -LiteralPath $repairBackup) { throw 'Repair entry backup collision; no file overwritten' }
        $state.RepairMoved = $true
        Save-State $state
        Move-Item -LiteralPath $repair -Destination $repairBackup
    }
    $state.Status = 'applied'
    Save-State $state
    Write-Output 'Applied application update preferences; original network, account, component download and integrity settings untouched'
    exit 0
} catch {
    Write-Error -Message $_.Exception.Message -ErrorAction Continue
    if ($Action -eq 'apply' -and $state -and $state.PSObject.Properties['NetworkPolicy']) {
        try { Restore-State $state; $state.Status='rolled-back'; Save-State $state } catch { Write-Error ('Rollback failed: ' + $_.Exception.Message) -ErrorAction Continue }
    }
    exit 4
}

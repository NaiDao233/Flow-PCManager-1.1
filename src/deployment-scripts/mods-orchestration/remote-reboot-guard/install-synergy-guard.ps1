[CmdletBinding()]
param(
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$StateRoot = 'C:\Program Files\HwPcMod\synergy-guard'
)
. "$PSScriptRoot\RemoteComponent.Common.ps1"
$hash = '2E308718199790F5A8DE0AF9FB7FECD863BA568A7A41D42205CB3A54F4179954'
$known = @($hash,'E07BF9235D18F1937C295F67225D0ECACC33457E9423CBFF1D5207466F735F00','AB2750C51CA8FA3ADBB20301C724BCEFF15098EE5639132DBEB4481FFAF9B586')
$module = Assert-PcManager $PcManagerDir
$source = Join-Path $PSScriptRoot 'SynergyGuard.exe'
Assert-Hash $source @($hash) | Out-Null
$StateRoot = [IO.Path]::GetFullPath($StateRoot)
Assert-NoReparse $StateRoot
$exe = Join-Path $StateRoot 'SynergyGuard.exe'
$statePath = Join-Path $StateRoot 'component-state.json'
$backupDir = Join-Path $StateRoot 'first-snapshot'
if (Test-Path -LiteralPath $exe) { Assert-Hash $exe $known | Out-Null }
$tasks = @(Get-OwnedGuardTasks $exe @((Join-Path 'C:\ProgramData\HwPcMod\synergy-guard' 'SynergyGuard.exe')))
# Validate every existing task and file before stopping any owned process.
if (Test-Path -LiteralPath $statePath) {
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.Component -ne 'remote-reboot-guard' -or $state.Exe -ne $exe -or $state.Version -ne 1) { throw 'State ownership mismatch.' }
    Assert-SnapshotFile $state.First.Exe
    foreach ($record in @($state.First.TaskXml)) { Assert-Hash $record.Path @($record.Hash) | Out-Null }
} else { $state = $null }
Protect-ComponentDirectory $StateRoot
Protect-ComponentDirectory $backupDir
if (-not $state) {
    $original = Save-OriginalFile $exe (Join-Path $backupDir 'SynergyGuard.exe')
    $taskRecords = @()
    foreach ($task in $tasks) {
        $path = Join-Path $backupDir ($task.Name + '.xml')
        if (Test-Path -LiteralPath $path) {
            if ([IO.File]::ReadAllText($path) -ne $task.Xml) { throw "Existing task snapshot differs: $path" }
        } else { [IO.File]::WriteAllText($path,$task.Xml,[Text.Encoding]::Unicode) }
        $taskRecords += [pscustomobject]@{ Name=$task.Name; Path=$path; Hash=(Get-ExactHash $path) }
    }
    # Preserve legacy install state as bytes, without interpreting or overwriting it.
    $legacy = Save-OriginalFile (Join-Path $StateRoot 'state.json') (Join-Path $backupDir 'legacy-state.json')
    $state = [pscustomobject]@{
        Component='remote-reboot-guard'; Version=1; Exe=$exe; Module=$module
        First=[pscustomobject]@{ At=[DateTime]::UtcNow.ToString('o'); Exe=$original; TaskXml=$taskRecords; LegacyState=$legacy }
        ManagedHash=$hash; Status='prepared'
    }
    Write-ComponentJson $statePath $state
}
Assert-SnapshotFile $state.First.LegacyState
# No --once/--check execution, no Start-ScheduledTask or boot/logon simulation.
# Original triggers have no explicit delay: retain zero delay for both triggers.
if (-not (Test-Path -LiteralPath $exe) -or (Get-ExactHash $exe) -ne $hash) {
    Stop-OwnedGuard $exe
    Set-ManagedFile $source $exe $hash
}
$fileAcl = New-Object Security.AccessControl.FileSecurity
$fileAcl.SetAccessRuleProtection($true,$false)
$fileAcl.SetOwner((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
foreach ($sid in @('S-1-5-18','S-1-5-32-544')) {
    $fileAcl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule ((New-Object Security.Principal.SecurityIdentifier $sid),'FullControl','Allow')))
}
Set-Acl -LiteralPath $exe -AclObject $fileAcl
foreach ($task in $tasks) {
    try { Stop-ScheduledTask -TaskName $task.Name -TaskPath '\' -ErrorAction SilentlyContinue } catch { }
    Unregister-ScheduledTask -TaskName $task.Name -TaskPath '\' -Confirm:$false -ErrorAction Stop
}
$action = New-ScheduledTaskAction -Execute $exe -WorkingDirectory $StateRoot
$triggers = @((New-ScheduledTaskTrigger -AtStartup),(New-ScheduledTaskTrigger -AtLogOn))
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'HwPcMod-SynergyGuard' -TaskPath '\' -Action $action -Trigger $triggers -Principal $principal -Settings $settings -Force | Out-Null
$state.Status = 'installed-not-started'
$state.Module = $module
Write-ComponentJson $statePath $state
Write-Output 'Guard deployed and enabled for future startup/logon; not started.'

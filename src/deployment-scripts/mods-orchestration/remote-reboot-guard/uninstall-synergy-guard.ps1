[CmdletBinding()]
param(
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$StateRoot = 'C:\Program Files\HwPcMod\synergy-guard'
)
. "$PSScriptRoot\RemoteComponent.Common.ps1"
$StateRoot = [IO.Path]::GetFullPath($StateRoot)
Assert-NoReparse $StateRoot
$exe = Join-Path $StateRoot 'SynergyGuard.exe'
$tasks = @(Get-OwnedGuardTasks $exe @((Join-Path 'C:\ProgramData\HwPcMod\synergy-guard' 'SynergyGuard.exe')))
if (Test-Path -LiteralPath $exe) {
    Assert-Hash $exe @('2E308718199790F5A8DE0AF9FB7FECD863BA568A7A41D42205CB3A54F4179954','E07BF9235D18F1937C295F67225D0ECACC33457E9423CBFF1D5207466F735F00','AB2750C51CA8FA3ADBB20301C724BCEFF15098EE5639132DBEB4481FFAF9B586') | Out-Null
}
foreach ($task in $tasks) {
    Stop-ScheduledTask -TaskName $task.Name -TaskPath '\'
    Unregister-ScheduledTask -TaskName $task.Name -TaskPath '\' -Confirm:$false
}
Stop-OwnedGuard $exe
# Deliberately retain executable, first snapshots and state for audit/recovery.
# Do not undo process-memory patches or touch RemotePC, account, keys or cloud state.
Write-Output 'Owned guard tasks/process removed; files and first snapshots retained.'

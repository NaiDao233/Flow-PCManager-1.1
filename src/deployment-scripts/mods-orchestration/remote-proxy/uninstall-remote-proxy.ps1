[CmdletBinding()]
param(
    [string]$RemotePcDir,
    [string]$StateRoot = 'C:\Program Files\HwPcMod\remote-proxy',
    # Accepted for compatibility with the shared component undo arguments; not used here.
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager'
)
. "$PSScriptRoot\..\remote-reboot-guard\RemoteComponent.Common.ps1"
$RemotePcDir = Resolve-RemotePcDirectory $RemotePcDir
$StateRoot = [IO.Path]::GetFullPath($StateRoot)
Assert-NoReparse $StateRoot
$statePath = Join-Path $StateRoot 'component-state.json'
if (-not (Test-Path -LiteralPath $statePath)) { throw 'No first snapshot: refusing speculative uninstall.' }
$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
if ($state.Component -ne 'remote-proxy' -or $state.Version -ne 1 -or $state.RemotePcDir -ne $RemotePcDir) { throw 'State ownership mismatch.' }
$expectedPaths = @((Join-Path $RemotePcDir 'winHilinkSdkClient.dll'),(Join-Path $RemotePcDir 'winHilinkSdkClient_orig.dll'))
$nativeHash = 'EF5FD3E46361D9C2E43548AD877A95780A929D85CE77B574A3BEA40F3773BCFB'
$proxyHash = '87D8E0BE7DF4ED270DD10E505EA7B709929AC185E3441819EBD1A2BECDC294C9'
$records = @($state.First.Files)
if ($records.Count -ne 2 -or $records[0].Path -ne $expectedPaths[0] -or $records[1].Path -ne $expectedPaths[1]) { throw 'Snapshot path mismatch.' }
$changes = @()
foreach ($record in $records) {
    Assert-NoReparse $record.Path
    Assert-SnapshotFile $record
    if ($record.Exists -and $record.Hash -notin @($nativeHash,$proxyHash)) { throw 'Unknown snapshot hash.' }
    if (Test-Path -LiteralPath $record.Path) {
        $allowed = @($nativeHash)
        if ($record.Path -eq $expectedPaths[0]) { $allowed += $proxyHash }
        $liveHash = Assert-Hash $record.Path $allowed
        if (-not $record.Exists -or $liveHash -ne $record.Hash) { $changes += $record.Path }
    } elseif ($record.Exists) { $changes += $record.Path }
}
Assert-FilesUnlocked $changes
foreach ($record in $records) {
    if ($record.Exists) { Set-ManagedFile $record.Backup $record.Path $record.Hash }
    elseif (Test-Path -LiteralPath $record.Path) { Remove-Item -LiteralPath $record.Path -Force }
}
$state.Status = 'uninstalled'
Write-ComponentJson $statePath $state
Write-Output 'Exact first file snapshot restored; backups retained; no service/account/identity changes.'

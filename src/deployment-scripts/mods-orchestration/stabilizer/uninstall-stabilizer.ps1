[CmdletBinding()]
param(
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$StateRoot = 'C:\ProgramData\HwPcMod\stabilizer',
    [string]$TestRoot,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
if ($DryRun) { Write-Output 'Plan only: restore task, files, registry kind/value/existence and service startup/status from first snapshot. Keep backups and user data.'; return }
. (Join-Path $PSScriptRoot 'Stabilize.ps1') -PcManagerDir $PcManagerDir -StateRoot $StateRoot -TestRoot $TestRoot -Library
Initialize-Stabilizer
Restore-Stabilizer
Write-Output 'Stabilizer restored from original snapshot; backups, runtime and user data retained.'

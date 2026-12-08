[CmdletBinding()]
param(
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$StateRoot = 'C:\ProgramData\HwPcMod\stabilizer',
    [string]$TestRoot,
    [switch]$DryRun,
    [bool]$EnableColorModes = $true
)
$ErrorActionPreference = 'Stop'
if ($DryRun) { Write-Output 'Plan only: first snapshot, copy verified hybrid/official payloads, apply colors/ICC and remote ON, register task with explicit paths. No changes.'; return }
. (Join-Path $PSScriptRoot 'Stabilize.ps1') -PcManagerDir $PcManagerDir -StateRoot $StateRoot -TestRoot $TestRoot -EnableColorModes $EnableColorModes -Library
Initialize-Stabilizer
# All payloads must be available before taking a snapshot or touching machine state.
$payloads = @('Util_WPF.hybrid.dll','Util_WPF.official.dll')
foreach ($n in $payloads) {
    $p = Join-Path $script:StabilizerSource "files\$n"
    if (-not (Test-Path -LiteralPath $p)) { throw "Required payload missing: $p" }
}
Save-StabilizerOriginal
$original = Read-StabilizerOriginal
try {
    $runtime = Join-Path $StateRoot 'runtime'
    New-Item -ItemType Directory -Path (Join-Path $runtime 'files') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $script:StabilizerSource 'Stabilize.ps1') -Destination $runtime -Force -ErrorAction Stop
    Copy-Item -LiteralPath $adapter -Destination (Join-Path $runtime 'MachineState.ps1') -Force -ErrorAction Stop
    foreach ($n in $payloads) { Copy-Item -LiteralPath (Join-Path $script:StabilizerSource "files\$n") -Destination (Join-Path $runtime "files\$n") -Force -ErrorAction Stop }
    Invoke-Stabilizer
    if ($TestRoot) {
        if ($script:Machine.ContainsKey('FailTaskRegistration') -and $script:Machine.FailTaskRegistration) { throw 'Sandbox task registration failure' }
        $script:Machine.Tasks[$script:TaskName] = @{ Exists=$true; PcManagerDir=$PcManagerDir; StateRoot=$StateRoot; Hybrid=$EnableColorModes }
        Save-MachineFixture
    } else {
        foreach ($path in @($PcManagerDir,$StateRoot,$runtime)) { if ($path -match '["\r\n]') { throw 'Unsupported quote/newline in task path.' } }
        $mode = if ($EnableColorModes) { '' } else { ' -DisableColorModes' }
        $args = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -PcManagerDir "{1}" -StateRoot "{2}"{3}' -f (Join-Path $runtime 'Stabilize.ps1'), $PcManagerDir, $StateRoot, $mode
        $action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument $args
        $triggers = @(New-ScheduledTaskTrigger -AtStartup; New-ScheduledTaskTrigger -AtLogOn; New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(2)) -RepetitionInterval (New-TimeSpan -Minutes 30) -RepetitionDuration (New-TimeSpan -Days 3650))
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::FromMinutes(5))
        Register-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -Action $action -Trigger $triggers -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
    }
} catch {
    $failure = $_
    try { Restore-Stabilizer } catch { Write-Warning "Restore failed; original snapshot retained at $script:StatePath : $_" }
    throw $failure
}
Write-Output 'Stabilizer installed: hybrid enabled by default, remote enabled; original snapshot retained.'

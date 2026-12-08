[CmdletBinding()]
param(
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [string]$StateRoot = 'C:\ProgramData\HwPcMod\stabilizer',
    [string]$TestRoot,
    [switch]$DryRun,
    [bool]$EnableColorModes = $true,
    [switch]$DisableColorModes,
    [switch]$Library
)
$ErrorActionPreference = 'Stop'
$adapter = Join-Path $PSScriptRoot 'MachineState.ps1'
if (-not (Test-Path -LiteralPath $adapter)) { $adapter = Join-Path $PSScriptRoot '..\..\..\components\collaboration-unlock\MachineState.ps1' }
. $adapter
$script:StabilizerSource = $PSScriptRoot
$script:StabilizerStateRoot = $StateRoot
$script:StabilizerPcDir = $PcManagerDir
$script:Hybrid = $EnableColorModes -and -not $DisableColorModes
$script:TaskName = 'HwPcMod-Stabilizer'
function Initialize-Stabilizer {
    Initialize-MachineState $TestRoot
    Assert-SandboxPath $StateRoot
    Assert-SandboxPath $PcManagerDir
    $script:StatePath = Join-Path $StateRoot 'original.clixml'
    $script:ColorDir = if ($TestRoot) { Join-Path $TestRoot 'HwLcdEnhancement' } else { Join-Path (Split-Path -Parent $PcManagerDir) 'HwLcdEnhancement' }
    $script:ColorIni = if ($TestRoot) { Join-Path $TestRoot 'Comms\HwLcdEnhancement\SetColor.ini' } else { Join-Path $env:ProgramData 'Comms\HwLcdEnhancement\SetColor.ini' }
    $script:IccSource = if ($TestRoot) { Join-Path $TestRoot 'color' } else { Join-Path $env:windir 'System32\spool\drivers\color' }
}
function Read-StabilizerTask {
    if ($script:Sandbox) {
        if ($script:Machine.Tasks.ContainsKey($script:TaskName)) { return $script:Machine.Tasks[$script:TaskName] }
        return @{ Exists=$false }
    }
    $t = Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $script:TaskName
    if (-not $t) { return @{ Exists=$false } }
    if ([string]$t.State -eq 'Running') {
        # Exact owned task name: stop it before the first snapshot; never snapshot a running task.
        try { Stop-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -ErrorAction Stop } catch { }
        Start-Sleep -Milliseconds 700
        $t = Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $script:TaskName
        if ($t -and [string]$t.State -eq 'Running') { throw 'Existing stabilizer task is running; stop it explicitly before taking an exact snapshot.' }
    }
    if (-not $t) { return @{ Exists=$false } }
    return @{ Exists=$true; Xml=(Export-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -ErrorAction Stop) }
}
function Restore-StabilizerTask($Task) {
    if ($script:Sandbox) {
        if ($Task.Exists) { $script:Machine.Tasks[$script:TaskName] = $Task } else { $script:Machine.Tasks.Remove($script:TaskName) }
        Save-MachineFixture
        return
    }
    $current = Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $script:TaskName
    if ($current) { Stop-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop }
    if ($Task.Exists) { Register-ScheduledTask -TaskName $script:TaskName -Xml $Task.Xml -Force -ErrorAction Stop | Out-Null }
    elseif ($current) { Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction Stop }
}
function Get-StabilizerFiles {
    $dst = Join-Path $script:ColorDir 'Util_WPF.dll'
    if (Test-Path -LiteralPath $dst) {
        $name = if ($script:Hybrid) { 'Util_WPF.hybrid.dll' } else { 'Util_WPF.official.dll' }
        $source = Join-Path $script:StabilizerSource "files\$name"
        if (-not (Test-Path -LiteralPath $source)) { $source = Join-Path $script:StabilizerSource $name }
        $expected = if ($script:Hybrid) { '360DBB0132DDF4596E06B25B92F172CFD4FFE43DD2B09B60043618C992E81FA2' } else { 'D79E9D9E406BA917EE62BE2F1216974E997A9F2FE6A5E9B8DE47CD74F1578A1A' }
        if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne $expected) { throw "Invalid color payload: $source" }
        @{ Path=$dst; Source=$source }
        foreach ($n in @('native.icc','HDTV.icc','EBook.icc','sRGBICC.icc','displayP3.icc','digest.sha')) {
            $sp = Join-Path $script:IccSource $n
            $dp = Join-Path $script:ColorDir "config\icc\HookeG\$n"
            if ((Test-Path -LiteralPath $sp) -and -not (Test-Path -LiteralPath $dp)) { @{ Path=$dp; Source=$sp } }
        }
    }
    if (Test-Path -LiteralPath $script:ColorIni) { @{ Path=$script:ColorIni; Source=$null } }
}
function Save-StabilizerOriginal {
    if (Test-Path -LiteralPath $script:StatePath) { return }
    $service = Read-MachineService 'RemotePC_Service'
    if (-not $service.Exists) { throw 'RemotePC_Service missing: repair the official remote installation before enabling stabilizer.' }
    if ($service.Status -notin @('Running','Stopped')) { throw 'RemotePC_Service must be Running or Stopped before snapshot.' }
    $files = @(); $dirs = @()
    foreach ($f in @(Get-StabilizerFiles)) {
        $exists = Test-Path -LiteralPath $f.Path
        $files += @{ Path=$f.Path; Exists=$exists; Bytes=$(if ($exists) { [IO.File]::ReadAllBytes($f.Path) } else { $null }) }
        $parent = Split-Path -Parent $f.Path
        while ($parent -and -not (Test-Path -LiteralPath $parent)) {
            if ($dirs -notcontains $parent) { $dirs += $parent }
            $parent = Split-Path -Parent $parent
        }
    }
    $task = Read-StabilizerTask
    New-Item -ItemType Directory -Path $StateRoot -Force | Out-Null
    Save-FirstState $script:StatePath @{ Version=1; PcManagerDir=[IO.Path]::GetFullPath($PcManagerDir); TestRoot=$script:Sandbox; Files=$files; Directories=$dirs; Service=$service; Registry=(Read-MachineValue 'Registry64' 'SOFTWARE\Huawei\PCManager' 'SetupType'); Task=$task }
}
function Read-StabilizerOriginal {
    if (-not (Test-Path -LiteralPath $script:StatePath)) { throw 'Original stabilizer snapshot missing; refusing unbacked changes.' }
    $s = Import-Clixml -LiteralPath $script:StatePath
    if ($s.PcManagerDir -ne [IO.Path]::GetFullPath($PcManagerDir) -or $s.TestRoot -ne $script:Sandbox) { throw 'State belongs to another installation or sandbox.' }
    return $s
}
function Restore-Stabilizer {
    $s = Read-StabilizerOriginal
    Restore-StabilizerTask $s.Task
    foreach ($f in $s.Files) {
        Assert-SandboxPath $f.Path
        if ($f.Exists) {
            New-Item -ItemType Directory -Path (Split-Path -Parent $f.Path) -Force | Out-Null
            [IO.File]::WriteAllBytes($f.Path, [byte[]]$f.Bytes)
        } elseif (Test-Path -LiteralPath $f.Path) { Remove-Item -LiteralPath $f.Path -Force -ErrorAction Stop }
    }
    foreach ($d in @($s.Directories | Sort-Object Length -Descending)) {
        Assert-SandboxPath $d
        if ((Test-Path -LiteralPath $d) -and @(Get-ChildItem -LiteralPath $d -Force).Count -eq 0) { Remove-Item -LiteralPath $d -ErrorAction Stop }
    }
    Write-MachineValue $s.Registry
    Restore-MachineService $s.Service
    # Retain original.clixml, runtime, logs, and all unrelated/user data for recovery.
}
function Invoke-Stabilizer {
    $s = Read-StabilizerOriginal
    foreach ($f in @(Get-StabilizerFiles)) {
        if (@($s.Files | Where-Object Path -eq $f.Path).Count -eq 0) { throw "New target not in first snapshot: $($f.Path). Restore before changing installation layout." }
        if ($f.Source) {
            New-Item -ItemType Directory -Path (Split-Path -Parent $f.Path) -Force | Out-Null
            if (-not (Test-Path -LiteralPath $f.Path) -or (Get-FileHash -LiteralPath $f.Path).Hash -ne (Get-FileHash -LiteralPath $f.Source).Hash) { Copy-Item -LiteralPath $f.Source -Destination $f.Path -Force -ErrorAction Stop }
        } else {
            $text = [IO.File]::ReadAllText($f.Path)
            if ($text -notmatch '(?m)^\[COLORFIELD\]') { [IO.File]::AppendAllText($f.Path, "`r`n[COLORFIELD]`r`nCurrentColorFieldMode =0`r`n", [Text.Encoding]::UTF8) }
        }
    }
    Set-MachineValue 'Registry64' 'SOFTWARE\Huawei\PCManager' 'SetupType' 'DWord' 2
    $remote = Read-MachineService 'RemotePC_Service'
    if (-not $remote.Exists -or $remote.Status -notin @('Running','Stopped')) { throw 'RemotePC_Service missing or transitioning.' }
    Set-MachineService 'RemotePC_Service' 'Automatic' 'Running'
}
if (-not $Library) {
    if ($DryRun) { Write-Output 'Plan only: maintain default hybrid five-color mode, ICC and Remote enabled from original snapshot; no mutations.'; return }
    Initialize-Stabilizer
    try { Invoke-Stabilizer } catch {
        $failure = $_
        try { Restore-Stabilizer } catch { Write-Warning "Restore failed; snapshot retained: $_" }
        throw $failure
    }
}

#requires -Version 5.1
[CmdletBinding()]
param([switch]$Force,[string]$PcManagerDir='C:\Program Files\Huawei\PCManager',[string]$TargetRoot='',[switch]$UserOnly)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$files=Join-Path $root 'files'
if(-not $TargetRoot){$TargetRoot=Join-Path $env:LOCALAPPDATA 'HwPcMod'}
$manifest=Get-Content -LiteralPath (Join-Path $root 'manifest.json') -Raw -Encoding UTF8|ConvertFrom-Json
foreach($entry in $manifest.files){
    $p=Join-Path $files $entry.name
    if(-not(Test-Path -LiteralPath $p -PathType Leaf)-or(Get-FileHash -LiteralPath $p).Hash -ne $entry.sha256){throw ('Recording source hash mismatch: '+$entry.name)}
}
New-Item -ItemType Directory -Path $TargetRoot -Force|Out-Null
$stateRoot=Join-Path $TargetRoot 'recording-component'
New-Item -ItemType Directory -Path $stateRoot -Force|Out-Null
$statePath=Join-Path $stateRoot 'state.json'
$targets=@(
    @{Name='welook_cfr.dll';Path=(Join-Path $TargetRoot 'welook_cfr.dll')},
    @{Name='HwPcModRec.exe';Path=(Join-Path $TargetRoot 'HwPcModRec.exe')},
    @{Name='welook.ini.template';Path=(Join-Path $TargetRoot 'welook.ini.template')}
)
if(-not $UserOnly){
    if(-not(Test-Path -LiteralPath (Join-Path $PcManagerDir 'PCManager.exe'))){throw 'PCManager target missing'}
    $targets+=@{Name='HwrecSettings.exe';Path=(Join-Path $PcManagerDir 'HwPcMod\HwrecSettings.exe')}
}
if(Test-Path -LiteralPath $statePath){
    $state=Get-Content -LiteralPath $statePath -Raw -Encoding UTF8|ConvertFrom-Json
    if($state.TargetRoot -ne $TargetRoot -or [bool]$state.UserOnly -ne [bool]$UserOnly){throw 'Recording ownership state mismatch'}
    foreach($entry in $state.Files){if($entry.Existed -and (Get-FileHash -LiteralPath $entry.Backup).Hash -ne $entry.Hash){throw 'Recording original backup damaged'}}
}else{
    $records=foreach($t in $targets){
        $exists=Test-Path -LiteralPath $t.Path -PathType Leaf
        $backup=Join-Path $stateRoot ($t.Name+'.original')
        $hash=$null
        if($exists){if(Test-Path -LiteralPath $backup){throw 'Unowned recording backup exists'};$hash=(Get-FileHash -LiteralPath $t.Path).Hash;Copy-Item -LiteralPath $t.Path -Destination $backup}
        [ordered]@{Name=$t.Name;Path=$t.Path;Existed=[bool]$exists;Backup=$backup;Hash=$hash}
    }
    $state=[pscustomobject]@{Schema=1;TargetRoot=$TargetRoot;UserOnly=[bool]$UserOnly;PcManagerDir=$PcManagerDir;Files=@($records);Status='prepared'}
    $state|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $statePath -Encoding UTF8
}
foreach($t in $targets){
    if($t.Path -notin @($state.Files.Path)){throw 'Recording targets changed since first install'}
    New-Item -ItemType Directory -Path (Split-Path -Parent $t.Path) -Force|Out-Null
    Copy-Item -LiteralPath (Join-Path $files $t.Name) -Destination $t.Path -Force
    if((Get-FileHash -LiteralPath $t.Path).Hash -ne (Get-FileHash -LiteralPath (Join-Path $files $t.Name)).Hash){throw 'Recording deployment verification failed'}
}
$ini=Join-Path $TargetRoot 'welook.ini'
if(-not(Test-Path -LiteralPath $ini)){Copy-Item -LiteralPath (Join-Path $files 'welook.ini.template') -Destination $ini}
$state.Status='installed'
$state|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $statePath -Encoding UTF8
Write-Output 'Recording files deployed and verified; existing user settings retained. Capture performance requires device testing.'

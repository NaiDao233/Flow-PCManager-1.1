param([string]$PcManagerDir='', [string]$StateRoot='', [string]$TargetUserSid='', [string]$TestRoot='')
& "$PSScriptRoot\Component.ps1" -Action Uninstall @PSBoundParameters

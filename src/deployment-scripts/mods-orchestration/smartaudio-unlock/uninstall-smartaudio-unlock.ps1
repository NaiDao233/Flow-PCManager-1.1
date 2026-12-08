param([string]$PcManagerDir='', [string]$StateRoot='', [string]$TestRoot='')
& "$PSScriptRoot\Component.ps1" -Action Uninstall @PSBoundParameters

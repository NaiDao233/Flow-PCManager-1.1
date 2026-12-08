[CmdletBinding()]
param(
    [string]$RemotePcDir,
    [string]$StateRoot = 'C:\Program Files\HwPcMod\remote-proxy',
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager'
)
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot\Ensure-RemoteProxy.ps1" -RemotePcDir $RemotePcDir -StateRoot $StateRoot -PcManagerDir $PcManagerDir

param([Parameter(Mandatory=$true)][string]$TargetUserSid)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if ($sid -ne $TargetUserSid -or $sid -in @('S-1-5-18','S-1-5-19','S-1-5-20')) { throw 'PopupGuard must run as the target interactive user' }
$dir=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'HwPcMod\popupguard'
New-Item -ItemType Directory -Path $dir -Force | Out-Null
# Create silent default config only; never pre-create an empty stub rules.txt
# so PopupGuard.exe can populate/upgrade the full curated ruleset.
$cfgPath=Join-Path $dir 'config.ini'
if (-not [IO.File]::Exists($cfgPath)) {
    $stream=[IO.File]::Open($cfgPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
    try { $bytes=[Text.Encoding]::UTF8.GetBytes("silent=true`r`nmigrated_v2=1`r`n"); $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}
$exe=Join-Path $PSScriptRoot 'PopupGuard.exe'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Payload missing: $exe" }
& $exe
if ($LASTEXITCODE -ne 0) { throw "PopupGuard exited: $LASTEXITCODE" }

#requires -Version 5.1
<#
.SYNOPSIS
    Build the process-scoped hardware identity compatibility layer (identity-v3.3.0):
      1. build\version.dll            (also deployable as HwPcModHook.dll)
      2. build\winHilinkSdkClient.dll (RemotePC forwarding proxy)
.DESCRIPTION
    Supports Zig (`zig cc`, set via $env:ZIG_EXE or PATH) or MSVC (`cl.exe` in a VS 2022 Developer Prompt).
    Strictly uses relative paths and does NOT copy or redistribute any third-party binaries.
#>
[CmdletBinding()]
param(
    [ValidateSet('auto', 'zig', 'msvc')][string]$Toolchain = 'auto'
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$outDir = Join-Path $root 'build'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$zigExe = if ($env:ZIG_EXE -and (Test-Path -LiteralPath $env:ZIG_EXE)) { $env:ZIG_EXE } else { (Get-Command zig -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source) }
$clExe  = (Get-Command cl.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source)

if ($Toolchain -eq 'auto') {
    if ($zigExe) { $Toolchain = 'zig' }
    elseif ($clExe) { $Toolchain = 'msvc' }
    else { throw "Neither 'zig' (in PATH or `$env:ZIG_EXE) nor MSVC 'cl.exe' was found. Run from a VS 2022 x64 Developer Prompt or install Zig." }
}

$versionC  = Join-Path $root 'version.c'
$verDef    = Join-Path $root 'version.def'
$hilinkDef = Join-Path $root 'winHilinkSdkClient.def'
$outVer    = Join-Path $outDir 'version.dll'
$outHilink = Join-Path $outDir 'winHilinkSdkClient.dll'

if ($Toolchain -eq 'zig') {
    if (-not $zigExe) { throw "zig not found." }
    Write-Host "=== Building with zig cc: $zigExe ==="
    & $zigExe cc -target x86_64-windows-gnu -U_WIN32_WINNT -D_WIN32_WINNT=0x0A00 -O2 -Wall -Wextra -Wno-unused-function -shared `
        -o $outVer $versionC $verDef -lpsapi -ladvapi32
    if ($LASTEXITCODE -ne 0) { throw "version.dll build failed ($LASTEXITCODE)" }

    & $zigExe cc -target x86_64-windows-gnu -U_WIN32_WINNT -D_WIN32_WINNT=0x0A00 -O2 -Wall -Wextra -Wno-unused-function -shared `
        -o $outHilink $versionC $hilinkDef -lpsapi -ladvapi32
    if ($LASTEXITCODE -ne 0) { throw "winHilinkSdkClient.dll build failed ($LASTEXITCODE)" }
} else {
    if (-not $clExe) { throw "MSVC cl.exe not found in PATH." }
    Write-Host "=== Building with MSVC: $clExe ==="
    Push-Location $outDir
    try {
        & $clExe /nologo /O2 /MT /W3 /D_WIN32_WINNT=0x0A00 /LD $versionC /Fe:$outVer /link /DEF:$verDef psapi.lib advapi32.lib
        if ($LASTEXITCODE -ne 0) { throw "version.dll build failed ($LASTEXITCODE)" }

        & $clExe /nologo /O2 /MT /W3 /D_WIN32_WINNT=0x0A00 /LD $versionC /Fe:$outHilink /link /DEF:$hilinkDef psapi.lib advapi32.lib
        if ($LASTEXITCODE -ne 0) { throw "winHilinkSdkClient.dll build failed ($LASTEXITCODE)" }
    } finally { Pop-Location }
}

foreach ($f in @($outVer, $outHilink)) {
    $fi = Get-Item -LiteralPath $f
    $sha = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash
    Write-Host ("Built {0} ({1:N1} KB, SHA256={2})" -f $fi.Name, ($fi.Length / 1KB), $sha)
}

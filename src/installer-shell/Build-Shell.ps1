#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$CoreExe,
    [Parameter(Mandatory = $true)][string]$OutSetupExe
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$wpf = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\WPF'

$coreHash = (Get-FileHash -LiteralPath $CoreExe -Algorithm SHA256).Hash.ToUpperInvariant()
$coreLength = (Get-Item -LiteralPath $CoreExe).Length

# Use Bundle mode (Distribution=$false -> fast SHA-256 verified payload extraction, zero startup decryption overhead!)
$constants = @"
public static class BuildInfo {
    public const bool Distribution = false;
    public const string PayloadHash = "$coreHash";
    public const long PayloadLength = ${coreLength}L;
    public const string PublicKey = "";
    public const string KeyA = "";
    public const string KeyB = "";
}
"@
$buildInfoCs = Join-Path $root 'BuildInfo.cs'
[IO.File]::WriteAllText($buildInfoCs, $constants, (New-Object Text.UTF8Encoding($false)))

$refs = @(
    '/r:System.dll',
    '/r:System.Core.dll',
    '/r:System.Xaml.dll',
    ('/r:' + (Join-Path $wpf 'WindowsBase.dll')),
    ('/r:' + (Join-Path $wpf 'PresentationCore.dll')),
    ('/r:' + (Join-Path $wpf 'PresentationFramework.dll'))
)
$sources = @(
    (Join-Path $root 'Shell.cs'),
    (Join-Path $root 'Engine.cs'),
    (Join-Path $root 'SecurePackage.cs'),
    (Join-Path $root 'AssemblyInfo.cs'),
    $buildInfoCs
)
$assetsDir = Join-Path $root '..\..\assets'
$brandPng = if (Test-Path (Join-Path $root 'FlowBrand.png')) { Join-Path $root 'FlowBrand.png' } else { Join-Path $assetsDir 'FlowBrand.png' }
$heroPng  = if (Test-Path (Join-Path $root 'FlowHero.png'))  { Join-Path $root 'FlowHero.png'  } else { Join-Path $assetsDir 'FlowHero.png' }
$iconFile = if (Test-Path (Join-Path $root 'Flow.ico'))      { Join-Path $root 'Flow.ico'      } else { Join-Path $assetsDir 'Flow.ico' }
$resources = @(
    ('/resource:' + (Join-Path $root 'Shell.xaml') + ',Shell.xaml'),
    ('/resource:' + (Join-Path $root 'Notice.txt') + ',Notice.txt'),
    ('/resource:' + $brandPng + ',Brand.png'),
    ('/resource:' + $heroPng + ',Hero.png')
)
$baseArgs = @('/nologo', '/target:winexe', '/platform:x64', '/optimize+', '/codepage:65001', ('/win32icon:' + $iconFile))

$manifest = Get-Content (Join-Path $root 'admin.manifest') -Raw
$previewManifest = Join-Path $root 'preview.manifest'
[IO.File]::WriteAllText($previewManifest, $manifest.Replace('requireAdministrator', 'asInvoker'), (New-Object Text.UTF8Encoding($false)))

$previewExe = Join-Path $root 'Preview.exe'
$bootstrapExe = Join-Path $root 'Bootstrap.exe'

& $compiler @baseArgs @refs @resources /define:PREVIEW ('/win32manifest:' + $previewManifest) ('/out:' + $previewExe) @sources
if ($LASTEXITCODE -ne 0) { throw "Preview.exe compile failed (exit=$LASTEXITCODE)" }

& $compiler @baseArgs @refs @resources ('/win32manifest:' + (Join-Path $root 'admin.manifest')) ('/out:' + $bootstrapExe) @sources
if ($LASTEXITCODE -ne 0) { throw "Bootstrap.exe compile failed (exit=$LASTEXITCODE)" }

$outDir = Split-Path -Parent $OutSetupExe
if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
$destFull = [IO.Path]::GetFullPath($OutSetupExe)

$outStream = [IO.File]::Create($destFull)
try {
    foreach ($p in @($bootstrapExe, $CoreExe)) {
        $inStream = [IO.File]::OpenRead($p)
        try { $inStream.CopyTo($outStream) } finally { $inStream.Dispose() }
    }
    $hashBytes = New-Object byte[] 32
    for ($i = 0; $i -lt 32; $i++) { $hashBytes[$i] = [Convert]::ToByte($coreHash.Substring($i * 2, 2), 16) }
    $outStream.Write($hashBytes, 0, 32)
    $lenBytes = [BitConverter]::GetBytes([long]$coreLength)
    $outStream.Write($lenBytes, 0, 8)
    $magicBytes = [Text.Encoding]::ASCII.GetBytes('HWPCPACKAGE00002')
    $outStream.Write($magicBytes, 0, 16)
} finally {
    $outStream.Dispose()
}

$fi = Get-Item -LiteralPath $destFull
Write-Host ("Wrapped Modern Setup: {0} ({1:N2} MB, CoreSHA256={2})" -f $fi.FullName, ($fi.Length / 1MB), $coreHash)

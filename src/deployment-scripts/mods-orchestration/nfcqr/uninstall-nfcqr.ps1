# Remove the PCManager NFC one-hop page and its one-shot QR generator.
param([string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager')
$ErrorActionPreference = 'SilentlyContinue'
$logDir = Join-Path $env:ProgramData 'HwPcMod\nfcqr'
$log = Join-Path $logDir 'install.log'
function L([string]$m) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $m) }

try { Get-Process NfcQrCard | Stop-Process -Force } catch { }
$startup = [Environment]::GetFolderPath('Startup')
$lnk = Join-Path $startup 'HwPcMod-NFC-QR.lnk'
if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force; L "removed $lnk" }

$backup = Join-Path $PSScriptRoot 'native-layout-backup'
$folder = Join-Path $PcManagerDir 'res\layout\phonebrief'
foreach ($name in @('nearPairWnd.xml', 'nearPairWnd1.xml', 'oneHopConnect.xml')) {
    $saved = Join-Path $backup $name
    if (Test-Path -LiteralPath $saved) {
        try { Copy-Item -LiteralPath $saved -Destination (Join-Path $folder $name) -Force; L "restored $name" } catch { L ("restore failed ${name}: " + $_.Exception.Message) }
    }
}
$extra = Join-Path $folder 'nativeNfcConnect.xml'
if (Test-Path -LiteralPath $extra) { Remove-Item -LiteralPath $extra -Force; L 'removed nativeNfcConnect.xml' }

foreach ($old in @('app', 'app-sc', 'NfcQrCard.exe')) {
    $path = Join-Path $logDir $old
    if (Test-Path -LiteralPath $path) { try { Remove-Item -LiteralPath $path -Recurse -Force; L "removed $path" } catch { } }
}

Write-Output 'NFC one-hop page removed (logs/config under %LOCALAPPDATA%\HwPcMod kept).'
exit 0

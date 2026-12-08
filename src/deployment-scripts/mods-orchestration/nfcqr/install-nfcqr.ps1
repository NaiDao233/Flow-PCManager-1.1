# Install the PCManager NFC one-hop page and its one-shot QR generator.
# Runs elevated (the installer does this automatically). No resident process.
param([string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager')
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath (Join-Path $PcManagerDir 'PCManager.exe'))) { throw ('PCManager target missing: ' + $PcManagerDir) }
$logDir = Join-Path $env:ProgramData 'HwPcMod\nfcqr'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir 'install.log'
function L([string]$m) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $m) }

# Migrate from the old resident .NET helper if present.
try { Get-Process NfcQrCard -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch { }
foreach ($old in @('app', 'app-sc', 'NfcQrCard.exe')) {
    $path = Join-Path $logDir $old
    if (Test-Path -LiteralPath $path) {
        try { Remove-Item -LiteralPath $path -Recurse -Force; L "removed old $path" } catch { L ("remove old failed: " + $_.Exception.Message) }
    }
}

$script = Join-Path $PSScriptRoot 'update-nfc-qr.ps1'
$qrcoder = Join-Path $PSScriptRoot 'QRCoder.dll'
if (-not (Test-Path -LiteralPath $script)) { throw "update-nfc-qr.ps1 missing next to $PSScriptRoot" }
if (-not (Test-Path -LiteralPath $qrcoder)) { throw "QRCoder.dll missing next to $PSScriptRoot" }

$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$startup = [Environment]::GetFolderPath('Startup')
$lnk = Join-Path $startup 'HwPcMod-NFC-QR.lnk'
try {
    $ws = New-Object -ComObject WScript.Shell
    $sc = $ws.CreateShortcut($lnk)
    $sc.TargetPath = $powershell
    $sc.Arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $script + '"'
    $sc.WorkingDirectory = $PSScriptRoot
    $sc.WindowStyle = 7
    $sc.Description = 'HwPcMod NFC one-hop QR'
    $sc.Save()
    L "shortcut $lnk"
} catch { L ("shortcut failed: " + $_.Exception.Message) }

try {
    & $powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $script
    L 'QR generated once (one-shot)'
} catch { L ("QR generation failed: " + $_.Exception.Message) }

$apply = Join-Path $PSScriptRoot 'apply-native-page.ps1'
if (Test-Path -LiteralPath $apply) {
    try {
        $out = & $apply -PcmDir $PcManagerDir 2>&1
        if ($out) { L ('apply-native-page: ' + (($out | ForEach-Object { [string]$_ }) -join ' | ')) }
        else { L 'native NFC page applied' }
    } catch {
        L ('native page skipped (non-fatal): ' + $_.Exception.Message)
    }
} else {
    L 'apply-native-page.ps1 missing; native page not applied'
}

Write-Output "NFC one-hop page installed (no resident helper): $PSScriptRoot"
exit 0

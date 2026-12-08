param([string]$PcmDir = 'C:\Program Files\Huawei\PCManager')
$ErrorActionPreference = 'Stop'
$folder = Join-Path $PcmDir 'res\layout\phonebrief'
$backup = Join-Path $PSScriptRoot 'native-layout-backup'
New-Item -ItemType Directory -Path $backup -Force | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-Result([string]$msg) {
    try { $msg | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'native-page-result.txt') -Encoding UTF8 } catch {}
}
function Write-TextWithRetry([string]$path, [string]$content) {
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        try {
            if (Test-Path -LiteralPath $path) {
                try {
                    $fi = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
                    if ($fi -and $fi.IsReadOnly) { $fi.IsReadOnly = $false }
                } catch {}
            }
            [System.IO.File]::WriteAllText($path, $content, $utf8)
            return $true
        } catch {
            if ($attempt -lt 4) {
                try { Get-Process -Name 'PCManager','PCManagerTray' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue } catch {}
                Start-Sleep -Milliseconds 400
            } else {
                throw
            }
        }
    }
    return $false
}

# The page layout is tied to the PCManager build. Skip gracefully instead of breaking the UI
# or aborting the entire HwPcMod installation after a PCManager version change.
$expectedFile = Join-Path $PSScriptRoot 'pcm-version-expected.txt'
if (Test-Path -LiteralPath $expectedFile) {
    $expected = (Get-Content -LiteralPath $expectedFile -Raw).Trim()
    $liveVersion = ''
    try {
        $liveVersion = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PC Manager' -Name DisplayVersion -ErrorAction Stop).DisplayVersion
    } catch {}
    if (-not $liveVersion) {
        try {
            $exe = Join-Path $PcmDir 'PCManager.exe'
            if (Test-Path -LiteralPath $exe) { $liveVersion = [string](Get-Item -LiteralPath $exe).VersionInfo.ProductVersion }
        } catch {}
    }
    $verMatch = (-not $expected) -or (-not $liveVersion) -or ($liveVersion -eq $expected) -or $liveVersion.StartsWith($expected, [StringComparison]::OrdinalIgnoreCase)
    if (-not $verMatch) {
        $msg = 'SKIP: PCManager version changed: expected ' + $expected + ', found ' + $liveVersion + '; native NFC page not applied'
        Write-Result $msg
        Write-Output $msg
        exit 0
    }
}

if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
    $msg = 'SKIP: phonebrief layout directory missing: ' + $folder
    Write-Result $msg
    Write-Output $msg
    exit 0
}

try {
    foreach ($name in @('nearPairWnd.xml', 'nearPairWnd1.xml', 'oneHopConnect.xml')) {
        $live = Join-Path $folder $name
        $saved = Join-Path $backup $name
        if (-not (Test-Path -LiteralPath $saved)) {
            if (-not (Test-Path -LiteralPath $live)) {
                $msg = 'SKIP: layout file missing: ' + $live
                Write-Result $msg
                Write-Output $msg
                exit 0
            }
            Copy-Item -LiteralPath $live -Destination $saved -Force
        }
    }
    $wnd = [System.IO.File]::ReadAllText((Join-Path $backup 'nearPairWnd.xml'))
    $wnd1 = [System.IO.File]::ReadAllText((Join-Path $backup 'nearPairWnd1.xml'))
    $label = 'NFC ' + [string][char]0x626B + [char]0x7801 + [char]0x8FDE + [char]0x63A5
    $bind = "text=`"bind='IDS_HANDOFF_NEAR_PAIR_UI_PYP'`""
    $wnd = $wnd.Replace($bind, "text=`"$label`"")
    $wnd1 = $wnd1.Replace($bind, "text=`"$label`"")
    [xml]$parsedWnd = $wnd
    [xml]$parsedWnd1 = $wnd1
    [void](Write-TextWithRetry (Join-Path $folder 'nearPairWnd.xml') $wnd)
    [void](Write-TextWithRetry (Join-Path $folder 'nearPairWnd1.xml') $wnd1)

    $page = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'nativeOneHopPage.xml'))
    $rawAsset = (Join-Path $env:LOCALAPPDATA 'HwPcMod\nfc-onehop.png').Replace('\', '/')
    # Avoid breaking Duilib file='...' attribute if username contains single quote or XML special chars
    if ($rawAsset.IndexOf("'") -ge 0 -or $rawAsset.IndexOf('"') -ge 0) {
        $rawAsset = (Join-Path $env:ProgramData 'HwPcMod\nfcqr\nfc-onehop.png').Replace('\', '/')
    }
    $asset = [System.Security.SecurityElement]::Escape($rawAsset)
    $page = $page.Replace('__HWPCMOD_NFC_QR_ASSET__', $asset)
    $page = [regex]::Replace($page, 'C:/Users/[^/''"]+/AppData/Local/HwPcMod/nfc-onehop\.png', $asset)
    [xml]$parsedPage = $page
    [void](Write-TextWithRetry (Join-Path $folder 'oneHopConnect.xml') $page)
    Write-Result 'Native one-hop page installed.'
} catch {
    $errText = 'SKIP (non-fatal): ' + $_.Exception.Message
    Write-Result ($errText + "`r`n" + ($_ | Out-String))
    Write-Output $errText
    exit 0
}

$ErrorActionPreference = 'Stop'
$HwDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
New-Item -ItemType Directory -Force -Path $HwDir | Out-Null
$Ini = Join-Path $HwDir 'nfcqr.ini'
$Out = Join-Path $HwDir 'nfc-onehop.png'
$Log = Join-Path $HwDir 'nfcqr.log'
$Qrcoder = Join-Path $PSScriptRoot 'QRCoder.dll'

function Write-Log([string]$Text) {
    try {
        if ((Test-Path $Log) -and ((Get-Item $Log).Length -gt 1000000)) { Remove-Item $Log -Force }
        Add-Content -LiteralPath $Log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $Text)
    } catch { }
}

$unifiedSn = ''
try {
    $idJson = 'C:\ProgramData\HwPcMod\identity-v3\machine-identity.json'
    if (Test-Path -LiteralPath $idJson) {
        $idObj = Get-Content -LiteralPath $idJson -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($idObj.sn -and ([string]$idObj.sn -match '^[A-Z0-9]{16}$')) {
            $unifiedSn = [string]$idObj.sn
        }
    }
} catch { }

$sn = if ($unifiedSn) { $unifiedSn } else { '5EKPM18320000397' }
$mac = ''
$macMode = 'auto'
$model = '00000506'
if (Test-Path $Ini) {
    foreach ($line in Get-Content -LiteralPath $Ini) {
        $text = $line.Trim()
        $eq = $text.IndexOf('=')
        if ($eq -lt 1 -or $text.StartsWith('#')) { continue }
        $key = $text.Substring(0, $eq).Trim().ToLowerInvariant()
        $value = $text.Substring($eq + 1).Trim()
        if ($value.Length -eq 0) { continue }
        switch ($key) {
            'sn' { $sn = $value }
            'mac' { $mac = $value }
            'mac_mode' { $macMode = $value.ToLowerInvariant() }
            'model' { $model = $value }
            'modelid' { $model = $value }
        }
    }
}
if ($unifiedSn -and ($sn -eq '5EKPM18320000397' -or $sn -eq 'JGHPM23515001668')) {
    $sn = $unifiedSn
}

function Clean-Mac([string]$Value) {
    return ($Value -replace '[: -]', '').ToUpperInvariant()
}
function Test-Mac([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return ((Clean-Mac $Value) -match '^[0-9A-F]{12}$')
}

function Get-BluetoothRadioMacViaApi {
    try {
        if (-not ('HwPcModBtRadioApi' -as [type])) {
            $cs = @'
using System;
using System.Runtime.InteropServices;
public static class HwPcModBtRadioApi {
    [StructLayout(LayoutKind.Sequential)]
    struct BLUETOOTH_FIND_RADIO_PARAMS { public uint dwSize; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct BLUETOOTH_RADIO_INFO {
        public uint dwSize;
        public ulong address;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 248)]
        public string szName;
        public uint ulClassofDevice;
        public ushort lmpSubversion;
        public ushort manufacturer;
    }
    [DllImport("BluetoothAPIs.dll", SetLastError = true)]
    static extern IntPtr BluetoothFindFirstRadio(ref BLUETOOTH_FIND_RADIO_PARAMS p, out IntPtr phRadio);
    [DllImport("BluetoothAPIs.dll", SetLastError = true)]
    static extern bool BluetoothFindRadioClose(IntPtr hFind);
    [DllImport("BluetoothAPIs.dll", SetLastError = true)]
    static extern uint BluetoothGetRadioInfo(IntPtr hRadio, ref BLUETOOTH_RADIO_INFO pRadioInfo);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr hObject);

    public static string GetPrimaryRadioMac() {
        var fp = new BLUETOOTH_FIND_RADIO_PARAMS { dwSize = (uint)Marshal.SizeOf(typeof(BLUETOOTH_FIND_RADIO_PARAMS)) };
        IntPtr hRadio = IntPtr.Zero;
        IntPtr hFind = BluetoothFindFirstRadio(ref fp, out hRadio);
        if (hFind == IntPtr.Zero) return "";
        try {
            var info = new BLUETOOTH_RADIO_INFO { dwSize = (uint)Marshal.SizeOf(typeof(BLUETOOTH_RADIO_INFO)) };
            if (BluetoothGetRadioInfo(hRadio, ref info) == 0 && info.address != 0) {
                byte[] b = BitConverter.GetBytes(info.address);
                return string.Format("{0:X2}{1:X2}{2:X2}{3:X2}{4:X2}{5:X2}", b[5], b[4], b[3], b[2], b[1], b[0]);
            }
            return "";
        } finally {
            if (hRadio != IntPtr.Zero) CloseHandle(hRadio);
            BluetoothFindRadioClose(hFind);
        }
    }
}
'@
            Add-Type -TypeDefinition $cs -ErrorAction Stop
        }
        $m = Clean-Mac ([HwPcModBtRadioApi]::GetPrimaryRadioMac())
        if ($m -match '^[0-9A-F]{12}$' -and $m -ne '000000000000') { return $m }
    } catch { }
    return $null
}

$detected = $null
$detectSource = ''
if ($macMode -ne 'fixed') {
    # Layer 1 (Authoritative): Windows BluetoothAPIs.dll BluetoothGetRadioInfo (works even when BT PAN is absent/disabled!)
    $detected = Get-BluetoothRadioMacViaApi
    if ($detected) { $detectSource = 'BluetoothAPIs' }

    # Layer 2: Hidden/Disconnected Bluetooth PAN via Get-NetAdapter -IncludeHidden
    if (-not $detected) {
        try {
            $na = Get-NetAdapter -IncludeHidden -ErrorAction Stop |
                Where-Object { $_.MacAddress -and ($_.InterfaceDescription -like '*Bluetooth*' -or $_.PnPDeviceID -like 'BTH\*') }
            foreach ($a in @($na)) {
                $candidate = Clean-Mac ([string]$a.MacAddress)
                if ($candidate -match '^[0-9A-F]{12}$' -and $candidate -ne '000000000000') {
                    $detected = $candidate; $detectSource = 'NetAdapterHidden'; break
                }
            }
        } catch { }
    }

    # Layer 3: BTHPORT registry local radio keys
    if (-not $detected) {
        try {
            $keysRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\Keys'
            if (Test-Path -LiteralPath $keysRoot) {
                foreach ($sub in @(Get-ChildItem -LiteralPath $keysRoot -ErrorAction SilentlyContinue)) {
                    $candidate = Clean-Mac ([string]$sub.PSChildName)
                    if ($candidate -match '^[0-9A-F]{12}$' -and $candidate -ne '000000000000') {
                        $detected = $candidate; $detectSource = 'BTHPORT-Keys'; break
                    }
                }
            }
        } catch { }
    }

    # Layer 4 (Legacy fallback): Win32_NetworkAdapter Bluetooth PAN
    if (-not $detected) {
        try {
            $adapters = Get-CimInstance Win32_NetworkAdapter -ErrorAction Stop |
                Where-Object { $_.MACAddress -and ($_.Name -like '*Bluetooth Device (Personal Area Network)*' -or $_.PNPDeviceID -like 'BTH\*') }
            foreach ($adapter in @($adapters)) {
                $candidate = Clean-Mac ([string]$adapter.MACAddress)
                if ($candidate -match '^[0-9A-F]{12}$' -and $candidate -ne '000000000000') {
                    $detected = $candidate; $detectSource = 'Win32_NetworkAdapter'; break
                }
            }
        } catch { }
    }
}
if ($macMode -eq 'fixed' -and (Test-Mac $mac)) {
    $mac = Clean-Mac $mac
} elseif ($detected) {
    $mac = $detected
} elseif (Test-Mac $mac) {
    $mac = Clean-Mac $mac
} else {
    $mac = ''
}

$valid = ($sn.Length -ge 6) -and ($sn -notmatch '[|\r\n]') -and (Test-Mac $mac) -and ($model -match '^[0-9A-Fa-f]{8}$')
$payload = 'SN=' + $sn + '|MAC=' + $mac + '|MODELID=' + $model

Add-Type -AssemblyName System.Drawing
$canvas = New-Object System.Drawing.Bitmap 190, 190
$graphics = [System.Drawing.Graphics]::FromImage($canvas)
$graphics.Clear([System.Drawing.Color]::White)
try {
    if (-not $valid) { throw 'No valid one-hop identity or Bluetooth address was found.' }
    Add-Type -Path $Qrcoder
    $generator = New-Object QRCoder.QRCodeGenerator
    $data = $generator.CreateQrCode($payload, [QRCoder.QRCodeGenerator+ECCLevel]::M)
    $qr = New-Object QRCoder.QRCode($data)
    $image = $qr.GetGraphic(4, [System.Drawing.Color]::Black, [System.Drawing.Color]::White, $true)
    $x = [int](($canvas.Width - $image.Width) / 2)
    $y = [int](($canvas.Height - $image.Height) / 2)
    $graphics.DrawImage($image, $x, $y, $image.Width, $image.Height)
    $image.Dispose()
    Write-Log ('QR generated (' + $(if ($detectSource) { $detectSource } else { 'ini' }) + '): ' + $payload)
} catch {
    $font = New-Object System.Drawing.Font('Microsoft YaHei UI', 12, [System.Drawing.GraphicsUnit]::Pixel)
    $brush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(153,153,153))
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $graphics.DrawString("No Bluetooth MAC`nPlease check nfcqr.ini", $font, $brush, (New-Object System.Drawing.RectangleF(8,8,174,174)), $format)
    Write-Log ('QR fallback: ' + $_.Exception.Message)
}
$graphics.Dispose()
$tmp = $Out + '.tmp'
$canvas.Save($tmp, [System.Drawing.Imaging.ImageFormat]::Png)
$canvas.Dispose()
Move-Item -LiteralPath $tmp -Destination $Out -Force
# Also mirror to ProgramData fallback path in case Windows username contains quotes/special chars
try {
    $pdDir = Join-Path $env:ProgramData 'HwPcMod\nfcqr'
    New-Item -ItemType Directory -Force -Path $pdDir | Out-Null
    Copy-Item -LiteralPath $Out -Destination (Join-Path $pdDir 'nfc-onehop.png') -Force -ErrorAction SilentlyContinue
} catch { }

$modeOut = if ($macMode -eq 'fixed') { 'fixed' } else { 'auto' }
$lines = @(
    '# HwPcMod WeLook / NFC one-hop settings (auto-generated; edit sn/mac if needed)'
    '# mac_mode=auto reads Bluetooth radio MAC via Windows BluetoothAPIs/PAN; fixed uses the mac below.'
    "sn=$sn"
    "mac_mode=$modeOut"
    "mac=$mac"
    "model=$model"
)
Set-Content -LiteralPath $Ini -Value $lines -Encoding UTF8
exit $(if ($valid) { 0 } else { 1 })

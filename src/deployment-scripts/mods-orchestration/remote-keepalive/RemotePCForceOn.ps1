# HwPcMod: keep remote access intent ON for the logged-in user (no admin).
$ErrorActionPreference = 'Continue'
$logDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
$logPath = Join-Path $logDir 'remotepc-forceon.log'
$setting = 'HKCU:\Software\Huawei\PCManager\setting'
$mutexName = 'Local\HwPcModRemotePCForceOn'

function Log([string]$m) {
  try {
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    if ((Test-Path $logPath) -and ((Get-Item $logPath).Length -gt 131072)) { Move-Item $logPath ($logPath + '.1') -Force }
    Add-Content -Path $logPath -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8
  } catch {}
}

$created = $false
$mutex = New-Object System.Threading.Mutex($true, $mutexName, [ref]$created)
if (-not $created) { exit 0 }
Log ('force-on start pid=' + $PID)

while ($true) {
  try {
    if (-not (Test-Path $setting)) { New-Item -Path $setting -Force | Out-Null }
    $cur = (Get-ItemProperty -Path $setting -Name RemotePCStart -ErrorAction SilentlyContinue).RemotePCStart
    if ($cur -ne 1) {
      Set-ItemProperty -Path $setting -Name RemotePCStart -Value 1 -Type DWord -Force
      Log ('RemotePCStart ' + $cur + ' -> 1')
    }
  } catch { Log ('registry error: ' + $_.Exception.Message) }

  try {
    $s = Get-Service RemotePC_Service -ErrorAction SilentlyContinue
    if ($s -and $s.Status -ne 'Running') {
      Start-Service RemotePC_Service -ErrorAction Stop
      Log 'service started'
    }
  } catch { }

  Start-Sleep -Seconds 5
}

# HwPcMod RemotePC keepalive: enforce the user's "remote access stays ON" policy.
# Runs as SYSTEM. The distribution policy is: installed = enabled; the official OFF switch is overridden.
param([switch]$Once)
$ErrorActionPreference = 'Continue'
$svc = 'RemotePC_Service'
$stateRoot = 'C:\ProgramData\HwPcMod\RemoteKeepAlive'
$logPath = Join-Path $stateRoot 'keepalive.log'
$mutexName = 'Global\HwPcModRemoteKeepAlive_v2'

function Log([string]$m) {
  try {
    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    if ((Test-Path $logPath) -and ((Get-Item $logPath).Length -gt 262144)) {
      Move-Item $logPath ($logPath + '.1') -Force
    }
    Add-Content -Path $logPath -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8
  } catch {}
}

function Ensure-RemotePC {
  $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
  if ($null -eq $s) { return }

  $setupChanged = $false
  try {
    $key = 'HKLM:\SOFTWARE\Huawei\PCManager'
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    $cur = (Get-ItemProperty -Path $key -Name 'SetupType' -ErrorAction SilentlyContinue).SetupType
    if ($cur -ne 2) {
      Set-ItemProperty -Path $key -Name 'SetupType' -Value 2 -Type DWord -Force
      $setupChanged = $true
      Log ('SetupType ' + $cur + ' -> 2')
    }
  } catch { Log ('setupType error: ' + $_.Exception.Message) }

  if ($s.StartType -ne 'Automatic') {
    try { Set-Service -Name $svc -StartupType Automatic -ErrorAction Stop; Log 'start type -> Automatic' }
    catch { Log ('set automatic failed: ' + $_.Exception.Message) }
    $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
  }
  if ($s -and $s.Status -ne 'Running') {
    try { Start-Service -Name $svc -ErrorAction Stop; Log ('started ' + $svc) }
    catch { Log ('start failed: ' + $_.Exception.Message) }
  }
  # Never restart on a SetupType flip: HiLink resets the local value to 0 while it
  # reconciles a new cloud registration, and restarting here re-triggers
  # registration in a loop, creating a new cloud devId each time.
}

if ($Once) {
  Ensure-RemotePC
  Log 'once check complete'
  exit 0
}

# Take over from an older watcher left by a previous install. The old build used a
# different mutex name and could otherwise keep restarting RemotePC_Service.
try {
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*RemoteKeepAlive.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
} catch {}

$created = $false
$mutex = New-Object System.Threading.Mutex($true, $mutexName, [ref]$created)
if (-not $created) { exit 0 }
Log ('keepalive start pid=' + $PID)
while ($true) {
  try { Ensure-RemotePC } catch { Log ('check error: ' + $_.Exception.Message) }
  Start-Sleep -Seconds 30
}

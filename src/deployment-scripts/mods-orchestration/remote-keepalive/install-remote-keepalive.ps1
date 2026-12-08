# Install the SYSTEM RemotePC keepalive + per-user force-on (installed = remote access ON).
$ErrorActionPreference = 'Continue'
$stateRoot = 'C:\ProgramData\HwPcMod\RemoteKeepAlive'
$localDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
$scriptDst = Join-Path $stateRoot 'RemoteKeepAlive.ps1'
$guardSrc = Join-Path $PSScriptRoot 'HwPcModUserGuard.ps1'
$guardDst = Join-Path $localDir 'HwPcModUserGuard.ps1'
$taskName = 'HwPcMod-RemoteKeepAlive'
$logPath = Join-Path $stateRoot 'install.log'

function Log([string]$m) {
  try {
    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    Add-Content -Path $logPath -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8
  } catch {}
}

try {
  New-Item -ItemType Directory -Force -Path $stateRoot, $localDir | Out-Null

  $setting = 'HKCU:\Software\Huawei\PCManager\setting'
  if (-not (Test-Path $setting)) { New-Item -Path $setting -Force | Out-Null }
  $statePath = Join-Path $stateRoot 'state.json'
  $prevState = $null
  if (Test-Path -LiteralPath $statePath) {
    try { $prevState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json } catch {}
  }
  $origStart = if ($null -ne $prevState.originalRemotePCStart) {
    $prevState.originalRemotePCStart
  } else {
    (Get-ItemProperty -Path $setting -Name RemotePCStart -ErrorAction SilentlyContinue).RemotePCStart
  }
  Set-ItemProperty -Path $setting -Name RemotePCStart -Value 1 -Type DWord -Force
  try { Set-ItemProperty -Path 'HKLM:\SOFTWARE\Huawei\PCManager' -Name 'SetupType' -Value 2 -Type DWord -Force } catch {}

  $s = Get-Service -Name 'RemotePC_Service' -ErrorAction SilentlyContinue
  if ($s) {
    try { Set-Service -Name 'RemotePC_Service' -StartupType Automatic -ErrorAction Stop } catch {}
    try { if ($s.Status -ne 'Running') { Start-Service -Name 'RemotePC_Service' -ErrorAction Stop } } catch {}
  }

  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'RemoteKeepAlive.ps1') -Destination $scriptDst -Force
  $startup = [Environment]::GetFolderPath('Startup')
  function Write-HiddenLauncher([string]$Path, [string]$Script) {
    $text = "' HwPcMod hidden startup launcher (no console window)" + "`r`n" +
      'Set sh = CreateObject("WScript.Shell")' + "`r`n" +
      ('p = sh.ExpandEnvironmentStrings("' + $Script + '")') + "`r`n" +
      'sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & p & """", 0, False' + "`r`n"
    [IO.File]::WriteAllText($Path, $text, (New-Object System.Text.ASCIIEncoding))
  }

  $legacyLaunchers = @(
    'HwPcModRemotePCForceOn.vbs', 'HwPcModRemotePCForceOn.cmd',
    'HwPcModUiWatchdog.vbs', 'HwPcModUiWatchdog.cmd',
    'HwPcModAccountPatch.vbs', 'HwPcModAccountPatch.cmd'
  )
  foreach ($name in $legacyLaunchers) {
    $p = Join-Path $startup $name
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
  }
  try {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
      Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'HwPcModUserGuard\.ps1|HwSettingsAccountPatch\.ps1|RemotePCForceOn\.ps1|HwSettingsUiWatchdog\.ps1' } |
      ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  } catch {}

  $guardLauncher = $null
  if (Test-Path -LiteralPath $guardSrc) {
    Copy-Item -LiteralPath $guardSrc -Destination $guardDst -Force
    $guardLauncher = Join-Path $startup 'HwPcModUserGuard.vbs'
    Write-HiddenLauncher $guardLauncher '%LOCALAPPDATA%\HwPcMod\HwPcModUserGuard.ps1'
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',$guardDst)
  }

  $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $scriptDst)
  $triggerLogon = New-ScheduledTaskTrigger -AtLogOn
  $triggerBoot = New-ScheduledTaskTrigger -AtStartup
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($triggerLogon, $triggerBoot) -Principal $principal -Settings $settings -Force | Out-Null
  Start-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 1
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptDst -Once | Out-Null

  $state = [ordered]@{
    installedAt = (Get-Date).ToString('o')
    task = $taskName
    script = $scriptDst
    userGuard = $guardDst
    userGuardLauncher = $guardLauncher
    originalRemotePCStart = $origStart
  }
  $state | ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding UTF8
  Log 'remote keepalive + user guard installed'
} catch {
  Log ('remote keepalive install failed: ' + $_.Exception.Message)
}
exit 0

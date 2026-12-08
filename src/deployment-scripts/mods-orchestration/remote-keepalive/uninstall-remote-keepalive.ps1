# Remove the HwPcMod RemotePC keepalive + user guard.
$ErrorActionPreference = 'Continue'
$stateRoot = 'C:\ProgramData\HwPcMod\RemoteKeepAlive'
$taskName = 'HwPcMod-RemoteKeepAlive'
try {
  Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*HwPcMod\RemoteKeepAlive\RemoteKeepAlive.ps1*' -or $_.CommandLine -like '*HwPcMod\HwPcModUserGuard.ps1*' -or $_.CommandLine -like '*HwPcMod\RemotePCForceOn.ps1*' -or $_.CommandLine -like '*HwPcMod\HwSettingsUiWatchdog.ps1*' -or $_.CommandLine -like '*HwPcMod\HwSettingsAccountPatch.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

  $startup = [Environment]::GetFolderPath('Startup')
  foreach ($n in @('HwPcModUserGuard.vbs','HwPcModRemotePCForceOn.vbs','HwPcModRemotePCForceOn.cmd','HwPcModUiWatchdog.vbs','HwPcModUiWatchdog.cmd','HwPcModAccountPatch.vbs','HwPcModAccountPatch.cmd')) {
    $p = Join-Path $startup $n
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
  }
  $statePath = Join-Path $stateRoot 'state.json'
  if (Test-Path $statePath) {
    $st = Get-Content $statePath -Raw | ConvertFrom-Json
    foreach ($p in @($st.startupCmd, $st.uiStartupCmd, $st.forceOnLauncher, $st.uiLauncher, $st.userGuardLauncher)) {
      if ($p -and (Test-Path -LiteralPath $p)) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
    }
    if ($null -ne $st.originalRemotePCStart) {
      $setting = 'HKCU:\Software\Huawei\PCManager\setting'
      if (Test-Path $setting) { Set-ItemProperty -Path $setting -Name RemotePCStart -Value ([int]$st.originalRemotePCStart) -Type DWord -Force -ErrorAction SilentlyContinue }
    }
  }
} catch {}
exit 0

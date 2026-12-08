# HwPcMod: recover a stuck HwSettings remote-access wait window (user-level, no service/switch changes).
$ErrorActionPreference = 'Continue'
$logDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
$logPath = Join-Path $logDir 'hwsettings-ui-watchdog.log'
$waitClass = 'RemotePCWaitWnd'
$stuckLimit = 4   # 4 x 15s = 60s

Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class WDog {
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lp);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
}
'@

function Log([string]$m) {
  try {
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    if ((Test-Path $logPath) -and ((Get-Item $logPath).Length -gt 131072)) { Move-Item $logPath ($logPath + '.1') -Force }
    Add-Content -Path $logPath -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8
  } catch {}
}

function Get-HwSettingsWaitWindows {
  $pids = @(Get-Process HwSettings -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
  if ($pids.Count -eq 0) { return @() }
  $found = New-Object System.Collections.Generic.List[IntPtr]
  $cb = [WDog+EnumProc]{
    param($h, $l)
    if ([WDog]::IsWindowVisible($h)) {
      $pr = 0
      [void][WDog]::GetWindowThreadProcessId($h, [ref]$pr)
      if ($pids -contains [int]$pr) {
        $sb = New-Object System.Text.StringBuilder 128
        [void][WDog]::GetClassName($h, $sb, 128)
        if ($sb.ToString() -eq $waitClass) { $found.Add($h) }
      }
    }
    return $true
  }
  [void][WDog]::EnumWindows($cb, [IntPtr]::Zero)
  return $found.ToArray()
}

Log ('watchdog start pid=' + $PID)
$stuck = 0
while ($true) {
  try {
    $wins = @(Get-HwSettingsWaitWindows)
    if ($wins.Count -gt 0) {
      $stuck++
      Log ('wait window visible (' + $stuck + '/' + $stuckLimit + ') hwnd=' + $wins[0])
    } else {
      if ($stuck -gt 0) { Log 'wait window cleared' }
      $stuck = 0
    }
    if ($stuck -ge $stuckLimit) {
      Get-Process HwSettings -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
      Log 'stuck >60s: restarted HwSettings (service/switch untouched)'
      $stuck = 0
    }
  } catch { Log ('check error: ' + $_.Exception.Message) }
  Start-Sleep -Seconds 15
}

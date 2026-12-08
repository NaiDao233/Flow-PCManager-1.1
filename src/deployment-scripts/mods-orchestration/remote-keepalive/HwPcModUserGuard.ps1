# HwPcMod user guard: one resident process for the three per-user safeguards.
#   1) keep remote access intent ON (registry + service), checked every 15s
#   2) patch HwSettings.exe account check in memory for new processes, checked every 1s
#   3) recover a stuck HwSettings remote-access wait window, checked every 15s
# Consolidates the former RemotePCForceOn / HwSettingsUiWatchdog / HwSettingsAccountPatch
# processes to reduce idle memory by roughly 140 MB.
param([switch]$Once)
$ErrorActionPreference = 'SilentlyContinue'
$logDir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$forceLog = Join-Path $logDir 'remotepc-forceon.log'
$uiLog = Join-Path $logDir 'hwsettings-ui-watchdog.log'
$patchLog = Join-Path $logDir 'hwsettings-account-patch.log'
$guardLog = Join-Path $logDir 'user-guard.log'
$setting = 'HKCU:\Software\Huawei\PCManager\setting'
$svc = 'RemotePC_Service'
$stopFlag = Join-Path $logDir 'user-guard.stop'
$waitClass = 'RemotePCWaitWnd'
$stuckLimit = 4
$stuck = 0
$patched = @{}
$hwSettingsPath = 'C:\Program Files\Huawei\PCManager\HwSettings.exe'
# Only the two HwSettings builds this mod targets may be patched. A future PCManager
# update changes the hash and the guard must stay read-only instead of hitting a
# shifted RVA.
$supportedHwSettingsHashes = @(
    '12E7A8FD36366C2A802365810656CD7AA8BF601B9720DD8E55B9F6F5189C95AD',
    '06C4DD6FC1DF4BA3E246EBBF972441971E5776E0FD7657FF890189EEECA6956C',
    'E71C4FFBB85F44279C9605606CFF062C6D56CF76A5BE5397C8C5A69BC6AEA27B'
)
$patchSupported = $null

function Write-Log([string]$path, [string]$m) {
    try {
        if ((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path).Length -gt 131072)) {
            Move-Item -LiteralPath $path -Destination ($path + '.1') -Force
        }
        Add-Content -LiteralPath $path -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') + ' ' + $m) -Encoding UTF8
    } catch { }
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class HwPcModGuardNative {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr OpenProcess(uint access, bool inherit, int processId);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool ReadProcessMemory(IntPtr process, IntPtr address, byte[] buffer, IntPtr size, out IntPtr read);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool WriteProcessMemory(IntPtr process, IntPtr address, byte[] buffer, IntPtr size, out IntPtr written);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool VirtualProtectEx(IntPtr process, IntPtr address, UIntPtr size, uint newProtect, out uint oldProtect);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr handle);
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lp);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
}
"@

function Invoke-ForceOn {
    try {
        if (-not (Test-Path $setting)) { New-Item -Path $setting -Force | Out-Null }
        $cur = (Get-ItemProperty -Path $setting -Name RemotePCStart -ErrorAction SilentlyContinue).RemotePCStart
        if ($cur -ne 1) {
            Set-ItemProperty -Path $setting -Name RemotePCStart -Value 1 -Type DWord -Force
            Write-Log $forceLog ('RemotePCStart ' + $cur + ' -> 1')
        }
    } catch { Write-Log $forceLog ('registry error: ' + $_.Exception.Message) }

    try {
        $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
        if ($s -and $s.Status -ne 'Running') {
            Start-Service -Name $svc -ErrorAction Stop
            Write-Log $forceLog 'service started'
        }
    } catch { }
}

function Test-PatchSupported {
    if ($null -ne $script:patchSupported) { return $script:patchSupported }
    $script:patchSupported = $false
    try {
        if (Test-Path -LiteralPath $hwSettingsPath) {
            $hash = (Get-FileHash -LiteralPath $hwSettingsPath -Algorithm SHA256 -ErrorAction Stop).Hash
            if ($supportedHwSettingsHashes -contains $hash) {
                $script:patchSupported = $true
            } else {
                Write-Log $patchLog ('unsupported HwSettings hash ' + $hash + '; account patch disabled until the mod is updated')
            }
        }
    } catch { Write-Log $patchLog ('hash check failed: ' + $_.Exception.Message) }
    return $script:patchSupported
}

function Invoke-AccountPatch {
    $procs = @(Get-Process -Name HwSettings -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) {
        if ($patched.Count -gt 0) { $patched.Clear() }
        return
    }
    if (-not (Test-PatchSupported)) { return }
    $live = @{}
    foreach ($proc in $procs) {
        $procId = [int]$proc.Id
        $live[$procId] = $true
        if ($patched.ContainsKey($procId)) { continue }
        $handle = [IntPtr]::Zero
        try {
            $handle = [HwPcModGuardNative]::OpenProcess(0x1F0FFF, $false, $procId)
            if ($handle -eq [IntPtr]::Zero) { Write-Log $patchLog ('open failed pid=' + $procId + ' err=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()); continue }
            $base = $proc.MainModule.BaseAddress.ToInt64()
            $address = [IntPtr]($base + 0x69DB0)
            $buffer = New-Object byte[] 3
            $read = [IntPtr]::Zero
            if (-not [HwPcModGuardNative]::ReadProcessMemory($handle, $address, $buffer, [IntPtr]3, [ref]$read)) {
                Write-Log $patchLog ('read failed pid=' + $procId + ' err=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()); continue
            }
            if ($buffer[0] -eq 0xB0 -and $buffer[1] -eq 0x01 -and $buffer[2] -eq 0xC3) {
                $patched[$procId] = $true; Write-Log $patchLog ('already patched pid=' + $procId); continue
            }
            $oldProtect = 0
            if (-not [HwPcModGuardNative]::VirtualProtectEx($handle, $address, [UIntPtr]::new(3), 0x40, [ref]$oldProtect)) {
                Write-Log $patchLog ('vprotect failed pid=' + $procId + ' err=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()); continue
            }
            $patch = [byte[]](0xB0, 0x01, 0xC3)
            $written = [IntPtr]::Zero
            if ([HwPcModGuardNative]::WriteProcessMemory($handle, $address, $patch, [IntPtr]3, [ref]$written)) {
                [void][HwPcModGuardNative]::VirtualProtectEx($handle, $address, [UIntPtr]::new(3), $oldProtect, [ref]$oldProtect)
                $patched[$procId] = $true; Write-Log $patchLog ('patched pid=' + $procId)
            } else {
                Write-Log $patchLog ('write failed pid=' + $procId + ' err=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error())
            }
        } catch {
            Write-Log $patchLog ('error pid=' + $procId + ' ' + $_.Exception.Message)
        } finally {
            if ($handle -ne [IntPtr]::Zero) { [void][HwPcModGuardNative]::CloseHandle($handle) }
        }
    }
    foreach ($key in @($patched.Keys)) {
        if (-not $live.ContainsKey([int]$key)) { $patched.Remove($key) }
    }
}

function Get-WaitWindows {
    $pids = @(Get-Process HwSettings -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
    if ($pids.Count -eq 0) { return @() }
    $found = New-Object System.Collections.Generic.List[IntPtr]
    $cb = [HwPcModGuardNative+EnumProc]{
        param($h, $l)
        if ([HwPcModGuardNative]::IsWindowVisible($h)) {
            $pr = 0
            [void][HwPcModGuardNative]::GetWindowThreadProcessId($h, [ref]$pr)
            if ($pids -contains [int]$pr) {
                $sb = New-Object System.Text.StringBuilder 128
                [void][HwPcModGuardNative]::GetClassName($h, $sb, 128)
                if ($sb.ToString() -eq $waitClass) { $found.Add($h) }
            }
        }
        return $true
    }
    [void][HwPcModGuardNative]::EnumWindows($cb, [IntPtr]::Zero)
    return $found.ToArray()
}

function Invoke-UiWatch {
    try {
        $wins = @(Get-WaitWindows)
        if ($wins.Count -gt 0) {
            $script:stuck++
            Write-Log $uiLog ('wait window visible (' + $script:stuck + '/' + $stuckLimit + ') hwnd=' + $wins[0])
        } else {
            if ($script:stuck -gt 0) { Write-Log $uiLog 'wait window cleared' }
            $script:stuck = 0
        }
        if ($script:stuck -ge $stuckLimit) {
            Get-Process HwSettings -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Write-Log $uiLog 'stuck >60s: restarted HwSettings (service/switch untouched)'
            $script:stuck = 0
        }
    } catch { Write-Log $uiLog ('check error: ' + $_.Exception.Message) }
}

if ($Once) {
    Invoke-ForceOn
    Invoke-AccountPatch
    Invoke-UiWatch
    exit 0
}

# Take over from the three legacy watchers left by earlier builds.
try {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'HwSettingsAccountPatch\.ps1|RemotePCForceOn\.ps1|HwSettingsUiWatchdog\.ps1' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
} catch {}

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\HwPcModUserGuard', [ref]$created)
if (-not $created) { exit 0 }
Write-Log $guardLog ('guard start pid=' + $PID)
$tick = 0
while ($true) {
    if (Test-Path -LiteralPath $stopFlag) { Write-Log $guardLog 'stop flag detected'; break }
    Invoke-AccountPatch
    $tick++
    if ($tick -ge 15) {
        $tick = 0
        Invoke-ForceOn
        Invoke-UiWatch
    }
    Start-Sleep -Seconds 1
}
Write-Log $guardLog 'guard exited'

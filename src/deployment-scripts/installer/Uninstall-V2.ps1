#requires -Version 5.1
<#
.SYNOPSIS
    Installer v2 卸载编排；所有文件恢复由安装 state/manifest 负责。
#>
[CmdletBinding()]
param(
    [string]$PackageDir = '',
    [string]$PcManagerDir = '',
    [switch]$RemovePcManager,
    [switch]$DryRun,
    [switch]$Restart,
    [switch]$Yes,
    [switch]$NoElevate
)
$ErrorActionPreference = 'Stop'
function Normalize-Path([string]$Path) { [IO.Path]::GetFullPath($Path).TrimEnd('\') }
function Same-Path([string]$A, [string]$B) {
    if ([string]::IsNullOrWhiteSpace($A) -or [string]::IsNullOrWhiteSpace($B)) { return $false }
    [string]::Equals((Normalize-Path $A), (Normalize-Path $B), [StringComparison]::OrdinalIgnoreCase)
}
function Test-Admin {
    try { $id = [Security.Principal.WindowsIdentity]::GetCurrent(); (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { $false }
}
function Log([string]$Message) { Write-Host $Message }
$fail = [System.Collections.Generic.List[string]]::new()
function Add-Fail([string]$Message) { $script:fail.Add($Message); Log ('ERROR: ' + $Message) }
function Get-UninstallExePath([string]$Command) {
    if ([string]::IsNullOrWhiteSpace($Command)) { return '' }
    $c = $Command.Trim()
    if ($c -match '^"([^"\r\n]+\.exe)"') { return $Matches[1] }
    # 官方 PCManager 的 UninstallString 不带引号且路径含空格，取到第一个 .exe 结尾。
    $m = [regex]::Match($c, '^(.*?\.exe)(?:\s|$)', 'IgnoreCase')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}
function Get-PcManagerEntries {
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Stop)) {
            $entry = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
            $name = [string]$entry.DisplayName
            if ($name -match '(?i)(增强包|HwPcMod)' -or $name -notmatch '(?i)(PC ?Manager|Huawei.*PC|电脑管家)') { continue }
            $entry
        }
    }
}
function Test-EntryMatchesDir($Entry) {
    $loc = [string]$Entry.InstallLocation
    if ($loc -and (Same-Path $loc $script:ResolvedPcDir)) { return $true }
    $exe = Get-UninstallExePath ([string]$Entry.UninstallString)
    if (-not $exe) { return $false }
    try { $exe = Normalize-Path $exe } catch { return $false }
    return $exe.StartsWith($script:ResolvedPcDir + '\', [StringComparison]::OrdinalIgnoreCase)
}
function Get-InstalledPcManagerInfo {
    $matches = @(Get-PcManagerEntries | Where-Object { Test-EntryMatchesDir $_ })
    $unique = @($matches | Group-Object { [string]$_.DisplayName + '|' + [string]$_.UninstallString } | ForEach-Object { $_.Group[0] })
    if ($unique.Count -gt 1) { throw '同一安装目录存在多个卸载项，拒绝猜测官方卸载器' }
    if ($unique.Count -eq 1) { return $unique[0] }
    return $null
}
function Get-OfficialUninstallCommand($Info) {
    if (-not $Info -or -not (Test-EntryMatchesDir $Info) -or
        -not (Test-Path -LiteralPath (Join-Path $script:ResolvedPcDir 'PCManager.exe') -PathType Leaf)) { throw 'PCManager 安装位置/exe 验证失败' }
    if ([string]$Info.DisplayName -match '(?i)(HwPcMod|增强包)') { throw '拒绝增强包自身卸载项' }
    $command = ([string]$Info.UninstallString).Trim()
    # 只接受标准 MSI 产品 GUID，不转发注册表中的其他命令或参数。
    if ($command -match '(?i)^(?:"(?:[A-Z]:\\[^"\r\n]*\\)?msiexec\.exe"|(?:[A-Z]:\\[^"\r\n]*\\)?msiexec(?:\.exe)?)\s+/[IX]\s*(\{[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\})(?:\s+/(?:qn|quiet|norestart))*\s*$') {
        return [pscustomobject]@{ FilePath = (Join-Path $env:SystemRoot 'System32\msiexec.exe'); Arguments = ('/x ' + $Matches[1] + ' /qn /norestart') }
    }
    # EXE 直接启动，绝不经过 cmd/Invoke-Expression；引号可省（官方实际写法无引号）。
    if ($command -match '^"([^"\r\n]+\.exe)"(?:\s+([^\r\n]*))?$') {
        $exe = Normalize-Path $Matches[1]
        $arguments = [string]$Matches[2]
    } elseif ($command -match '^(.*?\.exe)(?:\s+([^\r\n]*))?$') {
        $exe = Normalize-Path $Matches[1]
        $arguments = [string]$Matches[2]
    } else { throw '不支持或不安全的官方卸载命令' }
    $prefix = $script:ResolvedPcDir + '\'
    if (-not $exe.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($exe) -notmatch '(?i)^(?:uninst(?:all)?|unins\d*|UninstallGuide|Uninstall|PCManagerUninstall)\.exe$' -or
        -not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw '只允许运行安装目录内的官方卸载 EXE' }
    if ($arguments -and $arguments -notmatch '^(?:\s*[/-][A-Za-z0-9-]+)*\s*$') { throw '卸载命令参数不受支持' }
    # 不跟随目录联接/符号链接逃出已校验安装目录。
    $cursor = $exe
    while ($cursor) {
        if ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '卸载器路径含重解析点' }
        $cursor = Split-Path -Parent $cursor
    }
    # UninstallGuide 是官方交互式向导（无文档化静默开关），按注册项原样启动；其余卸载器补 /S。
    if ([IO.Path]::GetFileName($exe) -notmatch '(?i)^UninstallGuide\.exe$' -and
        $arguments -notmatch '(?i)(?:^|\s)/S(?:\s|$)') { $arguments = ($arguments + ' /S').Trim() }
    [pscustomobject]@{ FilePath = $exe; Arguments = $arguments }
}
function Invoke-RollbackScript([string]$Path, [string[]]$Arguments, [string]$Label) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Add-Fail ($Label + ' 脚本缺失: ' + $Path); return $null }
    $oldEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = $null
        & (Join-Path $PSHOME 'powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $Path @Arguments 2>&1 | ForEach-Object { Log ('[' + $Label + '] ' + [string]$_) }
        $rc = $LASTEXITCODE
        if ($null -eq $rc -or $rc -ne 0) { Add-Fail ($Label + ' 回滚失败 exit=' + $rc) }
        return $rc
    } catch { Add-Fail ($Label + ': ' + $_.Exception.Message); return $null }
    finally { $ErrorActionPreference = $oldEap }
}
if (-not $PackageDir) { $PackageDir = $PSScriptRoot }
$PackageDir = Normalize-Path $PackageDir
$dirFile = Join-Path $PackageDir 'pcmanager-dir.txt'
if (-not $PcManagerDir -and (Test-Path -LiteralPath $dirFile)) { $PcManagerDir = (Get-Content -LiteralPath $dirFile -Raw -Encoding UTF8).Trim() }
$script:ResolvedPcDir = ''
$result = [ordered]@{ Kind = 'installer-v2-uninstall'; Timestamp = (Get-Date).ToString('o'); DryRun = [bool]$DryRun; PcManagerDir = ''; RemovePcManager = $false; EngineExitCode = $null; SoundExitCode = $null; ModsExitCode = $null; PcManagerUninstallExit = $null; PcManagerRemoved = $false; Success = $false; Failures = @() }
$stoppedServices = [System.Collections.Generic.List[string]]::new()
$pcWasRunning = $false
try {
    if ($PcManagerDir) {
        # 显式目录不可静默回退到另一安装。
        $script:ResolvedPcDir = Normalize-Path $PcManagerDir
    } else {
        $dirs = @(Get-PcManagerEntries | ForEach-Object {
            $loc = [string]$_.InstallLocation
            if ([string]::IsNullOrWhiteSpace($loc)) {
                $exe = Get-UninstallExePath ([string]$_.UninstallString)
                if ($exe) { $loc = Split-Path -Parent $exe }
            }
            if (-not [string]::IsNullOrWhiteSpace($loc)) { Normalize-Path $loc }
        } | Select-Object -Unique)
        if ($dirs.Count -gt 1) { throw '存在多个 PCManager 安装，请指定目录' }
        if ($dirs.Count -eq 1) { $script:ResolvedPcDir = $dirs[0] }
        elseif ($env:ProgramFiles) { $script:ResolvedPcDir = Normalize-Path (Join-Path $env:ProgramFiles 'Huawei\PCManager') }
    }
    if (-not $script:ResolvedPcDir -or -not (Test-Path -LiteralPath (Join-Path $script:ResolvedPcDir 'PCManager.exe') -PathType Leaf)) { throw '未找到指定安装目录中的 PCManager.exe' }
    $choicePath = Join-Path $PackageDir 'uninstall-choice.txt'
    if (-not $RemovePcManager -and (Test-Path -LiteralPath $choicePath)) { $RemovePcManager = ((Get-Content -LiteralPath $choicePath -Raw -Encoding UTF8).Trim() -eq 'remove') }
    $result.PcManagerDir = $script:ResolvedPcDir
    $result.RemovePcManager = [bool]$RemovePcManager
    $official = $null
    if ($RemovePcManager) { $official = Get-OfficialUninstallCommand (Get-InstalledPcManagerInfo) }
    if ($DryRun) {
        Log '[DryRun] 计划：engine state 回滚 → sound state 回滚 → mods state 逆序回滚；无 state 不清理 DLL/config/engine。'
        Log ('[DryRun] 卸载 PCManager 本体: ' + [bool]$RemovePcManager)
        $result.Success = $true
    } else {
        if (-not (Test-Admin)) {
            if ($NoElevate) { throw '需要管理员权限（-NoElevate 已指定）' }
            $elevateArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-PackageDir', ('"' + $PackageDir + '"'), '-PcManagerDir', ('"' + $script:ResolvedPcDir + '"'))
            if ($RemovePcManager) { $elevateArgs += '-RemovePcManager' }
            if ($Restart) { $elevateArgs += '-Restart' }
            if ($Yes) { $elevateArgs += '-Yes' }
            $process = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList ($elevateArgs -join ' ') -Verb RunAs -Wait -PassThru
            exit $process.ExitCode
        }
        $backupRoot = if (Test-Path -LiteralPath 'D:\') { 'D:\PCManagerBackup\mod-installer' } else { 'C:\ProgramData\HwPcMod\backup\mod-installer' }
        # 服务只限实际安装目录中的可执行文件；不触碰共享服务和其他安装。
        try {
            $prefix = $script:ResolvedPcDir + '\'
            foreach ($svc in @(Get-CimInstance Win32_Service -ErrorAction Stop)) {
                $binary = ''
                if ([string]$svc.PathName -match '^"([^"]+)"') { $binary = $Matches[1] }
                elseif ([string]$svc.PathName -match '^(\S+\.exe)(?:\s|$)') { $binary = $Matches[1] }
                if ($binary -and (Normalize-Path $binary).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and $svc.State -eq 'Running') {
                    $stoppedServices.Add([string]$svc.Name)
                    Stop-Service -Name $svc.Name -Force -NoWait -ErrorAction Stop
                }
            }
            foreach ($process in @(Get-Process -ErrorAction Stop)) {
                $path = $null
                try { $path = $process.Path } catch { continue }
                if ($path -and (Normalize-Path $path).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
                    if ($process.ProcessName -eq 'PCManager') { $pcWasRunning = $true }
                    Stop-Process -Id $process.Id -Force -ErrorAction Stop
                }
            }
            # Rollback-NativeEngine 自身要求 ownership/recovery state；绝不自行删除已有 engine。
            $result.EngineExitCode = Invoke-RollbackScript (Join-Path $PackageDir 'engine-runtime\Rollback-NativeEngine.ps1') @() 'engine'
            $sound = Join-Path $PackageDir 'sound\Uninstall-Sound.ps1'
            if (Test-Path -LiteralPath $sound -PathType Leaf) {
                try {
                    $soundPointer = Join-Path $backupRoot 'sound-last-state.txt'
                    if (Test-Path -LiteralPath $soundPointer) {
                        $soundStateDir = (Get-Content -LiteralPath $soundPointer -Raw -Encoding UTF8).Trim()
                        $soundState = Get-Content -LiteralPath (Join-Path $soundStateDir 'sound-state.json') -Raw -Encoding UTF8 | ConvertFrom-Json
                        if (-not (Same-Path ([string]$soundState.PcManagerDir) $script:ResolvedPcDir)) { throw 'sound state 安装目录不匹配' }
                        $result.SoundExitCode = Invoke-RollbackScript $sound @('-PackageDir', $PackageDir, '-PcManagerDir', $script:ResolvedPcDir, '-BackupRoot', $backupRoot, '-Yes') 'sound'
                    } elseif (Test-Path -LiteralPath (Join-Path $script:ResolvedPcDir 'HwPcModSound')) {
                        Add-Fail 'sound 安装记录缺失；拒绝无 state 清理'
                    } else { Log 'sound 无安装 state/部署，not-applicable；不扫描其他记录。' }
                } catch { Add-Fail ('sound: ' + $_.Exception.Message) }
            } elseif ((Test-Path -LiteralPath (Join-Path $backupRoot 'sound-last-state.txt')) -or
                (Test-Path -LiteralPath (Join-Path $script:ResolvedPcDir 'HwPcModSound'))) {
                Add-Fail 'sound 已有安装记录或部署，但卸载脚本缺失'
            }
            $result.ModsExitCode = Invoke-RollbackScript (Join-Path $PackageDir 'mods\Uninstall.ps1') @('-PackageDir', (Join-Path $PackageDir 'mods'), '-PcmDir', $script:ResolvedPcDir, '-BackupRoot', $backupRoot, '-Yes') 'mods'
        } catch { Add-Fail ('回滚编排失败: ' + $_.Exception.Message) }
        finally {
            foreach ($service in $stoppedServices) {
                try { Start-Service -Name $service -ErrorAction Stop } catch { Add-Fail ('恢复服务失败: ' + $service + ': ' + $_.Exception.Message) }
            }
        }
        # reference-official 也只读取同一安装的 state；不搜索其他安装记录。
        if ($fail.Count -eq 0 -and -not $RemovePcManager) {
            try {
                $pointer = Join-Path $backupRoot 'installer-v2-last-state.txt'
                if (Test-Path -LiteralPath $pointer) {
                    $stateDir = (Get-Content -LiteralPath $pointer -Raw -Encoding UTF8).Trim()
                    $state = Get-Content -LiteralPath (Join-Path $stateDir 'installer-v2-state.json') -Raw -Encoding UTF8 | ConvertFrom-Json
                    if (-not (Same-Path ([string]$state.PcManagerDir) $script:ResolvedPcDir)) { throw 'reference state 安装目录不匹配' }
                    $reference = Join-Path $stateDir 'reference-backup'
                    if (Test-Path -LiteralPath $reference) {
                        foreach ($file in @(Get-ChildItem -LiteralPath $reference -Recurse -File -ErrorAction Stop)) {
                            try {
                                $relative = $file.FullName.Substring($reference.Length).TrimStart('\')
                                $destination = Join-Path $script:ResolvedPcDir $relative
                                $null = New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force
                                Copy-Item -LiteralPath $file.FullName -Destination $destination -Force -ErrorAction Stop
                            } catch { Add-Fail ('reference 恢复失败: ' + $_.Exception.Message) }
                        }
                    }
                }
            } catch { Add-Fail ('reference 回滚失败: ' + $_.Exception.Message) }
        }
        if ($RemovePcManager -and $fail.Count -eq 0) {
            # 回滚后重新验证注册表和实际文件，避免使用过期/误选卸载项。
            $official = Get-OfficialUninstallCommand (Get-InstalledPcManagerInfo)
            $process = Start-Process -FilePath $official.FilePath -ArgumentList $official.Arguments -Wait -PassThru -ErrorAction Stop
            $result.PcManagerUninstallExit = $process.ExitCode
            if ($process.ExitCode -notin @(0, 1641, 3010)) { Add-Fail ('官方卸载器失败 exit=' + $process.ExitCode) }
            $result.PcManagerRemoved = ($null -eq (Get-InstalledPcManagerInfo))
            if (-not $result.PcManagerRemoved) { Add-Fail '官方卸载后安装项仍存在；可能需要交互或重启' }
        } elseif ($RemovePcManager) { Log '回滚失败：保留 PCManager 本体，不运行官方卸载器。' }
        if ($fail.Count -eq 0) {
            foreach ($root in @($env:ProgramData, $env:APPDATA)) {
                if (-not $root) { continue }
                foreach ($name in @('修复智慧快录初始化.lnk', '修复电脑管家兼容性提示.lnk')) {
                    $shortcut = Join-Path $root ('Microsoft\Windows\Start Menu\Programs\HwPcMod\' + $name)
                    if (Test-Path -LiteralPath $shortcut) { Remove-Item -LiteralPath $shortcut -Force -ErrorAction Stop }
                }
            }
        }
        # 清理 HwPcMod 运行时残留：任务/守护进程/桌面快捷方式/ProgramData/开始菜单
        if (-not $DryRun) {
            try {
                $runtimeCleanup = Join-Path (Join-Path (Join-Path $PackageDir 'extras') 'cleanup') 'Uninstall-RuntimeCleanup.ps1'
                if (Test-Path -LiteralPath $runtimeCleanup) {
                    & (Join-Path $PSHOME 'powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $runtimeCleanup 2>&1 | ForEach-Object { Log ('[runtime-cleanup] ' + [string]$_) }
                } else { Log 'runtime-cleanup script missing' }
            } catch { Add-Fail ('运行时残留清理失败: ' + $_.Exception.Message) }
        }
        if ($pcWasRunning -and -not $result.PcManagerRemoved) { Start-Process -FilePath (Join-Path $script:ResolvedPcDir 'PCManager.exe') -ErrorAction Stop }
        $result.Success = ($fail.Count -eq 0)
    }
} catch { Add-Fail $_.Exception.Message; $result.Success = $false }
finally {
    $result.Failures = @($fail)
    if ($fail.Count -gt 0) { $result.Success = $false }
    if (-not $DryRun -and (Test-Admin)) {
        # 不在卸载器里再弹第二个结果框；只写报告，避免“连着弹”。
        try {
            $runtimeCleanup = Join-Path (Join-Path (Join-Path $PackageDir 'extras') 'cleanup') 'Uninstall-RuntimeCleanup.ps1'
            if (Test-Path -LiteralPath $runtimeCleanup) {
                & (Join-Path $PSHOME 'powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $runtimeCleanup 2>&1 | ForEach-Object { Log ('[runtime-cleanup-finally] ' + [string]$_) }
            }
        } catch { Log ('[runtime-cleanup-finally] ' + $_.Exception.Message) }
        try {
            $reportRoot = if (Test-Path -LiteralPath 'D:\') { 'D:\PCManagerBackup\mod-installer' } else { 'C:\ProgramData\HwPcMod\backup\mod-installer' }
            $null = New-Item -ItemType Directory -Path $reportRoot -Force
            $reportPath = Join-Path $reportRoot ('uninstall-v2-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.json')
            [IO.File]::WriteAllText($reportPath, ($result | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
            Log ('卸载报告: ' + $reportPath)
        } catch { Add-Fail ('报告写入失败: ' + $_.Exception.Message); $result.Success = $false }
    }
    Log ('Installer v2 卸载结果: ' + $(if ($result.Success) { 'SUCCESS' } else { 'FAIL/PARTIAL' }))
}
exit $(if ($result.Success) { 0 } else { 4 })

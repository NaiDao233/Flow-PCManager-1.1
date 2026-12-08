#requires -Version 5.1
<#
.SYNOPSIS
    Installer v3.1 运行时编排：安装/更新官方华为电脑管家（静默）→ 应用 mod 组件（含 update-lock 更新/修复锁死）→ 报告。
.DESCRIPTION
    单 setup.exe 的安装逻辑核心。官方安装包内嵌于 payload\pcmanager\。
    不修改 BIOS/固件；所有 mod 组件来自 payload（逐文件 hash 与构建源一致）。

    v3.1（相对 v3.0.0 r2）：
      - 新增 update-lock 组件（L1 配置/注册表改写 + L2 7 个更新/修复入口改名 + hosts 封锁；v3.1.8 起默认保留官方 CheckFileIntergrity.xml，不中和），
        安装后由 Assert-UpdateLock 断言；卸载时 mods 逆序 undo 自动 restore（可逆）；
      - 新增 mods\post-install-expectations.json 通用组件断言扩展点（v3.1.1 的 identity-v3/gapfix/recording 只需构建期追加条目）；
      - 新增分阶段耗时 PhaseTimings（install-v2-result.json / 安装报告可见）；
      - 安装速度优化：去掉 mods 前重复的服务/模块清理、PCOptimization 稳定检测改 1.5s 轮询、HwMdcUI/HwSoundDSP
        重启改事件轮询（替代固定 sleep）。

    v3.1.1 扩展点（组件位，构建期填充）：identity-v3 / gapfix / welook-hdr60 / welook-gear-fix。

    FINAL-49（审计 task-4 修复）：
      - 干净安装确定性：官方安装成功判定改为“注册表 + PCManager.exe 文件版本 + 关键文件”；
        PCOptimization 组件三层兜底（等待稳定 → 重跑官方安装器 → payload 内置官方组件安装器
        extras\pcoptimization\PCOptimization_Setup.exe 静默修复）；仍不完整则硬失败，不再带病应用 mods。
      - 自定义目录：/D= 参数保持“不加引号且位于最后”；新增目录合法性/空间校验；安装后校验
        自定义目录是否被官方安装器接受，未生效时明确失败并提示改回默认目录。
      - 退出码感知：由 Run-Install-V2.ps1 包装器写 install-v2-exit.txt，setup [Code] 据此判定成败
        （本脚本仍以 0=成功 / 4=失败 退出，并写 install-v2-result.json 全量报告）。
      - HUAWEI SOUND 前置：检测 VB-CABLE 与 .NET 8 运行时，缺失时跳过并写入明确原因。

.PARAMETER Preset
    same-as-current（默认，当前安全默认组件）或 safe-default（同默认组件，保留 CLI 兼容）。
.PARAMETER KillUpdateLevel
    None（默认，软关闭更新）或 Force（历史兼容，已不建议）。
.PARAMETER InstallMode
    full = 完整安装（默认，含 HUAWEI SOUND 音频增强）；lite = 精简安装（等价 -NoSound）。
.PARAMETER NoUpdateLock
    跳过 update-lock 组件（更新/修复锁死）。默认启用；仅调试用，正式安装不要跳过。
.PARAMETER No4K
    已弃用（4K 录制工具包自 FINAL-49 起不随包发布）；仅为旧调用方兼容保留，等价 -InstallMode lite 的提示。
.PARAMETER AllowIncompletePcOptimization
    调试/高级用：PCOptimization 兜底全部失败后仍允许继续（默认 False = 硬失败，防装出缺少电脑优化组件的半套系统）。
#>
[CmdletBinding()]
param(
    [string]$PackageDir = '',
    [ValidateSet('same-as-current', 'safe-default')][string]$Preset = 'same-as-current',
    [ValidateSet('None', 'Force')][string]$KillUpdateLevel = 'None',
    [string]$PcManagerDir = '',
    [ValidateSet('full', 'lite')][string]$InstallMode = 'full',
    [switch]$No4K,
    [switch]$ExcludeNoBios,
    [switch]$NoPopUpBlocking,
    [switch]$NoSound,
    [switch]$NoUpdateLock,
    [switch]$DryRun,
    [switch]$Restart,
    [switch]$Yes,
    [switch]$NoElevate,
    [switch]$AllowIncompletePcOptimization,
    [string]$BackupRoot = '',
    [string]$ExitFile = ''
)

$ErrorActionPreference = 'Stop'
function Get-DeviceAssetAttributes([string]$Path) {
    try { [IO.File]::GetAttributes($Path) }
    catch [IO.FileNotFoundException] {return $null}
    catch [IO.DirectoryNotFoundException] {return $null}
}

function Assert-DeviceAssetDirectory([string]$Path,[bool]$DriveRoot) {
    $attributes=Get-DeviceAssetAttributes $Path
    if ($null -eq $attributes) {return}
    if (!($attributes -band [IO.FileAttributes]::Directory) -or ($attributes -band [IO.FileAttributes]::ReparsePoint)) {throw 'Unexpected destination type'}
    $trusted=@('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $acl=[IO.Directory]::GetAccessControl($Path)
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted) {throw 'Unexpected directory owner'}
    $raw=[Security.AccessControl.RawSecurityDescriptor]::new($acl.GetSecurityDescriptorBinaryForm(),0)
    if ($null -eq $raw.DiscretionaryAcl) {throw 'Missing discretionary ACL'}
    # At the volume root, an existing Program Files directory has its own ACL.
    # An allowance to create an unrelated top-level directory cannot replace it.
    $mask=if ($DriveRoot) {0x500C0040} else {0x500D0156}
    foreach ($ace in $raw.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.QualifiedAce]) {throw 'Unexpected access rule'}
        if ($ace.AceQualifier -ne [Security.AccessControl.AceQualifier]::AccessAllowed) {continue}
        if ($ace.SecurityIdentifier.Value -in $trusted) {continue}
        $inheritOnly=([int]$ace.AceFlags -band 8) -ne 0
        if ($inheritOnly -and ($DriveRoot -or $ace.SecurityIdentifier.Value -eq 'S-1-3-0')) {continue}
        if ($ace.AccessMask -band $mask) {throw 'Untrusted principal may modify this directory or an inherited target'}
    }
}

function Test-DeviceAssetDirectories([string]$Parent) {
    $chain=[Collections.Generic.Stack[string]]::new()
    for($p=$Parent;$p;$p=[IO.Path]::GetDirectoryName($p)) {$chain.Push($p)}
    while($chain.Count) {
        $p=$chain.Pop()
        Assert-DeviceAssetDirectory $p ($p -eq [IO.Path]::GetPathRoot($p))
    }
}

function Get-FirstRunDownloadRoot {
    Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Huawei\PCManager'
}

function Test-FirstRunDownloadStarted {
    $processes=[Diagnostics.Process]::GetProcessesByName('PCManager')
    try { if ($processes.Count) {return $true} }
    finally {foreach ($process in $processes) {$process.Dispose()}}
    $trace=Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Comms\PCManager\log\usr\HiCenter.log'
    return ($null -ne (Get-DeviceAssetAttributes $trace))
}

function Get-FirstRunDownloadEligibility {
    try {
        if (![Environment]::Is64BitProcess) {return $false}
        $root=Get-FirstRunDownloadRoot
        Test-DeviceAssetDirectories ([IO.Path]::GetDirectoryName($root))
        $data=Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Comms\PCManager'
        if (($null -ne (Get-DeviceAssetAttributes $root)) -or ($null -ne (Get-DeviceAssetAttributes $data)) -or (Test-FirstRunDownloadStarted)) {return $false}
        foreach ($view in 'Registry64','Registry32') {
            $machine=[Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine',$view)
            try {
                foreach ($path in 'SOFTWARE\BasicService\setting','SOFTWARE\PCManager\setting','SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PC Manager','SYSTEM\CurrentControlSet\Services\MBAMainService') {
                    $key=$machine.OpenSubKey($path,$false)
                    if ($null -ne $key) {$key.Dispose();return $false}
                }
            } finally {$machine.Dispose()}
        }
        return $true
    } catch {return $false}
}

function Test-FirstRunDownloadFile([string]$Path) {
    $attrs=Get-DeviceAssetAttributes $Path
    if ($null -eq $attrs -or ($attrs -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint))) {return $false}
    $trusted=@('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $acl=[IO.File]::GetAccessControl($Path)
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted) {return $false}
    $raw=[Security.AccessControl.RawSecurityDescriptor]::new($acl.GetSecurityDescriptorBinaryForm(),0)
    if ($null -eq $raw.DiscretionaryAcl) {return $false}
    foreach ($ace in $raw.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.QualifiedAce]) {return $false}
        if ($ace.AceQualifier -eq [Security.AccessControl.AceQualifier]::AccessAllowed -and $ace.SecurityIdentifier.Value -notin $trusted -and ($ace.AccessMask -band 0x500D0116)) {return $false}
    }
    return $true
}

function Get-FirstRunDownloadHash([byte[]]$Bytes) {
    $algorithm=[Security.Cryptography.SHA256]::Create()
    try {return [BitConverter]::ToString($algorithm.ComputeHash($Bytes)).Replace('-','')}
    finally {$algorithm.Dispose()}
}

function Set-FirstRunDownloadLayout([bool]$Eligible) {
    if (!$Eligible) {return 'ExistingPreserved'}
    $temp=$null
    try {
        if (![Environment]::Is64BitProcess) {return 'ProtectedPathUnavailable'}
        if (Test-FirstRunDownloadStarted) {return 'RunningPreserved'}
        $root=Get-FirstRunDownloadRoot
        $dir=Join-Path $root 'res\layout'
        $main=Join-Path $root 'PCManager.exe'
        $common=Join-Path $dir 'ClauseMainPage_Common.xml'
        $path=Join-Path $dir 'ClauseMainPage.xml'
        Test-DeviceAssetDirectories $dir
        foreach ($file in $main,$path,$common) {
            if (!(Test-FirstRunDownloadFile $file)) {return 'ProtectedPathUnavailable'}
        }
        if ((Get-FileHash -LiteralPath $main -Algorithm SHA256 -ErrorAction Stop).Hash -cne 'EA66F722BD74C4784C463D06BE7769889C87A5761C166155FA212AF2DC51DC89' -or
            (Get-FileHash -LiteralPath $common -Algorithm SHA256 -ErrorAction Stop).Hash -cne 'DFB1DE54BE2B4B781450D870169AA7817CCC0B3FA4148E438EAFCA40436F13A1') {return 'UnknownLayoutPreserved'}
        $old='BA062E6709C6856D8FB3C92837BA7194CFABB1577857C1E458F48AB83EC7D2E1'
        $new='FAAF195F33DD465A82F6933F42A25D68C797C6B836966295CAB0EC8CC6459528'
        $length=[IO.FileInfo]::new($path).Length
        if ($length -notin 13327,13328) {return 'UnknownLayoutPreserved'}
        $bytes=[IO.File]::ReadAllBytes($path)
        $digest=Get-FirstRunDownloadHash $bytes
        if ($digest -ceq $new) {return 'AlreadyOff'}
        if ($digest -cne $old) {return 'UnknownLayoutPreserved'}
        $tag='name="update_switch"  autocalcwidth="true" selected="true"'
        $replacement='name="update_switch"  autocalcwidth="true" selected="false"'
        $encoding=[Text.Encoding]::GetEncoding(28591)
        $source=$encoding.GetString($bytes)
        $result=$encoding.GetBytes($source.Replace($tag,$replacement))
        if ((Get-FirstRunDownloadHash $result) -cne $new) {return 'UnknownLayoutPreserved'}
        $candidate=Join-Path $dir ('HwPcMod-layout-'+[Guid]::NewGuid().ToString('N')+'.tmp')
        $stream=[IO.File]::Open($candidate,'CreateNew','Write','None')
        $temp=$candidate
        try {$stream.Write($result,0,$result.Length);$stream.Flush($true)} finally {$stream.Dispose()}
        if (Test-FirstRunDownloadStarted) {return 'RunningPreserved'}
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -cne $old) {return 'UnknownLayoutPreserved'}
        [IO.File]::Replace($temp,$path,[System.Management.Automation.Language.NullString]::Value)
        $temp=$null
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -ceq $new) {return 'Applied'}
        return 'Failed'
    } catch {return 'Failed'}
    finally {if ($temp) {try {[IO.File]::Delete($temp)} catch {}}}
}

function Initialize-FirstRunDownloadPreferences {
    $registry=$null
    $settings=$null
    try {
        if (![Environment]::Is64BitProcess -or (Test-FirstRunDownloadStarted)) {return 'RunningPreserved'}
        $registry=[Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine','Registry64')
        $settings=$registry.CreateSubKey('SOFTWARE\BasicService\setting')
        $names=@('selfupdate','checkupdate')
        $existing=$settings.GetValueNames()
        foreach ($name in $names) {
            if ($name -in $existing -and ($settings.GetValueKind($name) -ne [Microsoft.Win32.RegistryValueKind]::DWord -or
                $settings.GetValue($name) -notin 0,1)) {return 'Unrecognized'}
        }
        foreach ($name in $names) {
            if (Test-FirstRunDownloadStarted) {return 'RunningPreserved'}
            $settings.SetValue($name,0,[Microsoft.Win32.RegistryValueKind]::DWord)
        }
        foreach ($name in $names) {
            if ($settings.GetValueKind($name) -ne [Microsoft.Win32.RegistryValueKind]::DWord -or $settings.GetValue($name) -ne 0) {return 'CheckFailed'}
        }
        return 'Ready'
    } catch {return 'CheckFailed'}
    finally {
        if ($settings) {$settings.Dispose()}
        if ($registry) {$registry.Dispose()}
    }
}
$hwPcFirstRunEligible = $false
if (-not $DryRun) {
    try {
        $firstRunChoice = @(Get-FirstRunDownloadEligibility)
        if ($firstRunChoice.Count -eq 1 -and $firstRunChoice[0] -is [bool]) {
            $hwPcFirstRunEligible = $firstRunChoice[0]
        }
    } catch {
        Write-Warning ('First-run download eligibility: ' + $_.Exception.Message)
    }
}
$scriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($PackageDir)) { $PackageDir = $scriptDir }
$PackageDir = [System.IO.Path]::GetFullPath($PackageDir).TrimEnd('\')
$script:PcManagerDirRaw = if ([string]::IsNullOrWhiteSpace($PcManagerDir)) { '' } else { $PcManagerDir.Trim().Trim('"') }
$script:PcManagerDirOverride = if ([string]::IsNullOrWhiteSpace($script:PcManagerDirRaw)) { '' } else { [System.IO.Path]::GetFullPath($script:PcManagerDirRaw).TrimEnd('\') }
$modsDir = Join-Path $PackageDir 'mods'
$pnpm = $null
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'
function Test-Admin { try { $id = [Security.Principal.WindowsIdentity]::GetCurrent(); return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { return $false } }
function Ensure-Dir { param([string]$Path) if (-not (Test-Path -LiteralPath $Path)) { $null = New-Item -ItemType Directory -Path $Path -Force }; return $Path }
function Get-Sha256 { param([string]$Path) try { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash } catch { return $null } }
$script:logLines = [System.Collections.Generic.List[string]]::new()
function Log { param([string]$m,[ValidateSet('INFO','WARN','ERROR','STEP')][string]$lv='INFO') $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $lv, $m; Write-Host $line -ForegroundColor $(switch ($lv) { 'WARN' { 'Yellow' } 'ERROR' { 'Red' } 'STEP' { 'Cyan' } default { 'Gray' } }); $script:logLines.Add($line) }

# FINAL-53：报告/日志里的整数格式化辅助——数组/空值安全（避免 [int]$array 抛“无法转换为 System.Int32”）
function Get-IntValue {
    param($Value, [int]$Default = 0)
    if ($null -eq $Value) { return $Default }
    if ($Value -is [array]) {
        if ($Value.Count -gt 0) { try { return [int]$Value[-1] } catch { return $Default } }
        return $Default
    }
    try { return [int]$Value } catch { return $Default }
}

# ===== FINAL-49：安装模式归一化（full=含 HUAWEI SOUND；lite=跳过 sound，等价 -NoSound） =====
if ($No4K -and -not $PSBoundParameters.ContainsKey('InstallMode')) { $InstallMode = 'lite' }
if ($InstallMode -eq 'lite') { $NoSound = $true }
# 1.1 Beta：默认不安装 VB-CABLE，不启用 HUAWEI SOUND 音频组件
$NoSound = $true
$script:InstallMode = $InstallMode
$script:CustomDirRequested = (-not [string]::IsNullOrWhiteSpace($PcManagerDir))
$script:PcOptAttempts = 0
$script:PcOptFallbackUsed = $false
$script:PcOptFallbackExit = $null
$script:OfficialInstallAttempts = 0
$script:OfficialInstallerExitCodes = @()
$script:LastWatcherPatched = 0
$script:VbCablePresent = $null
$script:DotNet8Present = $null
$script:UiHomeInfo = $null
$script:DesignOverrides = @{}

# ===== FINAL-49：前置环境探测（.NET 8 / VB-CABLE / 磁盘空间 / 已装电脑管家） =====
function Test-DotNet8Runtime {
    $found = @()
    foreach ($base in @((Join-Path $env:ProgramFiles 'dotnet\shared\Microsoft.NETCore.App'),
                        (Join-Path ${env:ProgramFiles(x86)} 'dotnet\shared\Microsoft.NETCore.App'))) {
        if ($base -and (Test-Path -LiteralPath $base)) {
            try { $found += @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^8\.' } | ForEach-Object { $_.Name }) } catch { }
        }
    }
    foreach ($rk in @('HKLM:\SOFTWARE\dotnet\Setup\InstalledVersions\x64\sharedfx\Microsoft.NETCore.App',
                      'HKLM:\SOFTWARE\WOW6432Node\dotnet\Setup\InstalledVersions\x86\sharedfx\Microsoft.NETCore.App')) {
        if (Test-Path -LiteralPath $rk) {
            try {
                $p = Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue
                if ($p) { $found += @($p.PSObject.Properties | Where-Object { $_.Name -match '^8\.' } | ForEach-Object { $_.Name }) }
            } catch { }
        }
    }
    $dotnetExe = Join-Path $env:ProgramFiles 'dotnet\dotnet.exe'
    if (Test-Path -LiteralPath $dotnetExe) {
        try { $found += @((& $dotnetExe --list-runtimes 2>$null | Select-String 'Microsoft\.NETCore\.App 8\.') | ForEach-Object { (([string]$_) -replace '.*Microsoft\.NETCore\.App\s+', '') -split '\s+' | Select-Object -First 1 }) } catch { }
    }
    return @($found | Where-Object { $_ } | Select-Object -Unique)
}
function Test-VbCableDevice {
    try {
        $dev = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match '(?i)VB-Audio Virtual Cable' -and $_.Status -eq 'OK' })
        if ($dev.Count -gt 0) { return $true }
    } catch { }
    try {
        foreach ($kind in @('Render', 'Capture')) {
            $root = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\' + $kind
            if (-not (Test-Path -LiteralPath $root)) { continue }
            foreach ($k in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
                $props = Join-Path $k.PSPath 'Properties'
                if (-not (Test-Path -LiteralPath $props)) { continue }
                try { $v = [string](Get-ItemProperty -LiteralPath $props -ErrorAction Stop).'{a45c254e-df1c-4efd-8020-67d146a850e0},2'; if ($v -match '(?i)CABLE (Input|Output)') { return $true } } catch { }
            }
        }
    } catch { }
    return $false
}
function Get-FreeSpaceGB {
    param([string]$Path)
    try {
        $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Path))
        $drive = (Get-Item -LiteralPath $root -ErrorAction Stop).PSDrive.Name
        $d = Get-PSDrive -Name $drive -ErrorAction Stop
        if ($null -ne $d.Free) { return [math]::Round($d.Free / 1GB, 1) }
    } catch { }
    return $null
}

# ===== FINAL-51：目录文件数（用于 precheck/postcheck 快照；仅快照时调用，不进高频等待循环） =====
function Get-PcManagerDirFileCount {
    param([string]$Dir)
    if ([string]::IsNullOrWhiteSpace($Dir) -or -not (Test-Path -LiteralPath $Dir)) { return 0 }
    try { return @(Get-ChildItem -LiteralPath $Dir -Recurse -File -ErrorAction SilentlyContinue).Count } catch { return -1 }
}

# ===== FINAL-49：自定义安装目录校验（合法性/盘符/空间；不创建目录） =====
function Test-CustomPcManagerDir {
    param([string]$Path)
    $r = [ordered]@{ Requested = [string]$Path; Normalized = ''; Ok = $true; Code = 'ok'; Message = ''; FreeGB = $null }
    if ([string]::IsNullOrWhiteSpace($Path)) { $r.Code = 'default'; return [pscustomobject]$r }
    $raw = $Path.Trim().Trim('"')
    # FINAL-49：先拒绝非绝对路径（相对路径会被 GetFullPath 解析到当前工作目录，用户会误以为装到了指定位置）
    if ($raw -notmatch '^[A-Za-z]:[\\/]') { $r.Ok = $false; $r.Code = 'not-absolute'; $r.Message = ('必须输入本地盘绝对路径，如 D:\Huawei\PCManager（收到: ' + $raw + '）'); return [pscustomobject]$r }
    try { $p = [IO.Path]::GetFullPath($raw) } catch { $r.Ok = $false; $r.Code = 'invalid-path'; $r.Message = ('自定义电脑管家目录不是有效路径: ' + $Path); return [pscustomobject]$r }
    $p = $p.TrimEnd('\')
    if ($p -match '^\\\\') { $r.Ok = $false; $r.Code = 'unc'; $r.Message = ('不支持 UNC/网络路径: ' + $p + '（请改为本地盘目录）'); return [pscustomobject]$r }
    if ($p -notmatch '^[A-Za-z]:\\') { $r.Ok = $false; $r.Code = 'not-absolute'; $r.Message = ('必须是本地盘绝对路径，如 D:\Huawei\PCManager（收到: ' + $p + '）'); return [pscustomobject]$r }
    if ($p -match '[\*\?"<>\|]') { $r.Ok = $false; $r.Code = 'invalid-chars'; $r.Message = ('路径包含非法字符: ' + $p); return [pscustomobject]$r }
    if ($p -match '(?i)\\Windows(\\|$)') { $r.Ok = $false; $r.Code = 'windows-dir'; $r.Message = ('不能安装到 Windows 系统目录: ' + $p); return [pscustomobject]$r }
    $appDir = [IO.Path]::GetFullPath($PackageDir).TrimEnd('\')
    $overlap = [string]::Equals($p, $appDir, [StringComparison]::OrdinalIgnoreCase) -or
        $p.StartsWith($appDir + '\', [StringComparison]::OrdinalIgnoreCase) -or
        $appDir.StartsWith($p + '\', [StringComparison]::OrdinalIgnoreCase)
    if ($overlap) { $r.Ok = $false; $r.Code = 'overlaps-hwpcmod'; $r.Message = ('电脑管家目录不能与 HwPcMod 安装目录相同或互相嵌套: ' + $p); return [pscustomobject]$r }
    $root = [IO.Path]::GetPathRoot($p)
    if (-not (Test-Path -LiteralPath $root)) { $r.Ok = $false; $r.Code = 'drive-missing'; $r.Message = ('目标盘符不存在: ' + $root); return [pscustomobject]$r }
    $free = Get-FreeSpaceGB $p
    $r.FreeGB = $free
    if ($null -ne $free -and $free -lt 8) { $r.Ok = $false; $r.Code = 'low-space'; $r.Message = ('目标盘剩余空间不足（{0}GB < 8GB）: {1}' -f $free, $root); return [pscustomobject]$r }
    $r.Normalized = $p
    return [pscustomobject]$r
}

# ===== FINAL-49/51：官方安装完整性判定（不再只看注册表版本号） =====
# FINAL-51（P0 hotfix）：官方 C233 PCManager.exe 的 FileVersion/ProductVersion 就是 11.0.0.0，
# 版本以注册表 DisplayVersion=14.0.7.310 为准；exe 或注册表任一匹配即通过（exe=11 + 注册表=310 属正常）。
function Test-PcManagerInstallCompleteness {
    param([string]$PreferredDir = '')
    $r = [ordered]@{
        Installed = $false; Complete = $false; Version = ''; Dir = ''; ExeVersion = ''
        RegistryFound = $false; HasExe = $false; HasCommonCfg = $false; HasHwMdcUI = $false
        HasOptCenter = $false; OptFiles = 0; Problems = @(); VersionMapping = 'none'
    }
    $info = $null
    try { $info = Get-InstalledPcManagerInfo } catch { }
    $r.RegistryFound = [bool]$info
    if ($info) { $r.Version = [string]$info.DisplayVersion }
    $dir = $null
    if ($PreferredDir -and (Test-Path -LiteralPath (Join-Path $PreferredDir 'PCManager.exe'))) { $dir = [IO.Path]::GetFullPath($PreferredDir).TrimEnd('\') }
    if (-not $dir) { try { $dir = Get-PcManagerExeDir } catch { $dir = $null } }
    $r.Dir = $(if ($dir) { $dir } else { '' })
    if ($dir) {
        $exe = Join-Path $dir 'PCManager.exe'
        if (Test-Path -LiteralPath $exe) {
            $r.HasExe = $true
            try {
                $fv = (Get-Item -LiteralPath $exe).VersionInfo
                $r.ExeVersion = [string]$fv.FileVersion
                if ([string]::IsNullOrWhiteSpace($r.ExeVersion)) { $r.ExeVersion = [string]$fv.ProductVersion }
            } catch { }
        }
        $r.HasCommonCfg = Test-Path -LiteralPath (Join-Path $dir 'config\commoncfg.xml')
        $r.HasHwMdcUI = Test-Path -LiteralPath (Join-Path $dir 'HwMdcUI.exe')
        $optDir = Join-Path $dir 'components\PCOptimization'
        $r.HasOptCenter = Test-Path -LiteralPath (Join-Path $optDir 'PcOptimizationCenter.exe')
        $r.OptFiles = @(Get-ChildItem -LiteralPath $optDir -Recurse -File -ErrorAction SilentlyContinue).Count
    }
    $exeOk = ([string]$r.ExeVersion -match '^14\.0\.7\.310')
    $regOk = ([string]$r.Version -match '^14\.0\.7\.310')
    $verOk = $exeOk -or $regOk
    if ($exeOk) { $r.VersionMapping = 'exe' }
    elseif ($regOk -and ($r.ExeVersion -match '^11\.')) { $r.VersionMapping = 'official-build-fileversion-11' }
    elseif ($regOk) { $r.VersionMapping = 'registry' }
    else { $r.VersionMapping = 'none' }
    $r.Installed = ($r.HasExe -and $verOk)
    if (-not $r.HasExe) { $r.Problems += 'PCManager.exe 缺失' }
    if ($r.HasExe -and -not $verOk) { $r.Problems += ('版本不是 14.0.7.310（exe={0}, 注册表={1}）' -f $r.ExeVersion, $r.Version) }
    if (-not $r.RegistryFound) { $r.Problems += '注册表卸载项缺失' }
    if (-not $r.HasCommonCfg) { $r.Problems += 'config\commoncfg.xml 缺失' }
    if (-not $r.HasHwMdcUI) { $r.Problems += 'HwMdcUI.exe 缺失' }
    $r.Complete = ($r.Installed -and $r.RegistryFound -and $r.HasCommonCfg -and $r.HasHwMdcUI)
    return [pscustomobject]$r
}

# ===== FINAL-19/52：官方 NSIS 脚本在 $INSTDIR\tmp 运行 MBAInstallPre.exe isSupportDevice，
# 只有返回 1 才继续；返回 2 会显示“由于兼容性问题”并退出。安装前预置返回 1 的 patched
# MBAInstallPre.exe，并用 FileShare.Read 锁住，阻止官方安装器覆盖（SetOverwrite try 会跳过）。
function Seed-PatchedMbaInstallPre {
    param([string]$PcDir)
    $src = Join-Path (Join-Path $PSScriptRoot 'compat') 'MBAInstallPre.patched.exe'
    if (-not (Test-Path -LiteralPath $src)) { Add-Warn ('缺少 compat\MBAInstallPre.patched.exe，无法预置兼容层'); return $null }
    $tmp = Join-Path $PcDir 'tmp'
    $dst = Join-Path $tmp 'MBAInstallPre.exe'
    try {
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        if (Test-Path -LiteralPath $dst) { try { (Get-Item -LiteralPath $dst).IsReadOnly = $false } catch { } }
        Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
        $item = Get-Item -LiteralPath $dst -ErrorAction Stop
        $item.IsReadOnly = $true
        $lock = [IO.File]::Open($dst, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        Log ('已预置 patched MBAInstallPre（只读+锁定）: ' + $dst)
        return [pscustomobject]@{ Path = $dst; Lock = $lock }
    } catch {
        Add-Warn ('预置 patched MBAInstallPre 失败: ' + $_.Exception.Message)
        return $null
    }
}

# ===== FINAL-49：官方安装器调用（超时 + watcher + 退出码记录；不 kill 安装期进程） =====
function Invoke-OfficialInstaller {
    param([string]$ArgumentString = '/S', [int]$Attempt = 1)
    $script:OfficialInstallAttempts = [math]::Max([int]$script:OfficialInstallAttempts, $Attempt)
    $mbaWatcher = Start-MbaInstallPreWatcher
    $mbaSeeds = @()
    $exitCode = $null
    try {
        $seedDirs = @('C:\Program Files\Huawei\PCManager')
        if ($script:PcManagerDirOverride) { $seedDirs += $script:PcManagerDirOverride }
        $seedDirs = @($seedDirs | Where-Object { $_ } | Select-Object -Unique)
        foreach ($d in $seedDirs) {
            $seed = Seed-PatchedMbaInstallPre -PcDir $d
            if ($seed) { $mbaSeeds += $seed }
        }
        Log ('[官方安装 #{0}] 启动: {1}；参数: {2}' -f $Attempt, $officialFile, $ArgumentString) 'STEP'
        $p = Start-Process -FilePath $officialFile -ArgumentList $ArgumentString -PassThru -ErrorAction Stop
        $timeoutMs = 15 * 60 * 1000
        if (-not $p.WaitForExit($timeoutMs)) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
            throw ('官方安装器超时（>15 分钟），已终止 PID=' + $p.Id)
        }
        $exitCode = [int]$p.ExitCode
        Log ('[官方安装 #{0}] 退出码: {1}' -f $Attempt, $exitCode)
        $script:OfficialInstallerExitCodes += $exitCode
    } finally {
        foreach ($s in $mbaSeeds) { try { $s.Lock.Dispose() } catch { } }
        $patched = Stop-MbaInstallPreWatcher -Watcher $mbaWatcher
        $script:LastWatcherPatched = [int]$patched
        Log ('[官方安装 #{0}] watcher patched={1}；预置兼容层={2}' -f $Attempt, [int]$patched, @($mbaSeeds).Count)
    }
    return $exitCode
}
function Wait-PcManagerInstallReady {
    param([int]$TimeoutSeconds = 300, [string]$PreferredDir = '')
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $last = $null
    while ((Get-Date) -lt $deadline) {
        $last = Test-PcManagerInstallCompleteness -PreferredDir $PreferredDir
        if ($last.Installed -and $last.RegistryFound) { return $last }
        $remain = [math]::Max(0, [int]($deadline - (Get-Date)).TotalSeconds)
        Set-InstallProgress 'official-install' 22 ('正在等待电脑管家安装完成（剩余约 {0} 秒）…' -f $remain)
        Start-Sleep -Seconds 1
    }
    if (-not $last) { $last = Test-PcManagerInstallCompleteness -PreferredDir $PreferredDir }
    return $last
}

# ===== FINAL-49：PCOptimization 兜底（官方内嵌组件安装器，静默 /S） =====
function Invoke-PcOptimizationFallback {
    $exe = Join-Path (Join-Path (Join-Path $PackageDir 'extras') 'pcoptimization') 'PCOptimization_Setup.exe'
    if (-not (Test-Path -LiteralPath $exe)) {
        Add-Warn 'PCOptimization 兜底安装器缺失（extras\pcoptimization\PCOptimization_Setup.exe），无法执行兜底修复'
        return $null
    }
    $script:PcOptFallbackUsed = $true
    Log ('PCOptimization 兜底：运行官方内嵌组件安装器 /S -> ' + $exe) 'STEP'
    try {
        $p = Start-Process -FilePath $exe -ArgumentList '/S' -PassThru -ErrorAction Stop
        if (-not $p.WaitForExit(180000)) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
            Add-Warn 'PCOptimization 兜底安装器超时（>3 分钟）'
            $script:PcOptFallbackExit = -1
            return -1
        }
        $script:PcOptFallbackExit = [int]$p.ExitCode
        Log ('PCOptimization 兜底安装器退出码: ' + $p.ExitCode)
        Start-Sleep -Seconds 3
        return [int]$p.ExitCode
    } catch {
        Add-Warn ('PCOptimization 兜底安装器失败: ' + $_.Exception.Message)
        $script:PcOptFallbackExit = -2
        return $null
    }
}

# ===== FINAL-49/50：drop-in 组件 spec 读取 + 设计断言覆盖 + 安装后逐文件校验 =====
function Get-DropInSpecs {
    param([string[]]$SelectedIds = @())
    $list = [System.Collections.Generic.List[object]]::new()
    $merged = @{}
    $componentDirs = @(Get-ChildItem -LiteralPath $modsDir -Directory -ErrorAction SilentlyContinue)
    foreach ($d in $componentDirs) {
        $specPath = Join-Path $d.FullName ($d.Name + '.spec.json')
        if (-not (Test-Path -LiteralPath $specPath)) { continue }
        $info = [ordered]@{ ComponentId = $d.Name; SpecPath = $specPath; Selected = $false; Status = 'payload-present-not-selected'; Files = @(); Problems = @(); AllOk = $true }
        try { $spec = Get-Content -LiteralPath $specPath -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch { $info.Status = 'spec-parse-failed'; $info.AllOk = $false; $info.Problems = @('spec 解析失败'); $list.Add([pscustomobject]$info); continue }
        $compId = if ($spec.componentId) { [string]$spec.componentId } else { $d.Name }
        $info.ComponentId = $compId
        $info.Files = @($spec.files)
        $info.Selected = ($SelectedIds -contains $compId)
        if ($info.Selected) {
            if ($spec.designOverrides) { foreach ($prop in $spec.designOverrides.PSObject.Properties) { $merged[[string]$prop.Name] = [string]$prop.Value } }
            $info.Status = 'selected'
        }
        $list.Add([pscustomobject]$info)
    }
    $sel = @($list | Where-Object { $_.Selected })
    $fileTotal = 0
    foreach ($s in $sel) { $fileTotal += @($s.Files).Count }
    return [pscustomobject]@{ Components = @($list); DesignOverrides = $merged; SelectedCount = $sel.Count; TotalFiles = $fileTotal }
}
function Test-DropInInstalled {
    param($DropInSpecs)
    $pcDirNow = $null
    try { $pcDirNow = Get-PcManagerExeDir } catch { }
    $results = [System.Collections.Generic.List[object]]::new()
    $verified = 0
    $problems = [System.Collections.Generic.List[string]]::new()
    foreach ($c in @($DropInSpecs.Components)) {
        if (-not $c.Selected) { continue }
        $ci = [ordered]@{ ComponentId = $c.ComponentId; FileCount = @($c.Files).Count; Verified = 0; Problems = @(); AllOk = $true }
        foreach ($f in @($c.Files)) {
            $dest = [string]$f.dest
            $destExpanded = $dest
            if ($dest -match '\{PCM\}') {
                if (-not $pcDirNow) { $ci.Problems += ('未找到 PCManager 目录，无法校验: ' + $dest); continue }
                $destExpanded = $dest -replace '\{PCM\}', $pcDirNow
            }
            $destExpanded = [Environment]::ExpandEnvironmentVariables($destExpanded)
            if (-not (Test-Path -LiteralPath $destExpanded)) { $ci.Problems += ('目标文件缺失: ' + $destExpanded); continue }
            $h = Get-Sha256 $destExpanded
            $expect = [string]$f.sha256
            # v3.3.5：designOverrides 生效（如 nav-fix 覆盖 native-baseline 的 mainpage.xml）
            try {
                if ($DropInSpecs.DesignOverrides) {
                    $leafName = [IO.Path]::GetFileName($destExpanded)
                    if ($DropInSpecs.DesignOverrides.ContainsKey($leafName) -and -not [string]::IsNullOrWhiteSpace([string]$DropInSpecs.DesignOverrides[$leafName])) {
                        $expect = [string]$DropInSpecs.DesignOverrides[$leafName]
                    }
                }
            } catch { }
            if ($h -ne $expect) { $ci.Problems += ('hash 不匹配: {0}（期望 {1}，实际 {2}）' -f $destExpanded, $expect, $h) }
            else { $ci.Verified++; $verified++ }
        }
        $ci.AllOk = (@($ci.Problems).Count -eq 0)
        if (-not $ci.AllOk) { foreach ($p in @($ci.Problems)) { $problems.Add($c.ComponentId + ': ' + $p) } }
        $results.Add([pscustomobject]$ci)
    }
    return [pscustomobject]@{ Components = @($results); VerifiedFiles = $verified; Problems = @($problems); AllOk = ($problems.Count -eq 0) }
}
function Get-DesignExpect {
    param([string]$Rel, [string]$Default)
    if ($script:DesignOverrides -and $script:DesignOverrides.ContainsKey([string]$Rel)) { return [string]$script:DesignOverrides[[string]$Rel] }
    return $Default
}


# ===== LCD_Service 占用处理（color-modes 复制 Util_WPF.dll 前必须停服务） =====
$script:LcdSvcWasRunning = $false
function Stop-LcdEnhancementForMods {
    try {
        $svc = Get-Service -Name 'LCD_Service' -ErrorAction Stop
        $script:LcdSvcWasRunning = ($svc.Status -eq 'Running')
        if ($script:LcdSvcWasRunning) {
            Stop-Service -Name 'LCD_Service' -Force -NoWait -ErrorAction Stop
            Log '已停止 LCD_Service（释放 HwLcdEnhancement\Util_WPF.dll 占用）'
            Start-Sleep -Milliseconds 800
        } else { Log 'LCD_Service 当前未运行，无需停止' }
    } catch { Add-Warn ('停止 LCD_Service 失败（继续；若 color-modes 复制仍失败请检查占用）: ' + $_.Exception.Message) }
    foreach ($n in @('MonitorManage', 'MonitorManageStart', 'igfxext', 'HwSettings')) {
        Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 500
}
function Restore-LcdEnhancementService {
    if (-not $script:LcdSvcWasRunning) { return }
    try { Start-Service -Name 'LCD_Service' -ErrorAction Stop; Log '已恢复 LCD_Service' }
    catch { Add-Warn ('恢复 LCD_Service 失败: ' + $_.Exception.Message) }
}


# ===== 安装/回滚前停止华为服务与应用（防服务/守护自动拉起 PCManager 占用 version.dll） =====
$script:AppsStoppedForMods = $false
$script:PcManagerWasRunning = $false
$script:HwSoundTaskExisted = $false
$script:HuaweiServicesStopped = [System.Collections.Generic.List[string]]::new()
function Stop-HuaweiServicesForMods {
    $known = @('HwPCCoreService','HiConnectivityService','HwDistributedMainService','PCManagerService','HwMdcService','HwSoundService','HwShareService','HwOs2EcService','MateBookService')
    $disc = @()
    try {
        $disc = @(Get-Service -ErrorAction SilentlyContinue | Where-Object {
            $_.Status -eq 'Running' -and ($_.Name -match '(?i)^(Hw|Hi[A-Z]|MateBook|PCManager)' -or $_.DisplayName -match '(?i)Huawei|华为')
        } | ForEach-Object { $_.Name })
    } catch { }
    $list = @($known + $disc | Select-Object -Unique | Where-Object { $_ })
    foreach ($svc in $list) {
        try {
            $s = Get-Service -Name $svc -ErrorAction Stop
            if ($s.Status -eq 'Running') {
                Stop-Service -Name $svc -Force -ErrorAction Stop
                $script:HuaweiServicesStopped.Add($svc)
                Log ('已停止华为服务: {0}' -f $svc)
            }
        } catch { Add-Warn ('停止服务失败（继续）: ' + $svc + ' - ' + $_.Exception.Message) }
    }
    Start-Sleep -Milliseconds 800
}
function Restore-HuaweiServicesAfterMods {
    foreach ($svc in @($script:HuaweiServicesStopped)) {
        try { Start-Service -Name $svc -ErrorAction Stop; Log ('已恢复华为服务: {0}' -f $svc) }
        catch { Add-Warn ('恢复服务失败（可由系统按需启动）: ' + $svc + ' - ' + $_.Exception.Message) }
    }
}
function Get-PendingServiceStatePath {
    param([string]$PcmDir)
    if ([string]::IsNullOrWhiteSpace($PcmDir)) { throw 'Pending service snapshot requires a PCManager directory' }
    $norm=[IO.Path]::GetFullPath($PcmDir).TrimEnd('\').ToLowerInvariant()
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $hash=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($norm)))).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
    return (Join-Path (Join-Path $BackupRoot 'pending-services') ($hash + '.json'))
}
function Get-PendingServiceSnapshots {
    param([string]$PcmDir)
    $norm=[IO.Path]::GetFullPath($PcmDir).TrimEnd('\').ToLowerInvariant()
    $paths=[System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $BackupRoot) {
        foreach ($d in @(Get-ChildItem -LiteralPath $BackupRoot -Directory -ErrorAction SilentlyContinue)) {
            if ($d.Name -eq 'pending-services') {
                foreach ($f in @(Get-ChildItem -LiteralPath $d.FullName -File -Filter '*.json' -ErrorAction SilentlyContinue)) { $paths.Add($f.FullName) }
            } else {
                $p=Join-Path $d.FullName 'modphase-state.json'
                if (Test-Path -LiteralPath $p) { $paths.Add($p) }
            }
        }
    }
    $found=[System.Collections.Generic.List[object]]::new()
    foreach ($p in @($paths | Select-Object -Unique)) {
        try { $j=Get-Content -LiteralPath $p -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json }
        catch { throw ('无法读取待恢复服务快照: ' + $p + ' - ' + $_.Exception.Message) }
        if ([string]::IsNullOrWhiteSpace([string]$j.PcmDir)) { throw ('服务快照缺少 PcmDir，无法安全恢复: ' + $p) }
        try { $sp=[IO.Path]::GetFullPath([string]$j.PcmDir).TrimEnd('\') } catch { throw ('服务快照 PcmDir 无效: ' + $p) }
        if ($sp -ieq $norm) { $found.Add([pscustomobject]@{ Path=$p; PcmDir=$sp; At=[string]$j.At }) }
    }
    return @($found)
}
function Invoke-PrepareScript {
    param([string]$StatePath,[switch]$Restore,[string]$PcmDir)
    $prep=Join-Path $modsDir 'prepare-mod-phase.ps1'
    if (-not (Test-Path -LiteralPath $prep)) { throw ('prepare-mod-phase.ps1 缺失，拒绝在无服务快照的情况下继续: ' + $prep) }
    $psExe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $a=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$prep,'-PcmDir',$PcmDir,'-StatePath',$StatePath)
    if ($Restore) { $a += '-Restore' }
    Log ('运行 prepare-mod-phase' + $(if ($Restore) { ' -Restore' } else { '（服务快照+防占用）' }) + ': ' + $StatePath) 'STEP'
    $out=& $psExe @a 2>&1
    foreach ($line in @($out)) { $t=[string]$line; if ($t.Trim()) { Log ('  [modphase] ' + $t) } }
    $rc=[int]$LASTEXITCODE
    Log ('prepare-mod-phase' + $(if ($Restore) { ' -Restore' } else { '' }) + ' 退出码=' + $rc) $(if ($rc -eq 0) { 'INFO' } else { 'WARN' })
    return $rc
}
function Restore-PendingServiceSnapshots {
    param([string]$PcmDir)
    $snaps=@(Get-PendingServiceSnapshots -PcmDir $PcmDir)
    if ($snaps.Count -eq 0) { $result['PendingServiceRestore']='none'; Log '无待恢复的服务快照'; return }
    if ($snaps.Count -gt 1) {
        $sorted=@($snaps | Sort-Object { if ($_.At) { try { [datetime]$_.At } catch { (Get-Item -LiteralPath $_.Path).LastWriteTime } } else { (Get-Item -LiteralPath $_.Path).LastWriteTime } } -Descending)
        $snap=$sorted[0]
        $ignored=@($sorted | Select-Object -Skip 1)
        $archive=Join-Path $BackupRoot ('legacy-snapshots-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        try {
            $null=New-Item -ItemType Directory -Path $archive -Force -ErrorAction Stop
            foreach ($old in $ignored) {
                $dest=Join-Path $archive ((Split-Path $old.Path -Parent | Split-Path -Leaf) + '-' + [IO.Path]::GetFileName($old.Path))
                Move-Item -LiteralPath $old.Path -Destination $dest -Force -ErrorAction Stop
            }
            $result['PendingServiceSnapshotsIgnored']=@($ignored | ForEach-Object { $_.Path })
            Log ('发现多个历史服务快照；使用最新 {0}，其余已归档到 {1}' -f $snap.Path, $archive) 'WARN'
        } catch {
            Add-Warn ('历史服务快照归档失败，继续使用最新快照: ' + $_.Exception.Message)
        }
    } else { $snap=$snaps[0] }
    Log ('发现上次未完成服务快照，先恢复: ' + $snap.Path) 'WARN'
    $rc = 0
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $rc = Invoke-PrepareScript -StatePath $snap.Path -Restore -PcmDir $PcmDir
        if ($rc -eq 0) { break }
        if ($attempt -lt 3) {
            Add-Warn ('上次未完成服务快照恢复失败（exit={0}），2 秒后重试 {1}/3' -f $rc, $attempt)
            Start-Sleep -Seconds 2
        }
    }
    if ($rc -ne 0) {
        $script:PendingServiceSnapshot=$snap.Path
        $script:ModPhasePrepared=$true
        throw ('上次未完成服务快照恢复失败 exit={0}: {1}' -f $rc,$snap.Path)
    }
    $result['PendingServiceRestore']='restored'
    Log ('已恢复上次未完成服务快照: ' + $snap.Path)
}
function Invoke-ModPhasePrep {
    param([switch]$Restore)
    $pcm=Get-PcManagerExeDir
    if (-not $pcm) { throw '未找到 PCManager 安装目录，无法管理服务快照' }
    if (-not $Restore) {
        Restore-PendingServiceSnapshots -PcmDir $pcm
        $script:PendingServiceSnapshot=Get-PendingServiceStatePath -PcmDir $pcm
        $result['PendingServiceSnapshot']=[string]$script:PendingServiceSnapshot
        $script:ModPhasePrepared=$true
        return (Invoke-PrepareScript -StatePath $script:PendingServiceSnapshot -PcmDir $pcm)
    }
    $path=$script:PendingServiceSnapshot
    if (-not $path) { $path=Get-PendingServiceStatePath -PcmDir $pcm }
    $rc=Invoke-PrepareScript -StatePath $path -Restore -PcmDir $pcm
    if ($rc -eq 0) { $script:ModPhasePrepared=$false; $script:PendingServiceSnapshot=$null; $result['PendingServiceSnapshot']='' }
    return $rc
}
function Restore-ModPhaseSnapshotWithRetry {
    param([int]$Attempts = 3)
    if (-not $script:ModPhasePrepared) { return 0 }
    $last = 0
    for ($i = 1; $i -le $Attempts; $i++) {
        $last = Invoke-ModPhasePrep -Restore
        if ($last -eq 0) { return 0 }
        if ($i -lt $Attempts) {
            Add-Warn ('mod 阶段服务恢复失败（exit={0}），{1} 秒后重试 {2}/{3}' -f $last, 2, $i, $Attempts)
            Start-Sleep -Seconds 2
        }
    }
    return $last
}
function Repair-IdentityDropIn {
    # v3.7.9：如果选择了 remote-identity（CECE / 5EKPM），必须保留它，不能被 core-identity(FE475) 覆盖。
    $pcDir = Get-PcManagerExeDir
    if (-not $pcDir) { Add-Warn 'Repair-IdentityDropIn: 未找到 PCManager 目录，跳过'; return }
    $remoteDir = Join-Path $modsDir 'remote-identity'
    $useRemote = Test-Path -LiteralPath (Join-Path $remoteDir 'version.dll')
    if ($useRemote) {
        $srcDir = $remoteDir
        $verSha = Get-Sha256 (Join-Path $remoteDir 'version.dll')
        $hookSha = Get-Sha256 (Join-Path $remoteDir 'HwPcModHook.dll')
        Log ('identity postcheck 使用远程访问身份（CECE/5EKPM）: ' + $verSha.Substring(0, 12)) 'INFO'
    } else {
        $srcDir = Join-Path $modsDir 'core-identity'
        $verSha = 'CECE17960C1CFAC39927A0886964144D40AFD7B890FEF46030BF716FAB0D6CCC'
        $hookSha = 'CECE17960C1CFAC39927A0886964144D40AFD7B890FEF46030BF716FAB0D6CCC'
    }
    $map = @(
        @{ src = 'version.dll'; dst = (Join-Path $pcDir 'version.dll'); sha = $verSha },
        @{ src = 'HwPcModHook.dll'; dst = (Join-Path $pcDir 'HwPcModHook.dll'); sha = $hookSha },
        @{ src = 'HwPcModIdentityLoader.dll'; dst = (Join-Path $pcDir 'HwPcModIdentityLoader.dll'); sha = 'D74E13E0E92B17B1AF73618146F56BCEBD2C480DCCD4A1F84C97E02B855D0CA2'; srcDir = (Join-Path $modsDir 'core-identity') }
    )
    foreach ($m in $map) {
        $cur = $null
        if (Test-Path -LiteralPath $m.dst) { $cur = Get-Sha256 $m.dst }
        if ($cur -eq $m.sha) { continue }
        $sd = if ($m.ContainsKey('srcDir')) { [string]$m.srcDir } else { $srcDir }
        $srcPath = Join-Path $sd $m.src
        if (-not (Test-Path -LiteralPath $srcPath)) { Add-Fail ('identity postcheck: payload 缺少 ' + $m.src); continue }
        try {
            Copy-Item -LiteralPath $srcPath -Destination $m.dst -Force -ErrorAction Stop
            $h = Get-Sha256 $m.dst
            if ($h -eq $m.sha) { Log ('identity postcheck 已补回: ' + (Split-Path $m.dst -Leaf) + ' ' + $h.Substring(0, 12)) 'WARN' }
            else { Add-Fail ('identity postcheck 补回后 hash 不符: ' + (Split-Path $m.dst -Leaf)) }
        } catch { Add-Fail ('identity postcheck 补回失败: ' + (Split-Path $m.dst -Leaf) + ' - ' + $_.Exception.Message) }
    }
}
function Stop-HuaweiAppsForMods {
    $names = @('PCManager','HwMdcUI','HwMdcCenter','HwSoundUI','HwSoundDsp','HwSettings','WeLook','MessageCenterUI','HwMdcTool','MateBookService','HiCenter','HwShareUI','MonitorManage','MonitorManageStart','igfxext','HwrecSettings','PCManagerTray','HiConnectivityService','HwPCCoreService','RemotePC_Service','HwDistributedMainService')
    $script:PcManagerWasRunning = [bool](Get-Process -Name 'PCManager' -ErrorAction SilentlyContinue)
    $script:AppsStoppedForMods = $true
    Stop-HuaweiServicesForMods
    try {
        $st = Get-ScheduledTask -TaskName 'HwPcMod-HwSound' -ErrorAction SilentlyContinue
        if ($st) {
            $script:HwSoundTaskExisted = $true
            schtasks /End /TN 'HwPcMod-HwSound' 2>$null | Out-Null
            Log '已停止 HwPcMod-HwSound 任务（保留任务，安装结束后无条件重建/启动）'
        }
        # 结束 guard powershell（防止它继续拉起 DSP）
        try {
            foreach ($pr in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'HwPcModSound\\guard\.ps1' })) {
                try { Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue } catch { }
            }
        } catch { }
    } catch { Add-Warn ('处理 HwPcMod-HwSound 任务失败（继续）: ' + $_.Exception.Message) }
    $emptyStreak = 0
    for ($i = 1; $i -le 3; $i++) {
        foreach ($n in $names) {
            foreach ($p in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) {
                try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { }
            }
        }
        Start-Sleep -Milliseconds 300
        $left = @($names | ForEach-Object { @(Get-Process -Name $_ -ErrorAction SilentlyContinue) } | Where-Object { $_ })
        if ($left.Count -eq 0) { $emptyStreak++; Log ('华为进程为空（连续 {0}/2，尝试 {1}/5）' -f $emptyStreak, $i) }
        else { $emptyStreak = 0; Log ('仍有 {0} 个华为进程，重试 {1}/5...' -f $left.Count, $i) }
        if ($emptyStreak -ge 1) { Log '华为进程为空，提前进入 mods'; return }
    }
    Add-Warn ('停止华为应用后仍未连续 2 次为空: ' + ((@($left | ForEach-Object { $_.ProcessName })) -join ', '))
}
function Restore-HuaweiAppsAfterMods {
    Restore-HuaweiServicesAfterMods
    if ($script:HwSoundTaskExisted) {
        $guard = Join-Path $env:ProgramFiles 'Huawei\PCManager\HwPcModSound\guard.vbs'
        if (Test-Path -LiteralPath $guard) {
            try {
                $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\wscript.exe" -Argument ('//B //Nologo "' + $guard + '"')
                $trigger = New-ScheduledTaskTrigger -AtLogOn
                $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
                $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -Hidden -ExecutionTimeLimit (New-TimeSpan -Days 0)
                Register-ScheduledTask -TaskName 'HwPcMod-HwSound' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'HUAWEI SOUND DSP watchdog (HwPcModSound)' -Force | Out-Null
                Log '已重建 HwPcMod-HwSound 计划任务'
            } catch { Add-Warn ('重建 HwPcMod-HwSound 任务失败: ' + $_.Exception.Message) }
        } else { Add-Warn 'HwPcModSound\guard.vbs 不存在，跳过重建 HwSound 任务' }
    }
}
function Start-PcManagerIfWasRunning {
    if (-not $script:PcManagerWasRunning) { return }
    $exe = Join-Path $env:ProgramFiles 'Huawei\PCManager\PCManager.exe'
    if (Test-Path -LiteralPath $exe) {
        try { Start-Process -FilePath $exe; Log '已重新启动 PCManager（安装前原本在运行）' }
        catch { Add-Warn ('重新启动 PCManager 失败: ' + $_.Exception.Message) }
    }
}


function Ensure-HwSoundTaskAndDsp {
    $soundDir = Join-Path $env:ProgramFiles 'Huawei\PCManager\HwPcModSound'
    $guard = Join-Path $soundDir 'guard.vbs'
    $dspExe = Join-Path $soundDir 'HwSoundDsp.exe'
    if (-not (Test-Path -LiteralPath $guard) -or -not (Test-Path -LiteralPath $dspExe)) {
        Add-Warn ('HwPcModSound 不存在（sound 未安装/VB-CABLE 缺失？），跳过 HwSound 任务/DSP 重建')
        $result['HwSoundTaskOk'] = $false
        $result['HwSoundDspOk'] = $false
        return $false
    }
    try {
        $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\wscript.exe" -Argument ('//B //Nologo "' + $guard + '"')
        $trigger = New-ScheduledTaskTrigger -AtLogOn
        $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -Hidden -ExecutionTimeLimit (New-TimeSpan -Days 0)
        Register-ScheduledTask -TaskName 'HwPcMod-HwSound' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'HUAWEI SOUND DSP watchdog (HwPcModSound)' -Force | Out-Null
        Log '已无条件重建 HwPcMod-HwSound 计划任务（DSP 启动后再启动 guard，防 2 个 DSP）'
    } catch { Add-Warn ('重建 HwPcMod-HwSound 任务失败: ' + $_.Exception.Message) }
    try {
        # FINAL-35：先清空所有 DSP，再只启动 1 个；guard 最后启动（它检查到 DSP 存活不会再拉起）
        Get-Process -Name HwSoundDsp -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 300
        $modeFile = Join-Path $env:LOCALAPPDATA 'HuaweiSoundV2\mode.json'
        Start-Process -FilePath $dspExe -ArgumentList @('--loopback', '--latency', '60', '--mode-file', $modeFile) -WindowStyle Hidden
        $dspDeadline = (Get-Date).AddSeconds(4)
        while ((Get-Date) -lt $dspDeadline) {
            if (@(Get-Process -Name HwSoundDsp -ErrorAction SilentlyContinue).Count -ge 1) { break }
            Start-Sleep -Milliseconds 150
        }
        Start-ScheduledTask -TaskName 'HwPcMod-HwSound' -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 700
        $dspAll = @(Get-Process -Name HwSoundDsp -ErrorAction SilentlyContinue)
        if ($dspAll.Count -gt 1) {
            $keep = $dspAll | Select-Object -First 1
            foreach ($extra in @($dspAll | Where-Object { $_.Id -ne $keep.Id })) { try { Stop-Process -Id $extra.Id -Force } catch { } }
            Add-Warn ('检测到多个 HwSoundDsp，已清理为 1 个（原={0}）' -f $dspAll.Count)
            Start-Sleep -Milliseconds 500
        }
    } catch { Add-Warn ('启动 HwSoundDsp 失败: ' + $_.Exception.Message) }
    $taskOk = [bool](Get-ScheduledTask -TaskName 'HwPcMod-HwSound' -ErrorAction SilentlyContinue)
    $dspProc = @(Get-Process -Name HwSoundDsp -ErrorAction SilentlyContinue)
    $dspCount = $dspProc.Count
    $dspOk = ($dspCount -eq 1)
    $taskExec = $null
    try { $taskExec = [string]((Get-ScheduledTask -TaskName 'HwPcMod-HwSound' -ErrorAction Stop).Actions[0].Execute) } catch { }
    $guardVbs = Join-Path $soundDir 'guard.vbs'
    $windowless = ($taskExec -match '(?i)wscript\.exe') -and (Test-Path -LiteralPath $guardVbs)
    $dspSub = 0
    try {
        $b = [IO.File]::ReadAllBytes($dspExe)
        $pe = [BitConverter]::ToInt32($b, 0x3C)
        if ($pe -gt 0 -and ($pe + 0x5C) -lt $b.Length) { $dspSub = [int][BitConverter]::ToUInt16($b, $pe + 0x5C) }
    } catch { }
    $dspSubName = if ($dspSub -eq 2) { 'GUI' } elseif ($dspSub -eq 3) { 'CUI' } else { [string]$dspSub }
    $result['HwSoundTaskOk'] = $taskOk
    $result['HwSoundDspOk'] = $dspOk
    $result['HwSoundDspCount'] = $dspCount
    $result['HwSoundWindowless'] = ([bool]$windowless)
    $result['HwSoundDspSubsystem'] = $dspSubName
    Log ('windowless_guard={0}; dsp_subsystem={1}; task_action={2}; dsp_count={3}' -f ([bool]$windowless), $dspSubName, $taskExec, $dspCount)
    if ($taskOk -and $dspOk) { Log '安装后校验 PASS：HwPcMod-HwSound 任务存在且 HwSoundDsp=1' }
    else { Add-Warn ('安装后声音组件不完整：task={0} dsp_count={1}' -f $taskOk, $dspCount) }
    return ($taskOk -and $dspOk)
}
function Assert-NoBiosTask {
    # FINAL-49（审计 P2-S8）：FINAL-19 之后“HwPcMod-BiosSpoof 任务不存在”才是正确状态；
    # 旧逻辑把“不存在”当告警（NoBiosTaskOk=false），会造成报告假告警。现改为：
    #   不存在 = OK；若发现旧任务则主动删除（幂等清理）并记录。
    if ($ExcludeNoBios) { Log '按 -ExcludeNoBios 跳过 no-bios 任务检查'; return }
    try {
        $t = Get-ScheduledTask -TaskName 'HwPcMod-BiosSpoof' -ErrorAction SilentlyContinue
        if (-not $t) {
            $result['NoBiosTaskOk'] = $true
            $result['HwPcModBiosSpoofTask'] = $false
            Log 'no-bios 任务检查 PASS：HwPcMod-BiosSpoof 不存在（FINAL-19 起为正确状态；不写 BIOS 注册表）'
            return
        }
        try { Unregister-ScheduledTask -TaskName 'HwPcMod-BiosSpoof' -Confirm:$false -ErrorAction SilentlyContinue | Out-Null } catch { }
        $still = Get-ScheduledTask -TaskName 'HwPcMod-BiosSpoof' -ErrorAction SilentlyContinue
        $result['NoBiosTaskOk'] = (-not [bool]$still)
        $result['HwPcModBiosSpoofTask'] = ([bool]$still)
        if ($still) { Add-Warn '发现旧 HwPcMod-BiosSpoof 任务且删除失败（请手动删除；本安装器不创建该任务）' }
        else { Log '发现旧 HwPcMod-BiosSpoof 任务，已删除（FINAL-19 后不应存在）' }
    } catch { Add-Warn ('no-bios 任务检查异常: ' + $_.Exception.Message) }
}


# ===== FINAL-13 兼容性：安装期间保活杀进程 / 预伪装 / 结束后启动已打补丁 PCManager =====
$script:CompatWatcherPid = $null
function Start-CompatWatcher {
    $watch = Join-Path $PSScriptRoot 'Watch-Compat.ps1'
    if (-not (Test-Path -LiteralPath $watch)) { Add-Warn ('缺少 Watch-Compat.ps1，跳过保活杀进程: ' + $watch); return }
    $stop = Join-Path $stateDir 'compat-watch.stop'
    Remove-Item -LiteralPath $stop -Force -ErrorAction SilentlyContinue
    try {
        $wa = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $watch, '-StopFile', $stop)
        $p = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $wa -WindowStyle Hidden -PassThru
        $script:CompatWatcherPid = $p.Id
        Log ('已启动兼容保活杀进程 watcher PID={0}（每 1s 杀 PCManager/HwMdcCenter/MessageCenterUI/OobeMain/MBAInstallPre）' -f $p.Id)
    } catch { Add-Warn ('启动兼容 watcher 失败: ' + $_.Exception.Message) }
}
function Stop-CompatWatcher {
    if (-not $script:CompatWatcherPid) { return }
    $stop = Join-Path $stateDir 'compat-watch.stop'
    try { [IO.File]::WriteAllText($stop, 'stop', (New-Object System.Text.UTF8Encoding($false))) } catch { }
    for ($i = 0; $i -lt 60; $i++) { Start-Sleep -Milliseconds 50; if (-not (Get-Process -Id $script:CompatWatcherPid -ErrorAction SilentlyContinue)) { break } }
    Get-Process -Id $script:CompatWatcherPid -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $stop -Force -ErrorAction SilentlyContinue
    Log '已停止兼容 watcher'
}
function Stop-ResidualHuaweiInstances {
    $names = @('PCManager','HwMdcCenter','HwMdcUI','MessageCenterUI','OobeMain','MBAInstallPre','PCManagerTray','HwSettings','HwMdcTool')
    foreach ($n in $names) { foreach ($p in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { } } }
    $deadline = (Get-Date).AddSeconds(2)
    while ((Get-Date) -lt $deadline) {
        $left = @(foreach ($n in $names) { Get-Process -Name $n -ErrorAction SilentlyContinue })
        if ($left.Count -eq 0) { break }
        Start-Sleep -Milliseconds 100
    }
}

# ===== FINAL-22：mods 复制前强制结束 WeLook/HwrecSettings（含任意名字含 WeLook/HwrecSettings 的进程），等待解锁并重试 =====
function Stop-WeLookProcessesForUpgrade {
    $killed = 0
    $all = @(Get-Process -ErrorAction SilentlyContinue)
    foreach ($pr in $all) {
        try {
            $nm = [string]$pr.ProcessName
            if ($nm -match '(?i)WeLook|HwrecSettings') {
                Stop-Process -Id $pr.Id -Force -ErrorAction Stop
                $killed++
            }
        } catch { }
    }
    foreach ($n in @('WeLook','WeLookUI','HwrecSettings','HwrecSettings2-WPF')) {
        foreach ($pr in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) {
            try { Stop-Process -Id $pr.Id -Force -ErrorAction Stop; $killed++ } catch { }
        }
    }
    Start-Sleep -Seconds 1
    # 检查目标文件是否仍被占用；占用则再杀一轮（最多 3 次）
    $pcDir = Get-PcManagerExeDir
    $targets = @()
    if ($pcDir) { $targets += (Join-Path $pcDir 'WeLook.exe'); $targets += (Join-Path $pcDir 'HwPcMod\\HwrecSettings.exe') }
    $targets += (Join-Path $env:LOCALAPPDATA 'HwPcMod\\welook_cfr.dll')
    for ($i = 1; $i -le 3; $i++) {
        $locked = @()
        foreach ($t in $targets) {
            if (-not (Test-Path -LiteralPath $t)) { continue }
            try { $fs = [IO.File]::Open($t, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None); $fs.Close() }
            catch { $locked += $t }
        }
        if ($locked.Count -eq 0) { break }
        Log ('WeLook/HwrecSettings 目标仍被占用 ({0})，重试结束进程 {1}/3...' -f ($locked -join '; '), $i) 'WARN'
        Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '(?i)WeLook|HwrecSettings' } | ForEach-Object { try { Stop-Process -Id $_.Id -Force -ErrorAction Stop } catch { } }
        Start-Sleep -Seconds 1
    }
    $script:WeLookStoppedForUpgrade = $true
    Log ('FINAL-22：已结束 WeLook/HwrecSettings 进程 {0} 个，等待 2s 解锁' -f $killed)
    return $killed
}


# ===== FINAL-23：写入安全默认 welook.ini（无 width/height；preset=original/fps=30/bitrate=5000000），备份坏配置 =====

# ===== FINAL-25：强制 WeLook 录制模式=仅屏幕（recordModel=1/recordbkModel=0），备份旧值 =====
function Set-WeLookRecordingDefaults {
    $regPath = 'HKCU:\Software\Huawei\PCManager\HwWeLook'
    try {
        Ensure-Dir $BackupRoot | Out-Null
        $backupFile = Join-Path $BackupRoot ('welook-recording-mode-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.json')
        $old = [ordered]@{ Key = $regPath; recordModel = $null; recordbkModel = $null; BackupAt = (Get-Date).ToString('o') }
        if (Test-Path -LiteralPath $regPath) {
            try { $old.recordModel = (Get-ItemProperty -Path $regPath -Name 'recordModel' -ErrorAction Stop).recordModel } catch { }
            try { $old.recordbkModel = (Get-ItemProperty -Path $regPath -Name 'recordbkModel' -ErrorAction Stop).recordbkModel } catch { }
        } else { $null = New-Item -Path $regPath -Force }
        [IO.File]::WriteAllText($backupFile, ($old | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
        Set-ItemProperty -Path $regPath -Name 'recordModel' -Value 1 -Type DWord -Force
        Set-ItemProperty -Path $regPath -Name 'recordbkModel' -Value 0 -Type DWord -Force
        $result['WeLookRecordModel'] = 1
        $result['WeLookRecordModelBackup'] = $backupFile
        Log ('FINAL-25：WeLook recordModel forced=1 (screen-only); recordbkModel=0；旧值备份: ' + $backupFile)
    } catch { Add-Warn ('写 WeLook 录制模式失败: ' + $_.Exception.Message) }
}

function Write-SafeWelookIni {
    $dir = Join-Path $env:LOCALAPPDATA 'HwPcMod'
    Ensure-Dir $dir | Out-Null
    $ini = Join-Path $dir 'welook.ini'
    if (-not (Test-Path -LiteralPath $ini)) {
        $template = Join-Path $modsDir 'welook-engine\files\welook.ini.template'
        if (-not (Test-Path -LiteralPath $template)) { throw 'Recording settings template missing' }
        Copy-Item -LiteralPath $template -Destination $ini
    }
    $result['WelookIniSafe']=$true
    Log 'Recording defaults initialized only when absent; existing user settings preserved'
}


# ===== FINAL-24：按已加载模块路径清理 PCManager 目录 DLL 占用（version.dll 等） =====

# ===== FINAL-29：按服务 PathName 停止 Huawei/PCManager 全部服务（含依赖），再走模块清理 =====
function Stop-HuaweiServicesByPath {
    $stopped = [System.Collections.Generic.List[string]]::new()
    $targetNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    try {
        $all = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue)
        $targets = @($all | Where-Object { $_.PathName -and ([string]$_.PathName -match '(?i)Huawei|PCManager') })
        foreach ($t in $targets) { $null = $targetNames.Add([string]$t.Name) }
        foreach ($n in @($targetNames)) {
            try { foreach ($dep in @(Get-Service -Name $n -DependentServices -ErrorAction SilentlyContinue)) { $null = $targetNames.Add([string]$dep.Name) } } catch { }
        }
        foreach ($n in @($targetNames)) {
            $svc = Get-Service -Name $n -ErrorAction SilentlyContinue
            if (-not $svc) { continue }
            try {
                if ($svc.Status -ne 'Stopped') { Stop-Service -Name $n -Force -NoWait -ErrorAction Stop; $stopped.Add($n) }
            } catch { Add-Warn ('停止服务失败 ' + $n + ': ' + $_.Exception.Message) }
        }
        # 最多等 10s；NoWait 避免个别服务把主流程卡住 30s+
        for ($i = 0; $i -lt 20; $i++) {
            $running = @($targetNames | Where-Object { $sv = Get-Service -Name $_ -ErrorAction SilentlyContinue; $sv -and $sv.Status -ne 'Stopped' })
            if ($running.Count -eq 0) { break }
            Start-Sleep -Milliseconds 500
        }
    } catch { Add-Warn ('枚举/停止 Huawei 服务异常: ' + $_.Exception.Message) }
    $script:StoppedServices = @($stopped)
    $result['ServicesStopped'] = (@($stopped) -join ',')
    Log ('FINAL-29：services stopped={0}' -f $(if ($stopped.Count) { @($stopped) -join ',' } else { '(none)' }))
}

function Stop-PcManagerModuleHolders {
    $pcDir = Get-PcManagerExeDir
    if (-not $pcDir) { return }
    $prefix = $pcDir.TrimEnd('\') + '\'
    $names = [System.Collections.Generic.List[string]]::new()
    $explicit = @('PCManager','PCManagerTray','HwMdcUI','HwMdcUIView','HwMdcCenter','HwMdcCenterHelper','MessageCenterUI','MBAMessageCenter','HwSettings','HwSoundUI','HwSoundDsp','WeLook','WeLookUI','HwrecSettings','HwrecSettings2-WPF','MiniLauncher','HwTrayWndHelper','OobeMain','UserOOBEBroker','MateBookService','MBAInstallPre','HwMdcTool','HiCenter','HwShareUI','MonitorManage','MonitorManageStart','PcOptimizationCenter','PCOptimizationCenter','BasicService','HiviewService','DFSSearchUI','HwSmartAudio','HwMmdSound','HiConnectivityService','HwDistributedMainService')
    $targets = @('version.dll','HwMdcMod.dll','WeLook.exe','HwPcMod\HwrecSettings.exe','ProductAdaptMgr.dll','HwSettings.exe','HwMdcUI.exe','PCManager.exe','config\product_adapter\urls_config.xml','res\layout\mainpage.xml')
    function Get-LockedTargetFiles {
        $locked = @()
        foreach ($rel in $targets) {
            $t = Join-Path $pcDir $rel
            if (-not (Test-Path -LiteralPath $t)) { continue }
            try { $fs = [IO.File]::Open($t, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None); $fs.Close() } catch { $locked += $t }
        }
        return @($locked)
    }
    # 只按已知名称和安装目录路径清理，不再遍历系统所有进程的 Modules（旧实现是主要卡顿源）。
    foreach ($n in $explicit) {
        foreach ($pr in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) {
            try { Stop-Process -Id $pr.Id -Force -ErrorAction Stop; if (-not $names.Contains($n)) { $names.Add($n) } } catch { }
        }
    }
    foreach ($pr in @(Get-Process -ErrorAction SilentlyContinue)) {
        if ($pr.Id -eq $PID) { continue }
        try { $path = [string]$pr.Path } catch { continue }
        if ($path -and $path.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            try { Stop-Process -Id $pr.Id -Force -ErrorAction Stop; if (-not $names.Contains($pr.ProcessName)) { $names.Add($pr.ProcessName) } } catch { }
        }
    }
    $locked = @(Get-LockedTargetFiles)
    for ($round = 1; $round -le 3 -and $locked.Count -gt 0; $round++) {
        # 进程可能被服务重新拉起：只复查已知名称，避免全量模块扫描。
        foreach ($n in $explicit) {
            foreach ($pr in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) {
                try { Stop-Process -Id $pr.Id -Force -ErrorAction Stop; if (-not $names.Contains($n)) { $names.Add($n) } } catch { }
            }
        }
        Start-Sleep -Milliseconds 350
        $locked = @(Get-LockedTargetFiles)
    }
    $script:LockedByNames = @($names)
    $script:ModuleCleaned = $true
    $result['LockedBy'] = (@($names) -join ',')
    $result['ModuleCleaned'] = $true
    Log ('FINAL-24：按模块/名称清理 PCManager 占用完成；locked-by={0}; 仍占用={1}' -f $(if ($names.Count) { @($names) -join ',' } else { '(none)' }), $(if ($locked.Count) { @($locked) -join ';' } else { '(none)' }))
}


# ===== FINAL-41：迁移清理 FINAL-38/39/40 force 痕迹（hosts/URL/ACL），保留文件 =====
function Remove-ForceUpdateArtifacts {
    # PCManager's XML contains bare '&' characters, so never rewrite it through XmlDocument.
    # Only exact legacy fastfail values in the known nodes are replaced, in place.
    # R3-NETWORK-HARDENING (2026-11-01):
    #   a) old-version hosts block is removed here as a second chance (prepare-mod-phase already
    #      tries before mods); hosts attributes (ReadOnly) are handled and a backup is kept;
    #      a delayed-replace fallback sets RebootRequired instead of pretending success;
    #   b) a failed XML write never restores a backup that contains the legacy loopback fastfail
    #      ("never write loopback back"), so a failed install cannot re-break cloud business;
    #   c) residual loopback fastfail anywhere else in the two configs is reported as a failure.
    function Test-LocalName([string]$Name) {
        $n=($Name -replace '^\[|\]$','').TrimEnd('.').ToLowerInvariant()
        if ($n -eq 'localhost') { return $true }
        $ip=$null
        if ([Net.IPAddress]::TryParse($n,[ref]$ip)) {
            if ($ip.IsIPv4MappedToIPv6) { $ip=$ip.MapToIPv4() }
            return [Net.IPAddress]::IsLoopback($ip) -or $ip.Equals([Net.IPAddress]::Any) -or $ip.Equals([Net.IPAddress]::IPv6Any)
        }
        return $false
    }
    function Test-LegacyFastFail([string]$Value) {
        $u=$null
        if (-not [Uri]::TryCreate($Value,[UriKind]::Absolute,[ref]$u)) { return $false }
        return ($u.Scheme -eq 'http' -and $u.Port -eq 9 -and $u.AbsolutePath -eq '/' -and -not $u.Query -and -not $u.Fragment -and -not $u.UserInfo -and (Test-LocalName $u.Host))
    }
    function Test-FastFailText([string]$Value) {
        if ([string]::IsNullOrEmpty($Value)) { return $false }
        return [bool]($Value -match '(?i)https?://(?:127(?:\.\d{1,3}){3}|localhost|\[?::1\]?|0\.0\.0\.0):9(?:/|\b)')
    }
    function Test-LocalUrl([string]$Value) {
        $u=$null
        return ([Uri]::TryCreate($Value,[UriKind]::Absolute,[ref]$u) -and $u.Scheme -in @('http','https') -and (Test-LocalName $u.Host))
    }
    function Read-Utf8Text([string]$Path) {
        $bytes=[IO.File]::ReadAllBytes($Path)
        $hasBom=($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $start=if ($hasBom) { 3 } else { 0 }
        return [pscustomobject]@{ Text=[Text.Encoding]::UTF8.GetString($bytes,$start,$bytes.Length-$start); HasBom=$hasBom }
    }
    function Save-Utf8Text([string]$Path,[string]$Text,[bool]$HasBom) {
        [IO.File]::WriteAllText($Path,$Text,(New-Object Text.UTF8Encoding($HasBom)))
    }
    function Get-TrustedOfficial([string]$Rel) {
        $path=Join-Path $PackageDir $Rel
        $manifest=Join-Path $PackageDir 'payload-integrity.txt'
        if (-not (Test-Path -LiteralPath $path) -or -not (Test-Path -LiteralPath $manifest)) { throw ('缺少可信官方配置: '+$Rel) }
        $entries=@(Get-Content -LiteralPath $manifest | Where-Object { $_ -match ('^[A-Fa-f0-9]{64}\s+'+[regex]::Escape($Rel)+'$') })
        if ($entries.Count -ne 1) { throw ('官方配置未在完整性清单中唯一登记: '+$Rel) }
        $expected=($entries[0] -split '\s+',2)[0]
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ine $expected) { throw ('官方配置 hash 不匹配: '+$Rel) }
        return $path
    }
    function Get-NodeValue([string]$Text,[string]$Node) {
        $m=[regex]::Match($Text,'(?s)<'+[regex]::Escape($Node)+'>\s*(.*?)\s*</'+[regex]::Escape($Node)+'>')
        if (-not $m.Success) { return $null }
        return $m.Groups[1].Value.Trim()
    }
    function Get-HotaBlock([string]$Text) {
        $all=[regex]::Matches($Text,'(?s)<url\s+id="hota"\s*>.*?</url>')
        if ($all.Count -ne 1) { throw ('urls_config 中 id="hota" 节点数量异常: '+$all.Count) }
        return $all[0]
    }
    function Get-AttrValue([string]$Block,[string]$Name) {
        $m=[regex]::Match($Block,'(?s)<'+[regex]::Escape($Name)+'\b[^>]*?\bvalue="([^"]*)"')
        if (-not $m.Success) { return $null }
        return $m.Groups[1].Value
    }
    function Set-AttrValue([string]$Block,[string]$Name,[string]$Value) {
        $m=[regex]::Match($Block,'(?s)(<'+[regex]::Escape($Name)+'\b[^>]*?\bvalue=")([^"]*)(")')
        if (-not $m.Success) { throw ('找不到节点: '+$Name) }
        return $Block.Substring(0,$m.Groups[2].Index)+$Value+$Block.Substring($m.Groups[2].Index+$m.Groups[2].Length)
    }
    function Find-Node([string]$Text,[string]$Node) {
        return [regex]::Match($Text,'(?s)(<'+[regex]::Escape($Node)+'>\s*)(.*?)(\s*</'+[regex]::Escape($Node)+'>)')
    }
    function Get-LegacyUpdateDomains {
        return @('updatesaas.platform.dbankcloud.com','update.hicloud.com','update.dbankcdn.com','updatessl.dbankcdn.com')
    }
    function Get-LegacyHostsAnalysis([string]$Text) {
        # Detect the old kill-update/update-lock hosts artifacts:
        #   - '# === PCM-UPDATELOCK-BEGIN/END' / '# === PCM-KILLUPDATE-BEGIN/END' markers
        #   - '# === PCM-KILLUPDATE-FORCE ...'/'...-SAFE ...' orphan marker lines
        #   - '127.0.0.1 update.hicloud.com' style mappings for the legacy update domains
        $legacyDomains=@(Get-LegacyUpdateDomains)
        $markers=@([regex]::Matches($Text,'(?m)^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)'))
        $mapped=@()
        foreach ($line in @($Text -split "`r?`n")) {
            $plain=($line -replace '#.*$','').Trim()
            if (-not $plain) { continue }
            $fields=@($plain -split '\s+')
            if ($fields.Count -lt 2) { continue }
            if (-not (Test-LocalName $fields[0])) { continue }
            foreach ($alias in @($fields[1..($fields.Count-1)])) {
                $a=$alias.TrimEnd('.').ToLowerInvariant()
                if ($legacyDomains -notcontains $a) { continue }
                if (-not (@($mapped | Where-Object { $_.Domain -eq $a }).Count)) {
                    $mapped += [pscustomobject]@{ Domain=$a; Address=$fields[0] }
                }
            }
        }
        return [pscustomobject]@{ MarkerCount=@($markers).Count; Markers=@($markers | ForEach-Object { $_.Value.Trim() }); Mapped=@($mapped); Domains=@($legacyDomains) }
    }
    function Remove-LegacyHostsBlocks([string]$Text) {
        $domains=@(Get-LegacyUpdateDomains)
        $domAlt=(@($domains | ForEach-Object { [regex]::Escape($_) }) -join '|')
        # 1) complete BEGIN..END blocks (KILLUPDATE and/or UPDATELOCK)
        $new=[regex]::Replace($Text,'(?ms)^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)-BEGIN[^\r\n]*\r?\n.*?^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)-END[^\r\n]*\r?\n?','')
        # 2) orphan marker lines (e.g. '# === PCM-KILLUPDATE-FORCE (FINAL-36 irreversible) ===')
        $new=[regex]::Replace($new,'(?m)^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)[^\r\n]*\r?\n?','')
        # 3) remaining mapping lines for the legacy update domains (127.x/::1/0.0.0.0/localhost)
        $new=[regex]::Replace($new,'(?mi)^[ \t]*(?:127(?:\.\d{1,3}){3}|0\.0\.0\.0|\[::1\]|::1|localhost)[ \t]+(?:'+$domAlt+')(?:[ \t]+#.*)?[ \t]*\r?\n?','')
        return $new
    }
    function Save-HostsText([string]$Path,[string]$Text,[bool]$HasBom) {
        $enc=New-Object Text.UTF8Encoding($HasBom)
        $out=[ordered]@{ Mode='none'; Backup=$null; LockedBackup=$null; RebootRequired=$false; Attributes=$null; Error=$null }
        $attrs=$null
        try { if (Test-Path -LiteralPath $Path) { $attrs=(Get-Item -LiteralPath $Path).Attributes; $out.Attributes=[string]$attrs } } catch { }
        $stamp=Get-Date -Format 'yyyyMMddHHmmss'
        try { $out.Backup=$Path+'.hwpcmod-repair-'+$stamp; Copy-Item -LiteralPath $Path -Destination $out.Backup -Force -ErrorAction Stop } catch { $out.Backup=$null; $out.Error=$_.Exception.Message }
        $wrote=$false
        try {
            if ($attrs -and ($attrs -band [IO.FileAttributes]::ReadOnly)) { [IO.File]::SetAttributes($Path,($attrs -band (-bnot [IO.FileAttributes]::ReadOnly))) }
            [IO.File]::WriteAllText($Path,$Text,$enc)
            $out.Mode='direct'; $wrote=$true
        } catch { $out.Error=$_.Exception.Message }
        if (-not $wrote) {
            try {
                $locked=$Path+'.hwpcmod-locked-'+$stamp
                if (Test-Path -LiteralPath $Path) { Move-Item -LiteralPath $Path -Destination $locked -Force -ErrorAction Stop; $out.LockedBackup=$locked }
                [IO.File]::WriteAllText($Path,$Text,$enc)
                $out.Mode='renamed-new'; $wrote=$true
            } catch { $out.Error=$_.Exception.Message }
        }
        if (-not $wrote) {
            try {
                $tmp=$Path+'.hwpcmod-new'
                [IO.File]::WriteAllText($tmp,$Text,$enc)
                if (-not ('HwPcModCloudMoveFileEx' -as [type])) {
                    Add-Type @'
using System; using System.Runtime.InteropServices;
public class HwPcModCloudMoveFileEx { [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool MoveFileEx(string a,string b,uint f); }
'@
                }
                if ([HwPcModCloudMoveFileEx]::MoveFileEx($tmp,$Path,5)) { $out.Mode='reboot-required'; $out.RebootRequired=$true; $wrote=$true }
                else { $out.Error='MoveFileEx delayed replace failed' }
            } catch { $out.Error=$_.Exception.Message }
        }
        if ($wrote -and $out.Mode -ne 'reboot-required' -and $attrs) {
            try { [IO.File]::SetAttributes($Path,$attrs) } catch { }
        }
        return [pscustomobject]$out
    }

    $result['UrlsRestored']=$false
    $result['ForceArtifactsRemoved']=$false
    $result['CloudVerified']=$false
    $result['CloudMigration']=@()
    $result['LegacyHostsBlockDetected']=$false
    $result['HostsClean']=$false
    $pcDir=Get-PcManagerExeDir
    if (-not $pcDir) { Add-Fail '无法定位电脑管家安装目录，旧网络阻断迁移中止'; throw 'PCManager directory unavailable' }
    $sysRoot = if ($script:TestSystemRoot) { [string]$script:TestSystemRoot } else { $env:SystemRoot }
    $hosts=Join-Path $sysRoot 'System32\drivers\etc\hosts'
    # ---------- Step 1: old-version hosts block (second chance; prepare phase normally did it) ----------
    $hostsAnalysis=$null; $hostsText=$null; $hostsHasBom=$false
    if (Test-Path -LiteralPath $hosts) {
        try {
            $hostsRead=Read-Utf8Text $hosts
            $hostsText=$hostsRead.Text; $hostsHasBom=$hostsRead.HasBom
            $hostsAnalysis=Get-LegacyHostsAnalysis $hostsText
        } catch { Add-Warn ('旧 hosts 封锁检测失败（无法读取 hosts）: '+$_.Exception.Message) }
    }
    if ($hostsAnalysis) {
        $result['LegacyHostsBlockDetected']=[bool]($hostsAnalysis.MarkerCount -gt 0 -or @($hostsAnalysis.Mapped).Count -gt 0)
        if ($result['LegacyHostsBlockDetected']) {
            Add-Warn ('检测到旧版 hosts 网络封锁残留：标记 {0} 处，更新域映射 {1} 处；先备份再仅移除残留段/映射' -f $hostsAnalysis.MarkerCount, @($hostsAnalysis.Mapped).Count)
            $newHosts=Remove-LegacyHostsBlocks $hostsText
            if ($newHosts -cne $hostsText) {
                $hostsSave=Save-HostsText $hosts $newHosts $hostsHasBom
                $result['HostsRemoval']=[ordered]@{ Mode=$hostsSave.Mode; Backup=$hostsSave.Backup; LockedBackup=$hostsSave.LockedBackup; RebootRequired=[bool]$hostsSave.RebootRequired; Attributes=[string]$hostsSave.Attributes; Error=$hostsSave.Error }
                if ($hostsSave.RebootRequired) {
                    $result['RebootRequired']=$true
                    Log ('旧 hosts 封锁替换已排入重启队列（文件被占用）；重启后云通道恢复；备份: '+$hostsSave.Backup) 'WARN'
                    try {
                        $markerFile = if ($script:TestRebootMarker) { [string]$script:TestRebootMarker } else { 'C:\ProgramData\HwPcMod\REBOOT-REQUIRED-NETWORK.txt' }
                        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $markerFile) | Out-Null
                        Set-Content -LiteralPath $markerFile -Value 'Legacy hosts block replacement scheduled for reboot.' -Encoding UTF8
                    } catch { Add-Warn ('无法写入重启提示标记: '+$_.Exception.Message) }
                } elseif ($hostsSave.Mode -notin @('direct','renamed-new')) {
                    Add-Fail ('旧 hosts 网络封锁无法移除（'+$hostsSave.Mode+'）: '+$hostsSave.Error)
                } else {
                    Log ('旧 hosts 封锁已移除（mode='+$hostsSave.Mode+'；备份: '+$hostsSave.Backup+'）')
                }
            }
        }
        try {
            $hostsAfter=Get-LegacyHostsAnalysis (Read-Utf8Text $hosts).Text
            $result['HostsClean']=($hostsAfter.MarkerCount -eq 0 -and @($hostsAfter.Mapped).Count -eq 0)
        } catch { $result['HostsClean']=$false }
    } else { $result['HostsClean']=$true }
    $hostsFailureReported=$false
    if ([bool]$result['LegacyHostsBlockDetected'] -and -not [bool]$result['HostsClean'] -and -not [bool]$result['RebootRequired']) {
        Add-Fail '旧 hosts 网络封锁残留未能移除（请运行 support\Repair-PCManagerCloud.ps1 -Fix 管理员修复）'
        $hostsFailureReported=$true
    }
    # ---------- Step 2: legacy fastfail XML nodes (commoncfg + urls_config hota) ----------
    $plans=@()
    try {
        $commonRel='config\commoncfg.xml'
        $commonPath=Join-Path $pcDir $commonRel
        if (-not (Test-Path -LiteralPath $commonPath)) { throw ('缺少配置文件: '+$commonRel) }
        $common=Read-Utf8Text $commonPath
        $node=Find-Node $common.Text 'BLHicenterHostURL'
        if (-not $node.Success) { throw 'commoncfg.xml 缺少 BLHicenterHostURL 节点' }
        $current=$node.Groups[2].Value.Trim()
        if (Test-LegacyFastFail $current) {
            $official=Get-TrustedOfficial 'pcmanager\config\commoncfg.xml'
            $officialText=(Read-Utf8Text $official).Text
            $replacement=Get-NodeValue $officialText 'BLHicenterHostURL'
            if ([string]::IsNullOrWhiteSpace($replacement) -or (Test-LocalUrl $replacement)) { throw '官方 commoncfg.xml 中 BLHicenterHostURL 不可信' }
            $newText=$common.Text.Substring(0,$node.Groups[2].Index)+$replacement+$common.Text.Substring($node.Groups[2].Index+$node.Groups[2].Length)
            $plans += [pscustomobject]@{ Path=$commonPath; Rel=$commonRel; Source=$common; Text=$newText; Changes=@('BLHicenterHostURL'); Hash=(Get-FileHash -LiteralPath $commonPath -Algorithm SHA256).Hash }
        } elseif (Test-LocalUrl $current) {
            throw ('commoncfg.xml 的 BLHicenterHostURL 被指向本机，但不是已确认的 fastfail 值: '+$current)
        }

        $urlsRel='config\product_adapter\urls_config.xml'
        $urlsPath=Join-Path $pcDir $urlsRel
        if (-not (Test-Path -LiteralPath $urlsPath)) { throw ('缺少配置文件: '+$urlsRel) }
        $urls=Read-Utf8Text $urlsPath
        $blockMatch=Get-HotaBlock $urls.Text
        $block=$blockMatch.Value
        $attrs=@('http_hota_host','http_hota_port_host','http_diagnose_analysis_host','https_hota_host')
        $officialText=$null
        $changed=@()
        foreach ($attr in $attrs) {
            $currentAttr=Get-AttrValue $block $attr
            if ($null -eq $currentAttr) { continue }
            if (Test-LegacyFastFail $currentAttr) {
                if (-not $officialText) {
                    $official=Get-TrustedOfficial 'pcmanager\config\product_adapter\urls_config.xml'
                    $officialText=(Read-Utf8Text $official).Text
                    $officialBlock=(Get-HotaBlock $officialText).Value
                }
                $replacement=Get-AttrValue $officialBlock $attr
                if ([string]::IsNullOrWhiteSpace($replacement) -or (Test-LocalUrl $replacement)) { throw ('官方 urls_config.xml 中 '+$attr+' 不可信') }
                $block=Set-AttrValue $block $attr $replacement
                $changed += $attr
            } elseif (Test-LocalUrl $currentAttr) {
                throw ('urls_config.xml 的 '+$attr+' 被指向本机，但不是已确认的 fastfail 值: '+$currentAttr)
            }
        }
        if ($changed.Count) {
            $newText=$urls.Text.Substring(0,$blockMatch.Index)+$block+$urls.Text.Substring($blockMatch.Index+$blockMatch.Length)
            $plans += [pscustomobject]@{ Path=$urlsPath; Rel=$urlsRel; Source=$urls; Text=$newText; Changes=@($changed); Hash=(Get-FileHash -LiteralPath $urlsPath -Algorithm SHA256).Hash }
        }

        $written=@()
        try {
            foreach ($plan in $plans) {
                if ((Get-FileHash -LiteralPath $plan.Path -Algorithm SHA256).Hash -ne $plan.Hash) { throw 'Configuration changed during migration' }
                $backup=$plan.Path+'.cloud-migration-'+[Guid]::NewGuid().ToString('N')+'.bak'
                Copy-Item -LiteralPath $plan.Path -Destination $backup -ErrorAction Stop
                $written += [pscustomobject]@{ Path=$plan.Path; Backup=$backup; Rel=$plan.Rel; Changes=@($plan.Changes) }
                Save-Utf8Text $plan.Path $plan.Text $plan.Source.HasBom
                $verify=Read-Utf8Text $plan.Path
                if ($plan.Rel -eq $commonRel) {
                    $v=Get-NodeValue $verify.Text 'BLHicenterHostURL'
                    if (Test-LocalUrl $v) { throw '迁移后 BLHicenterHostURL 仍指向本机' }
                } else {
                    $vb=(Get-HotaBlock $verify.Text).Value
                    foreach ($a in @($plan.Changes)) { if (Test-LocalUrl (Get-AttrValue $vb $a)) { throw ('迁移后 '+$a+' 仍指向本机') } }
                }
            }
        } catch {
            # NEVER restore a backup that still contains the legacy loopback fastfail.
            $rollback=@()
            foreach ($w in $written) {
                try {
                    $backupText=(Read-Utf8Text $w.Backup).Text
                    if (Test-FastFailText $backupText) {
                        $rollback += [ordered]@{ Path=$w.Path; Restored=$false; Reason='legacy-fastfail-backup-not-restored (kept official value)' }
                        continue
                    }
                    Copy-Item -LiteralPath $w.Backup -Destination $w.Path -Force -ErrorAction Stop
                    $rollback += [ordered]@{ Path=$w.Path; Restored=$true; Reason='clean-backup-restored' }
                } catch { $rollback += [ordered]@{ Path=$w.Path; Restored=$false; Reason=('rollback-copy-failed: '+$_.Exception.Message) } }
            }
            $result['CloudMigrationRollback']=@($rollback)
            if (@($rollback | Where-Object { -not $_.Restored -and $_.Reason -like 'legacy-*' }).Count) { Add-Warn '迁移失败但未回写旧 fastfail 备份（避免再次阻断云业务）' }
            throw
        }
        $result['CloudMigration']=@($written | ForEach-Object { [ordered]@{ Path=$_.Path; Backup=$_.Backup; Changes=@($_.Changes) } })
        $result['UrlsRestored']=$true
        if ($plans.Count -eq 0) { Log '未发现旧 fastfail URL 节点；未改写任何配置' }
        else { Log ('旧 fastfail URL 节点已迁移：{0} 个文件，{1} 个节点；已保留逐文件备份' -f $plans.Count, (@($plans | ForEach-Object { $_.Changes }).Count)) }
        # residual fastfail anywhere in the two configs (unknown nodes) still blocks real cloud business
        $residual=@()
        foreach ($rel in @($commonRel,$urlsRel)) {
            try { if (Test-FastFailText (Read-Utf8Text (Join-Path $pcDir $rel)).Text) { $residual += $rel } } catch { }
        }
        $result['ResidualFastFail']=@($residual)
        if ($residual.Count) { Add-Fail ('配置中仍存在未经确认的 loopback fastfail 残留: '+(@($residual) -join ', ')) }
    } catch {
        $result['UrlsRestored']=$false
        Add-Fail ('旧网络阻断迁移失败，停止后续组件安装：'+$_.Exception.Message)
        throw
    }
    $result['ForceArtifactsRemoved']=[bool]($result['UrlsRestored'] -and @($result['ResidualFastFail']).Count -eq 0)
    if ($result['HostsClean']) {
        Log '旧网络阻断痕迹：hosts 干净、XML 已恢复官方值'
    } elseif ([bool]$result['RebootRequired']) {
        Add-Warn '旧网络阻断痕迹：hosts 替换已排队，需重启后完全恢复云通道'
    } elseif (-not $hostsFailureReported) {
        Add-Fail '旧网络阻断痕迹未完全移除（hosts 仍含封锁映射或标记）'
    }
}


# ===== FINAL-37/49/50：智慧快录断言（FINAL-50：full=welook-native4k；lite=官方稳定版） =====
function Install-WeLookBundle {
    $pcDir = Get-PcManagerExeDir
    if (-not $pcDir) { Add-Fail '未找到 PCManager 目录，无法校验智慧快录'; return }
    $weLook = Join-Path $pcDir 'WeLook.exe'
    $recorder = Join-Path $pcDir 'Recorder.dll'
    $weHash = if (Test-Path -LiteralPath $weLook) { Get-Sha256 $weLook } else { $null }
    $recHash = if (Test-Path -LiteralPath $recorder) { Get-Sha256 $recorder } else { $null }
    $expectWe = Get-DesignExpect -Rel 'WeLook.exe' -Default '9666253FBA6CC71FF2B30A4095C7A819D7F88825C3D0A21E2E314A3D3EF1F25A'
    $expectRec = Get-DesignExpect -Rel 'Recorder.dll' -Default '0FD55B7F38AFD96D5ECF1F9314FAD94FEF549D3F63FB1DC634E61F4B4CE33BC8'
    if ($weHash -ne $expectWe) { Add-Fail ('WeLook.exe hash 不匹配: ' + $weHash + '（期望 ' + $expectWe + '）') }
    if ($recHash -ne $expectRec) { Add-Fail ('Recorder.dll hash 不匹配: ' + $recHash + '（期望 ' + $expectRec + '）') }
    $welookMode = if ($script:DesignOverrides -and $script:DesignOverrides.ContainsKey('WeLook.exe')) { 'native4k' } else { 'original_stable' }
    $result['WelookMode'] = $welookMode
    $result['WeLookSha256'] = $weHash
    $result['RecorderSha256'] = $recHash
    Log ('install_mode=' + $InstallMode + '; welook_mode=' + $welookMode + '; welook=' + $weHash + '; recorder=' + $recHash + '; 4k_toolkit=' + $(if ($welookMode -eq 'native4k') { 'installed' } else { 'skipped(lite)' }))
}

function Get-ExpectOverrideSha {
    # v3.1.1 扩展点：若 payload 提供 mods\post-install-expectations.json，则允许用其中的
    # identity/datfix 条目覆盖本脚本内置的期望 hash（v3.1.0-rc 走内置 v3.0.0 r2 值；v3.1.1 走 identity-v3 值）。
    param([string]$LeafName)
    if (-not $script:PostInstallExpectations) {
        $p = Join-Path (Join-Path $PackageDir 'mods') 'post-install-expectations.json'
        $script:PostInstallExpectations = $null
        if (Test-Path -LiteralPath $p) { try { $script:PostInstallExpectations = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }
    }
    if ($script:PostInstallExpectations) {
        foreach ($e in @($script:PostInstallExpectations.entries)) {
            if ([string]::IsNullOrWhiteSpace([string]$e.sha256)) { continue }
            $comp = [string]$e.component
            if ($comp -notmatch '(?i)^(identity-v2|identity-v3(?:\.\d+)?|native-datfix|nav-fix)$') { continue }
            $p = [string]$e.path
            if ([IO.Path]::GetFileName($p) -eq $LeafName) { return [string]$e.sha256 }
        }
    }
    return $null
}

function Assert-IdentityV2Base {
    # v3：identity-v2 底座 + 两项官方加密数据修复 + 官方原版基线 断言（失败即 FAIL）
    $pcDir = Get-PcManagerExeDir
    if (-not $pcDir) { Add-Fail '未找到 PCManager 目录，无法断言 identity-v2 底座'; return }
    $checks = @(
        @{ Name='version.dll(identity-v2)'; Path=(Join-Path $pcDir 'version.dll'); Expect='CECE17960C1CFAC39927A0886964144D40AFD7B890FEF46030BF716FAB0D6CCC'; Field='IdentityVersionSha' },
        @{ Name='HwPcModHook.dll(identity-v2)'; Path=(Join-Path $pcDir 'HwPcModHook.dll'); Expect='CECE17960C1CFAC39927A0886964144D40AFD7B890FEF46030BF716FAB0D6CCC'; Field='IdentityHookSha' },
        @{ Name='HwPcModIdentityLoader.dll(identity-v2)'; Path=(Join-Path $pcDir 'HwPcModIdentityLoader.dll'); Expect='D74E13E0E92B17B1AF73618146F56BCEBD2C480DCCD4A1F84C97E02B855D0CA2'; Field='IdentityLoaderSha' },
        @{ Name='MachineTypeList.dat(官方加密数据修复)'; Path=(Join-Path $pcDir 'config\product_adapter\MachineTypeList.dat'); Expect='C4968D3869A35927DF333FD00294DA3DC3D9ED068D69291D15A57CCAF6DBE905'; Field='DataFixMachineTypeSha' },
        @{ Name='FeatureSwitch.dat(官方加密数据修复)'; Path=(Join-Path $pcDir 'config\product_adapter\FeatureSwitch.dat'); Expect='82F748908FE0E15C6BFDD4F767811C4CD36D02C5F165794DE1E62E56C6CA9C39'; Field='DataFixFeatureSwitchSha' },
        @{ Name='ProductAdaptMgr.dll(官方原版)'; Path=(Join-Path $pcDir 'ProductAdaptMgr.dll'); Expect='257E98E40948B34C6F73AA897ECC58BFD15A2F0673F7013143F02FFE3902A1C6'; Field='BaselineProductAdaptSha' },
        @{ Name='ProductFeature.xml(官方原版)'; Path=(Join-Path $pcDir 'config\product_adapter\ProductFeature.xml'); Expect='7AC67F4949CE09266164D9DE108EBDB262F45983DDA34DA480378D43847ABC41'; AltExpect=@('54EA02AE65620D2459659378F6D29A718FF9CD3877A81FFD545FB7975BCBFFFE'); Field='BaselineProductFeatureSha' },
        @{ Name='plugins\OperationHomePage.dll(官方原版)'; Path=(Join-Path $pcDir 'plugins\OperationHomePage.dll'); Expect='BD74185268435D54CC45BF170FE3F498A8DAF4AB145091B6FAEB5E475DBCD43C'; Field='BaselineOperationHomePageSha' },
        @{ Name='res\layout\mainpage.xml(官方原版)'; Path=(Join-Path $pcDir 'res\layout\mainpage.xml'); Expect='0D0ED5741B9EEB0EC9F98DEA349585CA60F1804A2F2BFDEA182C21816950E639'; Field='BaselineMainpageSha' },
        @{ Name='config\FreeTouchProductName.ini(官方原版)'; Path=(Join-Path $pcDir 'config\FreeTouchProductName.ini'); Expect='50385BD9133EB9174E31BC299ACF734CB348966822A0E66F40504C41C6804192'; Field='BaselineFreeTouchIniSha' },
        @{ Name='softshelf_version.dat(官方原版)'; Path=(Join-Path $pcDir 'config\local_config\softshelf_version.dat'); Expect='CD899BB6EB56AE7084265A5B8D9A526A5C4F0FE38E536CA70AE7D80D945C94CB'; Field='BaselineSoftshelfSha' }
    )
    $ok = $true
    foreach ($c in $checks) {
        $expect = [string]$c.Expect
        try { $ovr = Get-ExpectOverrideSha -LeafName ([IO.Path]::GetFileName([string]$c.Path)); if ($ovr) { $expect = $ovr; Log ('identity/datfix 期望 hash 由 post-install-expectations 覆盖: {0} -> {1}' -f [IO.Path]::GetFileName([string]$c.Path), $ovr) } } catch { }
        if (Test-Path -LiteralPath $c.Path) {
            $h = Get-Sha256 $c.Path
            $result[$c.Field] = $h
            $alt = @($c.AltExpect | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
            $expectHit = ($h -eq $expect) -or ($alt -contains $h)
            if (-not $expectHit) { Add-Fail ($c.Name + ' hash 不匹配: ' + $h + '（期望 ' + $expect + $(if ($alt.Count) { ' 或 ' + ($alt -join '/') } else { '' }) + '）'); $ok = $false }
        } else { Add-Fail ('缺少 identity-v2 底座文件: ' + $c.Path); $ok = $false }
    }
    $cfg = Join-Path $pcDir 'HwMdcUI.exe.config'
    $cfgOk = $false
    if (Test-Path -LiteralPath $cfg) {
        try {
            $ct = [IO.File]::ReadAllText($cfg, [Text.Encoding]::UTF8)
            $cfgOk = ($ct -match 'HwPcModIdentity')
        } catch { }
    }
    if (-not $cfgOk) { Add-Fail 'HwMdcUI.exe.config 缺少 HwPcModIdentity 模块行'; $ok = $false }
    $result['IdentityConfigModule'] = $cfgOk
    $result['IdentityDataFixOk'] = $ok
    $result['IdentityV2Ok'] = $ok
    function Sh8([string]$v) { if ($v -and $v.Length -ge 8) { return $v.Substring(0, 8) } else { return 'n/a' } }
    Log ('identity_v2_ok={0}; version={1}; hook={2}; loader={3}; config_module={4}; mtype={5}; featureswitch={6}; pa_official={7}; productfeature_official={8}; ohp_official={9}' -f $ok, (Sh8 $result.IdentityVersionSha), (Sh8 $result.IdentityHookSha), (Sh8 $result.IdentityLoaderSha), $cfgOk, (Sh8 $result.DataFixMachineTypeSha), (Sh8 $result.DataFixFeatureSwitchSha), (Sh8 $result.BaselineProductAdaptSha), (Sh8 $result.BaselineProductFeatureSha), (Sh8 $result.BaselineOperationHomePageSha))
}
function Assert-DesignComponents {
    $pcDir = Get-PcManagerExeDir
    if (-not $pcDir) { Add-Fail '未找到 PCManager 目录，无法断言设计组件'; return }
    # v3：期望 hash 允许被 drop-in 组件（welook-native4k 等）的 designOverrides 覆盖；
    #     display-mgmt = 手搓增强（HwSettings 1.1 设置组件 + setting2 display visible=true 必须成对）。
    $checks = @(
        @{ Name='version.dll(identity-v2)'; Rel='version.dll'; Path=(Join-Path $pcDir 'version.dll'); Expect='CECE17960C1CFAC39927A0886964144D40AFD7B890FEF46030BF716FAB0D6CCC'; Field='DesignCoreSha' },
        @{ Name='HwMdcMod.dll(v3 native-first)'; Rel='HwMdcMod.dll'; Path=(Join-Path $pcDir 'HwMdcMod.dll'); Expect='C5638F27102C700F87E57AD4CC1776CE9D09251E3EA1E2D5001CEEF474BE1318'; Field='DesignHwMdcModSha' },
        @{ Name='HwSettings.exe(display-mgmt)'; Rel='HwSettings.exe'; Path=(Join-Path $pcDir 'HwSettings.exe'); Expect='B7F529D133C976FB57365600D6D039A11F30D473ACCFFCE4BB79BA11C3C562BA'; Field='DesignHwSettingsSha' },
        @{ Name='setting2.xml(display-mgmt)'; Rel='res\layout\setting2.xml'; Path=(Join-Path $pcDir 'res\layout\setting2.xml'); Expect='B7FB1BE370D2D5D73D95AE16B808EE997248498FBAB5044998F1DC84161E0C2D'; Field='DesignSetting2Sha' },
        @{ Name='OperationHomePageUI.xml(官方)'; Rel='res\layout\OperationHomePage\OperationHomePageUI.xml'; Path=(Join-Path $pcDir 'res\layout\OperationHomePage\OperationHomePageUI.xml'); Expect='C93B360CDF170C8A4C0BBCA4F23CBB9AC14B5AA98B3F275DF9E9C036CF1F5E43'; Field='DesignOperationHomePageUISha' },
        @{ Name='WeLook.exe'; Rel='WeLook.exe'; Path=(Join-Path $pcDir 'WeLook.exe'); Expect='9666253FBA6CC71FF2B30A4095C7A819D7F88825C3D0A21E2E314A3D3EF1F25A'; Field='DesignWeLookSha' },
        @{ Name='Recorder.dll'; Rel='Recorder.dll'; Path=(Join-Path $pcDir 'Recorder.dll'); Expect='0FD55B7F38AFD96D5ECF1F9314FAD94FEF549D3F63FB1DC634E61F4B4CE33BC8'; Field='DesignRecorderSha' },
        @{ Name='murocapi(pcm)'; Rel='murocapi.dll'; Path=(Join-Path $pcDir 'murocapi.dll'); Expect='78342F3F52EE1B5E5A91E134BC594FC100394F365B128053DAA45495EA82A7C2'; Field='DesignMurocapiSha' },
        @{ Name='murocapi(plugins)'; Rel='plugins\murocapi.dll'; Path=(Join-Path $pcDir 'plugins\murocapi.dll'); Expect='78342F3F52EE1B5E5A91E134BC594FC100394F365B128053DAA45495EA82A7C2'; Field='DesignMurocapiPluginsSha' },
        @{ Name='murocapi(plugins/plugins)'; Rel='plugins\plugins\murocapi.dll'; Path=(Join-Path $pcDir 'plugins\plugins\murocapi.dll'); Expect='78342F3F52EE1B5E5A91E134BC594FC100394F365B128053DAA45495EA82A7C2'; Field='DesignMurocapiPlugins2Sha' }
    )
    $ok = $true
    foreach ($c in $checks) {
        $expect = [string]$c.Expect
        if ($script:DesignOverrides -and $script:DesignOverrides.ContainsKey([string]$c.Rel)) {
            $expect = [string]$script:DesignOverrides[[string]$c.Rel]
            Log ('设计组件期望 hash 由 drop-in 组件覆盖: {0} -> {1}' -f $c.Rel, $expect)
        }
        try { $ovr2 = Get-ExpectOverrideSha -LeafName ([IO.Path]::GetFileName([string]$c.Path)); if ($ovr2) { $expect = $ovr2; Log ('设计组件期望 hash 由 post-install-expectations 覆盖: {0} -> {1}' -f $c.Rel, $ovr2) } } catch { }
        if (Test-Path -LiteralPath $c.Path) {
            $h = Get-Sha256 $c.Path
            $result[$c.Field] = $h
            if ($h -ne $expect) { Add-Fail ($c.Name + ' 设计版 hash 不匹配: ' + $h + '（期望 ' + $expect + '）'); $ok = $false }
        } else { Add-Fail ('缺少设计组件: ' + $c.Path); $ok = $false }
    }
    # display-mgmt 成对断言（增强组件；缺一会出现“Tab 显示但点击空页/无反应”）
    try {
        $stPath = Join-Path $pcDir 'res\layout\setting2.xml'
        $dispVisible = $false
        if (Test-Path -LiteralPath $stPath) {
            $st = [IO.File]::ReadAllText($stPath, [Text.Encoding]::UTF8)
            $dispVisible = ($st -match 'seting_display_option_layout[^>]*visible="true"')
        }
        $hwIsPrototype = ([string]$result.DesignHwSettingsSha -eq 'B7F529D133C976FB57365600D6D039A11F30D473ACCFFCE4BB79BA11C3C562BA')
        $result['DisplayMgmtPaired'] = ([bool]($dispVisible -and $hwIsPrototype))
        if ($dispVisible -ne $hwIsPrototype) { Add-Fail ('display-mgmt 不成对：setting2 display visible=true 与 HwSettings 1.1 设置组件 必须成对（visible={0}, hw_prototype={1}）' -f $dispVisible, $hwIsPrototype); $ok = $false }
        else { Log ('display-mgmt 配对断言 PASS: display_visible={0}, hw_prototype={1}' -f $dispVisible, $hwIsPrototype) }
    } catch { Add-Fail ('display-mgmt 配对断言异常: ' + $_.Exception.Message) }
    # Intel WiFi Murocapi 断言条件化（mods 仅 onlyIfDirExists；非 Intel 网卡机不应失败）
    $intelDir = 'C:\Program Files\Intel\WiFi\bin'
    $intelFile = Join-Path $intelDir 'MurocApi.dll'
    if (Test-Path -LiteralPath $intelFile) {
        $hI = Get-Sha256 $intelFile
        $result['DesignMurocapiIntelSha'] = $hI
        $expectI = '78342F3F52EE1B5E5A91E134BC594FC100394F365B128053DAA45495EA82A7C2'
        if ($script:DesignOverrides -and $script:DesignOverrides.ContainsKey('MurocApi.dll')) { $expectI = [string]$script:DesignOverrides['MurocApi.dll'] }
        if ($hI -ne $expectI) { Add-Fail ('murocapi(Intel) 设计版 hash 不匹配: ' + $hI + '（期望 ' + $expectI + '）'); $ok = $false }
        else { Log ('murocapi(Intel) 断言 PASS: ' + $hI) }
    } elseif (Test-Path -LiteralPath $intelDir) {
        Log ('存在 Intel WiFi 目录但无 MurocApi.dll：按条件跳过 murocapi(Intel) 断言（非 Intel 网卡/无该文件）') 'WARN'
    } else {
        Log '非 Intel WiFi 机器（无 C:\Program Files\Intel\WiFi\bin）：跳过 murocapi(Intel) 断言'
    }
    $cfg = Join-Path $pcDir 'HwMdcUI.exe.config'
    if (Test-Path -LiteralPath $cfg) {
        $ct = [IO.File]::ReadAllText($cfg, [Text.Encoding]::UTF8)
        $idMod = ($ct -match 'HwPcModIdentity')
        $result['DesignIdentityConfigModule'] = $idMod
        if (-not $idMod) { Add-Fail 'HwMdcUI.exe.config 缺少 HwPcModIdentity 模块行'; $ok = $false }
        if ($ct -notmatch 'HwMdcMod\.dll') { Add-Warn 'HwMdcUI.exe.config 未包含 HwMdcMod 模块行（控制中心保活未启用）' }
        if ($ct -notmatch 'HwMdcAnimSafe\.dll') { Add-Warn 'HwMdcUI.exe.config 未包含 HwMdcAnimSafe 模块行（动画增强未启用）' }
    }
    $result['DesignCoreOk'] = $ok
    $result['CCExpected'] = '352x674'
    Log ('design_core={0}; version={1}; hwmdcmod={2}; hwsettings={3}; setting2={4}; operationhomepage={5}; murocapi_intel={6}; recorder={7}; welook={8}; identity_config_module={9}; display_paired={10}; cc_expected=352x674' -f $ok, $result.DesignCoreSha, $result.DesignHwMdcModSha, $result.DesignHwSettingsSha, $result.DesignSetting2Sha, $result.DesignOperationHomePageUISha, $(if ($result.DesignMurocapiIntelSha) { $result.DesignMurocapiIntelSha } else { 'skipped' }), $result.DesignRecorderSha, $result.DesignWeLookSha, $result.DesignIdentityConfigModule, $(if ($null -ne $result.DisplayMgmtPaired) { $result.DisplayMgmtPaired } else { 'n/a' }))
}


function Assert-UpdateLock {
    try {
        $pcDir = Get-PcManagerExeDir
        $statePath = Join-Path $env:ProgramData 'HwPcMod\update-lock\update-lock-state.json'
        if (-not (Test-Path -LiteralPath $statePath)) { throw 'Update preference state missing' }
        $state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($state.Status -ne 'applied' -or $state.NetworkPolicy -ne 'untouched' -or $state.InstallDir -ne $pcDir) { throw 'Update preference state inconsistent' }
        $common = Join-Path $pcDir 'config\commoncfg.xml'
        if ([IO.File]::ReadAllText($common) -notmatch '<AutoUpdate>\s*0\s*</AutoUpdate>') { throw 'AutoUpdate preference not applied' }
        $integrity = Join-Path $pcDir 'config\CheckFileIntergrity.xml'
        if (-not (Test-Path -LiteralPath $integrity) -or [IO.File]::ReadAllText($integrity) -notmatch '<FileAttributes') { throw 'Official integrity table missing' }
        $result['UpdateLockOk']=$true
        $result['UpdateLockDetail']=[ordered]@{ StateNetworkPolicy=[string]$state.NetworkPolicy; StateFileStatus=[string]$state.Status; AutoUpdateZeroObserved=$true; IntegrityTablePresent=$true }
    } catch { $result['UpdateLockOk']=$false; Add-Fail ('Update preference verification failed: '+$_.Exception.Message) }
}

function Assert-ComponentExpectations {
    # v3.1：通用「组件安装后逐文件断言」扩展点（v3.1.1 的 identity-v3/gapfix/recording 组件由构建期追加条目）。
    # 文件：mods\post-install-expectations.json
    # 结构：{ "schemaVersion":1, "entries":[ { "component":"identity-v3", "required":true,
    #          "path":"{PCM}\\version.dll" | "C:\\abs\\path", "sha256":"...", "bytes":123, "note":"..." } ] }
    $expPath = Join-Path (Join-Path $PackageDir 'mods') 'post-install-expectations.json'
    if (-not (Test-Path -LiteralPath $expPath)) {
        $result['ComponentExpectationsOk'] = $null
        Log '未提供 mods\post-install-expectations.json（跳过通用组件断言；v3.1.0-rc 为预期）' 'WARN'
        return
    }
    try {
        $pcDir = Get-PcManagerExeDir
        $obj = Get-Content -LiteralPath $expPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $items = @($obj.entries)
        $okCount = 0; $failItems = @(); $results = @()
        foreach ($e in $items) {
            $path = [string]$e.path
            if ($path -match '\{PCM\}') {
                if (-not $pcDir) { $failItems += ('{0}: 未找到 PCM 目录' -f $path); continue }
                $path = $path -replace '\{PCM\}', $pcDir
            }
            $required = [bool]$e.required
            $type = [string]$e.type
            if ($type -eq 'registry') {
                $regPath = [Environment]::ExpandEnvironmentVariables([string]$e.path)
                $regName = [string]$e.name
                $regExpect = [string]$e.value
                $item = [ordered]@{ Component = [string]$e.component; Type = 'registry'; Path = $regPath; Name = $regName; Required = $required; Ok = $false; Actual = $null; Expect = $regExpect }
                $cur = $null
                try { $cur = (Get-ItemProperty -Path $regPath -Name $regName -ErrorAction Stop).($regName) } catch { }
                $item.Actual = $cur
                $item.Ok = ($null -ne $cur) -and ([string]$cur -eq $regExpect)
                if ($item.Ok) { $okCount++ } elseif ($required) { $failItems += ('{0}: 注册表 {1}\{2} = {3}（期望 {4}）' -f [string]$e.component, $regPath, $regName, $cur, $regExpect) }
                else { Add-Warn ('组件断言（可选，非阻断）: {0}: 注册表 {1}\{2} = {3}（期望 {4}；官方首启可能重置）' -f [string]$e.component, $regPath, $regName, $cur, $regExpect) }
                $results += $item
                continue
            }
            $path = [Environment]::ExpandEnvironmentVariables($path)
            $item = [ordered]@{ Component = [string]$e.component; Path = $path; Required = $required; Ok = $false; Actual = $null; Expect = [string]$e.sha256 }
            if (-not (Test-Path -LiteralPath $path)) {
                $item.Ok = $false
                if ($required) { $failItems += ('{0}: 缺失 {1}' -f [string]$e.component, $path) }
            } else {
                $h = Get-Sha256 $path
                $item.Actual = $h
                $expect = ([string]$e.sha256).ToUpperInvariant()
                $item.Ok = [string]::IsNullOrWhiteSpace($expect) -or ($h -eq $expect)
                if ($item.Ok) { $okCount++ } elseif ($required) { $failItems += ('{0}: hash 不符 {1} != {2}' -f [string]$e.component, $h, $expect) }
                else { Add-Warn ('组件断言（可选，非阻断）: {0}: hash 不符 {1} != {2}' -f [string]$e.component, $h, $expect) }
            }
            $results += $item
        }
        $result['ComponentExpectations'] = @($results)
        $result['ComponentExpectationsOk'] = (@($failItems).Count -eq 0)
        Log ('component_expectations: total={0}, ok={1}, fail={2}' -f @($items).Count, $okCount, @($failItems).Count)
        foreach ($f in @($failItems)) { Add-Fail ('组件断言失败: ' + $f) }
    } catch {
        $result['ComponentExpectationsOk'] = $false
        Add-Fail ('读取/执行组件断言失败: ' + $_.Exception.Message)
    }
}

function Assert-CloudEndpoints {
    function Test-CloudLocalName([string]$Name) {
        $n=($Name -replace '^\[|\]$','').TrimEnd('.').ToLowerInvariant()
        if ($n -eq 'localhost') { return $true }
        $ip=$null
        if ([Net.IPAddress]::TryParse($n,[ref]$ip)) {
            if ($ip.IsIPv4MappedToIPv6) { $ip=$ip.MapToIPv4() }
            return [Net.IPAddress]::IsLoopback($ip) -or $ip.Equals([Net.IPAddress]::Any) -or $ip.Equals([Net.IPAddress]::IPv6Any)
        }
        return $false
    }
    function Test-CloudTls([string]$Name,[string]$Address,[int]$Port) {
        $tcp=New-Object Net.Sockets.TcpClient
        $ssl=$null; $wait=$null
        try {
            $ar=$tcp.BeginConnect($Address,$Port,$null,$null); $wait=$ar.AsyncWaitHandle
            if (-not $wait.WaitOne(2500)) { return 'Unknown' }
            $tcp.EndConnect($ar)
            $ssl=New-Object Net.Security.SslStream($tcp.GetStream(),$false)
            $ar=$ssl.BeginAuthenticateAsClient($Name,$null,$null)
            $wait.Close(); $wait=$ar.AsyncWaitHandle
            if (-not $wait.WaitOne(2500)) { return 'Unknown' }
            $ssl.EndAuthenticateAsClient($ar)
            if ($ssl.IsAuthenticated -and $ssl.IsEncrypted) { return 'Pass' }
            return 'Unknown'
        } catch { return 'Unknown' } finally { if ($wait) { $wait.Close() }; if ($ssl) { $ssl.Dispose() }; $tcp.Close() }
    }
    function Read-CloudText([string]$Path) {
        $bytes=[IO.File]::ReadAllBytes($Path)
        $start=if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 3 } else { 0 }
        return [Text.Encoding]::UTF8.GetString($bytes,$start,$bytes.Length-$start)
    }
    function Get-CloudNode([string]$Text,[string]$Name) {
        $m=[regex]::Match($Text,'(?s)<'+[regex]::Escape($Name)+'>\s*(.*?)\s*</'+[regex]::Escape($Name)+'>')
        if ($m.Success) { return $m.Groups[1].Value.Trim() }
        return $null
    }
    function Get-CloudHota([string]$Text) {
        $m=[regex]::Matches($Text,'(?s)<url\s+id="hota"\s*>.*?</url>')
        if ($m.Count -ne 1) { return $null }
        return $m[0].Value
    }
    function Get-CloudAttr([string]$Block,[string]$Name) {
        $m=[regex]::Match($Block,'(?s)<'+[regex]::Escape($Name)+'\b[^>]*?\bvalue="([^"]*)"')
        if ($m.Success) { return $m.Groups[1].Value }
        return $null
    }
    function Get-LegacyHostsFindings([string]$Text) {
        # Independent of the configured endpoints: old fastfail markers / known update-domain mappings.
        $legacyDomains=@('updatesaas.platform.dbankcloud.com','update.hicloud.com','update.dbankcdn.com','updatessl.dbankcdn.com')
        $markers=@([regex]::Matches($Text,'(?m)^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)'))
        $mapped=@()
        foreach ($line in @($Text -split "`r?`n")) {
            $plain=($line -replace '#.*$','').Trim()
            if (-not $plain) { continue }
            $fields=@($plain -split '\s+')
            if ($fields.Count -lt 2) { continue }
            $ip=$null
            if (-not [Net.IPAddress]::TryParse($fields[0],[ref]$ip)) { continue }
            if (-not (Test-CloudLocalName $fields[0])) { continue }
            foreach ($alias in @($fields[1..($fields.Count-1)])) {
                $a=$alias.TrimEnd('.').ToLowerInvariant()
                if ($legacyDomains -notcontains $a) { continue }
                if (-not (@($mapped | Where-Object { $_.Domain -eq $a }).Count)) { $mapped += [pscustomobject]@{ Domain=$a; Address=$fields[0] } }
            }
        }
        return [pscustomobject]@{ MarkerCount=@($markers).Count; Mapped=@($mapped) }
    }
    $d=[ordered]@{ Status='Unknown'; CloudVerified=$false; Scope='Configured endpoints + known legacy update domains; DNS and bounded direct TLS only; not account/service acceptance'; Hosts=@(); LegacyHosts=[ordered]@{MarkerCount=0;Mapped=@()}; Xml=@(); Dns=@(); Tls=@(); Proxy=[ordered]@{} }
    $result['CloudVerified']=$false
    $blocked=@(); $unknown=@(); $domains=@(); $tlsTargets=@(); $endpoints=@()
    foreach ($scope in @('HKCU','HKLM')) {
        try {
            $p=Get-ItemProperty -LiteralPath ($scope+':\Software\Microsoft\Windows\CurrentVersion\Internet Settings') -ErrorAction Stop
            $d.Proxy[$scope]=[ordered]@{ Status='Observed'; Enabled=([int]$p.ProxyEnable -eq 1); ServerConfigured=(-not [string]::IsNullOrWhiteSpace([string]$p.ProxyServer)); PacConfigured=(-not [string]::IsNullOrWhiteSpace([string]$p.AutoConfigURL)); AutoDetect=$p.AutoDetect }
        } catch { $d.Proxy[$scope]=@{ Status='Unknown' } }
    }
    try {
        $p=Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' -Name WinHttpSettings -ErrorAction Stop
        $bytes=[byte[]]$p.WinHttpSettings
        if ($bytes.Length -ge 12) {
            $flags=[BitConverter]::ToUInt32($bytes,8)
            $d.Proxy['WinHTTP']=@{ Status='Observed'; DirectAllowed=[bool]($flags -band 1); ProxyConfigured=[bool]($flags -band 2); AutoConfig=[bool]($flags -band 4); AutoDetect=[bool]($flags -band 8); SettingsBytes=$bytes.Length }
        } else { $d.Proxy['WinHTTP']=@{ Status='Unknown'; SettingsPresent=($null -ne $p.WinHttpSettings) } }
    } catch { $d.Proxy['WinHTTP']=@{ Status='Unknown' } }
    $pcDir=Get-PcManagerExeDir
    if ($pcDir) {
        $common=Join-Path $pcDir 'config\commoncfg.xml'
        try {
            $text=Read-CloudText $common
            $v=Get-CloudNode $text 'BLHicenterHostURL'
            if ($null -eq $v) { throw 'BLHicenterHostURL missing' }
            $endpoints += [pscustomobject]@{ Source='commoncfg'; Name='BLHicenterHostURL'; Value=$v }
            $d.Xml += @{ Path=$common; Status='Observed'; Node='BLHicenterHostURL' }
        } catch { $d.Xml += @{ Path=$common; Status='Unknown' }; $unknown += 'xml:commoncfg' }
        $urls=Join-Path $pcDir 'config\product_adapter\urls_config.xml'
        try {
            $text=Read-CloudText $urls
            $block=Get-CloudHota $text
            if (-not $block) { throw 'hota block missing' }
            foreach ($a in @('http_hota_host','http_hota_port_host','http_diagnose_analysis_host','https_hota_host')) {
                $v=Get-CloudAttr $block $a
                if ($v) { $endpoints += [pscustomobject]@{ Source='urls_config'; Name=$a; Value=$v } }
            }
            $d.Xml += @{ Path=$urls; Status='Observed'; Node='url[@id=hota]' }
        } catch { $d.Xml += @{ Path=$urls; Status='Unknown' }; $unknown += 'xml:urls_config' }
        # known legacy update domains must stay probeable even if a config block is unreadable
        foreach ($ld in @('updatesaas.platform.dbankcloud.com','update.hicloud.com','update.dbankcdn.com','updatessl.dbankcdn.com')) {
            if (-not $pcDir) { break }
            if (-not (@($endpoints | Where-Object { $_.Value -match [regex]::Escape($ld) }).Count)) {
                $endpoints += [pscustomobject]@{ Source='known-legacy-domain'; Name=$ld; Value=('https://'+$ld+'/') }
            }
        }
    } else { $unknown += 'xml:no-pcm-dir' }
    foreach ($e in @($endpoints)) {
        $u=$null
        if (-not [Uri]::TryCreate($e.Value,[UriKind]::Absolute,[ref]$u) -or $u.Scheme -notin @('http','https')) { $unknown += ('url:'+$e.Name); continue }
        if (Test-CloudLocalName $u.Host) { $blocked += ('xml:'+$e.Name); continue }
        $domains += $u.DnsSafeHost.ToLowerInvariant()
        if ($u.Scheme -eq 'https' -and -not $u.UserInfo) { $tlsTargets += [pscustomobject]@{ Name=$u.DnsSafeHost; Port=$u.Port } }
    }
    $domains=@($domains | Select-Object -Unique)
    $sysRoot = if ($script:TestSystemRoot) { [string]$script:TestSystemRoot } else { $env:SystemRoot }
    $hosts=Join-Path $sysRoot 'System32\drivers\etc\hosts'
    $hostsText=$null
    try {
        $hostsText=[IO.File]::ReadAllText($hosts)
        $legacy=Get-LegacyHostsFindings $hostsText
        $d.LegacyHosts=[ordered]@{ MarkerCount=[int]$legacy.MarkerCount; Mapped=@($legacy.Mapped) }
        if ($legacy.MarkerCount -gt 0) { $blocked += 'hosts:legacy-marker' }
        foreach ($map in @($legacy.Mapped)) { $blocked += ('hosts:legacy:'+$map.Domain); $d.Hosts += @{ Domain=$map.Domain; Address=$map.Address; Local=$true; Legacy=$true } }
        foreach ($line in @($hostsText -split "`r?`n")) {
            $fields=@(($line -replace '#.*$','').Trim() -split '\s+')
            if ($fields.Count -lt 2) { continue }
            $ip=$null; if (-not [Net.IPAddress]::TryParse($fields[0],[ref]$ip)) { continue }
            foreach ($alias in $fields[1..($fields.Count-1)]) {
                $alias=$alias.TrimEnd('.').ToLowerInvariant()
                if ($domains -notcontains $alias) { continue }
                $isLocal=Test-CloudLocalName $fields[0]
                if (-not (@($d.Hosts | Where-Object { $_.Domain -eq $alias }).Count)) { $d.Hosts += @{ Domain=$alias; Address=$fields[0]; Local=$isLocal } }
                if ($isLocal -and -not ($blocked -contains ('hosts:'+$alias))) { $blocked += ('hosts:'+$alias) }
            }
        }
        $result['HostsClean']=(@($d.Hosts | Where-Object { $_.Local }).Count -eq 0) -and ([int]$legacy.MarkerCount -eq 0)
    } catch { $result['HostsClean']=$false; $unknown += 'hosts-read' }
    if ($domains.Count -gt 12) { $unknown += 'dns-coverage-limited' }
    $addresses=@{}
    foreach ($name in @($domains | Select-Object -First 12)) {
        $ips=@(); $dnsStatus='Pass'
        foreach ($type in @('A','AAAA')) {
            try { $ips += @(Resolve-DnsName -Name $name -Type $type -QuickTimeout -ErrorAction Stop | Where-Object { $_.IPAddress } | ForEach-Object { [string]$_.IPAddress }) }
            catch { $dnsStatus='Unknown' }
        }
        $ips=@($ips | Select-Object -Unique)
        if (-not $ips.Count) { $dnsStatus='Unknown' }
        foreach ($ip in $ips) { if (Test-CloudLocalName $ip) { $dnsStatus='Blocked'; $blocked += ('dns:'+$name) } }
        $d.Dns += @{ Domain=$name; Status=$dnsStatus; Addresses=$ips }
        if ($dnsStatus -eq 'Unknown') { $unknown += ('dns:'+$name) }
        if ($dnsStatus -eq 'Pass') { $addresses[$name]=$ips[0] }
    }
    $uniqueTargets=@($tlsTargets | Sort-Object Name,Port -Unique)
    $targets=@($uniqueTargets | Select-Object -First 4)
    if (-not $targets.Count -or $uniqueTargets.Count -gt 4) { $unknown += 'tls-coverage-unverified' }
    foreach ($t in $targets) {
        $status='Unknown'
        if ($addresses.ContainsKey($t.Name) -and -not $blocked.Count) {
            if ($script:CloudTlsProbe) { $status = & $script:CloudTlsProbe $t.Name $addresses[$t.Name] $t.Port }
            else { $status=Test-CloudTls $t.Name $addresses[$t.Name] $t.Port }
        }
        $d.Tls += @{ Domain=$t.Name; Port=$t.Port; Status=$status; Route='Direct; user proxy unchanged' }
        if ($status -ne 'Pass') { $unknown += ('tls:'+$t.Name) }
    }
    if ($blocked.Count) {
        $onlyHosts=(@($blocked | Where-Object { $_ -like 'hosts:*' }).Count -eq $blocked.Count)
        $rebootFile = if ($script:TestRebootMarker) { [string]$script:TestRebootMarker } else { 'C:\ProgramData\HwPcMod\REBOOT-REQUIRED-NETWORK.txt' }
        if ($onlyHosts -and (Test-Path -LiteralPath $rebootFile)) {
            $d.Status='Unknown'
            $result['RebootRequired']=$true
            $unknown += 'hosts-reboot-pending'
            Add-Warn ('旧 hosts 替换已排入重启队列，需重启后恢复云通道: '+(@($blocked | Select-Object -Unique) -join ', '))
        } else {
            $d.Status='Blocked'
            Add-Fail ('确认本地云通道阻断：'+(@($blocked | Select-Object -Unique) -join ', '))
        }
    } elseif ($unknown.Count) {
        Add-Warn '云验收 Unknown：DNS/TLS/配置证据暂不可用或覆盖不完整；安装状态与云验收分开，不能声明网络正常'
    } else {
        $d.Status='Pass'; $d.CloudVerified=$true
        Log '已验证配置端点的 DNS/TLS 探测通过（不代表账号登录或全部云业务验收）'
    }
    $d['UnknownReasons']=@($unknown | Select-Object -Unique)
    $result['CloudDiagnostics']=$d
    $result['CloudVerified']=[bool]$d.CloudVerified
}

function Start-PatchedPcManager {
    $pcDir = Get-PcManagerExeDir
    if (-not $pcDir) { Add-Warn '未找到 PCManager.exe，跳过首次启动；请从快捷方式启动'; return }
    $exe = Join-Path $pcDir 'PCManager.exe'
    $ver = Join-Path $pcDir 'version.dll'
    if (Test-Path -LiteralPath $ver) { Log ('已打补丁 version.dll sha256=' + (Get-Sha256 $ver)) } else { Add-Warn '未找到 patched version.dll，首次启动可能仍显示不兼容' }
    Stop-ResidualHuaweiInstances
    try {
        Start-Process -FilePath $exe -WorkingDirectory $pcDir
        $procDeadline = (Get-Date).AddSeconds(5)
        $proc = @()
        $stableSince = $null
        while ((Get-Date) -lt $procDeadline) {
            $proc = @(Get-Process -Name PCManager -ErrorAction SilentlyContinue)
            if ($proc.Count -gt 0) {
                if ($null -eq $stableSince) { $stableSince = Get-Date }
                if (((Get-Date) - $stableSince).TotalMilliseconds -ge 500) { break }
            } else { $stableSince = $null }
            Start-Sleep -Milliseconds 100
        }
        if ($proc.Count -gt 0) {
            $firstPid = ($proc | Select-Object -First 1).Id
            try { $ws = New-Object -ComObject WScript.Shell; $null = $ws.AppActivate($firstPid) } catch { }
            $result['FirstRunAgreementNote'] = '首次打开 PCManager 会弹官方用户协议，点同意一次即可；不影响功能'
            Log ('已启动已打补丁 PCManager PID={0}（首次会弹官方用户协议，点同意一次）' -f $firstPid)
        }
        else { Add-Warn 'PCManager 启动后未检测到进程；请在开始菜单/桌面打开电脑管家' }
    } catch { Add-Warn ('启动 PCManager 失败: ' + $_.Exception.Message) }
}


# ===== FINAL-19：MBAInstallPre in-place watcher（替代 IFEO；不写注册表/BIOS） =====
function Start-MbaInstallPreWatcher {
    $watch = Join-Path (Join-Path $PSScriptRoot 'compat') 'watch-mbainstallpre.ps1'
    if (-not (Test-Path -LiteralPath $watch)) { Add-Warn ('缺少 MBAInstallPre watcher: ' + $watch); return $null }
    $stop = Join-Path $stateDir 'mba-watch.stop'
    Remove-Item -LiteralPath $stop -Force -ErrorAction SilentlyContinue
    try {
        $wa = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $watch, '-StopFile', $stop)
        $p = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $wa -WindowStyle Hidden -PassThru
        Log ('已启动 MBAInstallPre in-place watcher PID={0}（100ms 轮询，不写注册表）' -f $p.Id)
        return $p
    } catch { Add-Warn ('启动 MBAInstallPre watcher 失败: ' + $_.Exception.Message); return $null }
}
function Stop-MbaInstallPreWatcher {
    param($Watcher)
    if (-not $Watcher) { return 0 }
    $stop = Join-Path $stateDir 'mba-watch.stop'
    try { [IO.File]::WriteAllText($stop, 'stop', (New-Object System.Text.UTF8Encoding($false))) } catch { }
    for ($i = 0; $i -lt 80; $i++) { Start-Sleep -Milliseconds 50; if (-not (Get-Process -Id $Watcher.Id -ErrorAction SilentlyContinue)) { break } }
    Get-Process -Id $Watcher.Id -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $stop -Force -ErrorAction SilentlyContinue
    $count = 0
    $log = 'C:\ProgramData\HwPcMod\compat\watch-mbainstallpre.log'
    if (Test-Path -LiteralPath $log) {
        try {
            $line = @(Get-Content -LiteralPath $log -Encoding UTF8 | Where-Object { $_ -match 'SUMMARY patched=(\d+)' } | Select-Object -Last 1)[0]
            if ($line -and $line -match 'SUMMARY patched=(\d+)') { $count = [int]$Matches[1] }
        } catch { }
    }
    Log ('已停止 MBAInstallPre watcher，patched={0}' -f $count)
    return $count
}
function Remove-LegacyBiosSpoof {
    try { Unregister-ScheduledTask -TaskName 'HwPcMod-BiosSpoof' -Confirm:$false -ErrorAction SilentlyContinue | Out-Null } catch { }
    try { Remove-Item -LiteralPath 'C:\ProgramData\HwPcMod\no-bios' -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    $result['HwPcModBiosSpoofTask'] = $false
    $result['BiosRegistryUntouched'] = $true
    Log 'FINAL-19：已清理旧 HwPcMod-BiosSpoof 任务/ProgramData\\HwPcMod\\no-bios；不写 BIOS/主板注册表'
}

# ===== FINAL-15：安装结束重启 HwMdcUI，确保 HwMdcMod 模块重新加载（专业色彩瓦片） =====
function Test-HwMdcModLoadedInLog {
    $roots = @(
        (Join-Path $env:LOCALAPPDATA 'PCManager'),
        'C:\ProgramData\Huawei'
    )
    $cut = (Get-Date).AddMinutes(-10)
    foreach ($r in $roots) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        try {
            $files = @(Get-ChildItem -LiteralPath $r -Recurse -File -Include '*.log','*.txt' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $cut -and $_.Length -lt 50MB -and $_.Name -match '(?i)HwMdcUI|HwMdcMod' })
            if ($files.Count -eq 0) {
                $files = @(Get-ChildItem -LiteralPath $r -Recurse -File -Include '*.log','*.txt' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $cut -and $_.Length -lt 50MB })
            }
            foreach ($f in $files) {
                try { if (Select-String -LiteralPath $f.FullName -Pattern 'MOD_COLOR_TOOL' -Quiet -ErrorAction SilentlyContinue) { return $true } } catch { }
            }
        } catch { }
    }
    return $false
}
function Restart-HwMdcUIForFirstRun {
    $pcDir = Get-PcManagerExeDir
    $ui = if ($pcDir) { Join-Path $pcDir 'HwMdcUI.exe' } else { $null }
    $restarted = $false
    if (-not $ui -or -not (Test-Path -LiteralPath $ui)) { Add-Warn ('未找到 HwMdcUI.exe，跳过重启: ' + $ui); $result['HwMdcUIRestarted'] = $false; return }
    try {
        foreach ($p in @(Get-Process -Name HwMdcUI -ErrorAction SilentlyContinue)) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { } }
        $stopDeadline = (Get-Date).AddSeconds(2)
        while ((Get-Date) -lt $stopDeadline -and @(Get-Process -Name HwMdcUI -ErrorAction SilentlyContinue).Count -gt 0) { Start-Sleep -Milliseconds 100 }
        try { Start-Process -FilePath $ui -ArgumentList 'run' -WorkingDirectory $pcDir -WindowStyle Hidden } catch { Add-Warn ('启动 HwMdcUI run 失败: ' + $_.Exception.Message) }
        $uiDeadline = (Get-Date).AddSeconds(8)
        while ((Get-Date) -lt $uiDeadline) {
            if (@(Get-Process -Name HwMdcUI -ErrorAction SilentlyContinue).Count -gt 0) { break }
            Start-Sleep -Milliseconds 100
        }
        $restarted = [bool](Get-Process -Name HwMdcUI -ErrorAction SilentlyContinue)
        Log ('HwMdcUI 已重启以加载 HwMdcMod: {0}' -f $restarted)
    } catch { Add-Warn ('重启 HwMdcUI 异常: ' + $_.Exception.Message) }
    $result['HwMdcUIRestarted'] = $restarted
    $loaded = Test-HwMdcModLoadedInLog
    $result['HwMdcModLoaded'] = $loaded
    Log ('HwMdcMod 加载检查（MOD_COLOR_TOOL）: {0}' -f $loaded)
}


# ===== FINAL-16/49：官方组件完整性断言（PCOptimization；防 watchdog 杀安装引擎导致缺组件） =====
# FINAL-49：改为“等待文件数稳定”（官方嵌套组件安装器可能在主安装器返回后继续写文件），
#           并返回结构化结果供三层兜底逻辑判定；缺 netconf.dat 时从 payload extras 补回。
function Assert-PcOptimizationComponents {
    param([int]$DeadlineSeconds = 60)
    $script:PcOptAttempts = [int]$script:PcOptAttempts + 1
    $r = [ordered]@{ Ok = $false; Center = $false; Netconf = $false; Files = 0; NetconfRestored = $false; Dir = ''; Attempt = [int]$script:PcOptAttempts }
    $pcDir = Get-PcManagerExeDir
    if (-not $pcDir) { Add-Warn '未找到 PCManager 目录，无法校验 PCOptimization 组件'; return [pscustomobject]$r }
    $optDir = Join-Path $pcDir 'components\PCOptimization'
    $center = Join-Path $optDir 'PcOptimizationCenter.exe'
    $netconf = Join-Path $optDir 'vendor\360SafeOptSDK\deepscan\netconf.dat'
    $r.Dir = $optDir
    # FINAL-35：287 常见于缺 netconf.dat；先补回再等待，避免无谓地等满整个超时。
    $netconfRestored = $false
    if (-not (Test-Path -LiteralPath $netconf)) {
        $cand = Join-Path (Join-Path $PackageDir 'extras') 'netconf.dat'
        if (Test-Path -LiteralPath $cand) {
            try { Ensure-Dir (Split-Path $netconf -Parent) | Out-Null; Copy-Item -LiteralPath $cand -Destination $netconf -Force; $netconfRestored = $true; Log ('已从 payload extras 补回 netconf.dat: ' + $netconf) }
            catch { Add-Warn ('补回 netconf.dat 失败: ' + $_.Exception.Message) }
        } else { Add-Warn ('缺 netconf.dat 且 payload extras 不存在: ' + $cand) }
    }
    $deadline = (Get-Date).AddSeconds([math]::Max(10, $DeadlineSeconds))
    $lastCount = -1
    $stable = 0
    $lastProgressAt = (Get-Date).AddSeconds(-10)
    while ((Get-Date) -lt $deadline) {
        $cnt = @(Get-ChildItem -LiteralPath $optDir -Recurse -File -ErrorAction SilentlyContinue).Count
        if ($cnt -eq $lastCount) { $stable++ } else { $stable = 0; $lastCount = $cnt }
        $hasCenterNow = Test-Path -LiteralPath $center
        if ($hasCenterNow -and $cnt -ge 288 -and $stable -ge 1) { break }
        if ($stable -ge 2 -and -not $hasCenterNow) { break }
        if (((Get-Date) - $lastProgressAt).TotalSeconds -ge 4) {
            Set-InstallProgress 'pcoptimization' 50 ('正在完成电脑优化组件（{0}/288 个文件）…' -f $cnt)
            $lastProgressAt = Get-Date
        }
        Start-Sleep -Milliseconds 1500
    }
    $files = @(Get-ChildItem -LiteralPath $optDir -Recurse -File -ErrorAction SilentlyContinue)
    $hasCenter = Test-Path -LiteralPath $center
    $hasNetconf = Test-Path -LiteralPath $netconf
    $r.Center = $hasCenter; $r.Netconf = $hasNetconf; $r.Files = $files.Count; $r.NetconfRestored = $netconfRestored
    $result['PcOptimizationFiles'] = $files.Count
    $result['PcOptimizationCenter'] = $hasCenter
    $result['PcOptimizationNetconf'] = $hasNetconf
    $result['PcOptimizationNetconfRestored'] = $netconfRestored
    Log ('PCOptimization 组件（第 {0} 次检查）: center={1} netconf={2} files={3} path={4}' -f [int]$r.Attempt, $hasCenter, $hasNetconf, $files.Count, $optDir)
    if ($hasCenter -and $files.Count -ge 288) {
        Log ('PC优化组件完整性 PASS：{0} 文件 + PcOptimizationCenter.exe' -f $files.Count)
        $r.Ok = $true
        return [pscustomobject]$r
    }
    Add-Warn ('PCOptimization 组件不完整: center={0} netconf={1} files={2}（目标 288）' -f $hasCenter, $hasNetconf, $files.Count)
    return [pscustomobject]$r
}
function Stop-PostInstallUiResidue {
    # 官方安装器返回后再杀；安装期间绝不 kill（避免中断 PCOptimization/组件安装）
    foreach ($n in @('PCManager','PCManagerTray','OobeMain','MessageCenterUI')) {
        foreach ($p in @(Get-Process -Name $n -ErrorAction SilentlyContinue)) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { } }
    }
    Start-Sleep -Milliseconds 800
}


# ===== FINAL-18：官方安装器返回后恢复被 wrapper 覆盖的 MBAInstallPre.exe 为 original =====
function Restore-OriginalMbaInstallPreFiles {
    $pcDir = Get-PcManagerExeDir
    if (-not $pcDir) { return 0 }
    $origSrc = Join-Path (Join-Path $PSScriptRoot 'compat') 'MBAInstallPre.original.exe'
    if (-not (Test-Path -LiteralPath $origSrc)) { Add-Warn ('缺少 compat/MBAInstallPre.original.exe，无法恢复: ' + $origSrc); return 0 }
    $patchedHash = 'EA06EF285EEBD2606C27E0A1A15DF05BD14FE671C51DF7A6D6788758937F830A'
    $origHash = Get-Sha256 $origSrc
    $restored = 0
    $files = @(Get-ChildItem -LiteralPath $pcDir -Recurse -File -Filter 'MBAInstallPre.exe' -ErrorAction SilentlyContinue)
    foreach ($f in $files) {
        try {
            $h = Get-Sha256 $f.FullName
            if ($h -eq $patchedHash) {
                try { $f.IsReadOnly = $false } catch { }
                Copy-Item -LiteralPath $origSrc -Destination $f.FullName -Force
                $h2 = Get-Sha256 $f.FullName
                if ($h2 -eq $origHash) { $restored++; Log ('已恢复 original MBAInstallPre: ' + $f.FullName) }
                else { Add-Warn ('恢复后 hash 不匹配: ' + $f.FullName) }
            }
        } catch { Add-Warn ('恢复 MBAInstallPre 失败: ' + $f.FullName + ' - ' + $_.Exception.Message) }
    }
    try {
        Get-ChildItem -LiteralPath $pcDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'MBAInstallPre.*\.orig$' } | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
    } catch { }
    if ($restored -gt 0) { Log ('共恢复 original MBAInstallPre {0} 个文件' -f $restored) }
    return $restored
}

function Read-PayloadVerificationFile {
    param([string]$Path, [ref]$TotalWaitMs, [switch]$Manifest)

    $fileWaitMs = 0
    $nextDelay = 50
    while ($true) {
        try {
            $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            try {
                if ($Manifest) {
                    $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false, $true), $true)
                    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
                }
                $sha = [Security.Cryptography.SHA256]::Create()
                try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '') }
                finally { $sha.Dispose() }
            } finally { $stream.Dispose() }
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -isnot [IO.IOException] -or $cause.HResult -notin 0x80070020,0x80070021) { throw }
            # Give one file at most 1 second, and the whole verification at most 5
            # seconds of backoff. Hashing large files does not consume this budget.
            $delay = [Math]::Min($nextDelay, [Math]::Min(1000 - $fileWaitMs, 5000 - $TotalWaitMs.Value))
            if ($delay -le 0) { throw }
            $watch = [Diagnostics.Stopwatch]::StartNew()
            [Threading.Thread]::Sleep($delay)
            $watch.Stop()
            $sleptMs = [Math]::Max($delay, [int][Math]::Ceiling($watch.Elapsed.TotalMilliseconds))
            $fileWaitMs += $sleptMs
            $TotalWaitMs.Value += $sleptMs
            $nextDelay = [Math]::Min(250, 2 * $nextDelay)
        }
    }
}

function Test-PayloadIntegrity {
    $integrityFile = Join-Path $PackageDir 'payload-integrity.txt'
    $errors = [System.Collections.Generic.List[string]]::new()
    $checked = 0
    $totalWaitMs = 0
    try {
        $manifest = Read-PayloadVerificationFile $integrityFile ([ref]$totalWaitMs) -Manifest
    } catch {
        $cause = $_.Exception.GetBaseException()
        $code = $cause.HResult -band 65535
        $reason = if ($cause -is [IO.FileNotFoundException] -or $cause -is [IO.DirectoryNotFoundException]) {
            '缺少 payload-integrity.txt'
        } elseif ($cause -is [IO.IOException] -and $cause.HResult -in 0x80070020,0x80070021) {
            "文件仍被占用: payload-integrity.txt（Windows $code）"
        } else {
            "无法读取校验清单 payload-integrity.txt（错误 $code）"
        }
        return [pscustomobject]@{ Ok = $false; Errors = @($reason); Checked = 0 }
    }
    $lineNumber = 0
    foreach ($line in ($manifest -split '\r\n|\n|\r')) {
        $lineNumber++
        $t = ([string]$line).Trim()
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        if ($t -notmatch '^([0-9A-Fa-f]{64})  (.+)$') {
            $errors.Add("校验清单 payload-integrity.txt 第 $lineNumber 行格式不完整")
            break
        }
        $expect = $Matches[1].ToUpperInvariant()
        $rel = $Matches[2].Trim()
        if ($rel -match '^pcmanager\\') { continue }  # 保留原有的独立校验流程
        $full = Join-Path $PackageDir ($rel -replace '/', '\')
        $checked++
        try {
            $actual = Read-PayloadVerificationFile $full ([ref]$totalWaitMs)
        } catch {
            $cause = $_.Exception.GetBaseException()
            $code = $cause.HResult -band 65535
            if ($cause -is [IO.FileNotFoundException] -or $cause -is [IO.DirectoryNotFoundException]) {
                $errors.Add('缺失: ' + $rel)
            } elseif ($cause -is [IO.IOException] -and $cause.HResult -in 0x80070020,0x80070021) {
                $errors.Add('文件仍被占用: ' + $rel + '（Windows ' + $code + '）')
            } elseif ($cause -is [UnauthorizedAccessException]) {
                $errors.Add('读取权限不足: ' + $rel)
            } else {
                $errors.Add('读取失败: ' + $rel + '（错误 ' + $code + '）')
            }
            continue
        }
        if ($actual -ne $expect) {
            $errors.Add('hash 不符: ' + $rel + '（期望 ' + $expect.Substring(0, 12) + '… 实际 ' + $actual.Substring(0, 12) + '…）')
        }
    }
    if ($checked -eq 0 -and $errors.Count -eq 0) { $errors.Add('校验清单 payload-integrity.txt 没有可核对的文件') }
    return [pscustomobject]@{ Ok = ($errors.Count -eq 0); Errors = @($errors); Checked = $checked }
}
$integrity = Test-PayloadIntegrity
if (-not $integrity.Ok) {
    Write-Host ('ERROR: payload 完整性校验失败（提取损坏或旧文件残留），禁止进入 mods 阶段：') -ForegroundColor Red
    foreach ($e in @($integrity.Errors | Select-Object -First 20)) { Write-Host ('  - ' + $e) -ForegroundColor Red }
    exit 4
}
Write-Host ('payload 完整性校验 PASS：{0} 个文件 hash 一致（pcmanager 另行校验）' -f $integrity.Checked) -ForegroundColor Green

function Get-PcManagerProductRecords {
    $path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    foreach ($view in [Microsoft.Win32.RegistryView]::Registry64, [Microsoft.Win32.RegistryView]::Registry32) {
        $hive = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
        try {
            $uninstall = $hive.OpenSubKey($path, $false)
            if (!$uninstall) { continue }
            try {
                foreach ($name in $uninstall.GetSubKeyNames()) {
                    $canonical = $name -ieq 'PC Manager'
                    try { $key = $uninstall.OpenSubKey($name, $false) }
                    catch [Security.SecurityException] { if ($canonical) {throw}; continue }
                    catch [UnauthorizedAccessException] { if ($canonical) {throw}; continue }
                    if (!$key) { continue }
                    try {
                        $publisher = [string]$key.GetValue('Publisher','','DoNotExpandEnvironmentNames')
                        $display = [string]$key.GetValue('DisplayName','','DoNotExpandEnvironmentNames')
                        if (!$display -or $display -match '增强包|HwPcMod') { continue }
                        if ((!$canonical -or !$publisher) -and $display -notmatch 'PC ?Manager|Huawei.*PC|电脑管家') { continue }
                        $providerPath = if ($view -eq 'Registry32') { $path -replace '^SOFTWARE\\','SOFTWARE\WOW6432Node\' } else { $path }
                        $record = [ordered]@{KeyPath="Microsoft.PowerShell.Core\Registry::HKEY_LOCAL_MACHINE\$providerPath\$name"; Canonical=$canonical; DisplayName=$display; Publisher=$publisher}
                        foreach ($field in 'DisplayVersion','InstallLocation','DisplayIcon','UninstallString') {
                            $record[$field] = [string]$key.GetValue($field,'','DoNotExpandEnvironmentNames')
                        }
                        [pscustomobject]$record
                    } finally { $key.Dispose() }
                }
            } finally { $uninstall.Dispose() }
        } finally { $hive.Dispose() }
    }
}

function Assert-PcManagerPhysicalPath([string]$Path) {
    $part = $Path
    while ($part) {
        try {
            if ([IO.File]::GetAttributes($part) -band [IO.FileAttributes]::ReparsePoint) {
                throw ('电脑管家固定安装目录包含重定向位置：' + $part)
            }
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -isnot [IO.FileNotFoundException] -and $cause -isnot [IO.DirectoryNotFoundException]) { throw }
        }
        $part = [IO.Path]::GetDirectoryName($part)
    }
}

function Test-CurrentPcManagerMain([string]$Main) {
    # This signed C233 executable reports file version 11.0.0.0 under product version 14.0.7.310.
    $stream = [IO.File]::Open($Main,'Open','Read','Read')
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') } finally { $sha.Dispose() }
    } finally { $stream.Dispose() }
    return $digest -ceq 'EA66F722BD74C4784C463D06BE7769889C87A5761C166155FA212AF2DC51DC89'
}

function Resolve-PcManagerProductRecord([string]$Root, [object[]]$Records) {
    $vendor = '^(?:HUAWEI(?: DEVICE| TECHNOLOGIES| SOFTWARE TECHNOLOGIES)?(?: CO[., ]+LTD\.?)?|华为(?:技术|终端|软件技术)?(?:有限(?:责任)?公司)?)$'
    $candidates = @($Records | Where-Object {
        (!$_.Publisher -or $_.Publisher.Trim() -match $vendor) -and $_.DisplayVersion -match '^14\.0\.7\.'
    })
    if (!$candidates.Count) { return $null }
    if ($candidates.Count -eq 1) {
        # Retain the released single-registration contract verbatim, including custom paths and
        # incomplete installations. The original readiness check still decides whether to repair.
        return $candidates[0] | Select-Object DisplayName,DisplayVersion,UninstallString,InstallLocation,KeyPath
    }

    # Only ambiguous registrations need independent evidence. Registry strings are compared
    # as data. No registry-supplied path is passed to a filesystem API or launched here.
    if (!$Root) { $Root = Get-FixedPcManagerProductDirectory }
    $main = [IO.Path]::Combine($Root,'PCManager.exe')
    $uninstaller = [IO.Path]::Combine($Root,'UninstallGuide.exe')
    $removePattern = '^(?:"'+[regex]::Escape($uninstaller)+'"|'+[regex]::Escape($uninstaller)+')(?:\s.*)?$'
    $target = $null
    $claimedCurrent = $false
    $prior = $null
    foreach ($record in $candidates) {
        $where = ([string]$record.InstallLocation).Trim().Trim('"').TrimEnd('\')
        $icon = (([string]$record.DisplayIcon).Trim() -replace ',\s*0\s*$','').Trim().Trim('"')
        $remove = ([string]$record.UninstallString).Trim()
        if ($where -and $where -ine $Root) { throw '多个电脑管家的卸载登记指向不同安装目录。' }
        $pathMatches = $where -ieq $Root -or $icon -ieq $main -or $remove -match $removePattern
        if (!$where -and ($icon -or $remove) -and !$pathMatches) { throw '多个电脑管家登记的程序位置相互冲突。' }
        $ver = [version]'0.0'
        if (![version]::TryParse($record.DisplayVersion,[ref]$ver) -or $ver -gt [version]'14.0.7.310') {
            throw '多个电脑管家的版本登记相互冲突。'
        }
        if ($record.DisplayVersion -ceq '14.0.7.310') {
            $claimedCurrent = $true
            if ($pathMatches -and $record.Publisher -and (!$target -or $record.Canonical)) { $target = $record }
        } elseif (!$prior -or $ver -gt [version]$prior.DisplayVersion) {
            $prior = $record
        }
    }
    Assert-PcManagerPhysicalPath $main
    if ($target -and [IO.File]::Exists($main)) {
        if (!(Test-CurrentPcManagerMain $main)) { throw '电脑管家存在多个版本登记，当前文件未能证实 14.0.7.310。' }
    } elseif (!$claimedCurrent -or ![IO.File]::Exists($main)) {
        # Old registrations or a missing executable still follow the released repair path.
        $target = $prior
    } else {
        throw '多个电脑管家登记缺少可核实的原厂版本和路径。'
    }
    if (!$target) { return $null }
    [pscustomobject]@{
        DisplayName = $target.DisplayName; DisplayVersion = $target.DisplayVersion
        InstallLocation = $Root; UninstallString = $uninstaller; KeyPath = $target.KeyPath
    }
}

function Get-FixedPcManagerProductDirectory {
    if ([Environment]::Is64BitProcess) {
        $programFiles = [Environment]::GetFolderPath('ProgramFiles')
    } else {
        $hive = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine','Registry64')
        try {
            $key = $hive.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion',$false)
            try { $programFiles = [string]$key.GetValue('ProgramFilesDir') } finally { $key.Dispose() }
        } finally { $hive.Dispose() }
    }
    if ($programFiles -notmatch '^[A-Z]:\\') { throw '无法确认 Windows 的程序文件目录。' }
    return [IO.Path]::Combine($programFiles,'Huawei','PCManager')
}

function Get-InstalledPcManagerInfo {
    Resolve-PcManagerProductRecord '' @(Get-PcManagerProductRecords)
}
function Get-PcManagerExeDir {
    if ($script:PcManagerDirOverride -and (Test-Path -LiteralPath (Join-Path $script:PcManagerDirOverride 'PCManager.exe'))) { return $script:PcManagerDirOverride }
    try {
        $info = Get-InstalledPcManagerInfo
        if ($info -and -not [string]::IsNullOrWhiteSpace([string]$info.InstallLocation)) {
            $il = [System.IO.Path]::GetFullPath([string]$info.InstallLocation).TrimEnd('\')
            if (Test-Path -LiteralPath (Join-Path $il 'PCManager.exe')) { return $il }
        }
    } catch { }
    foreach ($c in @((Join-Path $env:ProgramFiles 'Huawei\PCManager'), (Join-Path ${env:ProgramFiles(x86)} 'Huawei\PCManager'), 'C:\Program Files\Huawei\PCManager')) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'PCManager.exe'))) { return $c }
    }
    return $null
}

if ((-not $DryRun) -and (-not (Test-Admin))) {
    if ($NoElevate) { Write-Host 'ERROR: 需要管理员权限（-NoElevate 已指定）'; exit 5 }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-PackageDir', ('"' + $PackageDir + '"'), '-Preset', $Preset, '-KillUpdateLevel', $KillUpdateLevel, '-InstallMode', $InstallMode)
    if ($PcManagerDir) { $argList += @('-PcManagerDir', ('"' + $PcManagerDir + '"')) }
    if ($ExcludeNoBios) { $argList += '-ExcludeNoBios' }
    if ($NoPopUpBlocking) { $argList += '-NoPopUpBlocking' }
    if ($NoSound) { $argList += '-NoSound' }
    if ($Restart) { $argList += '-Restart' }
    if ($AllowIncompletePcOptimization) { $argList += '-AllowIncompletePcOptimization' }
    if ($BackupRoot) { $argList += @('-BackupRoot', ('"' + $BackupRoot + '"')) }
    if ($Yes) { $argList += '-Yes' }
    Write-Host 'Installer v2 需要管理员权限，正在静默提权...' -ForegroundColor Cyan
    $p = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList ($argList -join ' ') -Verb RunAs -Wait -PassThru
    exit $p.ExitCode
}

if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    $BackupRoot = if (Test-Path -LiteralPath 'D:\') { 'D:\PCManagerBackup\mod-installer' } else { 'C:\ProgramData\HwPcMod\backup\mod-installer' }
}
$BackupRoot = [System.IO.Path]::GetFullPath($BackupRoot).TrimEnd('\')
$stateDir = Join-Path $BackupRoot $ts
$script:InstallStart = Get-Date
$script:PhaseTimings = [ordered]@{}
$script:PhaseMark = Get-Date
function Mark-Phase {
    param([string]$Name)
    try {
        $now = Get-Date
        $sec = [math]::Round(($now - $script:PhaseMark).TotalSeconds, 2)
        $script:PhaseTimings[[string]$Name] = $sec
        $script:PhaseMark = $now
        Log ('phase_timing {0}={1}s' -f $Name, $sec)
    } catch { }
}
# ===== 进度文件：给独立进度窗口读取，避免 Inno 在等待期间显示“未响应” =====
$script:ProgressFile = Join-Path $env:ProgramData 'HwPcMod\install-progress.txt'
function Set-InstallProgress {
    param([string]$Phase, [int]$Percent, [string]$Message)
    try {
        $dir = Split-Path -Parent $script:ProgressFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
        $text = 'Phase=' + $Phase + "`r`n" + 'Percent=' + [int]$Percent + "`r`n" +
            'Message=' + (([string]$Message) -replace '[\r\n]+', ' ').Trim() + "`r`n" +
            'UpdatedAt=' + (Get-Date).ToString('o') + "`r`n"
        [IO.File]::WriteAllText($script:ProgressFile, $text, (New-Object Text.UTF8Encoding($false)))
    } catch { }
}
$result = [ordered]@{
    Kind = 'installer-v2-install'; Timestamp = (Get-Date).ToString('o'); DryRun = [bool]$DryRun
    PackageDir = $PackageDir; Preset = $Preset; KillUpdateLevel = $KillUpdateLevel
    InstallMode = $InstallMode; InstallKind = 'unknown'
    PcManagerInstalledByUs = $false; PcManagerVersionBefore = $null; PcManagerVersionAfter = $null
    PcManagerDir = $null; PcManagerDirBefore = $null; PcManagerDirOverride = $script:PcManagerDirOverride
    PcManagerExeVersionAfter = $null; ExeVersionMapping = $null; PrecheckSnapshot = $null; PostcheckSnapshot = $null
    CustomDirRequested = [bool]$script:CustomDirRequested; CustomDirHonored = $null; CustomDirCheck = $null
    CleanInstallVerified = $false; OfficialInstallerExitCodes = @(); OfficialInstallAttempts = 0
    ModsExitCode = $null; Restart = [bool]$Restart; Success = $false; Failures = @(); Warnings = @(); StateDir = $stateDir
    PcOptimizationAttempts = 0; PcOptimizationFallbackUsed = $false; PcOptimizationFallbackExit = $null
    PcOptimizationFiles = 0; PcOptimizationCenter = $false; PcOptimizationNetconf = $false; PcOptimizationOk = $false
    DotNet8Present = $null; VbCablePresent = $null; SoundSkipReason = $null
    UiHomeComplete = 'source-missing'; UiHomeCompleteFiles = 0; UiHomeCompleteOk = $null
    SelectedComponents = @(); ExcludedComponents = @(); DesignOverrides = @{}; DropInComponents = @(); DropInOk = $null
    IdentityV2Ok = $false; IdentityConfigModule = $false; IdentityDataFixOk = $false
    IdentityVersionSha = $null; IdentityHookSha = $null; IdentityLoaderSha = $null
    DataFixMachineTypeSha = $null; DataFixFeatureSwitchSha = $null
    BaselineProductAdaptSha = $null; BaselineProductFeatureSha = $null; BaselineOperationHomePageSha = $null
    BaselineMainpageSha = $null; BaselineFreeTouchIniSha = $null; BaselineSoftshelfSha = $null
    DisplayMgmtPaired = $null
    InstallerBuild = '1.0.0'
    RebootRequired = $false
    UpdateLockOk = $null; UpdateLockDetail = $null
    ComponentExpectationsOk = $null; ComponentExpectations = @()
    PhaseTimings = @{}; TotalSeconds = $null
    CloudDiagnostics = $null; CloudVerified = $false
    PendingServiceRestore = ''; PendingServiceSnapshot = ''; PendingServiceSnapshotsIgnored = @()
    ModsStateDir = ''; ModsFailedComponent = $null; ModsRollbackAttempted = $null; ModsRollbackSucceeded = $null; ModsRollbackFailures = @()
}
$fail = [System.Collections.Generic.List[string]]::new()
function Add-Fail { param([string]$m) $script:fail.Add($m); Log $m 'ERROR' }
function Add-Warn { param([string]$m) $script:result.Warnings += $m; Log $m 'WARN' }

try {
    Log ('=' * 96)
    Log ('Installer v3 开始（管理员={0}，DryRun={1}，Preset={2}）' -f (Test-Admin), [bool]$DryRun, $Preset)
    Log ('包目录: {0}' -f $PackageDir)
    Set-InstallProgress 'precheck' 4 '正在检查环境与安装包完整性…'

    # ---------- 前置校验 ----------
    if (-not (Test-Path -LiteralPath $modsDir)) { Add-Fail ('mods 目录不存在: ' + $modsDir) }
    $modsManifest = Join-Path $modsDir 'installer-manifest.json'
    if (-not (Test-Path -LiteralPath $modsManifest)) { Add-Fail ('mods installer-manifest.json 缺失: ' + $modsManifest) }
    $official = @(Get-ChildItem -LiteralPath (Join-Path $PackageDir 'pcmanager') -Filter 'PCManager_Setup_*.exe' -File -ErrorAction SilentlyContinue)
    if ($official.Count -eq 0) { Add-Fail '未找到内嵌官方 PCManager 安装包（payload\pcmanager\PCManager_Setup_*.exe）' }
    $officialFile = if ($official.Count -gt 0) { $official[0].FullName } else { $null }
    $v2manifest = Get-Content -LiteralPath (Join-Path $PackageDir 'installer-manifest-v2.json') -Raw -Encoding UTF8 -ErrorAction SilentlyContinue | ConvertFrom-Json -ErrorAction SilentlyContinue
    if ($null -eq $v2manifest) { Add-Warn 'installer-manifest-v2.json 缺失或解析失败（继续用内置参数）' }
    if ($officialFile -and $v2manifest -and $v2manifest.bundledPcManager -and $v2manifest.bundledPcManager.sha256) {
        $expectOff = [string]$v2manifest.bundledPcManager.sha256
        $actualOff = Get-Sha256 $officialFile
        if ($actualOff -ne $expectOff) { Add-Fail ('内嵌官方安装包 hash 不匹配: ' + $actualOff + ' != ' + $expectOff) }
    }

    # ---------- FINAL-49：前置环境探测（.NET 8 / VB-CABLE / 系统盘空间） ----------
    $pre = [ordered]@{ DotNet8 = $false; DotNet8Versions = @(); VbCable = $false; SystemDriveFreeGB = $null }
    try { $pre.DotNet8Versions = @(Test-DotNet8Runtime); $pre.DotNet8 = (@($pre.DotNet8Versions).Count -gt 0) } catch { }
    try { $pre.VbCable = [bool](Test-VbCableDevice) } catch { }
    try { $pre.SystemDriveFreeGB = Get-FreeSpaceGB (Join-Path $env:SystemDrive '\') } catch { }
    if ($InstallMode -ne 'full' -or $NoUpdateLock -or $NoPopUpBlocking -or $ExcludeNoBios) { Add-Fail 'This candidate supports complete installation only; required enhancements cannot be excluded' }
    $script:DotNet8Present = [bool]$pre.DotNet8
    $script:VbCablePresent = [bool]$pre.VbCable
    $result.DotNet8Present = [bool]$pre.DotNet8
    $result.VbCablePresent = [bool]$pre.VbCable
    Log ('前置探测: .NET8={0}（{1}）；VB-CABLE={2}；系统盘剩余={3}GB；InstallMode={4}' -f [bool]$pre.DotNet8, (($pre.DotNet8Versions | Select-Object -First 2) -join ','), [bool]$pre.VbCable, $pre.SystemDriveFreeGB, $InstallMode)

    # ---------- FINAL-49：自定义 PCManager 目录校验（P0-3：合法性/盘符/空间；安装后再校验是否被接受） ----------
    $customDirCheck = Test-CustomPcManagerDir -Path $script:PcManagerDirRaw
    $result.CustomDirCheck = [ordered]@{ Requested = [string]$customDirCheck.Requested; Normalized = [string]$customDirCheck.Normalized; Ok = [bool]$customDirCheck.Ok; Code = [string]$customDirCheck.Code; Message = [string]$customDirCheck.Message; FreeGB = $customDirCheck.FreeGB }
    if (-not $customDirCheck.Ok) { Add-Fail ('自定义电脑管家目录不可用: ' + $customDirCheck.Message) }
    if ($customDirCheck.Normalized) { $script:PcManagerDirOverride = $customDirCheck.Normalized }
    else { $script:PcManagerDirOverride = '' }

    $beforeInfo = Get-InstalledPcManagerInfo
    $beforeCheck = Test-PcManagerInstallCompleteness -PreferredDir $script:PcManagerDirOverride
    $result.PcManagerVersionBefore = if ($beforeInfo) { $beforeInfo.DisplayVersion } else { $null }
    $result.PcManagerDirBefore = $beforeCheck.Dir
    Log ('已安装 PCManager: {0}；目录: {1}；exe版本: {2}；完整性: installed={3} complete={4}；问题: {5}' -f $(if ($beforeInfo) { $beforeInfo.DisplayVersion } else { '未安装' }), $(if ($beforeCheck.Dir) { $beforeCheck.Dir } else { '无' }), $(if ($beforeCheck.ExeVersion) { $beforeCheck.ExeVersion } else { 'n/a' }), [bool]$beforeCheck.Installed, [bool]$beforeCheck.Complete, $(if (@($beforeCheck.Problems).Count) { (@($beforeCheck.Problems) -join '；') } else { '无' }))
    # FINAL-51：precheck 快照（写进 install-v2-result.json，便于干净机/时序问题诊断）
    $precheckDirFileCount = Get-PcManagerDirFileCount -Dir $beforeCheck.Dir
    $result.PrecheckSnapshot = [ordered]@{
        At = (Get-Date).ToString('o')
        RegistryFound = [bool]$beforeCheck.RegistryFound
        RegistryVersion = [string]$beforeCheck.Version
        ExeVersion = [string]$beforeCheck.ExeVersion
        VersionMapping = [string]$beforeCheck.VersionMapping
        Dir = [string]$beforeCheck.Dir
        DirExists = [bool]($beforeCheck.Dir -and (Test-Path -LiteralPath $beforeCheck.Dir))
        DirFileCount = [int]$precheckDirFileCount
        HasExe = [bool]$beforeCheck.HasExe
        HasCommonCfg = [bool]$beforeCheck.HasCommonCfg
        HasHwMdcUI = [bool]$beforeCheck.HasHwMdcUI
        HasOptCenter = [bool]$beforeCheck.HasOptCenter
        OptFiles = [int]$beforeCheck.OptFiles
        Installed = [bool]$beforeCheck.Installed
        Complete = [bool]$beforeCheck.Complete
        Problems = @($beforeCheck.Problems)
    }
    Log ('precheck_snapshot: registry_found={0}; registry={1}; exe={2}; mapping={3}; dir={4}; dir_exists={5}; dir_files={6}; opt_center={7}; opt_files={8}; installed={9}; complete={10}' -f [bool]$beforeCheck.RegistryFound, $beforeCheck.Version, $beforeCheck.ExeVersion, $beforeCheck.VersionMapping, $beforeCheck.Dir, [bool]$result.PrecheckSnapshot.DirExists, $precheckDirFileCount, [bool]$beforeCheck.HasOptCenter, [int]$beforeCheck.OptFiles, [bool]$beforeCheck.Installed, [bool]$beforeCheck.Complete)
    if ($officialFile) { Log ('内嵌官方安装包: {0}（{1}MB，sha256={2}）' -f $officialFile, [math]::Round((Get-Item $officialFile).Length / 1MB, 1), (Get-Sha256 $officialFile)) }

    # 选择 mod 组件参数（FINAL-12：默认组件已足够，不再自动 Include display-mgmt/color-modes）
    $includeList = @()
    # FINAL-50：lite 模式排除 welook-native4k（保持官方稳定 1080p，不装 79MB ffmpeg）；full 默认全部
    $excludeComponents = @('welook-v5')
    if (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Programs\HwPcMod Full 2.0')) {
        $excludeComponents += 'popupguard'
        Log '检测到 2.0 完整版，mods 阶段跳过 1.1 popupguard（保留 2.0 专属增强版）'
    }
    if ($InstallMode -eq 'lite') { $excludeComponents += 'welook-native4k' }
    if ($NoUpdateLock) { $excludeComponents += 'update-lock' }
    $modsManifestObj = $null
    try { $modsManifestObj = Get-Content -LiteralPath $modsManifest -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
    $selectedComponentIds = @()
    if ($modsManifestObj) { $selectedComponentIds = @(@($modsManifestObj.defaults) | Where-Object { [string]$_ -and ($excludeComponents -notcontains [string]$_) }) }
    $dropInSpecs = Get-DropInSpecs -SelectedIds $selectedComponentIds
    $script:DesignOverrides = @{}
    if ($dropInSpecs.DesignOverrides) { foreach ($k in @($dropInSpecs.DesignOverrides.Keys)) { $script:DesignOverrides[[string]$k] = [string]$dropInSpecs.DesignOverrides[$k] } }
    $result.SelectedComponents = @($selectedComponentIds)
    $result.ExcludedComponents = @($excludeComponents)
    $ovOrdered = [ordered]@{}
    if ($script:DesignOverrides) { foreach ($k in @($script:DesignOverrides.Keys)) { $ovOrdered[[string]$k] = [string]$script:DesignOverrides[$k] } }
    $result.DesignOverrides = $ovOrdered
    $result.DropInSelectedComponents = @($dropInSpecs.Components | Where-Object { $_.Selected } | ForEach-Object { $_.ComponentId })
    Log ('安装模式: {0}；mod 预设: {1}；Include={2}' -f $InstallMode, $Preset, $(if ($includeList.Count) { $includeList -join ',' } else { '(无，安全默认)' }))
    Log ('选中组件: {0}' -f (@($selectedComponentIds) -join ','))
    Log ('排除组件: {0}' -f (@($excludeComponents) -join ','))
    Log ('drop-in 组件（选中 {0}，共 {1} 文件）: {2}；designOverrides: {3}' -f [int]$dropInSpecs.SelectedCount, [int]$dropInSpecs.TotalFiles, (@($dropInSpecs.Components | Where-Object { $_.Selected } | ForEach-Object { $_.ComponentId }) -join ','), $(if ($script:DesignOverrides.Count) { (@($script:DesignOverrides.Keys) -join ',') } else { '(none)' }))

    # ---------- FINAL-49：官方安装必要性判定（完整性而非仅版本号，避免“已装当跳过”/“缺组件还跳过”） ----------
    $needInstallPc = $true
    $installKind = 'clean'
    if ($script:PcManagerDirOverride) {
        $overrideHasExe = Test-Path -LiteralPath (Join-Path $script:PcManagerDirOverride 'PCManager.exe')
        if (-not $overrideHasExe) {
            $needInstallPc = $true
            $installKind = if ($beforeCheck.HasExe) { 'custom-dir-move' } else { 'clean' }
            Log ('自定义 PCManager 目录尚无 PCManager.exe，需运行官方安装包: ' + $script:PcManagerDirOverride) 'WARN'
        } elseif ($beforeCheck.Complete) {
            $needInstallPc = $false
            $installKind = 'skip'
        } else {
            $needInstallPc = $true
            $installKind = 'repair'
            Log '自定义目录已存在电脑管家但安装不完整：将重跑官方安装包修复' 'WARN'
        }
    } elseif ($beforeCheck.Complete) {
        $needInstallPc = $false
        $installKind = 'skip'
    } elseif ($beforeCheck.HasExe -or $beforeInfo) {
        $needInstallPc = $true
        $installKind = 'repair'
        Log '已检测到电脑管家但安装不完整（升级/修复场景）：将重跑官方安装包修复' 'WARN'
    } else {
        $needInstallPc = $true
        $installKind = 'clean'
    }
    if (-not $needInstallPc) {
        $optDirBefore = if ($beforeCheck.Dir) { Join-Path $beforeCheck.Dir 'components\PCOptimization' } else { '' }
        $netconfBefore = if ($optDirBefore) { Join-Path $optDirBefore 'vendor\360SafeOptSDK\deepscan\netconf.dat' } else { '' }
        $netconfCand = Join-Path (Join-Path $PackageDir 'extras') 'netconf.dat'
        $netconfRestorable = [bool]($netconfBefore -and -not (Test-Path -LiteralPath $netconfBefore) -and (Test-Path -LiteralPath $netconfCand))
        # 287+netconf 可补回 = 288，不必为这一个文件重跑整包官方安装器。
        $optAcceptable = [bool]($beforeCheck.HasOptCenter -and ($beforeCheck.OptFiles -ge 288 -or ($netconfRestorable -and $beforeCheck.OptFiles -ge 287)))
        if (-not $optAcceptable) {
            $needInstallPc = $true
            $installKind = 'repair'
            Log ('PCOptimization 组件不完整（center={0} files={1}，目标 288，netconf 可补回={2}）：改为重跑官方安装包修复' -f $beforeCheck.HasOptCenter, $beforeCheck.OptFiles, $netconfRestorable) 'WARN'
        }
    }
    $result.InstallKind = $installKind
    $result.PcManagerInstalledByUs = $needInstallPc
    Log ('PCManager 安装/更新: {0}（InstallKind={1}）' -f $(if ($needInstallPc) { '需要（静默运行官方安装包）' } else { '跳过（已安装且完整：14.0.7.310）' }), $installKind)
    if ($needInstallPc) { Set-InstallProgress 'official-install' 15 '正在运行官方电脑管家安装器（约 1 分钟）…' }
    else { Set-InstallProgress 'official-install' 28 '电脑管家已完整，正在校验组件…' }

    if ($DryRun) {
        Log '[DryRun] 计划（FINAL-49）：'
        Log ('  1) ' + $(if ($needInstallPc) { ('静默运行内嵌官方安装包（参数 ' + $(if ($v2manifest -and $v2manifest.bundledPcManager -and $v2manifest.bundledPcManager.installArgs) { (@($v2manifest.bundledPcManager.installArgs) -join ' ') } else { '/S' }) + $(if ($script:PcManagerDirOverride) { ' /D=' + $script:PcManagerDirOverride } else { '' }) + '），校验 PCManager.exe 14.0.7.310 + 注册表 + 关键文件') } else { '跳过 PCManager 安装（已安装且完整：14.0.7.310）' }))
        Log ('  2) PCOptimization 三层兜底：等待 288 稳定 → 重跑官方安装器 → extras\pcoptimization\PCOptimization_Setup.exe /S（内置:{0}）→ 仍不完整则中止' -f $(if (Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path $PackageDir 'extras') 'pcoptimization') 'PCOptimization_Setup.exe')) { '是' } else { '否' }))
        Log ('  3) 调用 mods\Install.ps1 -PackageDir <mods> -PcmDir <{0}> -Exclude {1} -Include {2} -KillUpdateLevel {3}' -f $(if ($script:PcManagerDirOverride) { $script:PcManagerDirOverride } else { '自动检测' }), ($excludeComponents -join ','), $(if ($includeList.Count) { ($includeList -join ',') } else { '(none，安全默认)' }), $KillUpdateLevel)
        Log ('  4) drop-in 组件（选中 {0}）：{1} → 安装后逐文件校验 hash；designOverrides: {2}' -f [int]$dropInSpecs.SelectedCount, (@($dropInSpecs.Components | Where-Object { $_.Selected } | ForEach-Object { $_.ComponentId + '(' + @($_.Files).Count + '文件)' }) -join ','), $(if ($script:DesignOverrides.Count) { (@($script:DesignOverrides.Keys) -join ',') } else { '(none)' }))
        Log ('  4b) lite 排除 welook-native4k={0}（官方稳定 1080p，不装 79MB ffmpeg）；full 含 4K 工具包' -f ($excludeComponents -contains 'welook-native4k'))
        Log ('  4c) update-lock 更新/修复锁死: {0}（默认启用；组件 mods/update-lock，安装后 Assert-UpdateLock 断言）' -f $(if ($excludeComponents -contains 'update-lock') { 'SKIP(-NoUpdateLock)' } else { 'ENABLED(L2)' }))
        if ($InstallMode -eq 'lite') { Log '  5) HUAWEI SOUND：精简模式跳过（-NoSound）' }
        else {
            Log ('  5) HUAWEI SOUND：VB-CABLE={0}、.NET8={1} → {2}' -f [bool]$pre.VbCable, [bool]$pre.DotNet8, $(if ($pre.VbCable -and $pre.DotNet8) { '备份/替换 RpcClient.dll（代理 148,992B）→ 部署 HwPcModSound/DSP → 创建 HwPcMod-HwSound 任务并启动 DSP' } else { '前置缺失 → 跳过并报告原因' }))
        }
        Log '  6) 弹窗拦截：写 HKCU\Software\Huawei\PCManager\PCOptimization\PopUpBlockingStatus=1（默认开启；记录原值）'
        Log ('  7) 中断（如需）：失败用 exit 4；成功写 install-v2-result.json/INSTALL-V2-REPORT.md；状态目录 {0}' -f $stateDir)
        $result.Success = ($fail.Count -eq 0)
        exit $(if ($result.Success) { 0 } else { 2 })
    }
    if ($fail.Count -gt 0) { throw ('前置检查失败: ' + ($fail -join '; ')) }
    Mark-Phase 'precheck'
    # ---------- R3-NETWORK-AUTOREPAIR：安装即自动修复旧版网络阻断（用户无需另点补丁） ----------
    # 旧版更新锁可能把 commoncfg/urls_config 改成 127.0.0.1:9、hosts 映射更新域到本机，导致
    # 电脑管家“网络异常，请稍后再试”（组件下载/驱动更新/应用市场不可用）。这里在安装早期
    # 直接调用随包内置的 R3 修复脚本（support\Repair-PCManagerCloud.ps1）做 best-effort 修复；
    # 若因文件占用未完成，后续 prepare-mod-phase 停服后仍会再迁移一次，安装成功即网络恢复。
    try {
        $autoRepairScript = Join-Path (Join-Path $PackageDir 'support') 'Repair-PCManagerCloud.ps1'
        if (Test-Path -LiteralPath $autoRepairScript) {
            Set-InstallProgress 'precheck' 9 '正在自动检查/修复旧版网络阻断（如有）…'
            $null = New-Item -ItemType Directory -Force -Path $stateDir -ErrorAction SilentlyContinue
            $repairPcDir = if ($script:PcManagerDirOverride) { $script:PcManagerDirOverride } elseif ($beforeCheck.Dir) { $beforeCheck.Dir } else { 'C:\Program Files\Huawei\PCManager' }
            $repairOfficial = Join-Path $PackageDir 'pcmanager'
            $repairLog = Join-Path $stateDir 'network-autorepair.log'
            $repairArgs = @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $autoRepairScript + '"'),'-Fix','-NoElevate','-PcManagerDir',('"' + $repairPcDir + '"'))
            if (Test-Path -LiteralPath $repairOfficial) { $repairArgs += @('-OfficialSourceDir',('"' + $repairOfficial + '"')) }
            $repairExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $repairProc = Start-Process -FilePath $repairExe -ArgumentList ($repairArgs -join ' ') -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $repairLog -RedirectStandardError ($repairLog + '.err')
            $result['NetworkAutoRepairExitCode'] = [int]$repairProc.ExitCode
            $result['NetworkAutoRepairLog'] = $repairLog
            Log ('R3 网络自动修复（随安装自动执行）：exit={0}，日志={1}' -f $repairProc.ExitCode, $repairLog) $(if ($repairProc.ExitCode -eq 0) { 'INFO' } else { 'WARN' })
            if ($repairProc.ExitCode -ne 0) { Add-Warn ('安装前自动网络修复未完全成功（exit=' + $repairProc.ExitCode + '），prepare 阶段会再迁移一次；日志: ' + $repairLog) }
        } else {
            Log '未找到内置网络自动修复脚本（support\Repair-PCManagerCloud.ps1），跳过安装前自动修复' 'WARN'
        }
    } catch { Add-Warn ('安装前自动网络修复异常（继续，prepare 阶段会再迁移）: ' + $_.Exception.Message) }
    # 任何新的系统变更之前，先恢复上次中断留下的服务快照；恢复失败禁止继续。
    $script:PendingServiceSnapshot=''
    $script:ModPhasePrepared=$false
    $pendingPcm=Get-PcManagerExeDir
    if ($pendingPcm) { Restore-PendingServiceSnapshots -PcmDir $pendingPcm }
    else { Log '尚未检测到 PCManager 目录，无历史服务快照可恢复' }

    # ---------- FINAL-19：清理旧 BIOS 伪装（不写 BIOS 注册表） ----------
    Remove-LegacyBiosSpoof
    # 旧 fastfail XML 迁移必须等服务快照停服后执行（避免配置被占用）；见 mods 前置阶段。
    # 第三方清理不再执行：它曾在事务外删除 version.dll 并递归扫描日志，无可信来源与 undo。

    # ---------- Phase 1：安装/更新 PCManager（FINAL-17：安装期间零 kill；FINAL-49：带超时/校验/重试） ----------
    $installArgs = @('/S')
    if ($v2manifest -and $v2manifest.bundledPcManager -and $v2manifest.bundledPcManager.installArgs) { $installArgs = @($v2manifest.bundledPcManager.installArgs) }
    $installArgString = ($installArgs -join ' ')
    # P0-3 关键：NSIS /D= 必须是最后一个参数且不能加引号（即使路径含空格），否则官方安装器会忽略自定义目录
    if ($script:PcManagerDirOverride) { $installArgString += ' /D=' + $script:PcManagerDirOverride }
    Log ('安装参数: {0}' -f $installArgString)
    $afterCheck = $null
    $actualPcDir = $null
    if ($needInstallPc) {
        $maxAttempts = 2
        for ($ia = 1; $ia -le $maxAttempts; $ia++) {
            $ec = Invoke-OfficialInstaller -ArgumentString $installArgString -Attempt $ia
            if ($null -ne $ec -and $ec -ne 0) { Add-Warn ('官方安装器返回非 0 退出码: {0}（继续按安装结果校验）' -f $ec) }
            $afterCheck = Wait-PcManagerInstallReady -TimeoutSeconds 300 -PreferredDir $script:PcManagerDirOverride
            if ($afterCheck.Installed -and $afterCheck.RegistryFound) { break }
            Add-Warn ('官方安装第 {0}/{1} 次后仍不完整: {2}' -f $ia, $maxAttempts, $(if (@($afterCheck.Problems).Count) { (@($afterCheck.Problems) -join '；') } else { '未检测到安装' }))
            if ($ia -lt $maxAttempts) { Start-Sleep -Seconds 10 }
        }
        if (-not $afterCheck -or -not $afterCheck.Installed -or -not $afterCheck.RegistryFound) {
            $result.OfficialInstallerExitCodes = @($script:OfficialInstallerExitCodes)
            $result.OfficialInstallAttempts = [int]$script:OfficialInstallAttempts
            $result.ExeVersionMapping = [string]$afterCheck.VersionMapping
            $result.PcManagerExeVersionAfter = [string]$afterCheck.ExeVersion
            $detail = if ($afterCheck) { (@($afterCheck.Problems) -join '；') } else { '未获得安装结果' }
            throw ('官方电脑管家安装失败（已尝试 {0} 次）：{1}' -f $maxAttempts, $detail)
        }
        # P0-3：自定义目录是否真的被官方安装器接受
        if ($script:PcManagerDirOverride) {
            $expectedExe = Join-Path $script:PcManagerDirOverride 'PCManager.exe'
            if (-not (Test-Path -LiteralPath $expectedExe)) {
                $actualDetected = $afterCheck.Dir
                throw ('官方安装器未把电脑管家安装到自定义目录: {0}。实际检测到: {1}。请重试并改回默认目录 C:\Program Files\Huawei\PCManager（或换一个本地盘目录）。' -f $script:PcManagerDirOverride, $(if ($actualDetected) { $actualDetected } else { '未检测到' }))
            }
            $result.CustomDirHonored = $true
            $actualPcDir = $script:PcManagerDirOverride
            Log ('自定义目录已被官方安装器接受: ' + $actualPcDir)
        } else {
            $actualPcDir = $afterCheck.Dir
        }
    } else {
        $afterCheck = $beforeCheck
        if ($script:PcManagerDirOverride) { $result.CustomDirHonored = (Test-Path -LiteralPath (Join-Path $script:PcManagerDirOverride 'PCManager.exe')) }
        $actualPcDir = $beforeCheck.Dir
        Log '跳过官方安装器（已安装且完整：14.0.7.310）'
    }
    $result.PcManagerVersionAfter = $afterCheck.Version
    $result.PcManagerExeVersionAfter = [string]$afterCheck.ExeVersion
    $result.ExeVersionMapping = [string]$afterCheck.VersionMapping
    try { $result['PcManagerDir'] = $actualPcDir } catch { }
    # FINAL-51：先把安装尝试/退出码/快照写入 result（此前版本断言 throw 会丢掉这些诊断字段）
    $result.OfficialInstallerExitCodes = @($script:OfficialInstallerExitCodes)
    $result.OfficialInstallAttempts = [int]$script:OfficialInstallAttempts
    try { $result['MbaWatcherPatched'] = ([int]$script:LastWatcherPatched) } catch { }
    $postDirFileCount = Get-PcManagerDirFileCount -Dir $actualPcDir
    $postOptDir = if ($actualPcDir) { Join-Path $actualPcDir 'components\PCOptimization' } else { '' }
    $result.PostcheckSnapshot = [ordered]@{
        At = (Get-Date).ToString('o')
        RegistryVersion = [string]$afterCheck.Version
        ExeVersion = [string]$afterCheck.ExeVersion
        VersionMapping = [string]$afterCheck.VersionMapping
        Dir = [string]$actualPcDir
        DirExists = [bool]($actualPcDir -and (Test-Path -LiteralPath $actualPcDir))
        DirFileCount = [int]$postDirFileCount
        OptFiles = if ($postOptDir -and (Test-Path -LiteralPath $postOptDir)) { @(Get-ChildItem -LiteralPath $postOptDir -Recurse -File -ErrorAction SilentlyContinue).Count } else { 0 }
        Installed = [bool]$afterCheck.Installed
        Complete = [bool]$afterCheck.Complete
        OfficialInstallAttempts = [int]$script:OfficialInstallAttempts
        OfficialInstallerExitCodes = @($script:OfficialInstallerExitCodes)
        Problems = @($afterCheck.Problems)
    }
    if ($actualPcDir) {
        try { [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'pcmanager-dir.txt'), $actualPcDir, (New-Object System.Text.UTF8Encoding($false))) } catch { Add-Warn ('写 pcmanager-dir.txt 失败: ' + $_.Exception.Message) }
        Log ('实际 PCManager 目录: ' + $actualPcDir)
    }
    Log ('postcheck_snapshot: registry={0}; exe={1}; mapping={2}; dir={3}; dir_files={4}; opt_files={5}; installed={6}; complete={7}; attempts={8}; exits={9}' -f $afterCheck.Version, $afterCheck.ExeVersion, $afterCheck.VersionMapping, $actualPcDir, $postDirFileCount, [int]$result.PostcheckSnapshot.OptFiles, [bool]$afterCheck.Installed, [bool]$afterCheck.Complete, [int]$script:OfficialInstallAttempts, (@($script:OfficialInstallerExitCodes) -join ','))
    # 版本断言（FINAL-51 P0 修复）：exe FileVersion 或注册表 DisplayVersion 任一匹配 14.0.7.310 即通过。
    # 官方 C233 PCManager.exe 的 FileVersion/ProductVersion 本来就是 11.0.0.0，注册表才是 14.0.7.310；
    # 旧逻辑（exe 优先硬门）会把正常干净安装判失败。
    $exeOk = ([string]$afterCheck.ExeVersion -match '^14\.0\.7\.310')
    $regOk = ([string]$afterCheck.Version -match '^14\.0\.7\.310')
    if (-not ($exeOk -or $regOk)) {
        throw ('电脑管家版本不是 14.0.7.310（exe={0}, 注册表={1}）：mod 组件按 310 验证，安装已中止' -f $afterCheck.ExeVersion, $afterCheck.Version)
    }
    if (-not $exeOk -and $regOk) {
        Log ('version_map=official-build-fileversion-11（exe={0}，注册表={1}；官方 C233 正常表现，按注册表 14.0.7.310 通过）' -f $afterCheck.ExeVersion, $afterCheck.Version)
        $result.ExeVersionMapping = 'official-build-fileversion-11'
    }
    Log ('version_assert: exe_ok={0}; registry_ok={1}; mapping={2}' -f $exeOk, $regOk, $result.ExeVersionMapping)
    $result.CleanInstallVerified = [bool]($installKind -eq 'clean' -and $afterCheck.Complete -and $needInstallPc)
    Log ('clean_install_verified={0}; install_kind={1}; official_installer_exit={2}; attempts={3}' -f [bool]$result.CleanInstallVerified, $installKind, (@($script:OfficialInstallerExitCodes) -join ','), [int]$script:OfficialInstallAttempts)
    Mark-Phase 'official-install'

    # ---------- FINAL-18：官方安装器返回后恢复 original MBAInstallPre（wrapper v3 原地覆盖） ----------
    $mbaRestoredCount = Restore-OriginalMbaInstallPreFiles
    $result['MbaOriginalRestored'] = $mbaRestoredCount

    # ---------- FINAL-16/49：PCOptimization 三层兜底（等待稳定 → 重跑官方安装器 → payload 内置组件安装器） ----------
    Stop-PostInstallUiResidue
    Set-InstallProgress 'pcoptimization' 45 '正在完成电脑优化组件…'
    # 已安装完整的重复安装只需短等待；首次安装的官方组件可能异步落盘，保留较长等待。
    $optDeadline = if ($needInstallPc) { 120 } else { 30 }
    $opt = Assert-PcOptimizationComponents -DeadlineSeconds $optDeadline
    if (-not $opt.Ok) {
        if ($opt.Center -and $opt.Files -ge 240) {
            Log 'PCOptimization 已存在但未完整：跳过一次完整官方重装，直接使用内置官方组件安装器补齐...' 'WARN'
        } else {
            Log 'PCOptimization 不完整：无干扰重跑一次官方安装包（仅启动 in-place watcher，不 kill 进程）...' 'WARN'
            Set-InstallProgress 'pcoptimization' 50 '正在修复电脑优化组件（重跑官方安装器）…'
            $ec2 = Invoke-OfficialInstaller -ArgumentString $installArgString -Attempt ([int]$script:OfficialInstallAttempts + 1)
            if ($null -ne $ec2 -and $ec2 -ne 0) { Add-Warn ('PCOptimization 重跑官方安装器退出码: {0}' -f $ec2) }
            Start-Sleep -Seconds 10
            $mbaRestoredCount += Restore-OriginalMbaInstallPreFiles
            $result['MbaOriginalRestored'] = $mbaRestoredCount
            Stop-PostInstallUiResidue
            $opt = Assert-PcOptimizationComponents -DeadlineSeconds 180
        }
    }
    if (-not $opt.Ok) {
        Log 'PCOptimization 仍不完整：尝试 payload 内置官方组件安装器（PCOptimization_Setup.exe /S）兜底...' 'WARN'
        Set-InstallProgress 'pcoptimization' 55 '正在用内置官方组件安装器补齐电脑优化组件…'
        $null = Invoke-PcOptimizationFallback
        $opt = Assert-PcOptimizationComponents -DeadlineSeconds 180
    }
    $result.OfficialInstallerExitCodes = @($script:OfficialInstallerExitCodes)
    $result.OfficialInstallAttempts = [int]$script:OfficialInstallAttempts
    $result.PcOptimizationAttempts = [int]$script:PcOptAttempts
    $result.PcOptimizationFallbackUsed = [bool]$script:PcOptFallbackUsed
    $result.PcOptimizationFallbackExit = $script:PcOptFallbackExit
    $result.PcOptimizationOk = [bool]$opt.Ok
    if (-not $opt.Ok) {
        $msg = ('PCOptimization 组件仍不完整（center={0} files={1}，目标 288）；已尝试：等待稳定、重跑官方安装器、payload 内置组件安装器' -f $opt.Center, $opt.Files)
        if ($AllowIncompletePcOptimization) { Add-Warn ($msg + '；按 -AllowIncompletePcOptimization 继续（不推荐）') }
        else { throw ($msg + '。为避免装出缺少“电脑优化”组件的半套系统，安装已中止；请重试或更换安装源。') }
    } else {
        Log ('PCOptimization 组件完整性 PASS：files={0}；center=True；fallback_used={1}' -f $opt.Files, [bool]$script:PcOptFallbackUsed)
    }

    Mark-Phase 'pcoptimization'
    $desktopState = & {
        . {
#requires -Version 5.1
param([switch]$CheckInstalledServices)

function Get-HwPcRequiredServiceImages {
    [ordered]@{
        MBAMainService = 'Huawei\PCManager\MateBookService.exe'
        HiConnectivityService = 'Huawei\PCManager\HiConnectivityService.exe'
        HwDistributedMainService = 'Huawei\PCManager\HwDistributedMainService.exe'
        HwPCCoreService = 'Huawei\BasicService\BasicService.exe'
    }
}

function Get-HwPcRegistrationIssues($Root, $Rows) {
    $layout = Get-HwPcRequiredServiceImages
    foreach ($name in $layout.Keys) {
        $expected = [IO.Path]::Combine($root,$layout[$name])
        $found = @($rows | Where-Object Name -eq $name)
        $issue = if (!$found.Count) { 'NotRegistered' }
            elseif ($found.Count -gt 1 -or $found[0].ReadState -eq 'QueryFailed') { 'QueryFailed' }
            elseif ($found[0].StartMode -eq 'Disabled') { 'Disabled' }
            elseif ($found[0].StartMode -notin 'Automatic','Manual') { 'UnknownStartMode' }
            elseif (([string]$found[0].PathName).Trim() -notin $expected,('"'+$expected+'"')) { 'UnexpectedImagePath' }
            elseif (![IO.File]::Exists($expected)) { 'ImageMissing' }
        if ($issue) { [pscustomobject]@{Name=$name; Issue=$issue} }
    }
}

function Read-HwPcServiceRegistration([string]$Name) {
    $controller = [System.ServiceProcess.ServiceController]::new($Name)
    $key = $null
    try {
        # Explicit getters propagate errors which the PowerShell property adapter may hide.
        $null = $controller.get_Status()
        $startMode = $controller.get_StartType().ToString()
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(('SYSTEM\CurrentControlSet\Services\'+$Name),$false)
        if (!$key) { throw 'The SCM registration changed before reading its image.' }
        [pscustomobject]@{Name=$Name; StartMode=$startMode; PathName=$key.GetValue('ImagePath',$null); ReadState='Read'}
    } catch {
        $cause = $_.Exception
        while ($cause -and $cause -isnot [ComponentModel.Win32Exception]) { $cause = $cause.InnerException }
        if (!$cause -or $cause.NativeErrorCode -ne 1060) {
            [pscustomobject]@{Name=$Name; ReadState='QueryFailed'}
        }
    } finally {
        if ($key) { $key.Dispose() }
        $controller.Dispose()
    }
}

function Read-HwPcDesktopRegistration {
    if (![Environment]::Is64BitProcess) { throw 'A native 64-bit service readback is required.' }
    if (!('System.ServiceProcess.ServiceController' -as [type])) {
        Add-Type -AssemblyName System.ServiceProcess -ErrorAction Stop
    }
    $rows = @(foreach ($name in (Get-HwPcRequiredServiceImages).Keys) { Read-HwPcServiceRegistration $name })
    Get-HwPcRegistrationIssues ([Environment]::GetFolderPath('ProgramFiles')) $rows
}

function Confirm-HwPcDesktopRegistration {
    # The installer can temporarily stop these services while replacing components.
    # Running-state checks belong to the final desktop acceptance test.
    for ($attempt=0; $attempt -lt 4; $attempt++) {
        try {
            $issues = @(Read-HwPcDesktopRegistration)
        } catch {
            $issues = @([pscustomobject]@{Name='SCM'; Issue='QueryFailed'})
        }
        if (!$issues.Count) { return 'Ready' }
        if ($attempt -eq 3 -or @($issues | Where-Object Issue -notin 'NotRegistered','ImageMissing','QueryFailed').Count) { break }
        Start-Sleep -Milliseconds 750
    }
    ($issues | ForEach-Object { $_.Name+'='+$_.Issue }) -join ', '
}

if ($CheckInstalledServices) {
    $state = Confirm-HwPcDesktopRegistration
    [Console]::WriteLine($state)
    if ($state -ne 'Ready') { exit 1 }
    exit 0
}

        }
        Confirm-HwPcDesktopRegistration
    }
    Log ('Official desktop service registration: '+$desktopState)
    if ($desktopState -cne 'Ready') {
        $vendorSetup = Join-Path $PackageDir 'pcmanager\PCManager_Setup_14.0.7.310_x64.exe'
        throw ('原厂桌面服务登记未就绪（'+$desktopState+'）。请使用随包的华为电脑管家 14.0.7.310 原厂安装器修复后重试。原厂安装器位置：'+$vendorSetup)
    }
    if ($selectedComponentIds -contains 'collaboration-unlock') {
        Set-InstallProgress 'mods' 61 '正在检查多屏协同依赖的华为 WUCS 服务…'
        $wucs = & {
function New-HwPcWucsResult([string]$State, [string]$Detail) {
    [pscustomobject]@{ State = $State; Detail = $Detail }
}

function Get-HwPcWucsImagePath([string]$ImagePath) {
    $path=[Environment]::ExpandEnvironmentVariables(([string]$ImagePath).Trim())
    if ($path.Length -ge 2 -and $path[0] -eq '"') {
        $end=$path.IndexOf('"',1)
        if ($end -gt 1) { return $path.Substring(1,$end-1) }
    }
    $m=[regex]::Match($path,'^(.+?\.exe)(?:\s|$)','IgnoreCase')
    if ($m.Success) { return $m.Groups[1].Value }
    return ($path -split '\s+',2)[0]
}
function Test-HwPcWucsOfficialImage([string]$Path, [string]$ExpectedName) {
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
        $attributes=[IO.File]::GetAttributes($Path)
        if ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) { return $false }
        if ([IO.FileInfo]::new($Path).Length -eq 0) { return $false }
        if ([IO.Path]::GetFileName($Path) -ine $ExpectedName) { return $false }
        $signature=Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
        if ($signature.Status -ne 'Valid' -or !$signature.SignerCertificate) { return $false }
        return ($signature.SignerCertificate.GetNameInfo('SimpleName',$false) -cin @('Huawei Technologies Co., Ltd.','Huawei Device Co., Ltd.'))
    } catch { return $false }
}
function Get-HwPcWucsImageState([string]$ImagePath, [string]$Expected) {
    # Official PCManager versions may register WUCS from a different Huawei
    # directory or with a differing description. Accept those only when the
    # executable is the expected file name and carries a valid Huawei signature.
    $expectedName=[IO.Path]::GetFileName($Expected)
    $path=Get-HwPcWucsImagePath $ImagePath
    if ($path -ine $Expected) {
        if (Test-HwPcWucsOfficialImage $path $expectedName) { return 'Present' }
        return 'OtherRegistration'
    }
    try { $attributes=[IO.File]::GetAttributes($path) }
    catch [IO.FileNotFoundException] { return 'Missing' }
    catch [IO.DirectoryNotFoundException] { return 'Missing' }
    if ($attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) { return 'OtherRegistration' }
    if ([IO.FileInfo]::new($path).Length -eq 0) { return 'Missing' }
    $isProxy=[IO.Path]::GetFileName($Expected) -ieq 'WUCSProxyService.exe'
    $digest=if($isProxy){'AE1FF5E005D908EE6C687C7363E33DCAC2A98CC4A8F9EA204D3CBA21A806F702'}else{'8D31E43882323E1335F4462A1EFEE5AECC815D268361DCE4FC9AD18A11079435'}
    # Exact shipped bytes remain verifiable with no certificate/network lookup.
    if ((Get-FileHash -LiteralPath $path -ErrorAction Stop).Hash -ceq $digest) { return 'Present' }
    $description=if($isProxy){'UCS Proxy Service Library'}else{'Unified Crypto Service Executable'}
    if ([Diagnostics.FileVersionInfo]::GetVersionInfo($path).FileDescription -ine $description) {
        if (Test-HwPcWucsOfficialImage $path $expectedName) { return 'Present' }
        return 'OtherRegistration'
    }
    $signature=Get-AuthenticodeSignature -LiteralPath $path -ErrorAction Stop
    if ($signature.Status -ne 'Valid' -or !$signature.SignerCertificate -or
        $signature.SignerCertificate.GetNameInfo('SimpleName',$false) -cnotin 'Huawei Technologies Co., Ltd.','Huawei Device Co., Ltd.') {
        if (Test-HwPcWucsOfficialImage $path $expectedName) { return 'Present' }
        return 'OtherRegistration'
    }
    return 'Present'
}

function Test-HwPcWucsRepairVersion([string]$Directory) {
    foreach ($folder in [IO.Path]::GetDirectoryName($Directory),$Directory) {
        try { $attrs=[IO.File]::GetAttributes($folder) }
        catch [IO.FileNotFoundException] { continue }
        catch [IO.DirectoryNotFoundException] { continue }
        if (($attrs -band [IO.FileAttributes]::ReparsePoint) -or !($attrs -band [IO.FileAttributes]::Directory)) { return $false }
    }
    foreach ($file in 'WUCSService.exe','WUCSProxyService.exe') {
        $path=Join-Path $Directory $file
        $state=Get-HwPcWucsImageState $path $path
        if ($state -eq 'Missing') { continue }
        if ($state -ne 'Present') { return $false }
        $v=$null
        if (![version]::TryParse([Diagnostics.FileVersionInfo]::GetVersionInfo($path).FileVersion,[ref]$v) -or $v -gt [version]'1.0.3.370') { return $false }
    }
    return $true
}

function Get-HwPcWucsRegistration([string]$Name) {
    $service=[System.ServiceProcess.ServiceController]::new($Name)
    try {
        $status=$service.get_Status().ToString()
        $start=$service.get_StartType().ToString()
        $image=(Get-ItemProperty -LiteralPath ('HKLM:\SYSTEM\CurrentControlSet\Services\'+$Name) -Name ImagePath -ErrorAction Stop).ImagePath
        return [pscustomobject]@{Status=$status;Start=$start;ImagePath=$image}
    } finally { $service.Dispose() }
}

function Get-HwPcWucsObservation {
    param([string]$Directory=[IO.Path]::Combine([Environment]::GetFolderPath('ProgramFiles'),'Huawei','wucs'))
    if (-not ('System.ServiceProcess.ServiceController' -as [type])) {
        Add-Type -AssemblyName System.ServiceProcess -ErrorAction Stop
    }
    $statuses = @()
    $missing = @()
    $disabled = @()
    $other = @()
    foreach ($name in 'WUCS', 'WUCSProxy') {
        try {
            $svc=Get-HwPcWucsRegistration $name
            $status=$svc.Status
            $start=$svc.Start
            $statuses += ('{0}={1}/{2}' -f $name, $status, $start)
            if ($start -eq 'Disabled') { $disabled += $name }
            $expected = Join-Path $Directory ($name+'Service.exe')
            $imageState=Get-HwPcWucsImageState $svc.ImagePath $expected
            if ($imageState -eq 'Missing') { $missing+=$name; $statuses+=($name+'=MissingImage') }
            if ($imageState -eq 'OtherRegistration') { $other+=$name; $statuses+=($name+'=OtherRegistration') }
        } catch {
            $native = $_.Exception
            while ($native -and $native -isnot [ComponentModel.Win32Exception]) { $native = $native.InnerException }
            if (!$native -or $native.NativeErrorCode -ne 1060) {
                return New-HwPcWucsResult 'QueryFailed' ('无法查询服务 {0}：{1}' -f $name, $_.Exception.GetBaseException().Message)
            }
            $missing += $name
            $statuses += ($name + '=Missing')
        }
    }
    $detail = $statuses -join ', '
    if ($disabled.Count) { return New-HwPcWucsResult 'Disabled' $detail }
    if ($other.Count) { return New-HwPcWucsResult 'QueryFailed' $detail }
    if ($missing.Count) {
        try {
            if (!(Test-HwPcWucsRepairVersion $Directory)) { return New-HwPcWucsResult 'QueryFailed' ($detail+'; remaining version cannot be repaired by bundled WUCS') }
        } catch { return New-HwPcWucsResult 'QueryFailed' ($detail+'; cannot inspect remaining WUCS files') }
        return New-HwPcWucsResult 'Missing' $detail
    }
    if (@($statuses | Where-Object { $_ -notmatch '=Running/' }).Count) {
        return New-HwPcWucsResult 'Registered' $detail
    }
    return New-HwPcWucsResult 'Ready' $detail
}

function Wait-HwPcWucsRegistration([int]$Seconds) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $seen = Get-HwPcWucsObservation
        $remaining = [long]$Seconds * 1000 - $timer.ElapsedMilliseconds
        if ($seen.State -ne 'Missing' -or $remaining -le 0) { return $seen }
        Start-Sleep -Milliseconds ([int][Math]::Min([long]1000, $remaining))
    } while ($true)
}

function Test-HwPcWucsElevation {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        return ($id.IsSystem -or [Security.Principal.WindowsPrincipal]::new($id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
    } finally { $id.Dispose() }
}

function Assert-HwPcWucsFile([string]$Path, [IO.FileStream]$Stream, [string]$Digest) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash($Stream)).Replace('-', '') } finally { $sha.Dispose() }
    if ($hash -cne $Digest) { throw ('原厂文件校验失败：' + [IO.Path]::GetFileName($Path)) }
    $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
    if ($signature.Status -ne 'Valid' -or !$signature.SignerCertificate -or
        $signature.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) -cne 'Huawei Device Co., Ltd.') {
        throw ('原厂文件签名无效：' + [IO.Path]::GetFileName($Path))
    }
}

function Invoke-HwPcWucsVendorSetup([string]$InstallerPath, [string]$BaseRoot) {
    $pf = [Environment]::GetFolderPath('ProgramFiles')
    $expectedBase = [IO.Path]::Combine($pf, 'Huawei', 'PCManager')
    if (![Environment]::Is64BitProcess -or ![string]::Equals([IO.Path]::GetFullPath($BaseRoot).TrimEnd('\'), $expectedBase, [StringComparison]::OrdinalIgnoreCase)) {
        throw '无法确认与该组件配套的华为电脑管家安装目录。'
    }
    foreach ($dir in $pf, ([IO.Path]::GetDirectoryName($expectedBase)), $expectedBase) {
        if (([IO.File]::GetAttributes($dir) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw '原厂安装目录经过重解析点。' }
    }
    $main = [IO.Path]::Combine($expectedBase, 'PCManager.exe')
    $mainStream = [IO.File]::OpenRead($main)
    $stage = $null
    $exe = $null
    try {
        Assert-HwPcWucsFile $main $mainStream 'EA66F722BD74C4784C463D06BE7769889C87A5761C166155FA212AF2DC51DC89'
        # The original input may be in the extracting user's temp directory. Start only the
        # verified copy, from a private working directory with no untrusted adjacent files.
        $candidate = [IO.DirectoryInfo]::new([IO.Path]::Combine($pf, 'HwPcMod-WUCS-' + [Guid]::NewGuid().ToString('N')))
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
            $rule = [Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($sid),
                'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
            $acl.AddAccessRule($rule)
        }
        if ($candidate.Exists) { throw '组件暂存目录已存在。' }
        if ($PSVersionTable.PSEdition -eq 'Core') { [IO.FileSystemAclExtensions]::Create($candidate, $acl) }
        else { [void][IO.Directory]::CreateDirectory($candidate.FullName, $acl) }
        $stage = $candidate.FullName
        $exe = [IO.Path]::Combine($stage, 'wucs_install_x64.exe')
        [IO.File]::Copy($InstallerPath, $exe, $false)
        $pin = [IO.File]::OpenRead($exe)
        try {
            Assert-HwPcWucsFile $exe $pin '3E2D5C187989B6A9D4C87A750E1BABD9E3680C9A791D2177557D316CD0962020'
            $info = [Diagnostics.ProcessStartInfo]::new()
            $info.FileName = $exe
            # Arguments from InstallWUCS in the signed 14.0.7.310 PC Manager installer.
            $info.Arguments = 'HwPCManager 15'
            $info.WorkingDirectory = $stage
            $info.UseShellExecute = $false
            $info.CreateNoWindow = $true
            $info.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
            $p = [Diagnostics.Process]::Start($info)
            try {
                if (!$p.WaitForExit(240000)) { throw [TimeoutException]::new('等待原厂 WUCS 安装器退出超时，请待该安装完成后重试。') }
                return $p.ExitCode
            } finally { $p.Dispose() }
        } finally { $pin.Dispose() }
    } finally {
        $mainStream.Dispose()
        if ($stage) {
            # On timeout a running vendor process may still need the directory.
            try { if ($exe) { [IO.File]::Delete($exe) }; [IO.Directory]::Delete($stage, $false) }
            catch { Write-Verbose ('保留原厂组件暂存目录：' + $stage) }
        }
    }
}

function Invoke-HwPcWucsPrerequisite {
    param([Parameter(Mandatory)][string]$InstallerPath, [Parameter(Mandatory)][string]$BaseRoot)
    $seen = Get-HwPcWucsObservation
    if ($seen.State -ne 'Missing') { return $seen }
    $seen = Wait-HwPcWucsRegistration -Seconds 6
    if ($seen.State -ne 'Missing') { return $seen }
    if (!(Test-HwPcWucsElevation)) { return New-HwPcWucsResult 'Missing' ($seen.Detail + '。补装原厂组件需要管理员权限。') }
    try {
        $exitCode = Invoke-HwPcWucsVendorSetup -InstallerPath $InstallerPath -BaseRoot $BaseRoot
    } catch [TimeoutException] {
        return New-HwPcWucsResult 'TimedOut' $_.Exception.Message
    } catch {
        return New-HwPcWucsResult 'RepairFailed' ('原厂 WUCS 补装失败：' + $_.Exception.GetBaseException().Message)
    }
    if ($exitCode -in 3010, 1641) { return New-HwPcWucsResult 'RestartRequired' ('原厂 WUCS 安装器返回 {0}，请重启后复核。' -f $exitCode) }
    if ($exitCode -ne 0) { return New-HwPcWucsResult 'RepairFailed' ('原厂 WUCS 安装器退出码：' + $exitCode) }
    $seen = Wait-HwPcWucsRegistration -Seconds 90
    return New-HwPcWucsResult $seen.State ('原厂 WUCS 安装器退出码 0。' + $seen.Detail)
}
            Invoke-HwPcWucsPrerequisite -InstallerPath (Join-Path $PackageDir 'extras\wucs\wucs_install_x64.exe') -BaseRoot $actualPcDir
        }
        $result['WucsPrerequisite'] = [ordered]@{ State = [string]$wucs.State; Detail = [string]$wucs.Detail }
        Log ('WUCS 依赖检查 [{0}] {1}' -f $wucs.State, $wucs.Detail)
        if ($wucs.State -eq 'RestartRequired') { $result['RebootRequired'] = $true }
        if ($wucs.State -notin 'Ready','Registered') {
            throw ('多屏协同依赖检查未通过 [{0}]。{1} 增强组件尚未开始安装。' -f $wucs.State, $wucs.Detail)
        }
    }
    Set-InstallProgress 'mods' 62 '正在准备应用增强组件…'

    # ---------- Phase 1.5：reference-official 覆盖（使官方文件与当前参考机一致） ----------
    $refManifest = Join-Path $PackageDir 'reference-official\reference-official-manifest.json'
    if (Test-Path -LiteralPath $refManifest) {
        $rm = Get-Content -LiteralPath $refManifest -Raw -Encoding UTF8 | ConvertFrom-Json
        $refBackupDir = Join-Path $stateDir 'reference-backup'
        Ensure-Dir $refBackupDir | Out-Null
        $refOk = 0; $refFail = 0
        $pcDirNow = Get-PcManagerExeDir
        if (-not $pcDirNow) { throw 'reference-official 覆盖失败：未找到 PCManager 目录' }
        foreach ($f in @($rm.files)) {
            $rel = [string]$f.rel
            $src = Join-Path (Join-Path $PackageDir 'reference-official') ($rel -replace '/', '\')
            $dst = Join-Path $pcDirNow ($rel -replace '/', '\')
            if (-not (Test-Path -LiteralPath $src)) { Add-Warn ('reference 源缺失: ' + $src); $refFail++; continue }
            try {
                if (Test-Path -LiteralPath $dst) { $bk = Join-Path $refBackupDir ($rel -replace '/', '\'); Ensure-Dir (Split-Path $bk -Parent) | Out-Null; Copy-Item -LiteralPath $dst -Destination $bk -Force }
                Ensure-Dir (Split-Path $dst -Parent) | Out-Null
                Copy-Item -LiteralPath $src -Destination $dst -Force
                $h = Get-Sha256 $dst
                if ($h -ne [string]$f.sha256) { throw ('hash 不一致: ' + $dst) }
                $refOk++
            } catch { Add-Warn ('reference 覆盖失败: ' + $rel + ' - ' + $_.Exception.Message); $refFail++ }
        }
        Log ('reference-official 覆盖: OK={0}，FAIL={1}（备份: {2}）' -f $refOk, $refFail, $refBackupDir)
        if ($refFail -gt 0) { Add-Warn ('reference-official 有 {0} 个文件未能覆盖（见上）' -f $refFail) }
        $result['ReferenceOverlayOk'] = $refOk
    } else { Log '未启用 reference-official 覆盖（FINAL-12：官方 374 包即目标版本，不覆盖 res/layout）' }

    # ---------- Phase 2：服务快照唯一拥有服务生命周期；mods 只跑一次 ----------
    Log '调用 mods Install.ps1 ...' 'STEP'
    Set-InstallProgress 'mods' 65 '正在应用增强组件（25 项，约 1–2 分钟）…'
    $script:ModPhasePrepared = $false
    $prepRc = Invoke-ModPhasePrep
    if ($prepRc -eq 3) { $result['FailKind'] = 'lock'; throw 'mod phase prepare failed: locked (exit=3)' }
    elseif ($prepRc -ne 0) { throw ('prepare-mod-phase 失败，退出码 ' + $prepRc) }
    # 停服后迁移旧 fastfail XML；只改确认节点，失败则中止（finally 恢复服务）。
    Remove-ForceUpdateArtifacts
    $modArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $modsDir 'Install.ps1'), '-PackageDir', $modsDir, '-Yes', '-Exclude', ($excludeComponents -join ','))
    if ($includeList.Count -gt 0) { $modArgs += @('-Include', ($includeList -join ',')) }
    if ($KillUpdateLevel -ne 'None') { $modArgs += @('-KillUpdateLevel', $KillUpdateLevel) }
    $pcDirActual = Get-PcManagerExeDir
    if ($pcDirActual) { $modArgs += @('-PcmDir', ('"' + $pcDirActual + '"')) }
    if ($ExcludeNoBios) { $modArgs += '-ExcludeNoBios' }
    if ($Restart) { $modArgs += '-Restart' }
    $rc = 1
    $modsText = @()
    $oldEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & powershell.exe @modArgs 2>&1 | ForEach-Object { $l = [string]$_; if ($l.Trim()) { $modsText += $l; Log ('  [mods] ' + $l) } }
        $rc = [int]$LASTEXITCODE
    } finally { $ErrorActionPreference = $oldEap }
    $result.ModsExitCode = [int]$rc
    $joined = @($modsText) -join "`n"
    $stateMatches = @([regex]::Matches($joined, '状态目录:\s*([^\r\n]+)'))
    if ($stateMatches.Count -gt 0) {
        $modsStateDir = $stateMatches[$stateMatches.Count-1].Groups[1].Value.Trim()
        $result['ModsStateDir'] = $modsStateDir
        $mrPath = Join-Path $modsStateDir 'install-result.json'
        if (Test-Path -LiteralPath $mrPath) {
            try {
                $mr = Get-Content -LiteralPath $mrPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $result['ModsFailedComponent'] = [string]$mr.FailedComponent
                $result['ModsRollbackAttempted'] = $mr.RollbackAttempted
                $result['ModsRollbackSucceeded'] = $mr.RollbackSucceeded
                $result['ModsRollbackFailures'] = @($mr.RollbackFailures)
            } catch { Add-Warn ('读取 mods 结果失败: ' + $_.Exception.Message) }
        }
    }
    if ($rc -ne 0) {
        $detail = if ($result['ModsFailedComponent']) { '；component=' + $result['ModsFailedComponent'] } else { '' }
        $rb = if ($null -ne $result['ModsRollbackSucceeded']) { '；rollback=' + [bool]$result['ModsRollbackSucceeded'] } else { '' }
        throw ('mod 组件安装失败（exit={0}{1}{2}），请查看 mods 状态目录' -f $rc, $detail, $rb)
    }
    # v3.2.1：identity 三件套 postcheck（失败回滚/竞态导致丢失时自动补回）
    try { Repair-IdentityDropIn } catch { Add-Warn ('identity postcheck 异常: ' + $_.Exception.Message) }
    Install-WeLookBundle

    # ---------- FINAL-49/50：drop-in 组件（ui-home-complete/ui-l10n/cc-complete/welook-native4k）安装后逐文件校验 ----------
    $dropInResult = Test-DropInInstalled -DropInSpecs $dropInSpecs
    $result.DropInComponents = @($dropInResult.Components | ForEach-Object { $_.ComponentId + '=' + $(if ($_.AllOk) { 'verified(' + $_.Verified + '/' + $_.FileCount + ')' } else { 'FAIL(' + $_.Verified + '/' + $_.FileCount + ')' }) })
    $result.DropInVerifiedFiles = [int]$dropInResult.VerifiedFiles
    $result.DropInSelectedFiles = [int]$dropInSpecs.TotalFiles
    $result.DropInOk = [bool]$dropInResult.AllOk
    if ([int]$dropInSpecs.SelectedCount -gt 0) {
        Log ('drop-in 组件安装后校验: selected={0}, files={1}/{2}; designOverrides={3}' -f [int]$dropInSpecs.SelectedCount, [int]$dropInResult.VerifiedFiles, [int]$dropInSpecs.TotalFiles, $(if ($script:DesignOverrides.Count) { (@($script:DesignOverrides.Keys) -join ',') } else { '(none)' }))
        if (-not $dropInResult.AllOk) { Add-Fail ('drop-in 组件安装后校验失败: ' + (@($dropInResult.Problems) -join '; ')) }
        else { Log 'drop-in 组件安装后逐文件 hash 校验 PASS' }
    } else { Log '无 drop-in 组件被选中（跳过校验）' 'WARN' }
    # 兼容旧报告字段（ui-home-complete 单组件视图）
    $uiHomeInfo = @($dropInResult.Components | Where-Object { $_.ComponentId -eq 'ui-home-complete' })[0]
    if ($uiHomeInfo) {
        $result.UiHomeComplete = $(if ($uiHomeInfo.AllOk) { 'installed-verified' } else { 'payload-present-verify-failed' })
        $result['UiHomeCompleteFiles'] = [int]$uiHomeInfo.FileCount
        $result.UiHomeCompleteOk = [bool]$uiHomeInfo.AllOk
    } else {
        $result.UiHomeComplete = 'not-selected-or-missing'; $result.UiHomeCompleteFiles = 0; $result.UiHomeCompleteOk = $null
    }

    # 安装后断言：PCManager\HwMdcMod.dll 必须与 payload/designOverrides 版本一致（v3.0.0-r2 保活版 C5638F27，无瓦片注入）
    try {
        $expectedHwMdc = Get-DesignExpect -Rel 'HwMdcMod.dll' -Default 'C5638F27102C700F87E57AD4CC1776CE9D09251E3EA1E2D5001CEEF474BE1318'
        if (-not $expectedHwMdc) {
            $ovs = $v2manifest.payloadOverrides
            if ($ovs -and -not ($ovs -is [array])) { $ovs = @($ovs) }
            $hwOv = @($ovs | Where-Object { [string]$_.component -eq 'hwmdcmod' -and [string]$_.rel -eq 'HwMdcMod.dll' })[0]
            if ($hwOv) { $expectedHwMdc = [string]$hwOv.sha256 }
        }
        if ($expectedHwMdc) {
            $pcDirNow = Get-PcManagerExeDir
            $hwTarget = if ($pcDirNow) { Join-Path $pcDirNow 'HwMdcMod.dll' } else { $null }
            if (-not $hwTarget -or -not (Test-Path -LiteralPath $hwTarget)) { Add-Fail '安装后未找到 PCManager\HwMdcMod.dll，无法校验版本' }
            else {
                $hwActual = Get-Sha256 $hwTarget
                if ($hwActual -ne $expectedHwMdc) { Add-Fail ('安装后 HwMdcMod.dll hash 不匹配: ' + $hwActual + ' != ' + $expectedHwMdc) }
                else { Log ('安装后 HwMdcMod.dll 校验 PASS: {0}B/{1}' -f (Get-Item $hwTarget).Length, $hwActual) }
            }
        }
    } catch { Add-Fail ('安装后 HwMdcMod 校验异常: ' + $_.Exception.Message) }
    # FINAL-48/50：智慧快录 WeLook/Recorder（full=welook-native4k A4FF/5B08；lite=官方稳定 9666/0FD5）
    try {
        $pcDirW = Get-PcManagerExeDir
        $expectWe = Get-DesignExpect -Rel 'WeLook.exe' -Default '9666253FBA6CC71FF2B30A4095C7A819D7F88825C3D0A21E2E314A3D3EF1F25A'
        $expectRec = Get-DesignExpect -Rel 'Recorder.dll' -Default '0FD55B7F38AFD96D5ECF1F9314FAD94FEF549D3F63FB1DC634E61F4B4CE33BC8'
        foreach ($c in @(
            @{ Name='WeLook.exe'; Path=(Join-Path $pcDirW 'WeLook.exe'); Expect=$expectWe; Field='WeLookSha256' },
            @{ Name='Recorder.dll'; Path=(Join-Path $pcDirW 'Recorder.dll'); Expect=$expectRec; Field='RecorderSha256' }
        )) {
            if (Test-Path -LiteralPath $c.Path) {
                $h = Get-Sha256 $c.Path
                $result[$c.Field] = $h
                if ($h -ne $c.Expect) { Add-Fail ('智慧快录 hash 不匹配: ' + $c.Name + ' = ' + $h + '（期望 ' + $c.Expect + '）') }
                else { Log ($c.Name + ' 校验 PASS（' + $(if ($expectWe -ne '9666253FBA6CC71FF2B30A4095C7A819D7F88825C3D0A21E2E314A3D3EF1F25A') { 'native4k' } else { 'original_stable' }) + '）') }
            } else { Add-Fail ('未找到智慧快录文件: ' + $c.Path) }
        }
        $welookMode = if ($script:DesignOverrides -and $script:DesignOverrides.ContainsKey('WeLook.exe')) { 'native4k' } else { 'original_stable' }
        $result['WelookMode'] = $welookMode
        Log ('welook_mode=' + $welookMode)
    } catch { Add-Fail ('智慧快录校验异常: ' + $_.Exception.Message) }
    $result['WeLookStoppedForUpgrade'] = ([bool]$script:WeLookStoppedForUpgrade)
    # v3：identity-v2 core 断言（version.dll/HwPcModHook/HwPcModIdentityLoader）；旧 bootstrap core 必须不存在
    try {
        $pcDirC = Get-PcManagerExeDir
        $coreVer = if ($pcDirC) { Join-Path $pcDirC 'version.dll' } else { $null }
        $coreBoot = if ($pcDirC) { Join-Path $pcDirC 'huawei_pc_manager_bootstrap_core.dll' } else { $null }
        $coreExpect = 'CECE17960C1CFAC39927A0886964144D40AFD7B890FEF46030BF716FAB0D6CCC'
        try { $ovrVer = Get-ExpectOverrideSha -LeafName 'version.dll'; if ($ovrVer) { $coreExpect = $ovrVer; Log ('version.dll 期望 hash 由 post-install-expectations 覆盖: ' + $ovrVer) } } catch { }
        $remoteVerSha = $null
        $remoteHookSha = $null
        $remoteVerPath = Join-Path $modsDir 'remote-identity\version.dll'
        if (Test-Path -LiteralPath $remoteVerPath) {
            $remoteVerSha = Get-Sha256 $remoteVerPath
            $remoteHookSha = Get-Sha256 (Join-Path $modsDir 'remote-identity\HwPcModHook.dll')
            Log ('检测到 remote-identity 覆盖身份: ' + $remoteVerSha.Substring(0, 12))
        }
        if ($coreVer -and (Test-Path -LiteralPath $coreVer)) {
            $cvh = Get-Sha256 $coreVer
            $result['CleanPatchSha256'] = $cvh
            if ($cvh -ne $coreExpect -and $cvh -ne $remoteVerSha) { Add-Fail ('version.dll 不是允许的 identity 版本: ' + $cvh + ' != ' + $coreExpect + ' / ' + $remoteVerSha) }
            else { Log ('version.dll 校验 PASS: ' + $cvh) }
        } else { Add-Fail '安装后未找到 version.dll' }
        if ($coreBoot -and (Test-Path -LiteralPath $coreBoot)) { Add-Fail '旧 huawei_pc_manager_bootstrap_core.dll 仍存在' }
        else { Log '旧 huawei_pc_manager_bootstrap_core.dll 不存在（OK）' }
        if ($pcDirC) {
            foreach ($pair in @(
                @{ Name='HwPcModHook.dll'; Path=(Join-Path $pcDirC 'HwPcModHook.dll'); Expect='CECE17960C1CFAC39927A0886964144D40AFD7B890FEF46030BF716FAB0D6CCC' },
                @{ Name='HwPcModIdentityLoader.dll'; Path=(Join-Path $pcDirC 'HwPcModIdentityLoader.dll'); Expect='D74E13E0E92B17B1AF73618146F56BCEBD2C480DCCD4A1F84C97E02B855D0CA2' }
            )) {
                $pexpect = [string]$pair.Expect
                try { $ovrPair = Get-ExpectOverrideSha -LeafName $pair.Name; if ($ovrPair) { $pexpect = $ovrPair } } catch { }
                $acceptHook = @($pexpect)
                if ($pair.Name -eq 'HwPcModHook.dll' -and $remoteHookSha) { $acceptHook += $remoteHookSha }
                if (Test-Path -LiteralPath $pair.Path) { $ph = Get-Sha256 $pair.Path; if ($acceptHook -notcontains $ph) { Add-Fail ($pair.Name + ' hash 不匹配: ' + $ph + '（期望 ' + ($acceptHook -join ' / ') + '）') } else { Log ($pair.Name + ' 校验 PASS: ' + $ph) } }
                else { Add-Fail ('安装后未找到 ' + $pair.Name) }
            }
        }
    } catch { Add-Fail ('identity-v2 core 校验异常: ' + $_.Exception.Message) }
    Write-SafeWelookIni
    Set-WeLookRecordingDefaults
    Mark-Phase 'mods'
    Set-InstallProgress 'sound' 84 '增强组件已应用，正在配置音频与系统项…'

    # ---------- Phase 2.6：HUAWEI SOUND 组件（FINAL-49：完整安装默认包含；需 VB-CABLE + .NET 8） ----------
    $soundExit = $null
    $soundInstall = Join-Path (Join-Path $PackageDir 'sound') 'Install-Sound.ps1'
    if ($NoSound) {
        $result.SoundSkipReason = $(if ($InstallMode -eq 'lite') { 'lite-mode（精简安装不含 HUAWEI SOUND 音频增强）' } else { 'beta-default-no-vb-cable/sound' })
        Log ('HUAWEI SOUND：跳过（{0}）' -f $result.SoundSkipReason) 'WARN'
    } elseif (-not $pre.VbCable) {
        $result.SoundSkipReason = 'vb-cable-missing（未检测到 VB-CABLE 虚拟声卡）'
        Add-Warn 'HUAWEI SOUND：未检测到 VB-CABLE 虚拟声卡，跳过音频增强（可自行安装 VB-CABLE 后重跑 sound 组件）'
    } elseif (-not $pre.DotNet8) {
        $result.SoundSkipReason = 'dotnet8-missing（未检测到 .NET 8 运行时）'
        Add-Warn 'HUAWEI SOUND：未检测到 .NET 8 运行时（HwSoundDsp 为 net8.0 依赖），跳过音频增强（安装 .NET 8 后可重跑 sound 组件）'
    } elseif (-not (Test-Path -LiteralPath $soundInstall)) {
        $result.SoundSkipReason = 'payload-missing'
        Add-Warn 'HUAWEI SOUND：sound payload 缺失，跳过'
    } else {
        Log '调用 sound Install-Sound.ps1（完整安装默认包含 HUAWEI SOUND；VB-CABLE/.NET8 前置已满足）...' 'STEP'
        $sargs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $soundInstall, '-PackageDir', $PackageDir, '-PcManagerDir', (Get-PcManagerExeDir), '-BackupRoot', $BackupRoot, '-Yes')
        $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try { & powershell.exe @sargs 2>&1 | ForEach-Object { $l = [string]$_; if ($l.Trim()) { Log ('  [sound] ' + $l) } }; $soundExit = $LASTEXITCODE } finally { $ErrorActionPreference = $oldEap }
        if ($soundExit -ne 0) { Add-Fail ('sound 组件安装返回 exit={0}（详见 sound 状态目录）' -f $soundExit) }
        else { $result.SoundSkipReason = $null }
    }
    $result['SoundExitCode'] = $soundExit
    Mark-Phase 'sound'
    Set-InstallProgress 'post-start' 90 '正在启动电脑管家并复核组件…'

    # ---------- Phase 2.5：弹窗拦截默认开启（HKCU） ----------
    if (-not $NoPopUpBlocking) {
        try {
            $regPath = 'HKCU:\Software\Huawei\PCManager\PCOptimization'
            $prev = $null
            try { $prev = (Get-ItemProperty -Path $regPath -Name 'PopUpBlockingStatus' -ErrorAction Stop).PopUpBlockingStatus } catch { }
            if (-not (Test-Path -LiteralPath $regPath)) { $null = New-Item -Path $regPath -Force }
            Set-ItemProperty -Path $regPath -Name 'PopUpBlockingStatus' -Value 1 -Type DWord -Force
            Ensure-Dir $stateDir | Out-Null
            $prevPath = Join-Path $stateDir 'popup-blocking-prev.json'
            $prevObj = [ordered]@{ Key = $regPath; Name = 'PopUpBlockingStatus'; Previous = $prev; SetTo = 1; AppliedAt = (Get-Date).ToString('o') }
            [System.IO.File]::WriteAllText($prevPath, ($prevObj | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
            Log ('弹窗拦截已设为 1（原值={0}；记录: {1}）' -f $(if ($null -eq $prev) { '<不存在>' } else { $prev }), $prevPath)
        } catch { Add-Warn ('弹窗拦截写入失败: ' + $_.Exception.Message) }
    } else { Log '按 -NoPopUpBlocking 跳过弹窗拦截设置' }

    # ---------- Phase 2.7：无条件确保 HwSound 任务/DSP + no-bios 任务断言 ----------
    $null = Ensure-HwSoundTaskAndDsp
    Assert-NoBiosTask

    # ---------- Phase 2.9：恢复 mod 阶段暂停的服务 → 停兼容 watcher、清理残留、启动已打补丁 PCManager ----------
    if ($script:ModPhasePrepared) {
        $restoreRc = Restore-ModPhaseSnapshotWithRetry
        if ($restoreRc -eq 0) { $script:ModPhasePrepared = $false } else { throw ('prepare-mod-phase -Restore 失败，退出码 ' + $restoreRc) }
    }
    # RemotePC server is installed/registered before mods but intentionally left stopped
    # until remote-proxy has replaced its client DLL; start it only now.
    try {
        $rpSvc = Get-Service -Name 'RemotePC_Service' -ErrorAction SilentlyContinue
        if ($rpSvc -and $rpSvc.StartType -ne 'Disabled') {
            if ($rpSvc.Status -eq 'Stopped') {
                Start-Service -Name 'RemotePC_Service' -ErrorAction Stop
                Log 'RemotePC_Service 已启动（远程访问默认开启）'
            } elseif ($rpSvc.Status -eq 'StartPending') {
                $rpDeadline = (Get-Date).AddSeconds(15)
                do { Start-Sleep -Milliseconds 200; $rpSvc = Get-Service -Name 'RemotePC_Service' -ErrorAction SilentlyContinue } while ($rpSvc -and $rpSvc.Status -eq 'StartPending' -and (Get-Date) -lt $rpDeadline)
            }
            if ($rpSvc -and $rpSvc.Status -ne 'Running') { Add-Warn ('RemotePC_Service 未处于运行状态: ' + $rpSvc.Status) }
        }
    } catch { Add-Warn ('启动 RemotePC_Service 失败: ' + $_.Exception.Message) }
    Stop-CompatWatcher
    Stop-ResidualHuaweiInstances
    Assert-IdentityV2Base
    Assert-DesignComponents
    Restart-HwMdcUIForFirstRun
    if (-not $DryRun) {
        try {
            $firstRunLayoutState = Set-FirstRunDownloadLayout -Eligible $hwPcFirstRunEligible
            $result['FirstRunDownloadLayout'] = [string]$firstRunLayoutState
            Log ('First-run download checkbox: ' + $firstRunLayoutState)
        } catch {
            $result['FirstRunDownloadLayout'] = 'CheckFailed'
            Add-Warn ('First-run download checkbox: ' + $_.Exception.Message)
        }
        if ($hwPcFirstRunEligible -and $result['FirstRunDownloadLayout'] -cin 'Applied','AlreadyOff') {
            try {
                $firstRunPreferenceState = Initialize-FirstRunDownloadPreferences
                $result['FirstRunDownloadPreferences'] = [string]$firstRunPreferenceState
                Log ('First-run download preferences: ' + $firstRunPreferenceState)
            } catch {
                $result['FirstRunDownloadPreferences'] = 'CheckFailed'
                Add-Warn ('First-run download preferences: ' + $_.Exception.Message)
            }
        }
    }
    Start-PatchedPcManager
    Mark-Phase 'post-start'
    Set-InstallProgress 'report' 96 '安装主体完成，正在生成报告…'

    # ---------- Phase 2.94：post-start 后复置 update-lock 注册表（官方 PCManager 启动会把 AutoRepair 改回 1）----------
    try {
        $regKey = 'HKCU:\SOFTWARE\Huawei\PCManager\setting'
        if (-not (Test-Path -LiteralPath $regKey)) { $null = New-Item -Path $regKey -Force }
        Set-ItemProperty -Path $regKey -Name 'AutoUpdate' -Value 0 -Type DWord -Force -ErrorAction Stop
        Set-ItemProperty -Path $regKey -Name 'AutoRepair' -Value 0 -Type DWord -Force -ErrorAction Stop
        Log 'post-start：复置 HKCU AutoUpdate=0 / AutoRepair=0（幂等；官方偏好可能重置）'
    } catch { Add-Warn ('post-start 注册表复置失败: ' + $_.Exception.Message) }

    # ---------- Phase 2.95：post-start 后复应用 user-settings + 最终断言（v3.1.9） ----------
    # 原因：PCManager/HwShare 组件启动时会重写 HKCU\Software\Huawei\PCManager\setting\HwshareSwitchValue 等值，
    # 导致安装早期写入的 user-settings 被覆盖、组件断言误报 FAIL。此处按"先启动、再复应用、再断言"顺序。
    try {
        $usApply = 'C:\ProgramData\HwPcMod\installer\user-settings\apply-user-settings.ps1'
        if (Test-Path -LiteralPath $usApply) {
            Log 'post-start：复应用 user-settings（PCManager 启动可能重写 HwshareSwitchValue/AutoDiscovery）'
            $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $pUs = Start-Process -FilePath $psExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $usApply) -Wait -PassThru -WindowStyle Hidden
            Log ('post-start user-settings 复应用 exit=' + $pUs.ExitCode)
        }
    } catch { Add-Warn ('post-start user-settings 复应用失败: ' + $_.Exception.Message) }
    Assert-UpdateLock
    Assert-ComponentExpectations
    Assert-CloudEndpoints

    if ($fail.Count -gt 0) { throw ('最终校验失败: ' + ($fail -join '; ')) }
    $result.Success = $true

    # ---------- Phase 3：报告（FINAL-53：报告生成异常不得影响安装成功状态/不得写入 Failures） ----------
    try {
    Ensure-Dir $stateDir | Out-Null
    $state = [ordered]@{
        Kind = 'installer-v2-state'; Timestamp = (Get-Date).ToString('o'); Preset = $Preset; KillUpdateLevel = $KillUpdateLevel
        InstallMode = $InstallMode; InstallKind = $result.InstallKind
        PcManagerInstalledByUs = $result.PcManagerInstalledByUs; PcManagerVersionBefore = $result.PcManagerVersionBefore; PcManagerVersionAfter = $result.PcManagerVersionAfter
        PcManagerDir = $result.PcManagerDir; CustomDirRequested = $result.CustomDirRequested; CustomDirHonored = $result.CustomDirHonored
        ExeVersionMapping = $result.ExeVersionMapping; PrecheckSnapshot = $result.PrecheckSnapshot; PostcheckSnapshot = $result.PostcheckSnapshot
        CleanInstallVerified = $result.CleanInstallVerified; OfficialInstallerExitCodes = @($result.OfficialInstallerExitCodes)
        PcOptimizationFiles = $result.PcOptimizationFiles; PcOptimizationFallbackUsed = $result.PcOptimizationFallbackUsed
        DotNet8Present = $result.DotNet8Present; VbCablePresent = $result.VbCablePresent; SoundSkipReason = $result.SoundSkipReason
        SelectedComponents = @($result.SelectedComponents); ExcludedComponents = @($result.ExcludedComponents)
        DropInComponents = @($result.DropInComponents); DropInOk = $result.DropInOk; DesignOverrides = $result.DesignOverrides
        UiHomeComplete = $result.UiHomeComplete; UiHomeCompleteFiles = $result.UiHomeCompleteFiles
        WelookMode = $result.WelookMode
        ModsExitCode = $result.ModsExitCode; PackageDir = $PackageDir; Restart = [bool]$Restart; BackupRoot = $BackupRoot
        UpdateLockOk = $result.UpdateLockOk; UpdateLockDetail = $result.UpdateLockDetail
        ComponentExpectationsOk = $result.ComponentExpectationsOk
        PhaseTimings = $result.PhaseTimings; TotalSeconds = $result.TotalSeconds
    }
    $state['ReferenceBackupDir'] = $(if (Test-Path (Join-Path $stateDir 'reference-backup')) { Join-Path $stateDir 'reference-backup' } else { $null })
    [System.IO.File]::WriteAllText((Join-Path $stateDir 'installer-v2-state.json'), ($state | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
    $v2ptr = Join-Path $BackupRoot 'installer-v2-last-state.txt'
    [System.IO.File]::WriteAllText($v2ptr, ($stateDir + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    $md = [System.Collections.Generic.List[string]]::new()
    $md.Add('# HwPcMod v3（identity-v2 原生底座）安装报告'); $md.Add('')
    $md.Add(('- 结果: **{0}**；时间: {1}' -f $(if ($result.Success) { 'SUCCESS' } else { 'FAIL/PARTIAL' }), (Get-Date).ToString('o')))
    $md.Add(('- 安装模式: {0}（{1}）；安装类型: {2}；干净安装已验证: {3}' -f $InstallMode, $(if ($InstallMode -eq 'lite') { '精简：跳过 HUAWEI SOUND + 跳过 welook-native4k（官方稳定 1080p）' } else { '完整：welook-native4k 4K 工具包；HUAWEI SOUND 默认跳过（不依赖 VB-CABLE）' }), $result.InstallKind, ([bool]$result.CleanInstallVerified)))
    $md.Add(('- 选中组件: {0}' -f (@($result.SelectedComponents) -join ', ')))
    $md.Add(('- 排除组件: {0}' -f (@($result.ExcludedComponents) -join ', ')))
    $md.Add(('- PCManager: 安装前={0} → 安装后={1}（由本安装器安装={2}）；官方安装器退出码={3}；尝试={4}' -f $result.PcManagerVersionBefore, $result.PcManagerVersionAfter, $result.PcManagerInstalledByUs, (@($result.OfficialInstallerExitCodes) -join ','), (Get-IntValue $result.OfficialInstallAttempts)))
    $md.Add(('- PCManager exe版本={0}；版本映射={1}（official-build-fileversion-11=官方 C233 正常表现）' -f $result.PcManagerExeVersionAfter, $result.ExeVersionMapping))
    $md.Add(('- PCManager 实际目录: {0}；自定义目录请求={1}（{2}）；被接受={3}' -f $result.PcManagerDir, [bool]$result.CustomDirRequested, $(if ($result.CustomDirCheck) { $result.CustomDirCheck.Requested } else { '' }), $(if ($null -eq $result.CustomDirHonored) { 'n/a' } else { [bool]$result.CustomDirHonored })))
    $commonCfg = if (Get-PcManagerExeDir) { Join-Path (Join-Path (Get-PcManagerExeDir) 'config') 'commoncfg.xml' } else { $null }
    $autoUpdateOk = $false
    if ($commonCfg -and (Test-Path -LiteralPath $commonCfg)) { try { $autoUpdateOk = ([IO.File]::ReadAllText($commonCfg,[Text.Encoding]::UTF8) -match '<AutoUpdate>\s*0\s*</AutoUpdate>') } catch { } }
    $md.Add(('- update_mode=soft_off; force_artifacts_removed={0}; commoncfg_autoupdate={1}; hosts_clean={2}; urls_restored={3}; cloud_verified={4}; update_files_preserved=true' -f ([bool]$result.ForceArtifactsRemoved), ([bool]$autoUpdateOk), ([bool]$result.HostsClean), ([bool]$result.UrlsRestored), [bool]$result.CloudVerified))
    $md.Add(('- mod 预设={0}；kill-update={1}；mods exit={2}' -f $Preset, $KillUpdateLevel, $result.ModsExitCode))
    $md.Add(('- compat: watcher patched={0}; restored original MBAInstallPre={1}' -f (Get-IntValue $result.MbaWatcherPatched), (Get-IntValue $result.MbaOriginalRestored)))
    $md.Add(('- BIOS：HwPcMod-BiosSpoof task={0}（应不存在=True）；BIOS registry untouched={1}' -f ([bool]$result.HwPcModBiosSpoofTask), ([bool]$result.BiosRegistryUntouched)))
    $md.Add(('- identity_v2: version={0}; hook={1}; loader={2}; config_module={3}; ok={4}' -f $result.IdentityVersionSha, $result.IdentityHookSha, $result.IdentityLoaderSha, [bool]$result.IdentityConfigModule, [bool]$result.IdentityV2Ok))
    $md.Add(('- 官方数据修复: MachineTypeList={0}; FeatureSwitch={1}' -f $result.DataFixMachineTypeSha, $result.DataFixFeatureSwitchSha))
    $md.Add(('- 官方原版基线: ProductAdaptMgr={0}; ProductFeature={1}; OperationHomePage={2}; mainpage={3}' -f $result.BaselineProductAdaptSha, $result.BaselineProductFeatureSha, $result.BaselineOperationHomePageSha, $result.BaselineMainpageSha))
    $md.Add(('- welook_mode={0}; WeLook.exe={1}; Recorder.dll={2}; 4k_toolkit={3}' -f $(if ($result.WelookMode) { $result.WelookMode } else { 'unknown' }), $result.WeLookSha256, $result.RecorderSha256, $(if ($result.WelookMode -eq 'native4k') { 'installed' } else { 'skipped(lite)' })))
    $md.Add(('- WeLook/HwrecSettings stopped={0}' -f ([bool]$result.WeLookStoppedForUpgrade)))
    $md.Add(('- services stopped={0}' -f $(if ($result.ServicesStopped) { $result.ServicesStopped } else { '(none)' })))
    $md.Add(('- locked-by={0}; cleaned={1}' -f $(if ($result.LockedBy) { $result.LockedBy } else { '(none)' }), ([bool]$result.ModuleCleaned)))
    $md.Add(('- welook.ini safe defaults: preset=original fps=60 bitrate=5000000（无 width/height）；备份={0}' -f $result.WelookIniBackup))
    $md.Add(('- WeLook recordModel forced={0} (screen-only); recordbkModel=0；旧值备份={1}' -f (Get-IntValue $result.WeLookRecordModel), $result.WeLookRecordModelBackup))
    $md.Add(('- HwMdcUI restarted={0}; HwMdcMod loaded(check log MOD_COLOR_TOOL)={1}' -f ([bool]$result.HwMdcUIRestarted), ([bool]$result.HwMdcModLoaded)))
    $md.Add(('- design_core={0}; version={1}; hwmdcmod={2}; hwsettings={3}; setting2={4}; operationhomepage={5}; murocapi_intel={6}; recorder={7}; welook={8}; identity_config_module={9}; display_paired={10}; cc_expected=352x674' -f ([bool]$result.DesignCoreOk), $result.DesignCoreSha, $result.DesignHwMdcModSha, $result.DesignHwSettingsSha, $result.DesignSetting2Sha, $result.DesignOperationHomePageUISha, $result.DesignMurocapiIntelSha, $result.DesignRecorderSha, $result.DesignWeLookSha, [bool]$result.DesignIdentityConfigModule, $(if ($null -ne $result.DisplayMgmtPaired) { [bool]$result.DisplayMgmtPaired } else { 'n/a' })))
    $md.Add(('- drop-in 组件: {0}；校验文件={1}/{2}；ok={3}；designOverrides={4}' -f (@($result.DropInComponents) -join ', '), (Get-IntValue $result.DropInVerifiedFiles), (Get-IntValue $result.DropInSelectedFiles), $(if ($null -eq $result.DropInOk) { 'n/a' } else { [bool]$result.DropInOk }), $(if ($result.DesignOverrides) { (@($result.DesignOverrides.Keys) -join ', ') } else { '(none)' })))
    $md.Add(('- ui-home-complete: 已移除（v3：AI 空间改用原生 identity-v2 + MachineTypeList + 官方 OperationHomePage，无静态假 XML）'))
    if ($result.ComponentExpectationsOk -ne $null) { $md.Add(('- 组件断言（post-install-expectations）: ok={0}；条目={1}' -f [bool]$result.ComponentExpectationsOk, @($result.ComponentExpectations).Count)) }
    $md.Add(('- 官方组件 PCOptimization: PcOptimizationCenter={0}; 文件数={1}（目标 288）；netconf={2}; netconf_restored={3}; checks={4}; fallback_used={5}; fallback_exit={6}' -f ([bool]$result.PcOptimizationCenter), (Get-IntValue $result.PcOptimizationFiles), [bool]$result.PcOptimizationNetconf, [bool]$result.PcOptimizationNetconfRestored, (Get-IntValue $result.PcOptimizationAttempts), [bool]$result.PcOptimizationFallbackUsed, $(if ($null -eq $result.PcOptimizationFallbackExit) { 'n/a' } else { $result.PcOptimizationFallbackExit })))
    $script:phaseSummary = (@($script:PhaseTimings.Keys) | ForEach-Object { $_ + '=' + $script:PhaseTimings[$_] + 's' }) -join ', '
    $md.Add(('- 耗时: {0:N1}s（分阶段: {1}）；状态目录: `{2}`；备份根: `{3}`' -f ((Get-Date) - $script:InstallStart).TotalSeconds, $script:phaseSummary, $stateDir, $BackupRoot))
    $md.Add(('- update-lock: ok={0}；state={1}；network_policy={2}；autoupdate_zero={3}；integrity_table={4}；hosts_clean={5}；cloud_verified={6}' -f $(if ($null -eq $result.UpdateLockOk) { 'n/a' } else { [bool]$result.UpdateLockOk }), $(if ($result.UpdateLockDetail) { $result.UpdateLockDetail.StateFileStatus } else { 'n/a' }), $(if ($result.UpdateLockDetail) { $result.UpdateLockDetail.StateNetworkPolicy } else { 'n/a' }), $(if ($result.UpdateLockDetail) { $result.UpdateLockDetail.AutoUpdateZeroObserved } else { 'n/a' }), $(if ($result.UpdateLockDetail) { $result.UpdateLockDetail.IntegrityTablePresent } else { 'n/a' }), [bool]$result.HostsClean, [bool]$result.CloudVerified))
    $md.Add(('- 服务快照: pending_restore={0}; current={1}' -f $(if ($result.PendingServiceRestore) { $result.PendingServiceRestore } else { 'none' }), $(if ($result.PendingServiceSnapshot) { $result.PendingServiceSnapshot } else { '(restored)' })))
    $md.Add(('- mods: exit={0}; failed_component={1}; rollback={2}; state={3}' -f $(if ($null -eq $result.ModsExitCode) { 'n/a' } else { $result.ModsExitCode }), $(if ($result.ModsFailedComponent) { $result.ModsFailedComponent } else { 'none' }), $(if ($null -eq $result.ModsRollbackSucceeded) { 'n/a' } else { [bool]$result.ModsRollbackSucceeded }), $(if ($result.ModsStateDir) { $result.ModsStateDir } else { 'n/a' })))
    $md.Add(('- 云验收: CloudVerified={0}; status={1}; unknown={2}' -f [bool]$result.CloudVerified, $(if ($result.CloudDiagnostics) { $result.CloudDiagnostics.Status } else { 'Unknown' }), $(if ($result.CloudDiagnostics) { @($result.CloudDiagnostics.UnknownReasons) -join ',' } else { '' })))
    $md.Add('')
    $md.Add('## 安装后')
    $md.Add(('- 前置环境: .NET8={0}；VB-CABLE={1}；系统盘剩余={2}GB' -f ([bool]$result.DotNet8Present), ([bool]$result.VbCablePresent), $(if ($pre) { $pre.SystemDriveFreeGB } else { 'n/a' })))
    if ($result.SoundSkipReason) { $md.Add(('- HUAWEI SOUND：**未安装/已跳过**，原因: {0}' -f $result.SoundSkipReason)) }
    $md.Add(('- HUAWEI SOUND：任务 HwPcMod-HwSound={0}；DSP 运行={1}；dsp_count={2}；windowless_guard={3}；dsp_subsystem={4}' -f $result.HwSoundTaskOk, $result.HwSoundDspOk, (Get-IntValue $result.HwSoundDspCount), ([bool]$result.HwSoundWindowless), $result.HwSoundDspSubsystem))
    $md.Add(('- 首次运行：{0}' -f $result.FirstRunAgreementNote))
    $md.Add('- 首页「AI 空间」为**静态展示**（4 张 AI 卡 + AI 对话框），点击暂不可用，属已知限制（官方 OperationHomePage.dll 的 AI 模式被服务端门控）。')
    $md.Add('- 控制中心「摄像头/AI 慧眼」卡片需要摄像头硬件 + 对应过滤驱动才能出画面/特效；无摄像头机器点击会提示硬件/驱动问题。')
    $md.Add('- 4K 录制设置路径：控制中心 → 智慧快录 → 齿轮（设置）里选择 4K/1440p/自定义分辨率（完整安装）；精简安装保持官方稳定 1080p。')
    $md.Add('- 安装无需强制重启；**建议重启电脑（可选）**，或至少重启电脑管家（HwMdcCenter/HwMdcUI 需重读 HKFG 身份）')
    $md.Add('- 卸载：使用安装器卸载项；可选择是否一并卸载电脑管家')
    if ($fail.Count -gt 0) {
        $md.Add('')
        $md.Add('## 失败项（安装未完成）')
        foreach ($f in $fail) { $md.Add('- **FAIL: ' + $f + '**') }
    }
    [System.IO.File]::WriteAllText((Join-Path $stateDir 'INSTALL-V2-REPORT.md'), (($md -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
    Log ('Installer v3 安装完成；报告: ' + (Join-Path $stateDir 'INSTALL-V2-REPORT.md'))
    } catch {
        # FINAL-53：报告生成失败不影响安装成功判定，只记 Warnings（result JSON 仍会在 finally 写入）
        Add-Warn ('安装报告生成异常（安装结果以 install-v2-result.json 为准）: ' + $_.Exception.Message)
    }
}
catch {
    $result.Success = $false
    Add-Fail ('Installer v2 失败: ' + $_.Exception.Message)
    # R3-NETWORK：失败路径 best-effort 移除旧 fastfail（只做网络配置；绝不回写 loopback；不改变失败结论）
    try {
        if (Get-PcManagerExeDir) {
            Remove-ForceUpdateArtifacts
            Add-Warn '失败路径已执行旧 fastfail 网络恢复（best-effort）；详见 CloudMigration/HostsRemoval/CloudDiagnostics'
        }
    } catch { Add-Warn ('失败路径旧 fastfail 恢复异常: ' + $_.Exception.Message) }
    try {
        Ensure-Dir $stateDir | Out-Null
        $lines=[System.Collections.Generic.List[string]]::new()
        $lines.Add('# HwPcMod v3 安装失败报告'); $lines.Add('')
        $lines.Add('- 结果: **FAIL**')
        $lines.Add('- 时间: ' + (Get-Date).ToString('o'))
        $lines.Add('- 状态目录: `' + $stateDir + '`')
        $lines.Add('- 服务快照: `' + $(if ($script:PendingServiceSnapshot) { $script:PendingServiceSnapshot } else { '(none)' }) + '`')
        if ($result['ModsStateDir']) { $lines.Add('- mods 状态目录: `' + $result['ModsStateDir'] + '`') }
        if ($result['ModsFailedComponent']) { $lines.Add('- 失败组件: ' + $result['ModsFailedComponent']) }
        if ($null -ne $result['ModsRollbackSucceeded']) { $lines.Add('- mods 回滚: ' + $(if ([bool]$result['ModsRollbackSucceeded']) { '成功' } else { '不完整' })) }
        $lines.Add('- 云验收: CloudVerified=' + [bool]$result['CloudVerified'])
        $lines.Add('')
        $lines.Add('## 失败项')
        foreach ($f in @($fail)) { $lines.Add('- **FAIL: ' + $f + '**') }
        if ($result['ModsRollbackFailures']) {
            $lines.Add(''); $lines.Add('## mods 回滚失败')
            foreach ($r in @($result['ModsRollbackFailures'])) { $lines.Add('- ' + ($r | ConvertTo-Json -Compress -Depth 4)) }
        }
        if ($result['CloudDiagnostics']) {
            $lines.Add(''); $lines.Add('## 云诊断')
            $lines.Add('```json'); $lines.Add(($result['CloudDiagnostics'] | ConvertTo-Json -Depth 8)); $lines.Add('```')
        }
        $report=Join-Path $stateDir 'INSTALL-V2-REPORT.md'
        [IO.File]::WriteAllText($report, (($lines -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($true)))
        $result['FailureReport']=$report
    } catch { Add-Warn ('失败报告写入异常: ' + $_.Exception.Message) }
}
finally {
    if ($script:ModPhasePrepared) {
        try {
            $restoreRc = Restore-ModPhaseSnapshotWithRetry
            if ($restoreRc -ne 0) { throw ('prepare-mod-phase -Restore exit=' + $restoreRc) }
            $script:ModPhasePrepared = $false
        } catch { Add-Fail ('恢复 mod 阶段服务失败（保留快照供重试）: ' + $_.Exception.Message) }
    }
    if ($fail.Count -gt 0) { $result.Success = $false }
    $result.Failures = @($fail)
    try {
        $result.TotalSeconds = [math]::Round(((Get-Date) - $script:InstallStart).TotalSeconds, 2)
        $result.PhaseTimings = $script:PhaseTimings
        if (-not $result.PhaseTimings.Contains('report')) { $script:PhaseTimings['total'] = $result.TotalSeconds }
    } catch { }
    # FINAL-49：DryRun 不写真实备份区/状态指针（避免误报与污染），DryRun 的检查结果走退出码/控制台
    if (-not $DryRun) {
        try { Ensure-Dir $stateDir | Out-Null; [System.IO.File]::WriteAllText((Join-Path $stateDir 'install-v2-result.json'), ($result | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false))) } catch { }
    }
    # 包装器指定唯一结果文件，不通过历史指针推断本次安装。
    if ($ExitFile) {
        try {
            [System.IO.File]::WriteAllText($ExitFile, ($result | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
        } catch {
            $result.Success = $false
            Add-Fail ('写本次结果文件失败: ' + $_.Exception.Message)
        }
    }
    # FINAL-49：失败路径也写“最近状态指针”，供 Run-Install-V2.ps1 / setup 定位失败报告（此前只在成功路径写）
    if (-not $DryRun) {
        try { [System.IO.File]::WriteAllText((Join-Path $BackupRoot 'installer-v2-last-state.txt'), ($stateDir + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
    }
    Write-Host ''
    Set-InstallProgress 'finalize' 97 $(if ($result.Success) { '安装主体完成，正在清理并写入结果…' } else { '安装未完成，正在生成诊断信息…' })
    Write-Host ('Installer v2 结果: {0}；状态目录: {1}' -f $(if ($result.Success) { 'SUCCESS' } else { 'FAIL' }), $stateDir) -ForegroundColor $(if ($result.Success) { 'Green' } else { 'Red' })
    if ($fail.Count -gt 0) { foreach ($f in $fail) { Write-Host ('  - ' + $f) -ForegroundColor Yellow } }
}
exit $(if ($result.Success) { 0 } elseif ([string]$result['FailKind'] -eq 'lock') { 3 } else { 4 })

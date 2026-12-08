#requires -Version 5.1
<#
.SYNOPSIS
    Inno [Run] 包装器：调用 Install-V2.ps1，并把退出码/状态目录/报告路径持久化，供 setup [Code] 判定成功或失败。

.DESCRIPTION
    Inno Setup 的 [Run] 段不向脚本暴露子进程退出码，因此 FINAL-48 及更早版本存在
    “Install-V2 失败（exit 4）但 setup 仍显示安装成功”的假成功问题（审计 P0-2）。

    本包装器负责：
      1) 组装参数并调用 Install-V2.ps1（继承 setup 的管理员令牌，不二次提权）；
      2) 把结果写入 {PackageDir}\install-v2-exit.txt（Key=Value 单行格式，UTF-8 BOM，供 Inno Pascal
         LoadStringsFromFile 解析）：ExitCode / Success / Mode / Preset / FinishedAt / StateDir /
         Report / PcManagerDir / Failure；
      3) 失败时保存本次诊断和最近的子进程输出，并更新 %ProgramData%\HwPcMod\logs\install-v2-LAST-FAILURE.txt；
      4) 以与 Install-V2 相同的退出码退出（setup 侧仍以 install-v2-exit.txt 为准）。

.PARAMETER Mode
    full = 完整安装（全部增强组件 + HUAWEI SOUND 音频增强，需 VB-CABLE 与 .NET 8）；
    lite = 精简安装（跳过 HUAWEI SOUND，其余相同；对应 Install-V2 -NoSound）。

.PARAMETER ExitFile
    本次安装的回执路径（默认 {PackageDir}\install-v2-exit.txt）。
#>
[CmdletBinding()]
param(
    [ValidateSet('full', 'lite')][string]$Mode = 'full',
    [ValidateSet('same-as-current', 'safe-default')][string]$Preset = 'same-as-current',
    [string]$PcManagerDir = '',
    [string]$PackageDir = '',
    [switch]$Restart,
    [switch]$DryRun,
    [string]$ExitFile = ''
)

$ErrorActionPreference = 'Stop'
$wrapperStart = Get-Date
if ([string]::IsNullOrWhiteSpace($PackageDir)) { $PackageDir = $PSScriptRoot }
$PackageDir = [System.IO.Path]::GetFullPath($PackageDir).TrimEnd('\')
if ([string]::IsNullOrWhiteSpace($ExitFile)) { $ExitFile = Join-Path $PackageDir 'install-v2-exit.txt' }
$ExitFile = [System.IO.Path]::GetFullPath($ExitFile)
$installV2 = Join-Path $PackageDir 'Install-V2.ps1'
$installMode = if ($Mode -eq 'lite') { 'lite' } else { 'full' }

function Write-Utf8BomFile {
    param([string]$Path, [string]$Text)
    try {
        $dir = Split-Path -Parent $Path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
        [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($true)))
        return $true
    } catch { return $false }
}
function One-Line {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return (([string]$Text) -replace '[\r\n\t]+', ' ' -replace '\s{2,}', ' ').Trim()
}
function Get-FirstLine {
    param([string]$Path)
    try { return ((Get-Content -LiteralPath $Path -Raw -Encoding UTF8).Trim() -split "`r?`n")[0].Trim() } catch { return '' }
}

$stateDir = ''
$reportPath = ''
$pcDirActual = ''
$failureText = ''
$failurePhase = 'wrapper'
$mainDiagnostic = ''
$engineDiagnostic = ''
$popupDiagnostic = ''
$modsRecovery = ''
$exitCode = 90
$rebootRequired = $false
$attemptId = [guid]::NewGuid().ToString('N')
$resultFile = $ExitFile + '.' + $attemptId + '.result.json'
$recentOutput = [Collections.Generic.Queue[string]]::new()
$resultValid = $false
$engineExitCode = 0
$runtime = $null
$progressFile = Join-Path $env:ProgramData 'HwPcMod\install-progress.txt'
$consoleLog = Join-Path (Join-Path $env:ProgramData 'HwPcMod\logs') 'install-v2-console-LAST.log'

function Write-InstallProgress {
    param([string]$Phase, [int]$Percent, [string]$Message)
    try {
        $dir = Split-Path -Parent $progressFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
        $text = 'Phase=' + $Phase + "`r`n" + 'Percent=' + [int]$Percent + "`r`n" +
            'Message=' + (([string]$Message) -replace '[\r\n]+', ' ').Trim() + "`r`n" +
            'UpdatedAt=' + (Get-Date).ToString('o') + "`r`n"
        [IO.File]::WriteAllText($progressFile, $text, (New-Object Text.UTF8Encoding($false)))
    } catch { }
}
function Invoke-LoggedPowerShell {
    param([string[]]$ArgumentList, [ref]$FirstDiagnostic, [ref]$PopupDiagnostic)
    $first = ''
    $expectFileDetail = $false
    $inPopupStep = $false
    $popupCause = ''
    $lastChildLine = ''
    $confirmedPopup = ''
    $writer = $null
    try {
        $dir = Split-Path -Parent $consoleLog
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
        $writer = New-Object System.IO.StreamWriter($consoleLog, $true, (New-Object System.Text.UTF8Encoding($false)))
    } catch { $writer = $null }
    $oldEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & (Join-Path $PSHOME 'powershell.exe') @ArgumentList 2>&1 | ForEach-Object {
            $s = [string]$_
            if ($recentOutput.Count -eq 48) { [void]$recentOutput.Dequeue() }
            $recentOutput.Enqueue($s.Substring(0, [Math]::Min($s.Length, 700)))
            # Capture the original component exception before rollback messages or a long
            # tail displace it. Only the child launched for this invocation is observed.
            if ($null -ne $PopupDiagnostic -and $s -match '^(?:\[\d\d:\d\d:\d\d\]\s+\[INFO\]\s+\[mods\]\s+)?(?:\[\d\d:\d\d:\d\d\]\s+\[ERROR\]\s+|ERROR:\s*)?\[PopupGuard\]\s*(\S.*)$') {
                $message = One-Line $Matches[1]
                $confirmedPopup = $message.Substring(0, [Math]::Min($message.Length, 280))
            } elseif ($null -ne $PopupDiagnostic -and $s -match '^\[\d\d:\d\d:\d\d\]\s+\[INFO\]\s+\[mods\]\s+\[\d\d:\d\d:\d\d\]\s+(.*)$') {
                $modLine = $Matches[1]
                if ($modLine -match '^\[STEP\]\s+\[\d+/\d+\]\s+' -or $modLine -match '^\[INFO\]\s+(?:已选组件:|华为电脑管家增强安装包 安装器 v\S+ 开始)') {
                    $inPopupStep = $modLine -match '^\[STEP\]\s+\[\d+/\d+\]\s+popupguard:'
                    $popupCause = ''
                    $lastChildLine = ''
                    $confirmedPopup = ''
                } elseif ($inPopupStep -and $modLine -match '^\[INFO\]\s+\[run\]\s+(\S.*)$') {
                    $message = One-Line $Matches[1]
                    if ($message -match '^\[PopupGuard\]\s*(\S.*)$') {
                        $cause = $Matches[1]
                        $popupCause = $cause.Substring(0, [Math]::Min($cause.Length, 280))
                    } elseif ($message -match '^(所在位置|At\s)' -and !$popupCause) {
                        $popupCause = $lastChildLine
                    } elseif ($message -notmatch '^(\+|~|CategoryInfo|FullyQualifiedErrorId)') {
                        $lastChildLine = $message.Substring(0, [Math]::Min($message.Length, 280))
                    }
                } elseif ($inPopupStep -and $modLine -match '^\[ERROR\]\s+步骤失败[（(]popupguard[）)]\s*[:：]\s*(.+)$') {
                    $stepError = $Matches[1].Trim()
                    if ($popupCause) { $confirmedPopup = $popupCause }
                    elseif ($stepError -notmatch '^脚本退出码\s+\d+') { $confirmedPopup = $stepError.Substring(0, [Math]::Min($stepError.Length, 280)) }
                    $inPopupStep = $false
                }
            }
            if (!$first -and ($s -match '^\s*(ERROR:|\[\d\d:\d\d:\d\d\]\s*\[ERROR\])' -or ($_ -is [Management.Automation.ErrorRecord] -and $s.Trim()))) {
                $first = One-Line $s
                $expectFileDetail = $s -match '^\s*ERROR:\s*payload\s+完整性校验失败'
            } elseif ($expectFileDetail -and $s.Trim()) {
                if ($s -match '^\s*-\s+(.+)$') { $first += ' ' + (One-Line $Matches[1]) }
                $expectFileDetail = $false
            }
            if ($writer) { try { $writer.WriteLine($s) } catch { } }
            Write-Host $s
        }
        $rc = [int]$LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEap
        if ($null -ne $FirstDiagnostic) { $FirstDiagnostic.Value = $first.Substring(0,[Math]::Min($first.Length,900)) }
        if ($null -ne $PopupDiagnostic) { $PopupDiagnostic.Value = $confirmedPopup }
        if ($writer) { try { $writer.Dispose() } catch { } }
    }
    return $rc
}

try {
    Write-InstallProgress 'starting' 2 '正在准备安装…'
    try { $null = New-Item -ItemType Directory -Path (Split-Path -Parent $consoleLog) -Force; [IO.File]::WriteAllText($consoleLog, '', (New-Object Text.UTF8Encoding($false))) } catch { }
    Write-Host ('=' * 96)
    Write-Host ('[Run-Install-V2] 包装器开始（Mode={0}, Preset={1}, PackageDir={2}, DryRun={3}）' -f $installMode, $Preset, $PackageDir, [bool]$DryRun)
    if (-not (Test-Path -LiteralPath $installV2)) { throw ('Install-V2.ps1 不存在: ' + $installV2) }

    $ivArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installV2,
                '-PackageDir', $PackageDir,
                '-Preset', $Preset,
                '-KillUpdateLevel', 'None',
                '-InstallMode', $installMode,
                '-ExitFile', $resultFile,
                '-Yes')
    if (-not [string]::IsNullOrWhiteSpace($PcManagerDir)) { $ivArgs += @('-PcManagerDir', $PcManagerDir) }
    # 2.0 完整版检测由 Install-V2.ps1 原生处理（跳过 1.1 popupguard，不传无效 -Exclude 参数）
    if ($installMode -eq 'lite') { $ivArgs += '-NoSound' }
    if ($Restart) { $ivArgs += '-Restart' }
    if ($DryRun) { $ivArgs += '-DryRun' }

Write-Host ('[Run-Install-V2] 调用: powershell.exe ' + ($ivArgs -join ' '))
    $exitCode = Invoke-LoggedPowerShell -ArgumentList $ivArgs -FirstDiagnostic ([ref]$mainDiagnostic) -PopupDiagnostic ([ref]$popupDiagnostic)
    Write-Host ('[Run-Install-V2] Install-V2 退出码: {0}（耗时 {1:N1}s）' -f $exitCode, ((Get-Date) - $wrapperStart).TotalSeconds)
}
catch {
    $failureText = One-Line $_.Exception.Message
    Write-Host ('[Run-Install-V2] 包装器异常: ' + $failureText) -ForegroundColor Red
    if ($exitCode -eq 0) { $exitCode = 90 }
}

# 只接受通过本次唯一 ExitFile 返回的结果；禁止历史状态指针回退。
try {
    if (-not (Test-Path -LiteralPath $resultFile)) { throw 'Install-V2 本次结果缺失' }
    if ((Get-Item -LiteralPath $resultFile).LastWriteTime -lt $wrapperStart) { throw 'Install-V2 本次结果过期' }
    $rj = Get-Content -LiteralPath $resultFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($rj.Kind -ne 'installer-v2-install' -or ([datetime]$rj.Timestamp) -lt $wrapperStart -or
        [string]$rj.PackageDir -ne $PackageDir -or [bool]$rj.DryRun -ne [bool]$DryRun) { throw 'Install-V2 结果与本次调用不匹配' }
    $stateDir = [string]$rj.StateDir
    $pcDirActual = [string]$rj.PcManagerDir
    if ($rj.RebootRequired -eq $true) { $rebootRequired = $true }
    if ($stateDir) {
        $rep = Join-Path $stateDir 'INSTALL-V2-REPORT.md'
        if (Test-Path -LiteralPath $rep) { $reportPath = $rep }
    }
    if ($rj.Success -ne $true -or @($rj.Failures).Count -gt 0) {
        if (!$failureText) {
            $failurePhase = 'main'
            $firstFailure = @($rj.Failures | Where-Object { ![string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -First 1)
            $failureText = if ($firstFailure.Count) { One-Line ([string]$firstFailure[0]) } elseif ($mainDiagnostic) { $mainDiagnostic } else { '主安装返回失败，详细信息见本次控制台记录。' }
            $failedComponent = if ($rj.ModsFailedComponent) { $rj.ModsFailedComponent } else { $rj.FailedComponent }
            if ($failedComponent -eq 'popupguard' -or (!$failedComponent -and $rj.ModsExitCode -gt 0 -and $popupDiagnostic)) {
                if ($popupDiagnostic) { $failureText = '弹窗拦截组件安装失败。' + $popupDiagnostic }
                if ($rj.ModsRollbackAttempted -is [bool]) {
                    if (!$rj.ModsRollbackAttempted) { $modsRecovery = '本次未执行组件回滚。' }
                    elseif ($rj.ModsRollbackSucceeded -is [bool]) {
                        $modsRecovery = if ($rj.ModsRollbackSucceeded) { '组件安装器报告回滚成功。' } else { '组件安装器报告回滚未完整完成。' }
                    }
                }
            }
        }
        throw 'Install-V2 本次结果报告失败'
    }
    $resultValid = $true
} catch {
    if (!$failureText) {
        if ($exitCode -ne 0) {
            $failurePhase = 'main'
            $failureText = if ($mainDiagnostic) { $mainDiagnostic } else { '主安装退出码 ' + $exitCode + '。' + (One-Line $_.Exception.Message) }
        } else {
            $failurePhase = 'receipt'
            $failureText = One-Line $_.Exception.Message
        }
    }
    if ($exitCode -eq 0) { $exitCode = 91 }
}

# 录制引擎是必需步骤：主安装失败时不得运行，DryRun 不执行安装。
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $engineDir = Join-Path $PackageDir 'engine-runtime'
        . (Join-Path $engineDir 'RecorderVCRuntime.ps1')
        $bundledRuntime = Join-Path $engineDir 'redist\VC_redist.x64.exe'
        if (!(Test-Path -LiteralPath $bundledRuntime -PathType Leaf)) { $bundledRuntime = '' }
        $runtime = Invoke-HwPcRecorderVCRuntime -InstallerPath $bundledRuntime
        Write-Host ("[Run-Install-V2] Recorder VC x64: {0}; before={1}; missing={2}; vendor={3}" -f $runtime.State,($runtime.InitialMissing -join ','),($runtime.Missing -join ','),$runtime.VendorExit)
        if ($runtime.RebootRequired) { $rebootRequired = $true }
        if (!$runtime.Ready -and $runtime.RebootRequired) { throw ('Microsoft Visual C++ x64 运行库需要重启才能完成安装。请重启 Windows 后重新运行安装程序。待就绪的库：' + ($runtime.Missing -join ', ')) }
        if (!$runtime.Ready) { throw ('录制引擎所需的 Microsoft Visual C++ x64 运行库未就绪。' + ($runtime.Missing -join ', ') + ' ' + $runtime.Detail) }
        $engineInstaller = Join-Path $engineDir 'Install-NativeEngine.ps1'
        if (-not (Test-Path -LiteralPath $engineInstaller)) { throw ('录制引擎安装脚本缺失: ' + $engineInstaller) }
        $engineArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $engineInstaller, '-PackageDir', $engineDir, '-Force')
        Write-InstallProgress 'engine' 96 '正在安装录制引擎…'
        $engineExitCode = Invoke-LoggedPowerShell -ArgumentList $engineArgs -FirstDiagnostic ([ref]$engineDiagnostic)
        if ($engineExitCode -ne 0) { throw ('录制引擎安装失败 exit=' + $engineExitCode) }
    } catch {
        $failurePhase = 'recorder'
        $failureText = if ($engineDiagnostic) { $engineDiagnostic } else { One-Line $_.Exception.Message }
        $exitCode = if ($null -ne $engineExitCode -and $engineExitCode -ne 0) { $engineExitCode } else { 92 }
    }
}
# 超级终端/华为分享启动时的桌面诊断监听（非致命）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $liveInstaller = Join-Path (Join-Path $PackageDir 'extras\diag') 'Install-LiveDiagWatcher.ps1'
        if (Test-Path -LiteralPath $liveInstaller) {
            $liveArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$liveInstaller,'-NoPause')
            $liveExit = Invoke-LoggedPowerShell -ArgumentList $liveArgs
            Write-Host ('[Run-Install-V2] 实时诊断监听 exit=' + $liveExit)
        }
    } catch {
        Write-Host ('[Run-Install-V2] 实时诊断监听异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}
# 正式版安装提速：仅在用户显式开启“持续自动诊断”时才初始化旧 Beta 诊断目录
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun -and (Test-Path -LiteralPath 'C:\ProgramData\HwPcMod\live-diag\continuous-desktop-diag.flag')) {
    try {
        $betaInit = Join-Path (Join-Path $PackageDir 'extras\diag') 'Initialize-BetaDesktop.ps1'
        if (Test-Path -LiteralPath $betaInit) {
            $betaArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$betaInit,'-PackageDir',$PackageDir)
            $betaExit = Invoke-LoggedPowerShell -ArgumentList $betaArgs
            Write-Host ('[Run-Install-V2] 持续诊断目录初始化 exit=' + $betaExit)
        }
    } catch {
        Write-Host ('[Run-Install-V2] 持续诊断目录初始化异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}
# 统一由 Cleanup-Legacy.ps1 清理旧版本遗留文件，不重启服务。

# 升级清理：删除上一版本遗留代理和多余程序文件
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $cleanupScript = Join-Path (Join-Path (Join-Path $PackageDir 'extras') 'cleanup') 'Cleanup-Legacy.ps1'
        if (Test-Path -LiteralPath $cleanupScript) {
            $cleanupArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$cleanupScript,'-AppDir',$PackageDir,'-PcManagerDir',(Join-Path $env:ProgramFiles 'Huawei\PCManager'),'-NoPause')
            $cleanupExit = Invoke-LoggedPowerShell -ArgumentList $cleanupArgs
            Write-Host ('[Run-Install-V2] 旧版残留清理 exit=' + $cleanupExit)
        }
    } catch {
        Write-Host ('[Run-Install-V2] 旧版残留清理异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# P2P 承载按模式在安装尾部应用（不再无条件执行 Repair-WifiP2P）

# 平板镜像/扩展运行环境修复（非致命；主安装成功后才执行）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $tabletScript = Join-Path (Join-Path $PackageDir 'extras\tablet') 'Repair-TabletRuntime.ps1'
        if (Test-Path -LiteralPath $tabletScript) {
            Write-InstallProgress 'tablet' 98 '正在修复平板镜像/扩展运行环境…'
            $tabletArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$tabletScript,'-PcManagerDir',(Join-Path $env:ProgramFiles 'Huawei\PCManager'),'-NoPause')
            $tabletExit = Invoke-LoggedPowerShell -ArgumentList $tabletArgs
            Write-Host ('[Run-Install-V2] 平板运行环境修复 exit=' + $tabletExit)
        }
    } catch {
        Write-Host ('[Run-Install-V2] 平板运行环境修复异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}
if ($exitCode -ne 0 -and [string]::IsNullOrWhiteSpace($failureText)) {
    $failurePhase = 'main'
    $failureText = if ($mainDiagnostic) { $mainDiagnostic } else { ('安装脚本返回退出码 {0}（DryRun 校验失败或安装失败；详见安装报告/状态目录）' -f $exitCode) }
}

$success = ($exitCode -eq 0)
if ($success) { Write-InstallProgress 'finalize' 100 '安装完成，正在关闭…' }
else { Write-InstallProgress 'failed' 100 ('安装失败：' + $failureText) }
$lines = @(
    ('ExitCode=' + $exitCode),
    ('EngineExitCode=' + $engineExitCode),
    ('ResultFile=' + $resultFile),
    ('Success=' + $(if ($success) { 1 } else { 0 })),
    ('Mode=' + $installMode),
    ('Preset=' + $Preset),
    ('DryRun=' + $(if ($DryRun) { 1 } else { 0 })),
    ('FinishedAt=' + (Get-Date).ToString('o')),
    ('StateDir=' + (One-Line $stateDir)),
    ('Report=' + (One-Line $reportPath)),
    ('PcManagerDir=' + (One-Line $pcDirActual)),
    ('Failure=' + (One-Line $failureText)),
    ('RebootRequired=' + $(if ($rebootRequired) { 1 } else { 0 })),
    ('PackageDir=' + $PackageDir)
)
if (!$success) { $lines += ('FailurePhase=' + $failurePhase) }
if ($null -ne $runtime) {
    $lines += 'RecorderVCRuntimeState=' + $runtime.State
    $lines += 'RecorderVCRuntimeInitiallyMissing=' + ($runtime.InitialMissing -join ',')
    $lines += 'RecorderVCRuntimeMissing=' + ($runtime.Missing -join ',')
    $lines += 'RecorderVCRuntimeVendorExit=' + $runtime.VendorExit
}
if ($modsRecovery) { $lines += ('ComponentRollback=' + $modsRecovery) }
$written = Write-Utf8BomFile -Path $ExitFile -Text (($lines -join "`r`n") + "`r`n")
if ($written) { Write-Host ('[Run-Install-V2] 已写入退出码文件: ' + $ExitFile) }
# 诊断留存：安装器 {tmp} 退出后回执会被删除，复制一份到日志目录便于定位“回执校验失败”
if ($written) {
    try {
        $diagDir = Join-Path $env:ProgramData 'HwPcMod\logs'
        if (-not (Test-Path -LiteralPath $diagDir)) { $null = New-Item -ItemType Directory -Path $diagDir -Force }
        Copy-Item -LiteralPath $ExitFile -Destination (Join-Path $diagDir 'install-v2-exit-LAST.txt') -Force
    } catch { }
}
else {
    Write-Host ('[Run-Install-V2] 写入退出码文件失败: ' + $ExitFile) -ForegroundColor Red
    $success = $false
    if ($exitCode -eq 0) { $exitCode = 93 }
    if (!$failureText) { $failurePhase = 'receipt'; $failureText = '包装器无法持久化本次安装结果' }
}

# Intel MurocApi 兼容层（非阻断；非 Intel 机器自动跳过）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $murocFix = Join-Path (Join-Path $PackageDir 'extras\murocapi-compat') 'Install-MurocApiCompat.ps1'
        if (Test-Path -LiteralPath $murocFix) {
            $murocExit = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$murocFix)
            Write-Host ('[Run-Install-V2] MurocApi compat exit=' + $murocExit)
        }
    } catch {
        Write-Host ('[Run-Install-V2] MurocApi compat 异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}


# 应用蓝牙广播模式：首次安装默认 auto；升级仅保留用户在维护中心显式选择的模式，
# 防止旧版卸载残留的 mode=native 毒化重装
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $bleModeConfig = 'C:\ProgramData\HwPcMod\ble-mode.json'
        $bleModeScript = Join-Path (Join-Path $PackageDir 'extras\ble-mode') 'Set-BleMode.ps1'
        $bleMode = 'auto'
        $bleExtraArgs = @()
        if (Test-Path -LiteralPath $bleModeConfig) {
            try {
                $bleObj = Get-Content -LiteralPath $bleModeConfig -Raw -Encoding UTF8 | ConvertFrom-Json
                $existing = [string]$bleObj.mode
                $modeSrc = if ($bleObj.PSObject.Properties.Name -contains 'modeSource') { [string]$bleObj.modeSource } else { '' }
                if ($modeSrc -eq 'user' -and $existing -in @('auto','native','compat','lab')) {
                    $bleMode = $existing
                    $bleExtraArgs = @('-UserExplicit')
                } elseif ($existing -and $existing -ne 'auto') {
                    Write-Host ('[Run-Install-V2] 检测到非用户显式 BLE 模式 (' + $existing + '，可能来自旧版卸载残留)，重置为 auto')
                }
            } catch { }
        }
        if (Test-Path -LiteralPath $bleModeScript) {
            $bleExit = Invoke-LoggedPowerShell -ArgumentList (@('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$bleModeScript,'-Mode',$bleMode) + $bleExtraArgs)
            Write-Host ('[Run-Install-V2] BLE mode apply=' + $bleMode + ' exit=' + $bleExit)
        } else {
            Write-Host '[Run-Install-V2] BLE mode component missing; skip'
        }
    } catch {
        Write-Host ('[Run-Install-V2] BLE mode 应用异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# 应用 P2P 承载模式：默认 auto；升级仅保留用户在维护中心显式选择的 p2p 模式，
# 防止旧版卸载残留的 p2p=native 毒化重装
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $p2pModeConfig = 'C:\ProgramData\HwPcMod\ble-mode.json'
        $p2pModeScript = Join-Path (Join-Path $PackageDir 'extras\p2p') 'Set-P2pMode.ps1'
        $p2pMode = 'auto'
        $p2pExtraArgs = @()
        if (Test-Path -LiteralPath $p2pModeConfig) {
            try {
                $p2pObj = Get-Content -LiteralPath $p2pModeConfig -Raw -Encoding UTF8 | ConvertFrom-Json
                $existingP2p = [string]$p2pObj.p2p
                $p2pSrc = if ($p2pObj.PSObject.Properties.Name -contains 'p2pSource') { [string]$p2pObj.p2pSource } else { '' }
                if ($p2pSrc -eq 'user' -and $existingP2p -in @('auto','native','compat','lab')) {
                    $p2pMode = $existingP2p
                    $p2pExtraArgs = @('-UserExplicit')
                } elseif ($existingP2p -and $existingP2p -ne 'auto') {
                    Write-Host ('[Run-Install-V2] 检测到非用户显式 P2P 模式 (' + $existingP2p + '，可能来自旧版卸载残留)，重置为 auto')
                }
            } catch { }
        }
        if (Test-Path -LiteralPath $p2pModeScript) {
            $p2pExit = Invoke-LoggedPowerShell -ArgumentList (@('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$p2pModeScript,'-Mode',$p2pMode) + $p2pExtraArgs)
            Write-Host ('[Run-Install-V2] P2P mode apply=' + $p2pMode + ' exit=' + $p2pExit)
        } else {
            Write-Host '[Run-Install-V2] P2P mode component missing; skip'
        }
    } catch {
        Write-Host ('[Run-Install-V2] P2P mode 应用异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# HwMirror / HardwareHal 崩溃修复（非阻断；仅匹配已知版本时打补丁）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $hmFix = Join-Path (Join-Path $PackageDir 'extras\hwmirror-fix') 'Patch-HwMirrorHardwareHal.ps1'
        if (Test-Path -LiteralPath $hmFix) {
            $dry = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$hmFix,'-DryRun')
            Write-Host ('[Run-Install-V2] HwMirror HardwareHal dry-run exit=' + $dry)
            if ($dry -eq 0) {
                $fix = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$hmFix)
                Write-Host ('[Run-Install-V2] HwMirror HardwareHal fix exit=' + $fix)
            } else {
                Write-Host '[Run-Install-V2] HwMirror HardwareHal 版本不匹配，跳过'
            }
        }
    } catch {
        Write-Host ('[Run-Install-V2] HwMirror HardwareHal 修复异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# 平板协同独显绕过 + 协同网络守护（签名安全内存代理 wtsapi32.dll：VPN 隔离 / WiFiCx P2P / SoftBus LAN IP / 独显检查绕过，非阻断）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $gpuFix = Join-Path (Join-Path $PackageDir 'extras\tablet-gpu-bypass') 'Install-TabletGpuBypass.ps1'
        if (Test-Path -LiteralPath $gpuFix) {
            $gpuRc = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$gpuFix,'-Mode','Install','-NoPause')
            Write-Host ('[Run-Install-V2] NetGuard & Tablet GPU proxy exit=' + $gpuRc)
        }
    } catch {
        Write-Host ('[Run-Install-V2] NetGuard & Tablet GPU proxy 异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# 本机唯一统一身份（根治双 SN 分裂与全网撞车导致的靠近发现/NFC 0x7A000042 认证失败，不改任何华为官方签名文件，非阻断）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $idFix = Join-Path (Join-Path $PackageDir 'extras\unified-identity') 'Apply-UnifiedIdentity.ps1'
        if (Test-Path -LiteralPath $idFix) {
            $nfcUpd = Join-Path (Join-Path $PackageDir 'mods\nfcqr') 'update-nfc-qr.ps1'
            $idRc = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$idFix,'-Mode','Apply','-NoPause','-NoLaunchUI','-PcManagerDir',$PcManagerDir,'-NfcScript',$nfcUpd)
            Write-Host ('[Run-Install-V2] Unified per-machine identity exit=' + $idRc)
        }
    } catch {
        Write-Host ('[Run-Install-V2] Unified per-machine identity 异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# Windows 防火墙全网络放行规则（Domain/Private/Public，解决公用网络/校园网下多屏协同与华为分享入站被拦截，非阻断）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $fwScript = Join-Path (Join-Path $PackageDir 'extras\p2p') 'Ensure-FirewallRules.ps1'
        if (Test-Path -LiteralPath $fwScript) {
            $fwRc = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$fwScript,'-PCManagerDir',(Join-Path $env:ProgramFiles 'Huawei\PCManager'))
            Write-Host ('[Run-Install-V2] Firewall rules apply exit=' + $fwRc)
        }
    } catch {
        Write-Host ('[Run-Install-V2] Firewall rules 异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# 华为分享无缝兼容通道（无白名单：默认 auto 零占用待机，仅在原生 BLE HCI 实测失败或无无线/蓝牙网卡时自动接管，非阻断）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $scScript = Join-Path (Join-Path $PackageDir 'extras\share-compat') 'Install-ShareCompatChannel.ps1'
        if (Test-Path -LiteralPath $scScript) {
            $scRc = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$scScript,'-PCManagerDir',(Join-Path $env:ProgramFiles 'Huawei\PCManager'))
            Write-Host ('[Run-Install-V2] Share compat channel deploy exit=' + $scRc)
        }
    } catch {
        Write-Host ('[Run-Install-V2] Share compat channel 异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# 华为电脑管家流光版 1.1 流畅度、响应度与低占用优化（IFEO 多屏协同优先级 + 过期日志清理 + 零后台闲置进程，非阻断）
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    try {
        $perfScript = Join-Path (Join-Path $PackageDir 'extras\diag') 'Optimize-PCManagerPerf.ps1'
        if (Test-Path -LiteralPath $perfScript) {
            $perfRc = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$perfScript,'-Apply')
            Write-Host ('[Run-Install-V2] PCManager perf optimize exit=' + $perfRc)
        }
    } catch {
        Write-Host ('[Run-Install-V2] PCManager perf optimize 异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

# 发布版诊断日志策略：默认不再在用户桌面自动生成/常驻诊断 zip，也不耗时汇总 Beta 反馈目录（保持桌面整洁、加快安装速度）；
# 用户可随时在维护中心一键收集诊断日志，或在维护中心开启“持续自动诊断”开关。
if ($exitCode -eq 0 -and $resultValid -and -not $DryRun) {
    if (Test-Path -LiteralPath 'C:\ProgramData\HwPcMod\live-diag\continuous-desktop-diag.flag') {
        try {
            $betaUpdate = Join-Path (Join-Path $PackageDir 'extras\diag') 'Update-BetaBundle.ps1'
            if (Test-Path -LiteralPath $betaUpdate) {
                $betaArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$betaUpdate,'-PackageDir',$PackageDir,'-PcManagerDir',(Join-Path $env:ProgramFiles 'Huawei\PCManager'))
                $betaExit = Invoke-LoggedPowerShell -ArgumentList $betaArgs
                Write-Host ('[Run-Install-V2] 后台诊断组件更新 exit=' + $betaExit)
            }
        } catch {
            Write-Host ('[Run-Install-V2] 后台诊断组件更新异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
        }
        try {
            $bundleScript = Join-Path (Join-Path $PackageDir 'extras\diag') 'Collect-DesktopBundle.ps1'
            if (Test-Path -LiteralPath $bundleScript) {
                $bundleExit = Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$bundleScript,'-AppDir',$PackageDir,'-Auto','-Reason','post-install')
                Write-Host ('[Run-Install-V2] 持续诊断模式：桌面单一诊断包生成 exit=' + $bundleExit)
            }
        } catch {
            Write-Host ('[Run-Install-V2] 桌面单一诊断包生成异常（不阻断安装）: ' + $_.Exception.Message) -ForegroundColor Yellow
        }
    } else {
        Write-Host '[Run-Install-V2] 流光版静默日志模式：保持桌面整洁与低占用（如需排障可在维护中心一键收集诊断包）'
    }
}

if (-not $success) {
    $logDir = Split-Path -Parent $consoleLog
    $failFile = Join-Path $logDir 'install-v2-LAST-FAILURE.txt'
    $failText = @(
        ('时间: ' + (Get-Date).ToString('o')),
        ('退出码: ' + $exitCode),
        ('FailurePhase=' + $failurePhase),
        ('运行标识: ' + $attemptId),
        ('模式: ' + $installMode + ' / 预设: ' + $Preset),
        ('安装包目录: ' + $PackageDir),
        ('状态目录: ' + $stateDir),
        ('安装报告: ' + $reportPath),
        ('失败摘要: ' + $failureText),
        '',
        $(if ($modsRecovery) { '恢复状态: ' + $modsRecovery } else { '恢复状态: 本次安装失败。组件可能已经写入部分文件，具体回滚结果尚未核实。' })
    ) -join "`r`n"
    # Keep only this invocation's in-memory output. Shared logs and state pointers
    # can belong to a prior successful install or to a different attempt.
    $archive = Join-Path $logDir ('failed-' + $wrapperStart.ToString('yyyyMMdd-HHmmss') + '-' + $attemptId + '.txt')
    try {
        $stream = [IO.File]::Open($archive, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $writer = [IO.StreamWriter]::new($stream, [Text.UTF8Encoding]::new($true))
            try {
                $writer.WriteLine($failText)
                if ($recentOutput.Count) {
                    $writer.WriteLine()
                    $writer.WriteLine('本次子进程的最近输出')
                    foreach ($line in $recentOutput) { $writer.WriteLine($line) }
                }
            } finally { $writer.Dispose() }
        } finally { $stream.Dispose() }
        $failText += "`r`n本次诊断文件: " + $archive
    } catch {
        Write-Host ('[Run-Install-V2] 本次独立诊断文件写入失败: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
    if (Write-Utf8BomFile -Path $failFile -Text ($failText + "`r`n")) { Write-Host ('[Run-Install-V2] 失败诊断已写入: ' + $failFile) }
    try {
        $bundleScript = Join-Path (Join-Path $PackageDir 'extras\diag') 'Collect-DesktopBundle.ps1'
        if (-not $DryRun -and (Test-Path -LiteralPath $bundleScript)) {
            Invoke-LoggedPowerShell -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$bundleScript,'-AppDir',$PackageDir,'-Auto','-Reason','install-failed') | Out-Null
        }
    } catch {}
    Write-Host ('[Run-Install-V2] 结果: FAIL（exit={0}）' -f $exitCode) -ForegroundColor Red
} else {
    Write-Host '[Run-Install-V2] 结果: SUCCESS' -ForegroundColor Green
}

exit $exitCode

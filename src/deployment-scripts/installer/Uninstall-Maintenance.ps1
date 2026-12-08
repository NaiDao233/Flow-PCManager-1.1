#requires -Version 5.1
# HwPcMod 维护中心卸载编排：先出计划，再执行一次，最后给一个结果
param(
    [string]$AppDir = $PSScriptRoot,
    [string]$PcManagerDir = 'C:\Program Files\Huawei\PCManager',
    [switch]$RemovePcManager,
    [string[]]$Components = @(),
    [switch]$Interactive,
    [switch]$Yes,
    [switch]$NoPause
)
$ErrorActionPreference = 'Continue'
$logDir = 'C:\ProgramData\HwPcMod\logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$report = Join-Path $logDir ('uninstall-center-' + $stamp + '.txt')
$jsonReport = Join-Path $logDir ('uninstall-center-' + $stamp + '.json')
function L([string]$m) { Add-Content -LiteralPath $report -Value $m -Encoding UTF8; Write-Host $m }
function E([string]$m) { L ('ERROR: ' + $m) }
$hostExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$admin = try { $id=[Security.Principal.WindowsIdentity]::GetCurrent(); (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { $false }
if (-not $admin) { Write-Host '需要管理员权限，请从维护中心以管理员运行。' -ForegroundColor Red; if(-not $NoPause){Read-Host '按回车关闭'}; exit 5 }

$AppDir = [IO.Path]::GetFullPath($AppDir).TrimEnd('\')
$uninstall = Join-Path $AppDir 'Uninstall-V2.ps1'
L ('卸载计划开始 ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
L ('应用目录: ' + $AppDir)
L ('电脑管家目录: ' + $PcManagerDir)
L ('范围: ' + $(if($RemovePcManager){'增强组件 + 电脑管家'}else{'仅增强组件，保留电脑管家'}))
L ''
L '--- 已安装组件（按清单探测） ---'
$components = @()
$manifestPath = Join-Path (Join-Path $AppDir 'mods') 'installer-manifest.json'
if (Test-Path -LiteralPath $manifestPath) {
    try {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $order = @($manifest.installOrder)
        $ordered = @()
        foreach ($id in $order) { $c = $manifest.components | Where-Object { $_.id -eq $id } | Select-Object -First 1; if($c){$ordered += $c} }
        foreach ($c in ($manifest.components | Where-Object { $_.id -notin $order })) { $ordered += $c }
        foreach ($c in $ordered) {
            $present = $false
            foreach ($s in @($c.steps)) {
                if ($s.dst) {
                    $dst = [string]$s.dst
                    $dst = $dst.Replace('{PCM}', $PcManagerDir)
                    if (Test-Path -LiteralPath $dst) { $present = $true; break }
                }
            }
            if (-not $present) {
                $state = Join-Path 'C:\ProgramData\HwPcMod\installer' ([string]$c.id)
                if (Test-Path -LiteralPath $state) { $present = $true }
            }
            $components += [pscustomobject]@{ Id=[string]$c.id; Name=[string]$c.name; Present=$present; Risk=[string]$c.risk }
            L (($(if($present){'[已安装]'}else{'[未检测到]'})) + ' ' + $c.id + ' | ' + $c.name)
        }
    } catch { E ('清单读取失败: ' + $_.Exception.Message) }
} else { E ('组件清单缺失: ' + $manifestPath) }
$presentCount = @($components | Where-Object Present).Count
L ('组件探测: 已安装=' + $presentCount + ' / ' + $components.Count)
L ''
L '--- 将保留 ---'
L ('备份目录: ' + (if (Test-Path 'D:\') {'D:\PCManagerBackup\mod-installer'} else {'C:\ProgramData\HwPcMod\backup\mod-installer'}))
L '用户设置、日志、诊断报告、回滚状态'
L ''
L '--- 将执行 ---'
L '1. 关闭增强 UI 进程'
L '2. 按逆序卸载增强组件'
L '3. 恢复/保留原厂文件（无原厂备份的代理 DLL 会保留，避免服务无法启动）'
L '4. 清理 HwPcMod 计划任务/快捷方式'
L '5. 写卸载报告'
if ($RemovePcManager) { L '6. 调用官方卸载器移除电脑管家' }
L ''

if ($Interactive -and -not $Yes) {
    $present = @($components | Where-Object Present)
    for ($i = 0; $i -lt $present.Count; $i++) {
        Write-Host (($i + 1).ToString() + '. ' + $present[$i].Id + ' | ' + $present[$i].Name)
    }
    $sel = Read-Host '输入 all 或编号（逗号分隔，例如 1,3,5）'
    if ($sel -ne 'all' -and -not [string]::IsNullOrWhiteSpace($sel)) {
        $idx = @($sel -split ',' | ForEach-Object { [int]($_.Trim()) - 1 } | Where-Object { $_ -ge 0 -and $_ -lt $present.Count })
        $Components = @($idx | ForEach-Object { $present[$_].Id })
        L ('按组件卸载: ' + ($Components -join ', '))
    }
}
if (-not $Yes) {
    $answer = Read-Host ('确认执行卸载？输入 YES 继续')
    if ($answer -ne 'YES') { L '用户取消卸载'; if(-not $NoPause){Read-Host '按回车关闭'}; exit 0 }
}
L ''
L '--- 开始执行 ---'
$stdout = Join-Path $logDir ('uninstall-center-' + $stamp + '-console.log')
$stderr = $stdout + '.err'
if (@($Components).Count -gt 0) {
    # 组件级卸载：直接调用 mods 状态回滚，不执行全量 Uninstall-V2
    $modsUninstall = Join-Path (Join-Path $AppDir 'mods') 'Uninstall.ps1'
    if (-not (Test-Path -LiteralPath $modsUninstall)) { E ('缺少组件卸载脚本: ' + $modsUninstall); exit 4 }
    $modsArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$modsUninstall,'-PackageDir',(Join-Path $AppDir 'mods'),'-PcmDir',$PcManagerDir,'-Yes','-Components',($Components -join ','))
    $p = Start-Process -FilePath $hostExe -ArgumentList $modsArgs -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    $exit = $p.ExitCode
    L ('mods 组件卸载 exit=' + $exit)
    if (Test-Path -LiteralPath $stdout) { Get-Content -LiteralPath $stdout -Tail 40 -Encoding UTF8 | ForEach-Object { L ('  ' + $_) } }
    $result = [ordered]@{ time=(Get-Date).ToString('o'); appDir=$AppDir; mode='partial'; components=@($Components); exitCode=$exit; report=$report; console=$stdout }
    [IO.File]::WriteAllText($jsonReport, ($result | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
    L ('组件卸载结果代码: ' + $exit)
    L ('文本报告: ' + $report)
    if (-not $NoPause) { Read-Host '按回车关闭' }
    exit $exit
}
$args = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$uninstall,'-PackageDir',$AppDir,'-PcManagerDir',$PcManagerDir,'-Yes')
if ($RemovePcManager) { $args += '-RemovePcManager' }
$p = Start-Process -FilePath $hostExe -ArgumentList $args -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
$exit = $p.ExitCode
L ('Uninstall-V2 exit=' + $exit)
if (Test-Path -LiteralPath $stdout) { Get-Content -LiteralPath $stdout -Tail 40 -Encoding UTF8 | ForEach-Object { L ('  ' + $_) } }
if (Test-Path -LiteralPath $stderr) { Get-Content -LiteralPath $stderr -Tail 20 -Encoding UTF8 | ForEach-Object { L ('  ERR ' + $_) } }
$result = [ordered]@{
    time = (Get-Date).ToString('o')
    appDir = $AppDir
    removePcManager = [bool]$RemovePcManager
    exitCode = $exit
    components = @($components | Where-Object Present | ForEach-Object { $_.Id })
    report = $report
    console = $stdout
}
[IO.File]::WriteAllText($jsonReport, ($result | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
L ''
if ($exit -eq 0) { L '结果: 卸载完成。' }
elseif ($exit -eq 1641 -or $exit -eq 3010) { L '结果: 卸载完成，需要重启。' }
else { L '结果: 卸载未完全成功。请查看报告和安装目录。' }
L ('文本报告: ' + $report)
L ('JSON 报告: ' + $jsonReport)
$beta = Join-Path ([Environment]::GetFolderPath('Desktop')) 'HwPcMod Beta 诊断'
if (Test-Path -LiteralPath $beta) { Copy-Item $report (Join-Path $beta '卸载报告.txt') -Force -ErrorAction SilentlyContinue; Copy-Item $jsonReport (Join-Path $beta '卸载报告.json') -Force -ErrorAction SilentlyContinue }
Write-Host ''
Write-Host ('卸载结果代码: ' + $exit) -ForegroundColor $(if($exit -eq 0){'Green'}else{'Yellow'})
if (-not $NoPause) { Read-Host '按回车关闭' }
exit $exit

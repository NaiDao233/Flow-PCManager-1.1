param([ValidateSet('Install','Uninstall')][string]$Action, [string]$PcManagerDir='', [string]$StateRoot='', [string]$TargetUserSid='', [string]$TestRoot='')
. "$PSScriptRoot\Common.ps1"
function Resolve-PopupUserSid([string]$Account) {
    if ([string]::IsNullOrWhiteSpace($Account)) { throw 'Empty PopupGuard user identity' }
    if ($Account -like 'S-1-*') {
        $sid=[Security.Principal.SecurityIdentifier]::new($Account).Value
    } else {
        $sid=[Security.Principal.NTAccount]::new($Account).Translate([Security.Principal.SecurityIdentifier]).Value
    }
    if ($sid -notmatch '^S-1-(?:5-21|12-1)(?:-\d+){4}$') { throw 'A local, domain or Entra user SID is required' }
    return $sid
}
function Get-PopupDesktopSid {
    $session=[Diagnostics.Process]::GetCurrentProcess().SessionId
    if ($session -eq 0) { throw 'PopupGuard needs the signed-in desktop session' }
    if (-not ('HwPcMod.PopupDesktop' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace HwPcMod {
    public static class PopupDesktop {
        [DllImport("user32.dll")] public static extern IntPtr GetShellWindow();
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("wtsapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool WTSQuerySessionInformationW(IntPtr server, int session, int kind, out IntPtr data, out int bytes);
        [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr data);
        public static string GetAccountPart(int session, int kind) {
            IntPtr data; int bytes;
            if (!WTSQuerySessionInformationW(IntPtr.Zero, session, kind, out data, out bytes)) return null;
            try { return bytes > 2 ? Marshal.PtrToStringUni(data) : null; }
            finally { WTSFreeMemory(data); }
        }
    }
}
'@
    }
    # An over-the-shoulder UAC credential can differ from the desktop user.
    $shellPid=[uint32]0
    $null=[HwPcMod.PopupDesktop]::GetWindowThreadProcessId([HwPcMod.PopupDesktop]::GetShellWindow(),[ref]$shellPid)
    if ($shellPid) {
        try {
            $shell=Get-CimInstance Win32_Process -Filter "ProcessId=$shellPid AND SessionId=$session" -ErrorAction Stop
            if ($shell -and $shell.ExecutablePath -eq (Join-Path $env:WINDIR 'explorer.exe')) {
                $owner=Invoke-CimMethod -InputObject $shell -MethodName GetOwnerSid -ErrorAction Stop
                if ($owner.ReturnValue -eq 0 -and $owner.Sid) { return (Resolve-PopupUserSid $owner.Sid) }
            }
        } catch { Write-Verbose 'Desktop token unavailable. Reading the account of the current Windows session.' }
    }
    $user=[HwPcMod.PopupDesktop]::GetAccountPart($session,5)
    $domain=[HwPcMod.PopupDesktop]::GetAccountPart($session,7)
    if ($domain -and $user) { return (Resolve-PopupUserSid ($domain+'\'+$user)) }
    throw 'Cannot identify the signed-in desktop user for PopupGuard'
}
$pcm=Resolve-PcManager $PcManagerDir $TestRoot
if ($TargetUserSid) { $TargetUserSid=Resolve-PopupUserSid $TargetUserSid }
elseif ($TestRoot) { $TargetUserSid=Resolve-PopupUserSid ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value) }
else { $TargetUserSid=Get-PopupDesktopSid }
$taskName='HwPcMod-PopupGuard-'+$TargetUserSid
if ($TestRoot) {
    if (-not $StateRoot) { throw 'Sandbox requires StateRoot' }
    $deploy=Join-Path $TestRoot 'Deployed\popupguard'
    $regPath='HKCU:\Software\HwPcModSandbox\'+(Split-Path -Leaf ([IO.Path]::GetFullPath($TestRoot).TrimEnd('\'))) +'\'+$TargetUserSid
} else {
    $deploy=Join-Path $env:ProgramData 'HwPcMod\components\popupguard'
    if (-not $StateRoot) { $StateRoot=Join-Path $env:ProgramData 'HwPcMod\component-state\popupguard' }
    $regPath='Registry::HKEY_USERS\'+$TargetUserSid+'\Software\Huawei\PCManager\PCOptimization'
    if (-not (Test-Path -LiteralPath ('Registry::HKEY_USERS\'+$TargetUserSid))) { throw 'Target user hive is not loaded; run bootstrap when that user logs on' }
}
Assert-TestPath $StateRoot $TestRoot
Assert-TestPath $deploy $TestRoot
$stateDir=Join-Path $StateRoot $TargetUserSid
$stateFile=Join-Path $stateDir 'state.json'
$names=@('PopupGuard.exe','PopupGuardRecords.exe','Start-PopupGuard.ps1','PopupGuardUserLauncher.exe')
function Get-ComponentTask {
    if ($TestRoot) {
        $p=Join-Path $stateDir 'sandbox-task.xml'
        if (Test-Path -LiteralPath $p) { return [IO.File]::ReadAllText($p) }
        return $null
    }
    $svc=New-Object -ComObject 'Schedule.Service'; $svc.Connect()
    $folder=$svc.GetFolder('\')
    try { return [string]$folder.GetTask($taskName).Xml }
    catch {
        # The COM error can be wrapped by either Windows PowerShell or PowerShell 7.
        for ($ex=$_.Exception; $ex; $ex=$ex.InnerException) {
            if ($ex.HResult -eq -2147024894) { return $null } # HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)
        }
        throw
    }
}
function Test-PopupTask([string]$TaskXml,[string]$UserSid,[string]$Program,[string]$Arguments,[string]$Directory) {
    if (-not $TaskXml) { return $false }
    [xml]$doc=$TaskXml
    $ns=[Xml.XmlNamespaceManager]::new($doc.NameTable)
    $ns.AddNamespace('t','http://schemas.microsoft.com/windows/2004/02/mit/task')
    $actions=@($doc.SelectNodes('/t:Task/t:Actions/*',$ns))
    $principals=@($doc.SelectNodes('/t:Task/t:Principals/t:Principal',$ns))
    $triggers=@($doc.SelectNodes('/t:Task/t:Triggers/*',$ns))
    if ($actions.Count -ne 1 -or $actions[0].LocalName -ne 'Exec' -or $principals.Count -ne 1 -or $triggers.Count -ne 1 -or $triggers[0].LocalName -ne 'LogonTrigger') { return $false }
    $principal=$principals[0]
    $account=$principal.SelectSingleNode('t:UserId',$ns)
    $logonUser=$triggers[0].SelectSingleNode('t:UserId',$ns)
    if (-not $account -or -not $logonUser) { return $false }
    try {
        $sid=Resolve-PopupUserSid $account.InnerText
        if ((Resolve-PopupUserSid $logonUser.InnerText) -ne $UserSid) { return $false }
    } catch { return $false }
    $level=$principal.SelectSingleNode('t:RunLevel',$ns)
    $logon=$principal.SelectSingleNode('t:LogonType',$ns)
    if ($sid -ne $UserSid -or ($level -and $level.InnerText -ne 'LeastPrivilege') -or ($logon -and $logon.InnerText -ne 'InteractiveToken')) { return $false }
    $action=$actions[0]
    $command=$action.SelectSingleNode('t:Command',$ns)
    $argsNode=$action.SelectSingleNode('t:Arguments',$ns)
    $wd=$action.SelectSingleNode('t:WorkingDirectory',$ns)
    return ($command -and $argsNode -and $wd -and $command.InnerText -eq $Program -and $argsNode.InnerText -ceq $Arguments -and $wd.InnerText -eq $Directory)
}
function Open-PopupScheduler {
    $service=New-Object -ComObject 'Schedule.Service'
    $service.Connect()
    return $service
}
function Test-ManagedPopupTask([string]$Xml) {
    return ((Test-PopupTask $Xml $TargetUserSid $launcher $arguments $deploy) -or
            (Test-PopupTask $Xml $TargetUserSid $oldProgram $oldArguments $deploy))
}
function Install-PopupLogonTask($Service,[bool]$AlreadyPresent) {
    $folder=$Service.GetFolder('\')
    if (!$AlreadyPresent) {
        $definition=$Service.NewTask(0)
        $definition.Principal.UserId=$TargetUserSid
        $definition.Principal.LogonType=3    # TASK_LOGON_INTERACTIVE_TOKEN
        $definition.Principal.RunLevel=0     # TASK_RUNLEVEL_LUA
        $trigger=$definition.Triggers.Create(9) # TASK_TRIGGER_LOGON
        $trigger.UserId=$TargetUserSid
        $exec=$definition.Actions.Create(0)  # TASK_ACTION_EXEC
        $exec.Path=$launcher
        $exec.Arguments=$arguments
        $exec.WorkingDirectory=$deploy
        $definition.Settings.DisallowStartIfOnBatteries=$false
        $definition.Settings.StopIfGoingOnBatteries=$false
        $definition.Settings.ExecutionTimeLimit='PT0S'
        $definition.Settings.MultipleInstances=2 # TASK_INSTANCES_IGNORE_NEW
        # Create only. A task appearing since preflight must never be overwritten.
        $null=$folder.RegisterTaskDefinition($taskName,$definition,2,$TargetUserSid,$null,3,$null)
    }
    $registered=$folder.GetTask($taskName)
    if ($AlreadyPresent -and (Test-PopupTask $registered.Xml $TargetUserSid $oldProgram $oldArguments $deploy)) {
        if (([xml]$registered.Xml).OuterXml -cne ([xml]$appTask).OuterXml) {throw 'Task changed since preflight; preserved it.'}
        # Change only the action on our known previous task, keeping its triggers,
        # priorities, enabled state, and any running instance.
        [xml]$updated=$registered.Xml
        $ns=[Xml.XmlNamespaceManager]::new($updated.NameTable)
        $ns.AddNamespace('t',$updated.DocumentElement.NamespaceURI)
        $updated.SelectSingleNode('/t:Task/t:Actions/t:Exec/t:Command',$ns).InnerText=$launcher
        $updated.SelectSingleNode('/t:Task/t:Actions/t:Exec/t:Arguments',$ns).InnerText=$arguments
        $null=$folder.RegisterTask($taskName,$updated.OuterXml,36,$TargetUserSid,$null,3,$null) # UPDATE | IGNORE_REGISTRATION_TRIGGERS
        $registered=$folder.GetTask($taskName)
    }
    if (!(Test-PopupTask $registered.Xml $TargetUserSid $launcher $arguments $deploy)) {throw 'PopupGuard root task registration read-back failed'}
    if (!$registered.Enabled) {
        if (!$AlreadyPresent) {throw 'New PopupGuard root task is disabled'}
        Write-Output 'Existing PopupGuard task is disabled; kept the user setting.'
        return
    }
    if ($registered.State -ne 4) {$null=$registered.Run($null)}
}
function Restore-PopupLogonTask($Service,[string]$CurrentXml,[string]$PriorXml) {
    $folder=$Service.GetFolder('\')
    if ($PriorXml -and !(Test-ManagedPopupTask $PriorXml)) {throw 'Previous task identity is unrecognized; preserved the current task.'}
    if ($CurrentXml) {
        $registered=$folder.GetTask($taskName)
        if (([xml]$registered.Xml).OuterXml -cne ([xml]$CurrentXml).OuterXml -or !(Test-ManagedPopupTask $registered.Xml)) {throw 'Task changed since install; preserved it.'}
        if ($registered.State -eq 4) {$null=$registered.Stop(0)}
        if (!$PriorXml) {$folder.DeleteTask($taskName,0);return}
    }
    if ($PriorXml) {
        $flags=if ($CurrentXml) {4} else {2}   # TASK_UPDATE or TASK_CREATE
        $null=$folder.RegisterTask($taskName,$PriorXml,$flags,$TargetUserSid,$null,3,$null)
    }
}
function Protect-ComponentDirectory([string]$Path) {
    if ($TestRoot) { return }
    $acl=New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($pair in @(@('S-1-5-18','FullControl'),@('S-1-5-32-544','FullControl'),@('S-1-5-32-545','ReadAndExecute'))) {
        $id=New-Object Security.Principal.SecurityIdentifier($pair[0])
        $rule=New-Object Security.AccessControl.FileSystemAccessRule($id,$pair[1],'ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}
$launcher=Join-Path $deploy 'PopupGuardUserLauncher.exe'
$arguments=$TargetUserSid
$oldProgram=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$oldArguments='-NoProfile -NonInteractive -File "'+(Join-Path $deploy 'Start-PopupGuard.ps1')+'" -TargetUserSid "'+$TargetUserSid+'"'
$appTask=$null
if (-not $TestRoot -and $Action -eq 'Install') {
    $appTask=Get-ComponentTask
    if ($appTask -and -not (Test-ManagedPopupTask $appTask)) {
        throw 'The existing root task has different ownership or settings; preserved it.'
    }
}
$stateExists=Test-Path -LiteralPath $stateFile
if ($stateExists) {
    $state=Get-Content -LiteralPath $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($state.Schema -ne 1 -or $state.Sid -ne $TargetUserSid -or $state.Deploy -ne $deploy -or $state.PcManagerDir -ne $pcm -or $state.RegPath -ne $regPath -or $state.TaskName -ne $taskName) { throw 'PopupGuard state identity mismatch' }
    if ($state.Status -eq 'Restored') {
        if ($Action -eq 'Uninstall') { Write-Output 'PopupGuard already restored; no changes.'; return }
        # A failed installer rollback leaves a Restored marker; reopen from current registry/task.
        $archive=Join-Path $StateRoot ('restored-archive-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8))
        New-Item -ItemType Directory -Path $archive -Force | Out-Null
        Move-Item -LiteralPath $stateFile -Destination (Join-Path $archive ($TargetUserSid+'.json')) -Force
        $stateExists=$false
        $state=$null
    }
}
if (-not $stateExists) {
    if ($Action -eq 'Uninstall') { throw 'State missing; refusing blind restore' }
    foreach ($name in $names) { if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $name) -PathType Leaf)) { throw "Payload missing: $name" } }
    New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
    Protect-ComponentDirectory $StateRoot
    Protect-ComponentDirectory $stateDir
    # Payload is shared by SID tasks: immutable deployment prevents one user's uninstall
    # from damaging another user's task. Never overwrite an unknown binary/script.
    foreach ($name in $names) {
        $dst=Join-Path $deploy $name
        if ((Test-Path -LiteralPath $dst) -and -not (Test-PopupGuardPayload -Source (Join-Path $PSScriptRoot $name) -Destination $dst)) { throw "Existing payload differs; explicit upgrade required: $dst" }
    }
    $regs=@((Get-RegSnapshot $regPath 'PopUpBlockingStatus'),(Get-RegSnapshot $regPath 'PowerfulModeStatus'))
    if ($TestRoot) { $appTask=Get-ComponentTask }
    $state=[pscustomobject]@{ Schema=1; Sid=$TargetUserSid; PcManagerDir=$pcm; Deploy=$deploy; RegPath=$regPath; TaskName=$taskName; PreviousTask=$appTask; Registry=$regs; Status='Prepared' }
    Save-State $state $stateFile
}
if ($Action -eq 'Uninstall') {
    # Reverse order: task -> registry. Leave user data and shared immutable payload intact.
    $current=Get-ComponentTask
    if ($TestRoot) {
        $taskFile=Join-Path $stateDir 'sandbox-task.xml'
        if ($state.PreviousTask) { [IO.File]::WriteAllText($taskFile,$state.PreviousTask) }
        elseif (Test-Path -LiteralPath $taskFile) { Remove-Item -LiteralPath $taskFile }
    } elseif (-not ($state.PreviousTask -and $current -and ([xml]$current).OuterXml -ceq ([xml]$state.PreviousTask).OuterXml)) {
        if ($current -or $state.PreviousTask) {Restore-PopupLogonTask (Open-PopupScheduler) $current $state.PreviousTask}
        # Stop only this SID's deployed engine, never unrelated host processes.
        foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='PopupGuard.exe'")) {
            if ($p.ExecutablePath -eq (Join-Path $deploy 'PopupGuard.exe')) {
                $owner=Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid
                if ($owner.ReturnValue -ne 0) { throw 'Cannot resolve PopupGuard owner' }
                if ($owner.Sid -eq $TargetUserSid) { Stop-Process -Id $p.ProcessId -Force }
            }
        }
    }
    $restoredTask=Get-ComponentTask
    if ($state.PreviousTask) {
        if (-not $restoredTask -or ([xml]$restoredTask).OuterXml -cne ([xml]$state.PreviousTask).OuterXml) { throw 'Task restore assertion failed' }
    } elseif ($restoredTask) { throw 'Task removal assertion failed' }
    for ($i=$state.Registry.Count-1; $i -ge 0; $i--) {
        if ($state.Registry[$i].Path -ne $regPath -or $state.Registry[$i].Name -notin @('PopUpBlockingStatus','PowerfulModeStatus')) { throw 'Registry state mismatch' }
        Restore-Reg $state.Registry[$i]
    }
    $state.Status='Restored'; Save-State $state $stateFile
    Write-Output 'PopupGuard restored; current user rules/configuration/logs and shared payload retained'
    return
}
foreach ($name in $names) {
    $src=Join-Path $PSScriptRoot $name
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { throw "Payload missing: $src" }
    $dst=Join-Path $deploy $name
    if ((Test-Path -LiteralPath $dst) -and -not (Test-PopupGuardPayload -Source $src -Destination $dst)) { throw "Existing payload differs: $dst" }
}
New-Item -ItemType Directory -Path $deploy -Force | Out-Null
Protect-ComponentDirectory $deploy
$needsUpgrade = $false
foreach ($name in $names) {
    $src = Join-Path $PSScriptRoot $name
    $dst = Join-Path $deploy $name
    if (-not (Test-Path -LiteralPath $dst)) { $needsUpgrade = $true; break }
    $srcHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $src -ErrorAction Stop).Hash
    $dstHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $dst -ErrorAction Stop).Hash
    if ($srcHash -ne $dstHash) { $needsUpgrade = $true; break }
}
if ($needsUpgrade -and -not $TestRoot) {
    # Stop deployed PopupGuard processes/tasks before replacing legacy binaries cleanly.
    try {
        $svcStop = Open-PopupScheduler
        $fldStop = $svcStop.GetFolder('\')
        foreach ($tk in @($fldStop.GetTasks(1))) {
            if ($tk.Name -like 'HwPcMod-PopupGuard-*' -and $tk.State -eq 4) {
                try { $null = $tk.Stop(0) } catch {}
            }
        }
    } catch {}
    foreach ($pn in @('PopupGuard.exe','PopupGuardUserLauncher.exe','PopupGuardRecords.exe')) {
        try {
            foreach ($pr in @(Get-CimInstance Win32_Process -Filter ("Name='" + $pn + "'") -ErrorAction SilentlyContinue)) {
                if ($pr.ExecutablePath -and $pr.ExecutablePath.StartsWith($deploy + '\', [StringComparison]::OrdinalIgnoreCase)) {
                    try { Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
                }
            }
        } catch {}
    }
    Start-Sleep -Milliseconds 350
}
foreach ($name in $names) {
    $src = Join-Path $PSScriptRoot $name
    $dst = Join-Path $deploy $name
    $srcHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $src -ErrorAction Stop).Hash
    $dstHash = if (Test-Path -LiteralPath $dst) { (Get-FileHash -Algorithm SHA256 -LiteralPath $dst -ErrorAction Stop).Hash } else { '' }
    if ($srcHash -ne $dstHash) {
        $copied = $false
        for ($try = 1; $try -le 3 -and -not $copied; $try++) {
            try {
                Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
                $copied = $true
            } catch {
                if ($try -lt 3) { Start-Sleep -Milliseconds 300 } else { throw }
            }
        }
    }
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $dst -ErrorAction Stop).Hash -ne $srcHash) { throw ('Payload verification failed: ' + $dst) }
}
if ($state.Status -ne 'Installed') {
    Ensure-PopupRegistryKey $regPath
    $blocking=Get-RegSnapshot $regPath 'PopUpBlockingStatus'
    if (-not $blocking.Present) { New-ItemProperty -LiteralPath $regPath -Name PopUpBlockingStatus -Value 1 -PropertyType DWord | Out-Null }
    # Preserve an already selected Powerful mode and its exact registry type/value.
    $pow=Get-RegSnapshot $regPath 'PowerfulModeStatus'
    if (-not $pow.Present) { New-ItemProperty -LiteralPath $regPath -Name PowerfulModeStatus -Value 0 -PropertyType DWord | Out-Null }
}
if ($TestRoot) {
    [IO.File]::WriteAllText((Join-Path $stateDir 'sandbox-task.xml'),('<SandboxTask Sid="'+$TargetUserSid+'" />'))
} else {
    Install-PopupLogonTask (Open-PopupScheduler) ([bool]$appTask)
}
if (-not (Get-ComponentTask)) { throw 'PopupGuard task assertion failed' }
if ($state.Status -ne 'Installed' -and -not $blocking.Present -and (Get-RegSnapshot $regPath 'PopUpBlockingStatus').Value -ne 1) { throw 'PopupGuard initial enable assertion failed' }
$state.Status='Installed'; Save-State $state $stateFile
Write-Output 'PopupGuard payload/task verified; interactive engine startup awaits target user session (not asserted running)'

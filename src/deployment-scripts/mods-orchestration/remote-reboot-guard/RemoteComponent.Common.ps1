Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ExactHash([string]$Path) {
    Assert-NoReparse $Path
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Required file missing: $Path" }
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
function Assert-Hash([string]$Path, [string[]]$Allowed) {
    $h = Get-ExactHash $Path
    if ($h -notin $Allowed) { throw "Unknown SHA256 $h : $Path" }
    return $h
}
function Assert-NoReparse([string]$Path) {
    $p = [IO.Path]::GetFullPath($Path)
    while ($p) {
        if (Test-Path -LiteralPath $p) {
            if ((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point refused: $p" }
        }
        $parent = Split-Path -Parent $p
        if ($parent -eq $p) { break }
        $p = $parent
    }
}
function Protect-ComponentDirectory([string]$Path) {
    Assert-NoReparse $Path
    # Refuse writable ancestors: SYSTEM tasks must never load from user-controlled paths.
    $parent = Split-Path -Parent ([IO.Path]::GetFullPath($Path))
    while ($parent) {
        # A drive root cannot be renamed/replaced by a standard user; its child
        # (Program Files) is still checked below. Do not reject every protected path.
        if ($parent -match '^[A-Za-z]:\\?$') { break }
        if (Test-Path -LiteralPath $parent) {
            $acl = Get-Acl -LiteralPath $parent
            $trusted = @('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
            if ($acl.Owner -and $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted) { throw "Untrusted directory owner: $parent" }
            foreach ($ace in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
                # Inherit-only ACEs do not grant write access to the ancestor itself.
                if ($ace.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) { continue }
                if ($ace.AccessControlType -eq 'Allow' -and $ace.IdentityReference.Value -notin $trusted -and
                    ([int64]$ace.FileSystemRights -band 0xD0156)) { throw "Writable ancestor refused: $parent" }
            }
        }
        $next = Split-Path -Parent $parent
        if ($next -eq $parent) { break }; $parent = $next
    }
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
    foreach ($sid in @('S-1-5-18','S-1-5-32-544')) {
        $rule = New-Object Security.AccessControl.FileSystemAccessRule ((New-Object Security.Principal.SecurityIdentifier $sid),'FullControl','ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}
function Write-ComponentJson([string]$Path, $Value) {
    Assert-NoReparse $Path
    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $Value | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $temp -Encoding UTF8
        Move-Item -LiteralPath $temp -Destination $Path -Force
    } finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force } }
}
function Save-OriginalFile([string]$Path, [string]$Backup) {
    Assert-NoReparse $Path
    Assert-NoReparse $Backup
    if (Test-Path -LiteralPath $Path) {
        $hash = Get-ExactHash $Path
        if (Test-Path -LiteralPath $Backup) { Assert-Hash $Backup @($hash) | Out-Null }
        else { Copy-Item -LiteralPath $Path -Destination $Backup; Assert-Hash $Backup @($hash) | Out-Null }
        return [pscustomobject]@{ Path=$Path; Exists=$true; Hash=$hash; Backup=$Backup }
    }
    return [pscustomobject]@{ Path=$Path; Exists=$false; Hash=$null; Backup=$null }
}
function Assert-SnapshotFile($Record) {
    if ($Record.Exists) { Assert-Hash $Record.Backup @($Record.Hash) | Out-Null }
}
function Set-ManagedFile([string]$Source, [string]$Target, [string]$Hash) {
    Assert-NoReparse $Target
    Assert-Hash $Source @($Hash) | Out-Null
    if ((Test-Path -LiteralPath $Target) -and (Get-ExactHash $Target) -eq $Hash) { return }
    # Exclusive preflight. Never stop a service/process to unlock a DLL.
    if (Test-Path -LiteralPath $Target) {
        $lock = [IO.File]::Open($Target,'Open','ReadWrite','None'); $lock.Dispose()
    }
    Copy-Item -LiteralPath $Source -Destination $Target -Force
    Assert-Hash $Target @($Hash) | Out-Null
}
function Assert-FilesUnlocked([string[]]$Paths) {
    $handles = @()
    try {
        foreach ($p in $Paths) {
            if (Test-Path -LiteralPath $p) { $handles += [IO.File]::Open($p,'Open','ReadWrite','None') }
        }
    } catch { throw "Managed file locked; main installer must release locks and retry. $($_.Exception.Message)" }
    finally { foreach ($h in $handles) { $h.Dispose() } }
}
function Resolve-RemotePcDirectory([string]$RemotePcDir) {
    if (-not $RemotePcDir) {
        $service = Get-CimInstance Win32_Service -Filter "Name='RemotePC_Service'"
        if (-not $service) { throw 'RemotePC_Service is not registered; specify -RemotePcDir.' }
        $command = [Environment]::ExpandEnvironmentVariables($service.PathName)
        if ($command -match '^\s*"([^"]+\.exe)"(?:\s|$)') { $exe = $Matches[1] }
        elseif ($command -match '^\s*(.+?\.exe)(?:\s|$)') { $exe = $Matches[1] }
        else { throw 'Cannot parse registered RemotePC_Service image path.' }
        $RemotePcDir = Split-Path -Parent $exe
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Registered service executable missing: $exe" }
    }
    $dir = (Resolve-Path -LiteralPath $RemotePcDir).ProviderPath
    Assert-NoReparse $dir
    return $dir
}
function Assert-PcManager([string]$PcManagerDir) {
    $dir = (Resolve-Path -LiteralPath $PcManagerDir).ProviderPath
    Assert-NoReparse $dir
    $files = @(Get-ChildItem -LiteralPath $dir -Filter SynergyService.dll -File -Recurse)
    if ($files.Count -ne 1) { throw "Expected exactly one SynergyService.dll under $dir" }
    Assert-NoReparse $files[0].FullName
    Assert-Hash $files[0].FullName @('645B54FF19CE7477DF46BD7E2FC05E06B75A59B6D3CF44AFB71B67A6A1FE88DA') | Out-Null
    return $files[0].FullName
}
function Stop-OwnedGuard([string]$Exe) {
    foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='SynergyGuard.exe'")) {
        if (-not $p.ExecutablePath) { throw "Cannot establish guard process path: $($p.ProcessId)" }
        if ([string]::Equals([IO.Path]::GetFullPath($p.ExecutablePath),[IO.Path]::GetFullPath($Exe),[StringComparison]::OrdinalIgnoreCase)) {
            $process = Get-Process -Id $p.ProcessId
            if (-not [string]::Equals($process.Path,$Exe,[StringComparison]::OrdinalIgnoreCase)) { throw 'Process identity changed.' }
            $process.Kill(); $process.WaitForExit()
        }
    }
}
function Get-OwnedGuardTasks([string]$Exe, [string[]]$LegacyExe = @()) {
    $allowed = @($Exe) + @($LegacyExe)
    $allowed = @($allowed | Where-Object { $_ } | ForEach-Object {
        try { [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($_)).TrimEnd('\') } catch { $_ }
    } | Select-Object -Unique)
    foreach ($name in @('HwPcMod-SynergyGuard','HwPcMod-SynergyGuardBoot','HwPcMod-SynergyGuardLogon')) {
        $task = Get-ScheduledTask -TaskPath '\' | Where-Object TaskName -eq $name
        if ($task) {
            $actions = @($task.Actions)
            $actionExe = if ($actions.Count -eq 1) { try { [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables([string]$actions[0].Execute)).TrimEnd('\') } catch { [string]$actions[0].Execute } } else { '' }
            if ($actions.Count -ne 1 -or $actionExe -notin $allowed -or $actions[0].Arguments) { throw "Task is not owned: $name" }
            [pscustomobject]@{ Name=$name; Xml=(Export-ScheduledTask -TaskName $name -TaskPath '\') }
        }
    }
}

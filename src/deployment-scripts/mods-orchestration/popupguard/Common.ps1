Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
function Save-State($State, [string]$Path) {
    $tmp = $Path + '.tmp'
    $json = $State | ConvertTo-Json -Depth 30
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $fs = [IO.File]::Open($tmp, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush($true) } finally { $fs.Dispose() }
    if ([IO.File]::Exists($Path)) {
        # PowerShell maps $null to an empty string for File.Replace; use a real backup path.
        $bak = $Path + '.bak-' + [Guid]::NewGuid().ToString('N')
        try { [IO.File]::Replace($tmp, $Path, $bak) } finally { if ([IO.File]::Exists($bak)) { [IO.File]::Delete($bak) } }
    } else { [IO.File]::Move($tmp, $Path) }
}
function Resolve-PcManager([string]$Path, [string]$TestRoot) {
    if ($TestRoot) {
        if (-not $Path) { throw 'TestRoot requires explicit PcManagerDir' }
    } elseif (-not $Path) {
        foreach ($key in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\PCManager.exe','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths\PCManager.exe')) {
            if (Test-Path -LiteralPath $key) {
                $item = Get-Item -LiteralPath $key
                $exe = [string]$item.GetValue('')
                if ($exe) { $Path = Split-Path -Parent $exe.Trim('"'); break }
            }
        }
        if (-not $Path) {
            foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
                foreach ($item in @(Get-ChildItem -LiteralPath $root)) {
                    if ([string]$item.GetValue('DisplayName') -match 'PCManager|PC Manager|电脑管家') {
                        $loc = [string]$item.GetValue('InstallLocation')
                        if ($loc) { $Path = $loc; break }
                    }
                }
                if ($Path) { break }
            }
        }
        if (-not $Path) { $Path = Join-Path $env:ProgramFiles 'Huawei\PCManager' }
    }
    $Path = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    Assert-TestPath $Path $TestRoot
    $exe = Join-Path $Path 'PCManager.exe'
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "PCManager executable missing: $exe" }
    $version = (Get-Item -LiteralPath $exe).VersionInfo.FileVersion
    # This source was verified only against the 11.0.0.0 configuration schema.
    if ($version -ne '11.0.0.0') { throw "Unsupported PCManager version: $version (expected 11.0.0.0)" }
    return $Path
}
function Assert-TestPath([string]$Path, [string]$TestRoot) {
    if ($TestRoot) {
        $root = [IO.Path]::GetFullPath($TestRoot).TrimEnd('\') + '\'
        $full = [IO.Path]::GetFullPath($Path)
        if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw "Path outside TestRoot: $Path" }
        $p = $full
        while ($p) {
            if ((Test-Path -LiteralPath $p) -and ((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Reparse point forbidden: $p" }
            $parent = Split-Path -Parent $p
            if ($parent -eq $p) { break }
            $p = $parent
        }
    }
}
function Get-RegSnapshot([string]$Path, [string]$Name) {
    $exists = Test-Path -LiteralPath $Path
    $present = $false; $kind = $null; $value = $null
    if ($exists) {
        $k = Get-Item -LiteralPath $Path
        $present = $k.GetValueNames() -contains $Name
        if ($present) { $kind = $k.GetValueKind($Name).ToString(); $value = $k.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
    }
    return [pscustomobject]@{ Path=$Path; Name=$Name; KeyExisted=$exists; Present=$present; Kind=$kind; Value=$value }
}
function Ensure-PopupRegistryKey([string]$Path) {
    $usersPrefix='Registry::HKEY_USERS\'
    $currentPrefix='HKCU:\'
    if ($Path.StartsWith($usersPrefix,[StringComparison]::OrdinalIgnoreCase)) {
        $hive=[Microsoft.Win32.Registry]::Users
        $subkey=$Path.Substring($usersPrefix.Length)
    } elseif ($Path.StartsWith($currentPrefix,[StringComparison]::OrdinalIgnoreCase)) {
        $hive=[Microsoft.Win32.Registry]::CurrentUser
        $subkey=$Path.Substring($currentPrefix.Length)
    } else { throw 'Unexpected user registry path' }
    if (-not $subkey) { throw 'Missing user registry key' }
    # RegCreateKeyEx opens an existing key without deleting its other values.
    $opened=$hive.CreateSubKey($subkey)
    $opened.Dispose()
}
function Restore-Reg($r) {
    if ($r.Present) {
        Ensure-PopupRegistryKey $r.Path
        $value = $r.Value
        switch ($r.Kind) {
            'Binary' { $value = [byte[]]$value }
            'MultiString' { $value = [string[]]$value }
            'DWord' { $value = [int]$value }
            'QWord' { $value = [long]$value }
        }
        New-ItemProperty -LiteralPath $r.Path -Name $r.Name -Value $value -PropertyType $r.Kind -Force | Out-Null
    } elseif (Test-Path -LiteralPath $r.Path) {
        $key = Get-Item -LiteralPath $r.Path
        if ($key.GetValueNames() -contains $r.Name) { Remove-ItemProperty -LiteralPath $r.Path -Name $r.Name }
    }
    if (-not $r.KeyExisted -and (Test-Path -LiteralPath $r.Path)) {
        $k = Get-Item -LiteralPath $r.Path
        if ($k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0) { Remove-Item -LiteralPath $r.Path }
    }
    $actual = Get-RegSnapshot $r.Path $r.Name
    if ($actual.Present -ne $r.Present -or ($r.Present -and ($actual.Kind -ne $r.Kind -or (ConvertTo-Json -InputObject $actual.Value -Compress) -ne (ConvertTo-Json -InputObject $r.Value -Compress)))) { throw "Registry restore assertion failed: $($r.Name)" }
}
function Read-XmlText([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $enc = New-Object Text.UTF8Encoding($false)
    if ([IO.Path]::GetFileName($Path) -like 'MdcCenterPlugins.xml*') { $enc = [Text.Encoding]::GetEncoding(936) }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254) { $enc = [Text.Encoding]::Unicode }
    $text = $enc.GetString($bytes).TrimStart([char]0xFEFF)
    return [pscustomobject]@{ Text=$text; Encoding=$enc }
}
function Restore-File($Op) {
    if (-not (Test-Path -LiteralPath $Op.Backup -PathType Leaf)) { throw "Backup missing: $($Op.Backup)" }
    if ((Get-FileHash -LiteralPath $Op.Backup).Hash -ne $Op.Hash) { throw "Backup corrupt: $($Op.Backup)" }
    # Restore only the feature element owned by this component; preserve unrelated user edits.
    $current = Read-XmlText $Op.Path
    $original = Read-XmlText $Op.Backup
    $old = [regex]::Match($original.Text, $Op.Pattern)
    $now = [regex]::Match($current.Text, $Op.Pattern)
    if ($old.Success) {
        if (-not $now.Success) { throw "Restore target missing: $($Op.Path)" }
        $restoreValue = $old.Value
        if ($Op.Path -like '*MdcCenterPlugins.xml') {
            $oldOpen = [regex]::Match($old.Value,'<open>\s*\d+\s*</open>').Value
            $restoreValue = [regex]::Replace($now.Value,'<open>\s*\d+\s*</open>',$oldOpen)
        }
        $text = $current.Text.Substring(0,$now.Index) + $restoreValue + $current.Text.Substring($now.Index+$now.Length)
    } else {
        $text = $current.Text
        if ($now.Success) { $text = $text.Remove($now.Index,$now.Length) }
    }
    if ($text -ne $current.Text) { [IO.File]::WriteAllText($Op.Path,$text,$current.Encoding) }
    $check = [regex]::Match((Read-XmlText $Op.Path).Text,$Op.Pattern)
    if ($Op.Path -like '*MdcCenterPlugins.xml') {
        if ([regex]::Match($check.Value,'<open>\s*\d+\s*</open>').Value -cne $oldOpen) { throw 'Plugin restore assertion failed' }
    } elseif ($check.Success -ne $old.Success -or $check.Value -cne $old.Value) { throw 'File restore assertion failed' }
}

function Test-PopupGuardPayload {
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination)
    $name = [IO.Path]::GetFileName($Source)
    if ($name -ine [IO.Path]::GetFileName($Destination)) { return $false }
    $inputHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Source -ErrorAction Stop).Hash
    $installedHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Destination -ErrorAction Stop).Hash
    if (!$inputHash -or !$installedHash) { throw '[PopupGuard] Cannot read the component payload.' }
    if ($inputHash -eq $installedHash) { return $true }
    # Allow clean overwrite-upgrade from known previous HwPcMod 1.1 releases (beta1..beta6-r2).
    $knownLegacyByName = @{
        'popupguard.exe'             = @('32B4237845F38CEF3FCCFD85285E03F5E982A6CCC256B1E889D0C9B6F71DCB55')
        'popupguardrecords.exe'      = @('BCC20C5D07A553910783757220F2F23F0AEAF34F0D1AC1C2677E3A29950E0D64')
        'popupguarduserlauncher.exe' = @('5998AB12A68DA38D7F3774C46536E85F8227D1A5BB25C3B9AFEBF590389D8872')
        'start-popupguard.ps1'       = @(
            '255D932614935281093144EF5B85FD9C4F13C2D165C10B74D57CD32D353A7C81',
            '8CC027AE7859995F7E9A3A2A0D25E9020F94297EACF064B35B307D8F31F7E9C0'
        )
    }
    $key = $name.ToLowerInvariant()
    if ($knownLegacyByName.ContainsKey($key) -and ($installedHash -in $knownLegacyByName[$key])) {
        return $true
    }
    return $false
}

function Assert-PopupGuardExistingPayload {
    param([Parameter(Mandatory)][string]$SourceDirectory, [Parameter(Mandatory)][string]$DeployDirectory)
    foreach ($name in 'PopupGuard.exe', 'PopupGuardRecords.exe', 'Start-PopupGuard.ps1', 'PopupGuardUserLauncher.exe') {
        $source = Join-Path $SourceDirectory $name
        $destination = Join-Path $DeployDirectory $name
        if (!(Test-Path -LiteralPath $source -PathType Leaf -ErrorAction Stop)) {
            throw ('[PopupGuard] 安装包缺少弹窗拦截文件 ' + $name)
        }
        if (!(Test-Path -LiteralPath $destination -ErrorAction Stop)) { continue }
        if (!(Test-Path -LiteralPath $destination -PathType Leaf -ErrorAction Stop) -or
            !(Test-PopupGuardPayload -Source $source -Destination $destination)) {
            throw ('[PopupGuard] 已安装的弹窗拦截文件与本版不兼容：' + $destination + '。已保留现有文件。')
        }
    }
}

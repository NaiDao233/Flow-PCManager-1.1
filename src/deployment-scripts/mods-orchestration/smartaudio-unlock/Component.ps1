param([ValidateSet('Install','Uninstall')][string]$Action, [string]$PcManagerDir='', [string]$StateRoot='', [string]$TestRoot='')
. "$PSScriptRoot\Common.ps1"
$component = Split-Path -Leaf $PSScriptRoot
$pcm = Resolve-PcManager $PcManagerDir $TestRoot
if (-not $StateRoot) {
    if ($TestRoot) { throw 'Sandbox requires StateRoot' }
    $StateRoot = Join-Path $env:ProgramData ('HwPcMod\' + $component)
}
Assert-TestPath $StateRoot $TestRoot
$stateFile = Join-Path $StateRoot 'state.json'
$smart = $component -eq 'smartaudio-unlock'
$regPath = 'HKLM:\SOFTWARE\HWAudio\HiVoiceAssistant'
if ($TestRoot) { $regPath = 'HKCU:\Software\HwPcModSandbox\' + (Split-Path -Leaf ([IO.Path]::GetFullPath($TestRoot).TrimEnd('\'))) + '\Audio' }
$ops = @()
if ($smart) {
    $app = Join-Path (Split-Path -Parent $pcm) 'HwSmartAudio\HwSmartAudio.exe'
    Assert-TestPath $app $TestRoot
    if ($Action -eq 'Install' -and -not (Test-Path -LiteralPath $app -PathType Leaf)) { throw "HwSmartAudio component missing: $app" }
    $ops += [pscustomobject]@{ Path=(Join-Path $pcm 'config\product_adapter\ProductFeature.xml'); Pattern='(?s)<smartaudio>.*?</smartaudio>'; Replacement="<smartaudio>`r`n    <unsupport>`r`n    </unsupport>`r`n  </smartaudio>" }
    $ops += [pscustomobject]@{ Path=(Join-Path $pcm 'config\MdcCenterPlugins.xml'); Pattern='(?s)<plugin>\s*<open>\d+</open>\s*<process>\d+</process>\s*<name>SmartAudioPlugin</name>.*?</plugin>'; Replacement='' }
} else {
    $ops += [pscustomobject]@{ Path=(Join-Path $pcm 'config\HwExScreen\HwExScreenConfig.xml'); Pattern='<DriverLimitSwitch>\s*\d+\s*</DriverLimitSwitch>'; Replacement='<DriverLimitSwitch>0</DriverLimitSwitch>' }
}
foreach ($op in $ops) { Assert-TestPath $op.Path $TestRoot; if (-not (Test-Path -LiteralPath $op.Path -PathType Leaf)) { throw "Target missing: $($op.Path)" } }
# Preflight the exact schema before creating state or modifying targets.
foreach ($op in $ops) {
    $doc = Read-XmlText $op.Path
    $null = [xml]$doc.Text
    $matches = [regex]::Matches($doc.Text,$op.Pattern)
    if ($matches.Count -gt 1) { throw 'Ambiguous component XML' }
    if ($matches.Count -eq 0 -and ($smart -or $doc.Text -notmatch '</Expansion>')) { throw "Required component XML missing: $($op.Path)" }
}
$stateExists = Test-Path -LiteralPath $stateFile
$expectedBackups = @($ops | ForEach-Object { Join-Path $StateRoot ((Split-Path -Leaf $_.Path)+'.orig') })
if (-not $stateExists -and $Action -eq 'Uninstall' -and @($expectedBackups | Where-Object { Test-Path -LiteralPath $_ }).Count -eq 0) { throw "State missing; refusing blind restore: $stateFile" }
if ($stateExists) {
    $state = Get-Content -LiteralPath $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($smart -and -not $state.PSObject.Properties['Schema'] -and $state.PSObject.Properties['featureBackup']) {
        $legacyFiles = @()
        $legacyList = @(
            [pscustomobject]@{ Op=$ops[0]; Backup=[string]$state.featureBackup },
            [pscustomobject]@{ Op=$ops[1]; Backup=[string]$state.pluginsBackup }
        )
        foreach ($legacy in $legacyList) {
            if (-not $legacy.Backup -or -not (Test-Path -LiteralPath $legacy.Backup -PathType Leaf)) { throw 'Legacy smartaudio backup missing' }
            $legacyFiles += [pscustomobject]@{ Path=$legacy.Op.Path; Backup=$legacy.Backup; Hash=(Get-FileHash -LiteralPath $legacy.Backup).Hash; Pattern=$legacy.Op.Pattern }
        }
        $legacyRegistry = [pscustomobject]@{ Path=$regPath; Name='isSmartAudioAppValid'; KeyExisted=$true; Present=[bool]$state.regExisted; Kind='DWord'; Value=$(if ($state.regValue) { [int]$state.regValue } else { $null }) }
        $state = [pscustomobject]@{ Schema=1; Component=$component; PcManagerDir=$pcm; RegPath=$regPath; Files=$legacyFiles; Registry=$legacyRegistry; Status='Prepared'; MigratedFrom='legacy-smartaudio' }
        Save-State $state $stateFile
        Write-Output 'Migrated legacy smartaudio state (original backups preserved)'
    }
    if ($state.Schema -ne 1 -or $state.Component -ne $component -or $state.PcManagerDir -ne $pcm -or $state.RegPath -ne $regPath) { throw 'State identity mismatch' }
    if ($state.Files.Count -ne $ops.Count) { throw 'State file count mismatch' }
    for ($i=0; $i -lt $ops.Count; $i++) {
        $saved = $state.Files[$i]
        if ($saved.Path -ne $ops[$i].Path -or $saved.Pattern -ne $ops[$i].Pattern -or $saved.Backup -ne (Join-Path $StateRoot ((Split-Path -Leaf $ops[$i].Path)+'.orig'))) { throw 'State target mismatch' }
        if ((Get-FileHash -LiteralPath $saved.Backup).Hash -ne $saved.Hash) { throw 'Backup checksum mismatch' }
    }
    if ($state.Status -eq 'Restored') {
        if ($Action -eq 'Uninstall') { Write-Output "$component already restored; no changes."; return }
        # A failed installer rollback leaves a Restored marker; reopen from current targets.
        $archive = Join-Path $StateRoot ('restored-archive-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8))
        New-Item -ItemType Directory -Path $archive -Force | Out-Null
        Move-Item -LiteralPath $stateFile -Destination (Join-Path $archive 'state.json') -Force
        foreach ($b in $expectedBackups) { if (Test-Path -LiteralPath $b) { Move-Item -LiteralPath $b -Destination $archive -Force } }
        $stateExists = $false
        $state = $null
    }
}
if (-not $stateExists) {
    New-Item -ItemType Directory -Path $StateRoot -Force | Out-Null
    $files = @()
    foreach ($op in $ops) {
        $backup = Join-Path $StateRoot ((Split-Path -Leaf $op.Path)+'.orig')
        if (Test-Path -LiteralPath $backup) {
            if ((Get-FileHash -LiteralPath $backup).Hash.Length -ne 64) { throw "Invalid orphan backup: $backup" }
        } else {
            if ($Action -eq 'Uninstall') { throw "Missing state backup: $backup" }
            Copy-Item -LiteralPath $op.Path -Destination $backup
        }
        $files += [pscustomobject]@{ Path=$op.Path; Backup=$backup; Hash=(Get-FileHash -LiteralPath $backup).Hash; Pattern=$op.Pattern }
    }
    $reg = $null
    if ($smart) { $reg = Get-RegSnapshot $regPath 'isSmartAudioAppValid' }
    $state = [pscustomobject]@{ Schema=1; Component=$component; PcManagerDir=$pcm; RegPath=$regPath; Files=$files; Registry=$reg; Status='Prepared' }
    Save-State $state $stateFile
}
if ($Action -eq 'Uninstall') {
    if ($smart) { Restore-Reg $state.Registry }
    for ($i=$state.Files.Count-1; $i -ge 0; $i--) { Restore-File $state.Files[$i] }
    $state.Status = 'Restored'; Save-State $state $stateFile
    Write-Output "$component restored (user configuration retained)"
    return
}
foreach ($op in $ops) {
    $doc = Read-XmlText $op.Path
    $m = [regex]::Match($doc.Text,$op.Pattern)
    $replacement = $op.Replacement
    if ($smart -and $op.Path -like '*MdcCenterPlugins.xml') { $replacement = [regex]::Replace($m.Value,'<open>\s*\d+\s*</open>','<open>1</open>') }
    if ($m.Success) { $text = $doc.Text.Substring(0,$m.Index)+$replacement+$doc.Text.Substring($m.Index+$m.Length) }
    else { $text = $doc.Text.Replace('</Expansion>',"  $replacement`r`n</Expansion>") }
    if ($text -cne $doc.Text) { [IO.File]::WriteAllText($op.Path,$text,$doc.Encoding) }
}
if ($smart) {
    New-Item -Path $regPath -Force | Out-Null
    New-ItemProperty -LiteralPath $regPath -Name isSmartAudioAppValid -Value 1 -PropertyType DWord -Force | Out-Null
    $feature = Read-XmlText $ops[0].Path
    $section = [regex]::Match($feature.Text,$ops[0].Pattern).Value
    if ($section -notmatch '^<smartaudio>\s*<unsupport>\s*</unsupport>\s*</smartaudio>$') { throw 'SmartAudio support assertion failed' }
    $plugins = Read-XmlText $ops[1].Path
    if ([regex]::Match($plugins.Text,$ops[1].Pattern).Value -notmatch '<open>1</open>') { throw 'SmartAudio plugin assertion failed' }
    $r = Get-RegSnapshot $regPath 'isSmartAudioAppValid'
    if (-not $r.Present -or $r.Kind -ne 'DWord' -or $r.Value -ne 1 -or -not (Test-Path -LiteralPath $app -PathType Leaf)) { throw 'SmartAudio registry/component assertion failed' }
} else {
    if ([regex]::Match((Read-XmlText $ops[0].Path).Text,$ops[0].Pattern).Value -ne '<DriverLimitSwitch>0</DriverLimitSwitch>') { throw 'DriverLimitSwitch assertion failed' }
}
$state.Status='Installed'; Save-State $state $stateFile
Write-Output "$component installed and verified"

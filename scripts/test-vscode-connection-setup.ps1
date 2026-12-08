[CmdletBinding()]
param([string]$SetupScript = '')
$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if (-not $SetupScript) {
    $SetupScript = Join-Path $repoRoot 'artifacts\CodexRateMonitor\connect-vscode.ps1'
    if (-not [IO.File]::Exists($SetupScript)) { $SetupScript = Join-Path $repoRoot 'scripts\connect-vscode.ps1' }
}
$SetupScript = [IO.Path]::GetFullPath($SetupScript)
$sourceText = [IO.File]::ReadAllText($SetupScript, [Text.Encoding]::UTF8)
# Explicit UTF-8 decoding also supports source checkouts under Windows PS 5.1.
. ([scriptblock]::Create($sourceText)) -FunctionsOnly
$script:checks = 0
function Check([bool]$Value, [string]$Name) {
    $script:checks++
    if (-not $Value) { throw "FAIL: $Name" }
}
function Throws([scriptblock]$Action, [string]$Name) {
    $threw = $false
    try { & $Action | Out-Null } catch { $threw = $true }
    Check $threw $Name
}
function Put([string]$Path, [string]$Text, [bool]$Bom = $false) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($Bom)))
}
function Exe([string]$Path) { Put $Path 'MZ-fixture-only-not-executed' }
function Extension([string]$Root, [string]$Version) {
    $directory = Join-Path $Root ('openai.chatgpt-' + $Version + '-win32-x64')
    Put (Join-Path $directory 'package.json') '{"publisher":"openai","name":"chatgpt"}'
    $cli = Join-Path $directory 'bin\windows-x86_64\codex.exe'
    Exe $cli
    return $cli
}
function Manifest([string]$Root, [string[]]$CliPaths) {
    $entries = @($CliPaths | ForEach-Object {
        $directory = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($_)))
        [pscustomobject]@{ identifier = @{ id = 'openai.chatgpt' }; relativeLocation = [IO.Path]::GetFileName($directory) }
    })
    Put (Join-Path $Root 'extensions.json') (ConvertTo-Json -InputObject $entries -Depth 8)
}
$temporaryRoot = Join-Path ([IO.Path]::GetTempPath()) ('codex-connection-test-' + [guid]::NewGuid().ToString('N'))
$unicode = ([string][char]0x6D4B) + ([char]0x8BD5)
$package = Join-Path $temporaryRoot ('package ' + $unicode)
$code = Join-Path $temporaryRoot 'VS Code'
$appData = Join-Path $temporaryRoot 'roaming'
$profile = Join-Path $temporaryRoot 'user'
$extensions = Join-Path $profile '.vscode\extensions'
$settings = Join-Path $appData 'Code\User\settings.json'
$bridgeSettings = Join-Path $package 'bridge.settings.json'
$bridge = Join-Path $package 'CodexMonitorBridge.exe'
$monitor = Join-Path $package 'CodexRateMonitor.exe'
$codeExe = Join-Path $code 'Code.exe'
$script:atomicOriginal = (Get-Item Function:\Write-ConnectionAtomic).ScriptBlock
try {
    Exe $bridge; Exe $monitor; Exe $codeExe
    Check ((Get-ConnectionFullPath ('"' + $package + '"')) -eq $package) 'Quoted pasted path is normalized before validation'
    Check ((Get-ConnectionOption $null '--user-data-dir') -eq '') 'Unreadable command line is ignored safely'
    $cli1 = Extension $extensions '1.0.0'
    $cli2 = Extension $extensions '2.0.0'
    Manifest $extensions @($cli1)
    $common = @{ PackageDirectory = $package; VsCodeDirectory = $code; AppData = $appData; UserProfile = $profile; NonInteractive = $true }

    $samples = @(
        '{}',
        "// header`n{}`n",
        '{"other":1}',
        "{`r`n  // keep comment`r`n  `"other`": [1, {`"path`":`"https://host/a/*b*/`"},],`r`n}`r`n",
        "{`n  `"other`": 1 // keep trailing comment`n}",
        "{`n`t`"other`":true,`n`t/* keep block */`n}",
        '{"other":{"chatgpt.cliExecutable":"nested"},"chatgpt.cliExecutable":null}',
        '{"string":"escaped \\" and // text","other":-1.25e+3}'
    )
    # The final sample uses a normal escaped quote rather than an invalid string.
    $samples[7] = '{"string":"escaped \" and // text","other":-1.25e+3}'
    foreach ($text in $samples) {
        $updated = [CodexConnection.Jsonc]::SetString($text, 'chatgpt.cliExecutable', $bridge, $true)
        $field = [CodexConnection.Jsonc]::Inspect($updated, 'chatgpt.cliExecutable', $true)
        Check ($field.IsString -and $field.Value -eq $bridge) 'JSONC insertion yields exact path'
        Check ([CodexConnection.Jsonc]::SetString($updated, 'chatgpt.cliExecutable', $bridge, $true) -ceq $updated) 'JSONC insertion is idempotent'
        if ($text.Contains('keep')) { Check ($updated.Contains('keep')) 'JSONC comments survive' }
    }
    $existingText = "{`r`n  // " + $unicode + "`r`n  `"chatgpt.cliExecutable`" : `"old.exe`", // keep me`r`n  `"other`": [1,2,],`r`n}`r`n"
    $existingUpdated = [CodexConnection.Jsonc]::SetString($existingText, 'chatgpt.cliExecutable', 'new.exe', $true)
    Check ($existingUpdated -ceq $existingText.Replace('old.exe', 'new.exe')) 'Existing JSONC changes only target string'
    Check ([CodexConnection.Jsonc]::Inspect('{"chatgpt.\u0063liExecutable":"x"}', 'chatgpt.cliExecutable', $true).Value -eq 'x') 'Escaped property key resolves correctly'
    foreach ($bad in @('[]', '{', '{"a":01}', '{"a":true false}', '{/* open', '{"a":"\q"}', '{"chatgpt.cliExecutable":"x","chatgpt.\u0063liExecutable":"y"}')) {
        Throws { [CodexConnection.Jsonc]::Inspect($bad, 'chatgpt.cliExecutable', $true) } 'Malformed or duplicate JSONC rejected'
    }
    Throws { [CodexConnection.Jsonc]::Inspect('{"realCliPath":"a",}', 'realCliPath', $false) } 'Bridge config remains strict JSON'

    $plan = New-VsCodeConnectionPlan @common
    Check ($plan.Cli -eq $cli1 -and -not $plan.Portable) 'Manifest selects registered extension instead of newest folder'
    Check (-not [IO.File]::Exists($bridgeSettings) -and -not [IO.File]::Exists($settings)) 'Planning is read-only with missing files'
    $result = Invoke-VsCodeConnectionPlan $plan
    Check ($result.Changed -and $result.Backups.Count -eq 2) 'Both missing originals get absence backups'
    foreach ($backup in $result.Backups) { Check ([IO.File]::Exists($backup) -and $backup.EndsWith('.absent')) 'Absence backup exists' }
    Check ([CodexConnection.Jsonc]::Inspect((Read-ConnectionFile $bridgeSettings).Text, 'realCliPath', $false).Value -eq $cli1) 'Bridge points to real CLI'
    Check ([CodexConnection.Jsonc]::Inspect((Read-ConnectionFile $settings).Text, 'chatgpt.cliExecutable', $true).Value -eq $bridge) 'VS Code points to bridge'
    $beforeTime = [IO.File]::GetLastWriteTimeUtc($settings)
    $again = Invoke-VsCodeConnectionPlan (New-VsCodeConnectionPlan @common)
    Check (-not $again.Changed -and $again.Backups.Count -eq 0 -and [IO.File]::GetLastWriteTimeUtc($settings) -eq $beforeTime) 'Second setup is a no-op'

    $customCli = Join-Path $temporaryRoot 'custom\codex.exe'; Exe $customCli
    $override = [CodexConnection.Jsonc]::SetString('{}', 'chatgpt.cliExecutable', $customCli, $true)
    Put $settings $override
    Check ((New-VsCodeConnectionPlan @common).Cli -eq $customCli) 'Existing explicit real CLI wins over installed versions'
    $oldPackage = Join-Path $temporaryRoot 'old package'; $oldBridge = Join-Path $oldPackage 'CodexMonitorBridge.exe'; Exe $oldBridge
    Put (Join-Path $oldPackage 'bridge.settings.json') ([CodexConnection.Jsonc]::SetString('{}', 'realCliPath', $customCli, $false))
    Put $settings ([CodexConnection.Jsonc]::SetString('{}', 'chatgpt.cliExecutable', $oldBridge, $true))
    Check ((New-VsCodeConnectionPlan @common).Cli -eq $customCli) 'Existing bridge resolves its actual original CLI'
    Throws { New-VsCodeConnectionPlan @common -EnvironmentCli $cli2 } 'Conflicting environment override is blocked'
    Check ((New-VsCodeConnectionPlan @common -EnvironmentCli $customCli).EnvironmentOverride) 'Matching environment override is explicit'
    Throws { New-VsCodeConnectionPlan @common -CliPath $bridge } 'Recursive bridge CLI is rejected'
    Throws { New-VsCodeConnectionPlan @common -CliPath $monitor } 'Monitor cannot be used as CLI'
    Throws { New-VsCodeConnectionPlan @common -CliPath (Join-Path $temporaryRoot 'missing.exe') } 'Missing CLI prevents writing'

    Put $settings '{}'
    $rows = @(
        [pscustomobject]@{ ProcessId = 10; ParentProcessId = 0; Name = 'Code.exe'; ExecutablePath = $codeExe; CommandLine = 'Code.exe' },
        [pscustomobject]@{ ProcessId = 20; ParentProcessId = 10; Name = 'codex.exe'; ExecutablePath = $cli2; CommandLine = 'codex.exe app-server' },
        [pscustomobject]@{ ProcessId = 30; ParentProcessId = 10; Name = 'CodexRateMonitor.exe'; ExecutablePath = $monitor; CommandLine = 'monitor' },
        [pscustomobject]@{ ProcessId = 40; ParentProcessId = 30; Name = 'codex.exe'; ExecutablePath = $cli1; CommandLine = 'codex.exe app-server' }
    )
    $running = New-VsCodeConnectionPlan @common -ProcessRows $rows
    Check ($running.Cli -eq $cli2) 'Running extension CLI wins and quota descendant is excluded'
    $rows[1].ParentProcessId = 999
    Check ((New-VsCodeConnectionPlan @common -ProcessRows $rows).Cli -eq $cli1) 'Unrelated CLI processes are ignored'
    $auto = @{} + $common; $auto.Remove('VsCodeDirectory')
    Check ((New-VsCodeConnectionPlan @auto -ProcessRows @($rows[0]) -CliPath $cli1).CodeDirectory -eq $code) 'Running Code discovers nonstandard install directory'
    Manifest $extensions @($cli1, $cli2)
    Throws { New-VsCodeConnectionPlan @common } 'Multiple installed versions require a choice'
    [IO.File]::Delete((Join-Path $extensions 'extensions.json'))
    Throws { New-VsCodeConnectionPlan @common } 'Multiple unregistered versions are not sorted into a guess'
    Manifest $extensions @($cli1)
    Put (Join-Path $extensions 'extensions.json') '[]'
    Throws { New-VsCodeConnectionPlan @common } 'Missing registry entry with multiple candidates still requires a choice'
    Put (Join-Path $extensions '.obsolete') ('{"' + [IO.Path]::GetFileName([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($cli1)))) + '":true}')
    Check ((New-VsCodeConnectionPlan @common).Cli -eq $cli2) 'Unique package-validated non-obsolete fallback works when registry omits extension'
    [IO.File]::Delete((Join-Path $extensions '.obsolete'))
    Manifest $extensions @($cli1)

    $profileSettings = Join-Path $appData 'Code\User\profiles\test-profile\settings.json'
    Put $profileSettings '{}'
    Throws { New-VsCodeConnectionPlan @common } 'Multiple VS Code profiles require explicit choice'
    Check ((New-VsCodeConnectionPlan @common -SettingsPath $profileSettings).SettingsPath -eq $profileSettings) 'Explicit profile settings path is honored'
    [IO.Directory]::Delete([IO.Path]::GetDirectoryName($profileSettings), $true)
    $portable = Join-Path $code 'data'; $null = [IO.Directory]::CreateDirectory($portable)
    $portableExtensions = Join-Path $portable 'extensions'; $portableCli = Extension $portableExtensions '3.0.0'
    Manifest $portableExtensions @($portableCli)
    $portablePlan = New-VsCodeConnectionPlan @common
    Check ($portablePlan.Portable -and $portablePlan.Cli -eq $portableCli -and $portablePlan.SettingsPath -eq (Join-Path $portable 'user-data\User\settings.json')) 'Portable data controls both settings and extensions'
    [IO.Directory]::Delete($portable, $true)

    # Preserve byte-for-byte UTF-8 BOM, comments, unrelated settings and backup content.
    Put $settings $existingText $true
    Put $bridgeSettings '{"realCliPath":"old.exe","keep":17}' $true
    $beforeSettings = [IO.File]::ReadAllBytes($settings)
    $beforeBridge = [IO.File]::ReadAllBytes($bridgeSettings)
    $changePlan = New-VsCodeConnectionPlan @common -CliPath $cli1
    $written = Invoke-VsCodeConnectionPlan $changePlan
    Check ($written.Changed -and $written.Backups.Count -eq 2) 'Changed existing configs have two backups'
    Check (Test-ConnectionBytes ([IO.File]::ReadAllBytes($written.Backups[0])) $beforeBridge) 'Bridge backup preserves all original bytes'
    Check (Test-ConnectionBytes ([IO.File]::ReadAllBytes($written.Backups[1])) $beforeSettings) 'Settings backup preserves comments and BOM bytes'
    $nowSettings = [IO.File]::ReadAllBytes($settings)
    Check ($nowSettings[0] -eq 239 -and $nowSettings[1] -eq 187 -and $nowSettings[2] -eq 191) 'Existing UTF-8 BOM is preserved'
    Check ((Read-ConnectionFile $settings).Text.Contains('// keep me') -and (Read-ConnectionFile $settings).Text.Contains('"other": [1,2,],')) 'Unrelated JSONC content survives real write'
    Check ((Read-ConnectionFile $bridgeSettings).Text.Contains('"keep":17')) 'Unrelated bridge property survives'

    # A second write failure restores the first file and retains exact originals.
    [IO.File]::WriteAllBytes($settings, $beforeSettings); [IO.File]::WriteAllBytes($bridgeSettings, $beforeBridge)
    $rollbackPlan = New-VsCodeConnectionPlan @common -CliPath $cli1
    $script:atomicWrites = 0
    Set-Item Function:\Write-ConnectionAtomic -Value {
        param([string]$Path, [byte[]]$Bytes, [bool]$Replace)
        $script:atomicWrites++
        if ($script:atomicWrites -eq 2) { throw 'Injected second write failure.' }
        & $script:atomicOriginal $Path $Bytes $Replace
    }
    Throws { Invoke-VsCodeConnectionPlan $rollbackPlan } 'Write failure is surfaced'
    Check (Test-ConnectionBytes ([IO.File]::ReadAllBytes($settings)) $beforeSettings) 'Failed settings write preserves original'
    Check (Test-ConnectionBytes ([IO.File]::ReadAllBytes($bridgeSettings)) $beforeBridge) 'First write rolls back byte-for-byte'
    Set-Item Function:\Write-ConnectionAtomic -Value $script:atomicOriginal

    $stale = New-VsCodeConnectionPlan @common -CliPath $cli1
    Put $settings '{"user_changed":true}'
    Throws { Invoke-VsCodeConnectionPlan $stale } 'Concurrent user edit prevents write'
    Check ((Read-ConnectionFile $settings).Text -eq '{"user_changed":true}') 'Concurrent user edit is retained'
    Check (Test-ConnectionBytes ([IO.File]::ReadAllBytes($bridgeSettings)) $beforeBridge) 'Preflight conflict never changes bridge'

    [IO.File]::Delete($settings); [IO.File]::Delete($bridgeSettings)
    $missingPlan = New-VsCodeConnectionPlan @common -CliPath $cli1
    $script:atomicWrites = 0
    Set-Item Function:\Write-ConnectionAtomic -Value {
        param([string]$Path, [byte[]]$Bytes, [bool]$Replace)
        $script:atomicWrites++
        if ($script:atomicWrites -eq 2) { throw 'Injected missing-target failure.' }
        & $script:atomicOriginal $Path $Bytes $Replace
    }
    Throws { Invoke-VsCodeConnectionPlan $missingPlan } 'Missing-target transaction failure is surfaced'
    Check (-not [IO.File]::Exists($bridgeSettings) -and -not [IO.File]::Exists($settings)) 'Rollback restores original absence'
    Set-Item Function:\Write-ConnectionAtomic -Value $script:atomicOriginal

    if ($env:OS -eq 'Windows_NT') {
        # Exercise native Windows PowerShell 5.1 and default package self-location.
        $probe = Join-Path $package 'connect-vscode.ps1'; Put $probe $sourceText $true
        $start = New-Object Diagnostics.ProcessStartInfo
        $start.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $start.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $probe + '" -VsCodeDirectory "' + $code + '" -SettingsPath "' + $settings + '" -CliPath "' + $cli1 + '" -NonInteractive -WhatIf'
        $start.UseShellExecute = $false; $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
        $start.EnvironmentVariables.Remove('CODEX_MONITOR_REAL_CLI')
        $start.EnvironmentVariables['LIB'] = (Join-Path $temporaryRoot 'nonexistent-fortran-lib')
        $process = [Diagnostics.Process]::Start($start)
        try {
            $output = $process.StandardOutput.ReadToEndAsync(); $errorOutput = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(15000)) { $process.Kill(); throw 'WhatIf native process timed out.' }
            Check ($process.ExitCode -eq 0) ('Native PS5.1 WhatIf succeeds: ' + $output.Result + $errorOutput.Result)
            Check (-not [IO.File]::Exists($bridgeSettings) -and -not [IO.File]::Exists($settings)) 'Native WhatIf never creates either config'
        } finally { $process.Dispose() }
    }
    $cmd = [IO.File]::ReadAllText((Join-Path $repoRoot 'scripts\connect-vscode.cmd'), [Text.Encoding]::UTF8)
    Check ($cmd.Contains('%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe') -and $cmd.Contains('-NoProfile -ExecutionPolicy Bypass')) 'Launcher uses system Windows PowerShell with process-only policy'
    Check (-not $sourceText.Contains('Set-ExecutionPolicy') -and -not $sourceText.Contains('Stop-Process')) 'Setup does not change policy or close VS Code'
    Write-Output ('PASS: ' + $script:checks + ' VS Code connection setup checks.')
} finally {
    Set-Item Function:\Write-ConnectionAtomic -Value $script:atomicOriginal
    if ([IO.Directory]::Exists($temporaryRoot)) { [IO.Directory]::Delete($temporaryRoot, $true) }
}

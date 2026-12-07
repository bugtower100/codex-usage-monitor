[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$VsCodeDirectory = '',
    [string]$PackageDirectory = '',
    [string]$SettingsPath = '',
    [string]$CliPath = '',
    [string]$ExtensionDirectory = '',
    [switch]$NonInteractive,
    [switch]$FunctionsOnly
)

$ErrorActionPreference = 'Stop'

# Parse JSONC and edit only one top-level value. No settings reserialization.
if (-not ('CodexConnection.Jsonc' -as [type])) {
    # A stale native compiler LIB path (e.g. from Fortran) can turn a
    # harmless reference-search warning into a terminating Add-Type error.
    # Isolate this one compilation; restore the caller's process environment.
    $originalLib = [Environment]::GetEnvironmentVariable('LIB', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('LIB', $null, 'Process')
        Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Text.RegularExpressions;
namespace CodexConnection {
    public sealed class Field {
        public bool Found, IsString, IsNull, TrailingComma;
        public string Value;
        public int Start, End, Close, LastEnd, FirstKey = -1;
    }
    public sealed class Jsonc {
        private string text, key;
        private int pos;
        private bool comments;
        private Field field = new Field();
        private Jsonc(string input, string property, bool allowComments) {
            text = input; key = property; comments = allowComments;
        }
        private void Fail() { throw new FormatException("Invalid JSON settings near character " + pos + "."); }
        private void Space() {
            while (pos < text.Length) {
                if (char.IsWhiteSpace(text[pos]) || (pos == 0 && text[pos] == '\ufeff')) { pos++; continue; }
                if (!comments || text[pos] != '/' || pos + 1 == text.Length) return;
                if (text[pos + 1] == '/') {
                    pos += 2; while (pos < text.Length && text[pos] != '\n' && text[pos] != '\r') pos++;
                } else if (text[pos + 1] == '*') {
                    int end = text.IndexOf("*/", pos + 2, StringComparison.Ordinal);
                    if (end < 0) Fail(); pos = end + 2;
                } else return;
            }
        }
        private string StringValue() {
            if (pos >= text.Length || text[pos++] != '"') { Fail(); return null; }
            var value = new StringBuilder();
            while (pos < text.Length) {
                char c = text[pos++];
                if (c == '"') return value.ToString();
                if (c < 32) Fail();
                if (c != '\\') { value.Append(c); continue; }
                if (pos == text.Length) Fail();
                c = text[pos++];
                switch (c) {
                    case '"': case '\\': case '/': value.Append(c); break;
                    case 'b': value.Append('\b'); break;
                    case 'f': value.Append('\f'); break;
                    case 'n': value.Append('\n'); break;
                    case 'r': value.Append('\r'); break;
                    case 't': value.Append('\t'); break;
                    case 'u':
                        if (pos + 4 > text.Length) Fail();
                        int code;
                        if (!int.TryParse(text.Substring(pos, 4), System.Globalization.NumberStyles.HexNumber,
                            System.Globalization.CultureInfo.InvariantCulture, out code)) Fail();
                        value.Append((char)code); pos += 4; break;
                    default: Fail(); break;
                }
            }
            Fail(); return null;
        }
        private void Value(int depth) {
            if (depth > 100) Fail(); Space(); if (pos >= text.Length) Fail();
            char c = text[pos];
            if (c == '"') { StringValue(); return; }
            if (c == '{') { Object(depth + 1, false); return; }
            if (c == '[') {
                pos++; Space(); if (pos < text.Length && text[pos] == ']') { pos++; return; }
                while (true) {
                    Value(depth + 1); Space(); if (pos >= text.Length) Fail();
                    if (text[pos] == ']') { pos++; return; }
                    if (text[pos++] != ',') Fail(); Space();
                    if (pos < text.Length && text[pos] == ']') { if (!comments) Fail(); pos++; return; }
                }
            }
            foreach (string literal in new[] { "true", "false", "null" }) {
                if (pos + literal.Length <= text.Length && text.Substring(pos, literal.Length) == literal) {
                    pos += literal.Length; return;
                }
            }
            Match number = Regex.Match(text.Substring(pos), @"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?");
            if (!number.Success) Fail(); pos += number.Length;
        }
        private void Object(int depth, bool root) {
            if (depth > 100 || pos >= text.Length || text[pos++] != '{') Fail();
            Space(); if (pos < text.Length && text[pos] == '}') { if (root) field.Close = pos; pos++; return; }
            while (true) {
                int nameStart = pos; string name = StringValue(); Space();
                if (pos >= text.Length || text[pos++] != ':') Fail(); Space();
                int start = pos; bool isString = pos < text.Length && text[pos] == '"';
                string decoded = isString ? StringValue() : null;
                if (!isString) Value(depth + 1);
                int end = pos;
                if (root) {
                    if (field.FirstKey < 0) field.FirstKey = nameStart;
                    field.LastEnd = end;
                    if (name == key) {
                        if (field.Found) throw new FormatException("Duplicate setting: " + key);
                        field.Found = true; field.IsString = isString; field.Value = decoded;
                        field.IsNull = text.Substring(start, end - start) == "null";
                        field.Start = start; field.End = end;
                    }
                }
                Space(); if (pos >= text.Length) Fail();
                if (text[pos] == '}') { if (root) field.Close = pos; pos++; return; }
                if (text[pos++] != ',') Fail(); Space();
                if (pos < text.Length && text[pos] == '}') {
                    if (!comments) Fail(); if (root) { field.TrailingComma = true; field.Close = pos; } pos++; return;
                }
            }
        }
        public static Field Inspect(string text, string key, bool allowComments) {
            var parser = new Jsonc(text, key, allowComments);
            parser.Space(); parser.Object(0, true); parser.Space();
            if (parser.pos != text.Length) parser.Fail(); return parser.field;
        }
        private static string Quote(string value) {
            var result = new StringBuilder("\"");
            foreach (char c in value) {
                if (c == '"' || c == '\\') result.Append('\\').Append(c);
                else if (c < 32) result.Append("\\u").Append(((int)c).ToString("x4"));
                else result.Append(c);
            }
            return result.Append('"').ToString();
        }
        private static bool White(string value) { return value.Trim(' ', '\t', '\r').Length == 0; }
        public static string SetString(string text, string key, string value, bool allowComments) {
            Field f = Inspect(text, key, allowComments);
            if (f.Found) {
                if (f.IsString && f.Value == value) return text;
                return text.Substring(0, f.Start) + Quote(value) + text.Substring(f.End);
            }
            string newline = text.Contains("\r\n") ? "\r\n" : text.Contains("\n") ? "\n" : "\r\n";
            string indent = "  ";
            if (f.FirstKey >= 0) {
                int line = text.LastIndexOf('\n', f.FirstKey) + 1;
                string candidate = text.Substring(line, f.FirstKey - line);
                if (White(candidate)) indent = candidate;
            }
            int closeLine = text.LastIndexOf('\n', f.Close) + 1;
            int insert = White(text.Substring(closeLine, f.Close - closeLine)) ? closeLine : f.Close;
            if (f.LastEnd > 0 && !f.TrailingComma) {
                text = text.Insert(f.LastEnd, ","); insert++;
            }
            string prefix = insert > 0 && text[insert - 1] != '\n' ? newline : "";
            return text.Insert(insert, prefix + indent + Quote(key) + ": " + Quote(value) +
                (f.TrailingComma ? "," : "") + newline);
        }
    }
}
'@
    } finally {
        [Environment]::SetEnvironmentVariable('LIB', $originalLib, 'Process')
    }
}

function Get-ConnectionFullPath([string]$Path) {
    if (-not [string]::IsNullOrWhiteSpace($Path)) { $Path = $Path.Trim().Trim('"') }
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.Path]::IsPathRooted($Path)) {
        throw "请提供绝对路径：$Path"
    }
    return [IO.Path]::GetFullPath($Path)
}
function Test-ConnectionSamePath([string]$Left, [string]$Right) {
    return [string]::Equals([IO.Path]::GetFullPath($Left), [IO.Path]::GetFullPath($Right), [StringComparison]::OrdinalIgnoreCase)
}
function Assert-ConnectionExe([string]$Path, [string]$Label) {
    $full = Get-ConnectionFullPath $Path
    if (-not [IO.File]::Exists($full) -or [IO.Path]::GetExtension($full) -ine '.exe') {
        throw "$Label 不存在或不是原生 EXE：$full"
    }
    return $full
}
function Read-ConnectionFile([string]$Path) {
    $full = Get-ConnectionFullPath $Path
    if ([IO.Directory]::Exists($full)) { throw "配置路径是文件夹：$full" }
    $exists = [IO.File]::Exists($full)
    [byte[]]$bytes = @()
    $encoding = New-Object Text.UTF8Encoding($false, $true)
    $skip = 0
    if ($exists) {
        if ((Get-Item -LiteralPath $full).Length -gt 4194304) { throw "配置文件超过 4 MiB，请手动检查：$full" }
        $bytes = [IO.File]::ReadAllBytes($full)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) {
            $encoding = New-Object Text.UTF8Encoding($true, $true); $skip = 3
        } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254) {
            $encoding = New-Object Text.UnicodeEncoding($false, $true, $true); $skip = 2
        } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 254 -and $bytes[1] -eq 255) {
            $encoding = New-Object Text.UnicodeEncoding($true, $true, $true); $skip = 2
        }
    }
    $text = if ($exists) { $encoding.GetString($bytes, $skip, $bytes.Length - $skip) } else { "{}`r`n" }
    if ([string]::IsNullOrWhiteSpace($text)) { $text = "{}`r`n" }
    [pscustomobject]@{ Path = $full; Exists = $exists; Bytes = $bytes; Text = $text; Encoding = $encoding }
}
function Get-ConnectionTextBytes($State, [string]$Text) {
    return ,([byte[]]($State.Encoding.GetPreamble() + $State.Encoding.GetBytes($Text)))
}
function Select-ConnectionPath([string]$Label, [string[]]$Candidates, [switch]$NonInteractive) {
    $items = @($Candidates | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
    if ($items.Count -eq 1) { return $items[0] }
    if ($NonInteractive) { throw "$Label 无法唯一确定。请使用明确路径参数。候选：$($items -join '；')" }
    Write-Host "`n$Label"
    for ($index = 0; $index -lt $items.Count; $index++) { Write-Host ('  {0}. {1}' -f ($index + 1), $items[$index]) }
    $answer = Read-Host '请输入序号，或粘贴完整路径（留空取消）'
    if ([string]::IsNullOrWhiteSpace($answer)) { throw '已取消，没有修改配置。' }
    $number = 0
    if ([int]::TryParse($answer, [ref]$number) -and $number -gt 0 -and $number -le $items.Count) { return $items[$number - 1] }
    return Get-ConnectionFullPath $answer
}
function Get-ConnectionProcessRows {
    try { return @(Get-CimInstance Win32_Process -ErrorAction Stop | Select-Object ProcessId, ParentProcessId, Name, ExecutablePath, CommandLine) }
    catch { Write-Verbose '无法读取进程路径，将使用明确配置或扩展安装清单。'; return @() }
}
function Get-ConnectionOption([string]$CommandLine, [string]$Option) {
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return '' }
    $pattern = '(?:^|\s)' + [regex]::Escape($Option) + '(?:=|\s+)(?:"([^"]+)"|([^\s"]+))'
    $match = [regex]::Match($CommandLine, $pattern)
    if ($match.Success) { if ($match.Groups[1].Success) { return $match.Groups[1].Value }; return $match.Groups[2].Value }
    return ''
}
function Get-ConnectionRunningCli($Rows, [string]$CodeExe, [string]$MonitorExe) {
    $byId = @{}
    foreach ($row in $Rows) { $byId[[string]$row.ProcessId] = $row }
    foreach ($row in $Rows) {
        if ($row.Name -ine 'codex.exe' -or -not $row.ExecutablePath -or $row.CommandLine -notmatch '(?:^|\s|\")app-server(?:\s|\"|$)') { continue }
        $cursor = $row; $seen = @{}; $fromCode = $false; $fromMonitor = $false
        for ($depth = 0; $depth -lt 32 -and $cursor; $depth++) {
            $id = [string]$cursor.ProcessId
            if ($seen.ContainsKey($id)) { break }; $seen[$id] = $true
            if ($cursor.Name -ieq 'CodexRateMonitor.exe' -or ($cursor.ExecutablePath -and (Test-ConnectionSamePath $cursor.ExecutablePath $MonitorExe))) { $fromMonitor = $true; break }
            if ($cursor.ExecutablePath -and (Test-ConnectionSamePath $cursor.ExecutablePath $CodeExe)) { $fromCode = $true }
            $cursor = $byId[[string]$cursor.ParentProcessId]
        }
        if ($fromCode -and -not $fromMonitor -and $row.ExecutablePath -match '(?i)[\\/]openai\.chatgpt-[^\\/]+[\\/]') {
            Assert-ConnectionExe $row.ExecutablePath '正在运行的 Codex CLI'
        }
    }
}
function Get-ConnectionExtensionCli([string]$Directory) {
    if (-not [IO.Directory]::Exists($Directory)) { return @() }
    $package = Join-Path $Directory 'package.json'
    if (-not [IO.File]::Exists($package)) { return @() }
    $metadata = [IO.File]::ReadAllText($package, [Text.Encoding]::UTF8) | ConvertFrom-Json
    if ($metadata.publisher -ine 'openai' -or $metadata.name -ine 'chatgpt') { return @() }
    # Only this extension's bundled native CLI; never another global/quota CLI.
    $bin = Join-Path $Directory 'bin'
    if ([IO.Directory]::Exists($bin)) {
        @(Get-ChildItem -LiteralPath $bin -Filter codex.exe -File -Recurse | Select-Object -ExpandProperty FullName)
    }
}
function Get-ConnectionInstalledCli([string]$ExtensionsDirectory, [string]$SelectedSettings) {
    $manifest = Join-Path $ExtensionsDirectory 'extensions.json'
    if ($SelectedSettings -match '[\\/]profiles[\\/][^\\/]+[\\/]settings\.json$') {
        $profileManifest = Join-Path ([IO.Path]::GetDirectoryName($SelectedSettings)) 'extensions.json'
        if ([IO.File]::Exists($profileManifest)) { $manifest = $profileManifest }
    }
    if ([IO.File]::Exists($manifest)) {
        $records = @([IO.File]::ReadAllText($manifest, [Text.Encoding]::UTF8) | ConvertFrom-Json)
        $roots = @()
        foreach ($entry in $records) {
            if ($entry.identifier.id -ine 'openai.chatgpt') { continue }
            $location = ''
            if ($entry.relativeLocation) { $location = Join-Path $ExtensionsDirectory ([string]$entry.relativeLocation) }
            elseif ($entry.location -is [string]) {
                $location = [string]$entry.location
                if (-not [IO.Path]::IsPathRooted($location)) { $location = Join-Path $ExtensionsDirectory $location }
            } elseif ($entry.location.fsPath) { $location = [string]$entry.location.fsPath }
            elseif ($entry.location.path -and (-not $entry.location.scheme -or $entry.location.scheme -eq 'file')) {
                $location = [uri]::UnescapeDataString([string]$entry.location.path)
                if ($location -match '^/[A-Za-z]:/') { $location = $location.Substring(1) }
            }
            if ($location -and [IO.Directory]::Exists($location)) { $roots += [IO.Path]::GetFullPath($location) }
        }
    } else { $roots = @() }
    $validated = @($roots | Sort-Object -Unique | ForEach-Object { Get-ConnectionExtensionCli $_ })
    if ($validated.Count -gt 0) { return $validated }
    # Some VS Code builds omit an installed extension from extensions.json.
    # Search only the selected root and still require its package identity.
    # Multiple candidates remain an explicit choice, not a guessed version.
    if ([IO.Directory]::Exists($ExtensionsDirectory)) {
        $obsolete = @()
        $obsoleteFile = Join-Path $ExtensionsDirectory '.obsolete'
        if ([IO.File]::Exists($obsoleteFile)) {
            $obsolete = @(([IO.File]::ReadAllText($obsoleteFile, [Text.Encoding]::UTF8) | ConvertFrom-Json).PSObject.Properties |
                Where-Object { $_.Value -eq $true } | Select-Object -ExpandProperty Name)
        }
        foreach ($directory in @(Get-ChildItem -LiteralPath $ExtensionsDirectory -Directory -Filter 'openai.chatgpt-*')) {
            if ($directory.Name -notin $obsolete -and -not ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                Get-ConnectionExtensionCli $directory.FullName
            }
        }
    }
}
function New-VsCodeConnectionPlan {
    param([string]$PackageDirectory, [string]$VsCodeDirectory, [string]$SettingsPath,
        [string]$CliPath, [string]$ExtensionDirectory, [string]$AppData, [string]$UserProfile,
        [string]$EnvironmentCli, [object[]]$ProcessRows = @(), [switch]$NonInteractive)
    $package = Get-ConnectionFullPath $PackageDirectory
    $bridge = Assert-ConnectionExe (Join-Path $package 'CodexMonitorBridge.exe') '桥接器'
    $monitor = Assert-ConnectionExe (Join-Path $package 'CodexRateMonitor.exe') '监视器'
    if (-not $VsCodeDirectory) {
        $installs = @($ProcessRows | Where-Object { $_.Name -ieq 'Code.exe' -and $_.ExecutablePath } | ForEach-Object { [IO.Path]::GetDirectoryName($_.ExecutablePath) })
        foreach ($base in @($env:LOCALAPPDATA, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
            if ($base) {
                foreach ($relative in @('Microsoft VS Code', 'Programs\Microsoft VS Code')) {
                    $candidate = Join-Path $base $relative
                    if ([IO.File]::Exists((Join-Path $candidate 'Code.exe'))) { $installs += $candidate }
                }
            }
        }
        $VsCodeDirectory = Select-ConnectionPath '选择要接入的 VS Code 安装目录' $installs -NonInteractive:$NonInteractive
    }
    $codeDirectory = Get-ConnectionFullPath $VsCodeDirectory
    $codeExe = Assert-ConnectionExe (Join-Path $codeDirectory 'Code.exe') 'VS Code'
    $portable = [IO.Directory]::Exists((Join-Path $codeDirectory 'data'))
    $codeRows = @($ProcessRows | Where-Object { $_.ExecutablePath -and (Test-ConnectionSamePath $_.ExecutablePath $codeExe) })
    if ($portable) {
        $userDirectory = Join-Path $codeDirectory 'data\user-data\User'
        $extensions = Join-Path $codeDirectory 'data\extensions'
    } else {
        if (-not $AppData -or -not $UserProfile) { throw '无法确定当前用户目录，请在 Windows 用户会话运行。' }
        $customUsers = @($codeRows | ForEach-Object { Get-ConnectionOption $_.CommandLine '--user-data-dir' } | Where-Object { $_ } | Sort-Object -Unique)
        if ($customUsers.Count -gt 1 -and -not $SettingsPath) { throw '检测到多个 --user-data-dir，请用 -SettingsPath 指定当前用户设置。' }
        $userDirectory = if ($customUsers.Count -eq 1) { Join-Path (Get-ConnectionFullPath $customUsers[0]) 'User' } else { Join-Path $AppData 'Code\User' }
        $extensions = Join-Path $UserProfile '.vscode\extensions'
        $customExtensions = @($codeRows | ForEach-Object { Get-ConnectionOption $_.CommandLine '--extensions-dir' } | Where-Object { $_ } | Sort-Object -Unique)
        if ($customExtensions.Count -gt 1 -and -not $ExtensionDirectory) { throw '检测到多个扩展目录，请用 -ExtensionDirectory 指定。' }
        if ($customExtensions.Count -eq 1) { $extensions = Get-ConnectionFullPath $customExtensions[0] }
    }
    if ($ExtensionDirectory) { $extensions = Get-ConnectionFullPath $ExtensionDirectory }
    if (-not $SettingsPath) {
        $settingsCandidates = @(Join-Path $userDirectory 'settings.json')
        $profiles = Join-Path $userDirectory 'profiles'
        if ([IO.Directory]::Exists($profiles)) {
            $settingsCandidates += @(Get-ChildItem -LiteralPath $profiles -Directory | ForEach-Object { Join-Path $_.FullName 'settings.json' })
        }
        $SettingsPath = Select-ConnectionPath '选择当前 VS Code 配置文件的 settings.json' $settingsCandidates -NonInteractive:$NonInteractive
    }
    $settings = Read-ConnectionFile $SettingsPath
    $setting = [CodexConnection.Jsonc]::Inspect($settings.Text, 'chatgpt.cliExecutable', $true)
    if ($setting.Found -and -not $setting.IsString -and -not $setting.IsNull) { throw 'chatgpt.cliExecutable 不是字符串，请先检查用户设置。' }
    $source = '明确指定的 CLI'
    if (-not $CliPath -and $setting.IsString -and $setting.Value) {
        $existing = Get-ConnectionFullPath $setting.Value
        if ([IO.Path]::GetFileName($existing) -ieq 'CodexMonitorBridge.exe') {
            $previous = Read-ConnectionFile (Join-Path ([IO.Path]::GetDirectoryName($existing)) 'bridge.settings.json')
            $configured = [CodexConnection.Jsonc]::Inspect($previous.Text, 'realCliPath', $false)
            if ($configured.IsString -and $configured.Value) { $CliPath = $configured.Value; $source = '已有桥接配置' }
            elseif ($EnvironmentCli) { $CliPath = $EnvironmentCli; $source = '已有桥接器的环境配置' }
            else { throw '已有桥接设置缺少 realCliPath，请使用 -CliPath 明确指定原生 CLI。' }
        } else { $CliPath = $existing; $source = '已有 chatgpt.cliExecutable' }
    }
    if (-not $CliPath) {
        $running = @(Get-ConnectionRunningCli $ProcessRows $codeExe $monitor | Sort-Object -Unique)
        if ($running.Count -gt 0) { $choices = $running; $source = '该 VS Code 正在运行的 Codex 扩展' }
        else { $choices = @(Get-ConnectionInstalledCli $extensions $settings.Path | Sort-Object -Unique); $source = 'Codex 扩展安装清单/安装目录' }
        $CliPath = Select-ConnectionPath '选择当前扩展实际使用的原生 codex.exe（不确定请取消）' $choices -NonInteractive:$NonInteractive
    }
    $cli = Assert-ConnectionExe $CliPath '真实 Codex CLI'
    if ((Test-ConnectionSamePath $cli $bridge) -or (Test-ConnectionSamePath $cli $monitor) -or [IO.Path]::GetFileName($cli) -ieq 'CodexMonitorBridge.exe' -or [IO.Path]::GetFileName($cli) -ieq 'CodexRateMonitor.exe') {
        throw '真实 CLI 不能是桥接器或监视器自身。请选择扩展附带的原生 codex.exe。'
    }
    if ($EnvironmentCli) {
        $environmentPath = Assert-ConnectionExe $EnvironmentCli 'CODEX_MONITOR_REAL_CLI 环境覆盖'
        if (-not (Test-ConnectionSamePath $environmentPath $cli)) {
            throw "CODEX_MONITOR_REAL_CLI 正在覆盖为另一条路径：$environmentPath。请自行核对环境变量后重试；本工具不会修改环境变量。"
        }
    }
    $bridgeSettings = Read-ConnectionFile (Join-Path $package 'bridge.settings.json')
    $newBridge = [CodexConnection.Jsonc]::SetString($bridgeSettings.Text, 'realCliPath', $cli, $false)
    $profileManifest = ''
    if ($settings.Path -match '[\\/]profiles[\\/][^\\/]+[\\/]settings\.json$') {
        $candidate = Join-Path ([IO.Path]::GetDirectoryName($settings.Path)) 'extensions.json'
        if ([IO.File]::Exists($candidate)) { $profileManifest = $candidate }
    }
    $newBridge = [CodexConnection.Jsonc]::SetString($newBridge, 'extensionManifestPath', $profileManifest, $false)
    $newSettings = [CodexConnection.Jsonc]::SetString($settings.Text, 'chatgpt.cliExecutable', $bridge, $true)
    $changes = @(
        [pscustomobject]@{ Original = $bridgeSettings; Bytes = (Get-ConnectionTextBytes $bridgeSettings $newBridge) },
        [pscustomobject]@{ Original = $settings; Bytes = (Get-ConnectionTextBytes $settings $newSettings) }
    )
    if (Test-ConnectionSamePath $bridgeSettings.Path $settings.Path) { throw '桥接配置和 VS Code 用户设置必须是两个不同的文件。' }
    [pscustomobject]@{ CodeDirectory = $codeDirectory; CodeExe = $codeExe; Portable = $portable;
        Bridge = $bridge; Monitor = $monitor; Cli = $cli; CliSource = $source; EnvironmentOverride = [bool]$EnvironmentCli;
        SettingsPath = $settings.Path; Changes = $changes }
}
function Test-ConnectionBytes([byte[]]$Left, [byte[]]$Right) {
    if ($Left.Length -ne $Right.Length) { return $false }
    for ($index = 0; $index -lt $Left.Length; $index++) { if ($Left[$index] -ne $Right[$index]) { return $false } }
    return $true
}
function Assert-ConnectionUnchanged($State) {
    if ([IO.File]::Exists($State.Path) -ne $State.Exists -or [IO.Directory]::Exists($State.Path)) { throw "配置已被其他程序修改，请重新运行：$($State.Path)" }
    if ($State.Exists -and -not (Test-ConnectionBytes ([IO.File]::ReadAllBytes($State.Path)) $State.Bytes)) { throw "配置已被其他程序修改，请重新运行：$($State.Path)" }
}
function Write-ConnectionAtomic([string]$Path, [byte[]]$Bytes, [bool]$Replace) {
    $temporary = $Path + '.codex-monitor-' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllBytes($temporary, $Bytes)
        if ($Replace) { [IO.File]::Replace($temporary, $Path, [NullString]::Value) } else { [IO.File]::Move($temporary, $Path) }
    } finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}
function Invoke-VsCodeConnectionPlan($Plan) {
    foreach ($path in @($Plan.CodeExe, $Plan.Bridge, $Plan.Monitor, $Plan.Cli)) { $null = Assert-ConnectionExe $path '配置引用的程序' }
    foreach ($change in $Plan.Changes) { Assert-ConnectionUnchanged $change.Original }
    $changed = @($Plan.Changes | Where-Object { -not $_.Original.Exists -or -not (Test-ConnectionBytes $_.Original.Bytes $_.Bytes) })
    if ($changed.Count -eq 0) { return [pscustomobject]@{ Changed = $false; Backups = @() } }
    $stamp = [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $backups = @(); $applied = New-Object Collections.ArrayList
    try {
        # Preserve both originals before either target is replaced.
        foreach ($change in $Plan.Changes) {
            $state = $change.Original
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($state.Path))
            Assert-ConnectionUnchanged $state
            $backup = $state.Path + '.codex-monitor-backup-' + $stamp
            if ($state.Exists) { [IO.File]::WriteAllBytes($backup, $state.Bytes) }
            else { $backup += '.absent'; [IO.File]::WriteAllText($backup, 'This file did not exist before connection setup.', (New-Object Text.UTF8Encoding($false))) }
            $backups += $backup
        }
        foreach ($change in $changed) {
            Assert-ConnectionUnchanged $change.Original
            Write-ConnectionAtomic $change.Original.Path $change.Bytes $change.Original.Exists
            $null = $applied.Add($change)
        }
        return [pscustomobject]@{ Changed = $true; Backups = $backups }
    } catch {
        $failure = $_.Exception.Message; $rollbackErrors = @()
        for ($index = $applied.Count - 1; $index -ge 0; $index--) {
            $change = $applied[$index]; $state = $change.Original
            try {
                if (-not [IO.File]::Exists($state.Path) -or -not (Test-ConnectionBytes ([IO.File]::ReadAllBytes($state.Path)) $change.Bytes)) { throw "文件又被外部修改，保留当前内容：$($state.Path)" }
                if ($state.Exists) { Write-ConnectionAtomic $state.Path $state.Bytes $true }
                else { [IO.File]::Delete($state.Path) }
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        $detail = if ($rollbackErrors.Count) { '部分文件需从备份恢复：' + ($rollbackErrors -join '；') } else { '已撤销本次写入，原配置保持不变。' }
        throw ($failure + "`n" + $detail + "`n备份：" + ($backups -join '；'))
    }
}

if ($FunctionsOnly) { return }
try {
    if ($env:OS -ne 'Windows_NT') { throw '本工具用于 Windows 原生 VS Code。' }
    if (-not $PackageDirectory) { $PackageDirectory = $PSScriptRoot }
    $plan = New-VsCodeConnectionPlan -PackageDirectory $PackageDirectory -VsCodeDirectory $VsCodeDirectory `
        -SettingsPath $SettingsPath -CliPath $CliPath -ExtensionDirectory $ExtensionDirectory `
        -AppData $env:APPDATA -UserProfile $env:USERPROFILE -EnvironmentCli $env:CODEX_MONITOR_REAL_CLI `
        -ProcessRows @(Get-ConnectionProcessRows) -NonInteractive:$NonInteractive
    Write-Host "`nVS Code 审批提醒接入计划"
    Write-Host "VS Code：$($plan.CodeDirectory)"
    Write-Host "模式：$(if ($plan.Portable) { '便携版 data' } else { '当前 Windows 用户' })"
    Write-Host "用户设置：$($plan.SettingsPath)"
    Write-Host "真实 CLI：$($plan.Cli)"
    Write-Host "来源：$($plan.CliSource)"
    Write-Host "桥接器：$($plan.Bridge)"
    if ($plan.EnvironmentOverride) { Write-Host '检测到 CODEX_MONITOR_REAL_CLI，与本次真实 CLI 一致；环境变量保持原样。' }
    if ($PSCmdlet.ShouldProcess($plan.SettingsPath, '备份并配置 VS Code 审批提醒桥接')) {
        $result = Invoke-VsCodeConnectionPlan $plan
        if ($result.Changed) {
            Write-Host "`n接入配置已保存。两处原配置的备份：" -ForegroundColor Green
            foreach ($backup in $result.Backups) { Write-Host "  $backup" }
        } else { Write-Host "`n配置已正确，无需重复修改。" -ForegroundColor Green }
        Write-Host '下一步：回到 VS Code，运行 Developer: Reload Window（重载窗口），再打开 Codex 开始任务。'
        Write-Host '配置成功不代表运行通道已经连接；重载后托盘应显示“桥接已连接”。操作批准仍在 VS Code 中完成。'
    } else { Write-Host '仅预览，没有创建备份或修改任何配置。' }
} catch {
    Write-Host "`n接入失败：$($_.Exception.Message)" -ForegroundColor Red
    Write-Host '可用 -VsCodeDirectory、-SettingsPath、-CliPath 明确指定路径后重试。'
    exit 1
}

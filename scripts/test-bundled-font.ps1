[CmdletBinding()]
param(
    [string]$MonitorPath = '',
    [string]$CompilerPath = '',
    [string]$RuntimePath = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$monitorExe = if ([string]::IsNullOrWhiteSpace($MonitorPath)) {
    Join-Path $repoRoot 'artifacts\CodexRateMonitor\CodexRateMonitor.exe'
} else { [IO.Path]::GetFullPath($MonitorPath) }
if (-not (Test-Path -LiteralPath $monitorExe)) { throw 'Build the monitor first.' }
$manifest = Get-Content -LiteralPath (Join-Path $repoRoot 'assets\fonts\wenkai-manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$fontRoot = Join-Path (Split-Path $monitorExe -Parent) 'resources\fonts'
foreach ($item in @(@($manifest.file, $manifest.sha256), @($manifest.license, $manifest.licenseSha256))) {
    $path = Join-Path $fontRoot $item[0]
    if (-not (Test-Path -LiteralPath $path) -or
        (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $item[1]) {
        throw "The packaged font or its full license is missing or changed: $($item[0])"
    }
}
$testRoot = Join-Path $repoRoot '.build\bundled-font-test'
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$testSource = Join-Path $testRoot 'BundledFontRegression.cs'
$testExe = Join-Path $testRoot 'BundledFontRegression.exe'
@'
using System;
using System.Drawing;
using System.IO;
using System.Reflection;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class BundledFontRegression
{
    private const BindingFlags Flags = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;
    private static Type loader, typography;
    private static object style;
    private static int checks;
    private static void Check(bool value, string message) { checks++; if (!value) throw new Exception(message); }
    private static object Read(string name) { return loader.GetProperty(name, Flags).GetValue(null, null); }
    private static void Set(string name, object value) { style.GetType().GetProperty(name).SetValue(style, value, null); }
    private static Font Heading(float size)
    {
        return (Font)typography.GetMethod("CreateHeading", Flags).Invoke(null, new object[] { style, size, FontStyle.Bold });
    }

    [STAThread] private static void Main(string[] args)
    {
        try
        {
            Assembly assembly = Assembly.LoadFrom(Path.GetFullPath(args[0]));
            loader = assembly.GetType("CodexRateMonitorNative.BundledHeadingFont", true);
            typography = assembly.GetType("CodexRateMonitorNative.ThemeTypography", true);
            style = Activator.CreateInstance(assembly.GetType("CodexRateMonitorNative.StyleSettings", true), true);
            bool missing = args.Length > 1 && args[1] == "missing";
            Check((int)Read("LoadAttempts") == 0 && !(bool)Read("IsLoaded"), "Font was eagerly loaded");
            Set("HeadingFontFamily", "Nonexistent unrelated heading face");
            using (Font unrelated = Heading(15))
                Check(unrelated.GetHeight() > 0, "Installed-font fallback did not remain usable");
            Check((int)Read("LoadAttempts") == 0, "Unrelated font selection loaded the bundled face");
            Set("HeadingFontFamily", "LXGW WenKai Lite Medium");
            Set("HeadingFontWeight", 400);
            using (Font first = Heading(15))
            {
                Check(first.GetHeight() > 0 && first.FontFamily.GetEmHeight(first.Style) > 0,
                    "Returned Font retained a disposed/invalid family");
                if (!missing)
                {
                    Check((bool)Read("IsLoaded"), "Default heading silently fell back instead of loading its bundled font");
                    Check((bool)loader.GetMethod("Matches", Flags).Invoke(null, new object[] { first.Name }),
                        "Default heading is not the actual WenKai family: " + first.Name);
                    Check(first.Style == FontStyle.Regular, "A preview native Medium face acquired synthetic bold");
                }
                else Check(!(bool)Read("IsLoaded"), "Missing-resource fixture unexpectedly loaded private font data");
                using (var bitmap = new Bitmap(280, 60))
                using (Graphics graphics = Graphics.FromImage(bitmap))
                using (var ink = new SolidBrush(Color.DarkGreen))
                {
                    for (int index = 0; index < 48; index++)
                    {
                        using (Font next = Heading(11 + index % 8))
                        {
                            Check(next.FontFamily.GetEmHeight(next.Style) > 0, "Repeated paint invalidated the family");
                            graphics.Clear(Color.White);
                            graphics.DrawString("重置券 · 项目 OC · 7天 46%", next, ink, 0, 0);
                            Check(graphics.MeasureString("环境评估", next).Width > 10, "Heading glyphs have no usable extent");
                        }
                    }
                    Check(first.FontFamily.GetEmHeight(first.Style) > 0, "Disposing later Fonts invalidated an earlier Font");
                    int inkPixels = 0;
                    for (int y=0;y<bitmap.Height;y++)
                        for (int x=0;x<bitmap.Width;x++)
                            if (bitmap.GetPixel(x,y).R < 240) inkPixels++;
                    Check(inkPixels > 30, "Font produced no visible heading glyphs");
                }
            }
            GC.Collect(); GC.WaitForPendingFinalizers();
            using (Font afterCollection = Heading(14))
                Check(afterCollection.GetHeight() > 0 && afterCollection.FontFamily.GetEmHeight(afterCollection.Style) > 0,
                    "Font collection lifetime did not survive normal garbage collection");
            Check((int)Read("LoadAttempts") == 1, "Rendering retried disk/font loading on every frame");
            Console.WriteLine("PASS " + checks + " bundled-font assertions (" + (missing ? "missing-resource fallback" : "private font and lifetime") + ").");
        }
        catch (Exception error)
        {
            Console.Error.WriteLine("FAIL " + error);
            Environment.ExitCode = 1;
        }
    }
}
'@ | Set-Content -LiteralPath $testSource -Encoding UTF8

if ([string]::IsNullOrWhiteSpace($CompilerPath)) {
    if (-not $env:WINDIR) { throw 'Specify CompilerPath and RuntimePath for a portable Mono test run.' }
    $CompilerPath = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
if (-not $CompilerPath) { throw '.NET Framework compiler was not found.' }
$compilerArgs = @('/nologo', '/target:exe', "/out:$testExe", '/reference:System.Drawing.dll', $testSource)
if ($RuntimePath) { & $RuntimePath $CompilerPath '-sdk:4.8' @compilerArgs }
else { & $CompilerPath @compilerArgs }
if ($LASTEXITCODE -ne 0) { throw 'Bundled font regression compilation failed.' }

# A second process/assembly directory verifies fallback without reusing the
# first process's private collection or a cached successful resource path.
$missingRoot = Join-Path $testRoot 'without-font-resource'
if (Test-Path -LiteralPath $missingRoot) { Remove-Item -LiteralPath $missingRoot -Recurse -Force }
New-Item -ItemType Directory -Path $missingRoot | Out-Null
$missingExe = Join-Path $missingRoot 'CodexRateMonitor.exe'
Copy-Item -LiteralPath $monitorExe -Destination $missingExe
foreach ($scenario in @(@($monitorExe, 'packaged'), @($missingExe, 'missing'))) {
    if ($RuntimePath) { & $RuntimePath $testExe $scenario[0] $scenario[1] }
    else { & $testExe $scenario[0] $scenario[1] }
    if ($LASTEXITCODE -ne 0) { throw "Bundled font regression failed: $($scenario[1])" }
}

[CmdletBinding()]
param(
    [string]$MonitorPath = '',
    [string]$CompilerPath = '',
    [string]$RuntimePath = '',
    [string]$CaptureDirectory = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$monitorExe = if ([string]::IsNullOrWhiteSpace($MonitorPath)) {
    Join-Path $repoRoot 'artifacts\CodexRateMonitor\CodexRateMonitor.exe'
} else { [IO.Path]::GetFullPath($MonitorPath) }
if (-not (Test-Path -LiteralPath $monitorExe)) { throw 'Build the monitor first.' }
$testDirectory = Join-Path $repoRoot '.build\customization-test'
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
$testSource = Join-Path $testDirectory 'CustomizationRegression.cs'
$testExe = Join-Path $testDirectory 'CustomizationRegression.exe'
@'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Text;
using System.Web.Script.Serialization;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class CustomizationRegression
{
    private const BindingFlags PublicStatic = BindingFlags.Public | BindingFlags.Static;
    private const BindingFlags AllStatic = PublicStatic | BindingFlags.NonPublic;
    private static Assembly assembly;
    private static Type settingsType, cssType, countdownType, layoutType, cacheType, rendererType;
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer();
    private static readonly DateTimeOffset Now = new DateTimeOffset(2030, 1, 2, 12, 0, 0, TimeSpan.Zero);
    private static readonly Color Normal = Color.FromArgb(255, 10, 20, 30);
    private static int checks;
    private static object Get(object value, string name) { return value.GetType().GetProperty(name).GetValue(value, null); }
    private static void Set(object value, string name, object next) { value.GetType().GetProperty(name).SetValue(value, next, null); }
    private static object Call(object value, string name, params object[] args) { return value.GetType().GetMethod(name).Invoke(value, args); }
    private static object Static(Type type, string name, params object[] args) { return type.GetMethod(name, AllStatic).Invoke(null, args); }
    private static object Create(string name) { return Activator.CreateInstance(assembly.GetType("CodexRateMonitorNative." + name, true), true); }
    private static object Settings()
    {
        object settings = Activator.CreateInstance(settingsType, true);
        Set(Get(settings, "Tasks"), "Enabled", false); // Original card geometry fixture.
        Set(Get(settings, "Style"), "Backdrop", "none");
        return settings;
    }
    private static void Check(bool value, string message) { checks++; if (!value) throw new Exception(message); }
    private static void Equal(double actual, double expected, string message) { Check(Math.Abs(actual - expected) < 0.0001, message + ": " + actual + " vs " + expected); }
    private static bool SameColor(Color first, Color second) { return first.ToArgb() == second.ToArgb(); }
    private static string Export(object settings) { return (string)Static(cssType, "Export", settings); }
    private static object Import(string css, object basis) { return Static(cssType, "Import", css, basis); }

    private static string FirstDifference(object before, object after, string path)
    {
        if (before == null || after == null)
            return Object.Equals(before, after) ? null : path + ": " + Json.Serialize(before) + " -> " + Json.Serialize(after);
        if (before.GetType() != after.GetType())
            return path + " type: " + before.GetType().Name + " -> " + after.GetType().Name;
        var left = before as IDictionary<string, object>;
        if (left != null)
        {
            var right = (IDictionary<string, object>)after;
            var keys = new SortedSet<string>(left.Keys, StringComparer.Ordinal);
            keys.UnionWith(right.Keys);
            foreach (string key in keys)
            {
                string child = path + "." + key;
                if (!left.ContainsKey(key)) return child + ": unexpected field";
                if (!right.ContainsKey(key)) return child + ": missing field";
                string difference = FirstDifference(left[key], right[key], child);
                if (difference != null) return difference;
            }
            return null;
        }
        var leftArray = before as object[];
        if (leftArray != null)
        {
            var rightArray = (object[])after;
            if (leftArray.Length != rightArray.Length) return path + ": array length changed";
            for (int index = 0; index < leftArray.Length; index++)
            {
                string difference = FirstDifference(leftArray[index], rightArray[index], path + "[" + index + "]");
                if (difference != null) return difference;
            }
            return null;
        }
        return Object.Equals(before, after) ? null : path + ": " + Json.Serialize(before) + " -> " + Json.Serialize(after);
    }

    private static void Unchanged(string before, object settings, string message)
    {
        string after = Json.Serialize(settings);
        string difference = FirstDifference(Json.DeserializeObject(before), Json.DeserializeObject(after), "settings");
        Check(difference == null, message + (difference == null ? "" : ": " + difference));
        // Framework reflection may enumerate JSON object properties in a
        // different order after new getters have been accessed. Field names,
        // scalar types/values and array order must still match exactly.
        if (before != after)
            Console.WriteLine("ORDER-ONLY: serialized property order/text differs; every field, type and value is unchanged. " + message);
    }

    private static void InvalidCss(string css, object basis)
    {
        string before = Json.Serialize(basis);
        bool failed = false;
        try { Import(css, basis); }
        catch (TargetInvocationException error) { failed = error.InnerException is FormatException; }
        Check(failed, "Invalid CSS was accepted: " + css.Substring(0, Math.Min(css.Length, 90)));
        Unchanged(before, basis, "Invalid CSS partially changed the current settings");
    }

    private static void TaskTypography()
    {
        object legacy = Static(settingsType, "Parse", "{\"Style\":{\"FontSize\":18}}");
        object style = Get(legacy, "Style");
        Check(style.GetType().GetProperty("TaskFontSize") != null, "Task drawer font size is not configurable");
        Equal((double)Get(style, "TaskFontSize"), 15, "Older settings did not receive the readable task size");
        Equal((double)Get(style, "FontSize"), 18, "Task font migration changed the main font size");
        object larger = Import(":root { --task-font-size: 20px; }", legacy);
        Equal((double)Get(Get(larger, "Style"), "TaskFontSize"), 20, "CSS did not set the task size");
        Check(Export(larger).Contains("--task-font-size: 20px;"), "CSS export omitted the task size");
        object restored = Static(settingsType, "Parse", Json.Serialize(larger));
        Equal((double)Get(Get(restored, "Style"), "TaskFontSize"), 20, "JSON reload lost the task size");
        object clone = Call(larger, "Clone");
        Equal((double)Get(Get(clone, "Style"), "TaskFontSize"), 20, "Live preview clone lost the task size");
        Set(Get(clone, "Style"), "TaskFontSize", 22d);
        Equal((double)Get(Get(larger, "Style"), "TaskFontSize"), 20, "Preview changed saved settings in place");
        InvalidCss(":root { --task-font-size: 9px; }", legacy);
        InvalidCss(":root { --task-font-size: 23px; }", legacy);
        InvalidCss(":root { --task-font-size: NaNpx; }", legacy);
        Set(style, "TaskFontSize", Double.NaN); Call(style, "Normalize");
        Equal((double)Get(style, "TaskFontSize"), 15, "Nonfinite task size was not normalized");
    }

    private static void SettingsAndCss()
    {
        object basis = Settings();
        Set(basis, "Language", "zh-CN"); Set(basis, "DesktopX", 173); Set(basis, "RefreshSeconds", 95);
        Set(basis, "ShowResetCredits", false);
        object style = Get(basis, "Style"), layout = Get(basis, "Layout");
        object countdown = Get(basis, "Countdown"), mascot = Get(basis, "Mascot");
        Set(style, "Background", "#D6BD91B0"); Set(style, "FontFamily", "Example \"Quoted\" \\ Font");
        Set(style, "Scale", 1.25d); Set(style, "Opacity", 0.82d);
        Set(layout, "CreditsRowHeight", 60d); Set(layout, "StackedCardWidth", 288d);
        Set(countdown, "WeeklyWarningHours", 8d); Set(countdown, "CreditsWarningHours", 24d);
        Set(countdown, "Enabled", false); Set(mascot, "Enabled", false);
        Set(mascot, "ImagePath", "assets/example.png"); Set(mascot, "Alignment", "right");
        string original = Json.Serialize(basis);
        CultureInfo savedCulture = CultureInfo.CurrentCulture;
        try
        {
            CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("de-DE");
            Unchanged(original, basis, "Changing the test culture changed serialized settings values");
            string cultureBasis = Json.Serialize(basis);
            string css = Export(basis);
            Unchanged(cultureBasis, basis, "CSS export modified its basis");
            object imported = Import(css, basis);
            Unchanged(cultureBasis, basis, "Successful CSS import modified its basis");
            Check(Export(imported) == css, "CSS export/import is not a round trip under a comma-decimal culture");
            Check(!Object.ReferenceEquals(imported, basis) &&
                !Object.ReferenceEquals(Get(imported, "Layout"), layout), "CSS import must return an independent settings object");
            Check((string)Get(imported, "Language") == "zh-CN" && (int)Get(imported, "DesktopX") == 173 &&
                (int)Get(imported, "RefreshSeconds") == 95 && !(bool)Get(imported, "ShowResetCredits"),
                "CSS import changed unrelated preferences");
            Check((string)Get(Get(imported, "Mascot"), "ImagePath") == "assets/example.png" &&
                !(bool)Get(Get(imported, "Mascot"), "Enabled") && !(bool)Get(Get(imported, "Countdown"), "Enabled"),
                "CSS import changed image paths or notification switches");
            object restored = Static(settingsType, "Parse", Json.Serialize(imported));
            Check(Export(restored) == css, "New preferences did not survive a JSON round trip");
        }
        finally { CultureInfo.CurrentCulture = savedCulture; }

        object alpha = Import(":root { --background: #11223380; --weekly-countdown-color: #11223380; }", Settings());
        Color expectedAlpha = Color.FromArgb(0x80, 0x11, 0x22, 0x33);
        Check(SameColor((Color)Static(assembly.GetType("CodexRateMonitorNative.ColorTools", true),
            "Parse", Get(Get(alpha, "Style"), "Background")), expectedAlpha), "CSS background alpha is not RRGGBBAA");
        Check(SameColor(Weekly(Window(Now), Get(alpha, "Countdown")), expectedAlpha), "CSS countdown alpha is not RRGGBBAA");
        Check(Export(Import(Export(alpha), alpha)) == Export(alpha), "Eight-digit CSS colors did not round trip");

        foreach (string css in new[] {
            "body { --background: #123456; }",
            ":root { --not-a-setting: 10px; }",
            ":root { --background: #123456; --not-a-setting: 1; }",
            ":root { --background: #123456; --background: #654321; }",
            ":root { --background: red; }",
            ":root { --background: url(example.png); }",
            ":root { --background: #123456 !important; }",
            ":root { --font-size: NaNpx; }",
            ":root { --font-size: 1e999px; }",
            ":root { --font-size: 14; }",
            ":root { --font-size: -5px; }",
            ":root { --opacity: 0,5; }",
            ":root { --background: var(--text); }",
            ":root { --background: #123456; } body {}",
            ":root { --background: #123456; } :root {}",
            ":root { --background: #123456; ",
            ":root { --font-family: \"unterminated; }"
        }) InvalidCss(css, basis);
        InvalidCss(":root { --font-family: \"" + new string('x', 65536) + "\"; }", basis);

        object clone = Call(basis, "Clone");
        Set(Get(clone, "Layout"), "CreditsRowHeight", 36d);
        Set(Get(clone, "Countdown"), "WeeklyWarningHours", 2d);
        Set(Get(clone, "Mascot"), "ImagePath", "another.png");
        Unchanged(original, basis, "Cloning shares mutable customization settings");

        Set(layout, "StackedCardWidth", Double.NaN); Set(layout, "UsageRowHeight", Double.PositiveInfinity);
        Set(layout, "CreditsRowHeight", -10d); Set(layout, "RowGap", 1000d); Call(layout, "Normalize");
        Equal((double)Get(layout, "StackedCardWidth"), 246, "NaN width fallback");
        Equal((double)Get(layout, "UsageRowHeight"), 33, "Infinite height fallback");
        Equal((double)Get(layout, "CreditsRowHeight"), 22, "Credit height lower bound");
        Equal((double)Get(layout, "RowGap"), 32, "Row gap upper bound");
        Set(countdown, "WeeklyWarningHours", -1d); Set(countdown, "CreditsWarningHours", Double.NaN);
        Call(countdown, "Normalize");
        Equal((double)Get(countdown, "WeeklyWarningHours"), 0, "Weekly threshold lower bound");
        Equal((double)Get(countdown, "CreditsWarningHours"), 24, "NaN credit threshold fallback");
        Set(mascot, "Height", Double.NegativeInfinity); Set(mascot, "MaxWidth", 9999d);
        Set(mascot, "Gap", -1d); Set(mascot, "Alignment", "invalid"); Call(mascot, "Normalize");
        Equal((double)Get(mascot, "Height"), 100, "Infinite image height fallback");
        Equal((double)Get(mascot, "MaxWidth"), 640, "Image width upper bound");
        Equal((double)Get(mascot, "Gap"), 0, "Image gap lower bound");
        Check((string)Get(mascot, "Alignment") == "center", "Invalid image alignment fallback");
    }

    private static void HeadingAndOrnament()
    {
        object fresh = Settings();
        object style = Get(fresh, "Style");
        Check((string)Get(style, "HeadingFontFamily") == "LXGW WenKai Lite Medium" &&
            (string)Get(style, "Ornament") == "botanical", "Fresh default lost its heading or botanical style");
        object bare = Create("StyleSettings");
        Check((string)Get(bare, "HeadingFontFamily") == "" && (string)Get(bare, "Ornament") == "none",
            "A bare style must preserve legacy undecorated font inheritance");
        object legacy = Static(settingsType, "Parse", "{\"Style\":{\"FontFamily\":\"Legacy face\",\"Background\":\"#22334480\"}}");
        object legacyStyle = Get(legacy, "Style");
        Check((string)Get(legacyStyle, "HeadingFontFamily") == "" && (string)Get(legacyStyle, "Ornament") == "none" &&
            (string)Get(legacyStyle, "FontFamily") == "Legacy face", "Old custom JSON acquired a font or ornament override");
        string before = Json.Serialize(legacy);
        object decorated = Import(":root { --heading-font-family: \"Georgia\"; --ornament: BoTaNiCaL; }", legacy);
        Check((string)Get(Get(decorated, "Style"), "HeadingFontFamily") == "Georgia" &&
            (string)Get(Get(decorated, "Style"), "Ornament") == "botanical", "Explicit heading/ornament import failed");
        Unchanged(before, legacy, "Heading import changed its basis");
        Check(Export(Call(decorated, "Clone")) == Export(decorated), "Clone lost the heading or ornament");
        Check(Export(Import(Export(decorated), fresh)) == Export(decorated), "Heading/ornament CSS round trip failed");
        Check(Export(Static(settingsType, "Parse", Json.Serialize(decorated))) == Export(decorated),
            "Heading/ornament JSON round trip failed");
        object reset = Import(":root { --heading-font-family: INHERIT; --ornament: none; }", decorated);
        Check((string)Get(Get(reset, "Style"), "HeadingFontFamily") == "" &&
            (string)Get(Get(reset, "Style"), "Ornament") == "none" &&
            Export(reset).Contains("--heading-font-family: inherit;"), "Explicit font/ornament reset failed");
        foreach (string invalid in new[] { ":root { --ornament: vine; }", ":root { --ornament: url(test); }",
            ":root { --heading-font-family: \"\"; }", ":root { --heading-font-family: serif, sans-serif; }" })
            InvalidCss(invalid, decorated);
        Set(style, "HeadingFontFamily", new string('x', 129)); Set(style, "Ornament", "invalid"); Call(style, "Normalize");
        Check((string)Get(style, "HeadingFontFamily") == "" && (string)Get(style, "Ornament") == "none",
            "Malformed persisted decoration did not fall back safely");
    }

    private static void HeadingWeight()
    {
        object basis = Settings();
        Check((int)Get(Get(basis, "Style"), "HeadingFontWeight") == 400 &&
            (int)Get(Create("StyleSettings"), "HeadingFontWeight") == 700, "Default/native heading weight or legacy bold fallback changed");
        object legacy = Static(settingsType, "Parse", "{\"Style\":{\"FontFamily\":\"Legacy body\",\"HeadingFontFamily\":\"Legacy heading\"}}");
        Check((int)Get(Get(legacy, "Style"), "HeadingFontWeight") == 700,
            "Old JSON with an explicit heading face lost its existing bold weight");
        string before = Json.Serialize(basis);
        string[] inputs = { "normal", "400", "bold", "700", "NoRmAl", "BOLD" };
        int[] weights = { 400, 400, 700, 700, 400, 700 };
        for (int index = 0; index < inputs.Length; index++)
        {
            object imported = Import(":root { --heading-font-weight: " + inputs[index] + "; }", basis);
            Check((int)Get(Get(imported, "Style"), "HeadingFontWeight") == weights[index],
                "Heading weight import failed: " + inputs[index]);
            Check(Export(imported).Contains("--heading-font-weight: " + weights[index] + ";"),
                "Heading weight export is not canonical: " + inputs[index]);
        }
        Unchanged(before, basis, "Heading weight import changed its basis");
        object normal = Import(":root { --heading-font-family: \"Georgia\"; --heading-font-weight: normal; }", legacy);
        Check(Export(Call(normal, "Clone")) == Export(normal), "Clone lost the native heading weight");
        Check(Export(Import(Export(normal), basis)) == Export(normal), "Heading weight CSS round trip failed");
        Check(Export(Static(settingsType, "Parse", Json.Serialize(normal))) == Export(normal),
            "Heading weight JSON round trip failed");
        object inherited = Import(":root { --heading-font-family: inherit; --heading-font-weight: 400; }", legacy);
        Check((string)Get(Get(inherited, "Style"), "HeadingFontFamily") == "" &&
            (string)Get(Get(inherited, "Style"), "FontFamily") == "Legacy body",
            "Heading weight materialized an inherited face or changed the body font");
        foreach (string invalid in new[] { "500", "400px", "400.0", "inherit", "italic", "var(--font-weight)" })
            InvalidCss(":root { --background: #123456; --heading-font-weight: " + invalid + "; }", normal);
        object style = Get(normal, "Style");
        foreach (int weight in new[] { 400, 700, 0, -400, 500, 900 })
        {
            Set(style, "HeadingFontWeight", weight); Call(style, "Normalize");
            Check((int)Get(style, "HeadingFontWeight") == (weight == 400 ? 400 : 700),
                "Persisted heading weight did not normalize safely: " + weight);
        }
    }

    private static void ComponentColors()
    {
        string[] properties = { "BackgroundEnd", "CardBackgroundEnd", "TaskCardBackground", "TaskRowBackground",
            "StatisticsBackground", "TaskTokenText", "Divider", "SurfaceHighlight" };
        string[] names = { "background-end", "card-background-end", "task-card-background", "task-row-background",
            "statistics-background", "task-token-text", "divider", "surface-highlight" };
        object legacy = Static(settingsType, "Parse", "{\"Style\":{\"Background\":\"#11223380\",\"CardBackground\":\"#44556640\"}}");
        object legacyStyle = Get(legacy, "Style");
        Type styleType = legacyStyle.GetType();
        foreach (string property in properties)
            Check((string)Get(legacyStyle, property) == "inherit", "Old JSON froze a new component color: " + property);
        object inherited = Import(":root { --card-background: #CCDD9980; --task-card-background: INHERIT; }", legacy);
        object inheritedStyle = Get(inherited, "Style");
        Color resolved = (Color)Static(styleType, "ResolveColor", Get(inheritedStyle, "TaskCardBackground"), Get(inheritedStyle, "CardBackground"));
        Check(SameColor(resolved, Color.FromArgb(128, 204, 221, 153)), "Task card inheritance lost the parent RGBA");
        Set(inheritedStyle, "CardBackground", "#33445560"); Call(inheritedStyle, "Normalize");
        resolved = (Color)Static(styleType, "ResolveColor", Get(inheritedStyle, "TaskCardBackground"), Get(inheritedStyle, "CardBackground"));
        Check(SameColor(resolved, Color.FromArgb(96, 51, 68, 85)), "Inherited task color stopped following later parent edits");
        Check((string)Get(inheritedStyle, "TaskCardBackground") == "inherit", "Normalize materialized an inherited color");
        Check((string)Get(legacyStyle, "CardBackground") == "#44556640", "Component import changed legacy basis");

        var css = new StringBuilder(":root {");
        foreach (string name in names) css.Append(" --").Append(name).Append(": #12345678;");
        css.Append(" }");
        object explicitColors = Import(css.ToString(), inherited);
        object explicitStyle = Get(explicitColors, "Style");
        Set(explicitStyle, "CardBackground", "#FFFFFF00");
        foreach (string property in properties)
        {
            Color color = (Color)Static(styleType, "ResolveColor", Get(explicitStyle, property), "#FFFFFF00");
            Check(SameColor(color, Color.FromArgb(120, 18, 52, 86)), "Component RGBA changed or multiplied its alpha: " + property);
        }
        object clone = Call(explicitColors, "Clone");
        Check(Export(clone) == Export(explicitColors), "Component clone lost a color override");
        Check(Export(Import(Export(explicitColors), Settings())) == Export(explicitColors), "Component colors failed CSS round trip");
        object restored = Static(settingsType, "Parse", Json.Serialize(explicitColors));
        Check(Export(restored) == Export(explicitColors), "Component colors failed JSON round trip");
        object reset = Import(":root { --task-card-background: inherit; --background-end: inherit; }", explicitColors);
        Check((string)Get(Get(reset, "Style"), "TaskCardBackground") == "inherit" &&
            (string)Get(Get(reset, "Style"), "BackgroundEnd") == "inherit", "Explicit inheritance reset was lost");
        foreach (string property in properties) Set(Get(clone, "Style"), property, "invalid");
        Call(Get(clone, "Style"), "Normalize");
        foreach (string property in properties)
            Check((string)Get(Get(clone, "Style"), property) == "inherit", "Invalid persisted component color did not safely inherit");
        foreach (string invalid in new[] { ":root { --background: inherit; }", ":root { --task-card-background: #12345; }",
            ":root { --background-end: linear-gradient(red, blue); }", ":root { --surface-highlight: url(test); }",
            ":root { --divider: inherit; --divider: #112233; }", ":root { --task-token-text: var(--text); }" })
            InvalidCss(invalid, explicitColors);
    }

    private static void StaticSurfaceRendering()
    {
        object settings = Import(":root { --backdrop: none; --background: #FF000080; --background-end: #0000FF80; " +
            "--card-background: #00000000; --card-background-end: inherit; --border: #00000000; --surface-highlight: #FFFFFF00; }", Settings());
        Set(settings, "DisplayLines", "2"); Set(settings, "ShowResetCredits", false);
        object style = Get(settings, "Style");
        Set(style, "Scale", 1d / 0.85d); Set(style, "CornerRadius", 0d);
        Set(style, "FontFamily", FontFamily.GenericSansSerif.Name);
        RectangleF card = (RectangleF)Get(Layout(settings, 2, false, Size.Empty), "StatusBounds");
        int x = (int)(card.Left + card.Width / 2);
        int top = (int)card.Top + 8, bottom = (int)card.Bottom - 8;
        using (Bitmap bitmap = (Bitmap)Static(rendererType, "CreateBitmap", settings, null, null, "", 96))
        {
            Color first = bitmap.GetPixel(x, top), last = bitmap.GetPixel(x, bottom);
            Check(Math.Abs(first.A - 128) <= 1 && Math.Abs(last.A - 128) <= 1,
                "Background gradient changed its requested alpha");
            Check(first.R > last.R + 100 && last.B > first.B + 100, "Background gradient did not reach separate color layers");
        }
        settings = Import(":root { --background: #00000000; --background-end: inherit; " +
            "--card-background: #00FF0080; --card-background-end: #0000FF40; }", settings);
        using (Bitmap bitmap = (Bitmap)Static(rendererType, "CreateBitmap", settings, null, null, "", 96))
        {
            Color first = bitmap.GetPixel(x, top), last = bitmap.GetPixel(x, bottom);
            Check(first.A > last.A + 35, "Card gradient alpha was flattened or replaced by a fixed opacity");
            Check(first.G > last.G + 100 && last.B > first.B + 100, "Card gradient lost independent end color");
        }
        using (Bitmap bitmap = (Bitmap)Static(rendererType, "CreateBitmapWithBackdrop", settings, null, null, "", 96, true))
        {
            Check(bitmap.GetPixel(x, top).A >= 250 && bitmap.GetPixel(x, bottom).A >= 250,
                "Gradient endpoints bypassed native-material readability fallback");
        }
    }

    private static object Window(DateTimeOffset deadline)
    {
        object window = Create("WindowUsage");
        Set(window, "UsedPercent", 40d); Set(window, "WindowDurationMins", 10080L);
        Set(window, "ResetsAt", deadline.ToUnixTimeSeconds()); return window;
    }
    private static Color Weekly(object window, object options) { return (Color)Static(countdownType, "ForWeekly", window, options, Normal, Now); }
    private static Color Credit(object deadline, object options) { return (Color)Static(countdownType, "ForCredits", deadline, options, Normal, Now); }
    private static void Countdown()
    {
        object options = Get(Settings(), "Countdown");
        Check(SameColor(Weekly(Window(Now.AddHours(8).AddSeconds(1)), options), Normal), "Weekly warning started before eight-hour boundary");
        Check(SameColor(Weekly(Window(Now.AddHours(8)), options), Color.FromArgb(0x76, 0x38, 0x0E)), "Weekly warning missed exact eight-hour boundary or the readable default color");
        Check(!SameColor(Weekly(Window(Now.AddSeconds(-1)), options), Normal), "Past weekly deadline lost warning");
        Check(SameColor(Weekly(null, options), Normal), "Unknown weekly window is highlighted");
        object invalid = Window(Now); Set(invalid, "ResetsAt", null);
        Check(SameColor(Weekly(invalid, options), Normal), "Missing weekly timestamp is highlighted");
        Set(invalid, "ResetsAt", Int64.MaxValue);
        Check(SameColor(Weekly(invalid, options), Normal), "Out-of-range weekly timestamp is highlighted");
        Check(SameColor(Credit(Now.AddHours(24).AddSeconds(1).UtcDateTime, options), Normal), "Credit warning started before 24-hour boundary");
        Check(SameColor(Credit(Now.AddHours(24).UtcDateTime, options), Color.FromArgb(0x64, 0x20, 0x1E)), "Credit warning missed exact 24-hour boundary or the readable default color");
        Check(!SameColor(Credit(Now.AddSeconds(-1).UtcDateTime, options), Normal), "Expired credit lost warning");
        Check(SameColor(Credit(null, options), Normal) && SameColor(Credit(DateTime.MinValue, options), Normal), "Unknown credit expiry is highlighted");
        DateTime local = Now.AddHours(23).LocalDateTime;
        Check(SameColor(Credit(local, options), Credit(Now.AddHours(23).UtcDateTime, options)), "Local credit timestamp converted incorrectly");
        Check(SameColor(Credit(DateTime.SpecifyKind(local, DateTimeKind.Unspecified), options), Credit(local, options)), "Unspecified local credit timestamp converted incorrectly");
        Set(options, "Enabled", false);
        Check(SameColor(Weekly(Window(Now), options), Normal) && SameColor(Credit(Now.UtcDateTime, options), Normal), "Disabled warnings still change colors");
        Check((string)Static(countdownType, "FormatRemaining", Now.AddHours(8), Now, "en") == "8h 0m", "English hour countdown");
        Check((string)Static(countdownType, "FormatRemaining", Now.AddDays(2).AddHours(3), Now, "en") == "2d 3h", "English day countdown");
        string rounded = (string)Static(countdownType, "FormatRemaining", Now.AddSeconds(1), Now, "en");
        Check(rounded == "0h 1m", "Sub-minute countdown must round upward");
        foreach (string language in new[] { "en", "zh-CN", "zh-TW" })
        {
            string expired = (string)Static(countdownType, "FormatRemaining", Now.AddSeconds(-1), Now, language);
            Check(!String.IsNullOrWhiteSpace(expired) && !expired.Contains("-"), "Expired countdown must describe refresh without negative time");
        }
    }

    private static object Layout(object settings, int windows, bool credits, Size image)
    { return Static(layoutType, "Create", settings, windows, credits, image); }
    private static void Layouts()
    {
        foreach (int windows in new[] { 1, 2 })
        foreach (bool credits in new[] { false, true })
        foreach (string lines in new[] { "1", "2" })
        foreach (double height in new[] { 22d, 33d, 36d, 60d })
        {
            object settings = Settings(); Set(settings, "DisplayLines", lines);
            Set(Get(settings, "Style"), "Ornament", "none"); // Preserve original undecorated geometry.
            Set(Get(settings, "Layout"), "CreditsRowHeight", height);
            object layout = Layout(settings, windows, credits, Size.Empty);
            int expectedWidth = lines == "2" ? 252 : (windows + (credits ? 1 : 0)) * 232 + 6;
            int expectedHeight = lines == "2" ? 6 + windows * 33 + (windows - 1) * 6 + (credits ? 6 + (int)height : 0)
                : 10 + (credits ? Math.Max(30, (int)height) : 30);
            Check((Size)Get(layout, "TotalSize") == new Size(expectedWidth, expectedHeight), "Incorrect one/two-window or credit-height geometry");
            RectangleF[] rows = (RectangleF[])Get(layout, "UsageBounds");
            Check(rows.Length == windows, "Incorrect usage card count");
            RectangleF panel = (RectangleF)Get(layout, "PanelBounds");
            foreach (RectangleF row in rows) Check(panel.Contains(row), "Usage card escapes panel bounds");
            RectangleF credit = (RectangleF)Get(layout, "CreditsBounds");
            Check(credits ? panel.Contains(credit) : credit.IsEmpty, "Credit card bounds are missing or escape panel");
            if (credits && lines == "2") Equal(credit.Height, height, "Credit row height differs from setting");
        }

        object withImage = Settings(); Set(withImage, "DisplayLines", "2");
        Set(Get(withImage, "Style"), "Ornament", "none");
        object mascot = Get(withImage, "Mascot"); Set(mascot, "Enabled", true);
        Set(mascot, "Height", 80d); Set(mascot, "MaxWidth", 160d); Set(mascot, "Gap", 7d);
        foreach (string alignment in new[] { "left", "center", "right" })
        {
            Set(mascot, "Alignment", alignment);
            object layout = Layout(withImage, 2, true, new Size(80, 40));
            RectangleF image = (RectangleF)Get(layout, "MascotBounds");
            Check((Size)Get(layout, "TotalSize") == new Size(252, 193), "Image header height not included exactly once");
            Check(image.Size == new SizeF(160, 80), "Image aspect ratio was not preserved");
            Equal(image.Left, alignment == "left" ? 0 : alignment == "right" ? 92 : 46, "Image alignment");
            Equal(((RectangleF)Get(layout, "PanelBounds")).Top, 87, "Image gap moves cards incorrectly");
        }
        object missing = Layout(withImage, 2, true, Size.Empty);
        Check((Size)Get(missing, "TotalSize") == new Size(252, 106) && !(bool)Get(missing, "HasMascot"), "Missing image leaves empty header space");
        Set(mascot, "Height", 100d); Set(mascot, "MaxWidth", 500d);
        object wide = Layout(withImage, 2, true, new Size(400, 100));
        Check((Size)Get(wide, "TotalSize") == new Size(400, 213), "Wide image must expand composition width");
        Equal(((RectangleF)Get(wide, "PanelBounds")).Left, 74, "Panel is not centered under wide image");
    }

    private static void BotanicalLayouts()
    {
        foreach (string lines in new[] { "1", "2" })
        foreach (string mode in new[] { "desktop", "attach" })
        foreach (bool withImage in new[] { false, true })
        {
            object settings = Settings(); Set(settings, "DisplayLines", lines); Set(settings, "OverlayMode", mode);
            Set(Get(settings, "Tasks"), "Enabled", true);
            Set(Get(settings, "Style"), "Ornament", "none");
            object mascot = Get(settings, "Mascot"); Set(mascot, "Enabled", withImage);
            Set(mascot, "Height", 80d); Set(mascot, "MaxWidth", 400d); Set(mascot, "Gap", 7d);
            Size source = withImage ? new Size(400, 100) : Size.Empty;
            object plain = Layout(settings, 2, true, source);
            Set(Get(settings, "Style"), "Ornament", "botanical");
            object decorated = Layout(settings, 2, true, source);
            Size beforeSize = (Size)Get(plain, "TotalSize"), afterSize = (Size)Get(decorated, "TotalSize");
            Check(afterSize == new Size(beforeSize.Width, beforeSize.Height + 24),
                "Botanical band must add exactly 24 logical pixels once, without changing width");
            RectangleF beforePanel = (RectangleF)Get(plain, "PanelBounds"), panel = (RectangleF)Get(decorated, "PanelBounds");
            Check(panel.Location == beforePanel.Location && panel.Width == beforePanel.Width && panel.Height == beforePanel.Height + 24,
                "Ornament moved the panel or changed its horizontal geometry");
            Check((RectangleF)Get(plain, "MascotBounds") == (RectangleF)Get(decorated, "MascotBounds"),
                "Ornament changed the mascot size, alignment or image header");
            RectangleF[] beforeRows = (RectangleF[])Get(plain, "UsageBounds");
            RectangleF[] rows = (RectangleF[])Get(decorated, "UsageBounds");
            for (int index = 0; index < rows.Length; index++)
            {
                RectangleF expected = beforeRows[index]; expected.Offset(0, 24);
                Check(rows[index] == expected && panel.Contains(rows[index]) && rows[index].Top >= panel.Top + 24,
                    "Usage content overlaps the ornament band or changed size");
            }
            foreach (string property in new[] { "StatusBounds", "CreditsBounds", "TaskToggleBounds" })
            {
                RectangleF before = (RectangleF)Get(plain, property), after = (RectangleF)Get(decorated, property);
                RectangleF expected = before; if (!expected.IsEmpty) expected.Offset(0, 24);
                Check(after == expected, "Ornament shifted content and hit regions inconsistently: " + property);
                Check(after.IsEmpty || (panel.Contains(after) && after.Top >= panel.Top + 24),
                    "Content or task control overlaps ornament/outside panel: " + property);
            }
            Set(Get(settings, "Style"), "Ornament", "none");
            object restored = Layout(settings, 2, true, source);
            Check((Size)Get(restored, "TotalSize") == beforeSize &&
                (RectangleF)Get(restored, "TaskToggleBounds") == (RectangleF)Get(plain, "TaskToggleBounds"),
                "Disabling ornament left blank space or stale task hit geometry");
        }
    }

    private static void BundledThemes(string repo)
    {
        object defaults = Static(settingsType, "Parse", File.ReadAllText(Path.Combine(repo, "config/settings.default.json"), Encoding.UTF8));
        Equal((double)Get(Get(defaults, "Layout"), "CreditsRowHeight"), 36, "Bundled credit height must use the readable default");
        Equal((double)Get(Get(defaults, "Countdown"), "WeeklyWarningHours"), 8, "Bundled weekly warning threshold");
        Equal((double)Get(Get(defaults, "Countdown"), "CreditsWarningHours"), 24, "Bundled credit warning threshold");
        Check(!(bool)Get(Get(defaults, "Mascot"), "Enabled"), "Bundled configuration must not require an external image");
        object defaultTheme = Import(File.ReadAllText(Path.Combine(repo, "style-examples/default.css"), Encoding.UTF8), defaults);
        Check(Export(defaultTheme) == Export(defaults), "Bundled settings and default.css disagree");
        object fresh = Settings();
        foreach (string property in new[] { "Background", "BackgroundEnd", "CardBackground", "CardBackgroundEnd",
            "TaskCardBackground", "TaskRowBackground", "StatisticsBackground", "TaskTokenText", "Border", "Text",
            "MutedText", "Track", "Primary", "Secondary", "Warning", "Danger", "Divider", "SurfaceHighlight",
            "BackdropTint", "HeadingFontFamily", "HeadingFontWeight", "Ornament" })
            Check(Object.Equals(Get(Get(fresh, "Style"), property), Get(Get(defaults, "Style"), property)),
                "Fresh settings and bundled default style disagree: " + property);
        foreach (string property in new[] { "WeeklyColor", "CreditsColor" })
            Check(Object.Equals(Get(Get(fresh, "Countdown"), property), Get(Get(defaults, "Countdown"), property)),
                "Fresh settings and bundled alert color disagree: " + property);
        foreach (string path in Directory.GetFiles(Path.Combine(repo, "style-examples"), "*.css"))
        {
            object imported = Import(File.ReadAllText(path, Encoding.UTF8), defaults);
            Check(Export(Import(Export(imported), defaults)) == Export(imported), "Bundled CSS failed to round trip: " + Path.GetFileName(path));
            if (Path.GetFileName(path) != "default.css")
                Check((int)Get(Get(imported, "Style"), "HeadingFontWeight") == 700,
                    "Legacy example inherited the native-weight A heading: " + Path.GetFileName(path));
        }
    }

    private static void ImagesAndDpi(string root, string captures)
    {
        string imagePath = Path.Combine(root, "transparent-fixture.png");
        string badPath = Path.Combine(root, "invalid-fixture.png");
        using (var fixture = new Bitmap(80, 40, PixelFormat.Format32bppArgb))
        using (Graphics graphics = Graphics.FromImage(fixture))
        {
            graphics.Clear(Color.Transparent);
            using (var brush = new SolidBrush(Color.FromArgb(128, 180, 80, 20))) graphics.FillRectangle(brush, 20, 0, 20, 40);
            using (var brush = new SolidBrush(Color.Black)) graphics.FillRectangle(brush, 40, 0, 40, 40);
            fixture.Save(imagePath, ImageFormat.Png);
        }
        File.WriteAllText(badPath, "This is a synthetic invalid image.", Encoding.UTF8);
        object settings = Settings(); Set(settings, "DisplayLines", "2"); Set(settings, "Language", "zh-CN");
        string testFont = FontFamily.GenericSansSerif.Name;
        using (var installed = new System.Drawing.Text.InstalledFontCollection())
        {
            bool found = false;
            foreach (string preferred in new[] { "Microsoft YaHei UI", "Noto Sans CJK SC", "Noto Sans CJK JP" })
            {
                foreach (FontFamily family in installed.Families)
                    if (family.Name == preferred) { testFont = family.Name; found = true; break; }
                if (found) break;
            }
        }
        Set(Get(settings, "Style"), "FontFamily", testFont);
        Set(Get(settings, "Style"), "Opacity", 1d);
        foreach (var color in new[] {
            new[] { "Background", "#F1C98E" }, new[] { "CardBackground", "#FFF0D6" },
            new[] { "Border", "#B57C47" }, new[] { "Text", "#533A2B" },
            new[] { "MutedText", "#79573C" }, new[] { "Track", "#E4C59D" },
            new[] { "Primary", "#B85C2B" }, new[] { "Secondary", "#6F783D" },
            new[] { "Warning", "#B67A12" }, new[] { "Danger", "#B63E32" }
        }) Set(Get(settings, "Style"), color[0], color[1]);
        object mascot = Get(settings, "Mascot"); Set(mascot, "Enabled", true); Set(mascot, "ImagePath", imagePath);
        Set(mascot, "Height", 80d); Set(mascot, "MaxWidth", 160d); Set(mascot, "Gap", 7d);
        Static(cacheType, "Clear");
        Check((Size)Static(cacheType, "GetSize", mascot) == new Size(80, 40), "Valid PNG was not decoded");
        using (FileStream exclusive = File.Open(imagePath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            Check(exclusive.Length > 0, "Image cache keeps the source file locked");
        using (var canvas = new Bitmap(80, 40, PixelFormat.Format32bppArgb))
        using (Graphics graphics = Graphics.FromImage(canvas))
        {
            graphics.Clear(Color.Transparent);
            Check((bool)Static(cacheType, "Draw", graphics, new RectangleF(0, 0, 80, 40), mascot), "Cached image was not drawn");
            Check(canvas.GetPixel(5, 20).A == 0, "Transparent PNG background became opaque");
            Check(canvas.GetPixel(30, 20).A >= 126 && canvas.GetPixel(30, 20).A <= 130, "Partial image transparency was lost");
            Check(canvas.GetPixel(60, 20).A == 255 && canvas.GetPixel(60, 20).R == 0, "Opaque black pixels were incorrectly removed");
        }
        foreach (string path in new[] { Path.Combine(root, "missing.png"), badPath, "https://example.invalid/image.png" })
        {
            Set(mascot, "ImagePath", path); Static(cacheType, "Clear");
            Check((Size)Static(cacheType, "GetSize", mascot) == Size.Empty, "Invalid/missing/remote image was not rejected");
            Check((Size)Static(rendererType, "GetLogicalSize", settings, true) == new Size(252, 130), "Unavailable image must retain only the panel and 24-pixel ornament band");
        }
        Set(mascot, "ImagePath", imagePath); Static(cacheType, "Clear");
        object snapshot = Create("RateSnapshot");
        DateTimeOffset renderNow = DateTimeOffset.UtcNow;
        object primary = Window(renderNow.AddHours(3)); Set(primary, "WindowDurationMins", 300L);
        Set(snapshot, "Primary", primary); Set(snapshot, "Secondary", Window(renderNow.AddHours(4)));
        object credits = Create("ResetCreditsInfo"); Set(credits, "AvailableCount", 2);
        Set(credits, "EarliestExpiry", renderNow.AddHours(12).LocalDateTime);
        Set(credits, "EarliestGranted", renderNow.AddDays(-13).LocalDateTime);
        // No account, app-server or credentials are used by these rendering tests.
        if (!String.IsNullOrEmpty(captures)) Directory.CreateDirectory(captures);
        foreach (double height in new[] { 33d, 36d, 60d })
        foreach (int dpi in new[] { 96, 120, 144, 192 })
        {
            Set(Get(settings, "Layout"), "CreditsRowHeight", height);
            Size logical = (Size)Get(Layout(settings, 2, true, new Size(80, 40)), "TotalSize");
            float scale = (float)(0.85 * dpi / 96d);
            Size expected = new Size((int)Math.Round(logical.Width * scale), (int)Math.Round(logical.Height * scale));
            Check((Size)Static(rendererType, "GetPixelSize", settings, true, dpi) == expected, "Image/DPI logical size mismatch");
            using (Bitmap bitmap = (Bitmap)Static(rendererType, "CreateBitmap", settings, snapshot, credits, null, dpi))
            {
                Check(bitmap.Size == expected, "Rendered bitmap does not match layout at " + dpi + " DPI");
                Check(bitmap.GetPixel(0, 0).A == 0, "Transparent composition margin was painted opaque");
                if (dpi == 144 && !String.IsNullOrEmpty(captures))
                    bitmap.Save(Path.Combine(captures, "credits-" + height.ToString("0", CultureInfo.InvariantCulture) + "-144dpi.png"), ImageFormat.Png);
            }
        }
        if (!String.IsNullOrEmpty(captures))
        {
            Set(mascot, "Enabled", false);
            Set(Get(settings, "Layout"), "StackedCardWidth", 280d);
            Set(Get(settings, "Layout"), "UsageRowHeight", 36d);
            Set(Get(settings, "Layout"), "CreditsRowHeight", 36d);
            Set(Get(settings, "Style"), "Scale", 1.13d);
            using (Bitmap bitmap = (Bitmap)Static(rendererType, "CreateBitmap", settings, snapshot, credits, null, 144))
                bitmap.Save(Path.Combine(captures, "autumn-cards-only-144dpi.png"), ImageFormat.Png);
        }
        Static(cacheType, "Clear");
    }

    [STAThread] private static void Main(string[] args)
    {
        try
        {
            assembly = Assembly.LoadFrom(Path.GetFullPath(args[0]));
            settingsType = assembly.GetType("CodexRateMonitorNative.MonitorSettings", true);
            cssType = assembly.GetType("CodexRateMonitorNative.ThemeCss", true);
            countdownType = assembly.GetType("CodexRateMonitorNative.CountdownDisplay", true);
            layoutType = assembly.GetType("CodexRateMonitorNative.OverlayLayout", true);
            cacheType = assembly.GetType("CodexRateMonitorNative.MascotImageCache", true);
            rendererType = assembly.GetType("CodexRateMonitorNative.OverlayRenderer", true);
            TaskTypography(); SettingsAndCss(); HeadingAndOrnament(); HeadingWeight(); ComponentColors(); Countdown(); Layouts(); BotanicalLayouts(); StaticSurfaceRendering();
            if (args.Length > 2) BundledThemes(args[2]);
            ImagesAndDpi(Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location), args.Length > 1 ? args[1] : "");
            Console.WriteLine("PASS " + checks + " customization assertions: CSS atomicity/round-trip/inheritance, static surface RGBA, local-time warning boundaries, layouts, image alpha and DPI dimensions.");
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
$compilerArgs = @('/nologo', '/target:exe', "/out:$testExe",
    '/reference:System.Drawing.dll', '/reference:System.Web.Extensions.dll', $testSource)
if ($RuntimePath) {
    & $RuntimePath $CompilerPath '-sdk:4.8' @compilerArgs
} else {
    & $CompilerPath @compilerArgs
}
if ($LASTEXITCODE -ne 0) { throw 'Customization regression compilation failed.' }
if ($RuntimePath) {
    & $RuntimePath $testExe $monitorExe $CaptureDirectory $repoRoot
} else {
    & $testExe $monitorExe $CaptureDirectory $repoRoot
}
if ($LASTEXITCODE -ne 0) { throw 'Customization regression failed.' }

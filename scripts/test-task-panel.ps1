[CmdletBinding()]
param(
    [string]$MonitorPath = '',
    [string]$CaptureDirectory = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$monitorExe = if ([string]::IsNullOrWhiteSpace($MonitorPath)) {
    Join-Path $repoRoot 'artifacts\CodexRateMonitor\CodexRateMonitor.exe'
} else { [IO.Path]::GetFullPath($MonitorPath) }
if (-not (Test-Path -LiteralPath $monitorExe)) { throw 'Build the monitor first.' }
$testDirectory = Join-Path $repoRoot '.build\task-panel-test'
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
$testSource = Join-Path $testDirectory 'TaskPanelRegression.cs'
$testExe = Join-Path $testDirectory 'TaskPanelRegression.exe'
@'
using System;
using System.Collections;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class TaskPanelRegression
{
    private const BindingFlags Hidden = BindingFlags.Instance | BindingFlags.NonPublic;
    private const BindingFlags Static = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;
    private static Assembly assembly;
    private static Type panelType;
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    private static object New(string name) { return Activator.CreateInstance(assembly.GetType("CodexRateMonitorNative." + name, true), true); }
    private static void Set(object item, string property, object value) { item.GetType().GetProperty(property).SetValue(item, value, null); }
    private static object Get(object item, string property) { return item.GetType().GetProperty(property).GetValue(item, null); }
    private static void Check(bool condition, string message) { if (!condition) throw new Exception(message); }
    private static object Call(object item, string name, params object[] values) { return item.GetType().GetMethod(name).Invoke(item, values); }
    private static object Field(object item, string name) { return item.GetType().GetField(name, Hidden).GetValue(item); }

    [STAThread]
    private static int Main(string[] args)
    {
        IntPtr foreground = GetForegroundWindow();
        try
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
            assembly = Assembly.LoadFrom(args[0]);
            panelType = assembly.GetType("CodexRateMonitorNative.TaskPanelForm", true);
            VerifyPlacement();
            VerifyTaskFooter();
            VerifyMissingAndElapsed();
            VerifyPanel(args.Length > 1 ? args[1] : "");
            Console.WriteLine("PASS task drop-down placement, nullable tokens, frozen duration, selection and DPI rendering.");
            return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
        finally { SetForegroundWindow(foreground); }
    }

    private static void VerifyPlacement()
    {
        MethodInfo place = panelType.GetMethod("PlaceWithinWorkingArea", Static);
        Rectangle[] areas = { new Rectangle(0, 0, 1920, 1040), new Rectangle(-1920, -200, 1920, 1080),
            new Rectangle(0, 0, 640, 400) };
        foreach (Rectangle area in areas)
        foreach (Point point in new[] { area.Location, new Point(area.Right - 10, area.Bottom - 10) })
        foreach (int dpi in new[] { 96, 144, 192 })
        {
            Rectangle result = (Rectangle)place.Invoke(null, new object[] { new Rectangle(point, new Size(240, 80)),
                new Size(460 * dpi / 96, 620 * dpi / 96), area, 8 * dpi / 96 });
            Check(area.Contains(result), "drop-down escaped a monitor's working area");
            Check(result.Width > 0 && result.Height > 0, "invalid drop-down size");
        }
    }

    private static void VerifyTaskFooter()
    {
        Type layoutType = assembly.GetType("CodexRateMonitorNative.OverlayLayout", true);
        MethodInfo create = layoutType.GetMethod("Create", Static);
        object settings = New("MonitorSettings");
        object tasks = Get(settings, "Tasks");
        Check((bool)Get(tasks, "Enabled"), "tasks must be enabled for new settings");
        Set(settings, "OverlayMode", "desktop");
        foreach (string lines in new[] { "1", "2" })
        foreach (int count in new[] { 1, 2 })
        foreach (bool credits in new[] { false, true })
        {
            Set(settings, "DisplayLines", lines);
            Set(settings, "OverlayMode", "desktop");
            Set(tasks, "Enabled", false);
            object baseline = create.Invoke(null, new object[] { settings, count, credits, Size.Empty });
            Set(tasks, "Enabled", true);
            object expanded = create.Invoke(null, new object[] { settings, count, credits, Size.Empty });
            Size before = (Size)Get(baseline, "TotalSize");
            Size after = (Size)Get(expanded, "TotalSize");
            RectangleF footer = (RectangleF)Get(expanded, "TaskToggleBounds");
            RectangleF panel = (RectangleF)Get(expanded, "PanelBounds");
            Check(after.Width == before.Width && after.Height == before.Height + 28,
                "desktop task footer must add exactly 28 logical pixels");
            Check(footer.Height == 26 && panel.Contains(footer), "task footer escaped its panel");
            Check((RectangleF)Get(expanded, "StatusBounds") == (RectangleF)Get(baseline, "StatusBounds"),
                "task footer moved status content");
            RectangleF[] oldUsage = (RectangleF[])Get(baseline, "UsageBounds");
            RectangleF[] newUsage = (RectangleF[])Get(expanded, "UsageBounds");
            for (int i = 0; i < oldUsage.Length; i++)
                Check(oldUsage[i] == newUsage[i] && !footer.IntersectsWith(newUsage[i]),
                    "task footer overlaps or moves quota content");
            if (credits) Check(!footer.IntersectsWith((RectangleF)Get(expanded, "CreditsBounds")),
                "task footer overlaps credit content");
            Set(settings, "OverlayMode", "attach");
            object attached = create.Invoke(null, new object[] { settings, count, credits, Size.Empty });
            Check(((RectangleF)Get(attached, "TaskToggleBounds")).IsEmpty &&
                (Size)Get(attached, "TotalSize") == before, "click-through attachment must not add a footer");
        }
        Set(settings, "OverlayMode", "desktop");
        Set(settings, "UsagePanels", "all");
        Type renderer = assembly.GetType("CodexRateMonitorNative.OverlayRenderer", true);
        Type toggle = assembly.GetType("CodexRateMonitorNative.TaskToggleRenderer", true);
        foreach (int dpi in new[] { 96, 192 })
        {
            using (var baseline = (Bitmap)renderer.GetMethod("CreateBitmap", Static).Invoke(null,
                new object[] { settings, null, null, "sample", dpi }))
            using (var painted = (Bitmap)baseline.Clone())
            {
                Rectangle bounds = (Rectangle)toggle.GetMethod("PixelBounds", Static).Invoke(null,
                    new object[] { settings, null, null, dpi });
                Check(new Rectangle(Point.Empty, painted.Size).Contains(bounds), "scaled footer escapes bitmap");
                using (Graphics graphics = Graphics.FromImage(painted))
                    toggle.GetMethod("Paint", Static).Invoke(null,
                        new object[] { graphics, settings, null, null, dpi, "Tasks 2 / Recent 5", false });
                int changed = 0;
                Rectangle permitted = Rectangle.Inflate(bounds, 2, 2);
                for (int y = 0; y < painted.Height; y++)
                for (int x = 0; x < painted.Width; x++)
                {
                    if (baseline.GetPixel(x, y).ToArgb() == painted.GetPixel(x, y).ToArgb()) continue;
                    changed++;
                    Check(permitted.Contains(x, y), "task paint changed quota/mascot pixels outside footer");
                }
                Check(changed > 10, "task footer did not paint text and arrow");
            }
        }
    }

    private static void VerifyMissingAndElapsed()
    {
        MethodInfo tokens = panelType.GetMethod("TokenText", Static);
        Check((string)tokens.Invoke(null, new object[] { null, "en" }) == "Not provided", "missing token data became zero");
        Check((string)tokens.Invoke(null, new object[] { (long?)0, "en" }) == "0", "actual zero became unavailable");
        object task = CreateTask("done", "Completed", "Completed example");
        DateTimeOffset now = DateTimeOffset.UtcNow;
        Set(task, "StartedAtUtc", (DateTimeOffset?)now.AddMinutes(-10));
        Set(task, "FinishedAtUtc", (DateTimeOffset?)now.AddMinutes(-5));
        Set(task, "LastActivityUtc", now);
        string elapsed = (string)panelType.GetMethod("ElapsedText", Static).Invoke(null, new[] { task, "en" });
        Check(elapsed.EndsWith("5:00", StringComparison.Ordinal), "completed task duration kept increasing");
    }

    private static object CreateTask(string id, string state, string title)
    {
        object task = New("TaskActivity");
        Set(task, "Id", id); Set(task, "Title", title); Set(task, "ProjectName", "autumn-demo");
        Set(task, "Model", "example-model");
        Set(task, "State", Enum.Parse(assembly.GetType("CodexRateMonitorNative.TaskActivityState", true), state));
        Set(task, "LastActivityUtc", DateTimeOffset.UtcNow);
        Set(task, "StartedAtUtc", (DateTimeOffset?)DateTimeOffset.UtcNow.AddMinutes(-4));
        object tokens = New("TaskTokenUsage");
        Set(tokens, "TotalTokens", (long?)12345); Set(tokens, "InputTokens", (long?)10000);
        Set(tokens, "OutputTokens", (long?)2345); Set(tokens, "CachedInputTokens", (long?)6000);
        Set(tokens, "ReasoningOutputTokens", (long?)345);
        Set(task, "TurnTokens", tokens);
        return task;
    }

    private static void VerifyPanel(string captures)
    {
        if (!string.IsNullOrEmpty(captures)) Directory.CreateDirectory(captures);
        foreach (string language in new[] { "zh-CN", "zh-TW", "en" })
        {
            object settings = New("MonitorSettings"); Set(settings, "Language", language);
            using (var form = (Form)Activator.CreateInstance(panelType, new[] { settings }))
            {
                Rectangle area = Screen.PrimaryScreen.WorkingArea;
                Call(form, "ShowBelow", new Rectangle(area.Right - 300, area.Top + 20, 280, 110));
                object snapshot = New("TaskActivitySnapshot"); Set(snapshot, "StatusCode", "ok");
                IList tasks = (IList)Get(snapshot, "Tasks");
                object first = CreateTask("running", "Running", "检查任务面板的滚动、颜色和 Token 数据");
                object second = CreateTask("waiting", "WaitingForInput", "Waiting for the next input");
                tasks.Add(first); tasks.Add(second);
                Call(form, "UpdateSnapshot", snapshot);
                Application.DoEvents();
                var list = (ListBox)Field(form, "list");
                Check(list.Items.Count == 2, "snapshot tasks were not displayed");
                list.SelectedIndex = 1;
                string selected = (string)Get(list.SelectedItem, "Id");
                Call(form, "UpdateSnapshot", snapshot);
                Check((string)Get(list.SelectedItem, "Id") == selected, "refresh changed the selected task");
                var scope = (ComboBox)Field(form, "tokenScope");
                Check(scope.Items.Count == 3, "missing token accounting scopes");
                for (int i = 0; i < 3; i++)
                {
                    scope.SelectedIndex = i;
                    Check((int)Field(Field(form, "detail"), "scope") == i, "token scope did not update");
                }
                scope.SelectedIndex = 0;
                MethodInfo applyDpi = form.GetType().BaseType.GetMethod("ApplyDpiLayout", Hidden);
                foreach (int dpi in new[] { 96, 144, 192 })
                {
                    applyDpi.Invoke(form, new object[] { dpi });
                    Call(form, "ShowBelow", new Rectangle(area.Right - 300, area.Top + 20, 280, 110));
                    Application.DoEvents();
                    Check(area.Contains(form.Bounds), "DPI-scaled task panel escaped the working area");
                    Check(((Control)Field(form, "detail")).Height > 0, "small-screen token details collapsed");
                    using (var image = new Bitmap(form.Width, form.Height))
                    {
                        form.DrawToBitmap(image, new Rectangle(Point.Empty, image.Size));
                        if (!string.IsNullOrEmpty(captures)) image.Save(Path.Combine(captures,
                            "tasks-" + language + "-" + dpi + ".png"));
                    }
                }
                form.Hide();
                Check(!form.Visible, "drop-down failed to close");
            }
        }
    }
}
'@ | Set-Content -LiteralPath $testSource -Encoding UTF8

$csc = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw '.NET Framework C# compiler was not found.' }
& $csc /nologo /target:exe /out:$testExe /reference:System.dll /reference:System.Core.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll $testSource
if ($LASTEXITCODE -ne 0) { throw 'Task panel regression compilation failed.' }
Copy-Item -LiteralPath ($monitorExe + '.config') -Destination ($testExe + '.config')
& $testExe $monitorExe $CaptureDirectory
if ($LASTEXITCODE -ne 0) { throw 'Task panel regression failed.' }

[CmdletBinding()]
param([string]$MonitorPath = '')

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$monitorExe = if ([string]::IsNullOrWhiteSpace($MonitorPath)) {
    Join-Path $repoRoot 'artifacts\CodexRateMonitor\CodexRateMonitor.exe'
} else { [IO.Path]::GetFullPath($MonitorPath) }
if (-not (Test-Path -LiteralPath $monitorExe)) { throw 'Build the monitor first.' }
$testDirectory = Join-Path $repoRoot '.build\overlay-hints-test'
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
$testSource = Join-Path $testDirectory 'OverlayHintRegression.cs'
$testExe = Join-Path $testDirectory 'OverlayHintRegression.exe'
@'
using System;
using System.Diagnostics;
using System.Drawing;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class OverlayHintRegression
{
    private const BindingFlags Instance = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
    private const BindingFlags Static = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;
    private static Assembly assembly;
    private static int checks;
    private delegate bool EnumWindow(IntPtr window, IntPtr state);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindow callback, IntPtr state);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder text, int count);
    [DllImport("user32.dll")] private static extern IntPtr GetWindow(IntPtr window, uint command);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);
    private static object New(string name) { return Activator.CreateInstance(assembly.GetType("CodexRateMonitorNative." + name, true), true); }
    private static object Get(object value, string name) { return value.GetType().GetProperty(name, Instance).GetValue(value, null); }
    private static void Set(object value, string name, object data) { value.GetType().GetProperty(name, Instance).SetValue(value, data, null); }
    private static object Field(object value, string name) { return value.GetType().GetField(name, Instance).GetValue(value); }
    private static object Call(object value, string name, params object[] data) { return value.GetType().GetMethod(name, Instance).Invoke(value, data); }
    private static void Check(bool passed, string message) { if (!passed) throw new Exception(message); checks++; }
    private static void Pump(int milliseconds)
    {
        var watch = Stopwatch.StartNew();
        while (watch.ElapsedMilliseconds < milliseconds) { Application.DoEvents(); Thread.Sleep(10); }
    }
    private static Point Center(Rectangle bounds) { return new Point(bounds.Left + bounds.Width / 2, bounds.Top + bounds.Height / 2); }
    private static void Move(Form form, Point point)
    {
        Cursor.Position = form.PointToScreen(point);
        Call(form, "OnMouseMove", new MouseEventArgs(MouseButtons.None, 0, point.X, point.Y, 0));
        SendMessage(form.Handle, 0x200, IntPtr.Zero, (IntPtr)((point.Y << 16) | (point.X & 0xffff)));
    }
    private static IntPtr FindHint(bool visible)
    {
        IntPtr found = IntPtr.Zero;
        uint mine = (uint)Process.GetCurrentProcess().Id;
        EnumWindows(delegate(IntPtr window, IntPtr state) {
            uint process; GetWindowThreadProcessId(window, out process);
            if (process != mine || (visible && !IsWindowVisible(window))) return true;
            var name = new StringBuilder(64); GetClassName(window, name, name.Capacity);
            // NativeWindow may register a WindowsForms10.* wrapper class
            // around the common-control class on .NET Framework.
            if (name.ToString().IndexOf("tooltips_class32", StringComparison.OrdinalIgnoreCase) < 0) return true;
            found = window; return false;
        }, IntPtr.Zero);
        return found;
    }
    private static bool Above(IntPtr higher, IntPtr lower)
    {
        IntPtr candidate = GetWindow(lower, 3);
        for (int count = 0; candidate != IntPtr.Zero && count < 100; count++)
        {
            if (candidate == higher) return true;
            candidate = GetWindow(candidate, 3);
        }
        return false;
    }
    private static string OwnWindows()
    {
        var result = new StringBuilder();
        uint mine = (uint)Process.GetCurrentProcess().Id;
        EnumWindows(delegate(IntPtr window, IntPtr state) {
            uint process; GetWindowThreadProcessId(window, out process);
            if (process != mine) return true;
            var name = new StringBuilder(160); GetClassName(window, name, name.Capacity);
            result.Append('[').Append(name).Append(" visible=").Append(IsWindowVisible(window)).Append(']');
            return true;
        }, IntPtr.Zero);
        return result.ToString();
    }

    [STAThread]
    private static int Main(string[] args)
    {
        Point cursor = Cursor.Position;
        IntPtr foreground = GetForegroundWindow();
        try
        {
            Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
            assembly = Assembly.LoadFrom(args[0]);
            object settings = New("MonitorSettings");
            Set(settings, "OverlayMode", "desktop"); Set(settings, "Language", "zh-CN");
            Set(settings, "DisplayLines", "2"); Set(settings, "ShowResetCredits", false);
            Set(Get(settings, "Style"), "Backdrop", "none");
            Set(Get(settings, "Layout"), "StackedCardWidth", 280d);
            Rectangle work = Screen.PrimaryScreen.WorkingArea;
            Set(settings, "DesktopX", work.Left + 40); Set(settings, "DesktopY", work.Top + 40);
            Type overlayType = assembly.GetType("CodexRateMonitorNative.OverlayForm", true);
            Type rendererType = assembly.GetType("CodexRateMonitorNative.OverlayRenderer", true);
            using (var overlay = (Form)Activator.CreateInstance(overlayType, new object[] { settings }))
            {
                Call(overlay, "SetTaskDrawerView", New("TaskDrawerView"));
                Call(overlay, "SetUsageHint", "Quota 46%\nUpdated 15:41:55");
                Call(overlay, "ShowTaskDrawer"); Pump(100);
                IntPtr handle = overlay.Handle;
                var tip = (ToolTip)Field(overlay, "usageHint");
                Check(!tip.UseAnimation && !tip.UseFading, "hover hint retained animated show/hide transitions");
                Rectangle drawer = (Rectangle)Get(overlay, "TaskDrawerBounds");
                Move(overlay, Center(drawer)); Pump(800);
                Check(!tip.Active && FindHint(true) == IntPtr.Zero, "task content displayed the unrelated quota hint");
                Rectangle statistics = (Rectangle)Get(overlay, "TaskStatisticsBounds");
                Move(overlay, Center(statistics)); Pump(100);
                Check(!tip.Active, "statistics heading enabled the quota hint");

                int dpi = (int)Get(overlay, "OverlayDpi");
                Rectangle panel = (Rectangle)rendererType.GetMethod("GetPanelPixelBounds", Static)
                    .Invoke(null, new object[] { settings, null, null, dpi });
                Point quota = new Point(panel.Left + panel.Width / 2, panel.Top + 12);
                int popups = 0;
                tip.Popup += delegate(object sender, PopupEventArgs e) { if (!e.Cancel) popups++; };
                Move(overlay, quota);
                string original = tip.GetToolTip(overlay);
                Check(tip.Active && original.Contains("15:41:55"), "quota hover lost its detailed reading");
                Pump(900);
                IntPtr hint = FindHint(true);
                // TTM_POPUP starts the same registered native tooltip without
                // depending on a hosted runner's global mouse-hover timer.
                if (hint == IntPtr.Zero)
                {
                    hint = FindHint(false);
                    if (hint != IntPtr.Zero) SendMessage(hint, 0x422, IntPtr.Zero, IntPtr.Zero);
                    Pump(100); hint = FindHint(true);
                }
                Check(hint != IntPtr.Zero && popups == 1, "quota hint did not display once: popups=" + popups +
                    " active=" + tip.Active + " region=" + Field(overlay, "usageHintRegion") + " windows=" + OwnWindows());
                Check(Above(hint, handle), "native hint began underneath the overlay");
                for (int index = 0; index < 16; index++)
                {
                    Call(overlay, "SetUsageHint", "Quota 46%\nUpdated 15:42:" + index.ToString("00"));
                    Call(overlay, "SetTaskDrawerView", New("TaskDrawerView"));
                    Call(overlay, "RefreshCountdown"); Call(overlay, "ReassertTopmost"); Pump(80);
                    Check(tip.GetToolTip(overlay) == original, "live refresh rewrote the hint under a stationary pointer");
                    Check(IsWindowVisible(hint) && Above(hint, handle), "topmost refresh hid or covered the native hint");
                    Check(popups == 1 && overlay.Handle == handle, "refresh repeatedly popped the hint or replaced its owner");
                }
                Move(overlay, Center(drawer)); Pump(100);
                Check(!tip.Active && !IsWindowVisible(hint), "moving into task content left the quota popup open");
                Check(tip.GetToolTip(overlay).Contains("15:42:15"), "leaving hover did not apply the latest quota detail");
                Move(overlay, quota);
                Check(tip.GetToolTip(overlay).Contains("15:42:15"), "next quota hover displayed the stale reading");
                Call(overlay, "HideByUser"); Pump(100);
                Check(!tip.Active && !IsWindowVisible(handle) && FindHint(true) == IntPtr.Zero,
                    "one-click hiding left an orphan native hint");
                Call(overlay, "ShowByUser"); Move(overlay, Center((Rectangle)Get(overlay, "TaskDrawerBounds")));

                // Hover protection must not disable the ordinary topmost repair.
                using (var cover = new Form { ShowInTaskbar = false, TopMost = true,
                    StartPosition = FormStartPosition.Manual, Bounds = overlay.Bounds })
                {
                    cover.Show();
                    SetWindowPos(cover.Handle, new IntPtr(-1), 0, 0, 0, 0, 0x53);
                    Call(overlay, "ReassertTopmost"); Pump(50);
                    Check(Above(handle, cover.Handle), "overlay no longer recovers above an unrelated topmost window");
                }
            }
            Console.WriteLine("PASS " + checks + " overlay hint checks: region isolation, stable native popup across 16 data/countdown/topmost refreshes, newest data on next hover, hide cleanup and topmost repair.");
            return 0;
        }
        catch (Exception error) { Console.Error.WriteLine(error); return 1; }
        finally { Cursor.Position = cursor; if (GetForegroundWindow() != foreground) SetForegroundWindow(foreground); }
    }
}
'@ | Set-Content -LiteralPath $testSource -Encoding UTF8

$csc = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw '.NET Framework C# compiler was not found.' }
& $csc /nologo /target:exe /win32manifest:"$(Join-Path $repoRoot 'src\app.manifest')" /out:$testExe /reference:System.dll /reference:System.Core.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll $testSource
if ($LASTEXITCODE -ne 0) { throw 'Overlay hint regression compilation failed.' }
Copy-Item -LiteralPath ($monitorExe + '.config') -Destination ($testExe + '.config')
& $testExe $monitorExe
if ($LASTEXITCODE -ne 0) { throw 'Overlay hint regression failed.' }

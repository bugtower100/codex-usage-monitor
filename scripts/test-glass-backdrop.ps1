[CmdletBinding()]
param([string]$MonitorPath = '', [string]$CaptureDirectory = '', [switch]$RequireNative)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$monitorExe = if ([string]::IsNullOrWhiteSpace($MonitorPath)) {
    Join-Path $repoRoot 'artifacts\CodexRateMonitor\CodexRateMonitor.exe'
} else { [IO.Path]::GetFullPath($MonitorPath) }
if (-not (Test-Path -LiteralPath $monitorExe)) { throw 'Build the monitor first.' }
$testDirectory = Join-Path (Join-Path $repoRoot '.build\glass-backdrop-test') (Split-Path (Split-Path $monitorExe -Parent) -Leaf)
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
$testSource = Join-Path $testDirectory 'GlassBackdropSmoke.cs'
$testExe = Join-Path $testDirectory 'GlassBackdropSmoke.exe'
@'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class GlassBackdropSmoke
{
    [StructLayout(LayoutKind.Sequential)] private struct NativeRect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct NativePoint { public int X, Y; }
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] private static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out NativeRect rect);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(NativePoint point);
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);
    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int size);
    private static Exception nativeError;
    private static Assembly assembly;
    private static Type TypeOf(string name) { return assembly.GetType("CodexRateMonitorNative." + name, true); }
    private static object Create(string name) { return Activator.CreateInstance(TypeOf(name), true); }
    private static object Get(object instance, string name) { return instance.GetType().GetProperty(name).GetValue(instance, null); }
    private static void Set(object instance, string name, object value) { instance.GetType().GetProperty(name).SetValue(instance, value, null); }
    private static object Call(object instance, string name, params object[] args) { return instance.GetType().GetMethod(name).Invoke(instance, args); }
    private static object Static(string type, string method, params object[] args) { return TypeOf(type).GetMethod(method).Invoke(null, args); }
    private static void Check(bool value, string message)
    {
        if (nativeError != null) throw new Exception("native callback failed", nativeError);
        if (!value) throw new Exception(message);
    }
    private static void Pump()
    {
        Application.DoEvents();
        Thread.Sleep(80);
        Application.DoEvents();
        Check(true, "message pump failed");
    }

    private static void ParserAndAlpha()
    {
        object basis = Create("MonitorSettings");
        object basisStyle = Get(basis, "Style");
        string before = (string)Static("ThemeCss", "Export", basis);
        const string css = ":root { --backdrop: acrylic; --backdrop-tint: #E5B87445; --background: #EDCCA160; --card-background: #FFF2D95C; }";
        object imported = Static("ThemeCss", "Import", css, basis);
        object style = Get(imported, "Style");
        Check((string)Get(style, "Backdrop") == "acrylic", "acrylic enum was not imported");
        Check((string)Get(style, "BackdropTint") == "#E5B87445", "tint alpha was changed");
        Check((string)Static("ThemeCss", "Export", basis) == before, "import mutated source settings");
        object roundTrip = Static("ThemeCss", "Import", Static("ThemeCss", "Export", imported), basis);
        Check((string)Get(Get(roundTrip, "Style"), "Background") == "#EDCCA160", "background alpha was lost on round-trip");
        foreach (string invalid in new string[] {
            ":root { --backdrop: blur; }", ":root { --backdrop: acrylic(20px); }",
            ":root { backdrop-filter: blur(20px); }", ":root { --backdrop: acrylic; } .card { opacity: 0; }" })
        {
            bool rejected = false;
            try { Static("ThemeCss", "Import", invalid, basis); }
            catch (TargetInvocationException error) { rejected = error.InnerException is FormatException; }
            Check(rejected, "unsafe/non-supported CSS was accepted: " + invalid);
        }
        // Applying RGBA must never assign its alpha to Form.BackColor.
        using (Form overlay = (Form)Activator.CreateInstance(TypeOf("OverlayForm"), new object[] { imported }))
        {
            Check(overlay.BackColor.A == 255, "native Form.BackColor must stay opaque");
            Call(overlay, "ApplySettings", imported);
            Check(overlay.BackColor.R == 0xED && overlay.BackColor.G == 0xCC, "safe BackColor changed the theme hue");
        }

        Set(style, "Backdrop", "none");
        // Isolate card alpha from the default theme's explicit gradient ends.
        // Both endpoints must follow the transparent outer/half-alpha card
        // fixture so its exact composited pixel value remains meaningful.
        Set(style, "Background", "#EDCCA100");
        Set(style, "BackgroundEnd", "inherit");
        Set(style, "CardBackground", "#FFF2D980");
        Set(style, "CardBackgroundEnd", "inherit");
        Set(style, "Border", "#00000000");
        Set(style, "Text", "#00000000");
        Set(style, "MutedText", "#00000000");
        Set(style, "CornerRadius", 0d);
        double baseline = (double)TypeOf("StyleSettings").GetField("BaselineScale", BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static).GetValue(null);
        Set(style, "Scale", 1d / baseline);
        Set(imported, "DisplayLines", "2");
        Set(imported, "ShowResetCredits", true);
        Set(Get(imported, "Countdown"), "Enabled", false);
        object credits = Create("ResetCreditsInfo");
        Set(credits, "AvailableCount", 2);
        Set(credits, "EarliestExpiry", (DateTime?)DateTime.Now.AddDays(1));
        object layout = Static("OverlayLayout", "Create", imported, 2, true, Size.Empty);
        RectangleF creditBounds = (RectangleF)Get(layout, "CreditsBounds");
        Point sample = new Point((int)creditBounds.Left + 12, (int)creditBounds.Top + 4);
        using (Bitmap bitmap = (Bitmap)Static("OverlayRenderer", "CreateBitmap", imported, null, credits, "", 96))
            Check(bitmap.GetPixel(sample.X, sample.Y).A == 128, "expiring-credit warning discarded card alpha");
        using (Bitmap bitmap = (Bitmap)Static("OverlayRenderer", "CreateBitmapWithBackdrop", imported, null, credits, "", 96, true))
            Check(bitmap.GetPixel(sample.X, sample.Y).A >= 250, "readable fallback left nearly transparent cards");
        Console.WriteLine("PASS strict glass CSS, RGBA round-trip, safe Form.BackColor, warning-card alpha and readable fallback.");
    }

    private sealed class PassiveForm : Form
    {
        public bool Pattern;
        public bool Layered;
        public bool ClickThrough;
        public void SetClickThrough(bool value)
        {
            IntPtr previousHandle = Handle;
            ClickThrough = value;
            UpdateStyles();
            Check(Handle == previousHandle, "click-through style update unnecessarily recreated the foreground HWND");
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                cp.ExStyle |= 0x80 | 0x08000000;
                if (Layered) cp.ExStyle |= 0x80000;
                if (ClickThrough) cp.ExStyle |= 0x20;
                return cp;
            }
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            if (!Pattern) return;
            // Keep slow color variation above and behind the narrow stripes.
            // Blurring black/white stripes alone produces a flat grey surface,
            // indistinguishable from an opaque/inactive system backdrop.
            using (var gradient = new LinearGradientBrush(ClientRectangle, Color.Black, Color.White, 0f))
            {
                gradient.InterpolationColors = new ColorBlend
                {
                    Colors = new Color[] { Color.FromArgb(164, 46, 26), Color.FromArgb(255, 201, 96), Color.FromArgb(24, 99, 154) },
                    Positions = new float[] { 0f, 0.5f, 1f }
                };
                e.Graphics.FillRectangle(gradient, ClientRectangle);
            }
            using (var light = new SolidBrush(Color.FromArgb(72, Color.White)))
            using (var dark = new SolidBrush(Color.FromArgb(72, Color.Black)))
                for (int x = 0; x < Width; x += 4)
                    e.Graphics.FillRectangle((x / 4) % 2 == 0 ? light : dark, x, Height / 2, 4, Height - Height / 2);
        }
    }

    private static Bitmap Capture(Form foreground)
    {
        var bitmap = new Bitmap(foreground.Width, foreground.Height);
        using (Graphics graphics = Graphics.FromImage(bitmap))
            graphics.CopyFromScreen(foreground.Location, Point.Empty, foreground.Size);
        return bitmap;
    }

    private static double[] AverageColor(Bitmap image, Rectangle area)
    {
        double[] channels = new double[3];
        for (int y = area.Top; y < area.Bottom; y++)
            for (int x = area.Left; x < area.Right; x++)
            {
                Color pixel = image.GetPixel(x, y);
                channels[0] += pixel.R;
                channels[1] += pixel.G;
                channels[2] += pixel.B;
            }
        for (int i = 0; i < channels.Length; i++) channels[i] /= area.Width * area.Height;
        return channels;
    }

    private static double WideColorDifference(Bitmap image, Rectangle panel)
    {
        double[] left = AverageColor(image, new Rectangle(panel.Left + 24, panel.Top + 20, 20, 12));
        double[] right = AverageColor(image, new Rectangle(panel.Right - 44, panel.Top + 20, 20, 12));
        return (Math.Abs(left[0] - right[0]) + Math.Abs(left[1] - right[1]) + Math.Abs(left[2] - right[2])) / 3d;
    }

    private static double FineStripeContrast(Bitmap image, Rectangle panel)
    {
        Rectangle area = new Rectangle(panel.Left + 24, panel.Bottom - 26, panel.Width - 48, 8);
        double total = 0;
        for (int y = area.Top; y < area.Bottom; y++)
            for (int x = area.Left + 1; x < area.Right; x++)
            {
                Color previous = image.GetPixel(x - 1, y);
                Color current = image.GetPixel(x, y);
                total += Math.Abs(previous.R - current.R) + Math.Abs(previous.G - current.G) + Math.Abs(previous.B - current.B);
            }
        return total / ((area.Width - 1) * area.Height * 3d);
    }

    private static void ReportVisualDiagnostic(Bitmap before, Bitmap requested, Rectangle panel)
    {
        double wideBefore = WideColorDifference(before, panel), wideAfter = WideColorDifference(requested, panel);
        double fineBefore = FineStripeContrast(before, panel), fineAfter = FineStripeContrast(requested, panel);
        Console.WriteLine(string.Format(CultureInfo.InvariantCulture,
            "INFO visual samples (RGB levels, 0..255): wide-color separation {0:F2} -> {1:F2}; fine-stripe contrast {2:F2} -> {3:F2}.",
            wideBefore, wideAfter, fineBefore, fineAfter));
        if (wideBefore < 12 || fineBefore < 4)
            Console.WriteLine("INCONCLUSIVE visual reference lacks sufficient color/stripe contrast; this desktop cannot establish a blur result.");
        else if (wideAfter < 4)
            Console.WriteLine("INCONCLUSIVE requested capture is spatially uniform at the wide-color samples; an opaque/inactive system fallback remains possible. Translucent blur is not visually confirmed.");
        else if (wideAfter / wideBefore > 0.1 && fineAfter / fineBefore < (wideAfter / wideBefore) * 0.6)
            Console.WriteLine("INFO capture is consistent with translucent blur: wide background colors remain while narrow stripes are attenuated more strongly. This is a capture observation, not a native API guarantee or a required CI gate.");
        else
            Console.WriteLine("INCONCLUSIVE capture does not distinguish translucent blur from simple tint/opacity; inspect the paired images on an interactive desktop.");
    }

    private static IntPtr CaptureAccentComparison(object controller, Form foreground, Form pattern, Rectangle panel,
        string captures, IntPtr initialFocus)
    {
        IntPtr material = (IntPtr)Get(controller, "BackdropHandle");
        int selected;
        int query = DwmGetWindowAttribute(material, 38, out selected, sizeof(int));
        if (query < 0 || selected != 3)
        {
            Console.WriteLine("SKIP Accent comparison: the production material is not a selected DWM system acrylic backdrop (query=" + query + ", selected=" + selected + ").");
            return material;
        }
        Color tint = Color.FromArgb(69, 229, 184, 116);
        try
        {
            int none = 1; // DWMSBT_NONE: isolate Accent, do not stack materials.
            int cleared = DwmSetWindowAttribute(material, 38, ref none, sizeof(int));
            query = DwmGetWindowAttribute(material, 38, out selected, sizeof(int));
            if (cleared < 0 || query < 0 || selected != none)
                Console.WriteLine("SKIP Accent comparison: DWM system material could not be verifiably disabled (set=" + cleared + ", query=" + query + ", selected=" + selected + ").");
            else
            {
                object[] arguments = new object[] { material, tint, null };
                MethodInfo apply = TypeOf("GlassNative").GetMethod("TryApplyAccent", BindingFlags.Static | BindingFlags.NonPublic);
                bool accepted = (bool)apply.Invoke(null, arguments);
                Pump();
                Console.WriteLine("INFO Accent-only API request accepted=" + accepted + ", status=" + arguments[2] + "; DWM system backdrop is disabled.");
                if (accepted)
                {
                    Check(GetForegroundWindow() == initialFocus, "Accent comparison stole focus");
                    CheckHitTarget(new NativePoint { X = foreground.Left + 100, Y = foreground.Top + 60 },
                        foreground.Handle, "Accent comparison intercepted desktop pointer targeting");
                    CheckHitTarget(new NativePoint { X = foreground.Left + panel.Left + 1, Y = foreground.Top + panel.Top + 1 },
                        pattern.Handle, "Accent comparison intercepted transparent-corner input");
                    using (Bitmap image = Capture(foreground))
                    using (var before = new Bitmap(Path.Combine(captures, "glass-native-disabled.png")))
                    {
                        image.Save(Path.Combine(captures, "glass-accent-requested.png"));
                        Console.WriteLine("INFO visual path: Accent compatibility only, same position and foreground alpha.");
                        ReportVisualDiagnostic(before, image, panel);
                    }
                }
                else Console.WriteLine("SKIP Accent visual comparison: the compatibility API declined the material.");
            }
        }
        finally
        {
            // Recreate only the companion to clear the experimental Accent
            // policy completely, then resume the unmodified production path.
            // The foreground HWND, focus, geometry and bitmap remain intact.
            Call(controller, "Update", panel, 14d, "none", tint);
            Call(controller, "Update", panel, 14d, "acrylic", tint);
            Pump();
            Check((bool)Get(controller, "NativeApplied") && (bool)Get(controller, "IsActive"),
                "production material did not restore after the Accent comparison");
            Check(GetForegroundWindow() == initialFocus, "restoring production material stole focus");
        }
        return (IntPtr)Get(controller, "BackdropHandle");
    }

    private static void PresentForeground(Form foreground, Rectangle panel, float radius)
    {
        using (var surface = new Bitmap(foreground.Width, foreground.Height, PixelFormat.Format32bppPArgb))
        {
            using (Graphics graphics = Graphics.FromImage(surface))
            using (var path = new GraphicsPath())
            using (var brush = new SolidBrush(Color.FromArgb(55, 245, 220, 180)))
            {
                graphics.Clear(Color.Transparent);
                graphics.SmoothingMode = SmoothingMode.AntiAlias;
                float diameter = radius * 2;
                path.AddArc(panel.Left, panel.Top, diameter, diameter, 180, 90);
                path.AddArc(panel.Right - diameter, panel.Top, diameter, diameter, 270, 90);
                path.AddArc(panel.Right - diameter, panel.Bottom - diameter, diameter, diameter, 0, 90);
                path.AddArc(panel.Left, panel.Bottom - diameter, diameter, diameter, 90, 90);
                path.CloseFigure();
                graphics.FillPath(brush, path);
            }
            Static("LayeredWindowSurface", "Present", foreground.Handle, surface, 1d);
        }
    }

    private static void CheckHitTarget(NativePoint point, IntPtr expected, string context)
    {
        IntPtr actual = WindowFromPoint(point);
        Check(actual == expected, context + " (UI thread): expected " + expected + ", got " + actual);
        // A worker-thread probe must also pass. HTTRANSPARENT by itself only
        // changes same-thread WindowFromPoint queries and would hide a bug here.
        IntPtr otherThread = IntPtr.Zero;
        var probe = new Thread(delegate() { otherThread = WindowFromPoint(point); });
        probe.IsBackground = true;
        probe.Start();
        Check(probe.Join(2000), context + ": cross-thread hit-test timed out");
        Check(otherThread == expected, context + " (other thread): expected " + expected + ", got " + otherThread);
    }

    private static void NativeLifecycle(string captures, bool requireNative)
    {
        Rectangle work = Screen.PrimaryScreen.WorkingArea;
        using (var pattern = new PassiveForm { Pattern = true })
        using (var foreground = new PassiveForm { Layered = true })
        {
            foreach (Form form in new Form[] { pattern, foreground })
            {
                form.FormBorderStyle = FormBorderStyle.None;
                form.ShowInTaskbar = false;
                form.StartPosition = FormStartPosition.Manual;
                form.TopMost = true;
                form.BackColor = Color.Black;
            }
            pattern.Bounds = new Rectangle(work.Left + 20, work.Top + 20, 420, 220);
            foreground.Bounds = new Rectangle(work.Left + 50, work.Top + 50, 300, 120);
            IntPtr initialFocus = GetForegroundWindow();
            pattern.Show();
            foreground.Show();
            Rectangle panel = new Rectangle(8, 12, 284, 100);
            PresentForeground(foreground, panel, 14f);
            Pump();
            Check(GetForegroundWindow() == initialFocus, "showing passive windows stole focus");
            object controller = Activator.CreateInstance(TypeOf("GlassBackdrop"), new object[] { foreground });
            try
            {
                Call(controller, "Update", panel, 14d, "none", Color.FromArgb(69, 229, 184, 116));
                Check(!(bool)Get(controller, "IsActive") && !(bool)Get(controller, "RequiresOpaqueFallback"), "none mode did not disable the material");
                var hit = new NativePoint { X = foreground.Left + 100, Y = foreground.Top + 60 };
                var corner = new NativePoint { X = foreground.Left + panel.Left + 1, Y = foreground.Top + panel.Top + 1 };
                CheckHitTarget(hit, foreground.Handle, "baseline desktop surface did not receive input");
                CheckHitTarget(corner, pattern.Handle, "baseline transparent rounded corner blocked input");
                if (!string.IsNullOrEmpty(captures))
                {
                    Directory.CreateDirectory(captures);
                    using (Bitmap image = Capture(foreground)) image.Save(Path.Combine(captures, "glass-native-disabled.png"));
                }

                // Attachment is globally click-through. A non-layered material
                // must not be allocated below that surface, even on a capable
                // OS: disabled/HTTRANSPARENT native windows can intercept it.
                foreground.SetClickThrough(true);
                PresentForeground(foreground, panel, 14f);
                Call(controller, "Update", panel, 14d, "acrylic", Color.FromArgb(69, 229, 184, 116));
                Pump();
                Check(!(bool)Get(controller, "NativeApplied") && !(bool)Get(controller, "IsActive") &&
                    (bool)Get(controller, "RequiresOpaqueFallback") &&
                    Get(controller, "Status").ToString() == "InputPassthrough" &&
                    (IntPtr)Get(controller, "BackdropHandle") == IntPtr.Zero,
                    "click-through attachment did not use the material-free readable fallback");
                CheckHitTarget(hit, pattern.Handle, "attachment surface intercepted input to the underlying window");
                CheckHitTarget(corner, pattern.Handle, "attachment transparent corner intercepted input");
                Console.WriteLine("PASS attachment fallback and cross-thread hit testing preserve click-through.");

                foreground.SetClickThrough(false);
                PresentForeground(foreground, panel, 14f);
                Call(controller, "Update", panel, 14d, "acrylic", Color.FromArgb(69, 229, 184, 116));
                Pump();
                bool applied = (bool)Get(controller, "NativeApplied");
                string status = Get(controller, "Status").ToString();
                if (!applied)
                {
                    Check((bool)Get(controller, "RequiresOpaqueFallback"), "unsupported native path did not request readable fallback");
                    Check((IntPtr)Get(controller, "BackdropHandle") == IntPtr.Zero, "fallback left a black native window allocated");
                    if (requireNative) throw new Exception("Native material required but unavailable: " + status);
                    Console.WriteLine("PASS safe native fallback: " + status + ". Native visual/lifecycle checks skipped on this desktop.");
                    return;
                }
                Check((bool)Get(controller, "IsActive"), "accepted material was not shown");
                IntPtr material = (IntPtr)Get(controller, "BackdropHandle");
                int style = GetWindowLong(material, -16);
                int extended = GetWindowLong(material, -20);
                Check((style & 0x08000000) != 0, "material accepts user input");
                Check((extended & (0x80 | 0x08000000 | 0x20)) == (0x80 | 0x08000000 | 0x20), "passive material styles missing");
                Check((extended & 0x80000) == 0, "material incorrectly uses the layered foreground presentation path");
                Check(SendMessage(material, 0x0084, IntPtr.Zero, IntPtr.Zero).ToInt64() == -1, "material does not return HTTRANSPARENT");
                CheckHitTarget(hit, foreground.Handle, "material intercepted desktop pointer targeting");
                CheckHitTarget(corner, pattern.Handle, "material intercepted input through the transparent rounded corner");
                Check(GetForegroundWindow() == initialFocus, "enabling material stole focus");
                if (!string.IsNullOrEmpty(captures))
                    using (Bitmap image = Capture(foreground))
                    using (var before = new Bitmap(Path.Combine(captures, "glass-native-disabled.png")))
                    {
                        image.Save(Path.Combine(captures, "glass-native-requested.png"));
                        Console.WriteLine("INFO visual path: default production material.");
                        ReportVisualDiagnostic(before, image, panel);
                    }
                if (!string.IsNullOrEmpty(captures))
                    material = CaptureAccentComparison(controller, foreground, pattern, panel, captures, initialFocus);
                NativeRect previousBounds;
                Check(GetWindowRect(material, out previousBounds), "could not read material bounds before batching");
                Call(controller, "SuspendSynchronization");
                try
                {
                    Call(controller, "SuspendSynchronization");
                    try
                    {
                        foreground.Location = new Point(foreground.Left + 12, foreground.Top + 6);
                        Call(controller, "Update", panel, 14d, "acrylic", Color.FromArgb(69, 229, 184, 116));
                    }
                    finally { Call(controller, "ResumeSynchronization"); }
                    NativeRect pendingBounds;
                    Check(GetWindowRect(material, out pendingBounds) && pendingBounds.Left == previousBounds.Left &&
                        pendingBounds.Top == previousBounds.Top, "inner resume synchronized before the outer bitmap batch finished");
                    foreground.Location = new Point(foreground.Left + 12, foreground.Top + 6);
                    Call(controller, "Update", panel, 14d, "acrylic", Color.FromArgb(69, 229, 184, 116));
                    Check(GetWindowRect(material, out pendingBounds) && pendingBounds.Left == previousBounds.Left &&
                        pendingBounds.Top == previousBounds.Top, "pending geometry escaped the suspended material batch");
                }
                finally { Call(controller, "ResumeSynchronization"); }
                Pump();
                NativeRect rect;
                Check(GetWindowRect(material, out rect) && rect.Left == foreground.Left + panel.Left &&
                    rect.Top == foreground.Top + panel.Top && rect.Right - rect.Left == panel.Width,
                    "material did not track foreground movement and panel-only bounds");
                Rectangle resizedPanel = new Rectangle(5, 7, 250, 90);
                PresentForeground(foreground, resizedPanel, 28f);
                Call(controller, "Update", resizedPanel, 28d, "acrylic", Color.FromArgb(69, 229, 184, 116));
                Check(GetWindowRect(material, out rect) && rect.Right - rect.Left == 250 && rect.Bottom - rect.Top == 90,
                    "material did not accept updated DPI geometry");
                corner = new NativePoint { X = foreground.Left + resizedPanel.Left + 1, Y = foreground.Top + resizedPanel.Top + 1 };
                CheckHitTarget(corner, pattern.Handle, "resized material intercepted input through the transparent rounded corner");
                Call(controller, "SuspendSynchronization");
                try
                {
                    ShowWindow(foreground.Handle, 0);
                    Pump();
                    Check(!IsWindowVisible(material), "native foreground hide left a material ghost during a bitmap batch");
                }
                finally { Call(controller, "ResumeSynchronization"); }
                Check(!IsWindowVisible(material), "resuming a batch resurrected a hidden material");
                ShowWindow(foreground.Handle, 4);
                Pump();
                Check(IsWindowVisible(material), "native foreground show did not restore material");
                foreground.SetClickThrough(true);
                PresentForeground(foreground, resizedPanel, 28f);
                Call(controller, "Update", resizedPanel, 28d, "acrylic", Color.FromArgb(69, 229, 184, 116));
                Pump();
                Check(!IsWindow(material) && (IntPtr)Get(controller, "BackdropHandle") == IntPtr.Zero &&
                    (bool)Get(controller, "RequiresOpaqueFallback") &&
                    Get(controller, "Status").ToString() == "InputPassthrough",
                    "switching from desktop to attachment leaked the native material");
                hit = new NativePoint { X = foreground.Left + 100, Y = foreground.Top + 60 };
                CheckHitTarget(hit, pattern.Handle, "desktop-to-attachment switch blocked the underlying window");
                foreground.SetClickThrough(false);
                PresentForeground(foreground, resizedPanel, 28f);
                Call(controller, "Update", resizedPanel, 28d, "acrylic", Color.FromArgb(69, 229, 184, 116));
                Pump();
                material = (IntPtr)Get(controller, "BackdropHandle");
                Check((bool)Get(controller, "IsActive") && material != IntPtr.Zero,
                    "switching back to desktop did not restore the native material");
                foreground.Dispose();
                Pump();
                Check(!IsWindow(material), "material HWND leaked after foreground disposal");
                Console.WriteLine("PASS desktop native material lifecycle: " + status + "; no activation/input interception, transparent corners, move, geometry, native hide/show and disposal.");
                Console.WriteLine("INFO API acceptance is not visual proof of blur. Compare wide background colors and narrow stripes in both captures on an interactive Windows desktop.");
            }
            finally { ((IDisposable)controller).Dispose(); }
        }
    }

    [STAThread] private static void Main(string[] args)
    {
        IntPtr foreground = GetForegroundWindow();
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
        Application.ThreadException += delegate(object sender, ThreadExceptionEventArgs e) { nativeError = e.Exception; };
        try
        {
            assembly = Assembly.LoadFrom(args[0]);
            ParserAndAlpha();
            NativeLifecycle(args.Length > 1 ? args[1] : "", args.Length > 2 && args[2] == "required");
        }
        catch (Exception error) { Console.Error.WriteLine("FAIL " + error); Environment.ExitCode = 1; }
        finally { SetForegroundWindow(foreground); }
    }
}
'@ | Set-Content -LiteralPath $testSource -Encoding UTF8
$csc = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw '.NET Framework compiler was not found.' }
Copy-Item -LiteralPath (Join-Path $repoRoot 'src\app.config') -Destination ($testExe + '.config') -Force
& $csc /nologo /target:exe /win32manifest:"$(Join-Path $repoRoot 'src\app.manifest')" /out:"$testExe" /reference:System.Drawing.dll /reference:System.Windows.Forms.dll $testSource
if ($LASTEXITCODE -ne 0) { throw 'Glass backdrop test compilation failed.' }
$nativeArgument = if ($RequireNative) { 'required' } else { 'optional' }
& $testExe $monitorExe $CaptureDirectory $nativeArgument
if ($LASTEXITCODE -ne 0) { throw 'Glass backdrop test failed.' }

using System;
using System.ComponentModel;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Microsoft.Win32;

namespace CodexRateMonitorNative
{
    internal enum GlassBackdropStatus
    {
        Disabled,
        NativeAcrylic,
        NativeBlur,
        InputPassthrough,
        HighContrast,
        RemoteSession,
        TransparencyDisabled,
        CompositionUnavailable,
        Unsupported,
        NativeFailure
    }

    // The foreground is an UpdateLayeredWindow surface. DWM materials need a
    // separate, non-layered redirection surface, placed immediately below it.
    // This window is disabled, non-activating, absent from Alt+Tab, and never
    // sits in the foreground's owner chain (which would constrain its Z order).
    internal sealed class GlassBackdrop : IDisposable
    {
        private readonly Form foreground;
        private ForegroundObserver observer;
        private BackdropWindow backdrop;
        private Rectangle panelBounds;
        private double radius;
        private Color tint;
        private string mode = "none";
        private bool disposed;
        private bool synchronizing;
        private int synchronizationDepth;
        private bool synchronizationPending;
        private bool configured;
        private bool configurationDirty = true;
        private Size regionSize;
        private int regionRadius = -1;
        private GlassBackdropStatus status;
        private bool environmentKnown;
        private bool environmentAllowed;
        private GlassBackdropStatus environmentStatus;
        private int environmentCheckedAt;
        private bool nativeAttempted;
        private int nativeAttemptedAt;
        private Rectangle placedBounds;

        public GlassBackdrop(Form foreground)
        {
            if (foreground == null) throw new ArgumentNullException("foreground");
            this.foreground = foreground;
            foreground.HandleCreated += OnHandleCreated;
            foreground.HandleDestroyed += OnHandleDestroyed;
            foreground.LocationChanged += OnGeometryChanged;
            foreground.SizeChanged += OnGeometryChanged;
            foreground.VisibleChanged += OnGeometryChanged;
            foreground.Disposed += OnForegroundDisposed;
            AttachObserver();
        }

        public event EventHandler StatusChanged;
        public string Mode { get { return mode; } }
        public GlassBackdropStatus Status { get { return status; } }
        // NativeApplied means the native API accepted a material. Windows still
        // controls its final appearance; this is not a visual blur measurement.
        public bool NativeApplied { get { return configured; } }
        public bool IsActive
        {
            get { return configured && backdrop != null && backdrop.Handle != IntPtr.Zero &&
                GlassNative.IsWindowVisible(backdrop.Handle); }
        }
        public bool RequiresOpaqueFallback { get { return mode == "acrylic" && !configured; } }
        public IntPtr BackdropHandle { get { return backdrop == null ? IntPtr.Zero : backdrop.Handle; } }

        // Batch foreground geometry/style changes while its replacement bitmap
        // is prepared. Native hide and teardown remain immediate during a batch.
        public void SuspendSynchronization()
        {
            if (disposed) return;
            synchronizationDepth++;
            synchronizationPending = true;
        }

        public void ResumeSynchronization()
        {
            if (disposed || synchronizationDepth == 0) return;
            synchronizationDepth--;
            if (synchronizationDepth == 0 && synchronizationPending)
            {
                synchronizationPending = false;
                Synchronize();
            }
        }

        public void Update(Rectangle panelBoundsPixels, double radiusPixels, string requestedMode, Color tintColor)
        {
            if (disposed) return;
            string nextMode = GlassThemeValues.NormalizeMode(requestedMode);
            if (mode != nextMode || tint.ToArgb() != tintColor.ToArgb())
            {
                configurationDirty = true;
                nativeAttempted = false;
            }
            mode = nextMode;
            tint = tintColor;
            panelBounds = panelBoundsPixels;
            radius = CustomizationValues.ClampFinite(radiusPixels, 0, 4096, 0);
            Synchronize();
        }

        public void Synchronize()
        {
            if (disposed) return;
            if (synchronizationDepth > 0)
            {
                synchronizationPending = true;
                return;
            }
            if (synchronizing) return;
            synchronizing = true;
            GlassBackdropStatus previous = status;
            bool previousConfigured = configured;
            try
            {
                if (mode != "acrylic")
                {
                    ReleaseBackdrop();
                    status = GlassBackdropStatus.Disabled;
                    return;
                }
                if (foreground.IsDisposed || !foreground.IsHandleCreated ||
                    panelBounds.Width < 1 || panelBounds.Height < 1)
                {
                    Hide();
                    return;
                }
                // A non-layered DWM surface cannot guarantee click-through to
                // other processes. HTTRANSPARENT only covers the owning thread,
                // and a disabled top-level window can still block hit testing.
                // Attachment mode therefore keeps the layered foreground alone
                // and requests the readable fallback. Desktop mode has an
                // interactive foreground covering the material's inset region.
                if (GlassNative.RequiresInputPassthrough(foreground.Handle))
                {
                    ReleaseBackdrop();
                    // This is a presentation-mode change, not a failed native
                    // attempt. Restore immediately if styles change in place.
                    nativeAttempted = false;
                    status = GlassBackdropStatus.InputPassthrough;
                    return;
                }
                RefreshEnvironment();
                if (!environmentAllowed)
                {
                    ReleaseBackdrop();
                    status = environmentStatus;
                    return;
                }
                if (backdrop == null)
                {
                    // A declined native material is not retried at the 20 Hz
                    // topmost-maintenance frequency. Settings/system changes
                    // retry immediately; otherwise allow one attempt per 30 s.
                    if (nativeAttempted && unchecked((uint)(Environment.TickCount - nativeAttemptedAt)) < 30000u)
                        return;
                    nativeAttempted = true;
                    nativeAttemptedAt = Environment.TickCount;
                    backdrop = new BackdropWindow(OnEnvironmentChanged);
                    backdrop.Create();
                    configurationDirty = true;
                }
                if (configurationDirty || !configured)
                {
                    GlassBackdropStatus applied;
                    configured = GlassNative.TryApply(backdrop.Handle, tint, out applied);
                    status = applied;
                    configurationDirty = false;
                    if (!configured)
                    {
                        ReleaseBackdrop();
                        return;
                    }
                }
                UpdateRegion();
                if (!GlassNative.IsWindowVisible(foreground.Handle) ||
                    GlassNative.IsIconic(foreground.Handle))
                {
                    Hide();
                    return;
                }
                var point = new GlassNative.NativePoint { X = panelBounds.X, Y = panelBounds.Y };
                if (!GlassNative.ClientToScreen(foreground.Handle, ref point))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                var target = new Rectangle(point.X, point.Y, panelBounds.Width, panelBounds.Height);
                // Topmost maintenance can notify us 20 times per second. Keep
                // the companion directly below the foreground without issuing
                // redundant SetWindowPos/WM_WINDOWPOSCHANGED paint traffic.
                if (placedBounds != target || !GlassNative.IsWindowVisible(backdrop.Handle) ||
                    GlassNative.GetWindow(backdrop.Handle, 3) != foreground.Handle)
                {
                    if (!GlassNative.SetWindowPos(backdrop.Handle, foreground.Handle,
                        point.X, point.Y, panelBounds.Width, panelBounds.Height,
                        GlassNative.SwpNoActivate | GlassNative.SwpNoOwnerZOrder | GlassNative.SwpShowWindow))
                        throw new Win32Exception(Marshal.GetLastWin32Error());
                    placedBounds = target;
                }
            }
            catch (Exception error)
            {
                if (!(error is Win32Exception) && !(error is ExternalException) &&
                    !(error is DllNotFoundException) && !(error is EntryPointNotFoundException) &&
                    !(error is InvalidOperationException) && !(error is ArgumentException)) throw;
                ReleaseBackdrop();
                status = GlassBackdropStatus.NativeFailure;
            }
            finally
            {
                synchronizing = false;
                if (previous != status || previousConfigured != configured)
                {
                    EventHandler handler = StatusChanged;
                    if (handler != null) handler(this, EventArgs.Empty);
                }
            }
        }

        public void Hide()
        {
            if (backdrop != null && backdrop.Handle != IntPtr.Zero && GlassNative.IsWindowVisible(backdrop.Handle))
                GlassNative.ShowWindow(backdrop.Handle, 0);
        }

        private void UpdateRegion()
        {
            int pixels = (int)Math.Round(Math.Min(radius,
                Math.Min(panelBounds.Width, panelBounds.Height) / 2d));
            if (regionSize == panelBounds.Size && regionRadius == pixels) return;
            // Stay inside the foreground's antialiased outer edge. The GDI
            // region clips only the material; the foreground keeps smooth edges.
            int inset = panelBounds.Width > 2 && panelBounds.Height > 2 ? 1 : 0;
            IntPtr region = pixels > 0
                ? GlassNative.CreateRoundRectRgn(inset, inset, panelBounds.Width - inset,
                    panelBounds.Height - inset, pixels * 2, pixels * 2)
                : GlassNative.CreateRectRgn(inset, inset, panelBounds.Width - inset, panelBounds.Height - inset);
            if (region == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            if (GlassNative.SetWindowRgn(backdrop.Handle, region, true) == 0)
            {
                GlassNative.DeleteObject(region);
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            // SetWindowRgn owns the region after success.
            regionSize = panelBounds.Size;
            regionRadius = pixels;
        }

        private void AttachObserver()
        {
            if (disposed || !foreground.IsHandleCreated || observer != null) return;
            observer = new ForegroundObserver(this);
            observer.AssignHandle(foreground.Handle);
        }

        private void OnHandleCreated(object sender, EventArgs e)
        {
            AttachObserver();
            configurationDirty = true;
            nativeAttempted = false;
        }

        private void OnHandleDestroyed(object sender, EventArgs e)
        {
            ReleaseBackdrop();
            if (observer != null) { observer.ReleaseHandle(); observer = null; }
        }

        private void OnGeometryChanged(object sender, EventArgs e) { Synchronize(); }
        private void OnForegroundDisposed(object sender, EventArgs e) { Dispose(); }
        private void OnEnvironmentChanged()
        {
            configurationDirty = true;
            environmentKnown = false;
            nativeAttempted = false;
            Synchronize();
        }

        private void RefreshEnvironment()
        {
            int now = Environment.TickCount;
            if (environmentKnown && unchecked((uint)(now - environmentCheckedAt)) < 1000u) return;
            GlassBackdropStatus reason;
            bool allowed = GlassNative.IsAllowed(out reason);
            if (!environmentKnown || allowed != environmentAllowed || reason != environmentStatus)
            {
                configurationDirty = true;
                nativeAttempted = false;
            }
            environmentKnown = true;
            environmentAllowed = allowed;
            environmentStatus = reason;
            environmentCheckedAt = now;
        }

        private void ReleaseBackdrop()
        {
            configured = false;
            configurationDirty = true;
            regionSize = Size.Empty;
            regionRadius = -1;
            placedBounds = Rectangle.Empty;
            if (backdrop == null) return;
            BackdropWindow previous = backdrop;
            backdrop = null;
            previous.Close();
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            synchronizationDepth = 0;
            synchronizationPending = false;
            foreground.HandleCreated -= OnHandleCreated;
            foreground.HandleDestroyed -= OnHandleDestroyed;
            foreground.LocationChanged -= OnGeometryChanged;
            foreground.SizeChanged -= OnGeometryChanged;
            foreground.VisibleChanged -= OnGeometryChanged;
            foreground.Disposed -= OnForegroundDisposed;
            if (observer != null) { observer.ReleaseHandle(); observer = null; }
            ReleaseBackdrop();
            StatusChanged = null;
        }

        private sealed class ForegroundObserver : NativeWindow
        {
            private readonly GlassBackdrop owner;
            public ForegroundObserver(GlassBackdrop owner) { this.owner = owner; }
            protected override void WndProc(ref Message message)
            {
                int id = message.Msg;
                // Native ShowWindow does not always change Form.Visible. Hide
                // synchronously, including fullscreen suppression and teardown.
                if ((id == 0x0018 && message.WParam == IntPtr.Zero) || id == 0x0002)
                    owner.Hide();
                base.WndProc(ref message);
                if (id == 0x0047 || id == 0x0018 || id == 0x02E0)
                    owner.Synchronize();
                else if (id == 0x001A || id == 0x031E || id == 0x007E)
                    owner.OnEnvironmentChanged();
            }
        }

        private sealed class BackdropWindow : NativeWindow
        {
            private readonly Action environmentChanged;
            public BackdropWindow(Action environmentChanged) { this.environmentChanged = environmentChanged; }
            public void Create()
            {
                CreateHandle(new CreateParams
                {
                    Caption = "Codex monitor material",
                    X = 0, Y = 0, Width = 1, Height = 1,
                    // Keep a DWM frame, but remove its visible non-client area.
                    Style = unchecked((int)0x80000000) | 0x08000000 | 0x00C00000 | 0x00040000,
                    ExStyle = 0x00000080 | 0x08000000 | 0x00000020 | 0x00000008
                });
            }
            public void Close()
            {
                if (Handle == IntPtr.Zero) return;
                GlassNative.ShowWindow(Handle, 0);
                DestroyHandle();
            }
            protected override void WndProc(ref Message message)
            {
                switch (message.Msg)
                {
                    case 0x0083: // WM_NCCALCSIZE: full client surface, no frame.
                    case 0x0085: // WM_NCPAINT: no border or caption.
                        message.Result = IntPtr.Zero;
                        return;
                    case 0x0084: // WM_NCHITTEST; desktop foreground owns input.
                        message.Result = new IntPtr(-1);
                        return;
                    case 0x0021: // WM_MOUSEACTIVATE.
                        message.Result = new IntPtr(3);
                        return;
                    case 0x0014: // WM_ERASEBKGND: never paint an opaque fallback.
                        message.Result = new IntPtr(1);
                        return;
                    case 0x000F: // Black / zero-alpha glass canvas for DWM.
                        GlassNative.PaintGlassCanvas(Handle);
                        message.Result = IntPtr.Zero;
                        return;
                    case 0x001A:
                    case 0x031E:
                    case 0x007E:
                        base.WndProc(ref message);
                        environmentChanged();
                        return;
                }
                base.WndProc(ref message);
            }
        }
    }

    internal static class GlassNative
    {
        internal const uint SwpNoActivate = 0x0010;
        internal const uint SwpNoOwnerZOrder = 0x0200;
        internal const uint SwpShowWindow = 0x0040;

        [StructLayout(LayoutKind.Sequential)] internal struct NativePoint { public int X, Y; }
        [StructLayout(LayoutKind.Sequential)] private struct NativeRect { public int Left, Top, Right, Bottom; }
        [StructLayout(LayoutKind.Sequential)] private struct Margins { public int Left, Right, Top, Bottom; }
        [StructLayout(LayoutKind.Sequential)] private struct AccentPolicy
        { public int State, Flags; public uint Color; public int Animation; }
        [StructLayout(LayoutKind.Sequential)] private struct CompositionAttribute
        { public int Attribute; public IntPtr Data; public UIntPtr Size; }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] private struct VersionInfo
        {
            public uint Size, Major, Minor, Build, Platform;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string ServicePack;
        }
        [StructLayout(LayoutKind.Sequential)] private struct PaintInfo
        {
            public IntPtr Dc;
            public int Erase;
            public NativeRect Rectangle;
            public int Restore, Incremental;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] Reserved;
        }
        [UnmanagedFunctionPointer(CallingConvention.Winapi)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private delegate bool SetComposition(IntPtr window, ref CompositionAttribute data);

        [DllImport("user32.dll")] internal static extern bool IsWindowVisible(IntPtr window);
        [DllImport("user32.dll")] internal static extern bool IsIconic(IntPtr window);
        [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(IntPtr window, int index);
        [DllImport("user32.dll")] internal static extern IntPtr GetWindow(IntPtr window, uint command);
        [DllImport("user32.dll")] internal static extern bool ShowWindow(IntPtr window, int command);
        [DllImport("user32.dll", SetLastError = true)] internal static extern bool ClientToScreen(IntPtr window, ref NativePoint point);
        [DllImport("user32.dll", SetLastError = true)] internal static extern bool SetWindowPos(
            IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
        [DllImport("user32.dll", SetLastError = true)] internal static extern int SetWindowRgn(IntPtr window, IntPtr region, bool redraw);
        [DllImport("gdi32.dll")] internal static extern IntPtr CreateRoundRectRgn(int left, int top, int right, int bottom, int width, int height);
        [DllImport("gdi32.dll")] internal static extern IntPtr CreateRectRgn(int left, int top, int right, int bottom);
        [DllImport("gdi32.dll")] internal static extern bool DeleteObject(IntPtr value);
        [DllImport("dwmapi.dll")] private static extern int DwmIsCompositionEnabled(out bool enabled);
        [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);
        [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int size);
        [DllImport("dwmapi.dll")] private static extern int DwmExtendFrameIntoClientArea(IntPtr window, ref Margins margins);
        [DllImport("ntdll.dll", CharSet = CharSet.Unicode)] private static extern int RtlGetVersion(ref VersionInfo version);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string module);
        [DllImport("kernel32.dll", CharSet = CharSet.Ansi, ExactSpelling = true)] private static extern IntPtr GetProcAddress(IntPtr module, string name);
        [DllImport("user32.dll")] private static extern IntPtr BeginPaint(IntPtr window, out PaintInfo paint);
        [DllImport("user32.dll")] private static extern bool EndPaint(IntPtr window, ref PaintInfo paint);
        [DllImport("user32.dll")] private static extern int FillRect(IntPtr dc, ref NativeRect rect, IntPtr brush);
        [DllImport("gdi32.dll")] private static extern IntPtr GetStockObject(int index);

        internal static bool RequiresInputPassthrough(IntPtr window)
        {
            return (GetWindowLong(window, -20) & 0x00000020) != 0;
        }

        internal static bool IsAllowed(out GlassBackdropStatus status)
        {
            status = GlassBackdropStatus.Unsupported;
            if (Environment.OSVersion.Platform != PlatformID.Win32NT) return false;
            if (SystemInformation.HighContrast) { status = GlassBackdropStatus.HighContrast; return false; }
            if (SystemInformation.TerminalServerSession) { status = GlassBackdropStatus.RemoteSession; return false; }
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(
                    @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    object value = key == null ? null : key.GetValue("EnableTransparency");
                    if (value is int && (int)value == 0)
                    { status = GlassBackdropStatus.TransparencyDisabled; return false; }
                }
            }
            catch (System.Security.SecurityException) { status = GlassBackdropStatus.TransparencyDisabled; return false; }
            catch (UnauthorizedAccessException) { status = GlassBackdropStatus.TransparencyDisabled; return false; }
            catch (System.IO.IOException) { status = GlassBackdropStatus.TransparencyDisabled; return false; }
            if (GetBuild() < 10240) return false;
            bool composition;
            try
            {
                if (DwmIsCompositionEnabled(out composition) >= 0 && composition) return true;
            }
            catch (DllNotFoundException) { }
            catch (EntryPointNotFoundException) { }
            status = GlassBackdropStatus.CompositionUnavailable;
            return false;
        }

        private static uint GetBuild()
        {
            var version = new VersionInfo { Size = (uint)Marshal.SizeOf(typeof(VersionInfo)) };
            try { return RtlGetVersion(ref version) == 0 && version.Major >= 10 ? version.Build : 0; }
            catch (DllNotFoundException) { return 0; }
            catch (EntryPointNotFoundException) { return 0; }
        }

        internal static bool TryApply(IntPtr window, Color tint, out GlassBackdropStatus status)
        {
            status = GlassBackdropStatus.NativeFailure;
            // Documented Windows 11 path. Full negative margins expose the
            // material through the black/zero-alpha redirection surface.
            // https://learn.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwm_systembackdrop_type
            var margins = new Margins { Left = -1, Right = -1, Top = -1, Bottom = -1 };
            if (DwmExtendFrameIntoClientArea(window, ref margins) < 0) return false;
            int renderingEnabled = 2; // DWMNCRP_ENABLED.
            DwmSetWindowAttribute(window, 2, ref renderingEnabled, sizeof(int));
            int corner = 1; // DWMWCP_DONOTROUND; use the exact foreground radius.
            DwmSetWindowAttribute(window, 33, ref corner, sizeof(int));
            int transitionsDisabled = 1;
            DwmSetWindowAttribute(window, 3, ref transitionsDisabled, sizeof(int));
            int dark = (tint.R * 299 + tint.G * 587 + tint.B * 114) < 128000 ? 1 : 0;
            DwmSetWindowAttribute(window, 20, ref dark, sizeof(int));
            int noBorder = -2; // DWMWA_COLOR_NONE.
            DwmSetWindowAttribute(window, 34, ref noBorder, sizeof(int));
            uint build = GetBuild();
            if (build >= 22621)
            {
                int acrylic = 3; // DWMSBT_TRANSIENTWINDOW, not Mica.
                int selected;
                if (DwmSetWindowAttribute(window, 38, ref acrylic, sizeof(int)) >= 0 &&
                    DwmGetWindowAttribute(window, 38, out selected, sizeof(int)) >= 0 && selected == acrylic)
                {
                    status = GlassBackdropStatus.NativeAcrylic;
                    return true;
                }
                int none = 1;
                DwmSetWindowAttribute(window, 38, ref none, sizeof(int));
            }
            return TryApplyAccent(window, tint, out status);
        }

        // The caller prepares the DWM frame before selecting a material. Keep
        // this path callable independently for same-window capture diagnostics;
        // production still prefers the documented Windows 11 system backdrop.
        internal static bool TryApplyAccent(IntPtr window, Color tint, out GlassBackdropStatus status)
        {
            status = GlassBackdropStatus.NativeFailure;
            uint build = GetBuild();
            // Compatibility path: the accent-policy payload is not a stable
            // public SDK contract. Resolve the API dynamically, check success,
            // and leave no visible window if the OS declines both materials.
            // https://learn.microsoft.com/windows/win32/dwm/setwindowcompositionattribute
            IntPtr address = GetProcAddress(GetModuleHandle("user32.dll"), "SetWindowCompositionAttribute");
            if (address == IntPtr.Zero) return false;
            var set = (SetComposition)Marshal.GetDelegateForFunctionPointer(address, typeof(SetComposition));
            // The shared foreground renderer supplies the actual tint on both
            // OS paths. A minimally nonzero native alpha avoids double tinting.
            var accent = new AccentPolicy
            {
                State = build >= 17134 ? 4 : 3,
                Color = 0x01000000u | ((uint)tint.B << 16) | ((uint)tint.G << 8) | tint.R
            };
            int size = Marshal.SizeOf(typeof(AccentPolicy));
            IntPtr buffer = Marshal.AllocHGlobal(size);
            try
            {
                Marshal.StructureToPtr(accent, buffer, false);
                var data = new CompositionAttribute { Attribute = 19, Data = buffer, Size = new UIntPtr((uint)size) };
                if (set(window, ref data))
                {
                    status = accent.State == 4 ? GlassBackdropStatus.NativeAcrylic : GlassBackdropStatus.NativeBlur;
                    return true;
                }
                if (accent.State != 4) return false;
                accent.State = 3;
                Marshal.StructureToPtr(accent, buffer, false);
                if (!set(window, ref data)) return false;
                status = GlassBackdropStatus.NativeBlur;
                return true;
            }
            finally { Marshal.FreeHGlobal(buffer); }
        }

        internal static void PaintGlassCanvas(IntPtr window)
        {
            PaintInfo paint;
            IntPtr dc = BeginPaint(window, out paint);
            try { if (dc != IntPtr.Zero) FillRect(dc, ref paint.Rectangle, GetStockObject(4)); }
            finally { EndPaint(window, ref paint); }
        }
    }
}

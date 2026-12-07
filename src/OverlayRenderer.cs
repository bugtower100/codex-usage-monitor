using System;
using System.ComponentModel;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace CodexRateMonitorNative
{
    internal static class DisplayDpi
    {
        [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr window);
        [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);

        public static int ForWindow(IntPtr window)
        {
            try
            {
                uint dpi = GetDpiForWindow(window);
                if (dpi > 0) return (int)dpi;
            }
            catch (EntryPointNotFoundException) { }
            using (Graphics graphics = Graphics.FromHwnd(IntPtr.Zero))
                return (int)Math.Round(graphics.DpiX);
        }

        public static int ForWindowMonitor(IntPtr window, IntPtr reference)
        {
            if (MonitorFromWindow(window, 2) == MonitorFromWindow(reference, 2))
                return ForWindow(reference);
            // Query our own DPI-aware hidden window on the target monitor.
            // GetDpiForWindow(target) would return 96 for an unaware target.
            var probe = new NativeWindow();
            try
            {
                Rectangle screen = Screen.FromHandle(window).Bounds;
                probe.CreateHandle(new CreateParams
                {
                    Style = unchecked((int)0x80000000),
                    ExStyle = 0x80 | 0x08000000,
                    X = screen.Left + 1, Y = screen.Top + 1,
                    Width = 1, Height = 1
                });
                return ForWindow(probe.Handle);
            }
            finally { probe.DestroyHandle(); }
        }
    }

    internal static class UsagePanelTools
    {
        public static int? GetConfirmedWindows(RateSnapshot snapshot)
        {
            if (snapshot == null) return null;
            if (snapshot.ReplaceMissingWindows)
                return (snapshot.Primary != null ? 1 : 0) | (snapshot.Secondary != null ? 2 : 0);
            return snapshot.ConfirmedWindows;
        }

        public static int GetVisibleWindows(MonitorSettings settings, RateSnapshot snapshot)
        {
            if (settings.UsagePanels == "weekly") return 2;
            int? confirmed = GetConfirmedWindows(snapshot);
            return settings.UsagePanels == "all" || !confirmed.HasValue || confirmed.Value == 0
                ? 3 : confirmed.Value;
        }

        public static int GetWindowCount(MonitorSettings settings, RateSnapshot snapshot)
        {
            int visible = GetVisibleWindows(settings, snapshot);
            return ((visible & 1) != 0 ? 1 : 0) + ((visible & 2) != 0 ? 1 : 0);
        }

        public static string FormatSummary(MonitorSettings settings, RateSnapshot snapshot)
        {
            return FormatUsage(settings, snapshot, " · ");
        }

        public static string FormatLines(MonitorSettings settings, RateSnapshot snapshot)
        {
            return FormatUsage(settings, snapshot, "\n");
        }

        private static string FormatUsage(MonitorSettings settings, RateSnapshot snapshot, string separator)
        {
            int visible = GetVisibleWindows(settings, snapshot);
            var parts = new List<string>();
            for (int index = 0; index < 2; index++)
            {
                if ((visible & (1 << index)) == 0) continue;
                WindowUsage usage = snapshot == null ? null : (index == 0 ? snapshot.Primary : snapshot.Secondary);
                string percent = usage == null ? "--%" : UsageDisplayTools.FormatPercent(
                    UsageDisplayTools.GetDisplayedPercent(usage.UsedPercent, settings.UsageDisplay));
                parts.Add(I18n.Translate(index == 0 ? "FiveHour" : "SevenDay", settings.Language) + " " + percent);
            }
            return string.Join(separator, parts.ToArray());
        }
    }

    // Headings use the chosen face while labels and counts keep the UI font.
    // The bundled default is loaded once; other choices use installed fonts.
    internal static class ThemeTypography
    {
        internal static Font CreateHeading(StyleSettings style, float size, FontStyle weight)
        {
            string family = style == null ? "" : style.HeadingFontFamily;
            if (string.IsNullOrWhiteSpace(family) || string.Equals(family, "inherit", StringComparison.OrdinalIgnoreCase))
                family = style == null ? "" : style.FontFamily;
            FontStyle faceWeight = style != null && style.HeadingFontWeight == 400
                ? weight & ~FontStyle.Bold : weight;
            if (BundledHeadingFont.Matches(family))
            {
                Font bundled = BundledHeadingFont.Create(size, faceWeight);
                if (bundled != null) return bundled;
            }
            try
            {
                string resolved;
                using (var selected = new FontFamily(family))
                    resolved = selected.Name;
                // Construct by name so the returned Font owns its family;
                // some GDI+ implementations retain a disposed family object.
                return new Font(resolved, size, faceWeight, GraphicsUnit.Pixel);
            }
            catch (ArgumentException)
            {
                string fallback = style == null ? SystemFonts.MessageBoxFont.Name : style.FontFamily;
                return new Font(fallback, size, weight, GraphicsUnit.Pixel);
            }
        }
    }

    // Static botanical accents share the already-rendered overlay surface.
    // They have no animation, image resource, retained bitmap, or extra timer.
    internal static class ThemeOrnaments
    {
        internal static bool Enabled(StyleSettings style)
        {
            return style != null && string.Equals(style.Ornament, "botanical", StringComparison.OrdinalIgnoreCase);
        }

        internal static void DrawGroupHeading(Graphics graphics, StyleSettings style, RectangleF bounds)
        {
            if (!Enabled(style) || bounds.Width <= 0 || bounds.Height <= 0) return;
            GraphicsState saved = graphics.Save();
            try
            {
                graphics.SetClip(bounds, CombineMode.Intersect);
                graphics.TranslateTransform(bounds.Left, bounds.Top);
                graphics.ScaleTransform(bounds.Width / 10f, bounds.Height / 19f);
                Color leaf = ColorTools.Parse(style.Primary);
                using (var pen = new Pen(Color.FromArgb(220, leaf), 0.9f))
                using (var fill = new SolidBrush(Color.FromArgb(135, leaf)))
                {
                    pen.StartCap = pen.EndCap = LineCap.Round;
                    graphics.DrawBezier(pen, 5.3f, 18, 1.5f, 13, 6.7f, 8, 4.9f, 1.5f);
                    using (var right = new GraphicsPath())
                    {
                        right.AddBezier(4.9f, 12, 8.1f, 12.1f, 9.4f, 9.8f, 8.8f, 7.5f);
                        right.AddBezier(8.8f, 7.5f, 6.2f, 7.9f, 4.8f, 9.6f, 4.9f, 12);
                        graphics.FillPath(fill, right);
                        graphics.DrawPath(pen, right);
                    }
                    using (var left = new GraphicsPath())
                    {
                        left.AddBezier(4.7f, 8.3f, 1.8f, 7.9f, 0.5f, 5.4f, 1.2f, 3.3f);
                        left.AddBezier(1.2f, 3.3f, 3.8f, 3.7f, 5.1f, 5.8f, 4.7f, 8.3f);
                        graphics.FillPath(fill, left);
                        graphics.DrawPath(pen, left);
                    }
                }
            }
            finally { graphics.Restore(saved); }
        }

        internal static void DrawDivider(Graphics graphics, StyleSettings style,
            float left, float right, float y, Color color)
        {
            if (right <= left) return;
            using (var pen = new Pen(color, 0.7f))
            {
                if (!Enabled(style))
                {
                    graphics.DrawLine(pen, left, y, right, y);
                    return;
                }
                float center = (left + right) / 2;
                float quarter = (right - left) / 4;
                graphics.DrawBezier(pen, left, y, left + quarter, y - 1.4f,
                    center - quarter * 0.35f, y + 1.4f, center, y);
                graphics.DrawBezier(pen, center, y, center + quarter * 0.35f, y - 1.4f,
                    right - quarter, y + 1.4f, right, y);
            }
        }

        internal static void DrawFrame(Graphics graphics, StyleSettings style, RectangleF bounds)
        {
            if (!Enabled(style) || bounds.Width < 60 || bounds.Height < 60) return;
            // The layout reserves this whole band. Flowers never share space
            // with quota text or drift along the narrow content gutters.
            GraphicsState saved = graphics.Save();
            try
            {
                graphics.SetClip(new RectangleF(bounds.Left + 2, bounds.Top + 2,
                    bounds.Width - 4, OverlayLayout.BotanicalHeaderHeight - 2), CombineMode.Intersect);
                Color green = ColorTools.Parse(style.Primary);
                Color gold = ColorTools.Parse(style.Border);
                using (var stem = new Pen(Color.FromArgb(215, gold), 1.1f))
                using (var outline = new Pen(Color.FromArgb(235, green), 0.9f))
                using (var vein = new Pen(Color.FromArgb(155, 248, 241, 212), 0.6f))
                using (var leaves = new SolidBrush(Color.FromArgb(194, green)))
                {
                    stem.StartCap = stem.EndCap = LineCap.Round;
                    outline.StartCap = outline.EndCap = LineCap.Round;
                    DrawBranch(graphics, stem, outline, vein, leaves, bounds.Left + 7, bounds.Top + 2, 1);
                    DrawBranch(graphics, stem, outline, vein, leaves, bounds.Right - 7, bounds.Top + 2, -1);
                    float center = bounds.Left + bounds.Width / 2;
                    float y = bounds.Top + 14;
                    float left = bounds.Left + 61, right = bounds.Right - 61;
                    if (right - left > 34)
                    {
                        graphics.DrawBezier(stem, left, y + 2, left + (center-left)*0.35f, y - 4,
                            center - 24, y - 3, center - 11, y + 1);
                        graphics.DrawBezier(stem, center + 11, y + 1, center + 24, y - 3,
                            right - (right-center)*0.35f, y - 4, right, y + 2);
                    }
                    DrawBloom(graphics, stem, outline, leaves, center, bounds.Top + 3);
                }
            }
            finally { graphics.Restore(saved); }
        }

        private static void DrawBranch(Graphics graphics, Pen stem, Pen outline, Pen vein,
            Brush fill, float x, float y, float direction)
        {
            GraphicsState saved = graphics.Save();
            try
            {
                graphics.TranslateTransform(x, y);
                graphics.ScaleTransform(direction, 1);
                graphics.DrawBezier(stem, 4, 19, 13, 12, 32, 8, 49, 14);
                DrawLeaf(graphics, outline, vein, fill, new PointF(12, 15), new PointF(6, 3), 3.4f);
                DrawLeaf(graphics, outline, vein, fill, new PointF(23, 11), new PointF(25, 1.5f), 3.6f);
                DrawLeaf(graphics, outline, vein, fill, new PointF(35, 11), new PointF(46, 4), 3.4f);
                DrawLeaf(graphics, outline, vein, fill, new PointF(19, 12), new PointF(29, 20), 3.2f);
            }
            finally { graphics.Restore(saved); }
        }

        private static void DrawLeaf(Graphics graphics, Pen outline, Pen vein, Brush fill,
            PointF start, PointF end, float width)
        {
            float dx=end.X-start.X, dy=end.Y-start.Y;
            float length=(float)Math.Sqrt(dx*dx+dy*dy);
            if (length < 1) return;
            float nx=-dy/length*width, ny=dx/length*width;
            using(var path=new GraphicsPath())
            {
                path.AddBezier(start.X,start.Y, start.X+dx*0.15f+nx,start.Y+dy*0.15f+ny,
                    start.X+dx*0.72f+nx,end.Y-dy*0.28f+ny,end.X,end.Y);
                path.AddBezier(end.X,end.Y, start.X+dx*0.72f-nx,end.Y-dy*0.28f-ny,
                    start.X+dx*0.15f-nx,start.Y+dy*0.15f-ny,start.X,start.Y);
                graphics.FillPath(fill,path);
                graphics.DrawPath(outline,path);
                graphics.DrawLine(vein,start,end);
            }
        }

        private static void DrawBloom(Graphics graphics, Pen stem, Pen outline, Brush fill, float x, float y)
        {
            using(var petals=new GraphicsPath())
            {
                petals.AddBezier(x,y+17,x-9,y+13,x-10,y+7,x-8,y+4);
                petals.AddBezier(x-8,y+4,x-4,y+5,x-3,y+9,x,y+11);
                petals.AddBezier(x,y+11,x+3,y+9,x+4,y+5,x+8,y+4);
                petals.AddBezier(x+8,y+4,x+10,y+7,x+9,y+13,x,y+17);
                graphics.FillPath(fill,petals);
                graphics.DrawPath(outline,petals);
            }
            using(var center=new GraphicsPath())
            using(var gold=new SolidBrush(Color.FromArgb(215,stem.Color)))
            {
                center.AddBezier(x,y+1,x-5,y+5,x-4,y+11,x,y+15);
                center.AddBezier(x,y+15,x+4,y+11,x+5,y+5,x,y+1);
                graphics.FillPath(gold,center);
                graphics.DrawPath(stem,center);
            }
            graphics.DrawLine(outline,x,y+16,x,y+20);
        }
    }

    // Both windows use this 96-DPI geometry and the same painting code.
    internal sealed class OverlayRenderer
    {
        private MonitorSettings settings;
        private RateSnapshot snapshot;
        private ResetCreditsInfo resetCredits;
        private string status;
        private OverlayLayout layout;
        private CountdownSettings countdown;
        private DateTimeOffset now;
        private bool readableFallback;
        private float panelExtension;
        private Color cardGradientEnd;
        private Color surfaceHighlight;

        public static Size GetLogicalSize(MonitorSettings settings, bool credits)
        {
            return OverlayLayout.Create(settings, 2, credits,
                MascotImageCache.GetSize(settings.Mascot)).TotalSize;
        }

        public static float GetScale(MonitorSettings settings, int dpi)
        {
            return (float)(settings.Style.Scale * StyleSettings.BaselineScale * Math.Max(96, dpi) / 96d);
        }

        public static Size GetPixelSize(MonitorSettings settings, bool credits, int dpi)
        {
            Size logical = GetLogicalSize(settings, credits);
            float scale = GetScale(settings, dpi);
            return new Size((int)Math.Round(logical.Width * scale),
                (int)Math.Round(logical.Height * scale));
        }

        private static Size GetSnapshotLogicalSize(MonitorSettings settings, RateSnapshot snapshot, bool credits)
        {
            int count = UsagePanelTools.GetWindowCount(settings, snapshot);
            return OverlayLayout.Create(settings, count, credits,
                MascotImageCache.GetSize(settings.Mascot)).TotalSize;
        }

        public static Size GetSnapshotPixelSize(MonitorSettings settings, RateSnapshot snapshot, bool credits, int dpi)
        {
            Size logical = GetSnapshotLogicalSize(settings, snapshot, credits);
            float scale = GetScale(settings, dpi);
            return new Size((int)Math.Round(logical.Width * scale), (int)Math.Round(logical.Height * scale));
        }

        public static Bitmap CreateBitmap(MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, string status, int dpi)
        {
            return CreateBitmapWithBackdrop(settings, snapshot, credits, status, dpi, false);
        }

        public static Rectangle GetPanelPixelBounds(MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, int dpi)
        {
            OverlayRenderer renderer = CreateRenderer(settings, snapshot, credits, null);
            RectangleF logical = renderer.layout.PanelBounds;
            float scale = GetScale(settings, dpi);
            return Rectangle.FromLTRB((int)Math.Round(logical.Left * scale),
                (int)Math.Round(logical.Top * scale), (int)Math.Round(logical.Right * scale),
                (int)Math.Round(logical.Bottom * scale));
        }

        public static Bitmap CreateBitmapWithBackdrop(MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, string status, int dpi, bool readableFallback)
        {
            return CreateBitmapWithTaskDrawer(settings, snapshot, credits, status, dpi, readableFallback, 0);
        }

        public static Bitmap CreateBitmapWithTaskDrawer(MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, string status, int dpi, bool readableFallback, int drawerPixels)
        {
            drawerPixels = Math.Max(0, drawerPixels);
            OverlayRenderer renderer = CreateRenderer(settings, snapshot, credits, status);
            renderer.readableFallback = readableFallback;
            float scale = GetScale(settings, dpi);
            renderer.panelExtension = drawerPixels / scale;
            Size size = new Size((int)Math.Round(renderer.layout.TotalSize.Width * scale),
                (int)Math.Round(renderer.layout.TotalSize.Height * scale) + drawerPixels);
            var bitmap = new Bitmap(size.Width, size.Height, PixelFormat.Format32bppPArgb);
            try
            {
                using (Graphics graphics = Graphics.FromImage(bitmap))
                {
                    graphics.Clear(Color.Transparent);
                    renderer.PaintTo(graphics, dpi);
                }
                return bitmap;
            }
            catch { bitmap.Dispose(); throw; }
        }

        private bool ShowCreditsBadge
        {
            get { return settings.ShowResetCredits && resetCredits != null && resetCredits.AvailableCount > 0; }
        }

        public static void Paint(Graphics graphics, MonitorSettings settings,
            RateSnapshot snapshot, ResetCreditsInfo credits, string status, int dpi)
        {
            CreateRenderer(settings, snapshot, credits, status).PaintTo(graphics, dpi);
        }

        private static OverlayRenderer CreateRenderer(MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, string status)
        {
            var renderer = new OverlayRenderer();
            renderer.settings = settings;
            renderer.snapshot = snapshot;
            renderer.resetCredits = credits;
            renderer.status = status;
            renderer.countdown = settings.Countdown ?? new CountdownSettings();
            renderer.now = DateTimeOffset.Now;
            renderer.layout = OverlayLayout.Create(settings,
                UsagePanelTools.GetWindowCount(settings, snapshot), renderer.ShowCreditsBadge,
                MascotImageCache.GetSize(settings.Mascot));
            return renderer;
        }

        private void PaintTo(Graphics graphics, int dpi)
        {
            GraphicsState state = graphics.Save();
            try { Draw(graphics, dpi); }
            finally { graphics.Restore(state); }
        }

        private void Draw(Graphics g, int dpi)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            // ClearType assumes an opaque background; grayscale antialiasing
            // also works on the alpha surface used by the desktop compositor.
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            float scale = GetScale(settings, dpi);
            g.ScaleTransform(scale, scale);

            float radius = (float)settings.Style.CornerRadius;
            RectangleF panel = layout.PanelBounds;
            panel.Height += panelExtension;

            // The header remains transparent around the local image. Only the
            // panel below it receives the configured outer background.
            if (layout.HasMascot)
                MascotImageCache.Draw(g, layout.MascotBounds, settings.Mascot);

            Color outer = ColorTools.Parse(settings.Style.Background);
            Color outerEnd = StyleSettings.ResolveColor(settings.Style.BackgroundEnd, settings.Style.Background);
            cardGradientEnd = StyleSettings.ResolveColor(settings.Style.CardBackgroundEnd, settings.Style.CardBackground);
            surfaceHighlight = StyleSettings.ResolveColor(settings.Style.SurfaceHighlight, "#FFFFFF28");
            Color border = ColorTools.Parse(settings.Style.Border);
            Color card = ColorTools.Parse(settings.Style.CardBackground);
            Color text = ColorTools.Parse(settings.Style.Text);
            Color muted = ColorTools.Parse(settings.Style.MutedText);
            Color track = ColorTools.Parse(settings.Style.Track);
            if (readableFallback)
            {
                // Native material can be unavailable in remote sessions, high
                // contrast, or when Windows transparency is disabled. Preserve
                // legibility instead of leaving pale text on a busy desktop.
                outer = GlassThemeValues.EnsureAlpha(outer, 235);
                outerEnd = GlassThemeValues.EnsureAlpha(outerEnd, 235);
                card = GlassThemeValues.EnsureAlpha(card, 230);
                cardGradientEnd = GlassThemeValues.EnsureAlpha(cardGradientEnd, 230);
            }

            using (Brush outerBrush = CreateSurfaceBrush(panel, outer, outerEnd))
            using (var borderPen = new Pen(border, 1f))
            using (GraphicsPath outerPath = DrawingHelpers.RoundRect(
                new RectangleF(panel.X + 0.5f, panel.Y + 0.5f,
                    panel.Width - 1f, panel.Height - 1f),
                radius))
            {
                if (!readableFallback && GlassThemeValues.NormalizeMode(settings.Style.Backdrop) == "acrylic")
                {
                    // Keep the same warm tint with Windows 11 system acrylic
                    // and Windows 10 accent acrylic; never tint the text.
                    using (var tintBrush = new SolidBrush(ColorTools.Parse(settings.Style.BackdropTint)))
                        g.FillPath(tintBrush, outerPath);
                }
                g.FillPath(outerBrush, outerPath);
                g.DrawPath(borderPen, outerPath);
                DrawSurfaceHighlight(g, panel, radius);
            }

            int visible = UsagePanelTools.GetVisibleWindows(settings, snapshot);
            if (snapshot == null)
            {
                DrawStatusCard(g, layout.StatusBounds, card, muted);
            }
            else
            {
                int slot = 0;
                for (int index = 0; index < 2; index++)
                {
                    if ((visible & (1 << index)) == 0) continue;
                    DrawCard(g, layout.UsageBounds[slot], index == 0, card, text, muted, track);
                    slot++;
                }
            }
            if (ShowCreditsBadge)
                DrawCreditsCard(g, layout.CreditsBounds, card, text, muted, track);
            ThemeOrnaments.DrawFrame(g, settings.Style, panel);
        }

        // These static fills reuse the existing bitmap; they allocate no extra
        // image surfaces, timers, captures, or persistent texture caches.
        private static Brush CreateSurfaceBrush(RectangleF bounds, Color top, Color bottom)
        {
            if (top.ToArgb() == bottom.ToArgb()) return new SolidBrush(top);
            return new LinearGradientBrush(bounds, top, bottom, LinearGradientMode.Vertical);
        }

        private void FillCardSurface(Graphics g, RectangleF bounds, float radius, Color top, Color bottom)
        {
            using (Brush brush = CreateSurfaceBrush(bounds, top, bottom))
            using (GraphicsPath path = DrawingHelpers.RoundRect(bounds, radius))
                g.FillPath(brush, path);
            DrawSurfaceHighlight(g, bounds, radius);
        }

        private void DrawSurfaceHighlight(Graphics g, RectangleF bounds, float radius)
        {
            if (surfaceHighlight.A == 0) return;
            float inset = Math.Max(2, Math.Min(radius + 1, bounds.Width / 3));
            if (bounds.Width <= inset * 2 || bounds.Height <= 2) return;
            using (var pen = new Pen(surfaceHighlight, 0.7f))
                g.DrawLine(pen, bounds.Left + inset, bounds.Top + 1.2f,
                    bounds.Right - inset, bounds.Top + 1.2f);
        }

        private void DrawStatusCard(Graphics g, RectangleF bounds, Color card, Color text)
        {
            FillCardSurface(g, bounds, Math.Max(0, (float)settings.Style.CornerRadius - 3f),
                card, cardGradientEnd);
            using (var font = new Font(settings.Style.FontFamily, (float)settings.Style.FontSize,
                FontStyle.Regular, GraphicsUnit.Pixel))
            using (var brush = new SolidBrush(text))
            using (var format = new StringFormat())
            {
                format.Alignment = StringAlignment.Center;
                format.LineAlignment = StringAlignment.Center;
                format.Trimming = StringTrimming.EllipsisCharacter;
                RectangleF content = RectangleF.Inflate(bounds, -7, 0);
                g.DrawString(status ?? I18n.Translate("UsageLoading", settings.Language), font, brush, content, format);
            }
        }

        private void DrawCard(
            Graphics g,
            RectangleF bounds,
            bool primary,
            Color card,
            Color text,
            Color muted,
            Color track)
        {
            float cardRadius = Math.Max(0, (float)settings.Style.CornerRadius - 3f);
            FillCardSurface(g, bounds, cardRadius, card, cardGradientEnd);

            WindowUsage usage = snapshot == null ? null : (primary ? snapshot.Primary : snapshot.Secondary);
            string label = primary ? I18n.Translate("FiveHour", settings.Language) : I18n.Translate("SevenDay", settings.Language);
            double value = usage == null
                ? 0d
                : UsageDisplayTools.GetDisplayedPercent(
                    usage.UsedPercent, settings.UsageDisplay);
            string percent = usage == null ? "--%" :
                UsageDisplayTools.FormatPercent(value);
            string reset = usage == null
                ? I18n.Translate(UsagePanelTools.GetConfirmedWindows(snapshot).HasValue
                    ? "UsageNotProvided" : "UsageLoading", settings.Language)
                : FormatReset(usage.ResetsAt);
            DateTimeOffset deadline;
            if (!primary && countdown.ShowRemaining &&
                CountdownDisplay.TryGetWeeklyDeadline(usage, out deadline))
                reset = CountdownDisplay.FormatRemaining(deadline, now, settings.Language);
            Color deadlineColor = primary ? muted :
                CountdownDisplay.ForWeekly(usage, countdown, muted, now);

            FontFamily family;
            try
            {
                family = new FontFamily(settings.Style.FontFamily);
            }
            catch
            {
                family = SystemFonts.MessageBoxFont.FontFamily;
            }

            float mainFontSize = (float)settings.Style.FontSize;
            float resetFontSize = (float)settings.Style.ResetFontSize;
            using (family)
            using (var mainFont = ThemeTypography.CreateHeading(settings.Style, mainFontSize, FontStyle.Bold))
            using (var resetFont = new Font(family, resetFontSize, FontStyle.Regular, GraphicsUnit.Pixel))
            using (var textBrush = new SolidBrush(text))
            using (var mutedBrush = new SolidBrush(deadlineColor))
            {
                DrawingHelpers.DrawUsageText(
                    g, bounds, label, percent, reset,
                    mainFont, resetFont, textBrush, mutedBrush);
            }

            Color normal = ColorTools.Parse(primary ? settings.Style.Primary : settings.Style.Secondary);
            Color progress = usage == null
                ? normal
                : UsageDisplayTools.GetProgressColor(
                    value,
                    settings.UsageDisplay,
                    normal,
                    ColorTools.Parse(settings.Style.Warning),
                    ColorTools.Parse(settings.Style.Danger));

            RectangleF trackRect = new RectangleF(bounds.X + 7, bounds.Bottom - 4, bounds.Width - 14, 2);
            using (var trackBrush = new SolidBrush(track))
                g.FillRectangle(trackBrush, trackRect);
            using (var progressBrush = new SolidBrush(progress))
                g.FillRectangle(progressBrush,
                    new RectangleF(
                        trackRect.X,
                        trackRect.Y,
                        trackRect.Width * (float)value / 100f,
                        trackRect.Height));
        }

        // Third card: rate-limit reset credits (READ-ONLY display; the app
        // never redeems credits). Shows the available count, the earliest
        // expiry among available credits, and a thin lifetime bar that follows
        // the selected remaining/used display mode and percentage colors.
        // Deadline text has its own warning color; expiry within 3 days still
        // tints the card independently of that text warning.
        private void DrawCreditsCard(
            Graphics g,
            RectangleF bounds,
            Color card,
            Color text,
            Color muted,
            Color track)
        {
            ResetCreditsInfo info = resetCredits;
            if (info == null)
                return;

            float cardRadius = Math.Max(0, (float)settings.Style.CornerRadius - 3f);

            // Card urgency uses absolute time independently of the lifetime bar.
            DateTimeOffset expiryDeadline;
            bool hasExpiry = CountdownDisplay.TryGetCreditsDeadline(info.EarliestExpiry, out expiryDeadline);
            double daysLeft = hasExpiry ? (expiryDeadline - now).TotalDays : 99d;
            Color cardFill = card;
            Color cardEnd = cardGradientEnd;
            if (daysLeft <= 3d)
            {
                Color danger = ColorTools.Parse(settings.Style.Danger);
                cardFill = Color.FromArgb(
                    card.A,
                    Math.Min(255, card.R + 38),
                    (card.G + danger.G) / 2,
                    (card.B + danger.B) / 2);
                cardEnd = Color.FromArgb(
                    cardEnd.A,
                    Math.Min(255, cardEnd.R + 38),
                    (cardEnd.G + danger.G) / 2,
                    (cardEnd.B + danger.B) / 2);
            }

            FillCardSurface(g, bounds, cardRadius, cardFill, cardEnd);

            string count = string.Format(CultureInfo.InvariantCulture,
                I18n.Translate("CreditsBadge", settings.Language),
                info.AvailableCount.ToString(CultureInfo.InvariantCulture));
            string expiry = string.Format(CultureInfo.InvariantCulture,
                I18n.Translate("CreditsExpire", settings.Language),
                info.FormatEarliestExpiry());
            if (countdown.ShowRemaining && hasExpiry)
            {
                string remaining = CountdownDisplay.FormatRemaining(expiryDeadline, now, settings.Language);
                expiry = expiryDeadline <= now ? remaining : string.Format(CultureInfo.InvariantCulture,
                    I18n.Translate("CreditsExpire", settings.Language), remaining);
            }
            Color deadlineColor = CountdownDisplay.ForCredits(info.EarliestExpiry, countdown, muted, now);

            FontFamily family;
            try
            {
                family = new FontFamily(settings.Style.FontFamily);
            }
            catch
            {
                family = SystemFonts.MessageBoxFont.FontFamily;
            }

            float mainFontSize = (float)settings.Style.FontSize;
            float resetFontSize = (float)settings.Style.ResetFontSize;
            using (family)
            using (var mainFont = ThemeTypography.CreateHeading(settings.Style, mainFontSize, FontStyle.Bold))
            using (var smallFont = new Font(family, resetFontSize, FontStyle.Regular, GraphicsUnit.Pixel))
            using (var textBrush = new SolidBrush(text))
            using (var expiryBrush = new SolidBrush(deadlineColor))
            {
                DrawingHelpers.DrawCreditsText(
                    g, bounds, count, expiry, mainFont, smallFont, textBrush, expiryBrush);
            }

            RectangleF trackRect = new RectangleF(bounds.X + 7, bounds.Bottom - 4, bounds.Width - 14, 2);
            using (var trackBrush = new SolidBrush(track))
                g.FillRectangle(trackBrush, trackRect);
            DateTimeOffset grantedAt = default(DateTimeOffset);
            bool knownLifetime = hasExpiry &&
                CountdownDisplay.TryGetCreditsDeadline(info.EarliestGranted, out grantedAt) &&
                expiryDeadline > grantedAt;
            double elapsedFraction = knownLifetime
                ? Math.Max(0d, Math.Min(1d, (now - grantedAt).TotalSeconds /
                    (expiryDeadline - grantedAt).TotalSeconds))
                : 0d;
            double fraction = knownLifetime
                ? UsageDisplayTools.GetDisplayedPercent(elapsedFraction * 100d, settings.UsageDisplay) / 100d
                : 0d;
            if (fraction > 0d)
            {
                Color progress = UsageDisplayTools.GetProgressColor(
                    fraction * 100d, settings.UsageDisplay, muted,
                    ColorTools.Parse(settings.Style.Warning), ColorTools.Parse(settings.Style.Danger));
                using (var progressBrush = new SolidBrush(progress))
                    g.FillRectangle(progressBrush,
                        new RectangleF(
                            trackRect.X,
                            trackRect.Y,
                            trackRect.Width * (float)Math.Min(1d, fraction),
                            trackRect.Height));
            }
        }

        private string FormatReset(long? unixSeconds)
        {
            if (!unixSeconds.HasValue)
                return "--";
            try
            {
                DateTime local = DateTimeOffset.FromUnixTimeSeconds(unixSeconds.Value).LocalDateTime;
                return I18n.FormatDate(local, settings.Language);
            }
            catch (ArgumentOutOfRangeException) { return "--"; }
        }
    }

    internal static class LayeredWindowSurface
    {
        [StructLayout(LayoutKind.Sequential)] private struct Point { public int X, Y; }
        [StructLayout(LayoutKind.Sequential)] private struct Size { public int Width, Height; }
        [StructLayout(LayoutKind.Sequential, Pack = 1)] private struct Blend
        {
            public byte Operation, Flags, Opacity, AlphaFormat;
        }
        [StructLayout(LayoutKind.Sequential)] private struct BitmapInfo
        {
            public uint HeaderSize;
            public int Width, Height;
            public ushort Planes, BitCount;
            public uint Compression, ImageSize;
            public int XPixelsPerMeter, YPixelsPerMeter;
            public uint ColorsUsed, ColorsImportant;
            public uint Color;
        }

        [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr window);
        [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr window, IntPtr dc);
        [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(IntPtr window, int index);
        [DllImport("user32.dll", EntryPoint = "SetWindowLongW", SetLastError = true)] private static extern int SetWindowLong(IntPtr window, int index, int value);
        [DllImport("user32.dll")] private static extern bool GetLayeredWindowAttributes(
            IntPtr window, out uint colorKey, out byte alpha, out uint flags);
        [DllImport("gdi32.dll", SetLastError = true)] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
        [DllImport("gdi32.dll", SetLastError = true)] private static extern IntPtr CreateDIBSection(
            IntPtr dc, ref BitmapInfo info, uint usage, out IntPtr bits, IntPtr section, uint offset);
        [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc, IntPtr value);
        [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr value);
        [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
        [DllImport("user32.dll", SetLastError = true)] private static extern bool UpdateLayeredWindow(
            IntPtr window, IntPtr destinationDc, IntPtr destination, ref Size size,
            IntPtr sourceDc, ref Point source, uint colorKey, ref Blend blend, uint flags);
        [DllImport("user32.dll", EntryPoint = "UpdateLayeredWindow", SetLastError = true)]
        private static extern bool UpdateLayeredWindowAt(
            IntPtr window, IntPtr destinationDc, ref Point destination, ref Size size,
            IntPtr sourceDc, ref Point source, uint colorKey, ref Blend blend, uint flags);

        public static void Present(IntPtr window, Bitmap bitmap, double opacity)
        {
            PresentCore(window, bitmap, opacity, null);
        }

        public static void PresentAt(IntPtr window, Bitmap bitmap, double opacity, System.Drawing.Point location)
        {
            PresentCore(window, bitmap, opacity, location);
        }

        private static void PresentCore(IntPtr window, Bitmap bitmap, double opacity, System.Drawing.Point? location)
        {
            // WinForms can clear its own layering style when Opacity is 1,
            // notably after handle creation. Restore our per-pixel surface.
            const int layered = 0x80000;
            int style = GetWindowLong(window, -20);
            uint colorKey, flags;
            byte alpha;
            bool uniformAlpha = GetLayeredWindowAttributes(window, out colorKey, out alpha, out flags);
            if (uniformAlpha)
                SetWindowLong(window, -20, style & ~layered);
            if (uniformAlpha || (style & layered) == 0)
                SetWindowLong(window, -20, style | layered);
            IntPtr screenDc = GetDC(IntPtr.Zero);
            IntPtr memoryDc = IntPtr.Zero, dib = IntPtr.Zero, previous = IntPtr.Zero;
            try
            {
                memoryDc = CreateCompatibleDC(screenDc);
                if (memoryDc == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
                // A top-down DIB preserves the premultiplied BGRA bytes,
                // including partial alpha along the antialiased outer edge.
                var info = new BitmapInfo { HeaderSize = 40, Width = bitmap.Width,
                    Height = -bitmap.Height, Planes = 1, BitCount = 32 };
                IntPtr bits;
                dib = CreateDIBSection(screenDc, ref info, 0, out bits, IntPtr.Zero, 0);
                if (dib == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
                BitmapData data = bitmap.LockBits(new Rectangle(0, 0, bitmap.Width, bitmap.Height),
                    ImageLockMode.ReadOnly, PixelFormat.Format32bppPArgb);
                try
                {
                    int rowSize = bitmap.Width * 4;
                    var row = new byte[rowSize];
                    for (int y = 0; y < bitmap.Height; y++)
                    {
                        Marshal.Copy(IntPtr.Add(data.Scan0, y * data.Stride), row, 0, rowSize);
                        Marshal.Copy(row, 0, IntPtr.Add(bits, y * rowSize), rowSize);
                    }
                }
                finally { bitmap.UnlockBits(data); }
                previous = SelectObject(memoryDc, dib);
                var size = new Size { Width = bitmap.Width, Height = bitmap.Height };
                var source = new Point();
                var blend = new Blend { Opacity = (byte)Math.Round(opacity * 255d), AlphaFormat = 1 };
                // Opacity is combined with per-pixel alpha here. Form.Opacity
                // uses SetLayeredWindowAttributes, which conflicts with this API.
                bool updated;
                if (location.HasValue)
                {
                    var destination = new Point { X = location.Value.X, Y = location.Value.Y };
                    updated = UpdateLayeredWindowAt(window, screenDc, ref destination, ref size,
                        memoryDc, ref source, 0, ref blend, 2);
                }
                else updated = UpdateLayeredWindow(window, screenDc, IntPtr.Zero, ref size,
                    memoryDc, ref source, 0, ref blend, 2);
                if (!updated)
                    throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            finally
            {
                if (previous != IntPtr.Zero) SelectObject(memoryDc, previous);
                if (dib != IntPtr.Zero) DeleteObject(dib);
                if (memoryDc != IntPtr.Zero) DeleteDC(memoryDc);
                if (screenDc != IntPtr.Zero) ReleaseDC(IntPtr.Zero, screenDc);
            }
        }
    }
}

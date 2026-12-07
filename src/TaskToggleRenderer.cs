using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;

namespace CodexRateMonitorNative
{
    internal static class TaskToggleRenderer
    {
        private static RectangleF LogicalBounds(MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits)
        {
            bool showCredits = settings.ShowResetCredits && credits != null && credits.AvailableCount > 0;
            return OverlayLayout.Create(settings, UsagePanelTools.GetWindowCount(settings, snapshot),
                showCredits, MascotImageCache.GetSize(settings.Mascot)).TaskToggleBounds;
        }

        public static Rectangle PixelBounds(MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, int dpi)
        {
            RectangleF logical = LogicalBounds(settings, snapshot, credits);
            if (logical.IsEmpty) return Rectangle.Empty;
            float scale = OverlayRenderer.GetScale(settings, dpi);
            return Rectangle.Round(new RectangleF(logical.X * scale, logical.Y * scale,
                logical.Width * scale, logical.Height * scale));
        }

        public static void Paint(Graphics graphics, MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, int dpi, string summary, bool expanded)
        {
            RectangleF bounds = LogicalBounds(settings, snapshot, credits);
            if (bounds.IsEmpty) return;
            GraphicsState saved = graphics.Save();
            try
            {
                float scale = OverlayRenderer.GetScale(settings, dpi);
                graphics.ScaleTransform(scale, scale);
                graphics.SmoothingMode = SmoothingMode.AntiAlias;
                graphics.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                Color text = ColorTools.Parse(settings.Style.Text);
                Color muted = ColorTools.Parse(settings.Style.MutedText);
                using (var divider = new Pen(Color.FromArgb(65, muted), 1))
                    graphics.DrawLine(divider, bounds.Left + 8, bounds.Top + 1,
                        bounds.Right - 8, bounds.Top + 1);
                float fontSize = (float)Math.Max(10, Math.Min(13, settings.Style.ResetFontSize));
                using (var font = new Font(settings.Style.FontFamily, fontSize, FontStyle.Regular, GraphicsUnit.Pixel))
                using (var brush = new SolidBrush(text))
                using (var format = new StringFormat(StringFormat.GenericDefault))
                {
                    format.LineAlignment = StringAlignment.Center;
                    format.FormatFlags = StringFormatFlags.NoWrap;
                    format.Trimming = StringTrimming.EllipsisCharacter;
                    graphics.DrawString(summary ?? I18n.Translate("TasksMenu", settings.Language), font,
                        brush, new RectangleF(bounds.X + 10, bounds.Y + 2,
                            Math.Max(1, bounds.Width - 40), bounds.Height - 2), format);
                }
                float cx = bounds.Right - 17;
                float cy = bounds.Top + bounds.Height / 2 + 1;
                float direction = expanded ? -1 : 1;
                using (var pen = new Pen(text, 1.6f))
                {
                    pen.StartCap = LineCap.Round;
                    pen.EndCap = LineCap.Round;
                    graphics.DrawLines(pen, new[] {
                        new PointF(cx - 4, cy - direction * 2),
                        new PointF(cx, cy + direction * 2),
                        new PointF(cx + 4, cy - direction * 2)
                    });
                }
            }
            finally { graphics.Restore(saved); }
        }
    }
}

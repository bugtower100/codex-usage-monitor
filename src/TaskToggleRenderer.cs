using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Globalization;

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

        public static Rectangle HideButtonPixelBounds(MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, int dpi)
        {
            RectangleF bounds = LogicalBounds(settings, snapshot, credits);
            if (bounds.IsEmpty) return Rectangle.Empty;
            float scale = OverlayRenderer.GetScale(settings, dpi);
            return Rectangle.Round(new RectangleF((bounds.Right - 30) * scale,
                (bounds.Top + 2) * scale, 26 * scale, (bounds.Height - 4) * scale));
        }

        private static string FitSummary(Graphics graphics, string summary, Font font, StringFormat format, float width)
        {
            summary = (summary ?? "").Replace('\r', ' ').Replace('\n', ' ');
            if (graphics.MeasureString(summary, font, int.MaxValue, format).Width <= width) return summary;
            // Keep an ordinary full token count even when a narrow strip cannot
            // also show its status. Complete details remain in the drawer.
            int separator = summary.LastIndexOf(" · ", StringComparison.Ordinal);
            if (separator >= 0 && summary.EndsWith(" Token", StringComparison.Ordinal))
            {
                string tokens = summary.Substring(separator + 3);
                if (graphics.MeasureString(tokens, font, int.MaxValue, format).Width <= width)
                    return tokens;
            }
            return Ellipsize(graphics, summary, font, format, width);
        }

        private static string Ellipsize(Graphics graphics, string text, Font font, StringFormat format, float width)
        {
            if (width <= 0) return "";
            if (graphics.MeasureString(text, font, int.MaxValue, format).Width <= width) return text;
            if (graphics.MeasureString("…", font, int.MaxValue, format).Width > width) return "";
            int[] elements = StringInfo.ParseCombiningCharacters(text);
            int low = 0, high = elements.Length;
            while (low < high)
            {
                int middle = (low + high + 1) / 2;
                int end = middle == elements.Length ? text.Length : elements[middle];
                if (graphics.MeasureString(text.Substring(0, end) + "…", font, int.MaxValue, format).Width <= width)
                    low = middle;
                else high = middle - 1;
            }
            int count = low == elements.Length ? text.Length : elements[low];
            return text.Substring(0, count).TrimEnd() + "…";
        }

        public static void Paint(Graphics graphics, MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, int dpi, string summary, bool expanded)
        { Paint(graphics, settings, snapshot, credits, dpi, summary, expanded, TaskNoticeKind.None); }

        public static void Paint(Graphics graphics, MonitorSettings settings, RateSnapshot snapshot,
            ResetCreditsInfo credits, int dpi, string summary, bool expanded, TaskNoticeKind noticeKind)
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
                bool hasNotice = noticeKind != TaskNoticeKind.None;
                Color notice = ColorTools.Parse(noticeKind == TaskNoticeKind.Attention
                    ? settings.Style.Warning : settings.Style.Secondary);
                notice = Color.FromArgb(notice.R, notice.G, notice.B);
                if (hasNotice) DrawNoticeMarker(graphics, bounds, notice, noticeKind);
                ThemeOrnaments.DrawDivider(graphics, settings.Style, bounds.Left + 8,
                    bounds.Right - 8, bounds.Top + 1,
                    StyleSettings.ResolveColor(settings.Style.Divider, settings.Style.Border));
                float fontSize = (float)Math.Max(10, Math.Min(hasNotice ? 12 : 13, settings.Style.ResetFontSize));
                using (var font = new Font(settings.Style.FontFamily, fontSize,
                    hasNotice ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel))
                using (var brush = new SolidBrush(hasNotice ? notice : text))
                using (var format = new StringFormat(StringFormat.GenericTypographic))
                {
                    format.LineAlignment = StringAlignment.Center;
                    format.FormatFlags = StringFormatFlags.NoWrap;
                    var textBounds = new RectangleF(bounds.X + (hasNotice ? 29 : 10), bounds.Y + 2,
                        Math.Max(1, bounds.Width - (hasNotice ? 91 : 72)), bounds.Height - 2);
                    string message = summary ?? I18n.Translate("TasksMenu", settings.Language);
                    // An actionable notice must retain its state even in a
                    // narrow overlay. Ordinary summaries may prefer the count.
                    string fitted = hasNotice ? Ellipsize(graphics, message, font, format, textBounds.Width)
                        : FitSummary(graphics, message, font, format, textBounds.Width);
                    GraphicsState textState = graphics.Save();
                    try
                    {
                        graphics.SetClip(textBounds, CombineMode.Intersect);
                        graphics.DrawString(fitted, font, brush, textBounds, format);
                    }
                    finally { graphics.Restore(textState); }
                }
                float cx = bounds.Right - 46;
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
                    float hideX = bounds.Right - 17;
                    graphics.DrawLine(pen, hideX - 4, cy, hideX + 4, cy);
                }
                using (var separator = new Pen(StyleSettings.ResolveColor(settings.Style.Divider, settings.Style.Border), 1))
                    graphics.DrawLine(separator, bounds.Right - 32, bounds.Top + 7,
                        bounds.Right - 32, bounds.Bottom - 5);
            }
            finally { graphics.Restore(saved); }
        }
        private static void DrawNoticeMarker(Graphics graphics, RectangleF bounds, Color color, TaskNoticeKind kind)
        {
            var stripe = new RectangleF(bounds.Left + 5, bounds.Top + 3,
                Math.Max(1, bounds.Width - 64), Math.Max(1, bounds.Height - 5));
            using (var fill = new SolidBrush(Color.FromArgb(22, color)))
            using (GraphicsPath path = DrawingHelpers.RoundRect(stripe, 5))
                graphics.FillPath(fill, path);
            using (var pen = new Pen(color, 1.5f))
            {
                pen.StartCap = LineCap.Round; pen.EndCap = LineCap.Round;
                graphics.DrawLine(pen, stripe.Left, stripe.Top + 3, stripe.Left, stripe.Bottom - 3);
                float x = bounds.Left + 17;
                float y = bounds.Top + bounds.Height / 2 + 1;
                if (kind == TaskNoticeKind.Attention)
                {
                    graphics.DrawEllipse(pen, x - 6, y - 6, 12, 12);
                    graphics.DrawLine(pen, x, y - 3, x, y + 0.5f);
                    using (var dot = new SolidBrush(color)) graphics.FillEllipse(dot, x - 0.8f, y + 2.5f, 1.6f, 1.6f);
                }
                else
                    graphics.DrawLines(pen, new[] { new PointF(x - 4, y), new PointF(x - 1, y + 3), new PointF(x + 5, y - 4) });
            }
        }
    }
}

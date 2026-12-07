using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Globalization;

namespace CodexRateMonitorNative
{
    // Presentation data only: monitoring, formatting and refresh scheduling
    // belong to MonitorContext. The drawer does not own a window or a timer.
    internal sealed class TaskDrawerView
    {
        public string CurrentTitle { get; set; }
        public string CurrentStatus { get; set; }
        public string CurrentTokens { get; set; }
        public string WeekTokens { get; set; }
        public string MonthTokens { get; set; }
        public string MaxTokens { get; set; }
        public string StatisticsNote { get; set; }
        public List<TaskDrawerRow> Recent { get; set; }

        public TaskDrawerView() { Recent = new List<TaskDrawerRow>(); }
    }

    internal sealed class TaskDrawerRow
    {
        public string Title { get; set; }
        public string Tokens { get; set; }
    }

    internal static class TaskDrawerRenderer
    {
        private const int MaximumRecent = 5;
        private const float CurrentHeight = 66;
        private const float RecentRowHeight = 24;
        private const float StatisticsHeight = 56;

        public static int GetLogicalHeight(TaskDrawerView view)
        {
            // 4 top + current + 6 gap + 16 heading + rows + 6 gap +
            // statistics + optional 18px note + 8 bottom. At most 300px.
            return 162 + Math.Max(1, RecentCount(view)) * 24 +
                (view != null && !string.IsNullOrWhiteSpace(view.StatisticsNote) ? 18 : 0);
        }

        private static int RecentCount(TaskDrawerView view)
        {
            if (view == null || view.Recent == null) return 0;
            int count = 0;
            foreach (TaskDrawerRow row in view.Recent)
                if (row != null && ++count == MaximumRecent) break;
            return count;
        }

        // Graphics is the main overlay's unscaled bitmap surface. Bounds and
        // scrollOffset use 96-DPI logical pixels; scale is applied exactly once.
        public static void Paint(Graphics graphics, MonitorSettings settings, TaskDrawerView view,
            RectangleF logicalBounds, float scale, float scrollOffset)
        {
            if (graphics == null) throw new ArgumentNullException("graphics");
            if (settings == null) throw new ArgumentNullException("settings");
            if (logicalBounds.Width <= 0 || logicalBounds.Height <= 0 ||
                float.IsNaN(scale) || float.IsInfinity(scale) || scale <= 0) return;
            if (float.IsNaN(scrollOffset) || float.IsInfinity(scrollOffset)) scrollOffset = 0;
            scrollOffset = Math.Max(0, Math.Min(scrollOffset,
                Math.Max(0, GetLogicalHeight(view) - logicalBounds.Height)));
            view = view ?? new TaskDrawerView();
            StyleSettings style = settings.Style ?? new StyleSettings();
            var palette = new DrawerPalette(style);
            GraphicsState saved = graphics.Save();
            try
            {
                graphics.ScaleTransform(scale, scale);
                graphics.SetClip(logicalBounds, CombineMode.Intersect);
                graphics.SmoothingMode = SmoothingMode.AntiAlias;
                graphics.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                float padding = Math.Min(8, logicalBounds.Width / 12);
                float left = logicalBounds.Left + padding;
                float width = Math.Max(1, logicalBounds.Width - padding * 2);
                float top = logicalBounds.Top + 4 - scrollOffset;
                using (Font label = CreateFont(style, 10, FontStyle.Regular))
                using (Font title = CreateFont(style, 12, FontStyle.Regular))
                using (Font rowFont = CreateFont(style, 11.5f, FontStyle.Regular))
                using (Font noteFont = CreateFont(style, 9.5f, FontStyle.Regular))
                {
                    DrawCurrent(graphics, settings, view, palette, label, title,
                        new RectangleF(left, top, width, CurrentHeight));
                    top += CurrentHeight + 6;
                    DrawText(graphics, T("TaskDrawerRecent", settings), label, palette.Muted,
                        new RectangleF(left + 3, top, width * 0.65f, 16), false, false);
                    DrawText(graphics, "Token", label, palette.Muted,
                        new RectangleF(left + width * 0.65f, top, width * 0.35f - 3, 16), true, false);
                    top += 16;
                    int drawn = 0;
                    if (view.Recent != null)
                    {
                        foreach (TaskDrawerRow row in view.Recent)
                        {
                            if (row == null) continue;
                            DrawRecent(graphics, settings, row, palette, rowFont,
                                new RectangleF(left, top, width, RecentRowHeight), drawn);
                            top += RecentRowHeight;
                            if (++drawn == MaximumRecent) break;
                        }
                    }
                    if (drawn == 0)
                    {
                        DrawText(graphics, T("TaskDrawerRecentEmpty", settings), rowFont, palette.Muted,
                            new RectangleF(left + 4, top, width - 8, RecentRowHeight), false, false);
                        top += RecentRowHeight;
                    }
                    top += 6;
                    DrawStatistics(graphics, settings, view, palette, label,
                        new RectangleF(left, top, width, StatisticsHeight));
                    top += StatisticsHeight;
                    if (!string.IsNullOrWhiteSpace(view.StatisticsNote))
                        DrawText(graphics, view.StatisticsNote, noteFont, palette.Muted,
                            new RectangleF(left + 2, top + 3, width - 4, 15), false, false);
                }
            }
            finally { graphics.Restore(saved); }
        }

        private static void DrawCurrent(Graphics graphics, MonitorSettings settings, TaskDrawerView view,
            DrawerPalette palette, Font label, Font title, RectangleF bounds)
        {
            using (GraphicsPath path = Rounded(bounds, 7))
            using (var fill = new LinearGradientBrush(bounds, Color.FromArgb(220, palette.Light),
                Color.FromArgb(184, palette.Card), LinearGradientMode.Vertical))
            using (var border = new Pen(Color.FromArgb(65, palette.Primary), 0.7f))
            {
                graphics.FillPath(fill, path);
                graphics.DrawPath(border, path);
            }
            float left = bounds.Left + 8;
            float inner = Math.Max(1, bounds.Width - 16);
            float numberWidth = inner * 0.48f;
            float numberLeft = left + inner - numberWidth;
            DrawText(graphics, T("TaskDrawerCurrent", settings), label, palette.Muted,
                new RectangleF(left, bounds.Top + 6, inner * 0.47f, 15), false, false);
            DrawText(graphics, view.CurrentStatus, label, palette.Primary,
                new RectangleF(left + inner * 0.47f, bounds.Top + 6, inner * 0.53f, 15), true, false);
            string current = string.IsNullOrWhiteSpace(view.CurrentTitle)
                ? T("TaskDrawerIdle", settings) : view.CurrentTitle;
            DrawText(graphics, current, title, palette.Text,
                new RectangleF(left, bounds.Top + 25, Math.Max(1, inner - numberWidth - 6), 36), false, true);
            DrawValue(graphics, settings.Style, view.CurrentTokens, palette.Primary,
                new RectangleF(numberLeft, bounds.Top + 23, numberWidth, 28), 17, 2);
            DrawText(graphics, T("TaskDrawerTurnTokens", settings), label, palette.Muted,
                new RectangleF(numberLeft, bounds.Top + 51, numberWidth, 12), true, false);
        }

        private static void DrawRecent(Graphics graphics, MonitorSettings settings, TaskDrawerRow row,
            DrawerPalette palette, Font font, RectangleF bounds, int index)
        {
            if ((index & 1) == 0)
                using (var brush = new SolidBrush(Color.FromArgb(22, palette.Primary)))
                    graphics.FillRectangle(brush, bounds);
            float inner = Math.Max(1, bounds.Width - 8);
            float numberWidth = inner * 0.45f;
            DrawText(graphics, string.IsNullOrWhiteSpace(row.Title) ? T("TaskUntitled", settings) : row.Title,
                font, palette.Text, new RectangleF(bounds.Left + 4, bounds.Top,
                    Math.Max(1, inner - numberWidth - 6), bounds.Height), false, false);
            DrawValue(graphics, settings.Style, row.Tokens, palette.Text,
                new RectangleF(bounds.Right - 4 - numberWidth, bounds.Top, numberWidth, bounds.Height), 11.5f, 2);
        }

        private static void DrawStatistics(Graphics graphics, MonitorSettings settings, TaskDrawerView view,
            DrawerPalette palette, Font label, RectangleF bounds)
        {
            using (GraphicsPath path = Rounded(bounds, 6))
            using (var brush = new SolidBrush(Color.FromArgb(120, palette.Card)))
                graphics.FillPath(brush, path);
            string[] labels = { "TaskDrawerWeek", "TaskDrawerMonth", "TaskDrawerMaximum" };
            string[] values = { view.WeekTokens, view.MonthTokens, view.MaxTokens };
            float columnWidth = bounds.Width / 3;
            for (int index = 0; index < 3; index++)
            {
                float left = bounds.Left + columnWidth * index;
                if (index > 0)
                    using (var pen = new Pen(Color.FromArgb(45, palette.Muted), 0.6f))
                        graphics.DrawLine(pen, left, bounds.Top + 8, left, bounds.Bottom - 8);
                DrawText(graphics, T(labels[index], settings), label, palette.Muted,
                    new RectangleF(left + 4, bounds.Top + 4, Math.Max(1, columnWidth - 8), 14), false, false);
                DrawValue(graphics, settings.Style, values[index], palette.Text,
                    new RectangleF(left + 4, bounds.Top + 18, Math.Max(1, columnWidth - 8), 35), 14, 3);
            }
        }

        // Values remain complete, including their thousands separators. Only
        // task titles and descriptive labels may use an ellipsis.
        private static void DrawValue(Graphics graphics, StyleSettings style, string value, Color color,
            RectangleF bounds, float maximumSize, int maximumLines)
        {
            value = string.IsNullOrWhiteSpace(value) ? "—" : value.Trim();
            using (var format = new StringFormat(StringFormat.GenericTypographic))
            using (var brush = new SolidBrush(color))
            {
                format.Alignment = StringAlignment.Far;
                format.LineAlignment = StringAlignment.Center;
                format.FormatFlags = StringFormatFlags.NoWrap;
                for (float size = maximumSize; size >= 8.5f; size -= 0.5f)
                {
                    using (Font font = CreateFont(style, size, FontStyle.Bold))
                    {
                        if (graphics.MeasureString(value, font, int.MaxValue, format).Width > bounds.Width ||
                            font.GetHeight(graphics) > bounds.Height) continue;
                        graphics.DrawString(value, font, brush, bounds, format);
                        return;
                    }
                }
                for (float size = 9; size >= 5; size -= 0.25f)
                {
                    using (Font font = CreateFont(style, size, FontStyle.Bold))
                    {
                        List<string> lines = WrapValue(graphics, value, font, format, bounds.Width);
                        float lineHeight = font.GetHeight(graphics);
                        if (lines.Count > maximumLines || lineHeight * lines.Count > bounds.Height) continue;
                        float top = bounds.Top + (bounds.Height - lineHeight * lines.Count) / 2;
                        foreach (string line in lines)
                        {
                            graphics.DrawString(line, font, brush,
                                new RectangleF(bounds.Left, top, bounds.Width, lineHeight), format);
                            top += lineHeight;
                        }
                        return;
                    }
                }
            }
        }

        private static List<string> WrapValue(Graphics graphics, string value, Font font,
            StringFormat format, float width)
        {
            var lines = new List<string>();
            for (int start = 0; start < value.Length;)
            {
                int end = start + 1;
                while (end < value.Length && graphics.MeasureString(value.Substring(start, end - start + 1),
                    font, int.MaxValue, format).Width <= width) end++;
                if (end < value.Length)
                {
                    int comma = value.LastIndexOf(',', end - 1, end - start);
                    if (comma >= start) end = comma + 1;
                }
                lines.Add(value.Substring(start, end - start));
                start = end;
            }
            return lines;
        }

        private static void DrawText(Graphics graphics, string text, Font font, Color color,
            RectangleF bounds, bool right, bool twoLines)
        {
            if (bounds.Width <= 0 || bounds.Height <= 0 || string.IsNullOrEmpty(text)) return;
            text = text.Replace('\r', ' ').Replace('\n', ' ').Trim();
            GraphicsState saved = graphics.Save();
            try
            {
                graphics.SetClip(bounds, CombineMode.Intersect);
                using (var format = new StringFormat(StringFormat.GenericTypographic))
                using (var brush = new SolidBrush(color))
                {
                    format.Alignment = right ? StringAlignment.Far : StringAlignment.Near;
                    format.FormatFlags = StringFormatFlags.NoWrap;
                    float lineHeight = font.GetHeight(graphics);
                    int lines = twoLines && bounds.Height >= lineHeight * 2 ? 2 : 1;
                    float top = twoLines ? bounds.Top : bounds.Top + (bounds.Height - lineHeight) / 2;
                    for (int line = 0; line < lines && text.Length > 0; line++)
                    {
                        int fit = FitCharacters(graphics, text, font, format, bounds.Width);
                        bool last = line == lines - 1;
                        string visible;
                        if (fit == text.Length) { visible = text; text = ""; }
                        else if (last)
                        {
                            float ellipsis = graphics.MeasureString("…", font, int.MaxValue, format).Width;
                            fit = FitCharacters(graphics, text, font, format, bounds.Width - ellipsis);
                            visible = text.Substring(0, fit).TrimEnd() + "…";
                            text = "";
                        }
                        else
                        {
                            int space = fit > 0 ? text.LastIndexOf(' ', fit - 1, fit) : -1;
                            if (space >= fit / 2 && space > 0) fit = space;
                            visible = text.Substring(0, fit).TrimEnd();
                            text = text.Substring(fit).TrimStart();
                        }
                        graphics.DrawString(visible, font, brush,
                            new RectangleF(bounds.Left, top, bounds.Width, lineHeight), format);
                        top += lineHeight;
                    }
                }
            }
            finally { graphics.Restore(saved); }
        }

        private static int FitCharacters(Graphics graphics, string text, Font font, StringFormat format, float width)
        {
            if (width <= 0) return 0;
            if (graphics.MeasureString(text, font, int.MaxValue, format).Width <= width) return text.Length;
            int[] elements = StringInfo.ParseCombiningCharacters(text);
            int low = 0, high = elements.Length;
            while (low < high)
            {
                int middle = (low + high + 1) / 2;
                int end = middle == elements.Length ? text.Length : elements[middle];
                if (graphics.MeasureString(text.Substring(0, end), font, int.MaxValue, format).Width <= width)
                    low = middle;
                else high = middle - 1;
            }
            return low == elements.Length ? text.Length : elements[low];
        }

        private static string T(string key, MonitorSettings settings) { return I18n.Translate(key, settings.Language); }

        private static Font CreateFont(StyleSettings style, float size, FontStyle weight)
        {
            try { return new Font(style == null ? "Segoe UI" : style.FontFamily, size, weight, GraphicsUnit.Pixel); }
            catch (ArgumentException) { return new Font(FontFamily.GenericSansSerif, size, weight, GraphicsUnit.Pixel); }
        }

        private static GraphicsPath Rounded(RectangleF bounds, float radius)
        {
            var path = new GraphicsPath();
            float diameter = Math.Max(0.1f, Math.Min(radius * 2, Math.Min(bounds.Width, bounds.Height)));
            path.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
            path.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
            path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
            path.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
            path.CloseFigure();
            return path;
        }

        private sealed class DrawerPalette
        {
            public readonly Color Text, Muted, Primary, Card, Light;
            public DrawerPalette(StyleSettings style)
            {
                Color background = Solid(ColorTools.Parse(style.Background));
                Color card = ColorTools.Parse(style.CardBackground);
                Text = Solid(ColorTools.Parse(style.Text));
                Muted = Solid(ColorTools.Parse(style.MutedText));
                Primary = Solid(ColorTools.Parse(style.Primary));
                Card = Mix(background, card, Math.Max(0.45, card.A / 255d));
                Light = Mix(Card, Text.GetBrightness() < 0.5f ? Color.White : Color.Black, 0.07);
            }
            private static Color Solid(Color color) { return Color.FromArgb(color.R, color.G, color.B); }
            private static Color Mix(Color left, Color right, double amount)
            {
                return Color.FromArgb((int)Math.Round(left.R * (1 - amount) + right.R * amount),
                    (int)Math.Round(left.G * (1 - amount) + right.G * amount),
                    (int)Math.Round(left.B * (1 - amount) + right.B * amount));
            }
        }
    }
}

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
        public string CurrentProject { get; set; }
        public string CurrentTitle { get; set; }
        public string CurrentStatus { get; set; }
        public string CurrentTokens { get; set; }
        public string WeekTokens { get; set; }
        public string MonthTokens { get; set; }
        public string MaxTokens { get; set; }
        public string MaxTaskTitle { get; set; }
        public string StatisticsNote { get; set; }
        public List<TaskDrawerRow> Recent { get; set; }

        public TaskDrawerView() { Recent = new List<TaskDrawerRow>(); }
    }

    internal sealed class TaskDrawerRow
    {
        public string Project { get; set; }
        public string Title { get; set; }
        public string Tokens { get; set; }
    }

    internal static class TaskDrawerRenderer
    {
        private const int MaximumRecent = 5;
        private const float CurrentHeight = 66;
        private const float ProjectRowHeight = 44;
        private const float PlainRowHeight = 28;
        private const float StatisticsToggleHeight = 26;
        private const float StatisticsHeight = 56;
        private const float MaximumTitleHeight = 44;

        public static int GetLogicalHeight(TaskDrawerView view)
        { return GetLogicalHeight(view, false); }

        public static int GetLogicalHeight(TaskDrawerView view, bool statisticsExpanded)
        {
            // Only five conversations are ever measured or painted. Statistics
            // are absent from the normal height, not merely covered by a card.
            float height = 4 + CurrentHeight + 6 + 16 + RecentHeight(view) +
                6 + StatisticsToggleHeight + 8;
            if (statisticsExpanded)
                height += 4 + StatisticsHeight + 4 + MaximumTitleHeight +
                    (view != null && !string.IsNullOrWhiteSpace(view.StatisticsNote) ? 18 : 0);
            return (int)Math.Ceiling(height);
        }

        private static float RecentHeight(TaskDrawerView view)
        {
            int count = 0;
            float height = 0;
            if (view != null && view.Recent != null)
                foreach (TaskDrawerRow row in view.Recent)
                {
                    if (row == null) continue;
                    height += RowHeight(row);
                    if (++count == MaximumRecent) break;
                }
            return count == 0 ? PlainRowHeight : height;
        }

        private static float RowHeight(TaskDrawerRow row)
        { return row != null && !string.IsNullOrWhiteSpace(row.Project) ? ProjectRowHeight : PlainRowHeight; }

        // Both painting and the overlay's mouse handling use this logical-pixel
        // rectangle. Intersecting it with the viewport keeps scrolled controls
        // from accepting clicks over the quota cards or outside the window.
        public static RectangleF GetStatisticsToggleBounds(TaskDrawerView view,
            RectangleF logicalBounds, float scrollOffset)
        {
            if (logicalBounds.Width <= 0 || logicalBounds.Height <= 0) return RectangleF.Empty;
            if (float.IsNaN(scrollOffset) || float.IsInfinity(scrollOffset)) scrollOffset = 0;
            float padding = Math.Min(8, logicalBounds.Width / 12);
            var bounds = new RectangleF(logicalBounds.Left + padding,
                logicalBounds.Top + 4 + CurrentHeight + 6 + 16 + RecentHeight(view) + 6 - Math.Max(0, scrollOffset),
                Math.Max(1, logicalBounds.Width - padding * 2), StatisticsToggleHeight);
            return RectangleF.Intersect(bounds, logicalBounds);
        }

        public static void Paint(Graphics graphics, MonitorSettings settings, TaskDrawerView view,
            RectangleF logicalBounds, float scale, float scrollOffset)
        { Paint(graphics, settings, view, logicalBounds, scale, scrollOffset, false); }

        // Graphics is the main overlay's unscaled bitmap surface. Bounds and
        // scrollOffset use 96-DPI logical pixels; scale is applied exactly once.
        public static void Paint(Graphics graphics, MonitorSettings settings, TaskDrawerView view,
            RectangleF logicalBounds, float scale, float scrollOffset, bool statisticsExpanded)
        {
            if (graphics == null) throw new ArgumentNullException("graphics");
            if (settings == null) throw new ArgumentNullException("settings");
            if (logicalBounds.Width <= 0 || logicalBounds.Height <= 0 ||
                float.IsNaN(scale) || float.IsInfinity(scale) || scale <= 0) return;
            if (float.IsNaN(scrollOffset) || float.IsInfinity(scrollOffset)) scrollOffset = 0;
            scrollOffset = Math.Max(0, Math.Min(scrollOffset,
                Math.Max(0, GetLogicalHeight(view, statisticsExpanded) - logicalBounds.Height)));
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
                using (Font project = CreateFont(style, 13.5f, FontStyle.Bold))
                using (Font title = CreateFont(style, 11.5f, FontStyle.Regular))
                using (Font noteFont = CreateFont(style, 9.5f, FontStyle.Regular))
                {
                    DrawCurrent(graphics, settings, view, palette, label, project, title,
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
                            float rowHeight = RowHeight(row);
                            DrawRecent(graphics, settings, row, palette, project, title,
                                new RectangleF(left, top, width, rowHeight), drawn);
                            top += rowHeight;
                            if (++drawn == MaximumRecent) break;
                        }
                    }
                    if (drawn == 0)
                    {
                        DrawText(graphics, T("TaskDrawerRecentEmpty", settings), title, palette.Muted,
                            new RectangleF(left + 4, top, width - 8, PlainRowHeight), false, false);
                        top += PlainRowHeight;
                    }
                    top += 6;
                    DrawStatisticsToggle(graphics, settings, palette, title,
                        new RectangleF(left, top, width, StatisticsToggleHeight), statisticsExpanded);
                    top += StatisticsToggleHeight;
                    if (statisticsExpanded)
                    {
                        top += 4;
                        DrawStatistics(graphics, settings, view, palette, label,
                            new RectangleF(left, top, width, StatisticsHeight));
                        top += StatisticsHeight + 4;
                        DrawText(graphics, T("TaskDrawerMaximumConversation", settings), label, palette.Muted,
                            new RectangleF(left + 4, top, width - 8, 14), false, false);
                        DrawText(graphics, string.IsNullOrWhiteSpace(view.MaxTaskTitle) ?
                            T("TaskDrawerMaximumUnavailable", settings) : view.MaxTaskTitle,
                            title, palette.Text, new RectangleF(left + 4, top + 14, width - 8, 30), false, true);
                        top += MaximumTitleHeight;
                        if (!string.IsNullOrWhiteSpace(view.StatisticsNote))
                            DrawText(graphics, view.StatisticsNote, noteFont, palette.Muted,
                                new RectangleF(left + 2, top + 3, width - 4, 15), false, false);
                    }
                }
            }
            finally { graphics.Restore(saved); }
        }

        private static void DrawCurrent(Graphics graphics, MonitorSettings settings, TaskDrawerView view,
            DrawerPalette palette, Font label, Font project, Font title, RectangleF bounds)
        {
            using (GraphicsPath path = Rounded(bounds, 7))
            using (var fill = new SolidBrush(palette.Card))
            using (var border = new Pen(palette.Divider, 0.7f))
            {
                graphics.FillPath(fill, path);
                graphics.DrawPath(border, path);
            }
            using (var highlight = new Pen(palette.Highlight, 0.7f))
                graphics.DrawLine(highlight, bounds.Left + 8, bounds.Top + 1,
                    bounds.Right - 8, bounds.Top + 1);
            float left = bounds.Left + 8;
            float inner = Math.Max(1, bounds.Width - 16);
            float numberWidth = inner * 0.44f;
            float numberLeft = left + inner - numberWidth;
            DrawText(graphics, T("TaskDrawerCurrent", settings), label, palette.Muted,
                new RectangleF(left, bounds.Top + 5, inner * 0.47f, 15), false, false);
            DrawText(graphics, view.CurrentStatus, label, palette.Primary,
                new RectangleF(left + inner * 0.47f, bounds.Top + 5, inner * 0.53f, 15), true, false);
            string current = string.IsNullOrWhiteSpace(view.CurrentTitle)
                ? T("TaskDrawerIdle", settings) : view.CurrentTitle;
            float textWidth = Math.Max(1, inner - numberWidth - 6);
            if (!string.IsNullOrWhiteSpace(view.CurrentProject))
            {
                DrawText(graphics, view.CurrentProject, project, palette.Text,
                    new RectangleF(left, bounds.Top + 22, textWidth, 20), false, false);
                DrawText(graphics, current, title, palette.Text,
                    new RectangleF(left + 4, bounds.Top + 43, Math.Max(1, textWidth - 4), 17), false, false);
            }
            else
                DrawText(graphics, current, title, palette.Text,
                    new RectangleF(left, bounds.Top + 25, textWidth, 34), false, true);
            DrawValue(graphics, settings.Style, view.CurrentTokens, palette.Token,
                new RectangleF(numberLeft, bounds.Top + 23, numberWidth, 28), 17, 2);
            DrawText(graphics, T("TaskDrawerTurnTokens", settings), label, palette.Muted,
                new RectangleF(numberLeft, bounds.Top + 51, numberWidth, 12), true, false);
        }

        private static void DrawRecent(Graphics graphics, MonitorSettings settings, TaskDrawerRow row,
            DrawerPalette palette, Font project, Font title, RectangleF bounds, int index)
        {
            if ((index & 1) == 0)
                using (var brush = new SolidBrush(palette.Row))
                    graphics.FillRectangle(brush, bounds);
            bool hasProject = !string.IsNullOrWhiteSpace(row.Project);
            if (hasProject)
                DrawText(graphics, row.Project, project, palette.Text,
                    new RectangleF(bounds.Left + 4, bounds.Top + 2, bounds.Width - 8, 21), false, false);
            float inner = Math.Max(1, bounds.Width - 8);
            float numberWidth = inner * 0.45f;
            float indent = hasProject ? 6 : 0;
            float top = bounds.Top + (hasProject ? 22 : 0);
            float height = hasProject ? bounds.Height - 24 : bounds.Height;
            DrawText(graphics, string.IsNullOrWhiteSpace(row.Title) ? T("TaskUntitled", settings) : row.Title,
                title, palette.Text, new RectangleF(bounds.Left + 4 + indent, top,
                    Math.Max(1, inner - numberWidth - 6 - indent), height), false, false);
            DrawValue(graphics, settings.Style, row.Tokens, palette.Token,
                new RectangleF(bounds.Right - 4 - numberWidth, top, numberWidth, height), 11.5f, 2);
        }

        private static void DrawStatisticsToggle(Graphics graphics, MonitorSettings settings,
            DrawerPalette palette, Font title, RectangleF bounds, bool expanded)
        {
            using (var divider = new Pen(palette.Divider, 0.7f))
                graphics.DrawLine(divider, bounds.Left + 2, bounds.Top, bounds.Right - 2, bounds.Top);
            DrawText(graphics, T("TaskDrawerStatistics", settings), title, palette.Text,
                new RectangleF(bounds.Left + 4, bounds.Top + 1, Math.Max(1, bounds.Width - 30), bounds.Height - 1), false, false);
            float centerX = bounds.Right - 12;
            float centerY = bounds.Top + bounds.Height / 2;
            float direction = expanded ? -1 : 1;
            using (var pen = new Pen(palette.Text, 1.2f))
            {
                pen.StartCap = LineCap.Round; pen.EndCap = LineCap.Round;
                graphics.DrawLines(pen, new[] {
                    new PointF(centerX - 4, centerY - direction * 2),
                    new PointF(centerX, centerY + direction * 2),
                    new PointF(centerX + 4, centerY - direction * 2) });
            }
        }

        private static void DrawStatistics(Graphics graphics, MonitorSettings settings, TaskDrawerView view,
            DrawerPalette palette, Font label, RectangleF bounds)
        {
            using (GraphicsPath path = Rounded(bounds, 6))
            using (var brush = new SolidBrush(palette.Statistics))
                graphics.FillPath(brush, path);
            string[] labels = { "TaskDrawerWeek", "TaskDrawerMonth", "TaskDrawerMaximum" };
            string[] values = { view.WeekTokens, view.MonthTokens, view.MaxTokens };
            float columnWidth = bounds.Width / 3;
            for (int index = 0; index < 3; index++)
            {
                float left = bounds.Left + columnWidth * index;
                if (index > 0)
                    using (var pen = new Pen(palette.Divider, 0.6f))
                        graphics.DrawLine(pen, left, bounds.Top + 8, left, bounds.Bottom - 8);
                DrawText(graphics, T(labels[index], settings), label, palette.Muted,
                    new RectangleF(left + 4, bounds.Top + 4, Math.Max(1, columnWidth - 8), 14), false, false);
                DrawValue(graphics, settings.Style, values[index], palette.Token,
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
            public readonly Color Text, Muted, Primary, Token, Card, Row, Statistics, Divider, Highlight;
            public DrawerPalette(StyleSettings style)
            {
                Text = Solid(ColorTools.Parse(style.Text));
                Muted = Solid(ColorTools.Parse(style.MutedText));
                Primary = Solid(ColorTools.Parse(style.Primary));
                Token = Solid(StyleSettings.ResolveColor(style.TaskTokenText, style.Text));
                Card = StyleSettings.ResolveColor(style.TaskCardBackground, style.CardBackground);
                Row = StyleSettings.ResolveColor(style.TaskRowBackground, style.Track);
                Statistics = StyleSettings.ResolveColor(style.StatisticsBackground, style.CardBackground);
                Divider = StyleSettings.ResolveColor(style.Divider, style.Border);
                Highlight = StyleSettings.ResolveColor(style.SurfaceHighlight, "#FFFFFF28");
            }
            private static Color Solid(Color color) { return Color.FromArgb(color.R, color.G, color.B); }
        }
    }
}

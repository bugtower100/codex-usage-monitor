using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Globalization;

namespace CodexRateMonitorNative
{
    internal enum TaskNoticeKind
    {
        None,
        Attention,
        Completed
    }

    // Presentation data only: monitoring, formatting and refresh scheduling
    // belong to MonitorContext. The drawer does not own a window or a timer.
    internal class TaskDrawerCurrentView
    {
        public string CurrentProject { get; set; }
        public string CurrentTitle { get; set; }
        public string CurrentStatus { get; set; }
        public string CurrentTokens { get; set; }
        public TaskNoticeKind NoticeKind { get; set; }
        public string NoticeTitle { get; set; }
        public string NoticeDetail { get; set; }
    }

    internal sealed class TaskDrawerView : TaskDrawerCurrentView
    {
        public string ActiveSummary { get; set; }
        public List<TaskDrawerCurrentView> OtherActive { get; set; }
        public string WeekTokens { get; set; }
        public string MonthTokens { get; set; }
        public string MaxTokens { get; set; }
        public string MaxTaskTitle { get; set; }
        public string StatisticsNote { get; set; }
        public List<TaskDrawerRow> Recent { get; set; }

        public TaskDrawerView() { Recent = new List<TaskDrawerRow>(); OtherActive = new List<TaskDrawerCurrentView>(); }
    }

    internal sealed class TaskDrawerRow
    {
        public string Project { get; set; }
        public string ProjectKey { get; set; }
        public string Title { get; set; }
        public string Tokens { get; set; }
        public double? UsageRatio { get; set; }
    }

    internal sealed class TaskDrawerGroup
    {
        public string Project { get; set; }
        public List<TaskDrawerRow> Rows { get; private set; }
        public TaskDrawerGroup() { Rows = new List<TaskDrawerRow>(); }
    }

    internal static class TaskDrawerRenderer
    {
        private const int MaximumRecent = 5;
        private const float BaseCurrentHeight = 70;
        private const float NoticeHeight = 40;
        private const float ProjectHeadingHeight = 21;
        private const float ConversationHeight = 23;
        private const float PlainRowHeight = 28;
        private const float StatisticsToggleHeight = 26;
        private const float StatisticsHeight = 56;
        private const float MaximumTitleHeight = 48;
        private const float RelativeUsageNoteHeight = 16;

        private static float TextScale(MonitorSettings settings)
        {
            StyleSettings style = settings == null ? null : settings.Style;
            return (float)CustomizationValues.ClampFinite(style == null ? 15 : style.TaskFontSize, 12, 22, 15) / 11.5f;
        }

        public static int GetLogicalHeight(TaskDrawerView view)
        { return GetLogicalHeight(view, false); }

        public static int GetLogicalHeight(TaskDrawerView view, bool statisticsExpanded)
        { return GetLogicalHeight(view, statisticsExpanded, null); }

        public static int GetLogicalHeight(TaskDrawerView view, bool statisticsExpanded, MonitorSettings settings)
        {
            // All active conversations remain scrollable; recent history is
            // capped separately at five. Statistics are absent when collapsed.
            float height = 4 + ActiveHeight(view) + 6 + 16 + RecentHeight(view) +
                6 + StatisticsToggleHeight + 8;
            if (statisticsExpanded)
                height += 4 + StatisticsHeight + 4 + MaximumTitleHeight +
                    (view != null && !string.IsNullOrWhiteSpace(view.StatisticsNote) ? 18 : 0);
            return (int)Math.Ceiling(height * TextScale(settings));
        }

        private static bool HasNoticeDetail(TaskDrawerCurrentView view)
        { return view != null && view.NoticeKind != TaskNoticeKind.None && !string.IsNullOrWhiteSpace(view.NoticeDetail); }

        private static float CurrentHeight(TaskDrawerCurrentView view)
        { return BaseCurrentHeight + (HasNoticeDetail(view) ? NoticeHeight : 0); }

        private static float ActiveHeight(TaskDrawerView view)
        {
            float height = CurrentHeight(view);
            if (view != null && view.OtherActive != null)
                foreach (TaskDrawerCurrentView current in view.OtherActive)
                    if (current != null) height += 6 + CurrentHeight(current);
            return height;
        }

        private static bool HasUsageBars(TaskDrawerView view)
        {
            if (view == null || view.Recent == null) return false;
            int count = 0;
            foreach (TaskDrawerRow row in view.Recent)
            {
                if (row == null) continue;
                if (row.UsageRatio.HasValue) return true;
                if (++count == MaximumRecent) break;
            }
            return false;
        }

        // Select at most five individual tasks before grouping. First appearance
        // determines group order, so each project's most recent task stays first.
        // Identity comes from cwd when known; display names are a legacy fallback.
        internal static List<TaskDrawerGroup> GroupRecent(TaskDrawerView view)
        {
            var groups = new List<TaskDrawerGroup>();
            var known = new Dictionary<string, TaskDrawerGroup>(StringComparer.Ordinal);
            int count = 0;
            if (view != null && view.Recent != null)
                foreach (TaskDrawerRow row in view.Recent)
                {
                    if (row == null) continue;
                    string project = string.IsNullOrWhiteSpace(row.Project) ? "" : row.Project.Trim();
                    string identity = !string.IsNullOrWhiteSpace(row.ProjectKey) ? "key:" + row.ProjectKey :
                        project.Length > 0 ? "name:" + project : "";
                    TaskDrawerGroup group;
                    if (identity.Length == 0 || !known.TryGetValue(identity, out group))
                    {
                        group = new TaskDrawerGroup { Project = project };
                        groups.Add(group);
                        if (identity.Length > 0) known.Add(identity, group);
                    }
                    if (group.Project.Length == 0 && project.Length > 0) group.Project = project;
                    group.Rows.Add(row);
                    if (++count == MaximumRecent) break;
                }
            return groups;
        }

        private static float RecentHeight(TaskDrawerView view)
        {
            List<TaskDrawerGroup> groups = GroupRecent(view);
            if (groups.Count == 0) return PlainRowHeight;
            float height = 0;
            foreach (TaskDrawerGroup group in groups) height += GroupHeight(group);
            return height + (HasUsageBars(view) ? RelativeUsageNoteHeight : 0);
        }

        private static float GroupHeight(TaskDrawerGroup group)
        {
            return string.IsNullOrWhiteSpace(group.Project) ? group.Rows.Count * PlainRowHeight :
                ProjectHeadingHeight + group.Rows.Count * ConversationHeight;
        }

        // Both painting and the overlay's mouse handling use this logical-pixel
        // rectangle. Intersecting it with the viewport keeps scrolled controls
        // from accepting clicks over the quota cards or outside the window.
        public static RectangleF GetStatisticsToggleBounds(TaskDrawerView view,
            RectangleF logicalBounds, float scrollOffset)
        { return GetStatisticsToggleBounds(view, logicalBounds, scrollOffset, null); }

        public static RectangleF GetStatisticsToggleBounds(TaskDrawerView view,
            RectangleF logicalBounds, float scrollOffset, MonitorSettings settings)
        {
            if (logicalBounds.Width <= 0 || logicalBounds.Height <= 0) return RectangleF.Empty;
            if (float.IsNaN(scrollOffset) || float.IsInfinity(scrollOffset)) scrollOffset = 0;
            float textScale = TextScale(settings);
            float padding = Math.Min(8 * textScale, logicalBounds.Width / 12);
            var bounds = new RectangleF(logicalBounds.Left + padding,
                logicalBounds.Top + (4 + ActiveHeight(view) + 6 + 16 + RecentHeight(view) + 6) * textScale - Math.Max(0, scrollOffset),
                Math.Max(1, logicalBounds.Width - padding * 2), StatisticsToggleHeight * textScale);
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
                Math.Max(0, GetLogicalHeight(view, statisticsExpanded, settings) - logicalBounds.Height)));
            view = view ?? new TaskDrawerView();
            StyleSettings style = settings.Style ?? new StyleSettings();
            var palette = new DrawerPalette(style);
            GraphicsState saved = graphics.Save();
            try
            {
                graphics.ScaleTransform(scale, scale);
                graphics.SetClip(logicalBounds, CombineMode.Intersect);
                // Render text and its rows together at the selected size. This
                // draws vector glyphs at device resolution, not a resized bitmap.
                float textScale = TextScale(settings);
                graphics.TranslateTransform(logicalBounds.Left, logicalBounds.Top);
                graphics.ScaleTransform(textScale, textScale);
                logicalBounds = new RectangleF(0, 0, logicalBounds.Width / textScale, logicalBounds.Height / textScale);
                scrollOffset /= textScale;
                graphics.SmoothingMode = SmoothingMode.AntiAlias;
                graphics.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                float padding = Math.Min(8, logicalBounds.Width / 12);
                float left = logicalBounds.Left + padding;
                float width = Math.Max(1, logicalBounds.Width - padding * 2);
                float top = logicalBounds.Top + 4 - scrollOffset;
                using (Font label = CreateFont(style, 10.5f, FontStyle.Regular))
                using (Font project = ThemeTypography.CreateHeading(style, 13.5f, FontStyle.Bold))
                using (Font title = CreateFont(style, 11.5f, FontStyle.Regular))
                using (Font noteFont = CreateFont(style, 10, FontStyle.Regular))
                {
                    float currentHeight = CurrentHeight(view);
                    DrawCurrent(graphics, settings, view, palette, label, project, title,
                        new RectangleF(left, top, width, currentHeight));
                    top += currentHeight;
                    if (view.OtherActive != null)
                        foreach (TaskDrawerCurrentView current in view.OtherActive)
                        {
                            if (current == null) continue;
                            top += 6;
                            float height = CurrentHeight(current);
                            DrawCurrent(graphics, settings, current, palette, label, project, title,
                                new RectangleF(left, top, width, height));
                            top += height;
                        }
                    top += 6;
                    DrawText(graphics, T("TaskDrawerRecent", settings), label, palette.Muted,
                        new RectangleF(left + 3, top, width * 0.65f, 16), false, false);
                    DrawText(graphics, "Token", label, palette.Muted,
                        new RectangleF(left + width * 0.65f, top, width * 0.35f - 3, 16), true, false);
                    top += 16;
                    List<TaskDrawerGroup> groups = GroupRecent(view);
                    foreach (TaskDrawerGroup group in groups)
                    {
                        float groupHeight = GroupHeight(group);
                        DrawRecentGroup(graphics, settings, group, palette, project, title,
                            new RectangleF(left, top, width, groupHeight));
                        top += groupHeight;
                    }
                    if (groups.Count == 0)
                    {
                        DrawText(graphics, T("TaskDrawerRecentEmpty", settings), title, palette.Muted,
                            new RectangleF(left + 4, top, width - 8, PlainRowHeight), false, false);
                        top += PlainRowHeight;
                    }
                    if (HasUsageBars(view))
                    {
                        DrawText(graphics, T("TaskDrawerRelativeUsage", settings), noteFont, palette.Muted,
                            new RectangleF(left + 4, top, width - 8, RelativeUsageNoteHeight), false, false);
                        top += RelativeUsageNoteHeight;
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
                            title, palette.Text, new RectangleF(left + 4, top + 14, width - 8, 34), false, true);
                        top += MaximumTitleHeight;
                        if (!string.IsNullOrWhiteSpace(view.StatisticsNote))
                            DrawText(graphics, view.StatisticsNote, noteFont, palette.Muted,
                                new RectangleF(left + 2, top + 3, width - 4, 15), false, false);
                    }
                }
            }
            finally { graphics.Restore(saved); }
        }

        private static void DrawCurrent(Graphics graphics, MonitorSettings settings, TaskDrawerCurrentView view,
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
            DrawText(graphics, view.CurrentStatus, label, view.NoticeKind == TaskNoticeKind.Attention ? palette.Attention : palette.Primary,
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
                new RectangleF(numberLeft, bounds.Top + 51, numberWidth, 16), true, false);
            if (HasNoticeDetail(view))
            {
                Color notice = view.NoticeKind == TaskNoticeKind.Attention ? palette.Attention : palette.Completed;
                var noticeBounds = new RectangleF(bounds.Left + 5, bounds.Top + BaseCurrentHeight,
                    Math.Max(1, bounds.Width - 10), NoticeHeight - 4);
                using (var path = Rounded(noticeBounds, 5))
                using (var fill = new SolidBrush(Color.FromArgb(18, notice)))
                    graphics.FillPath(fill, path);
                using (var accent = new Pen(notice, 1.7f))
                    graphics.DrawLine(accent, noticeBounds.Left, noticeBounds.Top + 4,
                        noticeBounds.Left, noticeBounds.Bottom - 4);
                DrawText(graphics, view.NoticeDetail, title, palette.Text,
                    new RectangleF(noticeBounds.Left + 7, noticeBounds.Top + 1,
                        Math.Max(1, noticeBounds.Width - 12), 34), false, true);
            }
        }

        private static void DrawRecentGroup(Graphics graphics, MonitorSettings settings, TaskDrawerGroup group,
            DrawerPalette palette, Font project, Font title, RectangleF bounds)
        {
            using (GraphicsPath path = Rounded(new RectangleF(bounds.Left, bounds.Top,
                bounds.Width, Math.Max(1, bounds.Height - 2)), 5))
            using (var brush = new SolidBrush(palette.Row))
                graphics.FillPath(brush, path);
            bool hasProject = !string.IsNullOrWhiteSpace(group.Project);
            float top = bounds.Top;
            if (hasProject)
            {
                ThemeOrnaments.DrawGroupHeading(graphics, settings.Style,
                    new RectangleF(bounds.Left + 3, bounds.Top + 1, 10, 19));
                DrawText(graphics, group.Project, project, palette.Primary,
                    new RectangleF(bounds.Left + 16, top, Math.Max(1, bounds.Width - 20), ProjectHeadingHeight), false, false);
                top += ProjectHeadingHeight;
            }
            foreach (TaskDrawerRow row in group.Rows)
            {
                float height = hasProject ? ConversationHeight : PlainRowHeight;
                DrawRecentTask(graphics, settings, row, palette, title,
                    new RectangleF(bounds.Left, top, bounds.Width, height), hasProject);
                top += height;
            }
        }

        private static void DrawRecentTask(Graphics graphics, MonitorSettings settings, TaskDrawerRow row,
            DrawerPalette palette, Font title, RectangleF bounds, bool hasProject)
        {
            float inner = Math.Max(1, bounds.Width - 8);
            float numberWidth = inner * 0.45f;
            float indent = hasProject ? 10 : 0;
            DrawText(graphics, string.IsNullOrWhiteSpace(row.Title) ? T("TaskUntitled", settings) : row.Title,
                title, palette.Text, new RectangleF(bounds.Left + 4 + indent, bounds.Top,
                    Math.Max(1, inner - numberWidth - 6 - indent), bounds.Height), false, false);
            DrawValue(graphics, settings.Style, row.Tokens, palette.Token,
                new RectangleF(bounds.Right - 4 - numberWidth, bounds.Top, numberWidth,
                    Math.Max(1, bounds.Height - (row.UsageRatio.HasValue ? 5 : 0))), 11.5f, 2);
            if (row.UsageRatio.HasValue && !Double.IsNaN(row.UsageRatio.Value) && !Double.IsInfinity(row.UsageRatio.Value))
            {
                float fraction = (float)Math.Max(0, Math.Min(1, row.UsageRatio.Value));
                var track = new RectangleF(bounds.Right - 4 - numberWidth, bounds.Bottom - 4, numberWidth, 2);
                using (var background = new SolidBrush(palette.Divider)) graphics.FillRectangle(background, track);
                using (var fill = new SolidBrush(palette.Primary))
                    if (fraction > 0) graphics.FillRectangle(fill, track.Left, track.Top, track.Width * fraction, track.Height);
            }
        }

        private static void DrawStatisticsToggle(Graphics graphics, MonitorSettings settings,
            DrawerPalette palette, Font title, RectangleF bounds, bool expanded)
        {
            ThemeOrnaments.DrawDivider(graphics, settings.Style,
                bounds.Left + 2, bounds.Right - 2, bounds.Top, palette.Divider);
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
            public readonly Color Text, Muted, Primary, Token, Card, Row, Statistics, Divider, Highlight, Attention, Completed;
            public DrawerPalette(StyleSettings style)
            {
                Text = Solid(ColorTools.Parse(style.Text));
                Muted = Solid(ColorTools.Parse(style.MutedText));
                Primary = Solid(ColorTools.Parse(style.Primary));
                Attention = Solid(ColorTools.Parse(style.Warning));
                Completed = Solid(ColorTools.Parse(style.Secondary));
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

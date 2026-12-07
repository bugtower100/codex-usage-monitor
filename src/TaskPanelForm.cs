using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;

namespace CodexRateMonitorNative
{
    // An interactive, read-only drop-down. It never activates in response to a
    // scan or notification; only the user's explicit open action calls ShowBelow.
    internal sealed class TaskPanelForm : DpiAwareDialog
    {
        private MonitorSettings settings;
        private TaskActivitySnapshot snapshot;
        private readonly Label heading;
        private readonly Label subtitle;
        private readonly Label status;
        private readonly Label footer;
        private readonly Button refreshButton;
        private readonly Button closeButton;
        private readonly ComboBox tokenScope;
        private readonly TaskActivityList list;
        private readonly TaskDetailControl detail;
        private readonly Timer clock;
        private readonly Font panelFont;
        private readonly Font titleFont;
        private readonly Panel viewport;
        private readonly TableLayoutPanel content;
        private Rectangle anchorBounds;
        private bool updating;

        public event EventHandler RefreshRequested;

        public TaskPanelForm(MonitorSettings initial)
        {
            settings = initial == null ? new MonitorSettings() : initial.Clone();
            SuspendLayout();
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            ShowInTaskbar = false;
            TopMost = true;
            DoubleBuffered = true;
            ClientSize = new Size(460, 620);
            Padding = new Padding(12);
            panelFont = new Font(SystemFonts.MessageBoxFont.FontFamily, 13, FontStyle.Regular, GraphicsUnit.Pixel);
            titleFont = new Font(panelFont.FontFamily, 18, FontStyle.Bold, GraphicsUnit.Pixel);
            Font = panelFont;

            viewport = new Panel { Dock = DockStyle.Fill, AutoScroll = true, Margin = Padding.Empty };
            Controls.Add(viewport);
            var root = new TableLayoutPanel { Dock = DockStyle.Top, ColumnCount = 1,
                RowCount = 6, Height = 596, Margin = Padding.Empty, Padding = Padding.Empty };
            content = root;
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 54));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 170));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));
            viewport.Controls.Add(root);
            viewport.ClientSizeChanged += delegate { FitContent(); };

            var header = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3,
                RowCount = 2, Margin = Padding.Empty, Padding = Padding.Empty };
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 64));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 58));
            header.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
            header.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            heading = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft,
                AutoEllipsis = true, Margin = Padding.Empty,
                Font = titleFont };
            subtitle = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.TopLeft,
                AutoEllipsis = true, Margin = Padding.Empty };
            refreshButton = CreateActionButton();
            refreshButton.Click += delegate
            {
                var handler = RefreshRequested;
                if (handler != null) handler(this, EventArgs.Empty);
            };
            closeButton = CreateActionButton();
            closeButton.Click += delegate { Hide(); };
            header.Controls.Add(heading, 0, 0);
            header.Controls.Add(refreshButton, 1, 0);
            header.Controls.Add(closeButton, 2, 0);
            header.Controls.Add(subtitle, 0, 1);
            header.SetColumnSpan(subtitle, 3);
            root.Controls.Add(header, 0, 0);

            status = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft,
                Margin = new Padding(0, 0, 0, 6), AutoEllipsis = true };
            root.Controls.Add(status, 0, 1);
            list = new TaskActivityList { Dock = DockStyle.Fill, Margin = Padding.Empty,
                BorderStyle = BorderStyle.None, IntegralHeight = false };
            list.SelectedIndexChanged += delegate { if (!updating) UpdateDetail(); };
            root.Controls.Add(list, 0, 2);
            tokenScope = new ComboBox { Dock = DockStyle.Fill, DropDownStyle = ComboBoxStyle.DropDownList,
                Margin = new Padding(0, 7, 0, 5), AccessibleName = "Token scope" };
            tokenScope.SelectedIndexChanged += delegate { if (!updating) UpdateDetail(); };
            root.Controls.Add(tokenScope, 0, 3);
            detail = new TaskDetailControl { Dock = DockStyle.Fill, Margin = Padding.Empty };
            root.Controls.Add(detail, 0, 4);
            footer = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft,
                AutoEllipsis = true, Margin = new Padding(0, 6, 0, 0) };
            root.Controls.Add(footer, 0, 5);

            clock = new Timer { Interval = 1000 };
            clock.Tick += delegate
            {
                if (!Visible) return;
                list.Invalidate();
                detail.Invalidate();
            };
            VisibleChanged += delegate { clock.Enabled = Visible; };
            Deactivate += delegate { if (Visible) Hide(); };
            ApplySettings(settings);
            InitializeDpiLayout(new Size(460, 620));
            ResumeLayout(true);
            FitContent();
        }

        private void FitContent()
        {
            if (content == null || viewport == null) return;
            // On a small display, scroll the complete drop-down instead of
            // collapsing the token details below fixed-height header controls.
            int minimum = (int)Math.Round(470d * LayoutDpi / 96d);
            int height = Math.Max(minimum, viewport.ClientSize.Height);
            if (content.Height != height) content.Height = height;
        }

        private static Button CreateActionButton()
        {
            return new Button { Dock = DockStyle.Fill, Margin = new Padding(3, 0, 0, 0),
                FlatStyle = FlatStyle.Flat, UseVisualStyleBackColor = false };
        }

        private string T(string key) { return I18n.Translate(key, settings.Language); }

        public void ApplySettings(MonitorSettings value)
        {
            if (IsDisposed) return;
            settings = value == null ? new MonitorSettings() : value.Clone();
            var palette = TaskPanelPalette.From(settings);
            BackColor = palette.Background;
            ForeColor = palette.Text;
            heading.ForeColor = palette.Text;
            subtitle.ForeColor = palette.Muted;
            status.ForeColor = palette.Muted;
            footer.ForeColor = palette.Muted;
            refreshButton.BackColor = closeButton.BackColor = palette.Card;
            refreshButton.ForeColor = closeButton.ForeColor = palette.Text;
            refreshButton.FlatAppearance.BorderColor = closeButton.FlatAppearance.BorderColor = palette.Border;
            tokenScope.BackColor = palette.Card;
            tokenScope.ForeColor = palette.Text;
            Text = heading.Text = T("TaskPanelTitle");
            subtitle.Text = T("TaskPanelSubtitle");
            refreshButton.Text = T("TaskRefresh");
            refreshButton.AccessibleName = refreshButton.Text;
            closeButton.Text = T("TaskClose");
            closeButton.AccessibleName = closeButton.Text;
            footer.Text = T("TaskLogOnlyNote");
            list.AccessibleName = T("TaskPanelTitle");
            list.ApplySettings(settings);
            detail.ApplySettings(settings);
            int selected = Math.Max(0, tokenScope.SelectedIndex);
            updating = true;
            try
            {
                tokenScope.Items.Clear();
                tokenScope.Items.AddRange(new object[] { T("TaskTokenScopeTurn"),
                    T("TaskTokenScopeSession"), T("TaskTokenScopeLast") });
                tokenScope.SelectedIndex = Math.Min(2, selected);
                tokenScope.AccessibleName = T("TaskTokenTotal");
            }
            finally { updating = false; }
            UpdateStatus();
            UpdateDetail();
            UpdateRegion();
            Invalidate(true);
        }

        public void UpdateSnapshot(TaskActivitySnapshot value)
        {
            if (IsDisposed) return;
            if (InvokeRequired)
            {
                if (IsHandleCreated) BeginInvoke(new Action<TaskActivitySnapshot>(UpdateSnapshot), value);
                return;
            }
            snapshot = value;
            TaskActivity current = list.SelectedItem as TaskActivity;
            string selectedId = current == null ? null : current.Id;
            int selected = -1;
            int oldTop = list.TopIndex;
            updating = true;
            list.BeginUpdate();
            try
            {
                list.Items.Clear();
                if (snapshot != null && snapshot.Tasks != null)
                {
                    foreach (TaskActivity task in snapshot.Tasks.Where(t => t != null)
                        .OrderByDescending(IsActive).ThenByDescending(t => t.LastActivityUtc))
                    {
                        int index = list.Items.Add(task);
                        if (task.Id == selectedId) selected = index;
                    }
                }
                if (list.Items.Count > 0)
                {
                    list.SelectedIndex = selected >= 0 ? selected : 0;
                    list.TopIndex = Math.Min(oldTop, list.Items.Count - 1);
                }
            }
            finally { list.EndUpdate(); updating = false; }
            UpdateStatus();
            UpdateDetail();
        }

        private void UpdateStatus()
        {
            if (status == null) return;
            string key;
            if (!settings.Tasks.Enabled) key = "TasksDisabled";
            else if (snapshot == null) key = "TaskLoading";
            else if (snapshot.StatusCode == "missing") key = "TaskMissingDirectory";
            else if (snapshot.StatusCode == "error") key = "TaskReadFailed";
            else if (snapshot.StatusCode == "partial") key = "TaskPartial";
            else if (snapshot.Tasks == null || snapshot.Tasks.Count == 0) key = "TaskNoSessions";
            else key = "TaskObserved";
            status.Text = T(key);
            refreshButton.Enabled = settings.Tasks.Enabled;
        }

        private void UpdateDetail()
        {
            if (detail != null) detail.SetTask(list.SelectedItem as TaskActivity, tokenScope.SelectedIndex);
        }

        public void ShowBelow(Rectangle anchor)
        {
            anchorBounds = anchor;
            // Place before creating the handle so Windows chooses the anchor's DPI.
            if (!Visible) Location = new Point(anchor.Left, anchor.Bottom + 6);
            if (!Visible) Show();
            PositionAtAnchor();
            list.Focus();
        }

        public void RepositionBelow(Rectangle anchor)
        {
            if (IsDisposed) return;
            anchorBounds = anchor;
            if (Visible) PositionAtAnchor();
        }

        private void PositionAtAnchor()
        {
            Rectangle area = Screen.FromRectangle(anchorBounds).WorkingArea;
            int margin = Math.Max(6, (int)Math.Round(8d * LayoutDpi / 96d));
            Size preferred = new Size((int)Math.Round(460d * LayoutDpi / 96d),
                (int)Math.Round(620d * LayoutDpi / 96d));
            Bounds = PlaceWithinWorkingArea(anchorBounds, preferred, area, margin);
            UpdateRegion();
        }

        internal static Rectangle PlaceWithinWorkingArea(Rectangle anchor, Size desired,
            Rectangle workingArea, int margin)
        {
            margin = Math.Max(0, Math.Min(margin, Math.Min(workingArea.Width, workingArea.Height) / 4));
            Rectangle available = Rectangle.Inflate(workingArea, -margin, -margin);
            int width = Math.Max(1, Math.Min(desired.Width, available.Width));
            int height = Math.Max(1, Math.Min(desired.Height, available.Height));
            int x = Math.Max(available.Left, Math.Min(anchor.Right - width, available.Right - width));
            int y = anchor.Bottom + margin;
            if (y + height > available.Bottom) y = anchor.Top - margin - height;
            y = Math.Max(available.Top, Math.Min(y, available.Bottom - height));
            return new Rectangle(x, y, width, height);
        }

        protected override void OnDpiLayoutChanged()
        {
            list.UpdateRowHeight();
            FitContent();
            PositionAtAnchor();
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            FitContent();
            UpdateRegion();
        }

        private void UpdateRegion()
        {
            if (ClientSize.Width < 2 || ClientSize.Height < 2) return;
            int radius = SystemInformation.HighContrast ? 0 : (int)Math.Round(14d * LayoutDpi / 96d);
            Region previous = Region;
            if (radius < 1) Region = new Region(ClientRectangle);
            else
            {
                float diameter = Math.Min(radius * 2, Math.Min(ClientSize.Width, ClientSize.Height));
                using (var path = new GraphicsPath())
                {
                    path.AddArc(0, 0, diameter, diameter, 180, 90);
                    path.AddArc(Width - diameter, 0, diameter, diameter, 270, 90);
                    path.AddArc(Width - diameter, Height - diameter, diameter, diameter, 0, 90);
                    path.AddArc(0, Height - diameter, diameter, diameter, 90, 90);
                    path.CloseFigure();
                    Region = new Region(path);
                }
            }
            if (previous != null) previous.Dispose();
        }

        protected override bool ProcessCmdKey(ref Message message, Keys keyData)
        {
            if (keyData == Keys.Escape) { Hide(); return true; }
            return base.ProcessCmdKey(ref message, keyData);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing && clock != null) clock.Dispose();
            base.Dispose(disposing);
            if (disposing)
            {
                if (panelFont != null) panelFont.Dispose();
                if (titleFont != null) titleFont.Dispose();
            }
        }

        internal static bool IsActive(TaskActivity task)
        {
            return task.State == TaskActivityState.Running || task.State == TaskActivityState.WaitingForInput;
        }

        internal static string StateKey(TaskActivity task)
        {
            return "TaskState" + (task == null ? "Unknown" : task.State.ToString());
        }

        internal static string SafeTitle(TaskActivity task, string language)
        {
            return string.IsNullOrWhiteSpace(task.Title) ? I18n.Translate("TaskUntitled", language) : task.Title;
        }

        internal static string TokenText(long? value, string language)
        {
            return value.HasValue ? value.Value.ToString("N0", CultureInfo.CurrentCulture)
                : I18n.Translate("TaskTokenNone", language);
        }

        internal static string ElapsedText(TaskActivity task, string language)
        {
            if (!task.StartedAtUtc.HasValue) return "";
            DateTimeOffset end = IsActive(task) ? DateTimeOffset.UtcNow : (task.FinishedAtUtc ?? task.LastActivityUtc);
            TimeSpan elapsed = end - task.StartedAtUtc.Value;
            if (elapsed < TimeSpan.Zero) elapsed = TimeSpan.Zero;
            string duration = elapsed.TotalHours >= 1
                ? string.Format(CultureInfo.InvariantCulture, "{0}:{1:00}:{2:00}", (int)elapsed.TotalHours, elapsed.Minutes, elapsed.Seconds)
                : string.Format(CultureInfo.InvariantCulture, "{0}:{1:00}", (int)elapsed.TotalMinutes, elapsed.Seconds);
            return string.Format(CultureInfo.CurrentCulture, I18n.Translate("TaskElapsed", language), duration);
        }
    }

    internal sealed class TaskActivityList : ListBox
    {
        private MonitorSettings settings = new MonitorSettings();
        private TaskPanelPalette palette;

        public TaskActivityList()
        {
            DrawMode = DrawMode.OwnerDrawFixed;
            DisplayMember = "Title";
            ItemHeight = 66;
        }

        public void ApplySettings(MonitorSettings value)
        {
            settings = value;
            palette = TaskPanelPalette.From(settings);
            BackColor = palette.Card;
            ForeColor = palette.Text;
            UpdateRowHeight();
            Invalidate();
        }

        public void UpdateRowHeight() { ItemHeight = Math.Max(58, (int)Math.Ceiling(Font.Height * 4.5)); }

        protected override void OnFontChanged(EventArgs e)
        {
            base.OnFontChanged(e);
            UpdateRowHeight();
        }

        protected override void OnDrawItem(DrawItemEventArgs e)
        {
            if (e.Index < 0 || e.Index >= Items.Count || palette == null) return;
            TaskActivity task = Items[e.Index] as TaskActivity;
            if (task == null) return;
            bool selected = (e.State & DrawItemState.Selected) != 0;
            Color background = selected ? palette.Selected : palette.Card;
            Color text = selected && SystemInformation.HighContrast ? SystemColors.HighlightText : palette.Text;
            using (var brush = new SolidBrush(background)) e.Graphics.FillRectangle(brush, e.Bounds);
            int pad = Math.Max(7, Font.Height / 2);
            int left = e.Bounds.Left + pad;
            int width = Math.Max(1, e.Bounds.Width - pad * 2);
            int line = Font.Height + 3;
            string state = I18n.Translate(TaskPanelForm.StateKey(task), settings.Language);
            int stateWidth = Math.Min(width / 2, TextRenderer.MeasureText(state, Font).Width + pad);
            TextRenderer.DrawText(e.Graphics, TaskPanelForm.SafeTitle(task, settings.Language), Font,
                new Rectangle(left, e.Bounds.Top + pad / 2, Math.Max(1, width - stateWidth), line), text,
                TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
            TextRenderer.DrawText(e.Graphics, state, Font,
                new Rectangle(left + width - stateWidth, e.Bounds.Top + pad / 2, stateWidth, line),
                selected && SystemInformation.HighContrast ? SystemColors.HighlightText : palette.StateColor(task.State),
                TextFormatFlags.Right | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
            string project = string.IsNullOrWhiteSpace(task.ProjectName)
                ? I18n.Translate("TaskProjectUnknown", settings.Language) : task.ProjectName;
            Color muted = selected && SystemInformation.HighContrast ? SystemColors.HighlightText : palette.Muted;
            TextRenderer.DrawText(e.Graphics, project, Font,
                new Rectangle(left, e.Bounds.Top + pad / 2 + line, width, line), muted,
                TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
            string elapsed = TaskPanelForm.ElapsedText(task, settings.Language);
            TextRenderer.DrawText(e.Graphics, elapsed, Font,
                new Rectangle(left, e.Bounds.Top + pad / 2 + line * 2, width / 2, line), muted,
                TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
            string tokens = TaskPanelForm.TokenText(task.TurnTokens == null ? null : task.TurnTokens.TotalTokens, settings.Language)
                + " Token";
            TextRenderer.DrawText(e.Graphics, tokens, Font,
                new Rectangle(left + width / 2, e.Bounds.Top + pad / 2 + line * 2, width / 2, line), muted,
                TextFormatFlags.Right | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
            using (var pen = new Pen(palette.Border)) e.Graphics.DrawLine(pen,
                left, e.Bounds.Bottom - 1, left + width, e.Bounds.Bottom - 1);
            if ((e.State & DrawItemState.Focus) != 0) e.DrawFocusRectangle();
        }
    }

    internal sealed class TaskDetailControl : ScrollableControl
    {
        private MonitorSettings settings = new MonitorSettings();
        private TaskPanelPalette palette;
        private TaskActivity task;
        private int scope;

        public TaskDetailControl()
        {
            DoubleBuffered = true;
            AutoScroll = true;
            Padding = new Padding(12, 10, 12, 10);
        }

        public void ApplySettings(MonitorSettings value)
        {
            settings = value;
            palette = TaskPanelPalette.From(settings);
            BackColor = palette.Card;
            ForeColor = palette.Text;
            Invalidate();
        }

        public void SetTask(TaskActivity value, int tokenScope)
        {
            bool changed = task == null || value == null || task.Id != value.Id || scope != tokenScope;
            task = value;
            scope = tokenScope;
            if (changed) AutoScrollPosition = Point.Empty;
            AccessibleName = value == null ? T("TaskSelectedNone") : TaskPanelForm.SafeTitle(value, settings.Language);
            Invalidate();
        }

        private string T(string key) { return I18n.Translate(key, settings.Language); }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if (palette == null) return;
            int width = Math.Max(1, ClientSize.Width - Padding.Horizontal);
            int y = Padding.Top + AutoScrollPosition.Y;
            int top = y;
            if (task == null)
            {
                DrawParagraph(e.Graphics, T("TaskSelectedNone"), palette.Muted, width, ref y);
            }
            else
            {
                using (var bold = new Font(Font, FontStyle.Bold))
                {
                    DrawParagraph(e.Graphics, TaskPanelForm.SafeTitle(task, settings.Language), palette.Text, width, ref y, bold);
                    DrawParagraph(e.Graphics, T(TaskPanelForm.StateKey(task)), palette.StateColor(task.State), width, ref y);
                    string model = string.IsNullOrWhiteSpace(task.Model) ? T("TaskTokenNone") : task.Model;
                    DrawParagraph(e.Graphics, T("TaskModel") + ": " + model, palette.Muted, width, ref y);
                    DrawParagraph(e.Graphics, T("TaskUpdated") + ": " + task.LastActivityUtc.ToLocalTime()
                        .ToString("MM-dd HH:mm:ss", CultureInfo.CurrentCulture), palette.Muted, width, ref y);
                    y += Math.Max(6, Font.Height / 2);
                    TaskTokenUsage tokens = scope == 1 ? task.Tokens : scope == 2 ? task.LastTokens : task.TurnTokens;
                    TokenRow(e.Graphics, T("TaskTokenTotal"), tokens == null ? null : tokens.TotalTokens,
                        width, ref y, bold);
                    TokenRow(e.Graphics, T("TaskTokenInput"), tokens == null ? null : tokens.InputTokens, width, ref y, Font);
                    TokenRow(e.Graphics, T("TaskTokenCachedInput"), tokens == null ? null : tokens.CachedInputTokens, width, ref y, Font);
                    TokenRow(e.Graphics, T("TaskTokenOutput"), tokens == null ? null : tokens.OutputTokens, width, ref y, Font);
                    TokenRow(e.Graphics, T("TaskTokenReasoning"), tokens == null ? null : tokens.ReasoningOutputTokens, width, ref y, Font);
                    y += Math.Max(5, Font.Height / 3);
                    DrawParagraph(e.Graphics, T("TaskTokenIncludedNote"), palette.Muted, width, ref y);
                    if (scope == 0) DrawParagraph(e.Graphics, T("TaskTokenTurnNote"), palette.Muted, width, ref y);
                    if (task.HasLimitedHistory) DrawParagraph(e.Graphics, T("TaskLimitedHistory"), palette.Warning, width, ref y);
                    if (task.Plan != null && task.Plan.Count > 0)
                    {
                        y += Font.Height;
                        int completed = task.Plan.Count(p => p != null && p.Status == "completed");
                        DrawParagraph(e.Graphics, string.Format(CultureInfo.CurrentCulture, T("TaskPlan"),
                            completed, task.Plan.Count), palette.Text, width, ref y, bold);
                        foreach (TaskPlanStep step in task.Plan.Where(p => p != null))
                        {
                            string state = step.Status == "completed" ? T("TaskPlanComplete") :
                                step.Status == "in_progress" ? T("TaskPlanRunning") : T("TaskPlanWaiting");
                            DrawParagraph(e.Graphics, state + " · " + step.Step,
                                step.Status == "in_progress" ? palette.Primary : palette.Muted, width, ref y);
                        }
                    }
                }
            }
            int height = y - top + Padding.Vertical;
            if (AutoScrollMinSize.Height != height) AutoScrollMinSize = new Size(0, height);
        }

        private void TokenRow(Graphics graphics, string label, long? value, int width, ref int y, Font font)
        {
            int height = Math.Max(Font.Height, font.Height) + 8;
            int labelWidth = (int)(width * 0.60);
            TextRenderer.DrawText(graphics, label, font, new Rectangle(Padding.Left, y, labelWidth, height),
                palette.Text, TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding);
            TextRenderer.DrawText(graphics, TaskPanelForm.TokenText(value, settings.Language), font,
                new Rectangle(Padding.Left + labelWidth, y, width - labelWidth, height),
                value.HasValue ? palette.Text : palette.Muted,
                TextFormatFlags.NoPrefix | TextFormatFlags.Right | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding);
            y += height;
        }

        private void DrawParagraph(Graphics graphics, string text, Color color, int width, ref int y)
        {
            DrawParagraph(graphics, text, color, width, ref y, Font);
        }

        private void DrawParagraph(Graphics graphics, string text, Color color, int width, ref int y, Font font)
        {
            const TextFormatFlags flags = TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding;
            Size measured = TextRenderer.MeasureText(graphics, text ?? "", font, new Size(width, int.MaxValue), flags);
            int height = Math.Max(font.Height, measured.Height);
            TextRenderer.DrawText(graphics, text ?? "", font, new Rectangle(Padding.Left, y, width, height), color, flags);
            y += height + 5;
        }
    }

    internal sealed class TaskPanelPalette
    {
        public Color Background, Card, Border, Text, Muted, Primary, Secondary, Warning, Danger, Selected;

        public static TaskPanelPalette From(MonitorSettings settings)
        {
            if (SystemInformation.HighContrast)
                return new TaskPanelPalette { Background = SystemColors.Window, Card = SystemColors.Window,
                    Border = SystemColors.WindowText, Text = SystemColors.WindowText, Muted = SystemColors.WindowText,
                    Primary = SystemColors.WindowText, Secondary = SystemColors.WindowText,
                    Warning = SystemColors.WindowText, Danger = SystemColors.WindowText, Selected = SystemColors.Highlight };
            StyleSettings style = settings.Style;
            Color background = Solid(ColorTools.Parse(style.Background));
            Color card = Composite(ColorTools.Parse(style.CardBackground), background);
            return new TaskPanelPalette { Background = background, Card = card,
                Border = Composite(ColorTools.Parse(style.Border), card), Text = Solid(ColorTools.Parse(style.Text)),
                Muted = Solid(ColorTools.Parse(style.MutedText)), Primary = Solid(ColorTools.Parse(style.Primary)),
                Secondary = Solid(ColorTools.Parse(style.Secondary)), Warning = Solid(ColorTools.Parse(style.Warning)),
                Danger = Solid(ColorTools.Parse(style.Danger)),
                Selected = Composite(Color.FromArgb(28, ColorTools.Parse(style.Primary)), card) };
        }

        public Color StateColor(TaskActivityState state)
        {
            if (state == TaskActivityState.Failed || state == TaskActivityState.Interrupted) return Danger;
            if (state == TaskActivityState.WaitingForInput) return Warning;
            if (state == TaskActivityState.Completed) return Secondary;
            if (state == TaskActivityState.Running) return Primary;
            return Muted;
        }

        private static Color Solid(Color color) { return Color.FromArgb(color.R, color.G, color.B); }
        private static Color Composite(Color foreground, Color background)
        {
            double alpha = foreground.A / 255d;
            return Color.FromArgb((int)Math.Round(foreground.R * alpha + background.R * (1 - alpha)),
                (int)Math.Round(foreground.G * alpha + background.G * (1 - alpha)),
                (int)Math.Round(foreground.B * alpha + background.B * (1 - alpha)));
        }
    }
}

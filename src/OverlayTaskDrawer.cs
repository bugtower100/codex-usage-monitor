using System;
using System.Drawing;
using System.Text;
using System.Windows.Forms;

namespace CodexRateMonitorNative
{
    // The drawer is part of the existing layered surface. It has no secondary
    // HWND, activation cycle, child controls, or independent refresh timer.
    internal sealed partial class OverlayForm
    {
        private TaskDrawerView taskDrawerView;
        private string taskDrawerContentKey;
        private MonitorSettings expandedSurfaceSettings;
        private float taskDrawerScroll;
        private Point collapsedLocation;
        private bool collapsedDesktopLocationInitialized;
        private bool userHidden;
        private bool hideButtonPressed;
        private bool hideButtonHover;
        private bool taskStatisticsExpanded;
        private bool taskStatisticsPressed;
        private long surfacePresentations;
        private Point? pendingSurfaceLocation;

        public bool TaskDrawerExpanded { get { return taskPanelExpanded; } }
        public bool TaskStatisticsExpanded { get { return taskStatisticsExpanded; } }
        public bool UserHidden { get { return userHidden; } }
        public Rectangle TaskDrawerBounds { get { return GetTaskDrawerPixelBounds(); } }
        public Rectangle TaskStatisticsBounds { get { return GetTaskStatisticsPixelBounds(); } }
        public event Action UserVisibilityChanged;

        private bool IsDesktopPresentation
        {
            get { return overlayMode == "desktop" || taskPanelExpanded; }
        }

        private MonitorSettings SurfaceSettings
        {
            get
            {
                if (!taskPanelExpanded || overlayMode == "desktop") return settings;
                if (expandedSurfaceSettings == null)
                {
                    expandedSurfaceSettings = settings.Clone();
                    expandedSurfaceSettings.OverlayMode = "desktop";
                }
                return expandedSurfaceSettings;
            }
        }

        public void SetTaskDrawerView(TaskDrawerView value)
        {
            if (IsDisposed) return;
            string key = DrawerContentKey(value);
            if (key == taskDrawerContentKey) return;
            taskDrawerContentKey = key;
            taskDrawerView = value;
            taskSummary = value == null ? I18n.T("TasksLoading") :
                string.IsNullOrEmpty(value.CurrentStatus) ? value.CurrentTitle : value.CurrentStatus;
            if (value != null && !string.IsNullOrEmpty(value.ActiveSummary))
                taskSummary = value.ActiveSummary;
            else if (value != null && value.NoticeKind != TaskNoticeKind.None)
                taskSummary = value.NoticeTitle;
            else if (value != null && !string.IsNullOrEmpty(value.CurrentTokens) && value.CurrentTokens != "—")
                taskSummary += " · " + value.CurrentTokens + " Token";
            if (taskPanelExpanded)
            {
                UpdateOverlaySize();
                ClampTaskDrawerScroll();
            }
            UpdateUsageHint();
            RefreshSurface();
        }

        private static string DrawerContentKey(TaskDrawerView view)
        {
            if (view == null) return "loading";
            var key = new StringBuilder();
            foreach (string value in new[] { view.CurrentProject, view.CurrentTitle, view.CurrentStatus, view.CurrentTokens,
                view.WeekTokens, view.MonthTokens, view.MaxTokens, view.MaxTaskTitle, view.StatisticsNote,
                view.NoticeKind.ToString(), view.NoticeTitle, view.NoticeDetail, view.ActiveSummary })
                AppendDrawerKey(key, value);
            if (view.OtherActive != null)
                foreach (TaskDrawerCurrentView current in view.OtherActive)
                {
                    if (current == null) continue;
                    foreach (string value in new[] { current.CurrentProject, current.CurrentTitle, current.CurrentStatus,
                        current.CurrentTokens, current.NoticeKind.ToString(), current.NoticeTitle, current.NoticeDetail })
                        AppendDrawerKey(key, value);
                }
            if (view.Recent != null)
            {
                int count = 0;
                foreach (TaskDrawerRow row in view.Recent)
                {
                    if (row == null) continue;
                    AppendDrawerKey(key, row.Project);
                    AppendDrawerKey(key, row.ProjectKey);
                    AppendDrawerKey(key, row.Title);
                    AppendDrawerKey(key, row.Tokens);
                    AppendDrawerKey(key, row.UsageRatio.HasValue ? row.UsageRatio.Value.ToString("R", System.Globalization.CultureInfo.InvariantCulture) : "");
                    if (++count == 5) break;
                }
            }
            return key.ToString();
        }

        private static void AppendDrawerKey(StringBuilder key, string value)
        {
            value = value ?? "";
            key.Append(value.Length).Append(':').Append(value);
        }

        public void ToggleTaskDrawer()
        {
            SetTaskDrawerExpanded(!taskPanelExpanded);
        }

        public void ToggleTaskStatistics()
        {
            if (IsDisposed || !taskPanelExpanded) return;
            taskStatisticsExpanded = !taskStatisticsExpanded;
            taskStatisticsPressed = false;
            CloseUsageHint();
            UpdateOverlaySize();
            ClampTaskDrawerScroll();
            // Commit the larger/smaller surface atomically, just like the main
            // drawer. Refreshes and outer folding never reset this choice.
            RefreshSurface();
        }

        public void ShowTaskDrawer()
        {
            SetTaskDrawerExpanded(true);
            ShowByUser();
        }

        private void SetTaskDrawerExpanded(bool expanded)
        {
            expanded = expanded && settings.Tasks != null && settings.Tasks.Enabled;
            if (expanded == taskPanelExpanded) return;
            if (expanded)
            {
                collapsedLocation = Location;
                collapsedDesktopLocationInitialized = desktopLocationInitialized;
                // A visible attached strip expands at its current location.
                // A tray-opened hidden strip uses normal desktop placement.
                if (IsHandleCreated && NativeMethods.IsWindowVisible(Handle))
                    desktopLocationInitialized = true;
            }
            taskPanelExpanded = expanded;
            expandedSurfaceSettings = null;
            taskDrawerScroll = 0;
            taskTogglePressed = hideButtonPressed = taskStatisticsPressed = dragging = false;
            Capture = false;
            CloseUsageHint();
            UpdateStyles();
            UpdateOverlaySize();
            if (!expanded)
            {
                desktopLocationInitialized = collapsedDesktopLocationInitialized;
                pendingSurfaceLocation = ClampLocationToScreen(collapsedLocation);
            }
            UpdateUsageHint();
            if (userHidden) return;
            if (IsDesktopPresentation) ShowDesktop();
            else if (attachedWindow != IntPtr.Zero &&
                WindowLocator.GetUsageState(attachedWindow) == DesktopUsageState.Foreground)
                AttachTo(attachedWindow);
            else { RefreshSurface(); Hide(); }
        }

        public void HideByUser()
        {
            if (IsDisposed || userHidden) return;
            userHidden = true;
            taskTogglePressed = hideButtonPressed = taskStatisticsPressed = dragging = false;
            Capture = false;
            Hide();
            Action changed = UserVisibilityChanged;
            if (changed != null) changed();
        }

        public void ShowByUser()
        {
            if (IsDisposed) return;
            bool changed = userHidden;
            userHidden = false;
            if (IsDesktopPresentation) ShowDesktop();
            else if (attachedWindow != IntPtr.Zero) AttachTo(attachedWindow);
            if (changed)
            {
                Action handler = UserVisibilityChanged;
                if (handler != null) handler();
            }
        }

        private void ResetDrawerSettings(bool modeChanged)
        {
            expandedSurfaceSettings = null;
            if (modeChanged || settings.Tasks == null || !settings.Tasks.Enabled)
            {
                taskPanelExpanded = false;
                taskDrawerScroll = 0;
            }
        }

        private int GetTaskDrawerExtraHeight(Size baseSize)
        {
            if (!taskPanelExpanded) return 0;
            float scale = OverlayRenderer.GetScale(SurfaceSettings, overlayDpi);
            int desired = (int)Math.Ceiling(TaskDrawerRenderer.GetLogicalHeight(taskDrawerView, taskStatisticsExpanded, SurfaceSettings) * scale);
            Rectangle work = Screen.FromRectangle(new Rectangle(pendingSurfaceLocation ?? Location, baseSize)).WorkingArea;
            // Keep a useful viewport when the user deliberately makes the base
            // strip larger than the display; ordinary layouts fit the work area.
            int available = Math.Max(48, work.Height - baseSize.Height - 8);
            return Math.Min(desired, available);
        }

        private Size GetComposedPixelSize()
        {
            Size size = OverlayRenderer.GetSnapshotPixelSize(SurfaceSettings, snapshot, ShowCreditsBadge, overlayDpi);
            return new Size(size.Width, size.Height + GetTaskDrawerExtraHeight(size));
        }

        private Rectangle GetTaskDrawerPixelBounds()
        {
            if (!taskPanelExpanded) return Rectangle.Empty;
            Size size = OverlayRenderer.GetSnapshotPixelSize(SurfaceSettings, snapshot, ShowCreditsBadge, overlayDpi);
            Rectangle panel = OverlayRenderer.GetPanelPixelBounds(SurfaceSettings, snapshot, resetCredits, overlayDpi);
            return new Rectangle(panel.X, size.Height, panel.Width, GetTaskDrawerExtraHeight(size));
        }

        private Rectangle GetComposedPanelBounds()
        {
            Rectangle panel = OverlayRenderer.GetPanelPixelBounds(SurfaceSettings, snapshot, resetCredits, overlayDpi);
            panel.Height += GetTaskDrawerPixelBounds().Height;
            return panel;
        }

        private Rectangle GetTaskStatisticsPixelBounds()
        {
            Rectangle drawer = GetTaskDrawerPixelBounds();
            if (drawer.IsEmpty) return Rectangle.Empty;
            float scale = OverlayRenderer.GetScale(SurfaceSettings, overlayDpi);
            RectangleF logical = TaskDrawerRenderer.GetStatisticsToggleBounds(taskDrawerView,
                new RectangleF(drawer.X / scale, drawer.Y / scale,
                    drawer.Width / scale, drawer.Height / scale), taskDrawerScroll, SurfaceSettings);
            if (logical.IsEmpty) return Rectangle.Empty;
            return Rectangle.Intersect(drawer, Rectangle.FromLTRB(
                (int)Math.Floor(logical.Left * scale), (int)Math.Floor(logical.Top * scale),
                (int)Math.Ceiling(logical.Right * scale), (int)Math.Ceiling(logical.Bottom * scale)));
        }

        private void ClampTaskDrawerScroll()
        {
            if (!taskPanelExpanded) { taskDrawerScroll = 0; return; }
            float scale = OverlayRenderer.GetScale(SurfaceSettings, overlayDpi);
            float maximum = Math.Max(0, TaskDrawerRenderer.GetLogicalHeight(taskDrawerView, taskStatisticsExpanded, SurfaceSettings) -
                GetTaskDrawerPixelBounds().Height / scale);
            taskDrawerScroll = Math.Max(0, Math.Min(taskDrawerScroll, maximum));
        }

        private Point ClampDrawerLocation(Point desired)
        {
            Size pixels = GetComposedPixelSize();
            Rectangle area = Screen.FromRectangle(new Rectangle(desired, pixels)).WorkingArea;
            return new Point(Math.Max(area.Left, Math.Min(desired.X, area.Right - pixels.Width)),
                Math.Max(area.Top, Math.Min(desired.Y, area.Bottom - pixels.Height)));
        }

        private bool IsFullscreenAtSurface()
        {
            return pendingSurfaceLocation.HasValue
                ? FullscreenDetector.IsFullscreenAt(Handle,
                    new Rectangle(pendingSurfaceLocation.Value, GetComposedPixelSize()))
                : FullscreenDetector.IsFullscreenOnMonitor(Handle);
        }

        private Bitmap CreateComposedBitmap(bool readableFallback)
        {
            Rectangle drawer = GetTaskDrawerPixelBounds();
            Bitmap bitmap = OverlayRenderer.CreateBitmapWithTaskDrawer(SurfaceSettings, snapshot,
                resetCredits, status, overlayDpi, readableFallback, drawer.Height);
            try
            {
                using (Graphics graphics = Graphics.FromImage(bitmap))
                {
                    TaskToggleRenderer.Paint(graphics, SurfaceSettings, snapshot, resetCredits, overlayDpi,
                        taskSummary, taskPanelExpanded, taskDrawerView == null ? TaskNoticeKind.None : taskDrawerView.NoticeKind);
                    if (!drawer.IsEmpty)
                    {
                        float scale = OverlayRenderer.GetScale(SurfaceSettings, overlayDpi);
                        TaskDrawerRenderer.Paint(graphics, SurfaceSettings, taskDrawerView,
                            new RectangleF(drawer.X / scale, drawer.Y / scale,
                                drawer.Width / scale, drawer.Height / scale), scale, taskDrawerScroll, taskStatisticsExpanded);
                    }
                }
                return bitmap;
            }
            catch { bitmap.Dispose(); throw; }
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            base.OnMouseWheel(e);
            if (!GetTaskDrawerPixelBounds().Contains(e.Location)) return;
            CloseUsageHint();
            float previous = taskDrawerScroll;
            taskDrawerScroll -= e.Delta / 120f * 36f;
            ClampTaskDrawerScroll();
            if (previous != taskDrawerScroll) RefreshSurface();
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (e.KeyCode == Keys.Escape && taskPanelExpanded)
            {
                SetTaskDrawerExpanded(false);
                e.Handled = true;
            }
        }
    }
}

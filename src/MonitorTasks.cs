using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;

namespace CodexRateMonitorNative
{
    internal sealed partial class MonitorContext
    {
        private TaskActivityMonitor taskMonitor;
        private TaskActivitySnapshot taskSnapshot;
        private TaskPanelForm taskPanel;
        private bool taskPanelAnchored;
        private Rectangle lastTaskAnchor;

        private void InitializeTaskMonitoring()
        {
            overlay.TasksToggleRequested += ToggleTaskPanel;
            trayIcon.BalloonTipClicked += delegate { ShowTaskPanel(false); };
            ApplyTaskMonitoring();
        }

        private void ApplyTaskMonitoring()
        {
            if (disposed) return;
            if (settings.Tasks == null) settings.Tasks = new TaskMonitorSettings();
            if (settings.Tasks.Enabled && taskMonitor == null)
            {
                var monitor = new TaskActivityMonitor();
                taskMonitor = monitor;
                taskSnapshot = null;
                monitor.Updated += delegate(TaskActivitySnapshot next)
                {
                    Ui(delegate
                    {
                        if (disposed || !Object.ReferenceEquals(taskMonitor, monitor) ||
                            !settings.Tasks.Enabled) return;
                        taskSnapshot = next;
                        if (taskPanel != null && !taskPanel.IsDisposed)
                            taskPanel.UpdateSnapshot(next);
                        UpdateTaskSummary();
                        NotifyTaskChanges(next);
                    });
                };
                monitor.Start();
            }
            else if (!settings.Tasks.Enabled && taskMonitor != null)
            {
                TaskActivityMonitor previous = taskMonitor;
                taskMonitor = null;
                previous.Dispose();
                taskSnapshot = null;
            }
            if (taskPanel != null && !taskPanel.IsDisposed)
            {
                taskPanel.ApplySettings(settings);
                taskPanel.UpdateSnapshot(taskSnapshot);
            }
            UpdateTaskSummary();
        }

        private void UpdateTaskSummary()
        {
            if (disposed || overlay.IsDisposed) return;
            string summary;
            if (!settings.Tasks.Enabled)
                summary = I18n.T("TasksDisabled");
            else if (taskSnapshot == null)
                summary = I18n.T("TasksLoading");
            else
            {
                int active = taskSnapshot.Tasks.Count(task => task.State == TaskActivityState.Running ||
                    task.State == TaskActivityState.WaitingForInput);
                summary = I18n.F("TasksFooter", active.ToString(CultureInfo.InvariantCulture),
                    taskSnapshot.Tasks.Count.ToString(CultureInfo.InvariantCulture));
            }
            overlay.SetTaskSummary(summary, taskPanel != null && !taskPanel.IsDisposed && taskPanel.Visible);
        }

        private void ToggleTaskPanel()
        {
            if (taskPanel != null && !taskPanel.IsDisposed && taskPanel.Visible)
                taskPanel.Hide();
            else
                ShowTaskPanel(true);
        }

        private void ShowTaskPanel(bool anchored)
        {
            if (disposed) return;
            if (taskPanel == null || taskPanel.IsDisposed)
            {
                taskPanel = new TaskPanelForm(settings);
                taskPanel.RefreshRequested += delegate
                {
                    if (taskMonitor != null) taskMonitor.Refresh();
                };
                taskPanel.VisibleChanged += delegate { UpdateTaskSummary(); };
                taskPanel.FormClosed += delegate { taskPanel = null; UpdateTaskSummary(); };
            }
            taskPanelAnchored = anchored;
            taskPanel.ApplySettings(settings);
            taskPanel.UpdateSnapshot(taskSnapshot);
            Rectangle anchor;
            if (overlay.IsHandleCreated && NativeMethods.IsWindowVisible(overlay.Handle))
                anchor = overlay.Bounds;
            else
            {
                Rectangle area = Screen.FromPoint(Cursor.Position).WorkingArea;
                anchor = new Rectangle(Math.Max(area.Left, area.Right - taskPanel.Width),
                    area.Bottom - 8, taskPanel.Width, 1);
            }
            lastTaskAnchor = anchor;
            taskPanel.ShowBelow(anchor);
            if (taskMonitor != null) taskMonitor.Refresh();
            UpdateTaskSummary();
        }

        private void UpdateTaskPanelVisibility()
        {
            if (taskPanel == null || taskPanel.IsDisposed || !taskPanel.Visible || !taskPanelAnchored) return;
            if (!overlay.IsHandleCreated || !NativeMethods.IsWindowVisible(overlay.Handle))
                taskPanel.Hide();
            else if (lastTaskAnchor != overlay.Bounds)
            {
                lastTaskAnchor = overlay.Bounds;
                taskPanel.RepositionBelow(lastTaskAnchor);
            }
        }

        private void ReassertTaskPanelTopmost()
        {
            if (taskPanel == null || taskPanel.IsDisposed || !taskPanel.Visible || !taskPanel.IsHandleCreated) return;
            NativeMethods.SetWindowPos(taskPanel.Handle, NativeMethods.HWND_TOPMOST, 0, 0, 0, 0,
                NativeMethods.SWP_NOMOVE | NativeMethods.SWP_NOSIZE | NativeMethods.SWP_NOACTIVATE);
        }

        private void NotifyTaskChanges(TaskActivitySnapshot next)
        {
            if (next == null || next.IsInitialScan || !settings.Tasks.Enabled) return;
            var selected = new List<TaskActivityChange>();
            foreach (TaskActivityChange change in next.Changes)
            {
                if (change == null || change.Task == null) continue;
                bool completed = change.State == TaskActivityState.Completed;
                bool attention = change.State == TaskActivityState.WaitingForInput ||
                    change.State == TaskActivityState.Failed || change.State == TaskActivityState.Interrupted;
                if ((completed && settings.Tasks.NotifyOnCompletion) ||
                    (attention && settings.Tasks.NotifyOnAttention)) selected.Add(change);
            }
            if (selected.Count == 0) return;
            int done = selected.Count(change => change.State == TaskActivityState.Completed);
            int attentionCount = selected.Count - done;
            string title;
            if (selected.Count > 1)
                title = I18n.F("TaskNotificationsSummary", done.ToString(CultureInfo.InvariantCulture),
                    attentionCount.ToString(CultureInfo.InvariantCulture));
            else
            {
                TaskActivityState state = selected[0].State;
                title = I18n.T(state == TaskActivityState.Completed ? "TaskNotificationCompleted" :
                    state == TaskActivityState.Failed ? "TaskNotificationFailed" :
                    state == TaskActivityState.Interrupted ? "TaskNotificationInterrupted" : "TaskNotificationAttention");
            }
            string body = string.Join("\n", selected.Take(3).Select(change =>
                NotificationTitle(change.Task.Title, change.Task.ProjectName)).ToArray());
            trayIcon.ShowBalloonTip(5000, title, body,
                attentionCount > 0 ? ToolTipIcon.Warning : ToolTipIcon.Info);
        }

        private static string NotificationTitle(string title, string project)
        {
            string value = string.IsNullOrWhiteSpace(title) ? project : title;
            if (string.IsNullOrWhiteSpace(value)) value = "Codex";
            value = new string(value.Where(c => !char.IsControl(c)).Take(120).ToArray());
            return value.Length == 0 ? "Codex" : value;
        }

        private void DisposeTaskMonitoring()
        {
            if (taskMonitor != null)
            {
                TaskActivityMonitor previous = taskMonitor;
                taskMonitor = null;
                previous.Dispose();
            }
            if (taskPanel != null && !taskPanel.IsDisposed)
            {
                taskPanel.Close();
                // FormClosed clears the field.
            }
        }
    }
}

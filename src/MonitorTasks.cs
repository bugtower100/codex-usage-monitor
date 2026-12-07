using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Windows.Forms;

namespace CodexRateMonitorNative
{
    internal sealed partial class MonitorContext
    {
        private TaskActivityMonitor taskMonitor;
        private TaskActivitySnapshot taskSnapshot;
        private string taskDrawerFingerprint;
        private TaskCompletionNotifications taskCompletionNotifications;
        private bool taskMonitoringInitialized;

        private void InitializeTaskMonitoring()
        {
            if (taskMonitoringInitialized) return;
            taskMonitoringInitialized = true;
            overlay.TasksToggleRequested += ToggleTaskPanel;
            trayIcon.BalloonTipClicked += OnTaskBalloonClicked;
            ApplyTaskMonitoring();
        }

        private void OnTaskBalloonClicked(object sender, EventArgs e) { ShowTaskPanel(false); }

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
                        UpdateTaskDrawerView();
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
            UpdateTaskDrawerView();
        }

        private void UpdateTaskDrawerView()
        {
            if (disposed || overlay == null || overlay.IsDisposed || settings == null) return;
            string fingerprint;
            TaskDrawerView view = TaskDrawerContent.Create(taskSnapshot,
                settings.Tasks != null && settings.Tasks.Enabled, settings.Language, out fingerprint);
            if (String.Equals(taskDrawerFingerprint, fingerprint, StringComparison.Ordinal)) return;
            taskDrawerFingerprint = fingerprint;
            // A scan timestamp or an unchanged token snapshot must not repaint
            // the layered window. No controls/windows are created for the drawer.
            overlay.SetTaskDrawerView(view);
        }

        private void ToggleTaskPanel()
        {
            if (disposed || overlay.IsDisposed) return;
            overlay.ToggleTaskDrawer();
            if (overlay.TaskDrawerExpanded && taskMonitor != null) taskMonitor.Refresh();
        }

        // Keep the existing tray/balloon entry point; the drawer belongs to the
        // overlay itself, so there is no separate anchored/topmost task window.
        private void ShowTaskPanel(bool anchored)
        {
            if (disposed || overlay.IsDisposed) return;
            UpdateTaskDrawerView();
            // ShowTaskDrawer prepares expansion before revealing a user-hidden
            // surface; showing the old collapsed bitmap first would flash.
            overlay.ShowTaskDrawer();
            if (taskMonitor != null) taskMonitor.Refresh();
        }

        private TaskCompletionNotification PrepareTaskNotification(TaskActivitySnapshot next)
        {
            if (disposed || settings == null) return null;
            if (taskCompletionNotifications == null) taskCompletionNotifications = new TaskCompletionNotifications();
            // UserHidden only controls presentation. Monitoring and completion
            // reminders remain active while the main window is hidden.
            return taskCompletionNotifications.Collect(next, settings.Tasks, settings.Language);
        }

        private void NotifyTaskChanges(TaskActivitySnapshot next)
        {
            TaskCompletionNotification message = PrepareTaskNotification(next);
            if (message == null || trayIcon == null) return;
            trayIcon.ShowBalloonTip(5000, message.Title, message.Body, ToolTipIcon.Info);
        }

        private void DisposeTaskMonitoring()
        {
            if (taskMonitoringInitialized)
            {
                taskMonitoringInitialized = false;
                overlay.TasksToggleRequested -= ToggleTaskPanel;
                trayIcon.BalloonTipClicked -= OnTaskBalloonClicked;
            }
            if (taskMonitor != null)
            {
                TaskActivityMonitor previous = taskMonitor;
                taskMonitor = null;
                previous.Dispose();
            }
        }
    }

    // These values contain only displayed content and stable per-turn identities.
    // Wall-clock ages and scanner timestamps deliberately do not participate.
    internal static class TaskDrawerContent
    {
        internal static TaskDrawerView Create(TaskActivitySnapshot snapshot, bool enabled, string language,
            out string fingerprint)
        {
            var view = new TaskDrawerView
            {
                CurrentTitle = I18n.Translate(enabled ? "TaskDrawerIdle" : "TasksDisabled", language),
                CurrentProject = "", MaxTaskTitle = "",
                CurrentStatus = "", CurrentTokens = "—", WeekTokens = "—", MonthTokens = "—", MaxTokens = "—",
                StatisticsNote = I18n.Translate(enabled ? "TaskDrawerStatisticsLocal" : "TasksDisabled", language)
            };
            TaskActivity current = null;
            var recent = new List<TaskActivity>();
            if (enabled && snapshot == null)
            {
                view.CurrentTitle = I18n.Translate("TasksLoading", language);
                view.StatisticsNote = I18n.Translate("TaskDrawerStatisticsLoading", language);
            }
            else if (enabled)
            {
                current = snapshot.Current;
                // The latest completed turn belongs in Recent, never in Current.
                if (current != null && current.State != TaskActivityState.Running &&
                    current.State != TaskActivityState.WaitingForInput) current = null;
                if (current != null)
                {
                    view.CurrentTitle = Title(current, language);
                    view.CurrentProject = SingleLine(current.ProjectName, 100);
                    view.CurrentStatus = I18n.Translate(current.State == TaskActivityState.Running
                        ? "TaskStateRunning" : "TaskStateWaitingForInput", language);
                    view.CurrentTokens = Tokens(current.TurnTokens == null ? null : current.TurnTokens.TotalTokens);
                }
                view.WeekTokens = Tokens(snapshot.WeekTokens);
                view.MonthTokens = Tokens(snapshot.MonthTokens);
                view.MaxTokens = Tokens(snapshot.MaxTaskTokens);
                if (snapshot.MaxTaskTokens.HasValue && snapshot.MaxTaskTokens.Value >= 0 && snapshot.MaxTaskTitle != null)
                {
                    view.MaxTaskTitle = SingleLine(snapshot.MaxTaskTitle, 240);
                    if (view.MaxTaskTitle.Length == 0) view.MaxTaskTitle = I18n.Translate("TaskUntitled", language);
                }
                string note = snapshot.StatusCode == "error" ? "TaskReadFailed" :
                    !snapshot.IsAvailable ? "TaskMissingDirectory" :
                    snapshot.StatisticsLoading ? "TaskDrawerStatisticsLoading" :
                    snapshot.StatisticsPartial ? "TaskDrawerStatisticsPartial" : "TaskDrawerStatisticsLocal";
                view.StatisticsNote = I18n.Translate(note, language);
                var keys = new HashSet<string>(StringComparer.Ordinal);
                string currentKey = Key(current);
                if (currentKey.Length > 0) keys.Add(currentKey);
                if (snapshot.Recent != null)
                    foreach (TaskActivity task in snapshot.Recent)
                    {
                        if (task == null) continue;
                        string key = Key(task);
                        if (key.Length > 0 && !keys.Add(key)) continue;
                        recent.Add(task);
                        view.Recent.Add(new TaskDrawerRow {
                            Project = SingleLine(task.ProjectName, 100), Title = Title(task, language),
                            Tokens = Tokens(task.TurnTokens == null ? null : task.TurnTokens.TotalTokens) });
                        if (recent.Count == 5) break;
                    }
            }
            var content = new StringBuilder();
            Append(content, I18n.ResolveLanguage(language));
            Append(content, Key(current));
            foreach (string value in new string[] { view.CurrentTitle, view.CurrentProject, view.CurrentStatus, view.CurrentTokens,
                view.WeekTokens, view.MonthTokens, view.MaxTokens, view.MaxTaskTitle, view.StatisticsNote }) Append(content, value);
            for (int i = 0; i < recent.Count; i++)
            {
                Append(content, Key(recent[i]));
                Append(content, view.Recent[i].Project);
                Append(content, view.Recent[i].Title);
                Append(content, view.Recent[i].Tokens);
            }
            fingerprint = content.ToString();
            return view;
        }

        internal static string Tokens(long? value)
        { return value.HasValue && value.Value >= 0 ? value.Value.ToString("N0", CultureInfo.InvariantCulture) : "—"; }

        internal static string Title(TaskActivity task, string language)
        {
            string title = task == null ? "" : SingleLine(task.Title, 240);
            return title.Length > 0 ? title : I18n.Translate("TaskUntitled", language);
        }

        internal static string Key(TaskActivity task)
        {
            if (task == null) return "";
            if (!String.IsNullOrEmpty(task.Key)) return task.Key;
            // A missing turn identity must not be manufactured from scan time.
            if (String.IsNullOrEmpty(task.Id)) return "";
            if (!String.IsNullOrEmpty(task.TurnId))
                return task.Id.Length.ToString(CultureInfo.InvariantCulture) + ":" + task.Id + ":turn:" + task.TurnId;
            if (task.StartedAtUtc.HasValue)
                return task.Id.Length.ToString(CultureInfo.InvariantCulture) + ":" + task.Id + ":start:" +
                    task.StartedAtUtc.Value.UtcDateTime.Ticks.ToString(CultureInfo.InvariantCulture);
            return "";
        }

        internal static string SingleLine(string value, int maximum)
        {
            if (String.IsNullOrWhiteSpace(value)) return "";
            string clean = new string(value.Select(c => char.IsWhiteSpace(c) ? ' ' : c)
                .Where(c => !char.IsControl(c)).ToArray()).Trim();
            return Clip(clean, maximum);
        }

        internal static string Clip(string value, int maximum)
        {
            if (value.Length <= maximum) return value;
            int length = maximum;
            if (length > 0 && char.IsHighSurrogate(value[length - 1])) length--;
            return value.Substring(0, length);
        }

        private static void Append(StringBuilder target, string value)
        {
            value = value ?? "";
            target.Append(value.Length.ToString(CultureInfo.InvariantCulture)).Append(':').Append(value).Append(';');
        }
    }

    internal sealed class TaskCompletionNotification
    {
        public string Title { get; set; }
        public string Body { get; set; }
        public int Count { get; set; }
    }

    internal sealed class TaskCompletionNotifications
    {
        private const int MaximumObserved = 8192;
        private readonly HashSet<string> observed = new HashSet<string>(StringComparer.Ordinal);
        private readonly Queue<KeyValuePair<string, DateTimeOffset>> observedOrder =
            new Queue<KeyValuePair<string, DateTimeOffset>>();
        private DateTimeOffset retiredThrough;

        internal TaskCompletionNotification Collect(TaskActivitySnapshot snapshot, TaskMonitorSettings settings, string language)
        {
            if (snapshot == null || settings == null || !settings.Enabled) return null;
            if (snapshot.IsInitialScan)
            {
                RememberHistory(snapshot.Tasks);
                RememberHistory(snapshot.Recent);
                if (snapshot.Changes != null)
                    foreach (TaskActivityChange change in snapshot.Changes)
                        if (change != null && change.State == TaskActivityState.Completed) Remember(change.Task);
                return null;
            }
            var completed = new List<TaskActivity>();
            if (snapshot.Changes != null)
                foreach (TaskActivityChange change in snapshot.Changes)
                {
                    if (change == null || change.Task == null || change.State != TaskActivityState.Completed) continue;
                    if (!Remember(change.Task)) continue;
                    // Consume the event while reminders are disabled too; a
                    // later preference change must not replay an old completion.
                    if (settings.NotifyOnCompletion) completed.Add(change.Task);
                }
            if (completed.Count == 0) return null;
            string title = completed.Count == 1 ? I18n.Translate("TaskNotificationCompleted", language) :
                String.Format(CultureInfo.InvariantCulture, I18n.Translate("TaskNotificationCompletedMany", language),
                    completed.Count.ToString("N0", CultureInfo.InvariantCulture));
            string body = String.Join("\n", completed.Take(3).Select(task =>
                Source(task.Source) + " · " + TaskDrawerContent.SingleLine(TaskDrawerContent.Title(task, language), 100)).ToArray());
            return new TaskCompletionNotification {
                Title = TaskDrawerContent.Clip(title, 63), Body = TaskDrawerContent.Clip(body, 240), Count = completed.Count };
        }

        private void RememberHistory(IEnumerable<TaskActivity> tasks)
        {
            if (tasks == null) return;
            foreach (TaskActivity task in tasks)
                if (task != null && task.State == TaskActivityState.Completed) Remember(task);
        }

        private bool Remember(TaskActivity task)
        {
            string key = CompletionKey(task);
            if (key.Length == 0) return false;
            DateTimeOffset completedAt = task.FinishedAtUtc ?? task.StateObservedAtUtc;
            if (completedAt == default(DateTimeOffset) || completedAt <= retiredThrough || !observed.Add(key)) return false;
            observedOrder.Enqueue(new KeyValuePair<string, DateTimeOffset>(key, completedAt));
            while (observedOrder.Count > MaximumObserved)
            {
                KeyValuePair<string, DateTimeOffset> retired = observedOrder.Dequeue();
                observed.Remove(retired.Key);
                // Do not replay old events after their individual keys age out.
                // The data layer separately guarantees genuinely live events.
                if (retired.Value > retiredThrough) retiredThrough = retired.Value;
            }
            return true;
        }

        private static string CompletionKey(TaskActivity task)
        {
            if (task == null || (String.IsNullOrEmpty(task.TurnId) && !task.StartedAtUtc.HasValue)) return "";
            return TaskDrawerContent.Key(task);
        }

        private static string Source(string value)
        {
            string source = TaskDrawerContent.SingleLine(value, 40);
            string normalized = new string(source.Where(char.IsLetterOrDigit).ToArray()).ToLowerInvariant();
            if (normalized.Contains("vscode") || normalized.Contains("visualstudiocode")) return "VS Code";
            if (normalized == "cli" || normalized == "codexcli" || normalized == "codexclirs") return "Codex CLI";
            return source.Length == 0 ? "Codex" : source;
        }
    }
}

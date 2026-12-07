[CmdletBinding()]
param([string]$MonitorPath = '')

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$monitorExe = if ([string]::IsNullOrWhiteSpace($MonitorPath)) {
    Join-Path $repoRoot 'artifacts\CodexRateMonitor\CodexRateMonitor.exe'
} else { [IO.Path]::GetFullPath($MonitorPath) }
if (-not (Test-Path -LiteralPath $monitorExe)) { throw 'Build the monitor first.' }
$testDirectory = Join-Path (Join-Path $repoRoot '.build\task-notification-test') (Split-Path (Split-Path $monitorExe -Parent) -Leaf)
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
$testSource = Join-Path $testDirectory 'TaskNotificationRegression.cs'
$testExe = Join-Path $testDirectory 'TaskNotificationRegression.exe'
@'
using System;
using System.Collections;
using System.Reflection;
using System.Runtime.Serialization;
using System.Windows.Forms;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class TaskNotificationRegression
{
    private const BindingFlags Instance = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
    private const BindingFlags Static = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;
    private static Assembly assembly;
    private static readonly DateTimeOffset At = new DateTimeOffset(2026, 12, 7, 12, 0, 0, TimeSpan.Zero);
    private static Type TypeOf(string name) { return assembly.GetType("CodexRateMonitorNative." + name, true); }
    private static object New(string name) { return Activator.CreateInstance(TypeOf(name), true); }
    private static object Get(object value, string name) { return value.GetType().GetProperty(name, Instance).GetValue(value, null); }
    private static void Set(object value, string name, object data) { value.GetType().GetProperty(name, Instance).SetValue(value, data, null); }
    private static void Field(object value, string name, object data) { value.GetType().GetField(name, Instance).SetValue(value, data); }
    private static object Call(object value, string method, params object[] args) { return value.GetType().GetMethod(method, Instance).Invoke(value, args); }
    private static void Check(bool result, string message) { if (!result) throw new Exception(message); }
    private static object State(string name) { return Enum.Parse(TypeOf("TaskActivityState"), name); }
    private static void Add(object owner, string list, object value) { ((IList)Get(owner, list)).Add(value); }

    private static object Task(string turn, string state, string title, string source)
    {
        object task = New("TaskActivity");
        Set(task, "Id", "thread"); Set(task, "TurnId", turn); Set(task, "Title", title);
        Set(task, "Source", source); Set(task, "State", State(state));
        Set(task, "StartedAtUtc", (DateTimeOffset?)At); Set(task, "LastActivityUtc", At.AddMinutes(1));
        Set(task, "StateObservedAtUtc", At.AddMinutes(1));
        if (state == "Completed") Set(task, "FinishedAtUtc", (DateTimeOffset?)At.AddMinutes(1));
        return task;
    }

    private static object Usage(long total)
    {
        object usage = New("TaskTokenUsage"); Set(usage, "TotalTokens", (long?)total); return usage;
    }

    private static object Snapshot()
    {
        object snapshot = New("TaskActivitySnapshot");
        Set(snapshot, "IsAvailable", true); Set(snapshot, "StatusCode", "ok"); Set(snapshot, "ScannedAtUtc", At);
        return snapshot;
    }

    private static void Change(object snapshot, object task, string state)
    {
        object change = New("TaskActivityChange");
        Set(change, "Task", task); Set(change, "State", State(state));
        Set(change, "PreviousState", State("Running")); Set(change, "Kind", state.ToLowerInvariant());
        Add(snapshot, "Changes", change);
    }

    private static object View(object snapshot, bool enabled, string language, out string fingerprint)
    {
        object[] args = new object[] { snapshot, enabled, language, null };
        object view = TypeOf("TaskDrawerContent").GetMethod("Create", Static).Invoke(null, args);
        fingerprint = (string)args[3]; return view;
    }

    private static object Collect(object gate, object snapshot, object settings)
    { return Call(gate, "Collect", snapshot, settings, "zh-CN"); }

    private static void DrawerContent()
    {
        object snapshot = Snapshot();
        object current = Task("current", "Running", "Current task", "vscode");
        Set(current, "ProjectName", "Current project");
        Set(current, "Tokens", Usage(999999)); // Session totals may never stand in for this turn.
        Set(snapshot, "Current", current);
        object firstRecent = Task("recent-0", "Completed", "Recent task 0", "cli");
        Set(firstRecent, "ProjectName", "Recent project");
        Set(firstRecent, "Tokens", Usage(888888));
        Add(snapshot, "Recent", current); Add(snapshot, "Recent", firstRecent); Add(snapshot, "Recent", firstRecent);
        for (int i = 1; i < 7; i++)
        {
            object task = Task("recent-" + i, "Completed", "Recent task " + i, "cli");
            Set(task, "TurnTokens", Usage(i * 1000)); Add(snapshot, "Recent", task);
        }
        string first;
        object view = View(snapshot, true, "zh-CN", out first);
        Check((string)Get(view, "CurrentTokens") == "—", "session total was substituted for an unknown current turn");
        Check((string)Get(view, "CurrentProject") == "Current project" && (string)Get(view, "CurrentTitle") == "Current task",
            "current project metadata was omitted or substituted for the conversation title");
        Check((string)Get(view, "MaxTaskTitle") == "", "an unknown maximum fabricated a conversation title");
        Check((string)Get(view, "WeekTokens") == "—" && (string)Get(view, "MonthTokens") == "—" &&
            (string)Get(view, "MaxTokens") == "—", "unknown statistics were displayed as zero");
        IList recent = (IList)Get(view, "Recent");
        Check(recent.Count == 5 && (string)Get(recent[0], "Title") == "Recent task 0", "recent rows duplicated the current turn or exceeded five");
        Check((string)Get(recent[0], "Tokens") == "—", "session total was substituted for an unknown recent turn");
        Check((string)Get(recent[0], "Project") == "Recent project" && (string)Get(recent[1], "Project") == "",
            "recent project metadata was lost or inferred from a title");
        Set(snapshot, "ScannedAtUtc", At.AddSeconds(3));
        Set(current, "LastActivityUtc", At.AddSeconds(3)); Set(current, "TokenUpdatedAtUtc", (DateTimeOffset?)At.AddSeconds(3));
        string unchanged; View(snapshot, true, "zh-CN", out unchanged);
        Check(first == unchanged, "scanner timestamps changed the displayed-content fingerprint");
        Set(current, "ProjectName", "Renamed current project");
        string projectChanged; View(snapshot, true, "zh-CN", out projectChanged);
        Check(projectChanged != unchanged, "current project changes did not update the display fingerprint");
        Set(current, "ProjectName", "Current project");
        Set(firstRecent, "ProjectName", "Renamed recent project");
        View(snapshot, true, "zh-CN", out projectChanged);
        Check(projectChanged != unchanged, "recent project changes did not update the display fingerprint");
        Set(firstRecent, "ProjectName", "Recent project");
        Set(current, "TurnTokens", Usage(123456)); Set(snapshot, "WeekTokens", (long?)7654321);
        Set(snapshot, "MonthTokens", (long?)987654321); Set(snapshot, "MaxTaskTokens", (long?)123456789);
        Set(snapshot, "MaxTaskTitle", "Largest archived conversation");
        string changed; view = View(snapshot, true, "zh-CN", out changed);
        Check(changed != first && (string)Get(view, "CurrentTokens") == "123,456", "real token changes did not update exact grouped counts");
        Check((string)Get(view, "WeekTokens") == "7,654,321" && (string)Get(view, "MonthTokens") == "987,654,321" &&
            (string)Get(view, "MaxTokens") == "123,456,789", "drawer statistics were truncated or recomputed from the recent rows");
        Check((string)Get(view, "MaxTaskTitle") == "Largest archived conversation",
            "maximum conversation outside the recent rows was omitted");
        Set(snapshot, "MaxTaskTitle", "Renamed maximum conversation");
        string maximumRenamed; View(snapshot, true, "zh-CN", out maximumRenamed);
        Check(maximumRenamed != changed, "maximum-title changes with unchanged totals did not update the fingerprint");
        Set(snapshot, "MaxTaskTitle", "Largest archived conversation");
        Set(current, "TurnId", "next-current");
        string newTurn; View(snapshot, true, "zh-CN", out newTurn);
        Check(newTurn != changed, "different turns with identical text/tokens shared a fingerprint");
        Set(firstRecent, "TurnId", "revised-recent");
        string newRecent; View(snapshot, true, "zh-CN", out newRecent);
        Check(newRecent != newTurn, "recent turn identities were omitted from the fingerprint");
        Set(snapshot, "Current", null);
        string idle; view = View(snapshot, true, "zh-CN", out idle);
        Check((string)Get(view, "CurrentTitle") == "当前没有进行中的任务" && (string)Get(view, "CurrentTokens") == "—",
            "a recent completion was presented as a current running task");
        Set(snapshot, "Current", Task("stale", "Stale", "Old unclosed turn", "cli"));
        view = View(snapshot, true, "zh-CN", out idle);
        Check((string)Get(view, "CurrentTitle") == "当前没有进行中的任务", "stale activity was presented as currently running");
        Set(snapshot, "StatisticsPartial", true);
        view = View(snapshot, true, "zh-CN", out idle);
        Check(((string)Get(view, "StatisticsNote")).Contains("不完整"), "partial history looked like a complete statistic");
        Set(snapshot, "StatisticsLoading", true);
        view = View(snapshot, true, "zh-CN", out idle);
        Check(((string)Get(view, "StatisticsNote")).Contains("正在统计"), "history loading state was hidden");
        object unnamed = Task("unnamed", "Running", "", "vscode"); Set(unnamed, "ProjectName", "Named project");
        Set(snapshot, "Current", unnamed); Set(snapshot, "MaxTaskTitle", "");
        view = View(snapshot, true, "en", out idle);
        Check((string)Get(view, "CurrentTitle") == "Untitled task" && (string)Get(view, "CurrentProject") == "Named project"
            && (string)Get(view, "MaxTaskTitle") == "Untitled task", "missing conversation titles duplicated a project or lost localization");
        Set(snapshot, "MaxTaskTitle", null); Set(snapshot, "MaxTaskTokens", (long?)0);
        view = View(snapshot, true, "en", out idle);
        Check((string)Get(view, "MaxTaskTitle") == "", "empty history fabricated an unnamed maximum conversation");
        string disabled; view = View(snapshot, false, "zh-CN", out disabled);
        Check((string)Get(view, "CurrentTitle") == "任务监控未启用" && ((IList)Get(view, "Recent")).Count == 0,
            "disabled monitoring retained task content");
        Console.WriteLine("PASS compact drawer mapping: separate project/conversation titles, five recent turns, exact totals, maximum conversation, unknown values and stable display fingerprints.");
    }

    private static void CompletionEvents()
    {
        object options = New("TaskMonitorSettings");
        object gate = New("TaskCompletionNotifications");
        object old = Task("historical", "Completed", "Historical task", "vscode");
        object history = Snapshot(); Set(history, "IsInitialScan", true); Add(history, "Recent", old); Change(history, old, "Completed");
        Check(Collect(gate, history, options) == null, "initial historical completion generated a reminder");
        object replay = Snapshot(); Change(replay, old, "Completed");
        Check(Collect(gate, replay, options) == null, "historical completion was replayed after initialization");
        object task = Task("live-one", "Completed", "Build from VS Code", "codex_vscode");
        object live = Snapshot(); Change(live, task, "Completed"); Change(live, task, "Completed");
        object message = Collect(gate, live, options);
        Check(message != null && (int)Get(message, "Count") == 1 && ((string)Get(message, "Body")).StartsWith("VS Code · "),
            "VS Code completion was missing, duplicated or lost its source");
        Check(Collect(gate, live, options) == null, "same completed turn generated a second reminder");
        object second = Snapshot(); Change(second, Task("live-two", "Completed", "Next turn", "cli"), "Completed");
        Check(Collect(gate, second, options) != null, "another turn in the same thread lost its completion reminder");
        object attention = Snapshot();
        foreach (string state in new string[] { "WaitingForInput", "Failed", "Interrupted", "Stale", "Running" })
            Change(attention, Task("attention-" + state, state, "No balloon", "vscode"), state);
        Check(Collect(gate, attention, options) == null, "non-completion state generated a distracting reminder");
        object unknown = Task("", "Completed", "Unknown identity", "vscode"); Set(unknown, "StartedAtUtc", null);
        object uncertain = Snapshot(); Change(uncertain, unknown, "Completed");
        Check(Collect(gate, uncertain, options) == null, "missing turn identity generated a fabricated task completion");
        Set(options, "NotifyOnCompletion", false);
        object muted = Snapshot(); Change(muted, Task("muted", "Completed", "Muted completion", "vscode"), "Completed");
        Check(Collect(gate, muted, options) == null, "disabled completion preference generated a reminder");
        Set(options, "NotifyOnCompletion", true);
        Check(Collect(gate, muted, options) == null, "re-enabling reminders replayed an old completion");
        object grouped = Snapshot();
        for (int i = 0; i < 4; i++) Change(grouped, Task("batch-" + i, "Completed", new string('x', 240), "vscode"), "Completed");
        message = Collect(gate, grouped, options);
        Check(message != null && (int)Get(message, "Count") == 4 && ((string)Get(message, "Title")).Contains("4") &&
            ((string)Get(message, "Body")).Length <= 240, "batched completion reminder lost count or exceeded balloon text bounds");
        Console.WriteLine("PASS completion reminders: history suppressed, one per real turn, VS Code source, no attention balloons and no replay after preference changes.");
    }

    private static void BoundedCompletionHistory()
    {
        object options = New("TaskMonitorSettings"), gate = New("TaskCompletionNotifications");
        object snapshot = Snapshot(), oldest = null, newest = null;
        for (int i = 0; i < 8194; i++)
        {
            object task = Task("bounded-" + i, "Completed", "Completed turn", "vscode");
            Set(task, "FinishedAtUtc", (DateTimeOffset?)At.AddSeconds(i + 1));
            if (i == 0) oldest = task;
            newest = task; Change(snapshot, task, "Completed");
        }
        object message = Collect(gate, snapshot, options);
        Check(message != null && (int)Get(message, "Count") == 8194, "bounded notification history lost new completions");
        object observed = gate.GetType().GetField("observed", Instance).GetValue(gate);
        Check((int)Get(observed, "Count") == 8192, "completion notification history grew beyond its bound");
        object replay = Snapshot(); Change(replay, oldest, "Completed"); Change(replay, newest, "Completed");
        Check(Collect(gate, replay, options) == null, "retired or recent completion generated a duplicate reminder");
        object fresh = Task("bounded-new", "Completed", "New completion", "vscode");
        Set(fresh, "FinishedAtUtc", (DateTimeOffset?)At.AddSeconds(9000));
        object next = Snapshot(); Change(next, fresh, "Completed");
        Check(Collect(gate, next, options) != null, "bounded history stopped accepting new completions");
        Console.WriteLine("PASS completion history stays at 8192 keys without replaying retired events or blocking fresh completions.");
    }

    private static void HiddenOverlayNotifications()
    {
        object settings = New("MonitorSettings");
        using (Form overlay = (Form)Activator.CreateInstance(TypeOf("OverlayForm"), new object[] { settings }))
        {
            Call(overlay, "HideByUser");
            Check((bool)Get(overlay, "UserHidden"), "fixture did not enter user-hidden state");
            object context = FormatterServices.GetUninitializedObject(TypeOf("MonitorContext"));
            Field(context, "settings", settings); Field(context, "overlay", overlay);
            object next = Snapshot(); Change(next, Task("hidden-live", "Completed", "Finished while hidden", "vscode"), "Completed");
            object message = Call(context, "PrepareTaskNotification", next);
            Check(message != null && (bool)Get(overlay, "UserHidden") && !overlay.Visible,
                "hiding the main window stopped completion collection or reopened the window");
            Check(Call(context, "PrepareTaskNotification", next) == null, "hidden completion was emitted twice");
        }
        Console.WriteLine("PASS user-hidden overlay still collects completed tasks once without showing a window or balloon.");
    }

    [STAThread] private static void Main(string[] args)
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        try
        {
            assembly = Assembly.LoadFrom(args[0]);
            DrawerContent(); CompletionEvents(); BoundedCompletionHistory(); HiddenOverlayNotifications();
        }
        catch (Exception error) { Console.Error.WriteLine("FAIL " + error); Environment.ExitCode = 1; }
    }
}
'@ | Set-Content -LiteralPath $testSource -Encoding UTF8
$csc = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw '.NET Framework compiler was not found.' }
Copy-Item -LiteralPath (Join-Path $repoRoot 'src\app.config') -Destination ($testExe + '.config') -Force
& $csc /nologo /target:exe /win32manifest:"$(Join-Path $repoRoot 'src\app.manifest')" /out:"$testExe" /reference:System.dll /reference:System.Core.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll $testSource
if ($LASTEXITCODE -ne 0) { throw 'Task notification regression compilation failed.' }
& $testExe $monitorExe
if ($LASTEXITCODE -ne 0) { throw 'Task notification regression failed.' }

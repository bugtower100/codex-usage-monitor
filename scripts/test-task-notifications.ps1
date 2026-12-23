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
        Set(task, "Id", "thread-" + turn); Set(task, "TurnId", turn); Set(task, "Title", title);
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
        Check((string)Get(recent[0], "Project") == "Recent project" && (string)Get(recent[1], "Project") == "无项目",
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
        string runningStatus = (string)Get(view, "CurrentStatus");
        Set(current, "AttentionKind", "input"); Set(current, "AttentionDetail", "Which option should I use?");
        Set(current, "AttentionBlocking", (bool?)true); Set(current, "State", State("WaitingForInput"));
        string attention; view = View(snapshot, true, "zh-CN", out attention);
        Check(Get(view, "NoticeKind").ToString() == "Attention" && ((string)Get(view, "NoticeTitle")).Contains("回复")
            && (string)Get(view, "NoticeDetail") == "Which option should I use?", "explicit pending input did not produce an inline actionable notice");
        Set(current, "LastActivityUtc", At.AddHours(3));
        string sameAttention; View(snapshot, true, "zh-CN", out sameAttention);
        Check(sameAttention == attention, "attention timestamp refresh changed a stable inline notice");
        Set(current, "AttentionDetail", "Which destination should I use?");
        string revisedAttention; View(snapshot, true, "zh-CN", out revisedAttention);
        Check(revisedAttention != attention, "attention detail was omitted from the display fingerprint");
        Set(current, "AttentionBlocking", (bool?)false); Set(current, "State", State("Running"));
        Set(current, "AttentionDetail", "");
        view = View(snapshot, true, "zh-CN", out revisedAttention);
        Check(Get(view, "NoticeKind").ToString() == "Attention" && (string)Get(view, "CurrentStatus") == runningStatus
            && ((string)Get(view, "NoticeDetail")).Contains("VS Code"), "a nonblocking question was hidden, claimed paused, or lost its source-aware action");
        Set(current, "AttentionKind", "command-approval"); Set(current, "AttentionBlocking", (bool?)true);
        Set(current, "State", State("WaitingForInput"));
        view = View(snapshot, true, "zh-CN", out revisedAttention);
        Check(((string)Get(view, "NoticeTitle")).Contains("命令"), "explicit command approval was described as a generic question");
        Set(current, "AttentionKind", "unknown"); Set(current, "AttentionBlocking", (bool?)false);
        Set(current, "State", State("Running"));
        view = View(snapshot, true, "zh-CN", out revisedAttention);
        Check(((string)Get(view, "NoticeTitle")).Contains("核对") && (string)Get(view, "CurrentStatus") == runningStatus,
            "bounded attention uncertainty fabricated a definite pending approval or stopped process");
        Set(current, "State", State("Completed"));
        view = View(snapshot, true, "zh-CN", out revisedAttention);
        Check(Get(view, "NoticeKind").ToString() == "None" && (string)Get(view, "CurrentTitle") == "当前没有进行中的任务",
            "leftover attention metadata resurrected a terminal task as current");
        Set(current, "AttentionKind", ""); Set(current, "AttentionDetail", ""); Set(current, "AttentionBlocking", null);
        Set(current, "State", State("Running"));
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

    private static void MissingProjectLabels()
    {
        string[] languages = { "zh-CN", "zh-TW", "en" };
        string[] projects = { "无项目", "無專案", "No project" };
        string[] untitled = { "未命名任务", "未命名工作", "Untitled task" };
        for (int index = 0; index < languages.Length; index++)
        {
            object snapshot = Snapshot();
            object current = Task("no-project-current", "Running", "", "vscode");
            Set(current, "ProjectName", "  "); Set(snapshot, "Current", current);
            object named = Task("no-project-named", "Completed", "A real conversation", "cli");
            Set(named, "ProjectName", null); Set(named, "TurnTokens", Usage(376243));
            object unnamed = Task("no-project-unnamed", "Completed", "", "cli");
            Set(unnamed, "TurnTokens", Usage(431870));
            Add(snapshot, "Recent", named); Add(snapshot, "Recent", unnamed);
            string fingerprint;
            object view = View(snapshot, true, languages[index], out fingerprint);
            IList rows = (IList)Get(view, "Recent");
            Check((string)Get(view, "CurrentProject") == projects[index] &&
                (string)Get(view, "CurrentTitle") == untitled[index],
                "a missing current project was blank or replaced the unnamed conversation title");
            Check(rows.Count == 2 && (string)Get(rows[0], "Project") == projects[index] &&
                (string)Get(rows[1], "Project") == projects[index] &&
                (string)Get(rows[0], "Title") == "A real conversation" && (string)Get(rows[1], "Title") == untitled[index] &&
                (string)Get(rows[0], "Tokens") == "376,243" && (string)Get(rows[1], "Tokens") == "431,870",
                "missing recent projects changed conversation titles or individual token values");
            IList groups = (IList)TypeOf("TaskDrawerRenderer").GetMethod("GroupRecent", Static)
                .Invoke(null, new object[] { view });
            Check(groups.Count == 1 && (string)Get(groups[0], "Project") == projects[index] &&
                ((IList)Get(groups[0], "Rows")).Count == 2,
                "unassigned conversations did not share the localized no-project heading");
            object realProject = Task("real-project", "Completed", "A real conversation", "cli");
            Set(realProject, "ProjectName", projects[index]); Set(realProject, "WorkingDirectory", "C:/Work/" + projects[index]);
            Add(snapshot, "Recent", realProject);
            view = View(snapshot, true, languages[index], out fingerprint);
            groups = (IList)TypeOf("TaskDrawerRenderer").GetMethod("GroupRecent", Static)
                .Invoke(null, new object[] { view });
            Check(groups.Count == 2, "a real directory sharing the no-project label merged with unknown metadata");
            Set(snapshot, "Current", null);
            view = View(snapshot, true, languages[index], out fingerprint);
            Check((string)Get(view, "CurrentProject") == "", "an idle drawer fabricated a no-project current task");
            Set(snapshot, "Current", current);
            view = View(snapshot, false, languages[index], out fingerprint);
            Check((string)Get(view, "CurrentProject") == "" && ((IList)Get(view, "Recent")).Count == 0,
                "disabled monitoring fabricated project headings");
        }
        Console.WriteLine("PASS missing-project labels: three languages, independent conversation titles, exact per-turn tokens and distinct real directories.");
    }

    private static string ProjectKey(string directory)
    {
        object task = Task("identity", "Completed", "Same title", "vscode");
        Set(task, "WorkingDirectory", directory);
        return (string)TypeOf("TaskDrawerContent").GetMethod("ProjectIdentity", Static).Invoke(null, new[] { task });
    }

    private static void ProjectGroupingIdentity()
    {
        Check(ProjectKey(@"C:\Work\OC\") == ProjectKey("c:/work/temp/../OC/./"),
            "equivalent Windows project paths did not share one identity");
        Check(ProjectKey(@"C:\Work\OC") == ProjectKey(@"\\?\C:\Work\OC"),
            "the Windows extended-length prefix split a project");
        Check(ProjectKey(@"\\server\share\OC") == ProjectKey(@"\\?\UNC\SERVER\share\OC\"),
            "equivalent UNC project paths did not share one identity");
        Check(ProjectKey(@"C:\Work\OC") != ProjectKey(@"D:\Other\OC"),
            "different directories with one basename shared an identity");
        Check(ProjectKey("/home/Work/OC") != ProjectKey("/home/work/OC"),
            "case-sensitive directories were merged");
        Check(ProjectKey("/home/work/OC/") == ProjectKey("/home/work/tmp/../OC/./"),
            "equivalent recorded POSIX directories did not share one identity");
        Check(ProjectKey(null) == "" && ProjectKey("   ") == "",
            "missing project metadata produced a manufactured identity");
        object snapshot = Snapshot();
        object first = Task("group-first", "Completed", "Same conversation title", "vscode");
        object second = Task("group-second", "Completed", "Same conversation title", "vscode");
        Set(first, "ProjectName", "OC"); Set(second, "ProjectName", "OC");
        Set(first, "WorkingDirectory", @"C:\Work\OC"); Set(second, "WorkingDirectory", "c:/work/OC/");
        Set(first, "TurnTokens", Usage(12)); Set(second, "TurnTokens", Usage(34));
        Add(snapshot, "Recent", first); Add(snapshot, "Recent", second);
        string before; object view = View(snapshot, true, "zh-CN", out before);
        IList rows = (IList)Get(view, "Recent");
        Check(rows.Count == 2 && (string)Get(rows[0], "ProjectKey") == (string)Get(rows[1], "ProjectKey") &&
            (string)Get(rows[0], "Tokens") == "12" && (string)Get(rows[1], "Tokens") == "34",
            "the mapper lost identity or combined separate tasks with matching titles");
        Set(second, "WorkingDirectory", @"D:\Other\OC");
        string after; view = View(snapshot, true, "zh-CN", out after);
        rows = (IList)Get(view, "Recent");
        Check(before != after && (string)Get(rows[0], "ProjectKey") != (string)Get(rows[1], "ProjectKey"),
            "a path-only project grouping change did not update the display fingerprint");
        Set(second, "ProjectKey", ProjectKey(@"C:\Work\OC")); Set(second, "WorkingDirectory", "");
        string indexed; view = View(snapshot, true, "zh-CN", out indexed);
        rows = (IList)Get(view, "Recent");
        IList groups = (IList)TypeOf("TaskDrawerRenderer").GetMethod("GroupRecent", Static)
            .Invoke(null, new object[] { view });
        Check(indexed == before && groups.Count == 1 && ((IList)Get(groups[0], "Rows")).Count == 2 &&
            (string)Get(rows[0], "Tokens") == "12" && (string)Get(rows[1], "Tokens") == "34",
            "a history row with only a stored project identity split its live group or changed its tokens/fingerprint");
        Set(second, "ProjectKey", ProjectKey(@"D:\Other\OC"));
        string separate; view = View(snapshot, true, "zh-CN", out separate);
        groups = (IList)TypeOf("TaskDrawerRenderer").GetMethod("GroupRecent", Static)
            .Invoke(null, new object[] { view });
        Check(separate == after && groups.Count == 2,
            "stored identities merged different real directories or stopped updating the display fingerprint");
        Console.WriteLine("PASS project grouping identity: canonical recorded paths, live/history parity, separate same-name folders, exact per-task tokens and stable fingerprints.");
    }

    // Loading the WinForms subclass requires the Windows net48 runtime. Keep
    // this native UI gate separate from the pure data checks used in previews.
    private static void ProjectGroupingOverlayGate()
    {
        object view = New("TaskDrawerView"), row = New("TaskDrawerRow");
        Set(row, "Project", "OC"); Set(row, "ProjectKey", "windows:C:/WORK/OC");
        Set(row, "Title", "A conversation"); Set(row, "Tokens", "12"); Add(view, "Recent", row);
        MethodInfo keyMethod = TypeOf("OverlayForm").GetMethod("DrawerContentKey", Static);
        string before = (string)keyMethod.Invoke(null, new[] { view });
        Set(row, "ProjectKey", "windows:D:/OTHER/OC");
        string after = (string)keyMethod.Invoke(null, new[] { view });
        Check(before != after, "the overlay's content gate ignored project membership changes");
        ((IList)Get(view, "Recent")).Insert(0, null);
        Check(after == (string)keyMethod.Invoke(null, new[] { view }),
            "null task entries changed the overlay fingerprint without changing its visible content");
        Console.WriteLine("PASS project grouping overlay gate: path-only grouping changes redraw; invisible null records do not.");
    }

    private static void ConcurrentTaskViews()
    {
        object snapshot = Snapshot();
        object running = Task("parallel-running", "Running", "Build models", "vscode");
        object waiting = Task("parallel-waiting", "WaitingForInput", "Review document", "vscode");
        Set(waiting, "AttentionKind", "input"); Set(waiting, "AttentionDetail", "Choose a format");
        Set(running, "TurnTokens", Usage(987654)); Set(waiting, "TurnTokens", Usage(123456));
        Set(snapshot, "Current", running); Add(snapshot, "Tasks", running); Add(snapshot, "Tasks", waiting);
        Add(snapshot, "Recent", running); Add(snapshot, "Recent", waiting);
        object child = Task("parallel-child", "Running", "Internal review", "subagent"); Add(snapshot, "Tasks", child);
        string before; object view = View(snapshot, true, "zh-CN", out before);
        IList others = (IList)Get(view, "OtherActive");
        Check((string)Get(view, "CurrentTitle") == "Review document" && others.Count == 1
            && (string)Get(others[0], "CurrentTitle") == "Build models" && (string)Get(others[0], "CurrentTokens") == "987,654",
            "Parallel current cards lost a main conversation, exact tokens, or attention priority");
        Check(((string)Get(view, "ActiveSummary")).Contains("2") && ((string)Get(view, "ActiveSummary")).Contains("1")
            && ((IList)Get(view, "Recent")).Count == 0, "Collapsed summary or recent history hid the parallel task count");
        Set(running, "TurnTokens", Usage(987655)); string changed; View(snapshot, true, "zh-CN", out changed);
        Check(before != changed, "A non-focused running task's token update did not invalidate the view");
        Set(running, "State", State("Completed")); view = View(snapshot, true, "zh-CN", out changed);
        Check(((IList)Get(view, "OtherActive")).Count == 0 && (string)Get(view, "ActiveSummary") == "",
            "A completed conversation remained in the active cards or task count");
        Console.WriteLine("PASS concurrent task cards: all main tasks, attention priority, exact tokens, counts and independent refresh.");
    }

    private static void RelativeTokenBars()
    {
        object snapshot = Snapshot();
        long?[] tokens = { 2000000, 1000000, 0, null, Int64.MaxValue };
        for (int i = 0; i < tokens.Length; i++)
        {
            object task = Task("bar-" + i, "Completed", "Usage " + i, "vscode");
            if (tokens[i].HasValue) Set(task, "TurnTokens", Usage(tokens[i].Value));
            Add(snapshot, "Recent", task);
        }
        string fingerprint; object view = View(snapshot, true, "zh-CN", out fingerprint);
        IList recent = (IList)Get(view, "Recent");
        Check((string)Get(recent[0], "Tokens") == "2,000,000" && (double)Get(recent[4], "UsageRatio") == 1
            && (double)Get(recent[0], "UsageRatio") == 2000000d / Int64.MaxValue
            && (double)Get(recent[1], "UsageRatio") == 1000000d / Int64.MaxValue,
            "Relative bars changed precise totals, overflowed, or used a quota denominator");
        Check((double)Get(recent[2], "UsageRatio") == 0 && Get(recent[3], "UsageRatio") == null,
            "Zero usage and unavailable usage must remain distinct");
        Console.WriteLine("PASS relative token bars: exact values retained, same-list maximum, large totals, zero and unknown values.");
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
        object second = Snapshot(); object nextTurn = Task("live-two", "Completed", "Next turn", "cli");
        Set(nextTurn, "Id", Get(task, "Id")); Change(second, nextTurn, "Completed");
        Check(Collect(gate, second, options) != null, "another turn in the same thread lost its completion reminder");
        object attention = Snapshot();
        foreach (string state in new string[] { "WaitingForInput", "Failed", "Interrupted", "Stale", "Running" })
            Change(attention, Task("attention-" + state, state, "No balloon", "vscode"), state);
        Check(Collect(gate, attention, options) == null, "non-completion state generated a distracting reminder");
        object childDone = Snapshot();
        Change(childDone, Task("internal-agent", "Completed", "", "subagent"), "Completed");
        object nested = Task("nested-agent", "Completed", "Internal review", "vscode");
        Set(nested, "ParentThreadId", "parent-thread"); Change(childDone, nested, "Completed");
        Check(Collect(gate, childDone, options) == null, "an internal agent generated a main task completion reminder");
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

    private static object InlineView(object context, object snapshot, object settings)
    {
        Field(context, "taskSnapshot", snapshot);
        string ignored;
        object view = View(snapshot, (bool)Get(Get(settings, "Tasks"), "Enabled"), "zh-CN", out ignored);
        Call(context, "ApplyInlineTaskNotice", view);
        return view;
    }

    private static void InlineNotices()
    {
        object settings = New("MonitorSettings"); Set(settings, "Language", "zh-CN");
        object options = Get(settings, "Tasks");
        object context = FormatterServices.GetUninitializedObject(TypeOf("MonitorContext"));
        Field(context, "settings", settings);
        object completed = Task("inline-finished", "Completed", "Completed conversation", "vscode");
        Set(completed, "ProjectName", "Autumn project"); Set(completed, "TurnTokens", Usage(456789));
        object first = Snapshot(); Change(first, completed, "Completed"); Add(first, "Recent", completed);
        Field(context, "taskSnapshot", first); Call(context, "NotifyTaskChanges", first);
        object view = InlineView(context, first, settings);
        Check(Get(view, "NoticeKind").ToString() == "Completed" && ((string)Get(view, "NoticeTitle")).Contains("完成")
            && ((string)Get(view, "NoticeDetail")).Contains("Completed conversation")
            && ((string)Get(view, "NoticeDetail")).Contains("Autumn project")
            && ((string)Get(view, "NoticeDetail")).Contains("456,789"), "a live completion did not persist an exact-token inline reminder");
        string title = (string)Get(view, "NoticeTitle"), detail = (string)Get(view, "NoticeDetail");
        Set(first, "ScannedAtUtc", At.AddMinutes(5)); Call(context, "NotifyTaskChanges", first);
        view = InlineView(context, first, settings);
        Check((string)Get(view, "NoticeTitle") == title && (string)Get(view, "NoticeDetail") == detail,
            "an unchanged scan replaced or cleared a persistent inline completion");

        object running = Task("inline-next", "Running", "Next conversation", "vscode");
        Set(first, "Current", running);
        view = InlineView(context, first, settings);
        Check(Get(view, "NoticeKind").ToString() == "None", "a new current task retained the previous completion banner");
        Call(context, "NotifyTaskChanges", first); view = InlineView(context, first, settings);
        Check(Get(view, "NoticeKind").ToString() == "None", "an already consumed completion reflashed after a new task started");

        object second = Snapshot(); Set(second, "Current", running);
        object other = Task("inline-other-finished", "Completed", "Another completed conversation", "vscode");
        Set(other, "TurnTokens", Usage(1234)); Change(second, other, "Completed");
        Field(context, "taskSnapshot", second); Call(context, "NotifyTaskChanges", second);
        view = InlineView(context, second, settings);
        Check(Get(view, "NoticeKind").ToString() == "None" && (string)Get(view, "CurrentStatus") == "执行中",
            "another completion overrode the still-running current task in the collapsed summary");
        Set(running, "AttentionKind", "input"); Set(running, "AttentionDetail", "Choose the output format");
        Set(running, "AttentionBlocking", (bool?)false);
        Field(context, "taskSnapshot", second); Call(context, "NotifyTaskChanges", second);
        view = InlineView(context, second, settings);
        Check(Get(view, "NoticeKind").ToString() == "Attention" && ((string)Get(view, "NoticeTitle")).Contains("回复")
            && (string)Get(view, "NoticeDetail") == "Choose the output format", "a completion displaced an unresolved actionable request");
        Set(options, "NotifyOnAttention", false); view = InlineView(context, second, settings);
        Check(Get(view, "NoticeKind").ToString() == "Attention", "notification preference hid real unresolved task state");
        Set(running, "AttentionKind", ""); Set(running, "AttentionDetail", ""); Set(running, "AttentionBlocking", null);
        view = InlineView(context, second, settings);
        Check(Get(view, "NoticeKind").ToString() == "None", "resolved attention restored an old completion over a running task");

        Set(options, "NotifyOnCompletion", false); view = InlineView(context, second, settings);
        Check(Get(view, "NoticeKind").ToString() == "None", "disabling completion reminders retained an old inline reminder");
        object muted = Snapshot(); Change(muted, Task("inline-muted", "Completed", "Muted completion", "vscode"), "Completed");
        Field(context, "taskSnapshot", muted); Call(context, "NotifyTaskChanges", muted);
        Set(options, "NotifyOnCompletion", true); Call(context, "NotifyTaskChanges", muted);
        view = InlineView(context, muted, settings);
        Check(Get(view, "NoticeKind").ToString() == "None", "re-enabling reminders replayed a completion consumed while disabled");

        object last = Snapshot(); Change(last, Task("inline-before-disable", "Completed", "Before disabling tasks", "vscode"), "Completed");
        Field(context, "taskSnapshot", last); Call(context, "NotifyTaskChanges", last);
        Set(options, "Enabled", false); view = InlineView(context, last, settings);
        Check(Get(view, "NoticeKind").ToString() == "None", "disabled task monitoring retained an inline notice");
        Set(options, "Enabled", true); Call(context, "NotifyTaskChanges", last); view = InlineView(context, last, settings);
        Check(Get(view, "NoticeKind").ToString() == "None", "re-enabled monitoring restored a consumed completion notice");
        Console.WriteLine("PASS inline notices: persistent exact-token completions, stable duplicate scans, new-task clearing, attention priority, nonblocking requests and preference/disable cleanup.");
    }

    private static void SingleTaskApprovalRefresh()
    {
        object task = Task("solo-approval", "Running", "Single conversation", "vscode");
        Set(task, "TurnTokens", Usage(1234));
        object snapshot = Snapshot(); Set(snapshot, "Current", task); Add(snapshot, "Tasks", task);
        string runningKey; object view = View(snapshot, true, "zh-CN", out runningKey);
        using (Form overlay = (Form)Activator.CreateInstance(TypeOf("OverlayForm"), new object[] { New("MonitorSettings") }))
        {
            Call(overlay, "SetTaskDrawerView", view);
            Set(task, "State", State("WaitingForInput")); Set(task, "AttentionKind", "approval"); Set(task, "AttentionBlocking", (bool?)true);
            string waitingKey; view = View(snapshot, true, "zh-CN", out waitingKey);
            Check(waitingKey != runningKey && (string)Get(view, "NoticeTitle") == "等待你批准" &&
                ((string)Get(view, "NoticeDetail")).Contains("VS Code") && ((IList)Get(view, "OtherActive")).Count == 0,
                "Single-task status change without token or timestamp changes did not update its approval notice");
            Call(overlay, "SetTaskDrawerView", view);
            Check((string)overlay.GetType().GetField("taskSummary", Instance).GetValue(overlay) == "等待你批准",
                "Collapsed single-task summary did not show the runtime approval");
            Call(overlay, "SetTaskDrawerExpanded", true);
            Check(Get(overlay, "TaskDrawerExpanded").Equals(true) && (string)Get(view, "CurrentStatus") == "等待你批准",
                "Expanded task disagreed with the collapsed approval state");
            Set(task, "State", State("Running")); Set(task, "AttentionKind", ""); Set(task, "AttentionBlocking", null);
            string resumedKey; view = View(snapshot, true, "zh-CN", out resumedKey);
            Call(overlay, "SetTaskDrawerView", view); Call(overlay, "SetTaskDrawerExpanded", false);
            Check(resumedKey == runningKey && Get(view, "NoticeKind").ToString() == "None" &&
                (string)overlay.GetType().GetField("taskSummary", Instance).GetValue(overlay) == "执行中 · 1,234 Token",
                "Resolved single-task approval remained in the drawer or collapsed summary");
        }
        Console.WriteLine("PASS single-task approval: unchanged tokens and log timestamps, collapsed/expanded notice and exact resolution.");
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
            DrawerContent(); MissingProjectLabels(); ProjectGroupingIdentity(); ProjectGroupingOverlayGate();
            ConcurrentTaskViews(); RelativeTokenBars(); CompletionEvents(); BoundedCompletionHistory(); InlineNotices(); SingleTaskApprovalRefresh(); HiddenOverlayNotifications();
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

[CmdletBinding()]
param(
    [string]$CompilerPath = '',
    [string]$RuntimePath = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$testDirectory = Join-Path $repoRoot '.build\task-activity-test'
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
$testSource = Join-Path $testDirectory 'TaskActivityRegression.cs'
$testExe = Join-Path $testDirectory 'TaskActivityRegression.exe'
@'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Web.Script.Serialization;
using CodexRateMonitorNative;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class TaskActivityRegression
{
    private static readonly DateTimeOffset Now = new DateTimeOffset(2030, 1, 2, 12, 0, 0, TimeSpan.Zero);
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer();
    private static readonly Encoding Utf8 = new UTF8Encoding(false);
    private static int checks;
    private static void Check(bool condition, string message)
    { checks++; if (!condition) throw new Exception(message); }
    private static Dictionary<string, object> D(params object[] pairs)
    {
        var result = new Dictionary<string, object>();
        for (int i = 0; i < pairs.Length; i += 2) result[(string)pairs[i]] = pairs[i + 1];
        return result;
    }
    private static string Record(string kind, object payload, int second)
    { return Json.Serialize(D("timestamp", Now.AddSeconds(second).ToString("O"), "type", kind, "payload", payload)); }
    private static string Event(string kind, int second, params object[] pairs)
    { var payload = D(pairs); payload["type"] = kind; return Record("event_msg", payload, second); }
    private static Dictionary<string, object> Usage(long total, long input, long cached, long output, long reasoning)
    { return D("total_tokens", total, "input_tokens", input, "cached_input_tokens", cached, "output_tokens", output, "reasoning_output_tokens", reasoning); }
    private static string Tokens(int second, long total, long input, long cached, long output, long reasoning)
    { return Event("token_count", second, "info", D("total_token_usage", Usage(total, input, cached, output, reasoning), "last_token_usage", Usage(20, 12, 8, 8, 4))); }
    private static void Feed(TaskLogParser parser, string line)
    { parser.ConsumeLine(line, Now.AddHours(2)); }
    private static void Append(string file, string text)
    {
        using (var stream = new FileStream(file, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete))
        { byte[] bytes = Utf8.GetBytes(text); stream.Write(bytes, 0, bytes.Length); }
    }

    private static void ParserAndAccounting()
    {
        var parser = new TaskLogParser("fallback", true);
        Check(parser.Activity.Tokens == null, "No usage must stay unknown, not zero");
        Feed(parser, Record("session_meta", D("id", "thread-one", "cwd", "C:\\work\\autumn", "originator", "codex_cli_rs"), -20));
        Check(parser.Activity.Id == "thread-one" && parser.Activity.ProjectName == "autumn", "Session metadata was not read");
        Feed(parser, Record("turn_context", D("cwd", "C:\\work\\autumn", "model", "gpt-test"), -10));
        Check(parser.Activity.State == TaskActivityState.Unknown, "Replayed turn_context must not imply a running task");
        Feed(parser, Event("task_started", 0, "turn_id", "turn-one"));
        Feed(parser, Event("user_message", 1, "message", "Build a warm glass task panel"));
        Check(parser.Activity.Title == "Build a warm glass task panel", "Task title missing");
        Check(parser.Activity.StartedAtUtc == Now, "Elapsed time must start from task_started");
        Feed(parser, Tokens(2, 100, 80, 60, 20, 10));
        Feed(parser, Tokens(3, 100, 80, 60, 20, 10));
        Check(parser.Activity.Tokens.TotalTokens == 100, "Cumulative snapshots were counted twice");
        Check(parser.Activity.TurnTokens.TotalTokens == 100, "First complete-history turn delta is wrong");
        Check(parser.Activity.Tokens.CachedInputTokens == 60 && parser.Activity.Tokens.ReasoningOutputTokens == 10,
            "Subset token counts must be preserved separately");
        Check(parser.Activity.Tokens.TotalTokens != 170, "Cached and reasoning subsets must not be added to total");
        Check(parser.Activity.LastTokens.TotalTokens == 20, "Last request was confused with turn or session totals");
        Feed(parser, Event("token_count", 4, "info", null, "rate_limits", D("primary", null)));
        Check(parser.Activity.Tokens.TotalTokens == 100, "Rate-limit-only update erased known token counts");
        Feed(parser, Event("task_complete", 5, "turn_id", "turn-one"));
        Check(parser.Activity.State == TaskActivityState.Completed && parser.Activity.FinishedAtUtc == Now.AddSeconds(5), "Completion missing");
        Feed(parser, Event("turn_started", 6, "turn_id", "turn-two"));
        Feed(parser, Tokens(7, 170, 130, 90, 40, 14));
        Check(parser.Activity.TurnTokens.TotalTokens == 70, "Turn delta must subtract previous session snapshot");
        Feed(parser, Event("task_started", 8, "turn_id", "turn-two"));
        Feed(parser, Tokens(9, 180, 135, 90, 45, 15));
        Check(parser.Activity.TurnTokens.TotalTokens == 80 && parser.Activity.StartedAtUtc == Now.AddSeconds(6), "Duplicate starts reset accounting");
        Feed(parser, Event("task_complete", 10, "turn_id", "turn-one"));
        Check(parser.Activity.State == TaskActivityState.Running, "An old turn's completion terminated the current turn");
        Feed(parser, Record("response_item", D("type", "message", "role", "assistant", "content", new[] { D("type", "output_text", "text", "task_complete turn-two") }), 11));
        Check(parser.Activity.State == TaskActivityState.Running, "Model prose was interpreted as an event");
        Feed(parser, Event("stream_error", 12, "message", "retrying"));
        Check(parser.Activity.State == TaskActivityState.Running, "A retriable stream error became task failure");
        Feed(parser, Tokens(13, 30, 20, 10, 10, 5));
        Check(parser.Activity.TurnTokens == null, "Accounting reset yielded a fabricated or negative turn delta");
        Feed(parser, Tokens(14, 40, 25, 10, 15, 6));
        Check(parser.Activity.TurnTokens == null, "Accounting epoch reset was silently treated as zero baseline");
        Feed(parser, Event("turn_complete", 15, "turn_id", "turn-two", "error", D("message", "failed")));
        Check(parser.Activity.State == TaskActivityState.Failed, "Explicit terminal error missing");
        Feed(parser, Event("task_started", 16, "turn_id", "turn-three"));
        Feed(parser, Event("turn_aborted", 17, "turn_id", "turn-three", "reason", "interrupted"));
        Check(parser.Activity.State == TaskActivityState.Interrupted, "Interruption misclassified");
        Feed(parser, "{bad json");
        Check(parser.InvalidRecords == 1 && parser.Activity.State == TaskActivityState.Interrupted, "Malformed record damaged existing state");
    }

    private static void WaitingAndPlans()
    {
        var parser = new TaskLogParser("thread", true);
        Feed(parser, Event("task_started", 0, "turn_id", "turn"));
        var plan = D("plan", new object[] { D("step", "Read source", "status", "completed"), D("step", "Build UI", "status", "in_progress"), D("step", "Bad status", "status", "99%") });
        Feed(parser, Record("response_item", D("type", "function_call", "name", "functions.update_plan", "call_id", "plan-call", "arguments", Json.Serialize(plan)), 1));
        Check(parser.Activity.Plan.Count == 2 && parser.Activity.Plan[1].Status == "in_progress", "Explicit plan steps were not parsed safely");
        Feed(parser, Record("response_item", D("type", "function_call", "name", "request_user_input", "call_id", "question", "arguments", "{}"), 2));
        Check(parser.Activity.State == TaskActivityState.WaitingForInput, "Recorded user-input request not surfaced");
        Feed(parser, Record("response_item", D("type", "function_call_output", "call_id", "other", "output", "done"), 3));
        Check(parser.Activity.State == TaskActivityState.WaitingForInput, "Unrelated parallel tool response cleared waiting");
        Feed(parser, Record("response_item", D("type", "function_call_output", "call_id", "question", "output", "answer"), 4));
        Check(parser.Activity.State == TaskActivityState.Running, "Matched user response did not clear waiting");
        Feed(parser, Event("task_started", 5, "turn_id", "next"));
        Check(parser.Activity.Plan.Count == 0, "A new turn inherited stale plan steps");
        parser.MarkHistoryGap();
        Feed(parser, Tokens(6, 900, 700, 500, 200, 100));
        Check(parser.Activity.State == TaskActivityState.Unknown && parser.Activity.TurnTokens == null
            && parser.Activity.HasLimitedHistory, "Tail-only history invented task state or turn accounting");
        Feed(parser, Event("user_message", 7, "message", "<environment_context>not a title</environment_context>"));
        Check(parser.Activity.Title.Length == 0, "Environment instructions leaked into task title");
        var missingTime = new TaskLogParser("missing", true);
        missingTime.ConsumeLine(Json.Serialize(D("type", "event_msg", "payload", D("type", "task_started", "turn_id", "missing-time"))), Now);
        Check(!missingTime.Activity.StartedAtUtc.HasValue && missingTime.Activity.StateObservedAtUtc == default(DateTimeOffset),
            "Missing timestamps fabricated a start time usable for notifications");
    }

    private static void FileTailingAndNotifications()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-task-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        string path = Path.Combine(sessions, "rollout-test.jsonl");
        File.WriteAllText(path, Record("session_meta", D("id", "live", "cwd", "C:\\work\\example"), -100) + "\n"
            + Event("task_started", 0, "turn_id", "live-turn") + "\n", Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, Now.AddSeconds(-1)))
            {
                TaskActivitySnapshot first = monitor.ScanNow(Now.AddSeconds(1));
                Check(first.IsInitialScan && first.Tasks.Count == 1 && first.Changes.Count == 0, "Startup sent old task notifications");
                string tokens = Tokens(2, 120, 100, 80, 20, 10);
                Append(path, tokens.Substring(0, tokens.Length / 2));
                TaskActivitySnapshot partial = monitor.ScanNow(Now.AddSeconds(3));
                Check(partial.Tasks[0].Tokens == null, "Partial JSON line was processed");
                Append(path, tokens.Substring(tokens.Length / 2) + "\n");
                TaskActivitySnapshot completedLine = monitor.ScanNow(Now.AddSeconds(4));
                Check(completedLine.Tasks[0].Tokens.TotalTokens == 120, "Completed partial line was lost");
                Append(path, Event("request_user_input", 5, "call_id", "wait") + "\n");
                TaskActivitySnapshot waiting = monitor.ScanNow(Now.AddSeconds(6));
                Check(waiting.Changes.Count == 1 && waiting.Changes[0].Kind == "attention", "Live attention change not reported once");
                Check(monitor.ScanNow(Now.AddSeconds(7)).Changes.Count == 0, "Unchanged attention state was notified again");
                Append(path, Record("response_item", D("type", "function_call_output", "call_id", "wait", "output", "ok"), 8) + "\n");
                Check(monitor.ScanNow(Now.AddSeconds(9)).Tasks[0].State == TaskActivityState.Running, "Waiting did not resume");
                string finish = Event("task_complete", 10, "turn_id", "live-turn");
                Append(path, finish + "\n");
                TaskActivitySnapshot done = monitor.ScanNow(Now.AddSeconds(11));
                Check(done.Changes.Count == 1 && done.Changes[0].State == TaskActivityState.Completed, "Live completion notification missing");
                Append(path, Event("task_complete", 12, "turn_id", "live-turn") + "\n");
                Check(monitor.ScanNow(Now.AddSeconds(13)).Changes.Count == 0, "Duplicate terminal record notified again");
                TaskActivitySnapshot isolated = monitor.GetSnapshot(); isolated.Tasks[0].Title = "mutated consumer";
                Check(monitor.GetSnapshot().Tasks[0].Title != "mutated consumer", "Consumer mutated shared monitor state");
                Append(path, Event("task_started", 14, "turn_id", "next-turn") + "\n");
                TaskActivitySnapshot stale = monitor.ScanNow(Now.AddMinutes(7));
                Check(stale.Tasks[0].State == TaskActivityState.Stale && stale.Changes.Count == 0, "Silence fabricated failure or completion");
                File.WriteAllText(path, Record("session_meta", D("id", "live", "cwd", "C:\\work\\replacement"), 20) + "\n"
                    + Event("task_complete", 21, "turn_id", "replacement") + "\n", Utf8);
                TaskActivitySnapshot replaced = monitor.ScanNow(Now.AddMinutes(8));
                Check(replaced.Tasks[0].Tokens == null && replaced.Changes.Count == 0, "Replaced log retained old accounting or notified history");
            }
            using (var restarted = new TaskActivityMonitor(root, Now.AddMinutes(9)))
            {
                Check(restarted.ScanNow(Now.AddMinutes(10)).Changes.Count == 0, "Restart replayed historical completions");
                Check(restarted.ScanNow(Now.AddMinutes(11)).Changes.Count == 0, "Second scan replayed historical completions");
            }
            string large = Path.Combine(sessions, "rollout-large.jsonl");
            File.WriteAllText(large, Record("session_meta", D("id", "large"), -100) + "\n"
                + Event("task_started", 0, "turn_id", "large-turn") + "\n"
                + new String('x', 1300000) + "\n" + Tokens(5, 500, 400, 300, 100, 50) + "\n", Utf8);
            using (var bounded = new TaskActivityMonitor(root, Now.AddMinutes(12)))
            {
                TaskActivity item = bounded.ScanNow(Now.AddMinutes(13)).Tasks.First(t => t.Id == "large");
                Check(item.HasLimitedHistory && item.Tokens.TotalTokens == 500 && item.TurnTokens == null,
                    "Bounded tail lost the latest cumulative snapshot or invented a turn delta");
            }
        }
        finally { Directory.Delete(root, true); }
        using (var missing = new TaskActivityMonitor(root, Now))
        { Check(!missing.ScanNow(Now).IsAvailable && missing.GetSnapshot().Tasks.Count == 0, "Missing data source must stay an empty, unavailable snapshot"); }
    }

    private static string RecordAt(string kind, object payload, DateTimeOffset at)
    { return Json.Serialize(D("timestamp", at.ToString("O"), "type", kind, "payload", payload)); }
    private static string EventAt(string kind, DateTimeOffset at, params object[] pairs)
    { var payload = D(pairs); payload["type"] = kind; return RecordAt("event_msg", payload, at); }
    private static string TokensAt(DateTimeOffset at, long total)
    { return EventAt("token_count", at, "info", D("total_token_usage", Usage(total, total, 0, 0, 0))); }

    private static void TurnsAndCompletedAliases()
    {
        var parser = new TaskLogParser("vscode", true);
        Feed(parser, Record("session_meta", D("id", "vscode-session", "source", "vscode"), -1));
        for (int i = 0; i < 8; i++)
        {
            Feed(parser, Event("task_started", i * 5, "turn_id", "turn-" + i));
            Feed(parser, Event("user_message", i * 5 + 1, "message", "Task " + i));
            Feed(parser, Tokens(i * 5 + 2, (i + 1) * 100, (i + 1) * 80, 0, (i + 1) * 20, 0));
            Feed(parser, Event("turn_completed", i * 5 + 3, "turn_id", "turn-" + i));
        }
        List<TaskActivity> turns = parser.GetTurns().ToList();
        Check(turns.Count == 6 && turns.Select(t => t.Key).Distinct().Count() == 6,
            "Parser must retain distinct bounded turn rows, not a single mutable session row");
        Check(turns.All(t => t.TurnTokens.TotalTokens == 100 && t.State == TaskActivityState.Completed),
            "VS Code turn_completed records or per-turn deltas were lost");
        Check(turns.First().Title == "Task 2" && turns.Last().Title == "Task 7" && turns.All(t => t.Source == "vscode"),
            "Turn titles and VS Code source must remain attached to their own rows");
        string key = parser.Activity.Key;
        Feed(parser, Event("task_started", 50, "turn_id", "turn-7"));
        Check(parser.Activity.Key == key && parser.Activity.State == TaskActivityState.Completed && parser.Activity.TurnTokens.TotalTokens == 100,
            "A replayed start reopened a completed turn or changed its stable key");
        Feed(parser, Event("task_started", 51, "turn_id", "turn-8"));
        Check(parser.Activity.Title.Length == 0 && parser.Activity.TurnTokens == null,
            "A new turn inherited the preceding task title or tokens");
        Feed(parser, Event("user_message", 52, "message", "Task eight"));
        Feed(parser, Event("task_complete", 53, "turn_id", "turn-8"));
        Feed(parser, Event("user_message", 54, "message", "Queued task nine"));
        Check(parser.Activity.Title == "Task eight", "A queued next prompt relabeled the completed task");
        Feed(parser, Event("task_started", 55, "turn_id", "turn-9"));
        Feed(parser, Event("user_message", 56, "message", "Queued task nine"));
        Feed(parser, Event("user_message", 57, "message", "yes proceed"));
        Check(parser.Activity.Title == "Queued task nine", "A prompt before task_started was lost, or an answer replaced the task title");
        var reset = new TaskLogParser("component-reset", true);
        Feed(reset, Event("task_started", 0, "turn_id", "reset"));
        Feed(reset, Tokens(1, 100, 80, 0, 20, 0));
        Feed(reset, Tokens(2, 120, 50, 0, 70, 0));
        Feed(reset, Tokens(3, 200, 100, 0, 100, 0));
        Check(reset.Activity.TurnTokens == null && reset.Activity.TokenHistoryIncomplete,
            "A component counter rollback must permanently invalidate this turn's baseline");
        var anonymous = new TaskLogParser("anonymous", true);
        Feed(anonymous, Event("task_started", 0)); string anonymousKey = anonymous.Activity.Key;
        Feed(anonymous, Event("task_started", 0));
        Check(anonymous.Activity.Key == anonymousKey && anonymous.Activity.StartedAtUtc == Now,
            "Timestamp-identified starts must be stable and idempotent");
    }

    private static void DrawerAndLiveCompletionBatch()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-drawer-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        string path = Path.Combine(sessions, "vscode.jsonl");
        File.WriteAllText(path, Record("session_meta", D("id", "vscode", "source", "vscode"), -10) + "\n"
            + Event("task_started", 0, "turn_id", "one") + "\n" + Event("user_message", 0, "message", "First task") + "\n"
            + Tokens(1, 100, 80, 0, 20, 0) + "\n", Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, Now.AddSeconds(-1), TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot first = monitor.ScanNow(Now.AddSeconds(1));
                Check(first.Current != null && first.Current.TurnId == "one" && first.Recent.Count == 0 && first.Changes.Count == 0,
                    "The drawer must expose one real current turn without replaying startup history");
                Append(path, Event("task_complete", 2, "turn_id", "one") + "\n"
                    + Event("task_started", 3, "turn_id", "two") + "\n"
                    + Event("user_message", 4, "message", "Second task") + "\n"
                    + Tokens(5, 130, 100, 0, 30, 0) + "\n"
                    + Event("turn_completed", 6, "turn_id", "two") + "\n"
                    + Event("turn_completed", 7, "turn_id", "two") + "\n");
                TaskActivitySnapshot done = monitor.ScanNow(Now.AddSeconds(8));
                Check(done.Changes.Count == 2 && done.Changes.Select(c => c.Task.Key).Distinct().Count() == 2,
                    "Two explicit completions between scans must each notify once");
                Check(done.Current == null && done.Recent.Count == 1 && done.Recent[0].Title == "Second task"
                    && done.Recent[0].TurnTokens.TotalTokens == 30,
                    "Recent must select the latest turn of each conversation without combining token totals");
                Check(done.WeekTokens == 130 && done.MonthTokens == 130 && done.MaxTaskTokens == 100 && !done.StatisticsPartial,
                    "Statistics must count unique turns without adding session snapshots repeatedly");
                Append(path, Event("task_started", 9, "turn_id", "three") + "\n" + Tokens(10, 130, 100, 0, 30, 0) + "\n");
                TaskActivitySnapshot running = monitor.ScanNow(Now.AddSeconds(11));
                Check(running.Current != null && running.Current.TurnId == "three" && running.Current.TurnTokens.TotalTokens == 0,
                    "A recorded zero-token turn must remain distinguishable from unknown tokens");
                Check(running.Recent.Count == 0 && running.WeekTokens == 130 && running.Changes.Count == 0,
                    "An unchanged cumulative snapshot was added twice or startup was treated as completion");
                TaskActivitySnapshot copy = monitor.GetSnapshot(); copy.Current.Title = "consumer edit"; copy.Recent.Clear();
                Check(monitor.GetSnapshot().Current.Title != "consumer edit" && monitor.GetSnapshot().Recent.Count == 0,
                    "Current and recent rows must be isolated from snapshot consumers");
                string delayed = Event("turn_completed", 12, "turn_id", "three");
                Append(path, delayed.Substring(0, delayed.Length / 2));
                Check(monitor.ScanNow(Now.AddSeconds(14)).Changes.Count == 0,
                    "A half-written completion record must not emit a notification");
                Check(monitor.ScanNow(Now.AddSeconds(20)).Changes.Count == 0,
                    "Repeated scans must not complete an unfinished JSON line");
                Append(path, delayed.Substring(delayed.Length / 2) + "\n");
                TaskActivitySnapshot late = monitor.ScanNow(Now.AddSeconds(21));
                Check(late.Changes.Count == 1 && late.Changes[0].Task.TurnId == "three",
                    "A delayed but real completion must survive intervening empty scans");
                Append(path, Event("task_started", 22, "turn_id", "four") + "\n");
                monitor.ScanNow(Now.AddSeconds(23));
                TaskActivitySnapshot stale = monitor.ScanNow(Now.AddMinutes(6));
                Check(stale.Current == null && stale.Recent.Any(t => t.TurnId == "four" && t.State == TaskActivityState.Stale)
                    && stale.Changes.Count == 0, "Silent old turns must leave Current without a fabricated completion");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static void ConcurrentConversations()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-concurrent-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        try
        {
            for (int i = 0; i < 3; i++)
                File.WriteAllText(Path.Combine(sessions, i + ".jsonl"), Record("session_meta", D("id", "parallel-" + i,
                    "cwd", "C:\\work\\Project" + i), -10) + "\n"
                    + Event("task_started", i, "turn_id", "turn") + "\n"
                    + Event("user_message", i, "message", "Concurrent task " + i) + "\n"
                    + Tokens(i + 1, 100 + i, 100 + i, 0, 0, 0) + "\n", Utf8);
            string output = PaddedRecord("response_item", D("type", "function_call_output", "call_id", "long-output"),
                "output", 200000, 3) + "\n";
            for (int i = 0; i < 8; i++) Append(Path.Combine(sessions, "1.jsonl"), output);
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot running = monitor.ScanNow(Now.AddSeconds(4));
                Check(running.Tasks.Count(t => t.State == TaskActivityState.Running) == 3 && running.Recent.Count == 0,
                    "Parallel active conversations must all stay out of the recent-history section");
                Check(running.Tasks.Single(t => t.Id == "parallel-1").Title == "Concurrent task 1",
                    "A concurrent task whose start is outside the tail lost its recovered identity");
                Append(Path.Combine(sessions, "0.jsonl"), Event("request_user_input", 5, "call_id", "question") + "\n");
                TaskActivitySnapshot waiting = monitor.ScanNow(Now.AddSeconds(6));
                Check(waiting.Current.Id == "parallel-0" && waiting.Tasks.Count(t => t.State == TaskActivityState.Running) == 2
                    && waiting.Tasks.Count(t => t.State == TaskActivityState.WaitingForInput) == 1 && waiting.Recent.Count == 0,
                    "Attention focus must preserve the other running conversations");
                Append(Path.Combine(sessions, "2.jsonl"), Event("task_complete", 7, "turn_id", "turn") + "\n");
                TaskActivitySnapshot completed = monitor.ScanNow(Now.AddSeconds(8));
                Check(completed.Current.Id == "parallel-0" && completed.Recent.Count == 1 && completed.Recent[0].Id == "parallel-2",
                    "Only the completed parallel conversation should move into recent history");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static void RecentConversationsAndSubagents()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-conversations-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        string parent = Path.Combine(sessions, "parent.jsonl");
        string child = Path.Combine(sessions, "child.jsonl");
        string index = Path.Combine(root, "session_index.jsonl");
        File.WriteAllText(parent, Record("session_meta", D("id", "parent", "cwd", "C:\\work\\Water"), -20) + "\n"
            + Event("task_started", 0, "turn_id", "one") + "\n"
            + Event("user_message", 1, "message", "[$nature-reviewer](skills/reviewer) Review this document") + "\n"
            + Tokens(2, 100, 100, 0, 0, 0) + "\n" + Event("task_complete", 3, "turn_id", "one") + "\n"
            + Event("task_started", 4, "turn_id", "two") + "\n", Utf8);
        File.WriteAllText(child, Record("session_meta", D("id", "child", "cwd", "C:\\work\\Water", "source",
            D("subagent", D("thread_spawn", D("parent_thread_id", "parent", "depth", 1)))), 5) + "\n"
            + Event("task_started", 6, "turn_id", "review") + "\n" + Tokens(7, 40, 40, 0, 0, 0) + "\n", Utf8);
        WriteKnownTurn(Path.Combine(sessions, "other.jsonl"), "other", "Other conversation", "C:\\work\\Models", -5, 30);
        File.WriteAllText(index, Json.Serialize(D("id", "parent", "thread_name", "Saved conversation name")) + "\n", Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot first = monitor.ScanNow(Now.AddSeconds(8));
                Check(first.Current != null && first.Current.Id == "parent" && first.Current.Title == "Saved conversation name",
                    "A skill's unnamed subagent displaced the main conversation or its saved title");
                Check(first.Tasks.All(t => t.Id != "child") && first.Recent.Count == 1 && first.Recent[0].Id == "other"
                    && first.Recent[0].ProjectName == "Models", "Internal agents or old turns crowded out another project's conversation");
                Append(child, Event("task_complete", 9, "turn_id", "review") + "\n");
                TaskActivitySnapshot childDone = monitor.ScanNow(Now.AddSeconds(10));
                Check(childDone.Current.Id == "parent" && childDone.Current.State == TaskActivityState.Running
                    && childDone.Changes.Count == 0, "A child completion was reported as a user task completion");
                Append(parent, Tokens(11, 160, 160, 0, 0, 0) + "\n" + Event("task_complete", 12, "turn_id", "two") + "\n");
                TaskActivitySnapshot done = monitor.ScanNow(Now.AddSeconds(13));
                Check(done.Current == null && done.Recent.Count == 2 && done.Recent[0].Id == "parent"
                    && done.Recent[0].Title == "Saved conversation name" && done.Recent[0].TurnTokens.TotalTokens == 60
                    && done.Recent[0].ProjectName == "Water", "Recent must contain one latest turn per main conversation with its own project");
                Check(done.WeekTokens == 230 && done.MaxTaskTokens == 100 && done.Changes.Count == 1,
                    "Filtering display rows changed per-turn accounting or suppressed the main completion");
                Append(index, "not json\n" + Json.Serialize(D("id", "parent", "thread_name", "Renamed conversation")) + "\n");
                TaskActivitySnapshot renamed = monitor.ScanNow(Now.AddSeconds(14));
                Check(renamed.Recent[0].Title == "Renamed conversation" && renamed.WeekTokens == 230,
                    "A saved rename was not refreshed, or metadata altered accounting");
                string rename = Json.Serialize(D("id", "parent", "thread_name", "Completed rename"));
                Append(index, rename.Substring(0, rename.Length / 2));
                Check(monitor.ScanNow(Now.AddSeconds(15)).Recent[0].Title == "Renamed conversation",
                    "A partial index append replaced the last complete conversation name");
                Append(index, rename.Substring(rename.Length / 2) + "\n");
                Check(monitor.ScanNow(Now.AddSeconds(16)).Recent[0].Title == "Completed rename",
                    "Completing a partial index record did not refresh the name");
                File.WriteAllText(index, new String('x', 4 * 1024 * 1024) + "\n"
                    + Json.Serialize(D("id", "other", "thread_name", "Older renamed conversation", "updated_at", Now.AddDays(1).ToString("O"))) + "\n"
                    + Json.Serialize(D("id", "parent", "thread_name", "主对话名称")) + "\n", Utf8);
                TaskActivitySnapshot bounded = monitor.ScanNow(Now.AddSeconds(17));
                Check(bounded.Recent[0].Title == "主对话名称" && bounded.Recent[0].ProjectName == "Water"
                    && bounded.Recent[1].Title == "Older renamed conversation",
                    "A bounded UTF-8 index read lost recent titles or used rename time to reorder conversations");
                File.Delete(index);
                TaskActivitySnapshot fallback = monitor.ScanNow(Now.AddSeconds(18));
                Check(fallback.Recent[0].Title.Contains("nature-reviewer") && fallback.Recent[0].TurnTokens.TotalTokens == 60,
                    "An unnamed follow-up must fall back to its own conversation prompt when no index is available");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static void HistoricalCoverageAndCalendar()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-history-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        try
        {
            for (int i = 0; i < 60; i++)
            {
                string body = Record("session_meta", D("id", "history-" + i), -400 + i * 5) + "\n"
                    + Event("task_started", -399 + i * 5, "turn_id", "only") + "\n"
                    + Tokens(-398 + i * 5, 100, 80, 0, 20, 0) + "\n"
                    + Event("task_complete", -397 + i * 5, "turn_id", "only") + "\n";
                File.WriteAllText(Path.Combine(sessions, i + ".jsonl"), body, Utf8);
            }
            File.Copy(Path.Combine(sessions, "0.jsonl"), Path.Combine(sessions, "duplicate.jsonl"));
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot result = monitor.ScanNow(Now);
                Check(result.Recent.Count == 5 && result.Current == null, "The drawer must cap recent tasks independently of history coverage");
                Check(result.WeekTokens == 6000 && result.MonthTokens == 6000 && result.MaxTaskTokens == 100,
                    "History beyond the 48 live files was omitted, or duplicate rollouts were counted twice");
                Check(!result.StatisticsLoading && !result.StatisticsPartial && result.Changes.Count == 0,
                    "A complete small history scan was marked incomplete or emitted old notifications");
            }
        }
        finally { Directory.Delete(root, true); }

        root = Path.Combine(Path.GetTempPath(), "codex-monitor-calendar-test-" + Guid.NewGuid().ToString("N"));
        sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        TimeZoneInfo zone = TimeZoneInfo.CreateCustomTimeZone("test-plus-eight", TimeSpan.FromHours(8), "test", "test");
        DateTimeOffset boundary = new DateTimeOffset(2030, 4, 1, 0, 0, 0, TimeSpan.FromHours(8));
        File.WriteAllText(Path.Combine(sessions, "calendar.jsonl"),
            RecordAt("session_meta", D("id", "calendar"), boundary.AddMinutes(-3)) + "\n"
            + EventAt("task_started", boundary.AddMinutes(-2), "turn_id", "overnight") + "\n"
            + TokensAt(boundary.AddMinutes(-1), 100) + "\n"
            + TokensAt(boundary.AddMinutes(1), 130) + "\n"
            + TokensAt(boundary.AddMinutes(1), 130) + "\n"
            + EventAt("turn_completed", boundary.AddSeconds(90), "turn_id", "overnight") + "\n", Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, boundary.AddHours(1), zone))
            {
                TaskActivitySnapshot result = monitor.ScanNow(boundary.AddMinutes(2));
                Check(result.WeekStartLocal == new DateTime(2030, 4, 1) && result.MonthStartLocal == new DateTime(2030, 4, 1),
                    "Calendar boundaries must use local Monday and the local first of month");
                Check(result.WeekTokens == 30 && result.MonthTokens == 30 && result.MaxTaskTokens == 130,
                    "A task crossing local week/month boundaries must split event deltas without splitting its turn maximum");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static string InputCall(string id, int second, string question)
    {
        return Record("response_item", D("type", "function_call", "name", "functions.request_user_input", "call_id", id,
            "arguments", Json.Serialize(D("questions", new object[] { D("id", "choice", "header", "Choose", "question", question) }))), second);
    }

    private static string CallOutput(string id, int second)
    { return Record("response_item", D("type", "function_call_output", "call_id", id, "output", "answered"), second); }

    private static void PendingAttentionLifecycle()
    {
        var parser = new TaskLogParser("attention", true);
        Feed(parser, Record("session_meta", D("id", "attention", "source", "vscode"), -10));
        Feed(parser, Record("turn_context", D("collaboration_mode", D("mode", "default")), -5));
        Feed(parser, Event("task_started", 0, "turn_id", "turn"));
        Feed(parser, InputCall("first", 1, "Which option?\nKeep the change?"));
        Check(parser.Activity.State == TaskActivityState.Running && parser.Activity.AttentionKind == "input"
            && parser.Activity.AttentionBlocking == false && parser.Activity.AttentionDetail == "Which option? Keep the change?",
            "A recorded Default-mode question must remain actionable without claiming the task stopped");
        Feed(parser, Event("request_user_input", 2, "call_id", "second", "turn_id", "turn", "isBlocking", true,
            "questions", new object[] { D("question", "Approve the second choice?") }));
        Check(parser.Activity.State == TaskActivityState.WaitingForInput && parser.Activity.AttentionBlocking == true
            && parser.Activity.AttentionDetail == "Approve the second choice?", "Parallel blocking question was not retained");
        Feed(parser, CallOutput("unrelated", 3));
        Feed(parser, Event("user_message", 4, "message", "An unrelated message"));
        Feed(parser, Event("agent_reasoning", 5, "text", "Still thinking"));
        Feed(parser, Tokens(6, 50, 40, 0, 10, 0));
        Check(parser.Activity.State == TaskActivityState.WaitingForInput && parser.Activity.AttentionBlocking == true,
            "Unrelated messages, reasoning, usage or tool results cleared an unresolved request");
        Feed(parser, CallOutput("second", 7));
        Check(parser.Activity.State == TaskActivityState.Running && parser.Activity.AttentionKind == "input"
            && parser.Activity.AttentionBlocking == false && parser.Activity.AttentionDetail.StartsWith("Which option?"),
            "Resolving one parallel request erased another or kept a nonblocking request paused");
        Feed(parser, Event("request_user_input", 2, "call_id", "second", "turn_id", "turn", "isBlocking", true));
        Check(parser.Activity.AttentionBlocking == false, "A replayed answered request reopened its blocking state");
        Feed(parser, CallOutput("first", 8));
        Feed(parser, InputCall("first", 1, "Replayed question"));
        Check(parser.Activity.AttentionKind == "" && parser.Activity.State == TaskActivityState.Running,
            "Completed input requests remained visible or replayed into attention");

        Feed(parser, Event("exec_approval_request", 9, "call_id", "command", "turn_id", "old-turn", "reason", "Old request"));
        Check(parser.Activity.AttentionKind == "", "An old turn's explicit approval changed the current turn");
        Feed(parser, Event("exec_approval_request", 10, "call_id", "command", "turn_id", "turn", "reason", "Run the requested command"));
        Check(parser.Activity.AttentionKind == "command-approval" && parser.Activity.AttentionDetail == "Run the requested command",
            "An explicit command approval lost its semantic kind or short reason");
        Feed(parser, Event("apply_patch_approval_request", 11, "call_id", "patch", "turn_id", "turn", "reason", "Write the selected file"));
        Check(parser.Activity.AttentionKind == "file-approval", "Explicit file approval was not distinguished from command approval");
        Feed(parser, Record("response_item", D("type", "custom_tool_call_output", "call_id", "patch", "output", "done"), 12));
        Check(parser.Activity.AttentionKind == "command-approval", "A patch result erased a separate command approval");
        Feed(parser, Event("exec_command_begin", 13, "call_id", "command", "turn_id", "turn"));
        Check(parser.Activity.AttentionKind == "" && parser.Activity.State == TaskActivityState.Running,
            "A matched execution-begin event failed to retire its completed approval");
        Feed(parser, Record("response_item", D("type", "function_call", "name", "functions.exec_command", "call_id", "shell",
            "arguments", "{\"sandbox_permissions\":\"require_escalated\"}"), 14));
        Check(parser.Activity.AttentionKind == "", "Shell arguments were guessed to be a live human approval");
        Feed(parser, Record("response_item", D("type", "function_call", "name", "permissions.request_permissions", "call_id", "permission",
            "arguments", "{\"reason\":\"Access the selected folder\"}"), 15));
        Check(parser.Activity.AttentionKind == "permissions" && !parser.Activity.AttentionBlocking.HasValue,
            "A durable permission request was omitted or invented a definite blocking state");
        Feed(parser, CallOutput("permission", 16));
        Check(parser.Activity.AttentionKind == "", "Matching permission response did not clear its request");

        Feed(parser, Event("request_user_input", 17, "call_id", "async", "turn_id", "turn", "isBlocking", false));
        Feed(parser, Record("turn_context", D("collaboration_mode", D("mode", "plan")), 18));
        Feed(parser, InputCall("async", 19, "Same request in a raw record"));
        Check(parser.Activity.State == TaskActivityState.Running && parser.Activity.AttentionBlocking == false,
            "An inferred mode overrode the same request's explicit nonblocking flag");
        Feed(parser, Event("turn_completed", 20, "turn_id", "turn"));
        Feed(parser, InputCall("late", 21, "Late replay"));
        Check(parser.Activity.State == TaskActivityState.Completed && parser.Activity.AttentionKind == "",
            "Completion did not clear attention or late records reopened a terminal turn");
        Feed(parser, Event("task_started", 22, "turn_id", "new-turn"));
        Feed(parser, InputCall("async", 23, "New turn can reuse a call identity"));
        Check(parser.Activity.AttentionKind == "input" && parser.Activity.AttentionBlocking == true,
            "A new turn inherited resolved request IDs or lost recorded Plan-mode blocking");
        parser.MarkHistoryGap();
        Check(parser.Activity.AttentionKind == "" && !parser.Activity.AttentionBlocking.HasValue,
            "A history gap retained pending request details as current truth");

        parser = new TaskLogParser("bounded-attention", true);
        Feed(parser, Event("task_started", 0, "turn_id", "bounded"));
        for (int i = 0; i < 17; i++) Feed(parser, InputCall("pending-" + i, i + 1, "Question " + i));
        for (int i = 0; i < 16; i++) Feed(parser, CallOutput("pending-" + i, i + 30));
        Check(parser.Activity.AttentionKind == "unknown" && parser.Activity.State == TaskActivityState.Running
            && parser.Activity.AttentionBlocking == false,
            "Request-cap overflow fabricated a definite remaining approval or silently reported complete certainty");
        Feed(parser, Event("turn_completed", 50, "turn_id", "bounded"));
        Check(parser.Activity.AttentionKind == "", "Turn completion did not clear bounded request uncertainty");
        Feed(parser, Event("task_started", 51, "turn_id", "retired"));
        for (int i = 0; i < 66; i++)
        {
            Feed(parser, InputCall("retired-" + i, 100 + i * 2, "A short question"));
            Feed(parser, CallOutput("retired-" + i, 101 + i * 2));
        }
        Feed(parser, InputCall("retired-0", 100, "Old replay"));
        Check(parser.Activity.AttentionKind == "", "Retired answered request replay escaped the bounded dedupe watermark");
    }

    private static void AttentionSelectionAndAging()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-attention-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        string waiting = Path.Combine(sessions, "waiting.jsonl");
        File.WriteAllText(waiting, Record("session_meta", D("id", "waiting", "source", "vscode"), -30) + "\n"
            + Record("turn_context", D("collaboration_mode", D("mode", "default")), -25) + "\n"
            + Event("task_started", -20, "turn_id", "question-turn") + "\n" + InputCall("question", -19, "Your choice?") + "\n", Utf8);
        File.WriteAllText(Path.Combine(sessions, "running.jsonl"), Record("session_meta", D("id", "running"), -10) + "\n"
            + Event("task_started", -1, "turn_id", "running-turn") + "\n", Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot first = monitor.ScanNow(Now);
                Check(first.Current != null && first.Current.Id == "waiting" && first.Current.AttentionBlocking == false,
                    "A newer unrelated running turn hid an explicit outstanding question");
                TaskActivitySnapshot later = monitor.ScanNow(Now.AddMinutes(6));
                Check(later.Current != null && later.Current.Id == "waiting" && later.Current.State == TaskActivityState.Running
                    && later.Current.AttentionKind == "input", "An actual unresolved nonblocking request disappeared after an idle heuristic");
                Append(waiting, CallOutput("question", 361) + "\n");
                TaskActivitySnapshot answered = monitor.ScanNow(Now.AddSeconds(362));
                Check(answered.Current != null && answered.Current.AttentionKind == "" && answered.Current.Id == "waiting",
                    "An answered request failed to resume its ordinary running display");
                TaskActivitySnapshot copy = answered.Clone(); copy.LiveStatusConnected = true; copy.LiveStatusIncomplete = true;
                Check(!answered.LiveStatusConnected && !answered.LiveStatusIncomplete,
                    "Snapshot status flags were not isolated by cloning");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static void WriteKnownTurn(string path, string id, string title, string project, int finish, long total)
    {
        string body = Record("session_meta", D("id", id, "cwd", project), finish - 4) + "\n"
            + Event("task_started", finish - 3, "turn_id", "only") + "\n";
        if (title != null) body += Event("user_message", finish - 2, "message", title) + "\n";
        body += Tokens(finish - 1, total, total, 0, 0, 0) + "\n"
            + Event("task_complete", finish, "turn_id", "only") + "\n";
        File.WriteAllText(path, body, Utf8);
    }

    private static void MaximumConversationMetadata()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-maximum-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        try
        {
            for (int i = 0; i < 8; i++)
                WriteKnownTurn(Path.Combine(sessions, i + ".jsonl"), "history-" + i,
                    i == 0 ? "Largest archived conversation" : "Recent conversation " + i,
                    "C:\\work\\Project " + i, -200 + i * 5, i == 0 ? 500 : 100);
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot result = monitor.ScanNow(Now);
                Check(result.Recent.Count == 5 && !result.Recent.Any(t => t.Id == "history-0"),
                    "The maximum-title fixture must keep the largest turn outside the five recent rows");
                Check(result.MaxTaskTokens == 500 && result.MaxTaskTitle == "Largest archived conversation",
                    "Maximum usage and its conversation title must come from the same indexed turn");
                Check(result.Recent[0].ProjectName == "Project 7" && result.Recent[0].Title == "Recent conversation 7",
                    "Recorded project metadata must remain separate from the conversation title");

                // Deliberately discover zeta before alpha: equal counts and
                // timestamps must use identity, not file/dictionary order.
                WriteKnownTurn(Path.Combine(sessions, "zeta.jsonl"), "zeta", "Equal total zeta", "", -10, 500);
                WriteKnownTurn(Path.Combine(sessions, "alpha.jsonl"), "alpha", "Equal total alpha", "", -10, 500);
                result = monitor.ScanNow(Now.AddSeconds(30));
                Check(result.MaxTaskTokens == 500 && result.MaxTaskTitle == "Equal total alpha",
                    "Maximum ties must select the latest turn, then an ordinal stable identity");
                Check(result.Recent.All(t => t.Id != "alpha" || t.ProjectName.Length == 0),
                    "Missing project metadata must not be guessed from conversation text");
                TaskActivitySnapshot unchanged = monitor.ScanNow(Now.AddSeconds(33));
                Check(unchanged.MaxTaskTitle == result.MaxTaskTitle && unchanged.MaxTaskTokens == result.MaxTaskTokens,
                    "Unchanged scans must not rotate the maximum conversation among equal totals");
                TaskActivitySnapshot clone = monitor.GetSnapshot(); clone.MaxTaskTitle = "consumer edit";
                Check(monitor.GetSnapshot().MaxTaskTitle == "Equal total alpha",
                    "A consumer edit must not change the stored maximum conversation title");

                WriteKnownTurn(Path.Combine(sessions, "untitled.jsonl"), "untitled", null,
                    "C:\\work\\NoNameProject", -1, 1000);
                result = monitor.ScanNow(Now.AddSeconds(60));
                Check(result.MaxTaskTokens == 1000 && result.MaxTaskTitle == "",
                    "A real unnamed maximum turn must stay distinguishable from no maximum turn");
                Check(result.Recent[0].ProjectName == "NoNameProject" && result.Recent[0].Title == "",
                    "Project names must not be duplicated as synthesized conversation titles");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static void BoundedHistoryAndUnknowns()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-bounded-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        string path = Path.Combine(sessions, "large.jsonl");
        File.WriteAllText(path, Record("session_meta", D("id", "large-index"), -10) + "\n"
            + Event("task_started", 0, "turn_id", "large-turn") + "\n"
            + new String('x', 5 * 1024 * 1024) + "\n" + Tokens(2, 200, 160, 0, 40, 0) + "\n"
            + Event("turn_completed", 3, "turn_id", "large-turn") + "\n", Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, Now.AddSeconds(10), TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot first = monitor.ScanNow(Now.AddSeconds(10));
                Check(first.StatisticsLoading && first.StatisticsPartial && first.WeekTokens == null,
                    "A bounded first scan must expose partial history, not a complete zero or tail-only total");
                TaskActivitySnapshot second = monitor.ScanNow(Now.AddSeconds(13));
                Check(!second.StatisticsLoading && second.StatisticsPartial && second.WeekTokens == 200 && second.MaxTaskTokens == 200,
                    "Incremental history must advance through large files while keeping skipped-record coverage partial");
                Check(second.Changes.Count == 0 && second.Recent.Count == 1 && second.Recent[0].TurnTokens.TotalTokens == 200,
                    "Historical backfill must enrich recent tokens without replaying completion notifications");
            }
        }
        finally { Directory.Delete(root, true); }
        root = Path.Combine(Path.GetTempPath(), "codex-monitor-unknown-test-" + Guid.NewGuid().ToString("N"));
        sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        try
        {
            using (var empty = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot result = empty.ScanNow(Now);
                Check(!result.StatisticsPartial && result.WeekTokens == 0 && result.MonthTokens == 0 && result.MaxTaskTokens == 0
                    && result.MaxTaskTitle == null,
                    "A fully scanned empty local history may report actual zero");
            }
            File.WriteAllText(Path.Combine(sessions, "unknown.jsonl"), Event("task_started", 0, "turn_id", "no-usage") + "\n", Utf8);
            using (var unknown = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot result = unknown.ScanNow(Now);
                Check(result.Current != null && result.Current.TurnTokens == null && result.StatisticsPartial
                    && result.WeekTokens == null && result.MonthTokens == null && result.MaxTaskTokens == null && result.MaxTaskTitle == null,
                    "Missing token events must remain unknown in the current row and all statistics");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static string PaddedRecord(string kind, Dictionary<string, object> payload, string field, int bytes, int second)
    {
        string current = payload.ContainsKey(field) ? payload[field] as string ?? "" : "";
        payload[field] = current;
        string line = Record(kind, payload, second);
        payload[field] = current + new String('x', bytes - Utf8.GetByteCount(line));
        return Record(kind, payload, second);
    }

    private static void IdentityAndMetadataAcrossReaders()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-identity-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        string path = Path.Combine(sessions, "rollout-file-name-is-not-thread-id.jsonl");
        string project = "C:\\work\\龙岗";
        string body = PaddedRecord("session_meta", D("id", "real-session", "cwd", project), "base_instructions", 80000, -30) + "\n";
        long[] totals = { 83969, 515839, 892082 };
        for (int i = 0; i < 3; i++)
        {
            int start = -20 + i * 5;
            string turn = "real-turn-" + i;
            body += Event("task_started", start, "turn_id", turn) + "\n"
                + Record("turn_context", D("cwd", project), start + 1) + "\n";
            if (i == 2)
                body += PaddedRecord("event_msg", D("type", "user_message", "message",
                    "# Files mentioned by the user:\nC:\\example.txt\n\n# My request for Codex:\n检查当前任务标题。"), "message", 70000, start + 2) + "\n";
            else body += Event("user_message", start + 2, "message", "Recorded task " + i) + "\n";
            body += Tokens(start + 3, totals[i], totals[i], 0, 0, 0) + "\n"
                + Event("task_complete", start + 4, "turn_id", turn) + "\n";
        }
        File.WriteAllText(path, body, Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot result = monitor.ScanNow(Now);
                Check(result.Current == null && result.Recent.Count == 1 && result.Recent.All(t => t.Id == "real-session"),
                    "Large metadata must not give historical copies a filename-based second session identity");
                Check(result.Recent[0].TurnId == "real-turn-2" && result.Recent[0].TurnTokens.TotalTokens == 376243,
                    "Live/history copies must produce one conversation with the newest turn's tokens");
                Check(result.Recent[0].Title.StartsWith("检查当前任务标题。", StringComparison.Ordinal)
                    && result.Recent[0].Title.Length <= 120,
                    "A large VS Code user prompt must retain only its short actual request title");
                Check(result.Recent.All(t => t.ProjectName == "龙岗" && t.ProjectKey == TaskProjectIdentity.FromDirectory(project))
                    && result.Recent.All(t => t.WorkingDirectory == ""),
                    "The compact historical index must keep stable project identity after discarding raw cwd");
                Check(result.WeekTokens == 892082 && result.MonthTokens == 892082 && result.MaxTaskTokens == 431870
                    && result.MaxTaskTitle == "Recorded task 1" && !result.StatisticsPartial,
                    "Reading valid large metadata must not duplicate accounting or mark coverage incomplete");
                File.WriteAllText(Path.Combine(sessions, "same-real-session-copy.jsonl"), body, Utf8);
                result = monitor.ScanNow(Now.AddSeconds(31));
                Check(result.Recent.Count == 1 && result.WeekTokens == 892082,
                    "Two files containing the same real session/turn IDs must count each turn once");
                WriteKnownTurn(Path.Combine(sessions, "different-session.jsonl"), "genuinely-different-session",
                    "Recorded task 1", project, 1, 431870);
                result = monitor.ScanNow(Now.AddSeconds(62));
                Check(result.Recent.Count == 2 && result.Recent.Select(t => t.Id).Distinct().Count() == 2
                    && result.WeekTokens == 1323952,
                    "Equal project, title and token totals must never merge genuinely different sessions");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static void LateIdentityPromotion()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-late-id-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        string path = Path.Combine(sessions, "late.jsonl");
        File.WriteAllText(path, Record("session_meta", D("id", "late-session"), -10) + "\n"
            + Event("task_started", 0) + "\n" + Event("user_message", 1, "message", "Same prompt") + "\n"
            + Tokens(2, 431870, 431870, 0, 0, 0) + "\n", Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot before = monitor.ScanNow(Now.AddSeconds(3));
                Check(before.Current != null && before.Current.TurnId == "" && before.WeekTokens == 431870,
                    "The provisional timestamp identity should represent one running turn");
                Append(path, Event("task_complete", 4, "turn_id", "late-turn") + "\n");
                TaskActivitySnapshot result = monitor.ScanNow(Now.AddSeconds(5));
                Check(result.Current == null && result.Recent.Count == 1 && result.Recent[0].TurnId == "late-turn"
                    && result.WeekTokens == 431870 && result.MonthTokens == 431870,
                    "A late completion ID must replace its provisional alias without counting daily tokens twice");
                Append(path, Event("task_started", 6, "turn_id", "next-turn") + "\n"
                    + Event("user_message", 7, "message", "Same prompt") + "\n" + Tokens(8, 863740, 863740, 0, 0, 0) + "\n"
                    + Event("task_complete", 9, "turn_id", "next-turn") + "\n");
                result = monitor.ScanNow(Now.AddSeconds(10));
                Check(result.Recent.Count == 1 && result.Recent[0].TurnId == "next-turn" && result.Recent[0].TurnTokens.TotalTokens == 431870
                    && result.WeekTokens == 863740,
                    "A normal next turn with equal prompt/tokens must not be treated as identity promotion");
                Append(path, Event("task_started", 11) + "\n" + Tokens(12, 863840, 863840, 0, 0, 0) + "\n");
                monitor.ScanNow(Now.AddSeconds(13));
                Append(path, Event("task_started", 11, "turn_id", "same-start-new-id") + "\n"
                    + Event("task_complete", 14, "turn_id", "same-start-new-id") + "\n");
                result = monitor.ScanNow(Now.AddSeconds(15));
                Check(result.Recent.Count == 1 && result.Recent[0].TurnTokens.TotalTokens == 100
                    && result.WeekTokens == 863840 && result.Recent.All(t => t.TurnId.Length > 0),
                    "An exact replayed start may supply its ID without resetting accounting or keeping the old alias");
            }
            string lateSession = Path.Combine(sessions, "late-session-metadata.jsonl");
            File.Delete(path);
            File.WriteAllText(lateSession, Event("task_started", 0, "turn_id", "late-metadata-turn") + "\n"
                + Tokens(1, 37, 37, 0, 0, 0) + "\n", Utf8);
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                monitor.ScanNow(Now.AddSeconds(2));
                Append(lateSession, Record("session_meta", D("id", "actual-session", "cwd", "C:\\work\\late"), -1) + "\n"
                    + Event("task_complete", 3, "turn_id", "late-metadata-turn") + "\n");
                TaskActivitySnapshot result = monitor.ScanNow(Now.AddSeconds(4));
                Check(result.Recent.Count == 1 && result.Recent[0].Id == "actual-session" && result.WeekTokens == 37
                    && result.Recent[0].ProjectKey == TaskProjectIdentity.FromDirectory("C:\\work\\late"),
                    "Late session metadata within the same turn must also migrate the provisional index key");
            }
        }
        finally { Directory.Delete(root, true); }
    }

    private static void WrappedUserTitles()
    {
        string[] prompts = {
            "# Files mentioned by the user:\nC:\\example.txt\n\n# My request for Codex:\nFix the current task",
            "# Context from my IDE setup:\n## Active file: example.cs\n## My request for Codex:\nFix the current task",
            "# Files mentioned by the user:\nC:\\example.txt\n\n## My request:\nFix the current task",
            "## My request:\nFix the current task",
            "## My request for Codex:\nFix the current task",
            "<environment_context>secret folder context</environment_context>\n<user_request>Fix the current task</user_request>",
            "<environment_context>secret folder context</environment_context>\n<user_query>Fix the current task</user_query>",
            "<user_instructions>Not a task</user_instructions>\nFix the current task"
        };
        foreach (string prompt in prompts)
        {
            var parser = new TaskLogParser("wrapper", true);
            Feed(parser, Event("task_started", 0, "turn_id", "wrapped"));
            Feed(parser, Event("user_message", 1, "message", prompt));
            Check(parser.Activity.Title == "Fix the current task", "Known context wrappers must expose only the actual request title");
        }
        string[] contextOnly = { "# Files mentioned by the user:\nC:\\private.txt",
            "# Context from my IDE setup:\n## Active file: secret.cs", "<environment_context>context only</environment_context>",
            "# AGENTS.md instructions\nPrivate instructions", "<user_query>unfinished user block" };
        foreach (string prompt in contextOnly)
        {
            var parser = new TaskLogParser("context-only", true);
            Feed(parser, Event("task_started", 0, "turn_id", "context-only"));
            Feed(parser, Event("user_message", 1, "message", prompt));
            Check(parser.Activity.Title == "", "Context-only or unfinished wrapper content must not become a task title");
        }
        var parts = new TaskLogParser("parts", true);
        Feed(parts, Event("task_started", 0, "turn_id", "parts"));
        Feed(parts, Record("response_item", D("type", "message", "role", "user", "content", new[] {
            D("type", "input_text", "text", "<environment_context>context only</environment_context>"),
            D("type", "input_text", "text", "Explain <user_query> as a literal example") }), 1));
        Check(parts.Activity.Title == "Explain <user_query> as a literal example",
            "Separate user content parts and literal inline tag names must not be mistaken for wrapper context");
        var desktop = new TaskLogParser("desktop", true);
        Feed(desktop, Event("task_started", 0, "turn_id", "desktop"));
        Feed(desktop, Event("item_completed", 1, "item", D("type", "UserMessage", "content", new[] {
            D("type", "text", "text", "# Files mentioned by the user:\nC:\\example.txt\n\n## My request:\nDesktop prompt") })));
        Check(desktop.Activity.Title == "Desktop prompt", "Desktop UserMessage records lost the submitted request title");
        var submitted = new TaskLogParser("submitted", true);
        Feed(submitted, Event("user_message", -1, "message", "Original submitted task"));
        Feed(submitted, Event("task_started", 0, "turn_id", "submitted"));
        Feed(submitted, Event("user_message", 1, "message", "yes proceed"));
        Check(submitted.Activity.Title == "Original submitted task",
            "A prompt submitted before its start record must not be renamed by an approval answer");
    }

    private static void CheckHistoryBufferBound(TaskActivityMonitor monitor)
    {
        const System.Reflection.BindingFlags hidden = System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic;
        var cursors = (System.Collections.IDictionary)typeof(TaskActivityMonitor).GetField("historyFiles", hidden).GetValue(monitor);
        foreach (object cursor in cursors.Values)
        {
            var buffer = (MemoryStream)cursor.GetType().GetField("partialLine", hidden).GetValue(cursor);
            Check(buffer.Capacity <= 16384, "Historical cursors must not retain one 512 KiB prompt buffer per discovered file");
        }
    }

    private static void LargeRecordBoundaries()
    {
        string root = Path.Combine(Path.GetTempPath(), "codex-monitor-line-bounds-test-" + Guid.NewGuid().ToString("N"));
        string sessions = Path.Combine(root, "sessions"); Directory.CreateDirectory(sessions);
        string path = Path.Combine(sessions, "bounded.jsonl");
        string metadata = PaddedRecord("session_meta", D("id", "bounded-session", "cwd", "C:\\work\\bounded"),
            "base_instructions", TaskLogParser.MaximumLineBytes, -10);
        File.WriteAllText(path, metadata + "\n" + new String('x', 1100000) + "\n"
            + Event("task_started", 0, "turn_id", "bounded-turn") + "\n" + Tokens(1, 123, 123, 0, 0, 0) + "\n"
            + Event("task_complete", 2, "turn_id", "bounded-turn") + "\n", Utf8);
        try
        {
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot result = monitor.ScanNow(Now.AddSeconds(3));
                Check(result.Recent.Count == 1 && result.Recent[0].Id == "bounded-session"
                    && result.Recent[0].TurnTokens.TotalTokens == 123 && result.WeekTokens == 123,
                    "A maximum-sized first metadata line must use the same identity in tail and historical readers");
                Check(result.StatisticsPartial && !result.StatisticsLoading,
                    "Oversized invalid records must be skipped within budgets and keep coverage explicitly partial");
                CheckHistoryBufferBound(monitor);
            }
            // Normal metadata must retain the existing broad live tail. Reading
            // a full 512 KiB head unnecessarily would lose this recent start.
            string output = PaddedRecord("response_item", D("type", "function_call_output", "call_id", "large-output"),
                "output", 350000, 2);
            File.WriteAllText(path, Record("session_meta", D("id", "normal-head-session"), -10) + "\n"
                + new String('x', 1100000) + "\n" + Event("task_started", 0, "turn_id", "normal-head-turn") + "\n"
                + Event("user_message", 1, "message", "Keep the broad live tail") + "\n"
                + Tokens(1, 456, 456, 0, 0, 0) + "\n" + output + "\n" + output + "\n", Utf8);
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot result = monitor.ScanNow(Now.AddSeconds(3));
                Check(result.Current != null && result.Current.Id == "normal-head-session"
                    && result.Current.TurnTokens.TotalTokens == 456 && result.Current.Title == "Keep the broad live tail",
                    "A normal-sized metadata record must not shrink the live tail and hide a recent running turn");
            }
            // The large user record crosses the total history scan budget. It
            // must resume from a bounded checkpoint, not stall or apply twice.
            var body = new StringBuilder(4500000);
            body.Append(Record("session_meta", D("id", "chunk-session"), -20)).Append('\n');
            string filler = PaddedRecord("response_item", D("type", "function_call_output", "call_id", "unused"), "output", 100000, -10);
            for (int i = 0; i < 38; i++) body.Append(filler).Append('\n');
            body.Append(PaddedRecord("event_msg", D("type", "user_message", "message", "Actual large task "),
                "message", TaskLogParser.MaximumLineBytes, -2)).Append('\n');
            body.Append(Event("task_started", 0, "turn_id", "chunk-turn")).Append('\n');
            body.Append(Tokens(1, 321, 321, 0, 0, 0)).Append('\n');
            body.Append(Event("task_complete", 2, "turn_id", "chunk-turn")).Append('\n');
            File.WriteAllText(path, body.ToString(), Utf8);
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot first = monitor.ScanNow(Now.AddSeconds(3));
                Check(first.StatisticsLoading && first.StatisticsPartial,
                    "A history larger than the 4 MiB budget must be visibly incremental");
                CheckHistoryBufferBound(monitor);
                TaskActivitySnapshot result = monitor.ScanNow(Now.AddSeconds(6));
                Check(!result.StatisticsLoading && !result.StatisticsPartial && result.Recent.Count == 1
                    && result.WeekTokens == 321 && result.Recent[0].TurnTokens.TotalTokens == 321
                    && result.Recent[0].Title.StartsWith("Actual large task ", StringComparison.Ordinal),
                    "Re-reading the incomplete large record must finish without losing its title or double-counting tokens");
                CheckHistoryBufferBound(monitor);
            }
            File.Delete(path);
            string complete = PaddedRecord("event_msg", D("type", "user_message", "message", "Completed buffered prompt "),
                "message", 200000, 1);
            for (int i = 0; i < 8; i++)
                File.WriteAllText(Path.Combine(sessions, "pending-" + i + ".jsonl"),
                    Record("session_meta", D("id", "pending-" + i), -1) + "\n"
                    + Event("task_started", 0, "turn_id", "pending-turn") + "\n" + complete.Substring(0, 100000), Utf8);
            using (var monitor = new TaskActivityMonitor(root, Now, TimeZoneInfo.Utc))
            {
                TaskActivitySnapshot first = monitor.ScanNow(Now.AddSeconds(2));
                Check(!first.StatisticsLoading && first.StatisticsPartial && first.WeekTokens == null,
                    "An unfinished EOF record must wait for append rather than repeatedly consume the scan queue");
                CheckHistoryBufferBound(monitor);
                string pending = Path.Combine(sessions, "pending-0.jsonl");
                Append(pending, complete.Substring(100000) + "\n" + Tokens(3, 77, 77, 0, 0, 0) + "\n"
                    + Event("task_complete", 4, "turn_id", "pending-turn") + "\n");
                TaskActivitySnapshot result = monitor.ScanNow(Now.AddSeconds(5));
                TaskActivity completed = result.Recent.Single(t => t.Id == "pending-0");
                Check(completed.Title.StartsWith("Completed buffered prompt ", StringComparison.Ordinal)
                    && completed.TurnTokens.TotalTokens == 77 && result.WeekTokens == 77,
                    "Appending a released large partial line must recover exactly one complete task and token delta");
                CheckHistoryBufferBound(monitor);
            }
        }
        finally { Directory.Delete(root, true); }
    }

    public static int Main()
    {
        try
        {
            RecentConversationsAndSubagents(); ConcurrentConversations();
            ParserAndAccounting(); WaitingAndPlans(); FileTailingAndNotifications();
            TurnsAndCompletedAliases(); DrawerAndLiveCompletionBatch(); HistoricalCoverageAndCalendar();
            MaximumConversationMetadata(); BoundedHistoryAndUnknowns(); PendingAttentionLifecycle(); AttentionSelectionAndAging();
            IdentityAndMetadataAcrossReaders(); LateIdentityPromotion(); WrappedUserTitles(); LargeRecordBoundaries();
            Console.WriteLine("PASS: " + checks.ToString(CultureInfo.InvariantCulture) + " task activity checks.");
            return 0;
        }
        catch (Exception error) { Console.Error.WriteLine(error); return 1; }
    }
}
'@ | Set-Content -LiteralPath $testSource -Encoding UTF8

if ([string]::IsNullOrWhiteSpace($CompilerPath)) {
    if (-not $env:WINDIR) { throw 'Specify CompilerPath and RuntimePath for a portable Mono test run.' }
    $CompilerPath = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
if (-not $CompilerPath) { throw '.NET Framework compiler was not found.' }
$compilerArgs = @('/nologo', '/target:exe', '/optimize+', "/out:$testExe", '/reference:System.dll',
    '/reference:System.Core.dll', '/reference:System.Web.Extensions.dll',
    (Join-Path $repoRoot 'src\TaskActivityMonitor.cs'), (Join-Path $repoRoot 'src\LiveTaskStatus.cs'), $testSource)
if ($RuntimePath) { & $RuntimePath $CompilerPath '-sdk:4.8' @compilerArgs }
else { & $CompilerPath @compilerArgs }
if ($LASTEXITCODE -ne 0) { throw "Task activity regression compilation failed: $LASTEXITCODE" }
if ($RuntimePath) { & $RuntimePath $testExe }
else { & $testExe }
if ($LASTEXITCODE -ne 0) { throw "Task activity regressions failed: $LASTEXITCODE" }

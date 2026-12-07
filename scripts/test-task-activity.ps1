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

    public static int Main()
    {
        try
        {
            ParserAndAccounting(); WaitingAndPlans(); FileTailingAndNotifications();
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
    (Join-Path $repoRoot 'src\TaskActivityMonitor.cs'), $testSource)
if ($RuntimePath) { & $RuntimePath $CompilerPath '-sdk:4.8' @compilerArgs }
else { & $CompilerPath @compilerArgs }
if ($LASTEXITCODE -ne 0) { throw "Task activity regression compilation failed: $LASTEXITCODE" }
if ($RuntimePath) { & $RuntimePath $testExe }
else { & $testExe }
if ($LASTEXITCODE -ne 0) { throw "Task activity regressions failed: $LASTEXITCODE" }

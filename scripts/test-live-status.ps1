[CmdletBinding()]
param(
    [string]$CompilerPath = '',
    [string]$RuntimePath = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$testDirectory = Join-Path $repoRoot '.build\live-status-test'
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
$testSource = Join-Path $testDirectory 'LiveStatusRegression.cs'
$testExe = Join-Path $testDirectory 'LiveStatusRegression.exe'
@'
using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using System.Web.Script.Serialization;
using CodexRateMonitorNative;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class LiveStatusRegression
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
    private static Dictionary<string, object> Request(string id, string thread, string turn, string kind, bool? blocking, int second)
    { return D("id", id, "threadId", thread, "turnId", turn, "itemId", "item", "kind", kind,
        "isBlocking", blocking, "observedUtc", Now.AddSeconds(second).ToString("O")); }
    private static Dictionary<string, object> Thread(string id, string turn, string status)
    { return D("threadId", id, "turnId", turn, "status", status); }
    private static TaskActivity Task(string thread, string turn)
    {
        return new TaskActivity { Id = thread, TurnId = turn, Title = "Known conversation", ProjectName = "Project",
            WorkingDirectory = @"C:\work\Project", Model = "test-model", Source = "cli",
            State = TaskActivityState.Running, StartedAtUtc = Now.AddSeconds(-20), LastActivityUtc = Now.AddSeconds(-5),
            StateObservedAtUtc = Now.AddSeconds(-5), HasTurnRecord = true,
            Tokens = new TaskTokenUsage { TotalTokens = 400, InputTokens = 300, OutputTokens = 100 },
            LastTokens = new TaskTokenUsage { TotalTokens = 12 }, TurnTokens = new TaskTokenUsage { TotalTokens = 100 },
            Plan = new List<TaskPlanStep> { new TaskPlanStep { Step = "Known step", Status = "in_progress" } },
            DailyTokens = new Dictionary<DateTime, long> { { Now.Date, 100 } } };
    }
    private static TaskActivitySnapshot Snapshot(TaskActivity task)
    {
        var result = new TaskActivitySnapshot { Current = task, WeekTokens = 1234, MonthTokens = 5678,
            MaxTaskTokens = 999, MaxTaskTitle = "Maximum conversation", IsAvailable = true, StatisticsPartial = false };
        if (task != null) result.Tasks.Add(task);
        return result;
    }
    private static TaskActivity Waiting()
    {
        var task = Task("thread", "turn"); task.State = TaskActivityState.WaitingForInput;
        task.AttentionKind = "input"; task.AttentionDetail = "Recorded question"; task.AttentionBlocking = true;
        return task;
    }
    private static int CachedCount(TaskLiveStatusReader reader)
    { return ((IDictionary)typeof(TaskLiveStatusReader).GetField("cache", BindingFlags.Instance | BindingFlags.NonPublic).GetValue(reader)).Count; }

    private sealed class Fixture : IDisposable
    {
        internal readonly string DirectoryPath = Path.Combine(Path.GetTempPath(), "codex-live-status-test-" + Guid.NewGuid().ToString("N"));
        internal readonly Dictionary<int, long> Alive = new Dictionary<int, long>();
        internal readonly TaskLiveStatusReader Reader;
        internal int Probes, Writes;
        internal Fixture()
        {
            Directory.CreateDirectory(DirectoryPath);
            Reader = new TaskLiveStatusReader(DirectoryPath, delegate(int pid, long ticks) {
                Probes++; long expected; return Alive.TryGetValue(pid, out expected) && ticks == expected;
            });
        }
        internal long Start(int pid) { return Now.AddHours(-1).UtcDateTime.Ticks + pid; }
        internal string FilePath(int pid) { return Path.Combine(DirectoryPath, pid.ToString(CultureInfo.InvariantCulture) + "-" + Start(pid).ToString(CultureInfo.InvariantCulture) + ".json"); }
        internal Dictionary<string, object> Document(int pid, int second, object[] requests, object[] threads, bool incomplete)
        { return D("version", 1, "processId", pid, "processStartUtcTicks", Start(pid), "updatedUtc", Now.AddSeconds(second).ToString("O"),
            "incomplete", incomplete, "requests", requests, "threads", threads); }
        internal string Write(int pid, int second, object[] requests, object[] threads, bool incomplete)
        {
            Alive[pid] = Start(pid);
            return WriteRaw(pid, Json.Serialize(Document(pid, second, requests, threads, incomplete)));
        }
        internal string WriteRaw(int pid, string text)
        {
            string path = FilePath(pid); File.WriteAllText(path, text, Utf8); Touch(path); return path;
        }
        internal void Touch(string path)
        { File.SetLastWriteTimeUtc(path, Now.AddMinutes(10).AddSeconds(++Writes).UtcDateTime); }
        internal TaskActivitySnapshot Apply(TaskActivity task)
        { var snapshot = Snapshot(task); Reader.Apply(snapshot, Now.AddSeconds(30)); return snapshot; }
        public void Dispose() { Directory.Delete(DirectoryPath, true); }
    }

    private static void RequestsAndReadOnlyAccounting()
    {
        using (var f = new Fixture())
        {
            f.Reader.Apply(null, Now);
            Check(!f.Apply(null).LiveStatusConnected, "Empty directory must be disconnected");
            f.Write(1, 2, new object[] { Request("n:1", "thread", "turn", "command-approval", null, 1) },
                new object[] { Thread("thread", "turn", "running") }, false);
            var original = Task("thread", "turn"); string before = Json.Serialize(original);
            var snapshot = Snapshot(original);
            snapshot.Recent.Add(original);
            var change = new TaskActivityChange { Task = original, Kind = "sample", State = TaskActivityState.Completed };
            snapshot.Changes.Add(change);
            f.Reader.Apply(snapshot, Now.AddSeconds(3));
            Check(snapshot.LiveStatusConnected && !snapshot.LiveStatusIncomplete, "Valid live snapshot not connected");
            Check(snapshot.Current != null && snapshot.Current.State == TaskActivityState.WaitingForInput &&
                snapshot.Current.AttentionKind == "command-approval" && snapshot.Current.AttentionBlocking == null,
                "Actual command request must surface as unknown-blocking attention");
            Check(snapshot.Current.StateObservedAtUtc == Now.AddSeconds(1), "Request observation time was not applied");
            Check(snapshot.Current.Source == "vscode" && snapshot.Current.AttentionDetail == "", "Only safe structured status should enter display metadata");
            Check(snapshot.Current.Title == original.Title && snapshot.Current.ProjectName == original.ProjectName &&
                snapshot.Current.TurnTokens.TotalTokens == 100 && snapshot.Current.Tokens.TotalTokens == 400 &&
                snapshot.Current.LastTokens.TotalTokens == 12 && snapshot.Current.DailyTokens[Now.Date] == 100,
                "Live status changed recorded task identity or usage");
            Check(snapshot.WeekTokens == 1234 && snapshot.MonthTokens == 5678 && snapshot.MaxTaskTokens == 999 &&
                snapshot.MaxTaskTitle == "Maximum conversation" && !snapshot.StatisticsPartial, "Display enrichment mutated statistics");
            Check(snapshot.Changes.Count == 1 && Object.ReferenceEquals(snapshot.Changes[0], change) &&
                Object.ReferenceEquals(change.Task, original), "Live status invented or rewrote completion notifications");
            Check(before == Json.Serialize(original) && !Object.ReferenceEquals(snapshot.Current, original) &&
                !Object.ReferenceEquals(snapshot.Tasks[0], original), "Parser/history task objects must not be mutated");
            Check(snapshot.Recent.Count == 0, "Current task must not also remain in Recent");
            var cached = f.Apply(Task("thread", "turn"));
            Check(cached.Current.AttentionKind == "command-approval" && CachedCount(f.Reader) == 1,
                "Unchanged snapshot cache lost pending request");
            Check(f.Probes >= 2, "Cached state must still revalidate process identity each scan");
            var longWait = Snapshot(Task("thread", "turn")); f.Reader.Apply(longWait, Now.AddDays(5));
            Check(longWait.Current.State == TaskActivityState.WaitingForInput,
                "A genuine live request must not disappear merely because the user waited for hours");
        }
    }

    private static void ObservationTimesAndTerminalPriority()
    {
        using (var f = new Fixture())
        {
            var oldRequest = Request("s:old", "finished", "turn-old", "file-approval", true, -15);
            f.Write(1, 100, new object[] { oldRequest }, new object[] {
                Thread("finished", "turn-old", "running"), Thread("other", "turn-other", "running") }, false);
            foreach (TaskActivityState terminal in new[] { TaskActivityState.Completed, TaskActivityState.Failed, TaskActivityState.Interrupted })
            {
                var completed = Task("finished", "turn-old"); completed.State = terminal;
                completed.FinishedAtUtc = completed.StateObservedAtUtc = Now.AddSeconds(-10);
                var snapshot = Snapshot(Task("other", "turn-other")); snapshot.Recent.Add(completed);
                f.Reader.Apply(snapshot, Now.AddSeconds(101));
                Check(snapshot.Current.Id == "other" && snapshot.Recent[0].State == terminal &&
                    snapshot.Recent[0].AttentionKind == "", "Unrelated snapshot publication resurrected a terminal turn: " + terminal);
            }
            var staleRunning = Task("finished", "turn-old");
            var completedCopy = staleRunning.Clone(); completedCopy.State = TaskActivityState.Completed;
            completedCopy.FinishedAtUtc = completedCopy.StateObservedAtUtc = Now.AddSeconds(-15);
            var duplicate = Snapshot(staleRunning); duplicate.Recent.Add(completedCopy);
            f.Reader.Apply(duplicate, Now.AddSeconds(101));
            Check(duplicate.Current.AttentionKind == "", "A stale Current copy masked a terminal Recent copy at the same instant");
            f.Write(1, 200, new object[] { oldRequest }, new object[] { Thread("other", "turn-other", "running") }, false);
            var newest = Snapshot(Task("other", "turn-other")); newest.Recent.Add(completedCopy);
            f.Reader.Apply(newest, Now.AddSeconds(201));
            Check(newest.Current.Id == "other", "Rewritten snapshot reset the original request age");

            var legacy = Request("n:9", "legacy", "turn", "input", false, -30); legacy.Remove("observedUtc");
            f.Write(1, 5, new object[] { legacy }, new object[0], false);
            var fallback = f.Apply(Task("legacy", "turn"));
            Check(fallback.Current.StateObservedAtUtc == Now.AddSeconds(5), "Older version-1 snapshots need timestamp compatibility");
            legacy["observedUtc"] = "invalid-date";
            f.Write(1, 6, new object[] { legacy }, new object[0], false);
            var malformed = f.Apply(null);
            Check(malformed.LiveStatusIncomplete && malformed.Current == null, "Malformed original time must not fall back to a fresh snapshot time");
        }
    }

    private static void RuntimeFlags()
    {
        using (var f = new Fixture())
        {
            var flag = Thread("thread", "turn", "running");
            flag["attentionKind"] = "input"; flag["observedUtc"] = Now.ToString("O");
            f.Write(1, 1, new object[0], new object[] { flag }, true);
            var waiting = f.Apply(Task("thread", "turn"));
            Check(waiting.Current.AttentionKind == "input" && waiting.Current.AttentionBlocking == true,
                "An incomplete document hid a positive runtime waiting flag");
            f.Write(1, 2, new object[] { Request("n:1", "thread", "turn", "input", false, -1) }, new object[] { flag }, true);
            Check(f.Apply(Task("thread", "turn")).Current.AttentionBlocking == false,
                "Runtime fallback overrode a detailed nonblocking request");
            var completed = Task("thread", "turn"); completed.State = TaskActivityState.Completed;
            completed.FinishedAtUtc = Now.AddSeconds(3);
            f.Write(1, 20, new object[0], new object[] { flag }, false);
            Check(f.Apply(completed).Current == null, "Unrelated snapshot publication revived a completed turn's old flag");
            flag["turnId"] = "";
            f.Write(1, 21, new object[0], new object[] { flag }, false);
            Check(f.Apply(Task("thread", "turn")).Current.TurnId == "turn", "Runtime flag lost the known active turn identity");
            flag["observedUtc"] = "invalid";
            f.Write(1, 22, new object[0], new object[] { flag }, false);
            var invalid = f.Apply(null);
            Check(invalid.Current == null && invalid.LiveStatusIncomplete, "Invalid flag timestamp fabricated pending attention");
            flag["observedUtc"] = Now.ToString("O"); flag["attentionKind"] = "future-kind";
            f.Write(1, 23, new object[0], new object[] { flag }, false);
            Check(f.Apply(null).Current == null, "Unknown runtime flag guessed an approval request");
        }
    }

    private static void MultipleThreadsAndBlocking()
    {
        using (var f = new Fixture())
        {
            f.Write(1, 50, new object[] { Request("n:1", "older", "one", "command-approval", true, -10) }, new object[0], false);
            f.Write(2, 1, new object[] { Request("n:1", "newer", "two", "input", false, 0) }, new object[0], false);
            var first = f.Apply(null);
            Check(first.Current.Id == "newer" && first.Current.State == TaskActivityState.Running &&
                first.Current.AttentionBlocking == false, "Newest request must win over newest unrelated snapshot publication");
            Check(first.Tasks.Count(t => t.IsActive) == 2 && first.Tasks.Any(t => t.Id == "older" && t.State == TaskActivityState.WaitingForInput),
                "A second live request without a rollout was omitted from the active conversations");
            f.Write(1, 100, new object[] { Request("n:1", "older", "one", "command-approval", true, -10) }, new object[0], false);
            Check(f.Apply(null).Current.Id == "newer", "Other process refresh stole attention priority");
            f.Write(1, 101, new object[] { Request("n:1", "alpha", "one", "external", null, 0) }, new object[0], false);
            Check(f.Apply(null).Current.Id == "alpha", "Equal timestamps should select a deterministic stable thread");
            File.Delete(f.FilePath(2));
            var requests = new object[] {
                Request("n:1", "thread", "turn", "permissions", false, 1),
                Request("s:1", "thread", "turn", "input", false, 2) };
            f.Write(1, 3, requests, new object[0], false);
            var nonblocking = f.Apply(Task("thread", "turn"));
            Check(nonblocking.Current.AttentionBlocking == false && nonblocking.Current.State == TaskActivityState.Running &&
                nonblocking.Current.AttentionKind == "input", "Typed request IDs or nonblocking requests were conflated");
            ((Dictionary<string, object>)requests[0])["isBlocking"] = null;
            f.Write(1, 4, requests, new object[0], false);
            Check(f.Apply(null).Current.AttentionBlocking == null, "Unknown blocking must not collapse to nonblocking");
            ((Dictionary<string, object>)requests[0])["isBlocking"] = true;
            f.Write(1, 5, requests, new object[0], false);
            var blocking = f.Apply(null);
            Check(blocking.Current.AttentionBlocking == true && blocking.Current.State == TaskActivityState.WaitingForInput,
                "Any blocking request must keep attention blocking");
        }
    }

    private static void ResolutionAndUnknownTurns()
    {
        using (var f = new Fixture())
        {
            f.Write(1, 1, new object[0], new object[] { Thread("thread", "turn", "running") }, false);
            var original = Waiting();
            var resumed = f.Apply(original);
            Check(resumed.Current.State == TaskActivityState.Running && resumed.Current.AttentionKind == "" &&
                resumed.Current.AttentionDetail == "" && resumed.Current.TurnTokens.TotalTokens == 100,
                "Complete running status did not clear matching stale log attention");
            Check(original.State == TaskActivityState.WaitingForInput && original.AttentionKind == "input", "Resolution mutated parser task");
            var fromRows = Snapshot(null); fromRows.Tasks.Add(Waiting());
            f.Reader.Apply(fromRows, Now.AddSeconds(2));
            Check(fromRows.Current != null && fromRows.Current.State == TaskActivityState.Running, "Resolved log task did not re-enter Current");
            f.Write(1, 2, new object[0], new object[] { Thread("thread", "turn", "idle") }, false);
            var idle = f.Apply(Waiting());
            Check(idle.Current == null && idle.Tasks[0].State == TaskActivityState.Unknown && idle.Changes.Count == 0,
                "Idle live status must not fabricate task completion");
            f.Write(1, 3, new object[0], new object[] { Thread("thread", "turn", "unknown") }, false);
            Check(f.Apply(Waiting()).Current.AttentionKind == "input", "Unknown thread status cannot prove a prompt was answered");
            f.Write(1, 4, new object[0], new object[] { Thread("thread", "turn", "running") }, true);
            Check(f.Apply(Waiting()).Current.AttentionKind == "input", "Incomplete snapshot falsely cleared log attention");
            f.Write(1, 4, new object[0], new object[] { Thread("thread", "different-turn", "running") }, false);
            Check(f.Apply(Waiting()).Current.AttentionKind == "input", "Another turn's resolution cleared the current question");
            f.Write(1, 4, new object[] { Request("n:1", "thread", "new-turn", "input", null, 3) }, new object[0], false);
            var unknown = f.Apply(Task("thread", "turn"));
            Check(unknown.Current.TurnId == "new-turn" && unknown.Current.Title == "" && unknown.Current.TurnTokens == null &&
                unknown.Current.Tokens == null && unknown.Current.LastTokens == null && unknown.Current.StartedAtUtc == null,
                "New live turn borrowed the previous conversation or its token usage");
            Check(unknown.Current.ProjectName == "Project" && unknown.Current.WorkingDirectory == @"C:\work\Project" &&
                unknown.Current.Model == "test-model" && unknown.Current.HasLimitedHistory,
                "Safe thread metadata was not retained for a new live turn");
            f.Write(1, 5, new object[] { Request("n:2", "thread", "", "external", null, -30) },
                new object[] { Thread("thread", "turn", "running") }, false);
            var unbound = f.Apply(Task("thread", "turn"));
            Check(unbound.Current.TurnId == "" && unbound.Current.TurnTokens == null && unbound.Current.Title == "",
                "An old request without a turn was attached to a later turn");
            f.Write(1, 6, new object[] { Request("n:3", "thread", "", "external", null, 2) },
                new object[] { Thread("thread", "turn", "running") }, false);
            Check(f.Apply(Task("thread", "turn")).Current.TurnTokens.TotalTokens == 100,
                "Known live turn did not resolve a current untagged request");
            f.Write(1, 7, new object[] { Request("n:4", "thread", "", "input", null, 3) }, new object[0], false);
            Check(f.Apply(Task("thread", "turn")).Current.TurnId == "turn", "Recorded current turn fallback was lost");
        }
    }

    private static void CacheFailuresAndLifecycle()
    {
        using (var f = new Fixture())
        {
            object[] pending = { Request("n:1", "thread", "turn", "command-approval", true, -10) };
            string path = f.Write(1, 1, pending, new object[0], false);
            Check(f.Apply(null).Current != null, "Initial pending request was not cached");
            f.WriteRaw(1, "{invalid");
            var held = f.Apply(null);
            Check(held.LiveStatusConnected && held.LiveStatusIncomplete && held.Current.AttentionKind == "command-approval" &&
                held.Current.StateObservedAtUtc == Now.AddSeconds(-10), "Transient malformed rewrite lost or refreshed a validated request");
            var terminal = Task("thread", "turn"); terminal.State = TaskActivityState.Completed;
            terminal.FinishedAtUtc = terminal.StateObservedAtUtc = Now;
            var completed = Snapshot(null); completed.Recent.Add(terminal);
            f.Reader.Apply(completed, Now.AddSeconds(20));
            Check(completed.Current == null && completed.Recent[0].State == TaskActivityState.Completed,
                "Last-good cache resurrected a completed task");
            var fresh = new TaskLiveStatusReader(f.DirectoryPath, delegate { return true; });
            var noCache = Snapshot(null); fresh.Apply(noCache, Now);
            Check(!noCache.LiveStatusConnected && noCache.LiveStatusIncomplete && noCache.Current == null,
                "Malformed new snapshot invented state without a valid cache");
            f.WriteRaw(1, new string('x', 65537));
            Check(f.Apply(null).Current != null && f.Apply(null).LiveStatusIncomplete, "Oversized rewrite should keep only cached validated state");
            f.WriteRaw(1, "");
            Check(f.Apply(null).Current != null, "Empty transient rewrite discarded the last valid request");
            f.Write(1, 4, new object[0], new object[] { Thread("thread", "turn", "running") }, false);
            var recovered = f.Apply(Waiting());
            Check(!recovered.LiveStatusIncomplete && recovered.Current.AttentionKind == "", "Valid recovery did not replace cached failure state");
            f.Write(1, 5, pending, new object[0], false); f.Apply(null);
            // Sharing violation has the same semantics as an atomic replacement
            // that cannot yet be opened on Windows.
            f.Write(1, 6, pending, new object[0], false);
            using (var locked = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                var during = f.Apply(null);
                Check(during.Current != null && during.LiveStatusConnected, "A live locked replacement made pending state disappear");
                if (Environment.OSVersion.Platform == PlatformID.Win32NT)
                    Check(during.LiveStatusIncomplete, "Windows sharing violation did not mark retained status incomplete");
            }
            f.Alive.Remove(1);
            Check(!f.Apply(null).LiveStatusConnected && CachedCount(f.Reader) == 0, "Dead process retained cached attention");
            f.Alive[1] = f.Start(1); f.Apply(null);
            f.Alive[1] = f.Start(1) + 1;
            Check(!f.Apply(null).LiveStatusConnected && CachedCount(f.Reader) == 0, "PID reuse bypassed process-start identity");
            f.Alive[1] = f.Start(1); f.Apply(null); File.Delete(path);
            Check(!f.Apply(null).LiveStatusConnected && CachedCount(f.Reader) == 0, "Deleted relay file retained cache indefinitely");
        }
    }

    private static void ValidationAndLimits()
    {
        using (var f = new Fixture())
        {
            f.Alive[1] = f.Start(1);
            var valid = f.Document(1, 1, new object[0], new object[0], false);
            foreach (var pair in new[] { D("version", 2), D("version", "1"), D("processId", 2),
                D("processStartUtcTicks", f.Start(1) + 1), D("updatedUtc", "invalid"), D("incomplete", "false"),
                D("requests", "wrong"), D("threads", null) })
            {
                var bad = new Dictionary<string, object>(valid); foreach (var item in pair) bad[item.Key] = item.Value;
                f.WriteRaw(1, Json.Serialize(bad));
                var snapshot = f.Apply(null);
                Check(!snapshot.LiveStatusConnected && snapshot.LiveStatusIncomplete && snapshot.Current == null, "Invalid envelope was accepted: " + pair.Keys.First());
            }
            string path = f.FilePath(1); File.WriteAllBytes(path, new byte[] { 0xff, 0xfe, 0xff }); f.Touch(path);
            Check(!f.Apply(null).LiveStatusConnected, "Invalid UTF-8 envelope was accepted");
            var itemBad = new[] {
                D("id", "opaque"), D("threadId", "bad\nthread"), D("kind", "invented"), D("isBlocking", "true"),
                D("observedUtc", 3), D("itemId", new string('x', 161)), D("turnId", 12) };
            foreach (var replacement in itemBad)
            {
                var request = Request("n:1", "thread", "turn", "input", null, 0);
                foreach (var value in replacement) request[value.Key] = value.Value;
                f.Write(1, 1, new object[] { request }, new object[0], false);
                var result = f.Apply(null);
                Check(result.LiveStatusConnected && result.LiveStatusIncomplete && result.Current == null, "Invalid request was displayed: " + replacement.Keys.First());
            }
            f.Write(1, 2, new object[] { Request("n:1", "thread", "turn", "input", true, 0),
                Request("n:1", "different", "turn", "external", false, 1) }, new object[0], false);
            var duplicate = f.Apply(null);
            Check(duplicate.LiveStatusIncomplete && duplicate.Current.Id == "thread", "Conflicting duplicate ID did not remain bounded and incomplete");
            var requests = Enumerable.Range(0, 65).Select(i => (object)Request("n:" + i, "thread", "turn", "input", false, i)).ToArray();
            f.Write(1, 65, requests, new object[0], false);
            var bounded = f.Apply(null);
            Check(bounded.LiveStatusIncomplete && bounded.Current.StateObservedAtUtc == Now.AddSeconds(63), "Request bound was not enforced");
            var threads = Enumerable.Range(0, 33).Select(i => (object)Thread("thread" + i, "turn", "running")).ToArray();
            f.Write(1, 66, new object[0], threads, false);
            Check(f.Apply(Waiting()).LiveStatusIncomplete && f.Apply(Waiting()).Current.AttentionKind == "input", "Thread overflow falsely supplied complete negative coverage");
        }
        using (var f = new Fixture())
        {
            f.Write(1, 1, new object[] { Request("n:1", "live", "turn", "input", true, 0) }, new object[0], false);
            for (int i = 2; i <= 35; i++) { f.Write(i, i, new object[0], new object[0], false); f.Alive.Remove(i); }
            var result = f.Apply(null);
            Check(result.Current != null && result.Current.Id == "live" && !result.LiveStatusIncomplete,
                "Newer dead-process files crowded the genuine relay out of the live read budget");
            Check(f.Probes <= 256 && CachedCount(f.Reader) == 1, "Dead-process discovery exceeded its fixed budget");
        }
        using (var f = new Fixture())
        {
            for (int i = 1; i <= 17; i++) f.Write(i, i, new object[0], new object[0], false);
            Check(f.Apply(null).LiveStatusIncomplete && CachedCount(f.Reader) <= 16, "Live file count was not bounded");
        }
        using (var f = new Fixture())
        {
            for (int i = 0; i < 300; i++) File.WriteAllText(Path.Combine(f.DirectoryPath, i + ".tmp"), "x");
            Check(f.Apply(null).LiveStatusIncomplete && f.Probes <= 256, "Directory entry discovery was unbounded");
        }
        using (var f = new Fixture())
        {
            Directory.CreateDirectory(f.FilePath(1));
            Check(f.Apply(null).LiveStatusIncomplete && !f.Apply(null).LiveStatusConnected, "A directory masquerading as JSON was read");
        }
    }

    private static void ActualProcessIdentity()
    {
        using (var f = new Fixture())
        using (var process = Process.GetCurrentProcess())
        {
            long ticks = process.StartTime.ToUniversalTime().Ticks;
            var doc = f.Document(process.Id, 1, new object[0], new object[0], false);
            doc["processStartUtcTicks"] = ticks;
            string path = Path.Combine(f.DirectoryPath, process.Id + "-" + ticks + ".json");
            File.WriteAllText(path, Json.Serialize(doc), Utf8);
            var reader = new TaskLiveStatusReader(f.DirectoryPath, null);
            var snapshot = Snapshot(null); reader.Apply(snapshot, Now);
            Check(snapshot.LiveStatusConnected, "Real process identity was not accepted");
            File.Delete(path); doc["processStartUtcTicks"] = ticks + 1;
            File.WriteAllText(Path.Combine(f.DirectoryPath, process.Id + "-" + (ticks + 1) + ".json"), Json.Serialize(doc), Utf8);
            snapshot = Snapshot(null); reader.Apply(snapshot, Now);
            Check(!snapshot.LiveStatusConnected, "Real PID validation ignored process start time");
        }
    }

    private static string Record(string type, object payload, int second)
    { return Json.Serialize(D("timestamp", Now.AddSeconds(second).ToString("O"), "type", type, "payload", payload)); }
    private static string Event(string type, int second, params object[] pairs)
    { var payload = D(pairs); payload["type"] = type; return Record("event_msg", payload, second); }
    private static void MonitorIntegration()
    {
        using (var f = new Fixture())
        {
            string home = Path.Combine(f.DirectoryPath, "codex-home");
            object[] request = { Request("n:1", "thread", "turn", "command-approval", true, -5) };
            f.Write(1, 1, request, new object[] { Thread("thread", "turn", "running") }, false);
            using (var missing = new TaskActivityMonitor(home, Now, TimeZoneInfo.Utc, f.Reader))
            {
                var result = missing.ScanNow(Now);
                Check(!result.IsAvailable && result.LiveStatusConnected && result.Current != null && result.Current.TurnTokens == null,
                    "Live requests should remain visible when there are no rollout files yet");
                Check(result.WeekTokens == null && result.Changes.Count == 0, "Bridge-only mode fabricated usage or notifications");
            }
            string sessions = Path.Combine(home, "sessions"); Directory.CreateDirectory(sessions);
            string log = Path.Combine(sessions, "session.jsonl");
            File.WriteAllText(log, Record("session_meta", D("id", "thread", "cwd", @"C:\work\Project", "originator", "vscode"), -25) + "\n" +
                Event("task_started", -20, "turn_id", "turn") + "\n" + Event("user_message", -19, "message", "Task title") + "\n" +
                Event("token_count", -10, "info", D("total_token_usage", D("total_tokens", 100, "input_tokens", 80, "output_tokens", 20))) + "\n", Utf8);
            using (var monitor = new TaskActivityMonitor(home, Now, TimeZoneInfo.Utc, f.Reader))
            {
                var first = monitor.ScanNow(Now);
                Check(first.Current.AttentionKind == "command-approval" && first.Current.TurnTokens.TotalTokens == 100 &&
                    first.WeekTokens == 100 && first.MonthTokens == 100 && first.Changes.Count == 0,
                    "Monitor integration changed actual rollout accounting or initial notifications");
                f.Write(1, 2, new object[0], new object[] { Thread("thread", "turn", "running") }, false);
                var resolved = monitor.ScanNow(Now.AddSeconds(3));
                Check(resolved.Current.State == TaskActivityState.Running && resolved.Current.AttentionKind == "" &&
                    resolved.WeekTokens == 100 && resolved.Changes.Count == 0, "Resolved request left parser state poisoned");
                // No log writes, token changes or parallel conversation are needed
                // to publish and then clear a genuine runtime waiting flag.
                var flagged = Thread("thread", "turn", "running");
                flagged["attentionKind"] = "approval";
                flagged["observedUtc"] = Now.AddSeconds(3).ToString("O");
                f.Write(1, 3, new object[0], new object[] { flagged }, true);
                var waiting = monitor.ScanNow(Now.AddSeconds(3));
                Check(waiting.Current != null && waiting.Current.State == TaskActivityState.WaitingForInput &&
                    waiting.Current.AttentionKind == "approval" && waiting.Tasks.Count == 1 && waiting.Current.TurnTokens.TotalTokens == 100,
                    "Single task ignored runtime approval while its rollout and tokens were unchanged");
                f.Write(1, 3, new object[0], new object[] { Thread("thread", "turn", "running") }, true);
                resolved = monitor.ScanNow(Now.AddSeconds(3));
                Check(resolved.Current != null && resolved.Current.State == TaskActivityState.Running && resolved.Current.AttentionKind == "",
                    "Single-task runtime flag did not clear without a new rollout event");
                File.AppendAllText(log, Event("task_complete", 4, "turn_id", "turn") + "\n", Utf8);
                f.Write(1, 10, request, new object[] { Thread("thread", "turn", "running") }, false);
                var completed = monitor.ScanNow(Now.AddSeconds(11));
                Check(completed.Current == null && completed.Recent.Count == 1 && completed.Recent[0].State == TaskActivityState.Completed,
                    "Stale bridge record resurrected a completed rollout task in the real monitor scan");
                Check(completed.Changes.Count == 1 && completed.Changes[0].State == TaskActivityState.Completed &&
                    completed.Changes[0].PreviousState == TaskActivityState.Running && completed.WeekTokens == 100,
                    "Display-only attention interfered with the genuine completion transition");
            }
        }
    }

    public static int Main()
    {
        try
        {
            RequestsAndReadOnlyAccounting(); ObservationTimesAndTerminalPriority(); MultipleThreadsAndBlocking();
            ResolutionAndUnknownTurns(); CacheFailuresAndLifecycle(); ValidationAndLimits(); ActualProcessIdentity(); MonitorIntegration(); RuntimeFlags();
            Console.WriteLine("PASS: " + checks.ToString(CultureInfo.InvariantCulture) + " live status checks."); return 0;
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
$compilerArgs = @('/nologo', '/target:exe', '/langversion:5', '/optimize+', "/out:$testExe", '/reference:System.dll',
    '/reference:System.Core.dll', '/reference:System.Web.Extensions.dll',
    (Join-Path $repoRoot 'src\TaskActivityMonitor.cs'), (Join-Path $repoRoot 'src\LiveTaskStatus.cs'), $testSource)
if ($RuntimePath) { & $RuntimePath $CompilerPath '-sdk:4.8' @compilerArgs }
else { & $CompilerPath @compilerArgs }
if ($LASTEXITCODE -ne 0) { throw "Live status regression compilation failed: $LASTEXITCODE" }
if ($RuntimePath) { & $RuntimePath $testExe }
else { & $testExe }
if ($LASTEXITCODE -ne 0) { throw "Live status regressions failed: $LASTEXITCODE" }

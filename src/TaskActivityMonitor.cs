using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace CodexRateMonitorNative
{
    internal enum TaskActivityState { Unknown, Running, WaitingForInput, Completed, Failed, Interrupted, Stale }

    internal sealed class TaskTokenUsage
    {
        public long? TotalTokens { get; set; }
        public long? InputTokens { get; set; }
        public long? CachedInputTokens { get; set; }
        public long? OutputTokens { get; set; }
        public long? ReasoningOutputTokens { get; set; }

        public TaskTokenUsage Clone() { return (TaskTokenUsage)MemberwiseClone(); }

        internal static TaskTokenUsage Zero()
        {
            return new TaskTokenUsage { TotalTokens = 0, InputTokens = 0, CachedInputTokens = 0,
                OutputTokens = 0, ReasoningOutputTokens = 0 };
        }

        internal static TaskTokenUsage Difference(TaskTokenUsage current, TaskTokenUsage baseline)
        {
            if (current == null || baseline == null) return null;
            // Rollback, compaction or a changed accounting epoch invalidates a turn delta.
            if (Decreased(current.TotalTokens, baseline.TotalTokens) || Decreased(current.InputTokens, baseline.InputTokens)
                || Decreased(current.OutputTokens, baseline.OutputTokens)) return null;
            return new TaskTokenUsage {
                TotalTokens = Subtract(current.TotalTokens, baseline.TotalTokens),
                InputTokens = Subtract(current.InputTokens, baseline.InputTokens),
                CachedInputTokens = Subtract(current.CachedInputTokens, baseline.CachedInputTokens),
                OutputTokens = Subtract(current.OutputTokens, baseline.OutputTokens),
                ReasoningOutputTokens = Subtract(current.ReasoningOutputTokens, baseline.ReasoningOutputTokens)
            };
        }

        private static bool Decreased(long? current, long? baseline)
        { return current.HasValue && baseline.HasValue && current.Value < baseline.Value; }
        private static long? Subtract(long? current, long? baseline)
        { return current.HasValue && baseline.HasValue && current.Value >= baseline.Value ? current - baseline : null; }
    }

    internal sealed class TaskPlanStep
    {
        public string Step { get; set; }
        public string Status { get; set; }
        public TaskPlanStep Clone() { return (TaskPlanStep)MemberwiseClone(); }
    }

    internal sealed class TaskActivity
    {
        public string Id { get; set; }
        public string TurnId { get; set; }
        public string Title { get; set; }
        public string ProjectName { get; set; }
        public string WorkingDirectory { get; set; }
        public string Model { get; set; }
        public string Source { get; set; }
        public string AgentRole { get; set; }
        public string ParentThreadId { get; set; }
        public TaskActivityState State { get; set; }
        public DateTimeOffset? StartedAtUtc { get; set; }
        public DateTimeOffset? FinishedAtUtc { get; set; }
        public DateTimeOffset LastActivityUtc { get; set; }
        public DateTimeOffset StateObservedAtUtc { get; set; }
        public DateTimeOffset? TokenUpdatedAtUtc { get; set; }
        public TaskTokenUsage Tokens { get; set; }
        public TaskTokenUsage LastTokens { get; set; }
        public TaskTokenUsage TurnTokens { get; set; }
        public List<TaskPlanStep> Plan { get; set; }
        public bool HasLimitedHistory { get; set; }

        public TaskActivity()
        {
            Id = TurnId = Title = ProjectName = WorkingDirectory = Model = Source = AgentRole = ParentThreadId = "";
            Plan = new List<TaskPlanStep>();
        }

        public TaskActivity Clone()
        {
            var copy = (TaskActivity)MemberwiseClone();
            copy.Tokens = Tokens == null ? null : Tokens.Clone();
            copy.LastTokens = LastTokens == null ? null : LastTokens.Clone();
            copy.TurnTokens = TurnTokens == null ? null : TurnTokens.Clone();
            copy.Plan = Plan.Select(p => p.Clone()).ToList();
            return copy;
        }
    }

    internal sealed class TaskActivityChange
    {
        public TaskActivity Task { get; set; }
        public TaskActivityState PreviousState { get; set; }
        public TaskActivityState State { get; set; }
        public string Kind { get; set; }
    }

    internal sealed class TaskActivitySnapshot
    {
        public List<TaskActivity> Tasks { get; set; }
        public DateTimeOffset ScannedAtUtc { get; set; }
        public string SourceDirectory { get; set; }
        public bool IsAvailable { get; set; }
        public bool IsInitialScan { get; set; }
        public string StatusCode { get; set; }
        public List<TaskActivityChange> Changes { get; set; }

        public TaskActivitySnapshot()
        {
            Tasks = new List<TaskActivity>(); Changes = new List<TaskActivityChange>();
            SourceDirectory = ""; StatusCode = "missing";
        }

        public TaskActivitySnapshot Clone()
        {
            var copy = (TaskActivitySnapshot)MemberwiseClone();
            copy.Tasks = Tasks.Select(t => t.Clone()).ToList();
            copy.Changes = Changes.Select(c => new TaskActivityChange {
                Task = c.Task.Clone(), PreviousState = c.PreviousState, State = c.State, Kind = c.Kind }).ToList();
            return copy;
        }
    }

    // Reads only explicit rollout records. Model prose, reasoning and command output are
    // never interpreted as lifecycle events, and are not retained in a snapshot.
    internal sealed class TaskLogParser
    {
        internal const int MaximumLineBytes = 512 * 1024;
        private readonly JavaScriptSerializer json = new JavaScriptSerializer {
            MaxJsonLength = MaximumLineBytes, RecursionLimit = 40 };
        private TaskTokenUsage turnBaseline;
        private bool completeHistory;
        private bool recordTimestampKnown;
        private string waitingCallId = "";
        public TaskActivity Activity { get; private set; }
        public int InvalidRecords { get; private set; }

        public TaskLogParser(string fallbackId, bool fromBeginning)
        {
            Activity = new TaskActivity { Id = fallbackId, HasLimitedHistory = !fromBeginning };
            completeHistory = fromBeginning;
        }

        public void MarkHistoryGap()
        {
            completeHistory = false; turnBaseline = null;
            Activity.TurnTokens = null; Activity.HasLimitedHistory = true;
            Activity.State = TaskActivityState.Unknown;
            Activity.StartedAtUtc = Activity.FinishedAtUtc = Activity.TokenUpdatedAtUtc = null;
            Activity.StateObservedAtUtc = default(DateTimeOffset);
            Activity.TurnId = ""; Activity.Tokens = Activity.LastTokens = null;
            Activity.Plan.Clear(); waitingCallId = "";
        }

        public void ConsumeLine(string line, DateTimeOffset observedAtUtc)
        {
            if (String.IsNullOrWhiteSpace(line)) return;
            if (line.Length > MaximumLineBytes) { InvalidRecords++; return; }
            try
            {
                var record = json.DeserializeObject(line) as Dictionary<string, object>;
                if (record == null) return;
                string type = Text(record, "type");
                var payload = Object(record, "payload");
                if (payload == null) return;
                DateTimeOffset at = Timestamp(Text(record, "timestamp"), observedAtUtc, out recordTimestampKnown);
                if (type == "session_meta") ReadMetadata(payload, at);
                else if (type == "turn_context")
                {
                    ReadContext(payload); // Context may be replayed; it does not prove a turn is active.
                }
                else if (type == "event_msg") ReadEvent(payload, at);
                else if (type == "response_item") ReadResponseItem(payload, at);
            }
            catch (ArgumentException) { InvalidRecords++; }
            catch (InvalidOperationException) { InvalidRecords++; }
            catch (FormatException) { InvalidRecords++; }
            catch (OverflowException) { InvalidRecords++; }
        }

        private void ReadMetadata(Dictionary<string, object> payload, DateTimeOffset at)
        {
            string id = Text(payload, "id"); if (id.Length > 0) Activity.Id = Clean(id, 160);
            ReadContext(payload);
            Activity.Source = Clean(Text(payload, "originator"), 80);
            string source = Text(payload, "source");
            if (source.Length > 0) Activity.Source = Clean(source, 80);
            else if (Object(payload, "source") != null && Object(payload, "source").ContainsKey("subagent"))
                Activity.Source = "subagent";
            Activity.AgentRole = Clean(Text(payload, "agent_role"), 80);
            if (Activity.AgentRole.Length == 0) Activity.AgentRole = Clean(Text(payload, "agent_type"), 80);
            Activity.ParentThreadId = Clean(Text(payload, "parent_thread_id"), 160);
            string title = Text(payload, "title");
            if (title.Length > 0) Activity.Title = Clean(title, 120);
            if (Activity.LastActivityUtc == default(DateTimeOffset)) Activity.LastActivityUtc = at;
        }

        private void ReadContext(Dictionary<string, object> payload)
        {
            string cwd = Text(payload, "cwd");
            if (cwd.Length > 0)
            {
                Activity.WorkingDirectory = Clean(cwd, 2048);
                string normalized = cwd.TrimEnd('/', '\\').Replace('\\', '/');
                int split = normalized.LastIndexOf('/');
                Activity.ProjectName = Clean(split >= 0 ? normalized.Substring(split + 1) : normalized, 100);
            }
            string model = Text(payload, "model");
            if (model.Length > 0) Activity.Model = Clean(model, 100);
        }

        private void ReadEvent(Dictionary<string, object> payload, DateTimeOffset at)
        {
            string type = Text(payload, "type");
            if (type == "task_started" || type == "turn_started")
            {
                string turnId = Text(payload, "turn_id");
                // Duplicate start notifications must not move a token baseline.
                if (turnId.Length > 0 && turnId == Activity.TurnId && Activity.StartedAtUtc.HasValue) return;
                if (turnId.Length == 0 || turnId != Activity.TurnId || !Activity.StartedAtUtc.HasValue)
                {
                    turnBaseline = Activity.Tokens == null ? (completeHistory ? TaskTokenUsage.Zero() : null) : Activity.Tokens.Clone();
                    Activity.TurnTokens = null; Activity.LastTokens = null;
                    Activity.StartedAtUtc = recordTimestampKnown ? (DateTimeOffset?)at : null;
                    Activity.FinishedAtUtc = null;
                    Activity.Plan.Clear(); waitingCallId = "";
                }
                Activity.TurnId = Clean(turnId, 160);
                SetState(TaskActivityState.Running, at);
            }
            else if (type == "task_complete" || type == "turn_complete")
            {
                if (!MatchesTurn(payload)) return;
                TaskActivityState next = Object(payload, "error") != null ? TaskActivityState.Failed : TaskActivityState.Completed;
                if (Activity.State == next) return;
                SetState(next, at);
                Activity.FinishedAtUtc = recordTimestampKnown ? (DateTimeOffset?)at : null; waitingCallId = "";
            }
            else if (type == "turn_aborted")
            {
                if (!MatchesTurn(payload)) return;
                TaskActivityState next = Object(payload, "error") != null ? TaskActivityState.Failed : TaskActivityState.Interrupted;
                if (Activity.State == next) return;
                SetState(next, at);
                Activity.FinishedAtUtc = recordTimestampKnown ? (DateTimeOffset?)at : null; waitingCallId = "";
            }
            else if (type == "token_count")
            {
                var info = Object(payload, "info");
                if (info == null) return; // A rate-limit-only update does not erase known counts.
                var total = ReadTokens(Object(info, "total_token_usage"));
                var last = ReadTokens(Object(info, "last_token_usage"));
                if (total != null)
                {
                    if (Activity.Tokens != null && Activity.Tokens.TotalTokens.HasValue && total.TotalTokens.HasValue
                        && total.TotalTokens.Value < Activity.Tokens.TotalTokens.Value) turnBaseline = null;
                    Activity.Tokens = total; // This is a snapshot, NEVER an increment.
                    Activity.TurnTokens = TaskTokenUsage.Difference(total, turnBaseline);
                }
                if (last != null) Activity.LastTokens = last;
                if (total != null || last != null) { Activity.TokenUpdatedAtUtc = at; Touch(at); }
            }
            else if (type == "plan_update") { ReadPlan(payload); Touch(at); }
            else if (type == "user_message")
            {
                ReadTitle(Text(payload, "message")); Touch(at);
                if (Activity.State == TaskActivityState.WaitingForInput) SetState(TaskActivityState.Running, at);
            }
            else if (type == "agent_message" || type == "agent_reasoning") Touch(at);
            else if (type == "request_user_input" || type == "exec_approval_request" || type == "apply_patch_approval_request"
                || type == "request_permissions" || type == "elicitation_request")
            {
                if (!IsTerminal(Activity.State))
                {
                    waitingCallId = Clean(Text(payload, "call_id"), 160);
                    SetState(TaskActivityState.WaitingForInput, at);
                }
            }
            else if (type == "item_completed")
            {
                var item = Object(payload, "item");
                if (item == null) return;
                string itemType = Text(item, "type");
                if (itemType == "user_message" || itemType == "userMessage") ReadUserContent(item);
                else if (itemType == "plan") ReadPlan(item);
                Touch(at);
            }
            // Error/stream_error, tool failures and silence do not prove task failure.
        }

        private void ReadResponseItem(Dictionary<string, object> payload, DateTimeOffset at)
        {
            string type = Text(payload, "type");
            if (type == "message" && Text(payload, "role") == "user") { ReadUserContent(payload); Touch(at); }
            else if (type == "function_call")
            {
                string name = Text(payload, "name"); int dot = name.LastIndexOf('.');
                if (dot >= 0) name = name.Substring(dot + 1);
                if (name == "update_plan")
                {
                    string args = Text(payload, "arguments");
                    if (args.Length > 0 && args.Length <= 65536)
                        ReadPlan(json.DeserializeObject(args) as Dictionary<string, object>);
                }
                else if (name == "request_user_input" && !IsTerminal(Activity.State))
                {
                    waitingCallId = Clean(Text(payload, "call_id"), 160);
                    SetState(TaskActivityState.WaitingForInput, at);
                }
                Touch(at);
            }
            else if (type == "function_call_output")
            {
                if (Activity.State == TaskActivityState.WaitingForInput && waitingCallId.Length > 0
                    && waitingCallId == Text(payload, "call_id"))
                { waitingCallId = ""; SetState(TaskActivityState.Running, at); }
                Touch(at);
            }
            else if (type == "custom_tool_call" || type == "custom_tool_call_output"
                || type == "local_shell_call" || type == "web_search_call") Touch(at);
        }

        private bool MatchesTurn(Dictionary<string, object> payload)
        {
            string turnId = Text(payload, "turn_id");
            if (turnId.Length > 0 && Activity.TurnId.Length > 0 && turnId != Activity.TurnId) return false;
            if (turnId.Length > 0) Activity.TurnId = Clean(turnId, 160);
            return true;
        }

        private void ReadUserContent(Dictionary<string, object> payload)
        {
            object value;
            if (!payload.TryGetValue("content", out value)) return;
            var items = value as object[]; if (items == null) return;
            foreach (object item in items)
            {
                var part = item as Dictionary<string, object>; if (part == null) continue;
                string kind = Text(part, "type");
                if (kind != "input_text" && kind != "text") continue;
                if (ReadTitle(Text(part, "text"))) break;
            }
        }

        private bool ReadTitle(string text)
        {
            if (String.IsNullOrWhiteSpace(text)) return false;
            string trimmed = text.Trim();
            // Context and AGENTS blocks are not user task titles. Do not keep prompts wholesale.
            if (trimmed.StartsWith("<", StringComparison.Ordinal) || trimmed.StartsWith("# AGENTS.md", StringComparison.Ordinal)
                || trimmed.StartsWith("## Annotations", StringComparison.Ordinal)) return false;
            string title = Clean(trimmed, 120);
            if (title.Length == 0) return false;
            Activity.Title = title; return true;
        }

        private void ReadPlan(Dictionary<string, object> payload)
        {
            if (payload == null) return;
            object raw; if (!payload.TryGetValue("plan", out raw)) return;
            var list = raw as object[]; if (list == null) return;
            var steps = new List<TaskPlanStep>();
            foreach (object entry in list)
            {
                var item = entry as Dictionary<string, object>; if (item == null) continue;
                string text = Clean(Text(item, "step"), 180), status = Text(item, "status");
                if (text.Length == 0 || (status != "pending" && status != "in_progress" && status != "completed")) continue;
                steps.Add(new TaskPlanStep { Step = text, Status = status });
                if (steps.Count == 32) break;
            }
            Activity.Plan = steps;
        }

        private void SetState(TaskActivityState state, DateTimeOffset at)
        { Activity.State = state; Activity.StateObservedAtUtc = recordTimestampKnown ? at : default(DateTimeOffset); Touch(at); }
        private void Touch(DateTimeOffset at) { if (at > Activity.LastActivityUtc) Activity.LastActivityUtc = at; }
        internal static bool IsTerminal(TaskActivityState state)
        { return state == TaskActivityState.Completed || state == TaskActivityState.Failed || state == TaskActivityState.Interrupted; }
        private static TaskTokenUsage ReadTokens(Dictionary<string, object> source)
        {
            if (source == null) return null;
            var usage = new TaskTokenUsage {
                TotalTokens = Number(source, "total_tokens"), InputTokens = Number(source, "input_tokens"),
                CachedInputTokens = Number(source, "cached_input_tokens"), OutputTokens = Number(source, "output_tokens"),
                ReasoningOutputTokens = Number(source, "reasoning_output_tokens") };
            return usage.TotalTokens.HasValue || usage.InputTokens.HasValue || usage.OutputTokens.HasValue ? usage : null;
        }
        private static long? Number(Dictionary<string, object> source, string key)
        {
            object raw; if (!source.TryGetValue(key, out raw) || raw == null || raw is bool) return null;
            long value;
            return Int64.TryParse(Convert.ToString(raw, CultureInfo.InvariantCulture), NumberStyles.None,
                CultureInfo.InvariantCulture, out value) && value >= 0 ? (long?)value : null;
        }
        private static Dictionary<string, object> Object(Dictionary<string, object> source, string key)
        { object value; return source.TryGetValue(key, out value) ? value as Dictionary<string, object> : null; }
        private static string Text(Dictionary<string, object> source, string key)
        { object value; return source.TryGetValue(key, out value) ? value as string ?? "" : ""; }
        private static DateTimeOffset Timestamp(string value, DateTimeOffset fallback, out bool known)
        {
            DateTimeOffset parsed;
            known = DateTimeOffset.TryParse(value, CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out parsed)
                && parsed.Year >= 2000 && parsed <= fallback.AddMinutes(5);
            return known ? parsed.ToUniversalTime() : fallback;
        }
        internal static string Clean(string value, int length)
        {
            if (String.IsNullOrEmpty(value)) return "";
            var output = new StringBuilder(Math.Min(length, value.Length)); bool space = false;
            foreach (char c in value)
            {
                if (Char.IsControl(c) || Char.IsWhiteSpace(c)) { space = output.Length > 0; continue; }
                if (space && output.Length < length) output.Append(' ');
                space = false;
                if (output.Length >= length) break;
                output.Append(c);
            }
            if (output.Length > 0 && Char.IsHighSurrogate(output[output.Length - 1])) output.Length--;
            return output.ToString();
        }
    }

    // A bounded, read-only tailer. No authentication files, processes, network
    // requests, or task-control operations are involved.
    internal sealed class TaskActivityMonitor : IDisposable
    {
        private const int MaximumFiles = 48;
        private const int MaximumDirectories = 256;
        private const int MaximumDiscoveredFiles = 2048;
        private const int MaximumReadPerFile = 1024 * 1024;
        private const int MaximumReadPerScan = 8 * 1024 * 1024;
        private readonly object snapshotLock = new object();
        private readonly object changedLock = new object();
        private readonly object watcherLock = new object();
        private readonly Dictionary<string, FileCursor> files = new Dictionary<string, FileCursor>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> changedPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly string sessionsDirectory;
        private readonly DateTimeOffset startedAtUtc;
        private TaskActivitySnapshot snapshot;
        private Timer timer;
        private FileSystemWatcher watcher;
        private int scanning;
        private int disposed;
        private int forceDiscovery;
        private bool hasScanned;
        private DateTimeOffset nextDiscoveryUtc;
        public event Action<TaskActivitySnapshot> Updated;

        public TaskActivityMonitor() : this(DefaultCodexHome(), DateTimeOffset.UtcNow) { }
        public TaskActivityMonitor(string codexHome) : this(codexHome, DateTimeOffset.UtcNow) { }
        internal TaskActivityMonitor(string codexHome, DateTimeOffset startedUtc)
        {
            sessionsDirectory = Path.Combine(Path.GetFullPath(codexHome), "sessions");
            startedAtUtc = startedUtc;
            snapshot = new TaskActivitySnapshot { SourceDirectory = sessionsDirectory, IsInitialScan = true };
        }

        private static string DefaultCodexHome()
        {
            string configured = Environment.GetEnvironmentVariable("CODEX_HOME");
            if (!String.IsNullOrWhiteSpace(configured)) return configured;
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
        }

        public void Start()
        {
            lock (watcherLock)
            {
                if (Volatile.Read(ref disposed) != 0 || timer != null) return;
                timer = new Timer(delegate { Refresh(); }, null, 0, 3000);
            }
        }

        public void Refresh()
        {
            if (Volatile.Read(ref disposed) != 0 || Interlocked.CompareExchange(ref scanning, 1, 0) != 0) return;
            ThreadPool.QueueUserWorkItem(delegate
            {
                try
                {
                    TaskActivitySnapshot next = ScanNow(DateTimeOffset.UtcNow);
                    if (Volatile.Read(ref disposed) != 0) return;
                    Action<TaskActivitySnapshot> handler = Updated;
                    if (handler != null) { try { handler(next.Clone()); } catch (InvalidOperationException) { } }
                }
                catch (IOException) { PublishFailure(); }
                catch (UnauthorizedAccessException) { PublishFailure(); }
                catch (ArgumentException) { PublishFailure(); }
                catch (System.Security.SecurityException) { PublishFailure(); }
                catch (ObjectDisposedException) { }
                finally { Interlocked.Exchange(ref scanning, 0); }
            });
        }

        public TaskActivitySnapshot GetSnapshot() { lock (snapshotLock) return snapshot.Clone(); }

        private void PublishFailure()
        {
            if (Volatile.Read(ref disposed) != 0) return;
            TaskActivitySnapshot failed = GetSnapshot();
            failed.StatusCode = "error"; failed.Changes.Clear(); failed.ScannedAtUtc = DateTimeOffset.UtcNow;
            lock (snapshotLock) snapshot = failed;
            Action<TaskActivitySnapshot> handler = Updated;
            if (handler != null) { try { handler(failed.Clone()); } catch (InvalidOperationException) { } }
        }

        internal TaskActivitySnapshot ScanNow(DateTimeOffset now)
        {
            TaskActivitySnapshot prior = GetSnapshot();
            var next = new TaskActivitySnapshot { ScannedAtUtc = now, SourceDirectory = sessionsDirectory,
                IsInitialScan = !hasScanned, IsAvailable = Directory.Exists(sessionsDirectory) };
            hasScanned = true;
            if (!next.IsAvailable) { Store(next); return next; }
            EnsureWatcher();
            bool partial = false;
            var candidates = new HashSet<string>(files.Keys, StringComparer.OrdinalIgnoreCase);
            lock (changedLock) { candidates.UnionWith(changedPaths); changedPaths.Clear(); }
            if (now >= nextDiscoveryUtc || Interlocked.Exchange(ref forceDiscovery, 0) != 0)
            {
                Discover(candidates, ref partial);
                nextDiscoveryUtc = now.AddSeconds(30);
            }
            var infos = new List<FileInfo>();
            foreach (string path in candidates)
            {
                if (Volatile.Read(ref disposed) != 0) break;
                try
                {
                    var info = new FileInfo(path);
                    if (info.Exists && (info.Attributes & FileAttributes.ReparsePoint) == 0) infos.Add(info);
                    else files.Remove(path);
                }
                catch (IOException) { partial = true; }
                catch (UnauthorizedAccessException) { partial = true; }
            }
            infos = infos.OrderByDescending(i => i.LastWriteTimeUtc).Take(MaximumFiles).ToList();
            var selected = new HashSet<string>(infos.Select(i => i.FullName), StringComparer.OrdinalIgnoreCase);
            foreach (string old in files.Keys.Where(k => !selected.Contains(k)).ToArray()) files.Remove(old);
            int remaining = MaximumReadPerScan;
            var suppress = new HashSet<string>(StringComparer.Ordinal);
            foreach (FileInfo info in infos)
            {
                if (Volatile.Read(ref disposed) != 0) break;
                FileCursor cursor;
                if (!files.TryGetValue(info.FullName, out cursor))
                {
                    cursor = new FileCursor(info.FullName);
                    files.Add(info.FullName, cursor);
                }
                try
                {
                    bool reset;
                    int used = cursor.Read(info, now, Math.Min(MaximumReadPerFile, remaining), out reset);
                    remaining -= used;
                    if (reset) suppress.Add(cursor.Parser.Activity.Id);
                    if (cursor.Position < info.Length || cursor.Parser.InvalidRecords > 0) partial = true;
                }
                catch (IOException) { partial = true; }
                catch (UnauthorizedAccessException) { partial = true; }
                if (remaining <= 0) { partial = true; break; }
            }
            // Reverts may produce more than one rollout with the same stable thread id.
            next.Tasks = files.Values.Select(c => c.Parser.Activity.Clone())
                .Where(t => t.LastActivityUtc != default(DateTimeOffset))
                .GroupBy(t => t.Id, StringComparer.Ordinal).Select(g => g.OrderByDescending(t => t.LastActivityUtc).First()).ToList();
            var previous = prior.Tasks.ToDictionary(t => t.Id, t => t, StringComparer.Ordinal);
            foreach (TaskActivity task in next.Tasks)
            {
                if (task.Title.Length == 0) task.Title = task.ProjectName.Length > 0 ? task.ProjectName : "Codex";
                TaskActivity before; previous.TryGetValue(task.Id, out before);
                bool terminal = TaskLogParser.IsTerminal(task.State);
                bool attention = task.State == TaskActivityState.WaitingForInput;
                bool isNewState = before == null || before.StateObservedAtUtc != task.StateObservedAtUtc
                    || before.TurnId != task.TurnId || before.State != task.State;
                bool observedLive = task.StateObservedAtUtc >= startedAtUtc && (before != null
                    || (task.StartedAtUtc.HasValue && task.StartedAtUtc.Value >= startedAtUtc));
                if (!next.IsInitialScan && !suppress.Contains(task.Id) && observedLive && isNewState && (terminal || attention))
                    next.Changes.Add(new TaskActivityChange { Task = task.Clone(), PreviousState = before == null ? TaskActivityState.Unknown : before.State,
                        State = task.State, Kind = attention ? "attention" : task.State.ToString().ToLowerInvariant() });
                if (task.State == TaskActivityState.Running && now - task.LastActivityUtc > TimeSpan.FromMinutes(5))
                    task.State = TaskActivityState.Stale;
            }
            next.Tasks = next.Tasks.OrderBy(t => Rank(t.State)).ThenByDescending(t => t.LastActivityUtc).Take(32).ToList();
            next.StatusCode = partial ? "partial" : "ok";
            Store(next); return next;
        }

        private static int Rank(TaskActivityState state)
        { return state == TaskActivityState.WaitingForInput ? 0 : state == TaskActivityState.Running ? 1 : state == TaskActivityState.Stale ? 2 : 3; }
        private void Store(TaskActivitySnapshot next) { lock (snapshotLock) snapshot = next; }

        private void Discover(HashSet<string> candidates, ref bool partial)
        {
            var pending = new Stack<string>(); pending.Push(sessionsDirectory);
            int directories = 0, discovered = 0;
            while (pending.Count > 0 && directories++ < MaximumDirectories && discovered < MaximumDiscoveredFiles)
            {
                if (Volatile.Read(ref disposed) != 0) return;
                string directory = pending.Pop();
                try
                {
                    foreach (string file in Directory.EnumerateFiles(directory, "*.jsonl", SearchOption.TopDirectoryOnly))
                    {
                        if (++discovered > MaximumDiscoveredFiles) break;
                        candidates.Add(file);
                    }
                    // Sorted date directories put recent sessions first without scanning all history.
                    var subdirectories = Directory.EnumerateDirectories(directory).Take(257).OrderBy(x => x, StringComparer.Ordinal).ToArray();
                    if (subdirectories.Length > 256) partial = true;
                    foreach (string child in subdirectories)
                        if ((File.GetAttributes(child) & FileAttributes.ReparsePoint) == 0) pending.Push(child);
                }
                catch (IOException) { partial = true; }
                catch (UnauthorizedAccessException) { partial = true; }
            }
            if (pending.Count > 0 || discovered >= MaximumDiscoveredFiles) partial = true;
        }

        private void EnsureWatcher()
        {
            lock (watcherLock)
            {
                if (watcher != null || Volatile.Read(ref disposed) != 0) return;
                try
                {
                    watcher = new FileSystemWatcher(sessionsDirectory, "*.jsonl") {
                        IncludeSubdirectories = true, NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite | NotifyFilters.Size };
                    watcher.Changed += OnFileChanged; watcher.Created += OnFileChanged;
                    watcher.Renamed += delegate(object sender, RenamedEventArgs args) { QueuePath(args.FullPath); };
                    watcher.Error += delegate { Interlocked.Exchange(ref forceDiscovery, 1); };
                    watcher.EnableRaisingEvents = true;
                }
                catch (IOException) { if (watcher != null) watcher.Dispose(); watcher = null; }
                catch (UnauthorizedAccessException) { if (watcher != null) watcher.Dispose(); watcher = null; }
                catch (ArgumentException) { if (watcher != null) watcher.Dispose(); watcher = null; }
                catch (System.Security.SecurityException) { if (watcher != null) watcher.Dispose(); watcher = null; }
            }
        }
        private void OnFileChanged(object sender, FileSystemEventArgs args) { QueuePath(args.FullPath); }
        private void QueuePath(string path)
        {
            if (Volatile.Read(ref disposed) != 0) return;
            lock (changedLock) if (changedPaths.Count < 256) changedPaths.Add(path);
        }
        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0) return;
            lock (watcherLock)
            {
                if (timer != null) { timer.Dispose(); timer = null; }
                if (watcher != null) { watcher.Dispose(); watcher = null; }
            }
            Updated = null;
        }

        private sealed class FileCursor
        {
            private readonly string path;
            private readonly MemoryStream partialLine = new MemoryStream();
            private static readonly Encoding Utf8 = new UTF8Encoding(false, true);
            private bool discardLine;
            private bool initialized;
            private DateTime lastWriteUtc;
            private byte[] guard = new byte[0];
            public long Position { get; private set; }
            public TaskLogParser Parser { get; private set; }

            public FileCursor(string sourcePath)
            { path = sourcePath; Parser = new TaskLogParser(Path.GetFileNameWithoutExtension(path), true); }

            public int Read(FileInfo info, DateTimeOffset now, int budget, out bool wasReset)
            {
                wasReset = false;
                if (budget <= 0 || (initialized && info.Length == Position && info.LastWriteTimeUtc == lastWriteUtc)) return 0;
                using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read,
                    FileShare.ReadWrite | FileShare.Delete, 16384, FileOptions.SequentialScan))
                {
                    bool replaced = initialized && (stream.Length < Position || !MatchesGuard(stream)
                        || (stream.Length == Position && info.LastWriteTimeUtc != lastWriteUtc));
                    if (replaced)
                    {
                        Parser = new TaskLogParser(Path.GetFileNameWithoutExtension(path), true);
                        Position = 0; partialLine.SetLength(0); discardLine = false; initialized = false;
                        wasReset = true;
                    }
                    int used = 0;
                    if (!initialized && stream.Length > MaximumReadPerFile)
                    {
                        // Preserve metadata from the head, then follow the recent tail. Missing
                        // cumulative history is explicitly recorded; no invented turn totals.
                        int head = Math.Min(65536, budget / 4);
                        used += ReadBytes(stream, 0, head, now);
                        Parser.MarkHistoryGap();
                        long tail = Math.Max(Position, stream.Length - Math.Max(1, budget - used));
                        Position = tail; partialLine.SetLength(0); discardLine = tail > 0;
                    }
                    initialized = true;
                    stream.Position = Position;
                    used += ReadBytes(stream, Position, budget - used, now);
                    lastWriteUtc = info.LastWriteTimeUtc;
                    int guardLength = (int)Math.Min(64, Position);
                    guard = new byte[guardLength];
                    stream.Position = Position - guardLength;
                    int read = stream.Read(guard, 0, guardLength);
                    if (read != guardLength) guard = new byte[0];
                    return used;
                }
            }

            private bool MatchesGuard(FileStream stream)
            {
                if (guard.Length == 0 || Position < guard.Length || stream.Length < Position) return stream.Length >= Position;
                stream.Position = Position - guard.Length;
                var check = new byte[guard.Length];
                int count = stream.Read(check, 0, check.Length);
                if (count != guard.Length) return false;
                for (int i = 0; i < check.Length; i++) if (check[i] != guard[i]) return false;
                return true;
            }

            private int ReadBytes(FileStream stream, long start, int budget, DateTimeOffset now)
            {
                stream.Position = start; Position = start;
                int total = 0; var buffer = new byte[16384];
                while (total < budget)
                {
                    int count = stream.Read(buffer, 0, Math.Min(buffer.Length, budget - total));
                    if (count == 0) break;
                    total += count; Position += count;
                    for (int i = 0; i < count; i++)
                    {
                        byte value = buffer[i];
                        if (value == 10)
                        {
                            if (!discardLine && partialLine.Length > 0)
                            {
                                try { Parser.ConsumeLine(Utf8.GetString(partialLine.GetBuffer(), 0, (int)partialLine.Length).TrimStart('\uFEFF'), now); }
                                catch (DecoderFallbackException) { }
                            }
                            partialLine.SetLength(0); discardLine = false;
                        }
                        else if (!discardLine)
                        {
                            if (partialLine.Length >= TaskLogParser.MaximumLineBytes)
                            { partialLine.SetLength(0); discardLine = true; }
                            else partialLine.WriteByte(value);
                        }
                    }
                }
                return total;
            }
        }
    }
}

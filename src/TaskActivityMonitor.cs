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
        public string ProjectKey { get; set; }
        public string WorkingDirectory { get; set; }
        public string Model { get; set; }
        public string Source { get; set; }
        public string AgentRole { get; set; }
        public string ParentThreadId { get; set; }
        public string AttentionKind { get; set; }
        public string AttentionDetail { get; set; }
        public bool? AttentionBlocking { get; set; }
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
        public string Key
        {
            get { return Id + "\n" + (!String.IsNullOrEmpty(TurnId) ? TurnId : StartedAtUtc.HasValue
                ? "@" + StartedAtUtc.Value.UtcDateTime.Ticks.ToString(CultureInfo.InvariantCulture) : "@unknown"); }
        }
        internal bool HasTurnRecord { get; set; }
        internal bool IsSubagent
        {
            get { return String.Equals(Source, "subagent", StringComparison.OrdinalIgnoreCase)
                || !String.IsNullOrEmpty(ParentThreadId); }
        }
        internal bool IsActive
        {
            get { return !IsSubagent && !TaskLogParser.IsTerminal(State) &&
                (State == TaskActivityState.Running || State == TaskActivityState.WaitingForInput || !String.IsNullOrEmpty(AttentionKind)); }
        }
        internal bool TokenHistoryIncomplete { get; set; }
        internal bool AccountingReset { get; set; }
        internal Dictionary<DateTime, long> DailyTokens { get; set; }

        public TaskActivity()
        {
            Id = TurnId = Title = ProjectName = ProjectKey = WorkingDirectory = Model = Source = AgentRole = ParentThreadId = "";
            AttentionKind = AttentionDetail = "";
            Plan = new List<TaskPlanStep>();
            DailyTokens = new Dictionary<DateTime, long>();
        }

        public TaskActivity Clone()
        {
            var copy = (TaskActivity)MemberwiseClone();
            copy.Tokens = Tokens == null ? null : Tokens.Clone();
            copy.LastTokens = LastTokens == null ? null : LastTokens.Clone();
            copy.TurnTokens = TurnTokens == null ? null : TurnTokens.Clone();
            copy.Plan = Plan.Select(p => p.Clone()).ToList();
            copy.DailyTokens = new Dictionary<DateTime, long>(DailyTokens);
            return copy;
        }
    }

    internal static class TaskProjectIdentity
    {
        // Normalize recorded paths without resolving them or merging equal basenames.
        internal static string FromDirectory(string value)
        {
            if (String.IsNullOrWhiteSpace(value)) return "";
            string directory = value.Trim().Replace('\\', '/');
            if (directory.StartsWith("//?/UNC/", StringComparison.OrdinalIgnoreCase))
                directory = "//" + directory.Substring(8);
            else if (directory.StartsWith("//?/", StringComparison.Ordinal) && directory.Length > 5 && directory[5] == ':')
                directory = directory.Substring(4);
            bool drive = directory.Length >= 2 && Char.IsLetter(directory[0]) && directory[1] == ':';
            bool unc = directory.StartsWith("//", StringComparison.Ordinal);
            bool rooted = unc || directory.StartsWith("/", StringComparison.Ordinal) ||
                (drive && directory.Length > 2 && directory[2] == '/');
            int offset = drive ? 2 : unc ? 2 : rooted ? 1 : 0;
            string prefix = drive ? directory.Substring(0, 2) + (rooted ? "/" : "") : unc ? "//" : rooted ? "/" : "";
            var segments = new List<string>();
            int protectedSegments = unc ? 2 : 0;
            foreach (string segment in directory.Substring(offset).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries))
            {
                if (segment == ".") continue;
                if (segment == "..")
                {
                    if (segments.Count > protectedSegments && segments[segments.Count - 1] != "..")
                        segments.RemoveAt(segments.Count - 1);
                    else if (!rooted) segments.Add(segment);
                }
                else segments.Add(segment);
            }
            string normalized = prefix + String.Join("/", segments.ToArray());
            return drive || unc ? "windows:" + normalized.ToUpperInvariant() : "directory:" + normalized;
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
        public TaskActivity Current { get; set; }
        public List<TaskActivity> Recent { get; set; }
        public long? WeekTokens { get; set; }
        public long? MonthTokens { get; set; }
        public long? MaxTaskTokens { get; set; }
        // Null means no known maximum turn; an empty title is a real unnamed turn.
        public string MaxTaskTitle { get; set; }
        public DateTime WeekStartLocal { get; set; }
        public DateTime MonthStartLocal { get; set; }
        public bool StatisticsPartial { get; set; }
        public bool StatisticsLoading { get; set; }
        public bool LiveStatusConnected { get; set; }
        public bool LiveStatusIncomplete { get; set; }
        public DateTimeOffset ScannedAtUtc { get; set; }
        public string SourceDirectory { get; set; }
        public bool IsAvailable { get; set; }
        public bool IsInitialScan { get; set; }
        public string StatusCode { get; set; }
        public List<TaskActivityChange> Changes { get; set; }

        public TaskActivitySnapshot()
        {
            Tasks = new List<TaskActivity>(); Recent = new List<TaskActivity>(); Changes = new List<TaskActivityChange>();
            SourceDirectory = ""; StatusCode = "missing"; StatisticsPartial = true;
        }

        public TaskActivitySnapshot Clone()
        {
            var copy = (TaskActivitySnapshot)MemberwiseClone();
            copy.Tasks = Tasks.Select(t => t.Clone()).ToList();
            copy.Current = Current == null ? null : Current.Clone();
            copy.Recent = Recent.Select(t => t.Clone()).ToList();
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
        private const int MaximumPendingAttention = 16;
        private const int MaximumResolvedAttention = 64;
        // Allocate request tracking only while a turn actually needs it. The
        // history index may hold thousands of otherwise idle parser cursors.
        private Dictionary<string, PendingAttentionRequest> pendingAttention;
        private HashSet<string> resolvedAttention;
        private Queue<KeyValuePair<string, DateTimeOffset>> resolvedAttentionOrder;
        private DateTimeOffset retiredAttentionBefore;
        private bool attentionOverflow;
        private string collaborationMode = "";

        private sealed class PendingAttentionRequest
        {
            public string Key, CallId, Kind, Detail;
            public bool? Blocking;
            public bool HasExplicitBlocking;
            public DateTimeOffset At;
        }
        private string pendingTitle = "";
        private bool hasTurnTitle;
        private string publishedTurnKey;
        private readonly TimeZoneInfo localZone;
        private readonly bool keepRecentTurns;
        private readonly List<TaskActivity> previousTurns = new List<TaskActivity>();
        public event Action<TaskActivity, string> TurnUpdated;
        public event Action<TaskActivity, TaskActivityState> Transition;
        public bool HasUnattributedUsage { get; private set; }
        public bool HasSessionIdentity { get; private set; }
        public TaskActivity Activity { get; private set; }
        public int InvalidRecords { get; private set; }

        public TaskLogParser(string fallbackId, bool fromBeginning) : this(fallbackId, fromBeginning, TimeZoneInfo.Local) { }
        internal TaskLogParser(string fallbackId, bool fromBeginning, TimeZoneInfo zone)
            : this(fallbackId, fromBeginning, zone, true) { }
        internal TaskLogParser(string fallbackId, bool fromBeginning, TimeZoneInfo zone, bool keepRecent)
        {
            Activity = new TaskActivity { Id = fallbackId, HasLimitedHistory = !fromBeginning };
            completeHistory = fromBeginning; localZone = zone; keepRecentTurns = keepRecent;
        }

        public IEnumerable<TaskActivity> GetTurns()
        { return ReadTurns().Select(t => t.Clone()); }

        // References stay inside the single monitor worker. Only the selected
        // display rows are copied into the publicly readable snapshot.
        internal IEnumerable<TaskActivity> ReadTurns()
        {
            foreach (TaskActivity turn in previousTurns) yield return turn;
            if (Activity.HasTurnRecord) yield return Activity;
        }

        private void PublishTurn()
        {
            if (!Activity.HasTurnRecord) return;
            string previousKey = publishedTurnKey;
            publishedTurnKey = Activity.Key;
            if (TurnUpdated != null)
                TurnUpdated(Activity.Clone(), previousKey != publishedTurnKey ? previousKey : null);
        }

        private void BeginTurn(string turnId, DateTimeOffset at)
        {
            TaskActivity old = Activity;
            ResetAttention();
            if (old.HasTurnRecord)
            {
                if (!IsTerminal(old.State)) old.State = TaskActivityState.Stale;
                PublishTurn();
                if (keepRecentTurns)
                {
                    previousTurns.RemoveAll(t => t.Key == old.Key);
                    previousTurns.Add(old.Clone());
                    if (previousTurns.Count > 5) previousTurns.RemoveAt(0);
                }
            }
            turnBaseline = old.Tokens == null ? (completeHistory ? TaskTokenUsage.Zero() : null) : old.Tokens.Clone();
            Activity = new TaskActivity { Id = old.Id, TurnId = Clean(turnId, 160), Title = pendingTitle,
                ProjectName = old.ProjectName, ProjectKey = old.ProjectKey,
                WorkingDirectory = old.WorkingDirectory, Model = old.Model,
                Source = old.Source, AgentRole = old.AgentRole, ParentThreadId = old.ParentThreadId,
                Tokens = old.Tokens == null ? null : old.Tokens.Clone(), HasTurnRecord = true,
                HasLimitedHistory = old.HasLimitedHistory, TokenHistoryIncomplete = turnBaseline == null || !recordTimestampKnown,
                StartedAtUtc = recordTimestampKnown ? (DateTimeOffset?)at : null };
            pendingTitle = ""; hasTurnTitle = Activity.Title.Length > 0; publishedTurnKey = null;
        }

        public void MarkHistoryGap()
        {
            completeHistory = false; turnBaseline = null;
            Activity.TurnTokens = null; Activity.HasLimitedHistory = true;
            Activity.State = TaskActivityState.Unknown;
            Activity.StartedAtUtc = Activity.FinishedAtUtc = Activity.TokenUpdatedAtUtc = null;
            Activity.StateObservedAtUtc = default(DateTimeOffset);
            Activity.TurnId = ""; Activity.Tokens = Activity.LastTokens = null;
            Activity.Plan.Clear(); Activity.DailyTokens.Clear(); Activity.Title = "";
            pendingTitle = ""; hasTurnTitle = false; publishedTurnKey = null;
            Activity.HasTurnRecord = false; Activity.TokenHistoryIncomplete = true;
            HasUnattributedUsage = true; previousTurns.Clear(); ResetAttention(); collaborationMode = "";
        }

        public void ConsumeLine(string line, DateTimeOffset observedAtUtc)
        {
            if (String.IsNullOrWhiteSpace(line)) return;
            if (line.Length > MaximumLineBytes) { InvalidRecords++; return; }
            try
            {
                var record = json.DeserializeObject(line) as Dictionary<string, object>;
                if (record == null) return;
                TaskActivityState beforeState = Activity.State;
                string beforeKey = Activity.Key;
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
                PublishTurn();
                if (Activity.HasTurnRecord && Transition != null &&
                    (beforeState != Activity.State || beforeKey != Activity.Key))
                    Transition(Activity.Clone(), beforeState);
            }
            catch (ArgumentException) { InvalidRecords++; }
            catch (InvalidOperationException) { InvalidRecords++; }
            catch (FormatException) { InvalidRecords++; }
            catch (OverflowException) { InvalidRecords++; }
        }

        private void ReadMetadata(Dictionary<string, object> payload, DateTimeOffset at)
        {
            string id = Text(payload, "id");
            if (id.Length > 0) { Activity.Id = Clean(id, 160); HasSessionIdentity = true; }
            ReadContext(payload);
            Activity.Source = Clean(Text(payload, "originator"), 80);
            string source = Text(payload, "source");
            if (source.Length > 0) Activity.Source = Clean(source, 80);
            else if (Object(payload, "source") != null && Object(payload, "source").ContainsKey("subagent"))
                Activity.Source = "subagent";
            Activity.AgentRole = Clean(Text(payload, "agent_role"), 80);
            if (Activity.AgentRole.Length == 0) Activity.AgentRole = Clean(Text(payload, "agent_type"), 80);
            Activity.ParentThreadId = Clean(Text(payload, "parent_thread_id"), 160);
            var sourceInfo = Object(payload, "source");
            var subagent = sourceInfo == null ? null : Object(sourceInfo, "subagent");
            var spawn = subagent == null ? null : Object(subagent, "thread_spawn");
            if (Activity.ParentThreadId.Length == 0 && spawn != null)
                Activity.ParentThreadId = Clean(Text(spawn, "parent_thread_id"), 160);
            string title = Text(payload, "title");
            if (title.Length > 0 && !Activity.HasTurnRecord) Activity.Title = Clean(title, 120);
            if (Activity.LastActivityUtc == default(DateTimeOffset)) Activity.LastActivityUtc = at;
        }

        private void ReadContext(Dictionary<string, object> payload)
        {
            string cwd = Text(payload, "cwd");
            if (cwd.Length > 0 && !String.Equals(Activity.WorkingDirectory, Clean(cwd, 2048), StringComparison.Ordinal))
            {
                Activity.WorkingDirectory = Clean(cwd, 2048);
                Activity.ProjectKey = TaskProjectIdentity.FromDirectory(Activity.WorkingDirectory);
                string normalized = cwd.TrimEnd('/', '\\').Replace('\\', '/');
                int split = normalized.LastIndexOf('/');
                Activity.ProjectName = Clean(split >= 0 ? normalized.Substring(split + 1) : normalized, 100);
            }
            string model = Text(payload, "model");
            if (model.Length > 0) Activity.Model = Clean(model, 100);
            var collaboration = Object(payload, "collaboration_mode");
            if (collaboration != null)
            {
                string mode = Text(collaboration, "mode");
                collaborationMode = mode == "plan" || mode == "default" ? mode : "";
            }
        }

        private void ReadEvent(Dictionary<string, object> payload, DateTimeOffset at)
        {
            string type = Text(payload, "type");
            if (type == "task_started" || type == "turn_started")
            {
                string turnId = Text(payload, "turn_id");
                // Only the same recorded start proves a newly supplied ID belongs
                // to this turn, rather than to a normal subsequent turn.
                if (Activity.HasTurnRecord && Activity.TurnId.Length == 0 && turnId.Length > 0
                    && recordTimestampKnown && Activity.StartedAtUtc == at)
                { Activity.TurnId = Clean(turnId, 160); return; }
                // Replayed starts must not move an accounting baseline or reopen a completed turn.
                if (Activity.HasTurnRecord && ((turnId.Length > 0 && turnId == Activity.TurnId)
                    || (turnId.Length == 0 && recordTimestampKnown && Activity.StartedAtUtc == at))) return;
                BeginTurn(turnId, at);
                SetState(TaskActivityState.Running, at);
            }
            else if (type == "task_complete" || type == "turn_complete" || type == "turn_completed")
            {
                if (!MatchesTurn(payload)) return;
                string status = Text(payload, "status");
                TaskActivityState next = Object(payload, "error") != null || status == "failed" ? TaskActivityState.Failed
                    : status == "interrupted" || status == "cancelled" ? TaskActivityState.Interrupted : TaskActivityState.Completed;
                if (Activity.State == next) return;
                ResetAttention(); SetState(next, at);
                Activity.FinishedAtUtc = recordTimestampKnown ? (DateTimeOffset?)at : null;
            }
            else if (type == "turn_aborted")
            {
                if (!MatchesTurn(payload)) return;
                TaskActivityState next = Object(payload, "error") != null ? TaskActivityState.Failed : TaskActivityState.Interrupted;
                if (Activity.State == next) return;
                ResetAttention(); SetState(next, at);
                Activity.FinishedAtUtc = recordTimestampKnown ? (DateTimeOffset?)at : null;
            }
            else if (type == "token_count")
            {
                var info = Object(payload, "info");
                if (info == null) return; // A rate-limit-only update does not erase known counts.
                var total = ReadTokens(Object(info, "total_token_usage"));
                var last = ReadTokens(Object(info, "last_token_usage"));
                if (total != null)
                {
                    TaskTokenUsage prior = Activity.Tokens ?? turnBaseline;
                    TaskTokenUsage delta = TaskTokenUsage.Difference(total, prior);
                    if (!Activity.HasTurnRecord) HasUnattributedUsage = true;
                    else if (!recordTimestampKnown || delta == null || !delta.TotalTokens.HasValue)
                        Activity.TokenHistoryIncomplete = true;
                    else
                        AddDailyTokens(TimeZoneInfo.ConvertTime(at, localZone).Date, delta.TotalTokens.Value);
                    if (Activity.Tokens != null && TaskTokenUsage.Difference(total, Activity.Tokens) == null)
                    {
                        turnBaseline = null; Activity.AccountingReset = true; Activity.TokenHistoryIncomplete = true;
                    }
                    Activity.Tokens = total; // This is a snapshot, NEVER an increment.
                    Activity.TurnTokens = TaskTokenUsage.Difference(total, turnBaseline);
                    if (Activity.HasTurnRecord && Activity.TurnTokens == null) Activity.TokenHistoryIncomplete = true;
                }
                if (last != null) Activity.LastTokens = last;
                if (total != null || last != null)
                { Activity.TokenUpdatedAtUtc = recordTimestampKnown ? (DateTimeOffset?)at : null; Touch(at); }
            }
            else if (type == "plan_update") { ReadPlan(payload); Touch(at); }
            else if (type == "user_message")
            {
                ReadTitle(Text(payload, "message")); Touch(at);
                // Ordinary user text is not an approval or an answer to a
                // particular pending tool call. Only matched responses clear it.
            }
            else if (type == "agent_message" || type == "agent_reasoning") Touch(at);
            else if (type == "request_user_input" || type == "exec_approval_request" || type == "apply_patch_approval_request"
                || type == "request_permissions" || type == "elicitation_request")
            {
                string kind = type == "request_user_input" ? "input" : type == "exec_approval_request" ? "command-approval"
                    : type == "apply_patch_approval_request" ? "file-approval" : type == "request_permissions" ? "permissions" : "external";
                bool? blocking = type == "request_user_input" ? ReadBlocking(payload) ?? true : (bool?)true;
                AddAttention(payload, payload, kind, blocking, at, true);
            }
            else if (type == "exec_command_begin" || type == "patch_apply_begin")
            {
                if (MatchesTurn(payload)) ResolveAttention(Text(payload, "call_id"), at);
            }
            else if (type == "elicitation_abandoned")
            {
                if (MatchesTurn(payload)) ResolveAttention(ElicitationCallId(payload), at);
            }
            else if (type == "item_completed")
            {
                var item = Object(payload, "item");
                if (item == null) return;
                string itemType = Text(item, "type");
                if (itemType == "user_message" || itemType == "userMessage" || itemType == "UserMessage") ReadUserContent(item);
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
                else if (name == "request_user_input" || name == "request_permissions")
                {
                    string arguments = Text(payload, "arguments");
                    var details = arguments.Length > 0 && arguments.Length <= 65536
                        ? json.DeserializeObject(arguments) as Dictionary<string, object> : null;
                    // Current Codex's input handler blocks in Plan mode and
                    // leaves Default mode running. Older/missing context is
                    // unknown; do not infer a blocked process from inactivity.
                    bool? blocking = name == "request_permissions" ? (bool?)null
                        : collaborationMode == "plan" ? true : collaborationMode == "default" ? false : (bool?)null;
                    AddAttention(payload, details, name == "request_user_input" ? "input" : "permissions", blocking, at, false);
                }
                Touch(at);
            }
            else if (type == "function_call_output")
            {
                ResolveAttention(Text(payload, "call_id"), at); Touch(at);
            }
            else if (type == "custom_tool_call_output")
            { ResolveAttention(Text(payload, "call_id"), at); Touch(at); }
            else if (type == "custom_tool_call" || type == "local_shell_call" || type == "web_search_call") Touch(at);
        }

        private static bool? ReadBlocking(Dictionary<string, object> payload)
        {
            if (payload == null) return null;
            object value;
            if (!payload.TryGetValue("isBlocking", out value)) payload.TryGetValue("is_blocking", out value);
            return value is bool ? (bool?)value : null;
        }

        private static string AttentionId(string value)
        {
            if (String.IsNullOrEmpty(value) || value.Length > 160) return "";
            foreach (char character in value) if (Char.IsControl(character)) return "";
            return value; // Correlate exact opaque IDs; never truncate into a different request.
        }

        private static string ElicitationCallId(Dictionary<string, object> payload)
        {
            object id;
            if (!payload.TryGetValue("id", out id) || (!(id is string) && !(id is int) && !(id is long))) return "";
            string identifier = AttentionId(Convert.ToString(id, CultureInfo.InvariantCulture));
            string server = Text(payload, "server_name");
            if (identifier.Length == 0 || server.Length > 80 || server.Any(Char.IsControl)) return "";
            return "elicitation:" + server.Length.ToString(CultureInfo.InvariantCulture) + ":" + server +
                (id is string ? ":s:" : ":n:") + identifier;
        }

        private void AddAttention(Dictionary<string, object> payload, Dictionary<string, object> details,
            string kind, bool? blocking, DateTimeOffset at, bool explicitBlocking)
        {
            if (!Activity.HasTurnRecord || IsTerminal(Activity.State) || !MatchesTurn(payload)) return;
            string callId = AttentionId(Text(payload, "call_id"));
            if (callId.Length == 0 && kind == "external") callId = ElicitationCallId(payload);
            if (callId.Length == 0) return;
            string rawApprovalId = Text(payload, "approval_id");
            string approvalId = AttentionId(rawApprovalId);
            if (rawApprovalId.Length > 0 && approvalId.Length == 0) return;
            string key = kind + "\n" + (approvalId.Length > 0 ? approvalId : callId);
            if ((resolvedAttention != null && resolvedAttention.Contains(key)) || (recordTimestampKnown && retiredAttentionBefore != default(DateTimeOffset)
                && at <= retiredAttentionBefore)) return;
            if (pendingAttention == null) pendingAttention = new Dictionary<string, PendingAttentionRequest>(StringComparer.Ordinal);
            PendingAttentionRequest request;
            if (!pendingAttention.TryGetValue(key, out request))
            {
                if (pendingAttention.Count == MaximumPendingAttention)
                {
                    attentionOverflow = true;
                    ApplyAttentionState(at);
                    return;
                }
                request = new PendingAttentionRequest { Key = key, CallId = callId, Kind = kind, At = at };
                pendingAttention.Add(key, request);
            }
            else if (at < request.At) return;
            request.At = at;
            if (explicitBlocking || !request.HasExplicitBlocking)
            {
                if (explicitBlocking || blocking.HasValue || !request.Blocking.HasValue) request.Blocking = blocking;
                request.HasExplicitBlocking = explicitBlocking;
            }
            string detail = "";
            if (details != null)
            {
                if (kind == "input")
                {
                    object raw; details.TryGetValue("questions", out raw);
                    var questions = raw as object[];
                    if (questions != null && questions.Length > 0)
                    {
                        var question = questions[0] as Dictionary<string, object>;
                        if (question != null) detail = Text(question, "question");
                        if (question != null && detail.Length == 0) detail = Text(question, "header");
                    }
                }
                else detail = Text(details, "reason");
            }
            detail = Clean(detail, 160);
            if (detail.Length > 0 || request.Detail == null) request.Detail = detail;
            ApplyAttentionState(at);
        }

        private void ResolveAttention(string callId, DateTimeOffset at)
        {
            if (String.IsNullOrEmpty(callId) || pendingAttention == null || pendingAttention.Count == 0) return;
            var keys = pendingAttention.Where(pair => pair.Value.CallId == callId).Select(pair => pair.Key).ToArray();
            foreach (string key in keys)
            {
                PendingAttentionRequest request = pendingAttention[key];
                pendingAttention.Remove(key);
                if (resolvedAttention == null)
                {
                    resolvedAttention = new HashSet<string>(StringComparer.Ordinal);
                    resolvedAttentionOrder = new Queue<KeyValuePair<string, DateTimeOffset>>();
                }
                if (resolvedAttention.Add(key))
                {
                    resolvedAttentionOrder.Enqueue(new KeyValuePair<string, DateTimeOffset>(key, request.At));
                    if (resolvedAttentionOrder.Count > MaximumResolvedAttention)
                    {
                        var retired = resolvedAttentionOrder.Dequeue(); resolvedAttention.Remove(retired.Key);
                        if (retired.Value > retiredAttentionBefore) retiredAttentionBefore = retired.Value;
                    }
                }
            }
            if (keys.Length > 0) ApplyAttentionState(at);
        }

        private void ApplyAttentionState(DateTimeOffset at)
        {
            PendingAttentionRequest display = null;
            bool anyBlocking = false, anyUnknown = false;
            if (pendingAttention != null)
            foreach (PendingAttentionRequest request in pendingAttention.Values)
            {
                anyBlocking |= request.Blocking == true; anyUnknown |= !request.Blocking.HasValue;
                if (display == null || request.At > display.At || (request.At == display.At &&
                    String.CompareOrdinal(request.Key, display.Key) < 0)) display = request;
            }
            if (display != null)
            {
                Activity.AttentionKind = display.Kind; Activity.AttentionDetail = display.Detail ?? "";
                Activity.AttentionBlocking = anyBlocking ? true : anyUnknown ? (bool?)null : false;
                SetState(Activity.AttentionBlocking == false ? TaskActivityState.Running : TaskActivityState.WaitingForInput, at);
            }
            else
            {
                // Beyond the bounded request cache, preserve uncertainty without
                // inventing a definite pending approval or a stopped process.
                Activity.AttentionKind = attentionOverflow ? "unknown" : "";
                Activity.AttentionDetail = ""; Activity.AttentionBlocking = attentionOverflow ? (bool?)false : null;
                if (Activity.State == TaskActivityState.WaitingForInput) SetState(TaskActivityState.Running, at);
            }
        }

        private void ResetAttention()
        {
            pendingAttention = null; resolvedAttention = null; resolvedAttentionOrder = null;
            retiredAttentionBefore = default(DateTimeOffset); attentionOverflow = false;
            Activity.AttentionKind = Activity.AttentionDetail = ""; Activity.AttentionBlocking = null;
        }

        private void AddDailyTokens(DateTime date, long value)
        {
            long current; Activity.DailyTokens.TryGetValue(date, out current);
            if (value > Int64.MaxValue - current) { Activity.TokenHistoryIncomplete = true; return; }
            Activity.DailyTokens[date] = current + value;
            // Only this week/month are exposed. Sixty-four local dates also cover
            // month boundaries without retaining an unbounded daily ledger.
            if (Activity.DailyTokens.Count > 64) Activity.DailyTokens.Remove(Activity.DailyTokens.Keys.Min());
        }

        private bool MatchesTurn(Dictionary<string, object> payload)
        {
            string turnId = Text(payload, "turn_id");
            if (turnId.Length > 0 && Activity.TurnId.Length > 0 && turnId != Activity.TurnId) return false;
            if (turnId.Length > 0) Activity.TurnId = Clean(turnId, 160);
            if (!Activity.HasTurnRecord) { Activity.HasTurnRecord = true; Activity.TokenHistoryIncomplete = true; }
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
            string title = UserTitle(text);
            if (title.Length == 0) return false;
            // A submitted message can precede its task_started record. Keep it
            // for the next turn instead of relabeling the completed task.
            if (!Activity.HasTurnRecord || IsTerminal(Activity.State)) pendingTitle = title;
            else if (!hasTurnTitle) { Activity.Title = title; hasTurnTitle = true; }
            return true;
        }

        private static string UserTitle(string text)
        {
            string content = text.Trim();
            // The extension may combine IDE context and the submitted prompt.
            // Extract only explicit request headings, never context/file lists.
            bool ideContext = content.StartsWith("# Files mentioned by", StringComparison.OrdinalIgnoreCase)
                || content.StartsWith("# Context from my IDE", StringComparison.OrdinalIgnoreCase);
            int request = RequestHeadingEnd(content);
            if (request >= 0 && (ideContext || request == HeadingLength(content)))
                content = content.Substring(request).Trim();
            else if (ideContext) return "";
            for (int wrappers = 0; wrappers < 16 && content.StartsWith("<", StringComparison.Ordinal); wrappers++)
            {
                string requestTag = content.StartsWith("<user_request>", StringComparison.Ordinal) ? "user_request"
                    : content.StartsWith("<user_query>", StringComparison.Ordinal) ? "user_query" : null;
                if (requestTag != null)
                {
                    int start = requestTag.Length + 2;
                    int end = content.IndexOf("</" + requestTag + ">", start, StringComparison.Ordinal);
                    if (end < 0) return "";
                    content = content.Substring(start, end - start).Trim();
                    break;
                }
                string contextTag = content.StartsWith("<environment_context>", StringComparison.Ordinal) ? "environment_context"
                    : content.StartsWith("<user_instructions>", StringComparison.Ordinal) ? "user_instructions"
                    : content.StartsWith("<permissions instructions>", StringComparison.Ordinal) ? "permissions instructions"
                    : content.StartsWith("<skills_instructions>", StringComparison.Ordinal) ? "skills_instructions" : null;
                if (contextTag == null) return "";
                string close = "</" + contextTag + ">";
                int endContext = content.IndexOf(close, StringComparison.Ordinal);
                if (endContext < 0) return "";
                content = content.Substring(endContext + close.Length).Trim();
            }
            if (content.StartsWith("<", StringComparison.Ordinal) || content.StartsWith("# AGENTS.md", StringComparison.Ordinal)
                || content.StartsWith("## Annotations", StringComparison.Ordinal)) return "";
            return Clean(content, 120);
        }

        private static int HeadingLength(string content)
        { int end = content.IndexOf('\n'); return end < 0 ? content.Length : end + 1; }

        private static int RequestHeadingEnd(string content)
        {
            int start = 0;
            while (start < content.Length)
            {
                int end = content.IndexOf('\n', start);
                if (end < 0) end = content.Length;
                int word = start;
                while (word < end && (content[word] == '#' || content[word] == ' ' || content[word] == '\t')) word++;
                foreach (string heading in new[] { "My request for Codex:", "My request:" })
                {
                    int after = word + heading.Length;
                    if (after <= end && String.Compare(content, word, heading, 0, heading.Length, StringComparison.OrdinalIgnoreCase) == 0)
                    {
                        while (after < end && Char.IsWhiteSpace(content[after])) after++;
                        if (after == end) return end < content.Length ? end + 1 : end;
                    }
                }
                start = end + 1;
            }
            return -1;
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

    // A bounded, read-only tailer. No authentication files, process control,
    // network requests, or task-control operations are involved.
    internal sealed class TaskActivityMonitor : IDisposable
    {
        private const int MaximumFiles = 48;
        private const int MaximumDirectories = 1024;
        private const int MaximumDiscoveredFiles = 4096;
        private const int MaximumIndexedTurns = 20000;
        private const int MaximumHistoryReadPerScan = 4 * 1024 * 1024;
        private const int MaximumReadPerFile = 1024 * 1024;
        private const int MaximumReadPerScan = 8 * 1024 * 1024;
        private const int MaximumSessionIndexBytes = 4 * 1024 * 1024;
        private readonly object snapshotLock = new object();
        private readonly object changedLock = new object();
        private readonly object watcherLock = new object();
        private readonly Dictionary<string, FileCursor> files = new Dictionary<string, FileCursor>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> changedPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly string sessionsDirectory;
        private readonly string sessionIndexPath;
        private readonly Dictionary<string, string> sessionTitles = new Dictionary<string, string>(StringComparer.Ordinal);
        private long sessionIndexLength = -1;
        private DateTime sessionIndexWriteUtc;
        private readonly DateTimeOffset startedAtUtc;
        private readonly TimeZoneInfo localZone;
        private readonly TaskLiveStatusReader liveStatusReader;
        private readonly Dictionary<string, FileCursor> historyFiles = new Dictionary<string, FileCursor>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, TaskActivity> indexedTurns = new Dictionary<string, TaskActivity>(StringComparer.Ordinal);
        private readonly Queue<string> historyQueue = new Queue<string>();
        private readonly HashSet<string> historyQueued = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> notifiedTransitions = new HashSet<string>(StringComparer.Ordinal);
        private readonly Queue<string> notificationOrder = new Queue<string>();
        private bool discoveryLimited, historyLimited, historyIssue;
        private TaskActivitySnapshot snapshot;
        private Timer timer;
        private FileSystemWatcher watcher;
        private int scanning;
        private int disposed;
        private int forceDiscovery;
        private bool hasScanned;
        private DateTimeOffset nextDiscoveryUtc;
        public event Action<TaskActivitySnapshot> Updated;

        public TaskActivityMonitor() : this(DefaultCodexHome(), DateTimeOffset.UtcNow, TimeZoneInfo.Local, new TaskLiveStatusReader()) { }
        public TaskActivityMonitor(string codexHome) : this(codexHome, DateTimeOffset.UtcNow, TimeZoneInfo.Local, new TaskLiveStatusReader()) { }
        internal TaskActivityMonitor(string codexHome, DateTimeOffset startedUtc)
            : this(codexHome, startedUtc, TimeZoneInfo.Local) { }
        internal TaskActivityMonitor(string codexHome, DateTimeOffset startedUtc, TimeZoneInfo zone)
            : this(codexHome, startedUtc, zone, null) { }
        internal TaskActivityMonitor(string codexHome, DateTimeOffset startedUtc, TimeZoneInfo zone, TaskLiveStatusReader liveReader)
        {
            liveStatusReader = liveReader;
            sessionsDirectory = Path.Combine(Path.GetFullPath(codexHome), "sessions");
            sessionIndexPath = Path.Combine(Path.GetFullPath(codexHome), "session_index.jsonl");
            startedAtUtc = startedUtc; localZone = zone;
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
            failed.StatusCode = "error"; failed.StatisticsPartial = true;
            failed.Changes.Clear(); failed.ScannedAtUtc = DateTimeOffset.UtcNow;
            lock (snapshotLock) snapshot = failed;
            Action<TaskActivitySnapshot> handler = Updated;
            if (handler != null) { try { handler(failed.Clone()); } catch (InvalidOperationException) { } }
        }

        internal TaskActivitySnapshot ScanNow(DateTimeOffset now)
        {
            var next = new TaskActivitySnapshot { ScannedAtUtc = now, SourceDirectory = sessionsDirectory,
                IsInitialScan = !hasScanned, IsAvailable = Directory.Exists(sessionsDirectory) };
            DateTime today = TimeZoneInfo.ConvertTime(now, localZone).Date;
            next.WeekStartLocal = today.AddDays(-(((int)today.DayOfWeek + 6) % 7));
            next.MonthStartLocal = new DateTime(today.Year, today.Month, 1);
            hasScanned = true;
            if (!next.IsAvailable)
            {
                if (liveStatusReader != null) liveStatusReader.Apply(next, now);
                Store(next); return next;
            }
            EnsureWatcher();
            bool partial = false;
            var candidates = new HashSet<string>(files.Keys, StringComparer.OrdinalIgnoreCase);
            lock (changedLock) { candidates.UnionWith(changedPaths); changedPaths.Clear(); }
            if (now >= nextDiscoveryUtc || Interlocked.Exchange(ref forceDiscovery, 0) != 0)
            {
                Discover(candidates, ref partial);
                discoveryLimited = partial;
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
                    else
                    {
                        files.Remove(path);
                        if (historyFiles.ContainsKey(path)) historyIssue = true;
                    }
                }
                catch (IOException) { partial = true; }
                catch (UnauthorizedAccessException) { partial = true; }
            }
            infos = infos.OrderByDescending(i => i.LastWriteTimeUtc).ToList();
            // All discovered files enter the incremental index. The 48-file limit
            // below is only the low-latency live tail, never the statistics scope.
            foreach (FileInfo info in infos) RegisterHistory(info);
            infos = infos.Take(MaximumFiles).ToList();
            var selected = new HashSet<string>(infos.Select(i => i.FullName), StringComparer.OrdinalIgnoreCase);
            foreach (string old in files.Keys.Where(k => !selected.Contains(k)).ToArray()) files.Remove(old);
            int remaining = MaximumReadPerScan;
            var suppress = new HashSet<string>(StringComparer.Ordinal);
            var transitions = new List<TaskActivityChange>();
            foreach (FileInfo info in infos)
            {
                if (Volatile.Read(ref disposed) != 0) break;
                FileCursor cursor;
                if (!files.TryGetValue(info.FullName, out cursor))
                {
                    cursor = new FileCursor(info.FullName, true, localZone, null);
                    files.Add(info.FullName, cursor);
                }
                try
                {
                    bool reset;
                    int used = cursor.Read(info, now, Math.Min(MaximumReadPerFile, remaining), out reset);
                    remaining -= used;
                    if (reset) suppress.Add(cursor.Parser.Activity.Id);
                    transitions.AddRange(cursor.DrainTransitions());
                    if (cursor.Position < info.Length || cursor.Parser.InvalidRecords > 0) partial = true;
                }
                catch (IOException) { partial = true; }
                catch (UnauthorizedAccessException) { partial = true; }
                if (remaining <= 0) { partial = true; break; }
            }
            AddLiveChanges(next, transitions, suppress);
            AdvanceHistory(now);
            PopulateDrawer(next, now, today);
            if (liveStatusReader != null) liveStatusReader.Apply(next, now);
            next.StatusCode = partial || next.StatisticsPartial ? "partial" : "ok";
            Store(next); return next;
        }

        private static TaskActivity Prepare(TaskActivity source, DateTimeOffset now)
        {
            TaskActivity task = source.Clone();
            if (task.State == TaskActivityState.Running && String.IsNullOrEmpty(task.AttentionKind)
                && now - task.LastActivityUtc > TimeSpan.FromMinutes(5))
                task.State = TaskActivityState.Stale;
            return task;
        }

        private void AddLiveChanges(TaskActivitySnapshot next,
            List<TaskActivityChange> transitions, HashSet<string> suppress)
        {
            foreach (TaskActivityChange change in transitions)
            {
                TaskActivity task = change.Task;
                if (task.IsSubagent) continue;
                bool attention = task.State == TaskActivityState.WaitingForInput;
                if (!TaskLogParser.IsTerminal(task.State) && !attention) continue;
                // Record timestamps, rather than the last scan clock, decide
                // whether this is live. A JSON line may be completed much later
                // after buffering, a locked file or a bounded read backlog.
                if (task.StateObservedAtUtc < startedAtUtc) continue;
                if (task.TurnId.Length == 0 && !task.StartedAtUtc.HasValue) continue;
                string key = task.Key + "\n" + task.State;
                if (!notifiedTransitions.Add(key)) continue;
                notificationOrder.Enqueue(key);
                if (notificationOrder.Count > 2048) notifiedTransitions.Remove(notificationOrder.Dequeue());
                // Seed the same dedupe set during suppressed initial/replacement
                // reads so later live-cache churn cannot replay those events.
                if (next.IsInitialScan || suppress.Contains(task.Id)) continue;
                change.Task = Prepare(task, next.ScannedAtUtc);
                change.Kind = attention ? "attention" : task.State.ToString().ToLowerInvariant();
                next.Changes.Add(change);
            }
        }

        private void RegisterHistory(FileInfo info)
        {
            FileCursor cursor;
            if (!historyFiles.TryGetValue(info.FullName, out cursor))
            {
                if (historyFiles.Count >= MaximumDiscoveredFiles) { historyLimited = true; return; }
                cursor = new FileCursor(info.FullName, false, localZone, IndexTurn);
                historyFiles.Add(info.FullName, cursor);
            }
            if (!cursor.IsCurrent(info)) QueueHistory(info.FullName);
        }

        private void QueueHistory(string path)
        { if (historyQueued.Add(path)) historyQueue.Enqueue(path); }

        private void IndexTurn(TaskActivity activity, string previousKey)
        {
            // A previous key is supplied only for the very same parser turn.
            // BeginTurn clears it before publishing a normal subsequent turn.
            if (previousKey != null && previousKey != activity.Key) indexedTurns.Remove(previousKey);
            TaskActivity previous;
            if (!indexedTurns.TryGetValue(activity.Key, out previous))
            {
                if (indexedTurns.Count >= MaximumIndexedTurns) { historyLimited = true; return; }
            }
            else if (activity.LastActivityUtc < previous.LastActivityUtc
                || (activity.LastActivityUtc == previous.LastActivityUtc && previous.TurnTokens != null
                    && activity.TurnTokens == null && !activity.AccountingReset))
            { indexedTurns[activity.Key] = EnrichMetadata(previous, activity); return; }
            // The index keeps only a short title, metadata and accounting. Tool
            // output, full prompts and plans are not retained as history.
            TaskActivity saved = EnrichMetadata(activity, previous).Clone();
            saved.Plan.Clear(); saved.WorkingDirectory = ""; saved.Tokens = saved.LastTokens = null;
            indexedTurns[activity.Key] = saved;
        }

        private static TaskActivity EnrichMetadata(TaskActivity primary, TaskActivity other)
        {
            if (other == null) return primary;
            bool title = String.IsNullOrEmpty(primary.Title) && !String.IsNullOrEmpty(other.Title);
            bool project = String.IsNullOrEmpty(primary.ProjectKey) && !String.IsNullOrEmpty(other.ProjectKey);
            bool name = String.IsNullOrEmpty(primary.ProjectName) && !String.IsNullOrEmpty(other.ProjectName);
            if (!title && !project && !name) return primary;
            TaskActivity enriched = primary.Clone();
            if (title) enriched.Title = other.Title;
            if (project) enriched.ProjectKey = other.ProjectKey;
            if (name) enriched.ProjectName = other.ProjectName;
            return enriched;
        }

        private void AdvanceHistory(DateTimeOffset now)
        {
            int remaining = MaximumHistoryReadPerScan, visited = 0;
            // Round-robin chunks prevent one large rollout from starving the
            // other files. This method only runs on the monitor worker thread.
            while (historyQueue.Count > 0 && remaining > 0 && visited++ < 128)
            {
                if (Volatile.Read(ref disposed) != 0) return;
                string path = historyQueue.Dequeue(); historyQueued.Remove(path);
                FileCursor cursor = historyFiles[path];
                try
                {
                    var info = new FileInfo(path);
                    if (!info.Exists || (info.Attributes & FileAttributes.ReparsePoint) != 0)
                    { historyIssue = true; continue; }
                    bool reset;
                    remaining -= cursor.Read(info, now, Math.Min(MaximumReadPerFile, remaining), out reset);
                    if (reset || cursor.Parser.InvalidRecords > 0 || cursor.Parser.HasUnattributedUsage || cursor.HasSkippedLine
                        || (cursor.Parser.Activity.HasTurnRecord && !cursor.Parser.HasSessionIdentity)) historyIssue = true;
                    if (!cursor.IsCurrent(info)) QueueHistory(path);
                }
                catch (IOException) { historyIssue = true; }
                catch (UnauthorizedAccessException) { historyIssue = true; }
            }
        }

        private void RefreshSessionTitles()
        {
            try
            {
                var info = new FileInfo(sessionIndexPath);
                if (!info.Exists) { sessionTitles.Clear(); sessionIndexLength = -1; return; }
                if (info.Length == sessionIndexLength && info.LastWriteTimeUtc == sessionIndexWriteUtc) return;
                // The append-only sidecar supplies user-visible names. It does
                // not define activity order, project identity or token totals.
                byte[] bytes = new byte[(int)Math.Min(info.Length, MaximumSessionIndexBytes)];
                long offset = info.Length - bytes.Length;
                int read = 0;
                using (var stream = new FileStream(sessionIndexPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    stream.Seek(offset, SeekOrigin.Begin);
                    int count;
                    while (read < bytes.Length && (count = stream.Read(bytes, read, bytes.Length - read)) > 0) read += count;
                }
                string content = Encoding.UTF8.GetString(bytes, 0, read);
                int start = offset > 0 ? content.IndexOf('\n') + 1 : 0;
                if (offset > 0 && start == 0) return;
                var titles = new Dictionary<string, string>(StringComparer.Ordinal);
                var serializer = new JavaScriptSerializer { MaxJsonLength = TaskLogParser.MaximumLineBytes, RecursionLimit = 8 };
                foreach (string line in content.Substring(start).Split('\n'))
                {
                    if (String.IsNullOrWhiteSpace(line) || line.Length > TaskLogParser.MaximumLineBytes) continue;
                    try
                    {
                        var entry = serializer.DeserializeObject(line) as Dictionary<string, object>;
                        object id, name;
                        if (entry == null || !entry.TryGetValue("id", out id) || !(id is string)
                            || !entry.TryGetValue("thread_name", out name) || !(name is string)) continue;
                        string key = TaskLogParser.Clean((string)id, 160), title = TaskLogParser.Clean((string)name, 120);
                        if (key.Length > 0 && title.Length > 0) titles[key] = title;
                    }
                    catch (ArgumentException) { }
                    catch (InvalidOperationException) { }
                }
                sessionTitles.Clear();
                foreach (var pair in titles) sessionTitles[pair.Key] = pair.Value;
                sessionIndexLength = info.Length; sessionIndexWriteUtc = info.LastWriteTimeUtc;
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        private TaskActivity PrepareConversation(TaskActivity source, IEnumerable<TaskActivity> turns, DateTimeOffset now)
        {
            TaskActivity task = Prepare(source, now);
            string title;
            if (sessionTitles.TryGetValue(task.Id, out title)) task.Title = title;
            else if (String.IsNullOrEmpty(task.Title))
            {
                TaskActivity named = turns.Where(t => t.Id == task.Id && !String.IsNullOrEmpty(t.Title))
                    .OrderByDescending(t => t.LastActivityUtc).FirstOrDefault();
                if (named != null) task.Title = named.Title;
            }
            return task;
        }

        private void PopulateDrawer(TaskActivitySnapshot next, DateTimeOffset now, DateTime today)
        {
            RefreshSessionTitles();
            var liveActivities = new List<TaskActivity>();
            foreach (var pair in files)
            {
                TaskActivity activity = pair.Value.Parser.Activity;
                FileCursor history;
                // A long-running turn can start before the bounded tail. Once
                // its full history catches up, recover the recorded live state.
                if (!activity.HasTurnRecord && historyFiles.TryGetValue(pair.Key, out history)
                    && history.IsCaughtUpWith(pair.Value) && !history.HasSkippedLine && history.Parser.InvalidRecords == 0
                    && history.Parser.HasSessionIdentity && history.Parser.Activity.Id == activity.Id)
                    activity = history.Parser.Activity;
                liveActivities.Add(activity);
            }
            next.Tasks = liveActivities.Where(t => !t.IsSubagent && t.LastActivityUtc != default(DateTimeOffset))
                .GroupBy(t => t.Id, StringComparer.Ordinal).Select(g => g.OrderByDescending(t => t.LastActivityUtc).First())
                .OrderBy(t => Rank(t.State)).ThenByDescending(t => t.LastActivityUtc).Select(t => Prepare(t, now)).ToList();
            var liveKeys = new HashSet<string>(liveActivities.Where(t => t.HasTurnRecord).Select(t => t.Key), StringComparer.Ordinal);
            // This dictionary copies references only. Preparing a display row
            // deep-clones its accounting, so do that only for the six visible
            // rows rather than for up to 20,000 indexed turns every refresh.
            var turns = new Dictionary<string, TaskActivity>(indexedTurns, StringComparer.Ordinal);
            foreach (TaskActivity live in files.Values.SelectMany(c => c.Parser.ReadTurns()))
            {
                TaskActivity previous;
                bool liveKnown = live.TurnTokens != null && live.TurnTokens.TotalTokens.HasValue;
                if (!turns.TryGetValue(live.Key, out previous) || live.LastActivityUtc > previous.LastActivityUtc
                    || (live.LastActivityUtc == previous.LastActivityUtc && liveKnown
                        && (previous.TurnTokens == null || !previous.TurnTokens.TotalTokens.HasValue)))
                    turns[live.Key] = EnrichMetadata(live, previous);
                else turns[live.Key] = EnrichMetadata(previous, live);
            }
            // Keep accounting per turn, but display only the newest turn of
            // each main conversation. Internal agents must not fill the drawer.
            var conversations = turns.Values.Where(t => !t.IsSubagent)
                .OrderByDescending(t => t.LastActivityUtc).ThenByDescending(t => t.StartedAtUtc)
                .ThenBy(t => t.Key, StringComparer.Ordinal)
                .GroupBy(t => t.Id, StringComparer.Ordinal).Select(g => g.First()).ToList();
            var active = conversations.Where(t => liveKeys.Contains(t.Key) &&
                (!String.IsNullOrEmpty(t.AttentionKind) || t.State == TaskActivityState.WaitingForInput
                    || (t.State == TaskActivityState.Running && now - t.LastActivityUtc <= TimeSpan.FromMinutes(5))))
                .OrderBy(t => String.IsNullOrEmpty(t.AttentionKind) ? 1 : 0)
                .ThenByDescending(t => t.StartedAtUtc ?? t.StateObservedAtUtc)
                .ThenBy(t => t.Key, StringComparer.Ordinal).ToList();
            TaskActivity current = active.FirstOrDefault();
            var activeIds = new HashSet<string>(active.Select(t => t.Id), StringComparer.Ordinal);
            next.Current = current == null ? null : PrepareConversation(current, turns.Values, now);
            next.Recent = conversations.Where(t => !activeIds.Contains(t.Id))
                .Take(5).Select(t => PrepareConversation(t, turns.Values, now)).ToList();
            // Every live main conversation needs the same display metadata and
            // indexed accounting, including the ones outside the focus card.
            var latestById = conversations.ToDictionary(t => t.Id, StringComparer.Ordinal);
            next.Tasks = next.Tasks.Select(t => {
                TaskActivity latest;
                latestById.TryGetValue(t.Id, out latest);
                TaskActivity task = PrepareConversation(EnrichMetadata(t, latest), turns.Values, now);
                if (task.TurnTokens == null && latest != null && latest.Key == task.Key && latest.TurnTokens != null)
                    task.TurnTokens = latest.TurnTokens.Clone();
                return task;
            }).ToList();
            next.StatisticsLoading = historyQueue.Count > 0;
            next.StatisticsPartial = next.StatisticsLoading || discoveryLimited || historyLimited || historyIssue
                || historyFiles.Values.Any(c => c.HasPendingLine)
                || indexedTurns.Values.Any(t => t.TokenHistoryIncomplete || t.TurnTokens == null || !t.TurnTokens.TotalTokens.HasValue);
            next.WeekTokens = SumPeriod(next, next.WeekStartLocal, today);
            next.MonthTokens = SumPeriod(next, next.MonthStartLocal, today);
            long? maximum = null;
            TaskActivity maximumTask = null;
            string maximumKey = null;
            foreach (var pair in indexedTurns)
            {
                TaskActivity task = pair.Value;
                if (task.TurnTokens == null || !task.TurnTokens.TotalTokens.HasValue) continue;
                long total = task.TurnTokens.TotalTokens.Value;
                if (total < 0 || (maximum.HasValue && total < maximum.Value)) continue;
                if (maximum.HasValue && total == maximum.Value)
                {
                    DateTimeOffset candidateAt = task.FinishedAtUtc ?? task.StartedAtUtc ?? task.LastActivityUtc;
                    DateTimeOffset selectedAt = maximumTask.FinishedAtUtc ?? maximumTask.StartedAtUtc ?? maximumTask.LastActivityUtc;
                    // Equal totals select the most recent turn, then a stable key.
                    // Dictionary enumeration and file discovery order must not
                    // make the displayed conversation name change every scan.
                    if (candidateAt < selectedAt || (candidateAt == selectedAt &&
                        String.CompareOrdinal(pair.Key, maximumKey) >= 0)) continue;
                }
                maximum = total; maximumTask = task; maximumKey = pair.Key;
            }
            next.MaxTaskTokens = maximum ?? (next.StatisticsPartial ? null : (long?)0);
            // Only retain the short display title. Do not clone accounting or
            // retain another task history solely to label this statistic.
            next.MaxTaskTitle = maximumTask == null ? null : turns[maximumKey].Title ?? "";
        }

        private long? SumPeriod(TaskActivitySnapshot next, DateTime start, DateTime today)
        {
            long total = 0; bool known = false;
            foreach (TaskActivity task in indexedTurns.Values)
            foreach (var day in task.DailyTokens)
            {
                if (day.Key < start || day.Key > today) continue;
                known = true;
                if (day.Value > Int64.MaxValue - total) { next.StatisticsPartial = true; return null; }
                total += day.Value;
            }
            return known || !next.StatisticsPartial ? (long?)total : null;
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
            private MemoryStream partialLine = new MemoryStream();
            private static readonly Encoding Utf8 = new UTF8Encoding(false, true);
            private bool discardLine;
            private bool initialized;
            private readonly bool followTail;
            private readonly TimeZoneInfo localZone;
            private readonly Action<TaskActivity, string> indexTurn;
            private int deferredLineBytes;
            private readonly List<TaskActivityChange> transitions = new List<TaskActivityChange>();
            public bool HasSkippedLine { get; private set; }
            public bool HasPendingLine { get { return partialLine.Length > 0 || deferredLineBytes > 0 || discardLine; } }
            private DateTime lastWriteUtc;
            private byte[] guard = new byte[0];
            public long Position { get; private set; }
            public TaskLogParser Parser { get; private set; }

            public FileCursor(string sourcePath, bool tail, TimeZoneInfo zone, Action<TaskActivity, string> record)
            { path = sourcePath; followTail = tail; localZone = zone; indexTurn = record; CreateParser(); }

            private void CreateParser()
            {
                Parser = new TaskLogParser(Path.GetFileNameWithoutExtension(path), true, localZone, followTail);
                if (indexTurn != null) Parser.TurnUpdated += indexTurn;
                if (followTail) Parser.Transition += delegate(TaskActivity task, TaskActivityState previous)
                {
                    if (transitions.Count < 256) transitions.Add(new TaskActivityChange {
                        Task = task, PreviousState = previous, State = task.State });
                };
            }

            public TaskActivityChange[] DrainTransitions()
            { TaskActivityChange[] result = transitions.ToArray(); transitions.Clear(); return result; }

            public bool IsCurrent(FileInfo info)
            { return initialized && Position + deferredLineBytes == info.Length && lastWriteUtc == info.LastWriteTimeUtc; }

            public bool IsCaughtUpWith(FileCursor other)
            { return initialized && other.initialized && Position + deferredLineBytes == other.Position + other.deferredLineBytes
                && lastWriteUtc == other.lastWriteUtc; }

            public int Read(FileInfo info, DateTimeOffset now, int budget, out bool wasReset)
            {
                wasReset = false;
                if (budget <= 0 || IsCurrent(info)) return 0;
                using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read,
                    FileShare.ReadWrite | FileShare.Delete, 16384, FileOptions.SequentialScan))
                {
                    bool replaced = initialized && (stream.Length < Position || !MatchesGuard(stream)
                        || (stream.Length == Position + deferredLineBytes && info.LastWriteTimeUtc != lastWriteUtc));
                    if (replaced)
                    {
                        CreateParser(); transitions.Clear();
                        Position = 0; partialLine.SetLength(0); deferredLineBytes = 0;
                        discardLine = false; initialized = false; HasSkippedLine = false;
                        wasReset = true;
                    }
                    int used = 0;
                    if (followTail && !initialized && stream.Length > MaximumReadPerFile)
                    {
                        // Preserve metadata from the head, then follow the recent tail. Missing
                        // cumulative history is explicitly recorded; no invented turn totals.
                        // Both readers must see a complete bounded first record.
                        // Reserve a tail slice; defer until the scan has enough budget.
                        if (budget < TaskLogParser.MaximumLineBytes + 1 + 16384) return 0;
                        int head = Math.Min(65536, budget / 4);
                        used += ReadBytes(stream, 0, head, now);
                        // Ordinary small metadata keeps the original broad tail.
                        // Extend only an unresolved first record, not every head.
                        while (!Parser.HasSessionIdentity && partialLine.Length > 0
                            && used < TaskLogParser.MaximumLineBytes + 1)
                        {
                            int headRead = ReadBytes(stream, Position,
                                Math.Min(16384, TaskLogParser.MaximumLineBytes + 1 - used), now);
                            used += headRead;
                            if (headRead == 0) break;
                        }
                        Parser.MarkHistoryGap();
                        long tail = Math.Max(Position, stream.Length - Math.Max(1, budget - used));
                        Position = tail; partialLine.SetLength(0); discardLine = tail > 0;
                    }
                    initialized = true;
                    deferredLineBytes = 0;
                    stream.Position = Position;
                    used += ReadBytes(stream, Position, budget - used, now);
                    lastWriteUtc = info.LastWriteTimeUtc;
                    if (!followTail && partialLine.Length > 16384)
                    {
                        // Re-read a large incomplete record at the next changed or
                        // chunked scan. The byte budget still applies; 4,096 history
                        // cursors never each keep a 512 KiB prompt buffer resident.
                        deferredLineBytes = (int)partialLine.Length;
                        Position -= deferredLineBytes;
                        partialLine.Dispose(); partialLine = new MemoryStream();
                    }
                    if (Position == stream.Length && partialLine.Length == 0 && partialLine.Capacity > 0)
                    { partialLine.Dispose(); partialLine = new MemoryStream(); }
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
                                catch (DecoderFallbackException) { HasSkippedLine = true; }
                            }
                            if (partialLine.Capacity > (followTail ? 65536 : 4096))
                            { partialLine.Dispose(); partialLine = new MemoryStream(); }
                            else partialLine.SetLength(0);
                            discardLine = false;
                        }
                        else if (!discardLine)
                        {
                            // Metadata and user prompts can exceed 16 KiB. Both
                            // readers must accept the same bounded lines, or they
                            // invent duplicate session identities and empty titles.
                            if (partialLine.Length >= TaskLogParser.MaximumLineBytes)
                            {
                                partialLine.Dispose(); partialLine = new MemoryStream();
                                discardLine = true; HasSkippedLine = true;
                            }
                            else partialLine.WriteByte(value);
                        }
                    }
                }
                return total;
            }
        }
    }
}

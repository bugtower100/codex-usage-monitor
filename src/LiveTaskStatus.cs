using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Web.Script.Serialization;

namespace CodexRateMonitorNative
{
    // Read-only display enrichment. Relay state never enters the rollout parser,
    // token accounting, history index, or completion-change collection.
    internal sealed class TaskLiveStatusReader
    {
        private const int MaximumFiles = 16;
        private const int MaximumEntries = 256;
        private const int MaximumBytes = 64 * 1024;
        private const int MaximumRequests = 64;
        private const int MaximumThreads = 32;
        private readonly string directory;
        private readonly Func<int, long, bool> isAlive;
        private readonly Dictionary<string, CachedDocument> cache =
            new Dictionary<string, CachedDocument>(StringComparer.OrdinalIgnoreCase);
        private readonly JavaScriptSerializer json = new JavaScriptSerializer {
            MaxJsonLength = MaximumBytes, RecursionLimit = 12 };
        private readonly Encoding utf8 = new UTF8Encoding(false, true);

        public TaskLiveStatusReader() : this(Path.Combine(Environment.GetFolderPath(
            Environment.SpecialFolder.LocalApplicationData), "CodexRateMonitor", "bridge"), IsProcessAlive) { }

        internal TaskLiveStatusReader(string directory, Func<int, long, bool> isAlive)
        {
            this.directory = directory ?? "";
            this.isAlive = isAlive ?? IsProcessAlive;
        }

        private sealed class Candidate
        {
            public string Path;
            public int ProcessId;
            public long StartTicks, WriteTicks, Length;
            public bool ReadIssue;
        }
        private sealed class CachedDocument
        {
            public long WriteTicks, Length;
            public Document Value;
        }
        private sealed class Document
        {
            public string Path;
            public DateTimeOffset Updated;
            public bool Incomplete;
            public readonly List<Request> Requests = new List<Request>();
            public readonly List<ThreadState> Threads = new List<ThreadState>();
        }
        private sealed class Request
        {
            public string Id, ThreadId, TurnId, Kind;
            public DateTimeOffset Observed;
            public bool? Blocking;
        }
        private sealed class ThreadState
        {
            public string ThreadId, TurnId, Status, AttentionKind;
            public DateTimeOffset Observed;
        }
        private sealed class Pending
        {
            public string ThreadId, TurnId, Kind, Id;
            public DateTimeOffset Updated;
            public bool? Blocking;
        }
        private sealed class Coverage
        {
            public string Status;
            public DateTimeOffset Updated;
        }

        internal void Apply(TaskActivitySnapshot snapshot, DateTimeOffset now)
        {
            if (snapshot == null) return;
            bool incomplete;
            List<Document> documents = ReadDocuments(out incomplete);
            snapshot.LiveStatusConnected = documents.Count > 0;
            snapshot.LiveStatusIncomplete = incomplete;
            foreach (Document document in documents) snapshot.LiveStatusIncomplete |= document.Incomplete;
            if (documents.Count == 0) return;
            var pending = new Dictionary<string, Pending>(StringComparer.Ordinal);
            var coverage = new Dictionary<string, Coverage>(StringComparer.Ordinal);
            foreach (Document document in documents)
            {
                foreach (Request request in document.Requests)
                {
                    string turn = ResolveTurn(request, document, snapshot);
                    string key = Key(request.ThreadId, turn);
                    // A snapshot may be republished because an unrelated thread
                    // changed. Only this request's original observation time can
                    // compete with a matching terminal rollout record.
                    if (FinishedSince(snapshot, request.ThreadId, turn, request.Observed)) continue;
                    Pending value;
                    if (!pending.TryGetValue(key, out value))
                    {
                        value = new Pending { ThreadId = request.ThreadId, TurnId = turn,
                            Kind = request.Kind, Id = request.Id, Blocking = request.Blocking, Updated = request.Observed };
                        pending.Add(key, value);
                    }
                    else
                    {
                        value.Blocking = MergeBlocking(value.Blocking, request.Blocking);
                        if (request.Observed > value.Updated || (request.Observed == value.Updated &&
                            String.CompareOrdinal(request.Id, value.Id) < 0))
                        { value.Kind = request.Kind; value.Id = request.Id; value.Updated = request.Observed; }
                    }
                }
                // Incomplete snapshots cannot prove that a request disappeared.
                if (snapshot.LiveStatusIncomplete) continue;
                foreach (ThreadState thread in document.Threads)
                {
                    if (String.IsNullOrEmpty(thread.TurnId)) continue;
                    string key = Key(thread.ThreadId, thread.TurnId);
                    Coverage old;
                    if (!coverage.TryGetValue(key, out old) || document.Updated > old.Updated)
                        coverage[key] = new Coverage { Status = thread.Status, Updated = document.Updated };
                }
            }
            foreach (Document document in documents)
                foreach (ThreadState thread in document.Threads)
                {
                    if (String.IsNullOrEmpty(thread.AttentionKind)) continue;
                    string turn = ResolveTurn(new Request { ThreadId = thread.ThreadId, TurnId = thread.TurnId,
                        Observed = thread.Observed }, document, snapshot);
                    string key = Key(thread.ThreadId, turn);
                    // Detailed requests take precedence, including their explicit
                    // non-blocking flag. A positive runtime flag is still useful
                    // when a bounded snapshot could not retain the full request.
                    if (pending.ContainsKey(key) || FinishedSince(snapshot, thread.ThreadId, turn, thread.Observed)) continue;
                    pending.Add(key, new Pending { ThreadId = thread.ThreadId, TurnId = turn, Kind = thread.AttentionKind,
                        Id = "", Blocking = true, Updated = thread.Observed });
                }
            snapshot.Current = Enrich(snapshot.Current, pending, coverage);
            UpdateRows(snapshot.Tasks, pending, coverage);
            UpdateRows(snapshot.Recent, pending, coverage);
            Pending selected = null;
            foreach (Pending value in pending.Values)
                if (selected == null || value.Updated > selected.Updated ||
                    (value.Updated == selected.Updated && String.CompareOrdinal(Key(value.ThreadId, value.TurnId),
                        Key(selected.ThreadId, selected.TurnId)) < 0)) selected = value;
            if (selected != null)
            {
                // Every live request belongs in the active list, even when
                // its rollout has not appeared yet. Current is only the focus.
                foreach (Pending value in pending.Values)
                {
                    TaskActivity task = FindExact(snapshot, value.ThreadId, value.TurnId);
                    if (task == null)
                    {
                        TaskActivity metadata = FindThread(snapshot, value.ThreadId);
                        task = new TaskActivity { Id = value.ThreadId, TurnId = value.TurnId, Source = "vscode",
                            ProjectName = metadata == null ? "" : metadata.ProjectName,
                            ProjectKey = metadata == null ? "" : metadata.ProjectKey,
                            WorkingDirectory = metadata == null ? "" : metadata.WorkingDirectory,
                            Model = metadata == null ? "" : metadata.Model, HasLimitedHistory = true };
                    }
                    task = ApplyPending(task, value);
                    snapshot.Tasks.RemoveAll(t => t != null && t.Key == task.Key);
                    snapshot.Tasks.Add(task);
                    if (Object.ReferenceEquals(value, selected)) snapshot.Current = task;
                }
            }
            else if (snapshot.Current != null && snapshot.Current.State != TaskActivityState.Running &&
                snapshot.Current.State != TaskActivityState.WaitingForInput &&
                String.IsNullOrEmpty(snapshot.Current.AttentionKind)) snapshot.Current = null;
            if (snapshot.Current == null)
            {
                TaskActivity resumed = FindResumed(snapshot.Tasks, coverage);
                if (resumed == null) resumed = FindResumed(snapshot.Recent, coverage);
                if (resumed != null) snapshot.Current = resumed.Clone();
            }
            if (snapshot.Recent != null)
            {
                var activeIds = new HashSet<string>(StringComparer.Ordinal);
                if (snapshot.Current != null && snapshot.Current.IsActive) activeIds.Add(snapshot.Current.Id);
                foreach (TaskActivity task in snapshot.Tasks) if (task != null && task.IsActive) activeIds.Add(task.Id);
                foreach (TaskActivity task in snapshot.Recent)
                    if (task != null && task.IsActive && activeIds.Add(task.Id)) snapshot.Tasks.Add(task);
                snapshot.Recent.RemoveAll(t => t != null && activeIds.Contains(t.Id));
            }
        }

        private static TaskActivity FindResumed(List<TaskActivity> rows, Dictionary<string, Coverage> coverage)
        {
            TaskActivity selected = null;
            if (rows == null) return null;
            foreach (TaskActivity task in rows)
            {
                Coverage state;
                if (task == null || task.State != TaskActivityState.Running ||
                    !coverage.TryGetValue(Key(task.Id, task.TurnId), out state) || state.Status != "running") continue;
                if (selected == null || task.StateObservedAtUtc > selected.StateObservedAtUtc ||
                    (task.StateObservedAtUtc == selected.StateObservedAtUtc && String.CompareOrdinal(task.Key, selected.Key) < 0)) selected = task;
            }
            return selected;
        }

        private static bool? MergeBlocking(bool? left, bool? right)
        { return left == true || right == true ? (bool?)true : !left.HasValue || !right.HasValue ? null : (bool?)false; }

        private static string Key(string thread, string turn)
        { return (thread ?? "") + "\n" + (turn ?? ""); }

        private static string ResolveTurn(Request request, Document document, TaskActivitySnapshot snapshot)
        {
            if (!String.IsNullOrEmpty(request.TurnId)) return request.TurnId;
            foreach (ThreadState thread in document.Threads)
                if (thread.ThreadId == request.ThreadId && !String.IsNullOrEmpty(thread.TurnId))
                {
                    TaskActivity known = FindExact(snapshot, thread.ThreadId, thread.TurnId);
                    if (known != null && known.StartedAtUtc.HasValue && known.StartedAtUtc.Value > request.Observed)
                        return "";
                    return thread.TurnId;
                }
            TaskActivity current = snapshot.Current;
            if (current != null && current.Id == request.ThreadId &&
                (current.State == TaskActivityState.Running || current.State == TaskActivityState.WaitingForInput) &&
                current.StartedAtUtc.HasValue && current.StartedAtUtc.Value <= request.Observed)
                return current.TurnId ?? "";
            return "";
        }

        private static bool FinishedSince(TaskActivitySnapshot snapshot, string thread, string turn, DateTimeOffset observed)
        {
            if (FinishedSince(snapshot.Current, thread, turn, observed)) return true;
            if (snapshot.Tasks != null)
                foreach (TaskActivity task in snapshot.Tasks) if (FinishedSince(task, thread, turn, observed)) return true;
            if (snapshot.Recent != null)
                foreach (TaskActivity task in snapshot.Recent) if (FinishedSince(task, thread, turn, observed)) return true;
            return false;
        }

        private static bool FinishedSince(TaskActivity task, string thread, string turn, DateTimeOffset observed)
        {
            return Matches(task, thread, turn) && TaskLogParser.IsTerminal(task.State) &&
                (task.FinishedAtUtc ?? task.StateObservedAtUtc) >= observed;
        }

        private static void UpdateRows(List<TaskActivity> rows, Dictionary<string, Pending> pending,
            Dictionary<string, Coverage> coverage)
        {
            if (rows == null) return;
            for (int i = 0; i < rows.Count; i++) rows[i] = Enrich(rows[i], pending, coverage);
        }

        private static TaskActivity Enrich(TaskActivity source, Dictionary<string, Pending> pending,
            Dictionary<string, Coverage> coverage)
        {
            if (source == null) return null;
            string key = Key(source.Id, source.TurnId);
            Pending attention;
            if (pending.TryGetValue(key, out attention)) return ApplyPending(source, attention);
            Coverage state;
            if (!coverage.TryGetValue(key, out state) || state.Status == "unknown" || state.Updated < source.StateObservedAtUtc ||
                TaskLogParser.IsTerminal(source.State)) return source;
            bool hadAttention = !String.IsNullOrEmpty(source.AttentionKind) || source.State == TaskActivityState.WaitingForInput;
            TaskActivityState next = state.Status == "running" ? TaskActivityState.Running :
                state.Status == "idle" || hadAttention ? TaskActivityState.Unknown : source.State;
            if (!hadAttention && source.State == next) return source;
            TaskActivity copy = source.Clone();
            copy.AttentionKind = copy.AttentionDetail = ""; copy.AttentionBlocking = null;
            copy.State = next; copy.StateObservedAtUtc = state.Updated;
            return copy;
        }

        private static TaskActivity ApplyPending(TaskActivity source, Pending value)
        {
            TaskActivity copy = source.Clone();
            copy.AttentionKind = value.Kind; copy.AttentionDetail = "";
            copy.AttentionBlocking = value.Blocking; copy.Source = "vscode";
            copy.State = value.Blocking == false ? TaskActivityState.Running : TaskActivityState.WaitingForInput;
            copy.StateObservedAtUtc = value.Updated; copy.FinishedAtUtc = null;
            if (copy.LastActivityUtc < value.Updated) copy.LastActivityUtc = value.Updated;
            return copy;
        }

        private static TaskActivity FindExact(TaskActivitySnapshot snapshot, string thread, string turn)
        {
            if (Matches(snapshot.Current, thread, turn)) return snapshot.Current;
            if (snapshot.Tasks != null) foreach (TaskActivity task in snapshot.Tasks) if (Matches(task, thread, turn)) return task;
            if (snapshot.Recent != null) foreach (TaskActivity task in snapshot.Recent) if (Matches(task, thread, turn)) return task;
            return null;
        }
        private static bool Matches(TaskActivity task, string thread, string turn)
        { return task != null && task.Id == thread && (task.TurnId ?? "") == (turn ?? ""); }
        private static TaskActivity FindThread(TaskActivitySnapshot snapshot, string thread)
        {
            if (snapshot.Current != null && snapshot.Current.Id == thread) return snapshot.Current;
            if (snapshot.Tasks != null) foreach (TaskActivity task in snapshot.Tasks) if (task != null && task.Id == thread) return task;
            if (snapshot.Recent != null) foreach (TaskActivity task in snapshot.Recent) if (task != null && task.Id == thread) return task;
            return null;
        }

        private List<Document> ReadDocuments(out bool incomplete)
        {
            incomplete = false;
            var result = new List<Document>();
            var candidates = new List<Candidate>();
            try
            {
                if (String.IsNullOrEmpty(directory) || !Directory.Exists(directory)) { cache.Clear(); return result; }
                if ((File.GetAttributes(directory) & FileAttributes.ReparsePoint) != 0)
                { incomplete = true; cache.Clear(); return result; }
                int visited = 0;
                foreach (string path in Directory.EnumerateFileSystemEntries(directory))
                {
                    if (++visited > MaximumEntries) { incomplete = true; break; }
                    if (!String.Equals(Path.GetExtension(path), ".json", StringComparison.OrdinalIgnoreCase)) continue;
                    int processId; long startTicks;
                    if (!TryFileIdentity(path, out processId, out startTicks)) continue;
                    try
                    {
                        var info = new FileInfo(path);
                        if ((info.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0)
                        { incomplete = true; continue; }
                        var candidate = new Candidate { Path = path, ProcessId = processId, StartTicks = startTicks,
                            WriteTicks = info.LastWriteTimeUtc.Ticks, Length = info.Length };
                        int index = candidates.FindIndex(c => candidate.WriteTicks > c.WriteTicks ||
                            (candidate.WriteTicks == c.WriteTicks && String.CompareOrdinal(candidate.Path, c.Path) < 0));
                        if (index < 0) index = candidates.Count;
                        candidates.Insert(index, candidate);
                    }
                    catch (IOException) { incomplete = true; AddUnreadCandidate(candidates, path, processId, startTicks); }
                    catch (UnauthorizedAccessException) { incomplete = true; AddUnreadCandidate(candidates, path, processId, startTicks); }
                }
            }
            catch (IOException) { incomplete = true; }
            catch (UnauthorizedAccessException) { incomplete = true; }
            catch (ArgumentException) { incomplete = true; }
            var retained = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            int liveFiles = 0;
            foreach (Candidate candidate in candidates)
            {
                bool alive;
                try { alive = isAlive(candidate.ProcessId, candidate.StartTicks); }
                catch { alive = false; }
                if (!alive) continue;
                // Dead processes must not occupy the read budget and hide a
                // genuine live relay whose file happens to be older.
                if (++liveFiles > MaximumFiles) { incomplete = true; break; }
                CachedDocument saved;
                cache.TryGetValue(candidate.Path, out saved);
                Document document = null;
                bool failed = candidate.ReadIssue || candidate.Length <= 0 || candidate.Length > MaximumBytes;
                if (!failed && saved != null && saved.WriteTicks == candidate.WriteTicks && saved.Length == candidate.Length)
                    document = saved.Value;
                else if (!failed)
                {
                    document = Read(candidate);
                    if (document != null)
                        cache[candidate.Path] = new CachedDocument { WriteTicks = candidate.WriteTicks,
                            Length = candidate.Length, Value = document };
                    else failed = true;
                }
                if (failed)
                {
                    incomplete = true;
                    // An unreadable replacement is not evidence that a live
                    // request was answered. Keep only the last validated IDs.
                    if (saved != null) document = AsIncomplete(saved.Value);
                }
                if (document == null) continue;
                retained.Add(candidate.Path); result.Add(document);
            }
            var removed = new List<string>();
            foreach (string path in cache.Keys) if (!retained.Contains(path)) removed.Add(path);
            foreach (string path in removed) cache.Remove(path);
            return result;
        }

        private void AddUnreadCandidate(List<Candidate> candidates, string path, int processId, long ticks)
        {
            CachedDocument saved;
            if (candidates.Count >= MaximumEntries || !cache.TryGetValue(path, out saved) || !File.Exists(path)) return;
            candidates.Add(new Candidate { Path = path, ProcessId = processId, StartTicks = ticks,
                WriteTicks = saved.WriteTicks, Length = saved.Length, ReadIssue = true });
        }

        private static Document AsIncomplete(Document source)
        {
            var copy = new Document { Path = source.Path, Updated = source.Updated, Incomplete = true };
            copy.Requests.AddRange(source.Requests); copy.Threads.AddRange(source.Threads);
            return copy;
        }

        private Document Read(Candidate candidate)
        {
            try
            {
                string text;
                using (var stream = new FileStream(candidate.Path, FileMode.Open, FileAccess.Read,
                    FileShare.ReadWrite | FileShare.Delete))
                {
                    if (stream.Length <= 0 || stream.Length > MaximumBytes) return null;
                    var bytes = new byte[(int)stream.Length];
                    int count = 0;
                    while (count < bytes.Length)
                    {
                        int read = stream.Read(bytes, count, bytes.Length - count);
                        if (read == 0) return null;
                        count += read;
                    }
                    if (stream.ReadByte() >= 0) return null;
                    text = utf8.GetString(bytes);
                }
                var root = json.DeserializeObject(text) as Dictionary<string, object>;
                long version, pid, ticks;
                if (root == null || !Integer(root, "version", out version) || version != 1 ||
                    !Integer(root, "processId", out pid) || pid != candidate.ProcessId ||
                    !Integer(root, "processStartUtcTicks", out ticks) || ticks != candidate.StartTicks) return null;
                object raw;
                DateTimeOffset updated;
                if (!root.TryGetValue("updatedUtc", out raw) || !(raw is string) || ((string)raw).Length > 64 ||
                    !DateTimeOffset.TryParse((string)raw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out updated)) return null;
                if (!root.TryGetValue("incomplete", out raw) || !(raw is bool)) return null;
                var document = new Document { Path = candidate.Path, Updated = updated.ToUniversalTime(), Incomplete = (bool)raw };
                IList requests = Array(root, "requests"), threads = Array(root, "threads");
                if (requests == null || threads == null) return null;
                document.Incomplete |= requests.Count > MaximumRequests || threads.Count > MaximumThreads;
                var requestIds = new Dictionary<string, Request>(StringComparer.Ordinal);
                for (int i = 0; i < Math.Min(requests.Count, MaximumRequests); i++)
                {
                    var item = requests[i] as Dictionary<string, object>;
                    string id = Identifier(item, "id", false), thread = Identifier(item, "threadId", false);
                    string turn = Identifier(item, "turnId", true), kind = Text(item, "kind");
                    if (id == null || id.Length < 2 || !(id.StartsWith("s:", StringComparison.Ordinal) ||
                        id.StartsWith("n:", StringComparison.Ordinal)) || (id == "n:") || thread == null || turn == null ||
                        Identifier(item, "itemId", true) == null || !KnownKind(kind))
                    { document.Incomplete = true; continue; }
                    bool? blocking = null;
                    if (item.TryGetValue("isBlocking", out raw) && raw != null)
                    { if (!(raw is bool)) { document.Incomplete = true; continue; } blocking = (bool)raw; }
                    DateTimeOffset observed = document.Updated;
                    if (item.TryGetValue("observedUtc", out raw))
                    {
                        if (!(raw is string) || ((string)raw).Length > 64 ||
                            !DateTimeOffset.TryParse((string)raw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out observed))
                        { document.Incomplete = true; continue; }
                        observed = observed.ToUniversalTime();
                    }
                    Request previous;
                    if (requestIds.TryGetValue(id, out previous))
                    {
                        if (previous.ThreadId != thread || previous.TurnId != turn || previous.Kind != kind ||
                            previous.Blocking != blocking || previous.Observed != observed)
                            document.Incomplete = true;
                        continue;
                    }
                    var request = new Request { Id = id, ThreadId = thread, TurnId = turn,
                        Kind = kind, Blocking = blocking, Observed = observed };
                    requestIds.Add(id, request); document.Requests.Add(request);
                }
                var threadIds = new HashSet<string>(StringComparer.Ordinal);
                for (int i = 0; i < Math.Min(threads.Count, MaximumThreads); i++)
                {
                    var item = threads[i] as Dictionary<string, object>;
                    string thread = Identifier(item, "threadId", false), turn = Identifier(item, "turnId", true), status = Text(item, "status");
                    if (thread == null || turn == null || (status != "running" && status != "idle" && status != "unknown"))
                    { document.Incomplete = true; continue; }
                    if (!threadIds.Add(thread)) { document.Incomplete = true; continue; }
                    string attention = Text(item, "attentionKind") ?? "";
                    DateTimeOffset observed = document.Updated;
                    if (attention != "" && ((attention != "approval" && attention != "input") || status != "running" ||
                        !item.TryGetValue("observedUtc", out raw) || !(raw is string) || ((string)raw).Length > 64 ||
                        !DateTimeOffset.TryParse((string)raw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out observed)))
                    { document.Incomplete = true; continue; }
                    document.Threads.Add(new ThreadState { ThreadId = thread, TurnId = turn, Status = status,
                        AttentionKind = attention, Observed = observed.ToUniversalTime() });
                }
                return document;
            }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
            catch (ArgumentException) { return null; }
            catch (InvalidOperationException) { return null; }
        }

        private static bool KnownKind(string value)
        { return value == "command-approval" || value == "file-approval" || value == "permissions" || value == "input" || value == "external"; }
        private static IList Array(Dictionary<string, object> values, string key)
        { object value; return values.TryGetValue(key, out value) ? value as IList : null; }
        private static string Text(Dictionary<string, object> values, string key)
        { object value; return values != null && values.TryGetValue(key, out value) ? value as string : null; }
        private static string Identifier(Dictionary<string, object> values, string key, bool optional)
        {
            object raw;
            if (values == null) return null;
            if (!values.TryGetValue(key, out raw) || raw == null) return optional ? "" : null;
            string value = raw as string;
            if (value == null) return null;
            if (value.Length > 160 || (!optional && value.Length == 0)) return null;
            foreach (char c in value)
                if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
                    c == '_' || c == '.' || c == ':' || c == '/' || c == '+' || c == '-')) return null;
            return value;
        }
        private static bool Integer(Dictionary<string, object> values, string key, out long number)
        {
            number = 0; object value;
            if (!values.TryGetValue(key, out value) || (!(value is int) && !(value is long))) return false;
            number = Convert.ToInt64(value, CultureInfo.InvariantCulture); return true;
        }
        private static bool TryFileIdentity(string path, out int processId, out long startTicks)
        {
            processId = 0; startTicks = 0;
            string name = Path.GetFileNameWithoutExtension(path);
            int separator = name.IndexOf('-');
            return separator > 0 && int.TryParse(name.Substring(0, separator), NumberStyles.None,
                CultureInfo.InvariantCulture, out processId) && processId > 0 &&
                long.TryParse(name.Substring(separator + 1), NumberStyles.None, CultureInfo.InvariantCulture, out startTicks) &&
                startTicks > 0 && startTicks <= DateTime.MaxValue.Ticks;
        }
        private static bool IsProcessAlive(int processId, long startTicks)
        {
            try
            {
                using (Process process = Process.GetProcessById(processId))
                    return !process.HasExited && process.StartTime.ToUniversalTime().Ticks == startTicks;
            }
            catch (ArgumentException) { return false; }
            catch (InvalidOperationException) { return false; }
            catch (System.ComponentModel.Win32Exception) { return false; }
            catch (NotSupportedException) { return false; }
        }
    }
}

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using Microsoft.Win32.SafeHandles;

namespace CodexRateMonitorBridge
{
    // Optional stdio relay. It never originates protocol messages or decisions.
    internal static class Program
    {
        private const string ChildMarker = "CODEX_MONITOR_BRIDGE_CHILD";

        public static int Main(string[] args)
        {
            if (args.Length == 1 && args[0] == "--monitor-bridge-help")
            {
                Console.WriteLine("Optional Codex stdio status bridge. Configure realCliPath in adjacent bridge.settings.json, or CODEX_MONITOR_REAL_CLI. See docs/real-time-status.zh-CN.md.");
                return 0;
            }
            if (Environment.GetEnvironmentVariable(ChildMarker) == "1")
            {
                Console.Error.WriteLine("Codex monitor bridge: recursive executable configuration rejected.");
                return 2;
            }
            Process child = null;
            SnapshotPublisher publisher = null;
            try
            {
                string executable = ResolveExecutable();
                var start = new ProcessStartInfo(executable, JoinArguments(args));
                start.UseShellExecute = false;
                start.CreateNoWindow = true;
                start.RedirectStandardInput = true;
                start.RedirectStandardOutput = true;
                start.RedirectStandardError = true;
                start.EnvironmentVariables[ChildMarker] = "1";
                // Framework creates and auto-flushes a text writer for stdin,
                // even when only BaseStream is used. Suppress its BOM before
                // Process.Start. UTF-16 without a preamble only sets the local
                // managed encoding; unlike UTF-8 it needs no console-code-page
                // API, so this also works when VS Code has no attached console.
                // Open our input first to retain its original raw read mode.
                Stream parentInput = Console.OpenStandardInput();
                Console.InputEncoding = new UnicodeEncoding(false, false);
                child = Process.Start(start);
                bool observe = Array.IndexOf(args, "app-server") >= 0;
                var state = observe ? new BridgeState() : null;
                if (observe)
                {
                    publisher = new SnapshotPublisher(state, Path.Combine(
                        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                        "CodexRateMonitor", "bridge"));
                    state.Changed = publisher.Signal;
                    publisher.Start();
                }
                Process running = child;
                Action closeInput = delegate { try { running.StandardInput.Close(); } catch { } };
                int disconnected = 0;
                Action brokenConsumer = delegate
                {
                    Interlocked.Exchange(ref disconnected, 1);
                    // Closing stdin can block while flushing to a full pipe.
                    // Terminating the child first releases pending writes.
                    try { if (!running.HasExited) running.Kill(); } catch { }
                    closeInput();
                };
                var stdin = StartPump(parentInput, child.StandardInput.BaseStream,
                    observe ? new LineObserver(state.ObserveClient, state.MarkIncomplete) : null, closeInput, closeInput);
                var stdout = StartPump(child.StandardOutput.BaseStream, OpenOutput(false),
                    observe ? new LineObserver(state.ObserveServer, state.MarkIncomplete) : null, null, brokenConsumer);
                var stderr = StartPump(child.StandardError.BaseStream, OpenOutput(true), null, null, brokenConsumer);
                // All three directions drain concurrently. Never wait on stdin:
                // VS Code can keep its pipe open after the child has exited.
                child.WaitForExit();
                // After a disconnect the other output can still be open but
                // unread. Do not wait forever on that background pipe writer.
                while (!stdout.Join(50) && Thread.VolatileRead(ref disconnected) == 0) { }
                while (!stderr.Join(50) && Thread.VolatileRead(ref disconnected) == 0) { }
                GC.KeepAlive(stdin);
                return child.ExitCode;
            }
            catch (BridgeConfigurationException error)
            {
                Console.Error.WriteLine("Codex monitor bridge: " + error.Message +
                    " Run connect-vscode.cmd or check bridge.settings.json. No approval settings were changed.");
                return 2;
            }
            catch (Exception error)
            {
                Console.Error.WriteLine("Codex monitor bridge could not start or relay the configured native CLI (" +
                    error.GetType().Name + "). Check bridge.settings.json and the integration guide.");
                if (child != null) try { if (!child.HasExited) child.Kill(); } catch { }
                return 2;
            }
            finally
            {
                if (publisher != null) publisher.Dispose();
                if (child != null) child.Dispose();
            }
        }

        private static Stream OpenOutput(bool error)
        {
            if (error ? Console.IsErrorRedirected : Console.IsOutputRedirected)
                return new RedirectedOutputStream(error ? -12 : -11);
            return error ? Console.OpenStandardError() : Console.OpenStandardOutput();
        }

        private static Thread StartPump(Stream input, Stream output, LineObserver observer, Action ended, Action failed)
        {
            var thread = new Thread(delegate()
            {
                try { Pump(input, output, observer); }
                catch (IOException) { if (failed != null) failed(); }
                catch (ObjectDisposedException) { if (failed != null) failed(); }
                finally { if (ended != null) ended(); }
            });
            thread.IsBackground = true;
            thread.Start();
            return thread;
        }

        internal static void Pump(Stream input, Stream output, LineObserver observer)
        {
            var buffer = new byte[8192];
            int count;
            while ((count = input.Read(buffer, 0, buffer.Length)) > 0)
            {
                // Observe complete frames before delivering their last bytes.
                // Otherwise an immediate client response can overtake a server
                // request and leave a stale pending record. This bounded step
                // performs no disk I/O and cannot change the forwarded bytes.
                if (observer != null) observer.Push(buffer, 0, count);
                output.Write(buffer, 0, count);
                output.Flush();
            }
        }

        private static string ResolveExecutable()
        {
            string path = Environment.GetEnvironmentVariable("CODEX_MONITOR_REAL_CLI");
            string self = Path.GetFullPath(Assembly.GetExecutingAssembly().Location);
            if (string.IsNullOrWhiteSpace(path))
            {
                string config = Path.Combine(Path.GetDirectoryName(self), "bridge.settings.json");
                if (!File.Exists(config) || new FileInfo(config).Length > 8192)
                    throw new InvalidOperationException("Missing or oversized bridge configuration.");
                var json = new JavaScriptSerializer { MaxJsonLength = 8192, RecursionLimit = 8 };
                var values = json.DeserializeObject(File.ReadAllText(config, Encoding.UTF8)) as Dictionary<string, object>;
                object value;
                path = values != null && values.TryGetValue("realCliPath", out value) ? value as string : null;
                bool follow = true;
                if (values != null && values.TryGetValue("followExtensionUpdates", out value))
                {
                    if (!(value is bool)) throw new BridgeConfigurationException("followExtensionUpdates must be a boolean.");
                    follow = (bool)value;
                }
                string manifest = values != null && values.TryGetValue("extensionManifestPath", out value) ? value as string : null;
                if (follow) path = ExtensionCliResolver.Resolve(path, manifest);
            }
            if (string.IsNullOrWhiteSpace(path) || !Path.IsPathRooted(path))
                throw new InvalidOperationException("An absolute native executable path is required.");
            path = Path.GetFullPath(path);
            if (!string.Equals(Path.GetExtension(path), ".exe", StringComparison.OrdinalIgnoreCase) ||
                !File.Exists(path) || string.Equals(path, self, StringComparison.OrdinalIgnoreCase))
                throw new BridgeConfigurationException("The configured native CLI is missing, invalid or recursive.");
            return path;
        }

        internal static string JoinArguments(string[] args)
        {
            var joined = new StringBuilder();
            foreach (string value in args)
            {
                if (joined.Length > 0) joined.Append(' ');
                joined.Append(QuoteArgument(value ?? ""));
            }
            return joined.ToString();
        }

        internal static string QuoteArgument(string value)
        {
            var result = new StringBuilder("\"");
            int slashes = 0;
            foreach (char ch in value)
            {
                if (ch == '\\') { slashes++; continue; }
                if (ch == '"')
                {
                    result.Append('\\', slashes * 2 + 1).Append(ch);
                    slashes = 0;
                    continue;
                }
                result.Append('\\', slashes).Append(ch);
                slashes = 0;
            }
            return result.Append('\\', slashes * 2).Append('"').ToString();
        }
    }

    internal sealed class BridgeConfigurationException : Exception
    {
        internal BridgeConfigurationException(string message) : base(message) { }
    }

    // Follow only the precise, already-approved Windows x64 extension layout.
    // The original path is an anchor, not a mutable cache. Never search PATH,
    // standalone Codex installations, other extension roots, or the network.
    internal static class ExtensionCliResolver
    {
        private const string Prefix = "openai.chatgpt-";
        private const string Platform = "-win32-x64";
        private const int MaximumMetadataBytes = 4 * 1024 * 1024;
        private static readonly Regex FolderPattern = new Regex(
            @"^openai\.chatgpt-([0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?)-win32-x64$",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

        private sealed class Candidate
        {
            internal string Directory, Cli;
            internal Version Version;
        }

        private static bool TryFolder(string directory, out Version version, out string versionText)
        {
            version = null; versionText = null;
            var match = FolderPattern.Match(Path.GetFileName(directory) ?? "");
            if (!match.Success || !Version.TryParse(match.Groups[1].Value, out version)) return false;
            versionText = match.Groups[1].Value;
            return true;
        }

        private static object Get(Dictionary<string, object> item, string key)
        {
            object value;
            return item != null && item.TryGetValue(key, out value) ? value : null;
        }

        private static object ReadJson(string path)
        {
            // Bounded even if the file grows during the read.
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                if (stream.Length > MaximumMetadataBytes) throw new BridgeConfigurationException("Extension metadata is too large to resolve safely.");
                using (var reader = new StreamReader(stream, new UTF8Encoding(false, true), true))
                {
                    var chars = new char[(int)Math.Min(MaximumMetadataBytes + 1L, stream.Length + 1L)];
                    int count = reader.ReadBlock(chars, 0, chars.Length);
                    if (reader.Peek() != -1 || count > MaximumMetadataBytes)
                        throw new BridgeConfigurationException("Extension metadata changed during resolution.");
                    return new JavaScriptSerializer { MaxJsonLength = MaximumMetadataBytes, RecursionLimit = 64 }
                        .DeserializeObject(new string(chars, 0, count));
                }
            }
        }

        private static bool Same(string a, string b)
        { return string.Equals(a, b, StringComparison.OrdinalIgnoreCase); }

        private static bool IsPlain(string path)
        {
            return (File.GetAttributes(path) & FileAttributes.ReparsePoint) == 0;
        }

        private static Candidate Validate(string directory, Version minimum, Dictionary<string, object> obsolete)
        {
            Version version; string versionText;
            if (!TryFolder(directory, out version, out versionText) || version.CompareTo(minimum) < 0) return null;
            if (!Directory.Exists(directory) || !IsPlain(directory)) return null;
            if (obsolete != null)
                foreach (var entry in obsolete)
                    if (Same(entry.Key, Path.GetFileName(directory)) && Object.Equals(entry.Value, true)) return null;
            string package = Path.Combine(directory, "package.json");
            string bin = Path.Combine(directory, "bin");
            string architecture = Path.Combine(bin, "windows-x86_64");
            string cli = Path.Combine(architecture, "codex.exe");
            if (!File.Exists(package) || !Directory.Exists(bin) || !Directory.Exists(architecture) || !File.Exists(cli) ||
                !IsPlain(package) || !IsPlain(bin) || !IsPlain(architecture) || !IsPlain(cli)) return null;
            var metadata = ReadJson(package) as Dictionary<string, object>;
            if (!Same(Get(metadata, "publisher") as string, "openai") ||
                !Same(Get(metadata, "name") as string, "chatgpt") ||
                !Same(Get(metadata, "version") as string, versionText)) return null;
            return new Candidate { Directory = directory, Cli = cli, Version = version };
        }

        private static string RegisteredDirectory(Dictionary<string, object> record, string root)
        {
            string relative = Get(record, "relativeLocation") as string;
            if (!string.IsNullOrEmpty(relative))
            {
                // Relative locations are leaf directory names, never paths.
                if (relative != Path.GetFileName(relative) || relative == "." || relative == "..") return null;
                return Path.GetFullPath(Path.Combine(root, relative));
            }
            object location = Get(record, "location");
            string raw = location as string;
            if (raw == null)
            {
                var uri = location as Dictionary<string, object>;
                string scheme = Get(uri, "scheme") as string;
                if (!string.IsNullOrEmpty(scheme) && !Same(scheme, "file")) return null;
                raw = Get(uri, "fsPath") as string;
                if (string.IsNullOrEmpty(raw))
                {
                    raw = Get(uri, "path") as string;
                    if (!string.IsNullOrEmpty(raw))
                    {
                        raw = Uri.UnescapeDataString(raw);
                        if (raw.Length >= 3 && raw[0] == '/' && raw[2] == ':') raw = raw.Substring(1);
                    }
                }
            }
            if (string.IsNullOrEmpty(raw)) return null;
            if (raw.StartsWith("file:", StringComparison.OrdinalIgnoreCase))
            {
                Uri uri;
                if (!Uri.TryCreate(raw, UriKind.Absolute, out uri) || !uri.IsFile || uri.IsUnc) return null;
                raw = uri.LocalPath;
            }
            if (!Path.IsPathRooted(raw)) raw = Path.Combine(root, raw);
            return Path.GetFullPath(raw);
        }

        internal static string Resolve(string configured, string profileManifest)
        {
            // Other explicitly chosen executable layouts retain their old behavior.
            if (string.IsNullOrWhiteSpace(configured) || !Path.IsPathRooted(configured)) return configured;
            string anchor = Path.GetFullPath(configured);
            string architecture = Path.GetDirectoryName(anchor);
            if (architecture == null || !Same(Path.GetFileName(anchor), "codex.exe") ||
                !Same(Path.GetFileName(architecture), "windows-x86_64")) return configured;
            string bin = Path.GetDirectoryName(architecture);
            if (bin == null || !Same(Path.GetFileName(bin), "bin")) return configured;
            string directory = Path.GetDirectoryName(bin);
            Version minimum; string versionText;
            if (directory == null || !TryFolder(directory, out minimum, out versionText)) return configured;
            string root = Path.GetDirectoryName(directory);
            if (root == null || !Directory.Exists(root) || !IsPlain(root))
                throw new BridgeConfigurationException("The original VS Code extension directory is unavailable.");

            try
            {
                string obsoleteFile = Path.Combine(root, ".obsolete");
                Dictionary<string, object> obsolete = null;
                if (File.Exists(obsoleteFile))
                {
                    obsolete = ReadJson(obsoleteFile) as Dictionary<string, object>;
                    if (obsolete == null) throw new BridgeConfigurationException("The VS Code obsolete-extension list is invalid.");
                }
                string manifest = string.IsNullOrEmpty(profileManifest) ? Path.Combine(root, "extensions.json") : Path.GetFullPath(profileManifest);
                var candidates = new List<Candidate>();
                int visited = 0;
                foreach (string path in Directory.EnumerateDirectories(root, Prefix + "*" + Platform, SearchOption.TopDirectoryOnly))
                {
                    if (++visited > 128) throw new BridgeConfigurationException("Too many extension versions; choose the CLI explicitly.");
                    Candidate candidate = Validate(path, minimum, obsolete);
                    if (candidate != null) candidates.Add(candidate);
                }
                var registered = new List<Candidate>();
                bool incompatibleRegistration = false;
                if (File.Exists(manifest))
                {
                    object[] entries = ReadJson(manifest) as object[];
                    if (entries == null) throw new BridgeConfigurationException("The VS Code extension installation list is invalid.");
                    foreach (object entry in entries)
                    {
                        var record = entry as Dictionary<string, object>;
                        var identity = Get(record, "identifier") as Dictionary<string, object>;
                        if (!Same(Get(identity, "id") as string, "openai.chatgpt")) continue;
                        string location = RegisteredDirectory(record, root);
                        if (location == null) continue;
                        // Never fall back to another root or platform if a
                        // registered location explicitly points there.
                        Version installed; string installedText;
                        if (!Same(Path.GetDirectoryName(location), root) ||
                            !TryFolder(location, out installed, out installedText) || installed.CompareTo(minimum) < 0)
                        { incompatibleRegistration = true; continue; }
                        Candidate candidate = candidates.Find(c => Same(c.Directory, location));
                        if (candidate != null && !registered.Contains(candidate)) registered.Add(candidate);
                        else if (candidate == null && Directory.Exists(location))
                        {
                            // An existing, registered but unvalidated version
                            // cannot be replaced by an unrelated directory.
                            incompatibleRegistration = true;
                        }
                    }
                }
                else if (!string.IsNullOrEmpty(profileManifest))
                    throw new BridgeConfigurationException("The selected VS Code profile installation list no longer exists.");

                if (incompatibleRegistration || registered.Count > 1)
                    throw new BridgeConfigurationException("The active Codex extension version is ambiguous or incompatible.");
                if (registered.Count == 1) return registered[0].Cli;
                // VS Code's list can be absent or omit the extension. Only a
                // unique, validated, non-obsolete same-platform candidate is
                // sufficient; do not guess by newest folder or modification time.
                if (candidates.Count == 1) return candidates[0].Cli;
                if (candidates.Count == 0)
                    throw new BridgeConfigurationException("No valid replacement for the configured Codex extension was found.");
                throw new BridgeConfigurationException("Multiple Codex extension versions found without a unique active registration.");
            }
            catch (BridgeConfigurationException) { throw; }
            catch (Exception)
            {
                throw new BridgeConfigurationException("The VS Code extension installation metadata could not be read safely.");
            }
        }
    }

    // Framework ConsoleStream suppresses broken-pipe errors; FileStream also
    // suppresses ERROR_NO_DATA. A relay must observe either so a disconnected
    // client cannot leave its CLI waiting forever for input. No buffering,
    // encoding conversion, handle ownership, or polling is added here.
    internal sealed class RedirectedOutputStream : Stream
    {
        private readonly SafeFileHandle handle;
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GetStdHandle(int standardHandle);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool WriteFile(SafeFileHandle file, IntPtr buffer, int count,
            out int written, IntPtr overlapped);

        internal RedirectedOutputStream(int standardHandle)
        {
            handle = new SafeFileHandle(GetStdHandle(standardHandle), false);
            if (handle.IsInvalid) throw new IOException("Standard output handle is unavailable.");
        }

        public override bool CanRead { get { return false; } }
        public override bool CanSeek { get { return false; } }
        public override bool CanWrite { get { return !handle.IsClosed; } }
        public override long Length { get { throw new NotSupportedException(); } }
        public override long Position
        {
            get { throw new NotSupportedException(); }
            set { throw new NotSupportedException(); }
        }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) { throw new NotSupportedException(); }
        public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
        public override void SetLength(long value) { throw new NotSupportedException(); }
        public override void Write(byte[] buffer, int offset, int count)
        {
            if (buffer == null) throw new ArgumentNullException("buffer");
            if (offset < 0 || count < 0 || offset > buffer.Length - count)
                throw new ArgumentOutOfRangeException("count");
            if (count == 0) return;
            var pinned = GCHandle.Alloc(buffer, GCHandleType.Pinned);
            try
            {
                while (count > 0)
                {
                    int written;
                    if (!WriteFile(handle, IntPtr.Add(pinned.AddrOfPinnedObject(), offset), count,
                        out written, IntPtr.Zero))
                        throw new IOException("Standard pipe write failed (" + Marshal.GetLastWin32Error() + ").");
                    if (written <= 0 || written > count) throw new IOException("Standard pipe write made no progress.");
                    offset += written;
                    count -= written;
                }
            }
            finally { pinned.Free(); }
        }
        protected override void Dispose(bool disposing)
        {
            if (disposing) handle.Dispose();
            base.Dispose(disposing);
        }
    }

    internal sealed class LineObserver
    {
        internal const int MaximumLineBytes = 64 * 1024;
        private const int InitialLineBytes = 4096;
        private byte[] line = new byte[InitialLineBytes];
        internal int BufferCapacity { get { return line.Length; } }
        private readonly Action<string> receive;
        private readonly Action incomplete;
        private readonly Encoding utf8 = new UTF8Encoding(false, true);
        private int length;
        private bool discarded;

        internal LineObserver(Action<string> receive, Action incomplete)
        { this.receive = receive; this.incomplete = incomplete; }

        internal void Push(byte[] bytes, int offset, int count)
        {
            for (int index = offset; index < offset + count; index++)
            {
                if (bytes[index] == 10)
                {
                    if (!discarded && length > 0)
                    {
                        try { receive(utf8.GetString(line, 0, length)); }
                        catch { incomplete(); }
                    }
                    length = 0;
                    discarded = false;
                    // Keep common small messages allocation-free, but release
                    // temporary large buffers rather than retaining their peak.
                    if (line.Length > 16384) line = new byte[InitialLineBytes];
                }
                else if (!discarded)
                {
                    if (length == MaximumLineBytes)
                    {
                        length = 0;
                        discarded = true;
                        line = new byte[InitialLineBytes];
                        incomplete();
                    }
                    else
                    {
                        if (length == line.Length) Array.Resize(ref line, Math.Min(MaximumLineBytes, line.Length * 2));
                        line[length++] = bytes[index];
                    }
                }
            }
        }
    }

    internal sealed class BridgeState
    {
        private readonly object gate = new object();
        private readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 65536, RecursionLimit = 32 };
        private readonly List<Dictionary<string, object>> requests = new List<Dictionary<string, object>>();
        private readonly List<Dictionary<string, object>> threads = new List<Dictionary<string, object>>();
        private bool incomplete;
        internal Action Changed;

        internal void MarkIncomplete()
        {
            bool changed;
            lock (gate) { changed = !incomplete; incomplete = true; }
            if (changed && Changed != null) Changed();
        }

        internal void ObserveClient(string line)
        {
            bool changed = false;
            lock (gate)
            {
                try
                {
                    var message = json.DeserializeObject(line) as Dictionary<string, object>;
                    if (message == null || message.ContainsKey("method") ||
                        (!message.ContainsKey("result") && !message.ContainsKey("error"))) return;
                    string id = RequestId(Value(message, "id"));
                    if (id != null) changed = RemoveRequest(id);
                }
                catch { changed = !incomplete; incomplete = true; }
            }
            if (changed && Changed != null) Changed();
        }

        internal void ObserveServer(string line)
        {
            bool changed = false;
            lock (gate)
            {
                try
                {
                    var message = json.DeserializeObject(line) as Dictionary<string, object>;
                    if (message == null) return;
                    string method = Value(message, "method") as string;
                    var parameters = Value(message, "params") as Dictionary<string, object>;
                    if (parameters == null) return;
                    string thread = Identifier(Value(parameters, "threadId"));
                    if (thread.Length == 0) return;
                    string turn = Identifier(Value(parameters, "turnId"));
                    string kind = Kind(method);
                    if (kind == "command-approval" && Value(parameters, "networkApprovalContext") != null)
                        kind = "permissions";
                    if (kind != null)
                    {
                        string id = RequestId(Value(message, "id"));
                        if (id == null) { changed = !incomplete; incomplete = true; }
                        else
                        {
                            Dictionary<string, object> known = Find(threads, "threadId", thread);
                            if (turn.Length == 0 && known != null) turn = (string)known["turnId"];
                            changed = SetThread(thread, turn, "running");
                            string item = Identifier(Value(parameters, "itemId"));
                            Dictionary<string, object> previous = Find(requests, "id", id);
                            object blocking = Value(parameters, "isBlocking");
                            if (!(blocking is bool)) blocking = null;
                            if (previous != null && (string)previous["threadId"] == thread &&
                                (string)previous["turnId"] == turn && (string)previous["kind"] == kind &&
                                (string)previous["itemId"] == item && Object.Equals(previous["isBlocking"], blocking))
                            {
                                // Keep eviction order, but avoid allocating a
                                // duplicate record or rewriting its snapshot.
                                requests.Remove(previous); requests.Add(previous);
                            }
                            else
                            {
                                string observed = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture);
                                if (previous != null && (string)previous["threadId"] == thread &&
                                    (string)previous["kind"] == kind && (string)previous["itemId"] == item &&
                                    ((string)previous["turnId"] == turn || (string)previous["turnId"] == "" || turn == ""))
                                    observed = (string)previous["observedUtc"];
                                var request = new Dictionary<string, object> {
                                    { "id", id }, { "threadId", thread }, { "turnId", turn },
                                    { "itemId", item }, { "kind", kind }, { "observedUtc", observed },
                                    { "isBlocking", blocking }
                                };
                                RemoveRequest(id);
                                if (requests.Count == 64) { requests.RemoveAt(0); incomplete = true; }
                                requests.Add(request);
                                changed = true;
                            }
                        }
                    }
                    else if (method == "serverRequest/resolved")
                    {
                        string id = RequestId(Value(parameters, "requestId"));
                        if (id != null) changed = requests.RemoveAll(r => (string)r["id"] == id &&
                            (string)r["threadId"] == thread) > 0;
                    }
                    else if (method == "turn/started" || method == "turn/completed")
                    {
                        var turnObject = Value(parameters, "turn") as Dictionary<string, object>;
                        if (turn.Length == 0 && turnObject != null) turn = Identifier(Value(turnObject, "id"));
                        Dictionary<string, object> known = Find(threads, "threadId", thread);
                        if (method == "turn/started" || known == null || turn.Length == 0 ||
                            (string)known["turnId"] == "" || (string)known["turnId"] == turn)
                            changed = SetThread(thread, turn, method == "turn/started" ? "running" : "idle", "");
                        if (method == "turn/completed" && turn.Length > 0)
                            changed |= requests.RemoveAll(r => (string)r["threadId"] == thread && (string)r["turnId"] == turn) > 0;
                    }
                    else if (method == "thread/closed")
                    {
                        changed = requests.RemoveAll(r => (string)r["threadId"] == thread) > 0;
                        changed |= SetThread(thread, turn, "idle");
                    }
                    else if (method == "thread/status/changed")
                    {
                        var status = Value(parameters, "status") as Dictionary<string, object>;
                        string type = status == null ? null : Value(status, "type") as string;
                        string state = type == "active" ? "running" : type == "idle" || type == "notLoaded" ? "idle" : "unknown";
                        var flags = status == null ? null : Value(status, "activeFlags") as object[];
                        string attention = flags == null ? null : Array.IndexOf(flags, "waitingOnApproval") >= 0 ? "approval" :
                            Array.IndexOf(flags, "waitingOnUserInput") >= 0 ? "input" : "";
                        Dictionary<string, object> known = Find(threads, "threadId", thread);
                        if (turn.Length == 0 && known != null) turn = (string)known["turnId"];
                        changed = SetThread(thread, turn, state, attention);
                        // Non-blocking user-input requests can coexist with an
                        // active/idle status. Only exact resolution clears them.
                    }
                }
                catch { changed = !incomplete; incomplete = true; }
            }
            if (changed && Changed != null) Changed();
        }

        private bool SetThread(string thread, string turn, string status, string attention = null)
        {
            Dictionary<string, object> known = Find(threads, "threadId", thread);
            // Runtime flags provide a real waiting signal even when a large
            // approval frame could not be indexed. Keep them separate from
            // request IDs: an empty flag list cannot resolve an exact request.
            if (status != "running") attention = "";
            if (known != null)
            {
                if (attention == null) attention = (string)known["turnId"] == turn ? (string)known["attentionKind"] : "";
                bool changed = (string)known["turnId"] != turn || (string)known["status"] != status || (string)known["attentionKind"] != attention;
                if (changed)
                {
                    known["turnId"] = turn; known["status"] = status; known["attentionKind"] = attention;
                    known["observedUtc"] = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture);
                }
                threads.Remove(known); threads.Add(known);
                return changed;
            }
            if (threads.Count == 32) { threads.RemoveAt(0); incomplete = true; }
            threads.Add(new Dictionary<string, object> { { "threadId", thread }, { "turnId", turn }, { "status", status },
                { "attentionKind", attention ?? "" }, { "observedUtc", DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture) } });
            return true;
        }

        private bool RemoveRequest(string id)
        { return requests.RemoveAll(r => (string)r["id"] == id) > 0; }

        private static Dictionary<string, object> Find(List<Dictionary<string, object>> items, string key, string id)
        { return items.Find(item => (string)item[key] == id); }

        private static string Kind(string method)
        {
            switch (method)
            {
                case "item/commandExecution/requestApproval": return "command-approval";
                case "item/fileChange/requestApproval": return "file-approval";
                case "item/permissions/requestApproval": return "permissions";
                case "item/tool/requestUserInput":
                case "tool/requestUserInput": return "input";
                case "mcpServer/elicitation/request": return "external";
                default: return null;
            }
        }

        private static object Value(Dictionary<string, object> value, string key)
        { object result; return value != null && value.TryGetValue(key, out result) ? result : null; }

        internal static string RequestId(object value)
        {
            if (value is int || value is long)
                return "n:" + Convert.ToString(value, CultureInfo.InvariantCulture);
            string text = value as string;
            if (string.IsNullOrEmpty(text) || text.Length > 158 || Identifier(text).Length == 0) return null;
            return "s:" + text;
        }

        private static string Identifier(object value)
        {
            string text = value as string;
            if (string.IsNullOrEmpty(text) || text.Length > 160) return "";
            foreach (char ch in text)
                if (!(ch >= 'a' && ch <= 'z') && !(ch >= 'A' && ch <= 'Z') && !(ch >= '0' && ch <= '9') &&
                    ch != '-' && ch != '_' && ch != '.' && ch != ':' && ch != '/' && ch != '+') return "";
            return text;
        }

        internal string Snapshot(int pid, long startTicks)
        {
            lock (gate)
            {
                return json.Serialize(new Dictionary<string, object> {
                    { "version", 1 }, { "processId", pid }, { "processStartUtcTicks", startTicks },
                    { "updatedUtc", DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture) },
                    { "incomplete", incomplete }, { "requests", requests }, { "threads", threads }
                });
            }
        }
    }

    internal sealed class SnapshotPublisher : IDisposable
    {
        private readonly BridgeState state;
        private readonly string directory;
        private readonly int pid;
        private readonly long startTicks;
        private readonly AutoResetEvent changed = new AutoResetEvent(false);
        private readonly Thread writer;
        private volatile bool stopped;
        private int disposed;
        private int writeFailures;

        internal int WriteFailures { get { return Interlocked.CompareExchange(ref writeFailures, 0, 0); } }

        internal SnapshotPublisher(BridgeState state, string directory)
        {
            this.state = state; this.directory = directory;
            using (Process process = Process.GetCurrentProcess())
            { pid = process.Id; startTicks = process.StartTime.ToUniversalTime().Ticks; }
            writer = new Thread(WriteSnapshots) { IsBackground = true };
        }

        internal void Start() { writer.Start(); Signal(); }
        internal void Signal() { if (!stopped) try { changed.Set(); } catch (ObjectDisposedException) { } }

        private void WriteSnapshots()
        {
            string name = pid.ToString(CultureInfo.InvariantCulture) + "-" + startTicks.ToString(CultureInfo.InvariantCulture);
            string file = Path.Combine(directory, name + ".json"), temp = Path.Combine(directory, name + ".tmp");
            try
            {
                Directory.CreateDirectory(directory);
                if (!CleanAndCheckCapacity(directory)) return;
                int retryDelay = 0;
                while (!stopped)
                {
                    changed.WaitOne(retryDelay == 0 ? Timeout.Infinite : retryDelay);
                    if (stopped) break;
                    try
                    {
                        byte[] bytes = new UTF8Encoding(false).GetBytes(state.Snapshot(pid, startTicks));
                        if (bytes.Length > 65536) { state.MarkIncomplete(); Delete(file); continue; }
                        File.WriteAllBytes(temp, bytes);
                        if (File.Exists(file)) File.Replace(temp, file, null);
                        else File.Move(temp, file);
                        retryDelay = 0;
                    }
                    // Retain the last atomic snapshot on a transient write or
                    // replace failure. Removing it would make live reminders
                    // disappear and reappear while the process is still valid.
                    catch
                    {
                        Delete(temp);
                        Interlocked.Increment(ref writeFailures);
                        // Retry a temporary sharing/profile failure even if no
                        // new protocol event follows the user's last response.
                        // Successful/idle publishers never wake periodically.
                        retryDelay = retryDelay == 0 ? 250 : Math.Min(2000, retryDelay * 2);
                    }
                }
            }
            catch { }
            finally { Delete(temp); Delete(file); }
        }

        private static bool CleanAndCheckCapacity(string directory)
        {
            int live = 0, visited = 0;
            foreach (string file in Directory.EnumerateFiles(directory))
            {
                if (++visited > 128) return false;
                string extension = Path.GetExtension(file);
                if (extension != ".json" && extension != ".tmp") continue;
                string[] identity = Path.GetFileNameWithoutExtension(file).Split('-');
                int otherPid; long otherStart;
                if (identity.Length != 2 || !int.TryParse(identity[0], out otherPid) ||
                    !long.TryParse(identity[1], out otherStart)) continue;
                bool alive = false;
                try
                {
                    using (Process process = Process.GetProcessById(otherPid))
                        alive = !process.HasExited && process.StartTime.ToUniversalTime().Ticks == otherStart;
                }
                catch { }
                if (!alive) Delete(file);
                else if (extension == ".json" && ++live >= 32) return false;
            }
            return true;
        }

        private static void Delete(string path) { try { File.Delete(path); } catch { } }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0) return;
            stopped = true;
            changed.Set();
            // A redirected/unavailable profile must never delay protocol exit.
            if (writer.Join(250)) changed.Dispose();
        }
    }
}

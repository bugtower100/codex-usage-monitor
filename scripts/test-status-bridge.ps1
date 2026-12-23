[CmdletBinding()]
param(
    [string]$BridgePath = '',
    [string]$CompilerPath = '',
    [string]$RuntimePath = '',
    [switch]$PureOnly
)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$testDirectory = Join-Path $repoRoot '.build\status-bridge-test'
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
if ([string]::IsNullOrWhiteSpace($BridgePath)) {
    $BridgePath = Join-Path $repoRoot 'artifacts\CodexRateMonitor\CodexMonitorBridge.exe'
}
$BridgePath = [IO.Path]::GetFullPath($BridgePath)
$testSource = Join-Path $testDirectory 'BridgeRegression.cs'
$fixtureSource = Join-Path $testDirectory 'BridgeFixture.cs'
$testExe = Join-Path $testDirectory 'BridgeRegression.exe'
$headlessTestExe = Join-Path $testDirectory 'BridgeHeadlessRegression.exe'
$fixtureExe = Join-Path $testDirectory 'BridgeFixture.exe'
@'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using CodexRateMonitorBridge;

internal static class BridgeRegression
{
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer();
    private static int checks;
    [DllImport("kernel32.dll")] private static extern uint GetConsoleCP();
    private static void Check(bool value, string message) { checks++; if (!value) throw new Exception(message); }
    private static Dictionary<string, object> Snapshot(BridgeState state)
    { return (Dictionary<string, object>)Json.DeserializeObject(state.Snapshot(12, 34)); }
    private static object[] Requests(BridgeState state) { return (object[])Snapshot(state)["requests"]; }
    private static string Request(string id, string kind, string thread, string turn)
    { return "{\"id\":" + id + ",\"method\":\"" + kind + "\",\"params\":{\"threadId\":\"" + thread + "\",\"turnId\":\"" + turn + "\",\"itemId\":\"i1\",\"command\":\"PRIVATE-COMMAND\",\"questions\":[\"PRIVATE-QUESTION\"]}}"; }

    private sealed class ImmediateReplyStream : MemoryStream
    {
        private readonly Action reply;
        internal ImmediateReplyStream(Action reply) { this.reply = reply; }
        public override void Write(byte[] buffer, int offset, int count)
        { base.Write(buffer, offset, count); reply(); }
    }

    private static string Extension(string root, string version, string publisher)
    {
        string directory = Path.Combine(root, "openai.chatgpt-" + version + "-win32-x64");
        string cli = Path.Combine(directory, "bin", "windows-x86_64", "codex.exe");
        Directory.CreateDirectory(Path.GetDirectoryName(cli));
        File.WriteAllText(Path.Combine(directory, "package.json"),
            Json.Serialize(new { publisher = publisher, name = "chatgpt", version = version }));
        File.WriteAllText(cli, "fixture only; never executed");
        return cli;
    }

    private static string Registration(string cli)
    {
        string directory = Path.GetDirectoryName(Path.GetDirectoryName(Path.GetDirectoryName(cli)));
        return Json.Serialize(new { identifier = new { id = "openai.chatgpt" }, relativeLocation = Path.GetFileName(directory) });
    }

    private static void ResolverFails(string cli, string manifest, string reason)
    {
        bool threw = false;
        try { ExtensionCliResolver.Resolve(cli, manifest); } catch (BridgeConfigurationException) { threw = true; }
        Check(threw, reason);
    }

    private static void ExtensionUpdates()
    {
        string root = Path.Combine(Path.GetTempPath(), "bridge-upgrade-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            string old = Extension(root, "26.1201.41126", "openai");
            string next = Extension(root, "26.1202.41127", "openai");
            string decoy = Extension(root, "99.0.0", "not-openai");
            string manifest = Path.Combine(root, "extensions.json");
            File.WriteAllText(manifest, "[" + Registration(old) + "]");
            Check(ExtensionCliResolver.Resolve(old, null) == old, "Unregistered newer version displaced the active extension");
            File.WriteAllText(manifest, "[" + Registration(next) + "]");
            Check(ExtensionCliResolver.Resolve(old, null) == next, "Registered upgrade not selected while old files remain");
            string profile = Path.Combine(root, "profile-extensions.json");
            File.WriteAllText(profile, "[" + Registration(old) + "]");
            Check(ExtensionCliResolver.Resolve(old, profile) == old, "Explicit profile registry ignored");
            File.WriteAllText(manifest, "[" + Registration(old) + "," + Registration(next) + "]");
            ResolverFails(old, null, "Multiple active registrations must not be guessed");
            File.WriteAllText(manifest, "[]");
            ResolverFails(old, null, "Ambiguous directory fallback must not guess");
            string oldDirectory = Path.GetDirectoryName(Path.GetDirectoryName(Path.GetDirectoryName(old)));
            File.WriteAllText(Path.Combine(root, ".obsolete"), Json.Serialize(new Dictionary<string, object> { { Path.GetFileName(oldDirectory), true } }));
            Check(ExtensionCliResolver.Resolve(old, null) == next, "Obsolete version was selected during fallback");
            Directory.Delete(oldDirectory, true);
            Check(ExtensionCliResolver.Resolve(old, null) == next, "Missing old version was not recovered from the unique valid candidate");
            File.WriteAllText(manifest, "[" + Registration(decoy) + "]");
            ResolverFails(old, null, "Incorrect registered publisher must not silently select another version");
            File.WriteAllText(manifest, "[" + Registration(old) + "]");
            Check(ExtensionCliResolver.Resolve(old, null) == next, "Stale missing registration prevented unique verified recovery");
            File.WriteAllText(manifest, "[{\"identifier\":{\"id\":\"openai.chatgpt\"},\"relativeLocation\":\"..\"}]");
            // Invalid traversal never becomes a candidate; the one validated local candidate remains.
            Check(ExtensionCliResolver.Resolve(old, null) == next, "Unsafe relative path affected local selection");
            string custom = Path.Combine(root, "custom", "codex.exe");
            Check(ExtensionCliResolver.Resolve(custom, null) == custom, "Custom CLI path was rewritten");
            File.WriteAllText(manifest, "{");
            ResolverFails(old, null, "Corrupt registry should fail safely");
        }
        finally { Directory.Delete(root, true); }
    }

    private static void Protocol()
    {
        var flagged = new BridgeState();
        flagged.ObserveServer("{\"method\":\"turn/started\",\"params\":{\"threadId\":\"solo\",\"turn\":{\"id\":\"v\"}}}");
        string flagMessage = "{\"method\":\"thread/status/changed\",\"params\":{\"threadId\":\"solo\",\"status\":{\"type\":\"active\",\"activeFlags\":[\"waitingOnApproval\"]}}}";
        var flagObserver = new LineObserver(flagged.ObserveServer, flagged.MarkIncomplete);
        byte[] oversizedRequest = Encoding.UTF8.GetBytes(Request("17", "item/fileChange/requestApproval", "solo", "v")
            .Replace("PRIVATE-COMMAND", new string('x', 70000)) + "\n" + flagMessage + "\n");
        flagObserver.Push(oversizedRequest, 0, oversizedRequest.Length);
        var flaggedThread = (Dictionary<string, object>)((object[])Snapshot(flagged)["threads"])[0];
        Check(Requests(flagged).Length == 0 && (bool)Snapshot(flagged)["incomplete"] &&
            flaggedThread.ContainsKey("attentionKind") && (string)flaggedThread["attentionKind"] == "approval",
            "Single-task approval status was lost when the request frame exceeded the observation limit");
        string flagTime = (string)flaggedThread["observedUtc"];
        int flagSignals = 0; flagged.Changed = delegate { flagSignals++; };
        flagged.ObserveServer(flagMessage);
        Check(flagSignals == 0 && (string)((Dictionary<string, object>)((object[])Snapshot(flagged)["threads"])[0])["observedUtc"] == flagTime,
            "Repeated flags refreshed their observation time or republished an unchanged snapshot");
        flagged.ObserveServer(Request("18", "item/fileChange/requestApproval", "solo", "v"));
        flagged.ObserveServer("{\"method\":\"thread/status/changed\",\"params\":{\"threadId\":\"solo\",\"status\":{\"type\":\"active\",\"activeFlags\":[]}}}");
        Check((string)((Dictionary<string, object>)((object[])Snapshot(flagged)["threads"])[0])["attentionKind"] == "" && Requests(flagged).Length == 1,
            "Clearing a runtime flag either left stale attention or cleared an exact pending request");
        flagged.ObserveClient("{\"id\":18,\"result\":{}}");
        flagged.ObserveServer(flagMessage.Replace("waitingOnApproval", "waitingOnUserInput"));
        Check((string)((Dictionary<string, object>)((object[])Snapshot(flagged)["threads"])[0])["attentionKind"] == "input",
            "Runtime user-input flag was not observed");
        flagged.ObserveServer("{\"method\":\"turn/completed\",\"params\":{\"threadId\":\"solo\",\"turn\":{\"id\":\"old\"}}}");
        Check((string)((Dictionary<string, object>)((object[])Snapshot(flagged)["threads"])[0])["attentionKind"] == "input",
            "An older turn completion cleared current runtime attention");
        flagged.ObserveServer("{\"method\":\"turn/completed\",\"params\":{\"threadId\":\"solo\",\"turn\":{\"id\":\"v\"}}}");
        Check((string)((Dictionary<string, object>)((object[])Snapshot(flagged)["threads"])[0])["attentionKind"] == "",
            "Matching turn completion retained runtime attention");
        var state = new BridgeState();
        int signals = 0;
        state.Changed = delegate { signals++; };
        state.ObserveServer(Request("1", "item/commandExecution/requestApproval", "t", "a"));
        string originalObserved = (string)((Dictionary<string, object>)Requests(state)[0])["observedUtc"];
        Thread.Sleep(2);
        state.ObserveServer(Request("\"1\"", "item/tool/requestUserInput", "t", "a"));
        Check(Requests(state).Length == 2, "String and numeric request IDs were merged");
        int beforeReplay = signals;
        state.ObserveServer(Request("1", "item/commandExecution/requestApproval", "t", "a"));
        Check(Requests(state).Length == 2, "Repeated request was duplicated");
        Check(signals == beforeReplay, "Identical request caused redundant snapshot publication");
        Dictionary<string, object> replay = Requests(state).Cast<Dictionary<string, object>>().First(r => (string)r["id"] == "n:1");
        Check((string)replay["observedUtc"] == originalObserved, "Replay refreshed the original request timestamp");
        state.ObserveServer("{\"method\":\"turn/started\",\"params\":{\"threadId\":\"other\",\"turn\":{\"id\":\"other-turn\"}}}");
        replay = Requests(state).Cast<Dictionary<string, object>>().First(r => (string)r["id"] == "n:1");
        Check((string)replay["observedUtc"] == originalObserved, "Unrelated activity refreshed an old request timestamp");
        state.ObserveClient("{\"id\":1,\"method\":\"thread/read\",\"params\":{}}");
        Check(Requests(state).Length == 2, "Client request confused with approval response");
        state.ObserveClient("{\"id\":1,\"result\":{\"decision\":\"accept\"}}");
        Check(Requests(state).Length == 1 && (string)((Dictionary<string, object>)Requests(state)[0])["id"] == "s:1", "Response cleared wrong pending request");
        state.ObserveServer("{\"method\":\"thread/status/changed\",\"params\":{\"threadId\":\"t\",\"status\":{\"type\":\"active\",\"activeFlags\":[]}}}");
        Check(Requests(state).Length == 1, "Running state cleared a nonblocking input question");
        state.ObserveServer("{\"method\":\"serverRequest/resolved\",\"params\":{\"threadId\":\"t\",\"requestId\":\"1\"}}");
        Check(Requests(state).Length == 0, "Resolved event did not clear matching string ID");
        foreach (string method in new[] { "item/fileChange/requestApproval", "item/permissions/requestApproval", "mcpServer/elicitation/request", "tool/requestUserInput" })
        {
            state.ObserveServer(Request("2", method, "t", "b"));
            Check(Requests(state).Length == 1, "Supported pending method missing: " + method);
            state.ObserveClient("{\"id\":2,\"error\":{\"code\":-1}}");
            Check(Requests(state).Length == 0, "Error response did not resolve the request");
        }
        state.ObserveServer(Request("3", "item/tool/requestUserInput", "t", "new"));
        state.ObserveServer("{\"method\":\"turn/completed\",\"params\":{\"threadId\":\"t\",\"turn\":{\"id\":\"old\"}}}");
        Check(Requests(state).Length == 1, "Old turn completion cleared newer request");
        var tracked = ((object[])Snapshot(state)["threads"]).Cast<Dictionary<string, object>>().First(t => (string)t["threadId"] == "t");
        Check((string)tracked["turnId"] == "new" && (string)tracked["status"] == "running", "Late completion regressed current turn state");
        state.ObserveServer("{\"method\":\"turn/completed\",\"params\":{\"threadId\":\"t\",\"turn\":{\"id\":\"new\"}}}");
        Check(Requests(state).Length == 0, "Turn completion left a matching request");
        state.ObserveServer(Request("4", "item/tool/requestUserInput", "x", ""));
        state.ObserveServer("{\"method\":\"turn/completed\",\"params\":{\"threadId\":\"x\",\"turn\":{\"id\":\"different\"}}}");
        Check(Requests(state).Length == 1, "Unknown-turn request was cleared by unrelated completion");
        state.ObserveServer("{\"method\":\"thread/closed\",\"params\":{\"threadId\":\"x\"}}");
        Check(Requests(state).Length == 0, "Closed thread left a pending request");
        string privateSnapshot = state.Snapshot(12, 34);
        Check(!privateSnapshot.Contains("PRIVATE-") && !privateSnapshot.Contains("questions") && !privateSnapshot.Contains("command\""), "Protocol contents leaked into snapshot");
        state.ObserveServer(Request("5", "unknown/requestApproval", "t", "z"));
        Check(Requests(state).Length == 0, "Unknown method created a guessed request");
        for (int index = 0; index < 100; index++) state.ObserveServer(Request(index.ToString(), "item/tool/requestUserInput", "t" + index, "v"));
        Check(Requests(state).Length == 64 && ((object[])Snapshot(state)["threads"]).Length == 32, "Tracking limits exceeded");
        Check((bool)Snapshot(state)["incomplete"], "Overflow did not mark snapshot incomplete");
        Check(Encoding.UTF8.GetByteCount(state.Snapshot(12, 34)) <= 65536, "Snapshot size bound exceeded");
        var huge = new BridgeState();
        huge.ObserveServer(Request("\"" + new string('a', 159) + "\"", "item/tool/requestUserInput", "t", "v"));
        Check(Requests(huge).Length == 0 && (bool)Snapshot(huge)["incomplete"], "Oversized ID was tracked or allowed false completeness");
        var blocking = new BridgeState();
        blocking.ObserveServer("{\"id\":7,\"method\":\"item/tool/requestUserInput\",\"params\":{\"threadId\":\"t\",\"turnId\":\"v\",\"isBlocking\":false}}");
        Check(Object.Equals(((Dictionary<string, object>)Requests(blocking)[0])["isBlocking"], false), "Wire blocking flag was changed");
        Check(BridgeState.RequestId(Int64.MaxValue) == "n:9223372036854775807", "64-bit request ID lost precision");
        var network = new BridgeState();
        network.ObserveServer("{\"id\":8,\"method\":\"item/commandExecution/requestApproval\",\"params\":{\"threadId\":\"t\",\"turnId\":\"v\",\"networkApprovalContext\":{\"host\":\"PRIVATE-HOST\"}}}");
        Check((string)((Dictionary<string, object>)Requests(network)[0])["kind"] == "permissions", "Network approval presented as shell command");
        Check(!network.Snapshot(12, 34).Contains("PRIVATE-HOST"), "Network host leaked into snapshot");
        var immediate = new BridgeState();
        byte[] immediateBytes = Encoding.UTF8.GetBytes(Request("12", "item/tool/requestUserInput", "instant", "v") + "\n");
        using (var input = new MemoryStream(immediateBytes))
        using (var output = new ImmediateReplyStream(delegate { immediate.ObserveClient("{\"id\":12,\"result\":{}}"); }))
        {
            Program.Pump(input, output, new LineObserver(immediate.ObserveServer, immediate.MarkIncomplete));
            Check(Requests(immediate).Length == 0, "Immediate response overtook request observation and left stale attention");
            Check(output.ToArray().SequenceEqual(immediateBytes), "Causal observation changed forwarded bytes");
        }
        var partial = new BridgeState();
        var observer = new LineObserver(partial.ObserveServer, partial.MarkIncomplete);
        Check(observer.BufferCapacity == 4096, "Idle line reader reserves a large buffer");
        byte[] longFrame = Encoding.UTF8.GetBytes(new string(' ', 32768) + "{}\n");
        observer.Push(longFrame, 0, longFrame.Length);
        Check(observer.BufferCapacity == 4096, "Long frame permanently increased retained buffer");
        int stableSignals = 0;
        var stable = new BridgeState();
        stable.Changed = delegate { stableSignals++; };
        const string status = "{\"method\":\"thread/status/changed\",\"params\":{\"threadId\":\"stable\",\"status\":{\"type\":\"active\"}}}";
        for (int i = 0; i < 100; i++) stable.ObserveServer(status);
        Check(stableSignals == 1, "Identical thread statuses republished snapshots");
        byte[] fragmented = Encoding.UTF8.GetBytes(Request("13", "item/fileChange/requestApproval", "partial", "v").Replace("PRIVATE-COMMAND", "中文命令"));
        for (int index = 0; index < fragmented.Length; index++) observer.Push(fragmented, index, 1);
        Check(Requests(partial).Length == 0, "Unterminated JSONL bytes were mistaken for a complete request");
        observer.Push(new byte[] { 10 }, 0, 1);
        Check(Requests(partial).Length == 1 && !(bool)Snapshot(partial)["incomplete"], "Fragmented UTF-8 request did not assemble after its newline");
        using (var input = new MemoryStream(fragmented))
        using (var output = new MemoryStream())
        {
            Program.Pump(input, output, null);
            Check(output.ToArray().SequenceEqual(fragmented), "Final non-newline protocol bytes were not forwarded exactly");
        }
    }

    private static void BytesAndFailure(string directory)
    {
        var state = new BridgeState();
        byte[] prefix = Encoding.UTF8.GetBytes(Request("9", "item/tool/requestUserInput", "t", "v") + "\r\n");
        byte[] oversized = Encoding.UTF8.GetBytes(new string('x', 200000) + "\n");
        byte[] suffix = Encoding.UTF8.GetBytes("{\"method\":\"serverRequest/resolved\",\"params\":{\"threadId\":\"t\",\"requestId\":9}}\n");
        byte[] original = prefix.Concat(oversized).Concat(new byte[] { 255, 254, 10 }).Concat(suffix).ToArray();
        using (var input = new MemoryStream(original))
        using (var output = new MemoryStream())
        {
            Program.Pump(input, output, new LineObserver(state.ObserveServer, state.MarkIncomplete));
            Check(original.SequenceEqual(output.ToArray()), "Observation changed protocol bytes");
        }
        Check(Requests(state).Length == 0 && (bool)Snapshot(state)["incomplete"], "Oversized/malformed line broke following message parsing");
        string unavailable = Path.Combine(directory, "not-a-directory"); File.WriteAllText(unavailable, "fixture");
        using (var publisher = new SnapshotPublisher(state, unavailable))
        { state.Changed = publisher.Signal; publisher.Start(); state.ObserveServer(Request("11", "item/tool/requestUserInput", "t", "v")); }
        Check(File.ReadAllText(unavailable) == "fixture", "Unavailable snapshot storage modified unrelated file");
        string healthy = Path.Combine(directory, "published");
        var live = new BridgeState();
        string published;
        using (Process self = Process.GetCurrentProcess())
            published = Path.Combine(healthy, self.Id + "-" + self.StartTime.ToUniversalTime().Ticks + ".json");
        using (var publisher = new SnapshotPublisher(live, healthy))
        {
            live.Changed = publisher.Signal; publisher.Start();
            live.ObserveServer(Request("21", "item/tool/requestUserInput", "t", "v"));
            Check(WaitSnapshot(published, 1), "Atomic pending snapshot was not published");
            string blockedTemp = Path.ChangeExtension(published, ".tmp");
            Directory.CreateDirectory(blockedTemp);
            try
            {
                live.ObserveClient("{\"id\":21,\"result\":{}}");
                var failureWait = Stopwatch.StartNew();
                while (publisher.WriteFailures == 0 && failureWait.ElapsedMilliseconds < 3000) Thread.Sleep(10);
                Check(publisher.WriteFailures > 0, "Fixture did not cause a real snapshot write failure");
                Check(WaitSnapshot(published, 1), "Transient write failure removed the last valid pending snapshot");
            }
            finally { Directory.Delete(blockedTemp); }
            // No new signal: a single sharing failure after the last response
            // must not leave the earlier approval reminder stuck indefinitely.
            Check(WaitSnapshot(published, 0), "Resolved snapshot was not retried after storage recovered");
        }
        Check(!File.Exists(published), "Snapshot publisher did not remove its own file on exit");
        Check(Program.QuoteArgument("") == "\"\"", "Empty Windows argument lost");
        Check(Program.QuoteArgument("a\\") == "\"a\\\\\"", "Trailing Windows backslash not doubled");
        Check(Program.QuoteArgument("a\"b") == "\"a\\\"b\"", "Windows quote not escaped");
    }

    private static bool WaitSnapshot(string path, int count)
    {
        var timer = Stopwatch.StartNew();
        while (timer.ElapsedMilliseconds < 3000)
        {
            try
            {
                using (var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var reader = new StreamReader(input, Encoding.UTF8))
                {
                    var snapshot = (Dictionary<string, object>)Json.DeserializeObject(reader.ReadToEnd());
                    if (((object[])snapshot["requests"]).Length == count) return true;
                }
            }
            catch (IOException) { }
            Thread.Sleep(10);
        }
        return false;
    }

    private static Process Start(string bridge, string fixture, string[] args)
    {
        var start = new ProcessStartInfo(bridge, Program.JoinArguments(args));
        start.UseShellExecute = false; start.CreateNoWindow = true;
        start.RedirectStandardInput = start.RedirectStandardOutput = start.RedirectStandardError = true;
        start.StandardOutputEncoding = start.StandardErrorEncoding = new UTF8Encoding(false);
        start.EnvironmentVariables["CODEX_MONITOR_REAL_CLI"] = fixture;
        start.EnvironmentVariables.Remove("CODEX_MONITOR_BRIDGE_CHILD");
        // The test driver must not add a preamble of its own before the bytes
        // under test. This setter also works with no attached Windows console.
        Console.InputEncoding = new UnicodeEncoding(false, false);
        return Process.Start(start);
    }

    private sealed class Capture : IDisposable
    {
        internal readonly MemoryStream Bytes = new MemoryStream();
        internal Exception Error;
        private readonly Thread reader;
        internal Capture(Stream source)
        {
            reader = new Thread(delegate()
            {
                try { source.CopyTo(Bytes); }
                catch (Exception error) { Error = error; }
            });
            reader.IsBackground = true;
            reader.Start();
        }
        internal bool Finish() { return reader.Join(3000) && Error == null; }
        public void Dispose() { Bytes.Dispose(); }
    }

    private static bool ExitWithin(Process process, int milliseconds)
    {
        bool exited = process.WaitForExit(milliseconds);
        if (!exited) Stop(process);
        return exited;
    }

    private static void Stop(Process process)
    {
        try { if (!process.HasExited) process.Kill(); } catch { }
        try { process.WaitForExit(2000); } catch { }
    }

    private static Process WaitFixtureProcess(string marker)
    {
        var timer = Stopwatch.StartNew();
        while (timer.ElapsedMilliseconds < 3000)
        {
            try
            {
                int id;
                if (File.Exists(marker) && int.TryParse(File.ReadAllText(marker), out id))
                    return Process.GetProcessById(id);
            }
            catch (IOException) { }
            Thread.Sleep(10);
        }
        throw new Exception("Controlled child process did not publish its PID marker.");
    }

    private static void CheckBytes(byte[] actual, byte[] expected, string scenario)
    {
        int first = 0;
        while (first < actual.Length && first < expected.Length && actual[first] == expected[first]) first++;
        Check(first == actual.Length && first == expected.Length,
            scenario + " changed bytes (expected " + expected.Length + ", actual " + actual.Length +
            ", first difference " + first + ").");
    }

    private static string FixtureFailure(Capture capture)
    {
        if (capture.Error != null) return capture.Error.GetType().Name;
        // Only the controlled fixture is used here, never a real Codex process.
        // Skip its known synthetic stderr prefix and cap any failure diagnostic.
        byte[] bytes = capture.Bytes.ToArray();
        int offset = 0;
        while (offset < bytes.Length && bytes[offset] == 90) offset++;
        return offset == bytes.Length ? "none" : Encoding.UTF8.GetString(bytes, offset,
            Math.Min(512, bytes.Length - offset)).Replace("\r", " ").Replace("\n", " ");
    }

    private static void RawBytes(string bridge, string fixture, string[] args, string scenario)
    {
        Console.WriteLine("Checking " + scenario + " concurrent native pipes.");
        using (Process process = Start(bridge, fixture, args))
        using (var output = new Capture(process.StandardOutput.BaseStream))
        using (var error = new Capture(process.StandardError.BaseStream))
        {
            string name = process.Id + "-" + process.StartTime.ToUniversalTime().Ticks + ".json";
            // Real input BOM bytes are data and must survive exactly; the relay
            // must prevent its own writer preamble, never strip input bytes.
            byte[] input = new byte[] { 239, 187, 191, 255, 254 }.Concat(
                Enumerable.Range(0, 300000).Select(i => (byte)(i % 256))).ToArray();
            Exception writeError = null;
            var stdin = new Thread(delegate()
            {
                try { process.StandardInput.BaseStream.Write(input, 0, input.Length); process.StandardInput.Close(); }
                catch (Exception failed) { writeError = failed; }
            });
            stdin.IsBackground = true; stdin.Start();
            Check(ExitWithin(process, 15000), scenario + " simultaneous stdin/stdout/stderr deadlocked");
            bool inputFinished = stdin.Join(3000);
            bool outputFinished = output.Finish();
            bool errorFinished = error.Finish();
            string detail = " (exit " + process.ExitCode + ", stdout bytes " + output.Bytes.Length +
                ", stderr bytes " + error.Bytes.Length + ", fixture diagnostic: " + FixtureFailure(error) + ").";
            Check(inputFinished, scenario + " stdin writer did not finish" + detail);
            Check(writeError == null, scenario + " stdin write failed: " +
                (writeError == null ? "none" : writeError.GetType().Name) + detail);
            Check(outputFinished, scenario + " stdout did not drain: " +
                (output.Error == null ? "timeout" : output.Error.GetType().Name) + detail);
            Check(errorFinished, scenario + " stderr did not drain" + detail);
            Check(process.ExitCode == 23, scenario + " changed nonzero child exit code" + detail);
            CheckBytes(output.Bytes.ToArray(), Enumerable.Repeat((byte)65, 200000).Concat(input).ToArray(), scenario + " raw stdout");
            CheckBytes(error.Bytes.ToArray(), Enumerable.Repeat((byte)90, 200000).ToArray(), scenario + " raw stderr");
            string path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CodexRateMonitor", "bridge", name);
            Check(!File.Exists(path), "Bridge exit left its status snapshot");
        }
    }

    private static void EndToEnd(string bridge, string fixture)
    {
        string[] values = { "", "space path", "C:\\last\\", "quote\"slash\\", "中文参数" };
        using (Process process = Start(bridge, fixture, new[] { "--fixture-args" }.Concat(values).ToArray()))
        using (var output = new Capture(process.StandardOutput.BaseStream))
        using (var error = new Capture(process.StandardError.BaseStream))
        {
            Check(ExitWithin(process, 10000) && process.ExitCode == 17, "Child exit code was not preserved");
            Check(output.Finish() & error.Finish(), "Argument fixture output did not drain");
            string result = Encoding.UTF8.GetString(output.Bytes.ToArray());
            Check(error.Bytes.Length == 0 && Json.Deserialize<string[]>(result).SequenceEqual(values), "Child argv or stdout changed");
        }
        RawBytes(bridge, fixture, new[] { "--fixture-bytes", "app-server" }, "Native relay");
        // A GUI-subsystem entry point has no console attachment. CreateNoWindow
        // alone can retain an invisible console for a console-subsystem program.
        // Keep all redirected pipe handles intact and exercise the production
        // entry point after selecting a BOM-bearing managed input encoding.
        string headless = Path.Combine(Path.GetDirectoryName(typeof(BridgeRegression).Assembly.Location),
            "BridgeHeadlessRegression.exe");
        RawBytes(headless, fixture,
            new[] { "--regression-bom-relay", "--fixture-bytes", "app-server" }, "Headless BOM relay");
        string marker = Path.Combine(Path.GetDirectoryName(typeof(BridgeRegression).Assembly.Location),
            "broken-consumer-" + Guid.NewGuid().ToString("N") + ".pid");
        try
        {
            using (Process process = Start(bridge, fixture,
                new[] { "--fixture-bytes", "app-server", "--fixture-pid-file", marker }))
            {
                try
                {
                    using (Process child = WaitFixtureProcess(marker))
                    {
                        var blockedInput = new Thread(delegate()
                        {
                            try
                            {
                                byte[] bytes = new byte[300000];
                                process.StandardInput.BaseStream.Write(bytes, 0, bytes.Length);
                            }
                            catch (IOException) { }
                            catch (ObjectDisposedException) { }
                        });
                        blockedInput.IsBackground = true; blockedInput.Start();
                        try
                        {
                            // Keep stdin busy/open and stderr unread while
                            // dropping stdout. Both processes must exit before
                            // stderr drains, even when another pipe is blocked.
                            process.StandardOutput.Close();
                            bool exited = ExitWithin(process, 10000);
                            bool childExited = child.WaitForExit(3000);
                            using (var error = new Capture(process.StandardError.BaseStream))
                            {
                                bool drained = error.Finish();
                                Check(exited, "Broken stdout consumer left the bridge waiting forever");
                                Check(childExited, "Broken stdout consumer left the child waiting forever");
                                Check(drained, "Broken stdout consumer left stderr blocked");
                                Check(blockedInput.Join(3000), "Broken stdout consumer left stdin blocked");
                            }
                        }
                        finally { Stop(child); }
                    }
                }
                finally { Stop(process); }
            }
        }
        finally { if (File.Exists(marker)) File.Delete(marker); }
        using (Process process = Start(bridge, bridge, new[] { "app-server" }))
        using (var output = new Capture(process.StandardOutput.BaseStream))
        using (var error = new Capture(process.StandardError.BaseStream))
        {
            Check(ExitWithin(process, 5000) && process.ExitCode == 2, "Recursive executable was not rejected cleanly");
            Check(output.Finish() & error.Finish(), "Recursive rejection pipes did not close");
            Check(output.Bytes.Length == 0, "Recursive rejection polluted protocol stdout");
        }
        using (Process process = Start(bridge, fixture, new[] { "--fixture-approval", "app-server" }))
        using (var output = new Capture(process.StandardOutput.BaseStream))
        using (var error = new Capture(process.StandardError.BaseStream))
        {
            string name = process.Id + "-" + process.StartTime.ToUniversalTime().Ticks + ".json";
            string path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CodexRateMonitor", "bridge", name);
            try
            {
                Check(WaitSnapshot(path, 1), "Native relay did not publish the actual pending approval");
                process.Refresh();
                Console.WriteLine("INFO bridge waiting-state working set: " + process.WorkingSet64 / 1024 +
                    " KiB; private bytes: " + process.PrivateMemorySize64 / 1024 + " KiB (synthetic fixture, not a desktop baseline).");
                byte[] answer = Encoding.UTF8.GetBytes("{\"id\":\"live:1\",\"result\":{\"decision\":\"accept\"}}\n");
                process.StandardInput.BaseStream.Write(answer, 0, answer.Length); process.StandardInput.BaseStream.Flush();
                Check(WaitSnapshot(path, 0), "Native relay did not resolve the approval after the exact reply");
                process.StandardInput.Close();
                Check(ExitWithin(process, 10000) && process.ExitCode == 31, "Native approval fixture did not exit cleanly");
                Check(output.Finish() & error.Finish(), "Native approval fixture output did not drain");
                string expected = "{\"id\":\"live:1\",\"method\":\"item/commandExecution/requestApproval\",\"params\":{\"threadId\":\"native-thread\",\"turnId\":\"native-turn\",\"itemId\":\"native-item\",\"reason\":\"测试审批\"}}\n" +
                    "{\"method\":\"serverRequest/resolved\",\"params\":{\"threadId\":\"native-thread\",\"requestId\":\"live:1\"}}\n";
                Check(error.Bytes.Length == 0 && output.Bytes.ToArray().SequenceEqual(Encoding.UTF8.GetBytes(expected)), "Native approval protocol bytes were modified");
                Check(!File.Exists(path), "Native approval fixture left its status file");
            }
            finally { Stop(process); }
        }
    }

    [STAThread] private static int Main(string[] args)
    {
        try
        {
            if (args.Length > 0 && args[0] == "--regression-bom-relay")
            {
                Check(GetConsoleCP() == 0, "BOM relay fixture unexpectedly has an attached console");
                Console.InputEncoding = new UnicodeEncoding(false, true);
                Check(Console.InputEncoding.GetPreamble().Length == 2, "BOM relay precondition failed");
                int result = Program.Main(args.Skip(1).ToArray());
                Check(GetConsoleCP() == 0, "Relay changed the native console attachment");
                return result;
            }
            ExtensionUpdates(); Protocol(); BytesAndFailure(Path.GetDirectoryName(typeof(BridgeRegression).Assembly.Location));
            if (args.Length > 1) EndToEnd(args[0], args[1]);
            Console.WriteLine("PASS " + checks + " bridge assertions: true request lifecycles, bounded/private snapshots, raw bytes, failures" + (args.Length > 1 ? ", native argv/exit/concurrent pipes." : " (native process checks deferred to Windows)."));
            return 0;
        }
        catch (Exception error) { Console.Error.WriteLine("FAIL " + error); return 1; }
    }
}
'@ | Set-Content -LiteralPath $testSource -Encoding UTF8
@'
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
internal static class BridgeFixture
{
    private static int Main(string[] args)
    {
        int marker = Array.IndexOf(args, "--fixture-pid-file");
        if (marker >= 0 && marker + 1 < args.Length)
            File.WriteAllText(args[marker + 1], Process.GetCurrentProcess().Id.ToString());
        if (args[0] == "--fixture-args")
        {
            byte[] bytes = new UTF8Encoding(false).GetBytes(new JavaScriptSerializer().Serialize(args.Skip(1).ToArray()));
            Console.OpenStandardOutput().Write(bytes, 0, bytes.Length);
            return 17;
        }
        if (args[0] == "--fixture-approval")
        {
            Stream approvalOutput = Console.OpenStandardOutput();
            byte[] request = Encoding.UTF8.GetBytes("{\"id\":\"live:1\",\"method\":\"item/commandExecution/requestApproval\",\"params\":{\"threadId\":\"native-thread\",\"turnId\":\"native-turn\",\"itemId\":\"native-item\",\"reason\":\"测试审批\"}}\n");
            approvalOutput.Write(request, 0, request.Length); approvalOutput.Flush();
            if (Console.ReadLine() != "{\"id\":\"live:1\",\"result\":{\"decision\":\"accept\"}}") return 32;
            byte[] resolved = Encoding.UTF8.GetBytes("{\"method\":\"serverRequest/resolved\",\"params\":{\"threadId\":\"native-thread\",\"requestId\":\"live:1\"}}\n");
            approvalOutput.Write(resolved, 0, resolved.Length); approvalOutput.Flush();
            Console.In.ReadToEnd();
            return 31;
        }
        var stderr = new Thread(delegate() { byte[] bytes = Enumerable.Repeat((byte)90, 200000).ToArray(); Console.OpenStandardError().Write(bytes, 0, bytes.Length); }); stderr.Start();
        Stream output = Console.OpenStandardOutput(); byte[] prefix = Enumerable.Repeat((byte)65, 200000).ToArray(); output.Write(prefix, 0, prefix.Length); output.Flush();
        Console.OpenStandardInput().CopyTo(output); output.Flush(); stderr.Join(); return 23;
    }
}
'@ | Set-Content -LiteralPath $fixtureSource -Encoding UTF8

if ([string]::IsNullOrWhiteSpace($CompilerPath)) {
    if (-not $env:WINDIR) { throw 'Specify CompilerPath and RuntimePath for a portable pure test run.' }
    $CompilerPath = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
$testArgs = @('/nologo', '/target:exe', '/main:BridgeRegression', "/out:$testExe", '/reference:System.Core.dll', '/reference:System.Web.Extensions.dll', (Join-Path $repoRoot 'src\CodexStatusBridge.cs'), $testSource)
if ($RuntimePath) { & $RuntimePath $CompilerPath '-sdk:4.8' @testArgs } else { & $CompilerPath @testArgs }
if ($LASTEXITCODE -ne 0) { throw 'Bridge regression compilation failed.' }
if (-not $PureOnly) {
    if (-not (Test-Path -LiteralPath $BridgePath)) { throw 'Build the bridge first.' }
    & $CompilerPath /nologo /target:exe "/out:$fixtureExe" /reference:System.Core.dll /reference:System.Web.Extensions.dll $fixtureSource
    if ($LASTEXITCODE -ne 0) { throw 'Bridge fixture compilation failed.' }
    & $CompilerPath /nologo /target:winexe /main:BridgeRegression "/out:$headlessTestExe" /reference:System.Core.dll /reference:System.Web.Extensions.dll (Join-Path $repoRoot 'src\CodexStatusBridge.cs') $testSource
    if ($LASTEXITCODE -ne 0) { throw 'Headless bridge regression compilation failed.' }
}
if ($RuntimePath) { & $RuntimePath $testExe } elseif ($PureOnly) { & $testExe } else { & $testExe $BridgePath $fixtureExe }
if ($LASTEXITCODE -ne 0) { throw 'Bridge regression failed.' }

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using Microsoft.Win32.SafeHandles;

namespace Bitssh.Windows {
    internal sealed class Backend : IDisposable {
        internal Uri Origin { get; private set; }
        internal string Token { get; private set; }
        internal string DataDir { get; private set; }
        internal bool HasExited { get { return process != null && process.HasExited; } }
        private readonly HttpClient http = new HttpClient(new HttpClientHandler { UseProxy = false, AllowAutoRedirect = false });
        private Process process;
        private SafeFileHandle job;
        private readonly string executable;

        internal Backend(string dataDir, string appDir) {
            DataDir = dataDir;
            executable = Path.Combine(appDir, "server", "bitssh-server.exe");
            http.Timeout = TimeSpan.FromSeconds(15);
        }

        internal static string Json(object value) { return new JavaScriptSerializer().Serialize(value); }

        internal async Task StartAsync() {
            string handshake = Path.Combine(DataDir, ".hs-" + Guid.NewGuid().ToString("N") + ".json");
            try {
                var start = new ProcessStartInfo(executable, "--server --handshake \"" + handshake + "\" --parent-pid " + Process.GetCurrentProcess().Id);
                start.UseShellExecute = false;
                start.CreateNoWindow = true;
                start.WorkingDirectory = Path.GetDirectoryName(executable);
                process = Process.Start(start);
                job = ChildJob.Attach(process);
                var clock = Stopwatch.StartNew();
                while (!File.Exists(handshake)) {
                    if (HasExited) throw new IOException("The bitssh backend exited before startup. See the backend log.");
                    if (clock.Elapsed.TotalSeconds > 30) throw new TimeoutException("No handshake from the bitssh backend.");
                    await Task.Delay(60);
                }
                var hs = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(File.ReadAllText(handshake));
                int port = Convert.ToInt32(hs["port"]);
                string token = (string)hs["token"];
                if (Convert.ToInt32(hs["pid"]) != process.Id || port < 1 || port > 65535 || !Regex.IsMatch(token, @"\A[A-Za-z0-9_-]{16,256}\z"))
                    throw new IOException("Invalid backend handshake.");
                Origin = new Uri("http://127.0.0.1:" + port + "/");
                Token = token;
                File.Delete(handshake);
                while (true) {
                    try { await RequestAsync("GET", "/api/ping"); break; }
                    catch (HttpRequestException) {
                        if (HasExited || clock.Elapsed.TotalSeconds > 35) throw;
                    }
                    await Task.Delay(90);
                }
            } finally { if (File.Exists(handshake)) File.Delete(handshake); }
        }

        internal async Task<string> RequestAsync(string method, string path, object body = null) {
            if (Origin == null || !(path.StartsWith("/api/", StringComparison.Ordinal) || path == "/internal/shutdown"))
                throw new ArgumentException("Not a backend API path.");
            var url = new Uri(Origin, path);
            if (url.Scheme != Origin.Scheme || url.Host != Origin.Host || url.Port != Origin.Port || url.UserInfo.Length != 0)
                throw new ArgumentException("Not the backend origin.");
            using (var req = new HttpRequestMessage(new HttpMethod(method), url)) {
                req.Headers.Add("X-Bitssh-Token", Token);
                if (body != null) req.Content = new StringContent(Json(body), Encoding.UTF8, "application/json");
                using (var res = await http.SendAsync(req).ConfigureAwait(false)) {
                    var text = await res.Content.ReadAsStringAsync().ConfigureAwait(false);
                    if (!res.IsSuccessStatusCode) throw new HttpRequestException("HTTP " + (int)res.StatusCode + ": " + text);
                    return text;
                }
            }
        }

        public void Dispose() {
            if (process != null) {
                try {
                    if (!process.HasExited && Origin != null) RequestAsync("POST", "/internal/shutdown").Wait(1800);
                } catch (Exception) { /* The backend may already have exited. */ }
                try { if (!process.WaitForExit(2500)) { process.Kill(); process.WaitForExit(1500); } }
                catch (InvalidOperationException) { }
                finally { if (job != null) job.Dispose(); process.Dispose(); process = null; }
            }
            http.Dispose();
        }
    }

    internal static class ChildJob {
        [StructLayout(LayoutKind.Sequential)] private struct Basic {
            public long processTime, jobTime; public uint flags; public UIntPtr min, max;
            public uint active; public UIntPtr affinity; public uint priority, scheduling;
        }
        [StructLayout(LayoutKind.Sequential)] private struct Extended {
            public Basic basic; public ulong r, w, o, rb, wb, ob;
            public UIntPtr procMem, jobMem, peakProc, peakJob;
        }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern SafeFileHandle CreateJobObject(IntPtr attrs, string name);
        [DllImport("kernel32.dll")] private static extern bool SetInformationJobObject(SafeFileHandle handle, int kind, ref Extended data, uint size);
        [DllImport("kernel32.dll")] private static extern bool AssignProcessToJobObject(SafeFileHandle job, IntPtr process);
        internal static SafeFileHandle Attach(Process process) {
            var handle = CreateJobObject(IntPtr.Zero, null);
            var limits = new Extended(); limits.basic.flags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            if (!handle.IsInvalid && SetInformationJobObject(handle, 9, ref limits, (uint)Marshal.SizeOf(typeof(Extended))) && AssignProcessToJobObject(handle, process.Handle)) return handle;
            handle.Dispose();
            return null; // --parent-pid remains active even in a restrictive parent job.
        }
    }
}

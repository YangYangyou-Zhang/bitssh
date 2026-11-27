using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32.SafeHandles;

namespace Bitssh.Windows {
    internal partial class ShellWindow : Form {
        private sealed class TransferItem {
            public string path { get; set; }
            public string name { get; set; }
            public bool dir { get; set; }
            public bool link { get; set; }
            public int mode { get; set; }
        }
        private sealed class TransferListing { public TransferItem[] entries { get; set; } }
        private sealed class TransferJob {
            public string id { get; set; }
            public string status { get; set; }
            public string error { get; set; }
        }
        private sealed class TransferContext {
            public string session { get; set; }
            public string remote { get; set; }
        }

        private static T TransferRead<T>(string json) where T : class {
            var result = new JavaScriptSerializer { MaxJsonLength = 32 * 1024 * 1024 }.Deserialize<T>(json);
            if (result == null) throw new InvalidDataException("Missing SFTP data.");
            return result;
        }
        private static string TransferApi(string sid) {
            Guid id;
            if (!Guid.TryParseExact(sid, "N", out id)) throw new InvalidDataException("Invalid SFTP session.");
            return "/api/sftp/" + sid;
        }
        private static string TransferRemoteDir(string path) {
            if (String.IsNullOrEmpty(path) || path[0] != '/' || path.IndexOf('\0') >= 0)
                throw new InvalidDataException("No absolute remote directory was selected.");
            foreach (string part in path.Split('/')) {
                if (part == "." || part == "..") throw new InvalidDataException("Invalid remote path.");
            }
            return path.TrimEnd('/'); // joining a leaf to the root still yields /leaf
        }
        private static void TransferLeaf(string name) {
            if (String.IsNullOrWhiteSpace(name) || name.Length > 255 || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
                name.EndsWith(".", StringComparison.Ordinal) || name.EndsWith(" ", StringComparison.Ordinal))
                throw new InvalidDataException("Cannot represent this filename on Windows: " + name);
            // DOS devices are special even with an extension; Win32 also recognizes the superscript digits.
            string stem = name.Split('.')[0].TrimEnd(' ').ToUpperInvariant();
            if (stem == "CON" || stem == "PRN" || stem == "AUX" || stem == "NUL" || stem == "CONIN$" ||
                stem == "CONOUT$" || stem == "CLOCK$" || (stem.Length == 4 && (stem.StartsWith("COM", StringComparison.Ordinal) ||
                stem.StartsWith("LPT", StringComparison.Ordinal)) && "0123456789\u00b9\u00b2\u00b3".IndexOf(stem[3]) >= 0))
                throw new InvalidDataException("Reserved Windows filename: " + name);
        }
        private static void TransferRegular(TransferItem item) {
            int kind = item.mode & 0xf000;
            if (item.link || (kind != 0 && kind != (item.dir ? 0x4000 : 0x8000)))
                throw new IOException("Links and special files are not transferred: " + item.name);
        }
        private static TransferItem[] TransferSelection(string json) {
            var rows = TransferRead<TransferItem[]>(json);
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var row in rows) {
                if (row == null) throw new InvalidDataException("Missing SFTP selection.");
                TransferLeaf(row.name);
                TransferRegular(row);
                TransferRemoteDir(row.path);
                if (row.path.Substring(row.path.LastIndexOf('/') + 1) != row.name || !names.Add(row.name))
                    throw new InvalidDataException("Mismatched or duplicate selected filename: " + row.name);
            }
            return rows;
        }
        private async Task<TransferItem[]> TransferListAsync(string api, string remote) {
            string json = await backend.RequestAsync("GET", api + "/list?path=" + Uri.EscapeDataString(remote)).ConfigureAwait(false);
            var rows = TransferRead<TransferListing>(json).entries;
            if (rows == null) throw new InvalidDataException("Incomplete SFTP directory listing.");
            return rows;
        }

        private bool TransferConfirm(string text) {
            return !IsDisposed && !Disposing && MessageBox.Show(this, text, "bitssh - SFTP", MessageBoxButtons.YesNo,
                MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) == DialogResult.Yes;
        }
        private void TransferError(Exception ex) {
            if (!IsDisposed && !Disposing) MessageBox.Show(this, ex.Message, "bitssh - SFTP", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        private async Task TransferRefreshAsync() {
            if (IsDisposed || Disposing || view.IsDisposed) return;
            try {
                if (view.CoreWebView2 != null) await view.CoreWebView2.ExecuteScriptAsync("window.__sftpRefresh && window.__sftpRefresh()");
            }
            catch (InvalidOperationException) { /* The owning WebView may already have closed. */ }
            catch (COMException) { }
        }
        private static string TransferNames(string[] names) {
            int n = Math.Min(5, names.Length);
            return String.Join("\n", names, 0, n) + (names.Length > n ? "\n... and " + (names.Length - n) + " others (" + names.Length + " total)" : "");
        }

        private async Task NativeDialogAsync(string path, NameValueCollection query) {
            try {
                string api = TransferApi(query["session"]);
                if (path == "/dialog/export") {
                    var items = TransferSelection(query["items"]);
                    if (items.Length == 0) return;
                    string destination;
                    using (var dialog = new FolderBrowserDialog { Description = "Export selected SFTP items to folder" }) {
                        if (dialog.ShowDialog(this) != DialogResult.OK) return;
                        destination = dialog.SelectedPath;
                    }
                    await TransferExportAsync(api, items, destination);
                } else if (path == "/dialog/pick-upload-files" || path == "/dialog/pick-upload-folder") {
                    string remote = TransferRemoteDir(query["remote"]);
                    string[] paths;
                    if (path == "/dialog/pick-upload-files") {
                        using (var dialog = new OpenFileDialog { Title = "Upload files", Multiselect = true, RestoreDirectory = true }) {
                            if (dialog.ShowDialog(this) != DialogResult.OK) return;
                            paths = dialog.FileNames;
                        }
                    } else {
                        using (var dialog = new FolderBrowserDialog { Description = "Upload folder", ShowNewFolderButton = false }) {
                            if (dialog.ShowDialog(this) != DialogResult.OK) return;
                            paths = new string[] { dialog.SelectedPath };
                        }
                    }
                    await TransferUploadAsync(api, remote, paths);
                } else { return; }
            } catch (Exception ex) { TransferError(ex); }
            await TransferRefreshAsync();
        }

        private async Task UploadDropAsync(string[] localPaths) {
            // The bridge belongs to this window. Never pick the first tab or use a stale global/per-profile cwd.
            string sid = dropSessionId, cwd = dropRemotePath;
            if (localPaths == null || localPaths.Length == 0 || String.IsNullOrEmpty(sid) || String.IsNullOrEmpty(cwd)) return;
            var paths = (string[])localPaths.Clone();
            try {
                // setContext has no unmount callback. Check the committed path (title, not the editable draft)
                // in the mounted SftpPanel so a drop after hiding the panel/tab switch cannot use its old binding.
                string json = await view.CoreWebView2.ExecuteScriptAsync(@"(() => {
                    const s = window.__store && window.__store.getState();
                    const t = s && s.tabs.find(x => x.id === s.activeId && x.protocol === 'ssh');
                    const p = document.querySelector('.sftp .remote input.path-input');
                    return t && p && window.__sftpRefresh ? {session:t.sessionId,remote:p.title} : null;
                })()");
                if (String.IsNullOrEmpty(json) || json == "null") return;
                var active = TransferRead<TransferContext>(json);
                if (sid != active.session || cwd != active.remote) return;
                await TransferUploadAsync(TransferApi(sid), TransferRemoteDir(cwd), paths);
            } catch (Exception ex) { TransferError(ex); }
            await TransferRefreshAsync();
        }

        private static string TransferAbsolute(string raw) {
            if (String.IsNullOrEmpty(raw)) throw new IOException("No local path was selected.");
            string path = raw.Replace('/', '\\');
            if (!(path.StartsWith(@"\\", StringComparison.Ordinal) || (path.Length >= 3 && path[1] == ':' && path[2] == '\\')) ||
                path.StartsWith(@"\\?\", StringComparison.Ordinal) || path.StartsWith(@"\\.\", StringComparison.Ordinal))
                throw new IOException("A normal absolute Windows path is required.");
            path = Path.GetFullPath(path);
            return path.Length > Path.GetPathRoot(path).Length ? path.TrimEnd('\\') : path;
        }
        private async Task TransferUploadAsync(string api, string remote, string[] paths) {
            var names = new string[paths.Length];
            var distinct = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < paths.Length; ++i) {
                paths[i] = TransferAbsolute(paths[i]);
                names[i] = Path.GetFileName(paths[i]);
                TransferLeaf(names[i]); // also rejects uploading an entire drive as an unnamed child
                if (!distinct.Add(names[i])) throw new IOException("Two upload sources have the same name: " + names[i]);
            }
            // Neither upload endpoint implements atomic no-clobber. A prior stat/list is not authorization to
            // truncate: explicitly confirm the selected names and possible replacements before starting a job.
            if (!TransferConfirm("Upload to " + (remote.Length == 0 ? "/" : remote) + "?\n\n" + TransferNames(names) +
                "\n\nExisting files of the same name at these destinations (including inside selected folders) may be replaced.")) return;
            await Task.Run(async delegate {
                var parent = await TransferListAsync(api, remote.Length == 0 ? "/" : remote);
                for (int i = 0; i < paths.Length; ++i) {
                    string target = remote + "/" + names[i];
                    bool dir = await TransferCheckUploadAsync(api, paths[i], target, parent, 0);
                    object body = dir ? (object)new { local_path = paths[i], remote_dir = target } : new { local_path = paths[i], path = target };
                    await TransferRunAsync(api + (dir ? "/upload-local" : "/upload"), body, null, CancellationToken.None);
                }
            });
        }
        private async Task<bool> TransferCheckUploadAsync(string api, string local, string remote, TransferItem[] listing, int depth) {
            if (depth > 128) throw new IOException("Folder nesting is too deep.");
            var attr = File.GetAttributes(local);
            if ((attr & FileAttributes.ReparsePoint) != 0) throw new IOException("Cannot upload a link or junction: " + local);
            bool dir = (attr & FileAttributes.Directory) != 0;
            string name = Path.GetFileName(local);
            TransferLeaf(name);
            bool exists = false;
            if (listing != null) foreach (var entry in listing) {
                if (!String.Equals(entry.name, name, StringComparison.OrdinalIgnoreCase)) continue;
                TransferRegular(entry);
                if (entry.dir != dir) throw new IOException("Remote file/folder type conflict: " + remote);
                exists = true;
            }
            if (dir) {
                var children = exists ? await TransferListAsync(api, remote) : null;
                foreach (string child in Directory.EnumerateFileSystemEntries(local))
                    await TransferCheckUploadAsync(api, child, remote + "/" + Path.GetFileName(child), children, depth + 1);
            }
            return dir;
        }

        // start() only queues a backend job. Never offer an incomplete file as CF_HDROP or infer success
        // from elapsed time. If the backend disappears mid-write, deliberately leave that one staging path.
        private async Task TransferRunAsync(string endpoint, object body, TransferOwned output, CancellationToken stop) {
            stop.ThrowIfCancellationRequested();
            if (output != null) output.Writing = true;
            string reply = await backend.RequestAsync("POST", endpoint, body).ConfigureAwait(false);
            string id = TransferRead<TransferJob>(reply).id;
            Guid parsed;
            if (!Guid.TryParseExact(id, "N", out parsed)) throw new IOException("No transfer ID returned.");
            bool cancelled = false;
            int failures = 0;
            while (true) {
                if (!cancelled && stop.IsCancellationRequested) {
                    cancelled = true;
                    try { await backend.RequestAsync("POST", "/api/transfers/" + id + "/cancel").ConfigureAwait(false); }
                    catch (Exception) { /* It may already have completed. Still check the terminal status. */ }
                }
                TransferJob[] jobs = null;
                try { jobs = TransferRead<TransferJob[]>(await backend.RequestAsync("GET", "/api/transfers").ConfigureAwait(false)); }
                catch (Exception) { if (++failures >= 3) throw; }
                if (jobs != null) {
                    failures = 0;
                    var job = Array.Find(jobs, delegate(TransferJob j) { return j != null && j.id == id; });
                    if (job == null) throw new IOException("The backend no longer knows this transfer.");
                    if (job.status == "done" || job.status == "failed" || job.status == "cancelled") {
                        if (output != null) output.Writing = false;
                        stop.ThrowIfCancellationRequested();
                        if (job.status != "done") throw new IOException(job.error ?? ("Transfer " + job.status + "."));
                        return;
                    }
                    if (job.status != "running") throw new IOException("Unknown transfer status.");
                }
                await Task.Delay(400).ConfigureAwait(false);
            }
        }
        private async Task TransferDownloadAsync(string api, TransferItem item, TransferStage stage, string parent, int depth, CancellationToken stop) {
            stop.ThrowIfCancellationRequested();
            if (depth > 128) throw new IOException("Folder nesting is too deep.");
            TransferLeaf(item.name);
            TransferRegular(item);
            var local = stage.Add(parent, item.name, item.dir);
            if (!item.dir) {
                // Only our exclusively created, pinned empty file may be overwritten by asyncssh. In
                // particular a remote symlink cannot be materialized over it or redirect a later child.
                await TransferRunAsync(api + "/download", new { path = item.path, local_path = local.Path, overwrite = true }, local, stop);
                return;
            }
            // download-tree joins unchecked server-supplied components on the backend. Listing once to
            // validate and then asking it to re-list would still be unsafe. Issue exact single-file jobs.
            var rows = await TransferListAsync(api, item.path);
            foreach (var row in rows) {
                TransferLeaf(row.name);
                row.path = item.path + "/" + row.name;
                await TransferDownloadAsync(api, row, stage, local.Path, depth + 1, stop);
            }
        }

        private async Task TransferExportAsync(string api, TransferItem[] items, string destination) {
            // Stage on the selected volume so publishing a completed file is a rename, not a truncating copy.
            var stage = await Task.Run(() => new TransferStage(destination, ".bitssh-export-"));
            bool published;
            Task cleanup;
            try { published = await TransferChooseAndPublishAsync(api, items, stage); }
            finally { cleanup = Task.Run((Action)stage.Dispose); }
            await cleanup;
            if (!published || IsDisposed || Disposing) return;
            string target = items.Length == 1 ? Path.Combine(destination, items[0].name) : destination;
            // Always launch Explorer itself, never the downloaded file/association. Quote the trailing slash of a drive root.
            string quoted = "\"" + target + (target.EndsWith("\\", StringComparison.Ordinal) ? "\\" : "") + "\"";
            using (Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"),
                (items.Length == 1 ? "/select," : "") + quoted) { UseShellExecute = false })) { }
        }

        private async Task<bool> TransferChooseAndPublishAsync(string api, TransferItem[] items, TransferStage stage) {
            var conflicts = await Task.Run(async delegate {
                foreach (var item in items) await TransferDownloadAsync(api, item, stage, stage.Root, 0, CancellationToken.None);
                return stage.Conflicts();
            });
            if (conflicts.Count != 0) {
                var paths = new string[conflicts.Count];
                conflicts.CopyTo(paths);
                if (!TransferConfirm("Replace all " + paths.Length + " existing file(s) in the selected export?\n\n" + TransferNames(paths))) return false;
            }
            if (IsDisposed || Disposing) return false;
            await Task.Run(() => stage.Publish(conflicts));
            return true;
        }

        private sealed class TransferDragForm : Form {
            private readonly ListView list = new ListView { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true,
                MultiSelect = true, HideSelection = false, HeaderStyle = ColumnHeaderStyle.None };
            internal readonly CancellationTokenSource Stop = new CancellationTokenSource();
            internal readonly TaskCompletionSource<bool> Released = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            private bool dragging, closed, ready;
            internal TransferDragForm(TransferItem[] items) {
                Text = "bitssh drag-out - downloading...";
                FormBorderStyle = FormBorderStyle.SizableToolWindow;
                ShowInTaskbar = false; TopMost = true; StartPosition = FormStartPosition.Manual;
                var area = Screen.FromPoint(Cursor.Position).WorkingArea;
                ClientSize = new Size(Math.Min(450, area.Width), Math.Min(Math.Min(360, area.Height), 28 + 24 * Math.Min(14, items.Length)));
                Location = new Point(Math.Max(area.Left, Math.Min(Cursor.Position.X, area.Right - Width)),
                    Math.Max(area.Top, Math.Min(Cursor.Position.Y, area.Bottom - Height)));
                list.Columns.Add("Name", 270); list.Columns.Add("Status", 140);
                foreach (var item in items) list.Items.Add(new ListViewItem(new string[] { item.name + (item.dir ? "/" : ""), "Downloading..." }));
                Controls.Add(list); list.ItemDrag += TransferStartDrag;
            }
            internal void MarkReady(string[] paths, string[] errors) {
                if (closed) return;
                bool any = false;
                list.BeginUpdate();
                for (int i = 0; i < paths.Length; ++i) {
                    var row = list.Items[i]; row.Tag = paths[i]; row.Selected = paths[i] != null;
                    row.SubItems[1].Text = paths[i] != null ? "Ready" : "Failed";
                    row.ToolTipText = errors[i] ?? paths[i]; any |= paths[i] != null;
                }
                list.ShowItemToolTips = true; list.EndUpdate();
                ready = any; Text = any ? "bitssh - drag the selection to Explorer" : "bitssh drag-out - failed";
            }
            private void TransferStartDrag(object sender, ItemDragEventArgs e) {
                if (!ready || dragging || e.Button != MouseButtons.Left) return;
                var paths = new StringCollection();
                foreach (ListViewItem row in list.SelectedItems) if (row.Tag is string) paths.Add((string)row.Tag);
                if (paths.Count == 0) return;
                var data = new DataObject(); data.SetFileDropList(paths);
                dragging = true;
                try { list.DoDragDrop(data, DragDropEffects.Copy); }
                finally { dragging = false; if (closed) Released.TrySetResult(true); }
            }
            protected override void Dispose(bool disposing) {
                if (disposing && !closed) {
                    closed = true; Stop.Cancel();
                    // OLE runs a nested message loop; owner/popup disposal can occur inside DoDragDrop.
                    if (!dragging) Released.TrySetResult(true);
                }
                base.Dispose(disposing);
            }
        }

        private async Task ShowDragOutAsync(string sid, string pathsJson) {
            TransferDragForm popup = null;
            try {
                string api = TransferApi(sid);
                var items = TransferSelection(pathsJson);
                if (items.Length == 0) return;
                popup = new TransferDragForm(items);
                popup.Show(this); // visible before touching disk or asking the backend to download anything
                CancellationToken stop = popup.Stop.Token;
                Task released = popup.Released.Task;
                string[] paths = new string[items.Length], errors = new string[items.Length];
                IProgress<bool> prepared = new Progress<bool>(delegate { if (!popup.IsDisposed) popup.MarkReady(paths, errors); });
                await Task.Run(async delegate {
                    using (var stage = new TransferStage(Path.GetTempPath(), "bitssh-drag-")) {
                        for (int i = 0; i < items.Length; ++i) {
                            stop.ThrowIfCancellationRequested();
                            try {
                                await TransferDownloadAsync(api, items[i], stage, stage.Root, 0, stop);
                                paths[i] = Path.Combine(stage.Root, items[i].name);
                            } catch (Exception ex) { stop.ThrowIfCancellationRequested(); errors[i] = ex.Message; }
                        }
                        prepared.Report(true);
                        await released; // exact lifetime: no writer left, popup closed AND native drag returned
                    }
                });
            } catch (OperationCanceledException) { }
            catch (Exception ex) { if (popup == null || !popup.IsDisposed) TransferError(ex); }
            finally { if (popup != null) { popup.Dispose(); popup.Stop.Dispose(); } }
        }

        // Pin real directories from the volume root down: a junction (including a dangling one) is not
        // a valid way to redirect a child out of the chosen directory. Don't recursively delete by path.
        private const uint TransferReadAttributes = 0x80, TransferDelete = 0x10000, TransferOpenExisting = 3,
            TransferCreateNew = 1, TransferShareAll = 7, TransferOpenNode = 0x02200000; // BACKUP_SEMANTICS | OPEN_REPARSE_POINT
        [StructLayout(LayoutKind.Sequential)]
        private struct TransferInfo {
            public FileAttributes Attr;
            public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
            public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
            public bool Same(TransferInfo other) {
                return Volume == other.Volume && IndexHigh == other.IndexHigh && IndexLow == other.IndexLow &&
                    Created.dwHighDateTime == other.Created.dwHighDateTime && Created.dwLowDateTime == other.Created.dwLowDateTime;
            }
        }
        [DllImport("kernel32.dll", EntryPoint = "CreateDirectoryW", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool TransferMkdir(string path, IntPtr security);
        [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle TransferOpen(string path, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);
        [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandle", SetLastError = true)]
        private static extern bool TransferGetInfo(SafeFileHandle handle, out TransferInfo info);
        [DllImport("kernel32.dll", EntryPoint = "SetFileInformationByHandle", SetLastError = true)]
        private static extern bool TransferSetInfo(SafeFileHandle handle, int infoClass, ref byte info, uint size);
        [DllImport("kernel32.dll", EntryPoint = "MoveFileExW", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool TransferMove(string source, string dest, uint flags);

        private static IOException TransferIo(string path) {
            return new IOException(path + ": " + new Win32Exception(Marshal.GetLastWin32Error()).Message);
        }
        private static SafeFileHandle TransferPin(string path, bool dir, bool create, out TransferInfo info) {
            // Metadata-only handles do not prevent Python/Explorer opening a file for data. No delete
            // sharing keeps its identity stable. Directory pins also deny writes to the directory object.
            var h = TransferOpen(path, TransferReadAttributes, dir ? 1u : 3u, IntPtr.Zero,
                create ? TransferCreateNew : TransferOpenExisting, TransferOpenNode, IntPtr.Zero);
            if (h.IsInvalid || !TransferGetInfo(h, out info)) {
                var error = TransferIo(path); h.Dispose(); throw error;
            }
            if ((info.Attr & FileAttributes.ReparsePoint) != 0 || ((info.Attr & FileAttributes.Directory) != 0) != dir) {
                h.Dispose(); throw new IOException("Refusing a link, junction or changed file type: " + path);
            }
            return h;
        }
        private static FileAttributes? TransferAttributes(string path) {
            try { return File.GetAttributes(path); }
            catch (FileNotFoundException) { return null; }
            catch (DirectoryNotFoundException) { return null; }
        }

        private sealed class TransferOwned {
            internal string Path;
            internal bool Dir, Writing, Published;
            internal SafeFileHandle Pin;
            internal TransferInfo Identity;
            internal void Release() {
                if (Pin == null && Published) return;
                // Keep a witness handle across the handoff to delete access (Python cannot open a
                // file while a DELETE-access handle is held). Never unlink a replacement by pathname.
                using (var witness = TransferOpen(Path, TransferReadAttributes, TransferShareAll, IntPtr.Zero, TransferOpenExisting, TransferOpenNode, IntPtr.Zero)) {
                    if (Pin != null) { Pin.Dispose(); Pin = null; }
                    TransferInfo info;
                    if (Writing || witness.IsInvalid || !TransferGetInfo(witness, out info) || !Identity.Same(info)) return;
                    using (var del = TransferOpen(Path, TransferDelete | TransferReadAttributes, TransferShareAll, IntPtr.Zero, TransferOpenExisting, TransferOpenNode, IntPtr.Zero)) {
                        if (!del.IsInvalid && TransferGetInfo(del, out info) && Identity.Same(info) && (info.Attr & FileAttributes.ReparsePoint) == 0) {
                            byte yes = 1;
                            TransferSetInfo(del, 4, ref yes, 1); // FileDispositionInfo; nonempty directories cannot be deleted
                        }
                    }
                }
            }
        }
        private sealed class TransferStage : IDisposable {
            internal readonly string Base, Root;
            private readonly List<TransferOwned> owned = new List<TransferOwned>();
            private readonly Dictionary<string, SafeFileHandle> dirs = new Dictionary<string, SafeFileHandle>(StringComparer.OrdinalIgnoreCase);
            internal TransferStage(string baseDir, string prefix) {
                Base = TransferAbsolute(baseDir);
                try {
                    PinDirectory(Base);
                    Root = Path.Combine(Base, prefix + Guid.NewGuid().ToString("N"));
                    Add(Base, Path.GetFileName(Root), true); // CreateDirectoryW is exclusive, unlike Directory.CreateDirectory
                } catch { Dispose(); throw; }
            }
            private void PinDirectory(string path) {
                if (dirs.ContainsKey(path)) return;
                string parent = Path.GetDirectoryName(path);
                if (!String.IsNullOrEmpty(parent)) PinDirectory(parent);
                TransferInfo ignored;
                dirs.Add(path, TransferPin(path, true, false, out ignored));
            }
            internal TransferOwned Add(string parent, string name, bool dir) {
                TransferLeaf(name);
                var node = new TransferOwned { Path = Path.Combine(parent, name), Dir = dir };
                if (dir && !TransferMkdir(node.Path, IntPtr.Zero)) throw TransferIo(node.Path);
                node.Pin = TransferPin(node.Path, dir, !dir, out node.Identity); // CREATE_NEW also catches case and 8.3 aliases
                owned.Add(node); return node;
            }
            private string Target(TransferOwned node) {
                string target = Path.Combine(Base, node.Path.Substring(Root.Length + 1));
                if (String.Equals(target, Root, StringComparison.OrdinalIgnoreCase) || target.StartsWith(Root + "\\", StringComparison.OrdinalIgnoreCase))
                    throw new IOException("Destination overlaps the staging folder.");
                return target;
            }
            private static void CheckTarget(string path, bool dir, FileAttributes attrs) {
                if ((attrs & FileAttributes.ReparsePoint) != 0 || ((attrs & FileAttributes.Directory) != 0) != dir)
                    throw new IOException("Destination is a link, junction or different file type: " + path);
            }
            internal HashSet<string> Conflicts() {
                var conflicts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                for (int i = 1; i < owned.Count; ++i) {
                    var node = owned[i]; string target = Target(node);
                    var attr = TransferAttributes(target);
                    if (!attr.HasValue) continue;
                    CheckTarget(target, node.Dir, attr.Value);
                    if (node.Dir) PinDirectory(target); else conflicts.Add(target);
                }
                return conflicts;
            }
            internal void Publish(HashSet<string> approved) {
                for (int i = 1; i < owned.Count; ++i) {
                    var node = owned[i]; string target = Target(node);
                    var attr = TransferAttributes(target);
                    if (attr.HasValue) CheckTarget(target, node.Dir, attr.Value);
                    if (node.Dir) {
                        if (!attr.HasValue && !TransferMkdir(target, IntPtr.Zero)) throw TransferIo(target);
                        PinDirectory(target);
                    } else {
                        node.Pin.Dispose(); node.Pin = null;
                        // Same-volume rename, not writing through a hard link. No REPLACE_EXISTING unless
                        // this exact destination was shown in the overwrite confirmation.
                        if (!TransferMove(node.Path, target, approved.Contains(target) ? 1u : 0u)) throw TransferIo(target);
                        node.Published = true;
                    }
                }
            }
            public void Dispose() {
                for (int i = owned.Count - 1; i >= 0; --i) owned[i].Release();
                owned.Clear();
                foreach (var h in dirs.Values) h.Dispose();
                dirs.Clear();
            }
        }
    }
}

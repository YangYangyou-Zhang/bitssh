using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Web;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace Bitssh.Windows {
    internal partial class ShellWindow : Form {
        private readonly Backend backend;
        private readonly WebView2 view;
        private readonly CoreWebView2Environment environment;
        private readonly ShellWindow primary;
        private readonly Uri startUri;
        private readonly string attachedSession;
        private readonly List<ShellWindow> attachments = new List<ShellWindow>();
        private string dropSessionId, dropRemotePath;
        private bool closing, keepSession, redocking, dialogOpen;
        private bool appDocument;
        private ulong navigationId;
        private int[] captionColors;

        internal event EventHandler PageLoaded;

        internal ShellWindow(Backend backend, CoreWebView2Environment environment, ShellWindow main, Uri start) {
            this.backend = backend;
            this.environment = environment;
            primary = main == null ? this : main.primary;
            startUri = start ?? backend.Origin;
            if (!LocalHttp(startUri) || startUri.AbsolutePath != "/" || startUri.Query.Length != 0)
                throw new ArgumentException("Not a bitssh app URL.");
            if (main == null && startUri.Fragment.Length == 0)
                startUri = new Uri(backend.Origin, "#token=" + Uri.EscapeDataString(backend.Token));
            var fragment = Fragment(startUri);
            if (fragment["token"] != backend.Token || (main == null ? fragment["attach"] != null : !IsAttach(fragment)))
                throw new ArgumentException("Invalid bitssh window parameters.");

            attachedSession = fragment["attach"];
            Text = main == null || String.IsNullOrEmpty(fragment["profile"]) ? "bitssh" : fragment["profile"];
            StartPosition = FormStartPosition.Manual;
            var screen = main == null ? Screen.FromPoint(Cursor.Position) : Screen.FromControl(main);
            // Create the HWND on the target monitor so its DPI is known before the first paint.
            Location = screen.WorkingArea.Location;
            BackColor = Color.FromArgb(30, 30, 30);
            view = new WebView2 { Dock = DockStyle.Fill, DefaultBackgroundColor = BackColor };
            Controls.Add(view);
            if (main == null) Shown += StartPrimary;
            else {
                primary.attachments.Add(this);
                Opacity = primary.Opacity;
            }
        }

        internal static Rectangle InitialBounds(Rectangle work, int dpi) {
            // Scale both axes together; include the title bar and leave 10% of the work area free.
            const int width = 1280, height = 800;
            double scale = Math.Min(dpi / 96.0, 0.9 * Math.Min((double)work.Width / width, (double)work.Height / height));
            int w = Math.Max(1, (int)Math.Round(width * scale));
            int h = Math.Max(1, (int)Math.Round(height * scale));
            return new Rectangle(work.Left + (work.Width - w) / 2, work.Top + (work.Height - h) / 2, w, h);
        }

        protected override void OnLoad(EventArgs e) {
            Bounds = InitialBounds(Screen.FromHandle(Handle).WorkingArea, DeviceDpi);
            base.OnLoad(e);
        }

        private static Uri ParseUri(string raw) {
            Uri uri;
            return Uri.TryCreate(raw, UriKind.Absolute, out uri) ? uri : null;
        }

        private bool SameEndpoint(Uri uri, string scheme) {
            return uri != null && uri.IsAbsoluteUri && uri.Scheme == scheme && uri.UserInfo.Length == 0 &&
                String.Equals(uri.Host, backend.Origin.Host, StringComparison.OrdinalIgnoreCase) && uri.Port == backend.Origin.Port;
        }

        private bool LocalHttp(Uri uri) { return SameEndpoint(uri, Uri.UriSchemeHttp); }

        private static NameValueCollection Fragment(Uri uri) {
            return HttpUtility.ParseQueryString(uri.Fragment.TrimStart('#'));
        }

        // Session IDs are a single backend route segment, never an arbitrary API path.
        private static bool SessionSegment(string value) {
            if (String.IsNullOrEmpty(value) || value.Length > 128) return false;
            foreach (char c in value)
                if (!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_')) return false;
            return true;
        }

        private static bool IsAttach(NameValueCollection p) {
            return p["mode"] == "single" && SessionSegment(p["attach"]) &&
                (p["protocol"] == null || p["protocol"] == "ssh" || p["protocol"] == "serial");
        }

        private bool IsUiAddress(Uri uri) {
            return LocalHttp(uri) && uri.AbsolutePath == "/" && uri.Query.Length == 0;
        }

        private bool IsThisApp(Uri uri) {
            if (!IsUiAddress(uri)) return false;
            var p = Fragment(uri);
            return p["token"] == backend.Token && p["attach"] == attachedSession && (attachedSession == null || IsAttach(p));
        }

        private bool Live { get { return !closing && !IsDisposed && !Disposing; } }
        private bool TrustedPage {
            get { return Live && appDocument && view.CoreWebView2 != null && IsThisApp(ParseUri(view.CoreWebView2.Source)); }
        }

        // UI-thread smoke hook; WebView2 returns a JSON-encoded result. Not exposed to web messages.
        internal Task<string> EvalAsync(string expression) {
            if (!TrustedPage) throw new InvalidOperationException("The bitssh page is not loaded.");
            return view.CoreWebView2.ExecuteScriptAsync(expression);
        }

        private async void StartPrimary(object sender, EventArgs args) {
            try {
                await InitializeViewAsync();
                if (!Live) return;
                InstallResourceGuard();
                view.CoreWebView2.Navigate(startUri.AbsoluteUri);
            } catch (Exception ex) {
                if (!Live) return;
                Report("Could not start the WebView2 window. Install or update the x64 Microsoft Edge WebView2 Runtime.\n" + ex.Message);
                Close();
            }
        }

        private async Task InitializeViewAsync() {
            await view.EnsureCoreWebView2Async(environment);
            if (!Live) throw new ObjectDisposedException("ShellWindow");
            var core = view.CoreWebView2;
            var settings = core.Settings;
            settings.AreDevToolsEnabled = false;
            settings.AreDefaultContextMenusEnabled = false;
            settings.AreBrowserAcceleratorKeysEnabled = false;
            settings.AreHostObjectsAllowed = false;
            settings.IsWebMessageEnabled = true;
            settings.IsPasswordAutosaveEnabled = false;
            settings.IsGeneralAutofillEnabled = false;
            settings.IsStatusBarEnabled = false;
            settings.IsSwipeNavigationEnabled = false;
            settings.IsBuiltInErrorPageEnabled = false;
            view.AllowExternalDrop = true;

            core.NavigationStarting += NavigationStarting;
            // This SPA has no frame content. In particular, frames may not operate /dialog routes.
            core.FrameNavigationStarting += delegate(object s, CoreWebView2NavigationStartingEventArgs e) { e.Cancel = true; };
            core.LaunchingExternalUriScheme += delegate(object s, CoreWebView2LaunchingExternalUriSchemeEventArgs e) { e.Cancel = true; };
            core.ContentLoading += delegate(object s, CoreWebView2ContentLoadingEventArgs e) {
                appDocument = e.NavigationId == navigationId && !e.IsErrorPage && IsThisApp(ParseUri(core.Source));
                dropSessionId = dropRemotePath = null;
            };
            core.NavigationCompleted += NavigationCompleted;
            core.NewWindowRequested += NewWindowRequested;
            core.WindowCloseRequested += delegate { if (attachedSession != null && Live) BeginInvoke((Action)Close); };
            core.PermissionRequested += delegate(object s, CoreWebView2PermissionRequestedEventArgs e) {
                SetPermission(e, TrustedPage && LocalHttp(ParseUri(e.Uri)) && e.PermissionKind == CoreWebView2PermissionKind.ClipboardRead);
            };
            core.FrameCreated += delegate(object s, CoreWebView2FrameCreatedEventArgs frame) {
                frame.Frame.PermissionRequested += delegate(object f, CoreWebView2PermissionRequestedEventArgs e) { SetPermission(e, false); };
            };
            // CoreWebView2.WebMessageReceived is top-level only. Never subscribe on CoreWebView2Frame.
            core.WebMessageReceived += WebMessageReceived;
            core.DownloadStarting += DownloadStarting;

            using (var stream = typeof(ShellWindow).Assembly.GetManifestResourceStream("bitssh.bridge.js")) {
                if (stream == null) throw new InvalidDataException("The embedded bitssh bridge is missing.");
                using (var reader = new StreamReader(stream)) {
                    string script = reader.ReadToEnd().Replace("__BITSSH_ORIGIN__", Backend.Json(backend.Origin.GetLeftPart(UriPartial.Authority)));
                    await core.AddScriptToExecuteOnDocumentCreatedAsync(script);
                }
            }
        }

        private void InstallResourceGuard() {
            var core = view.CoreWebView2;
            core.WebResourceRequested += delegate(object sender, CoreWebView2WebResourceRequestedEventArgs e) {
                Uri uri = ParseUri(e.Request.Uri);
                if (!LocalHttp(uri) && !(e.ResourceContext == CoreWebView2WebResourceContext.Websocket && SameEndpoint(uri, "ws")))
                    e.Response = environment.CreateWebResourceResponse(null, 403, "Forbidden", "Cache-Control: no-store\r\n");
            };
            // Service/shared worker requests belong to the environment, not each window.
            core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All,
                this == primary ? CoreWebView2WebResourceRequestSourceKinds.All : CoreWebView2WebResourceRequestSourceKinds.Document);
        }

        private static void SetPermission(CoreWebView2PermissionRequestedEventArgs e, bool allow) {
            e.SavesInProfile = false;
            e.State = allow ? CoreWebView2PermissionState.Allow : CoreWebView2PermissionState.Deny;
            e.Handled = true;
        }

        private void NavigationStarting(object sender, CoreWebView2NavigationStartingEventArgs e) {
            var target = ParseUri(e.Uri);
            if (Live && IsThisApp(target)) {
                navigationId = e.NavigationId;
                appDocument = false;
                return;
            }
            // An actual download uses DownloadStarting; never load an API result as a bridge-capable UI.
            if (LocalHttp(target) && target.AbsolutePath.StartsWith("/api/download/", StringComparison.Ordinal) && TrustedPage) return;
            e.Cancel = true;
            if (!TrustedPage || !LocalHttp(target) || e.IsRedirected) return;
            switch (target.AbsolutePath) {
                case "/dialog/open": case "/dialog/save": case "/dialog/redock":
                case "/dialog/export": case "/dialog/pick-upload-files": case "/dialog/pick-upload-folder":
                    // Return from WebView2's callback before opening a modal native window.
                    if (!dialogOpen) {
                        dialogOpen = true;
                        ulong documentId = navigationId;
                        BeginInvoke((Action)(() => RunDialog(target, documentId)));
                    }
                    break;
            }
        }

        private void NavigationCompleted(object sender, CoreWebView2NavigationCompletedEventArgs e) {
            if (!Live || e.NavigationId != navigationId) return;
            if (e.IsSuccess && (e.HttpStatusCode == 0 || e.HttpStatusCode >= 200 && e.HttpStatusCode < 300) && TrustedPage) {
                var loaded = PageLoaded;
                if (loaded != null) loaded(this, EventArgs.Empty);
            } else if (e.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled) {
                appDocument = false;
                var status = e.HttpStatusCode > 0 ? "HTTP " + e.HttpStatusCode : e.WebErrorStatus.ToString();
                PostReport("Could not load the local bitssh page (" + status + ").");
            }
        }

        private async void RunDialog(Uri target, ulong documentId) {
            try {
                if (!TrustedPage || navigationId != documentId) return;
                var query = HttpUtility.ParseQueryString(target.Query);
                switch (target.AbsolutePath) {
                    case "/dialog/redock":
                        if (attachedSession != null && query["session"] == attachedSession) await RedockAsync(query);
                        break;
                    case "/dialog/open": case "/dialog/save":
                        if (this == primary) await WorkspaceDialogAsync(target.AbsolutePath == "/dialog/open");
                        break;
                    case "/dialog/export": case "/dialog/pick-upload-files": case "/dialog/pick-upload-folder":
                        if (SessionSegment(query["session"]) && (attachedSession == null || query["session"] == attachedSession))
                            await NativeDialogAsync(target.AbsolutePath, query);
                        break;
                }
            } catch (Exception ex) { Report(ex.Message); }
            finally { dialogOpen = false; }
        }

        private async Task WorkspaceDialogAsync(bool open) {
            string path;
            if (open) {
                using (var dialog = new OpenFileDialog { Title = "Open workspace", RestoreDirectory = true,
                        Filter = "bitssh workspace (*.bitssh.json;*.json)|*.bitssh.json;*.json|All files (*.*)|*.*" }) {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    path = dialog.FileName;
                }
                await backend.RequestAsync("POST", "/api/workspace/open", new { path = path });
            } else {
                using (var dialog = new SaveFileDialog { Title = "Save workspace as", RestoreDirectory = true,
                        FileName = "profiles.bitssh.json", DefaultExt = "bitssh.json", OverwritePrompt = true,
                        Filter = "bitssh workspace (*.bitssh.json)|*.bitssh.json|All files (*.*)|*.*" }) {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    path = dialog.FileName;
                }
                await backend.RequestAsync("POST", "/api/workspace/save", new { path = path, force = true });
            }
            if (TrustedPage) await EvalAsync("window.__store && window.__store.getState().refresh()");
            // Profile import uses the frontend's <input type=file>; export uses a same-origin blob download.
        }

        private async void NewWindowRequested(object sender, CoreWebView2NewWindowRequestedEventArgs e) {
            e.Handled = true; // Never let the runtime create an unmanaged popup.
            ShellWindow child = null;
            NameValueCollection requested = null;
            string failure = null;
            try {
                var target = ParseUri(e.Uri);
                if (this != primary || !TrustedPage || !IsUiAddress(target)) return;
                var source = e.OriginalSourceFrameInfo;
                if (source == null || !IsUiAddress(ParseUri(source.Source))) return;
                var p = Fragment(target);
                if (p["token"] != backend.Token || !IsAttach(p) || attachments.Exists(w => w.attachedSession == p["attach"])) return;
                requested = p;
                using (e.GetDeferral()) {
                    await Task.Yield();
                    if (!Live) return;
                    child = new ShellWindow(backend, environment, this, target);
                    child.Show(); // No Owner: the detached terminal is independently focusable/minimizable.
                    await child.InitializeViewAsync();
                    if (!Live || !child.Live) return;
                    if (!TrustedPage) throw new InvalidOperationException("The opening document has changed.");
                    // Same environment/profile, initialized scripts, no prior navigation: App.tsx gets
                    // a real WindowProxy. WebView2 navigates it when the deferral completes.
                    e.NewWindow = child.view.CoreWebView2;
                    child.InstallResourceGuard(); // Per SDK this must follow assigning NewWindow.
                }
            } catch (Exception ex) { failure = ex.Message; }
            if (failure == null) return;
            if (child != null && child.Live) { child.keepSession = true; child.Close(); }
            // A handled but unsuccessful window.open can still return a dummy WindowProxy.
            // Restore the tab which App.tsx may already have detached (addAttached deduplicates).
            if (requested != null && (child == null || child.keepSession) && TrustedPage) {
                try { await RestoreTabAsync(requested["attach"], requested); }
                catch (Exception restore) { failure += "\n" + restore.Message; }
            }
            PostReport("Could not open the detached terminal. " + failure);
        }

        private async Task RestoreTabAsync(string session, NameValueCollection p) {
            var tab = new { sessionId = session, profileId = p["profile_id"] ?? "",
                title = p["profile"] ?? "bitssh", protocol = p["protocol"] == "serial" ? "serial" : "ssh" };
            var result = await primary.EvalAsync("(() => { const s = window.__store?.getState(); if (!s) return false; s.addAttached(" + Backend.Json(tab) + "); return true; })()");
            if (result != "true") throw new InvalidOperationException("The main window is not ready to receive this tab.");
        }

        private async Task RedockAsync(NameValueCollection p) {
            if (redocking || !primary.TrustedPage) return;
            redocking = true;
            try {
                await RestoreTabAsync(attachedSession, p);
                keepSession = true;
                if (primary.Live) {
                    if (primary.WindowState == FormWindowState.Minimized) primary.WindowState = FormWindowState.Normal;
                    primary.Show(); primary.Activate();
                }
            } finally { redocking = false; }
            if (Live) Close();
        }

        protected override void OnFormClosing(FormClosingEventArgs e) {
            base.OnFormClosing(e);
            if (e.Cancel) return;
            if (redocking && primary.Live) { e.Cancel = true; return; }
            closing = true;
            if (this == primary) {
                foreach (var child in attachments.ToArray()) child.Close();
                // Program owns backend shutdown (which closes all sessions).
            }
        }

        protected override async void OnFormClosed(FormClosedEventArgs e) {
            if (this != primary) primary.attachments.Remove(this);
            base.OnFormClosed(e);
            if (attachedSession != null && !keepSession && primary.Live) {
                try { await backend.RequestAsync("DELETE", "/api/sessions/" + attachedSession); }
                catch (Exception ex) { if (primary.Live) primary.PostReport("Could not close the detached session. " + ex.Message); }
            }
        }

        private static string TextField(Dictionary<string, object> message, string key) {
            object value;
            return message.TryGetValue(key, out value) ? value as string : null;
        }

        private async void WebMessageReceived(object sender, CoreWebView2WebMessageReceivedEventArgs e) {
            try {
                if (!TrustedPage || !IsUiAddress(ParseUri(e.Source))) return;
                var json = new JavaScriptSerializer();
                var m = json.DeserializeObject(e.WebMessageAsJson) as Dictionary<string, object>;
                if (m == null) return;
                string sid = TextField(m, "session"), remote = TextField(m, "remote");
                string op = TextField(m, "op");
                switch (op) {
                    case "setOpacity":
                        double opacity;
                        if (Double.TryParse(TextField(m, "value"), NumberStyles.Float, CultureInfo.InvariantCulture, out opacity)
                            && !Double.IsNaN(opacity) && !Double.IsInfinity(opacity)) {
                            opacity = Math.Max(0.2, Math.Min(1.0, opacity));
                            primary.Opacity = opacity;
                            foreach (var w in primary.attachments) w.Opacity = opacity;
                        }
                        break;
                    case "setTitlebar":
                        int bg, fg, border;
                        if (ColorRef(TextField(m, "bg"), out bg) && ColorRef(TextField(m, "fg"), out fg) && ColorRef(TextField(m, "border"), out border)) {
                            primary.captionColors = new int[] { bg, fg, border };
                            primary.ApplyCaption();
                            foreach (var w in primary.attachments) w.ApplyCaption();
                        }
                        break;
                    case "setClipboard":
                        string text = TextField(m, "text");
                        if (text == "") Clipboard.Clear();
                        else if (text != null) Clipboard.SetText(text, TextDataFormat.UnicodeText);
                        break;
                    case "getClipboard":
                        string id = TextField(m, "id");
                        if (String.IsNullOrEmpty(id) || id.Length > 32) return;
                        string clipboard = "";
                        try { clipboard = Clipboard.GetText(TextDataFormat.UnicodeText); }
                        catch (ExternalException) { /* Another app has the clipboard open. Still complete the callback. */ }
                        view.CoreWebView2.PostWebMessageAsJson(Backend.Json(new { op = "clipboard", id = id, text = clipboard }));
                        break;
                    case "setContext": case "drop":
                        if (!SessionSegment(sid) || (attachedSession != null && sid != attachedSession) ||
                            String.IsNullOrEmpty(remote) || !remote.StartsWith("/", StringComparison.Ordinal) || remote.IndexOf('\0') >= 0) return;
                        dropSessionId = sid;
                        dropRemotePath = remote;
                        if (op != "drop") return;
                        var objects = e.AdditionalObjects;
                        if (objects == null) return;
                        var paths = new List<string>();
                        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                        foreach (var obj in objects) {
                            var file = obj as CoreWebView2File;
                            var path = file == null ? null : file.Path;
                            if (!String.IsNullOrEmpty(path) && Path.IsPathRooted(path) && seen.Add(path)) paths.Add(path);
                        }
                        if (paths.Count != 0) await UploadDropAsync(paths.ToArray());
                        break;
                    case "dragOut":
                        object files;
                        if (SessionSegment(sid) && (attachedSession == null || sid == attachedSession) && m.TryGetValue("files", out files) && files is object[]) {
                            await Task.Yield(); // The transfer UI may open a native window or an error dialog.
                            if (TrustedPage) await ShowDragOutAsync(sid, Backend.Json(files));
                        }
                        break;
                }
            } catch (Exception ex) { PostReport(ex.Message); }
        }

        private async void DownloadStarting(object sender, CoreWebView2DownloadStartingEventArgs e) {
            e.Handled = true;
            e.Cancel = true;
            try {
                string raw = e.DownloadOperation.Uri;
                var isBlob = raw.StartsWith("blob:", StringComparison.OrdinalIgnoreCase);
                var uri = ParseUri(isBlob ? raw.Substring(5) : raw);
                if (!TrustedPage || !LocalHttp(uri)) return;
                using (e.GetDeferral()) {
                    await Task.Yield();
                    if (!TrustedPage) return;
                    using (var dialog = new SaveFileDialog { Title = "Save as", RestoreDirectory = true,
                            FileName = Path.GetFileName(e.ResultFilePath), OverwritePrompt = true, Filter = "All files (*.*)|*.*" }) {
                        if (dialog.ShowDialog(this) != DialogResult.OK) return;
                        e.ResultFilePath = dialog.FileName;
                        e.Cancel = false;
                    }
                }
            } catch (Exception ex) { PostReport(ex.Message); }
        }

        private static bool ColorRef(string hex, out int value) {
            value = 0;
            int rgb;
            if (hex == null || hex.Length != 7 || hex[0] != '#' ||
                !Int32.TryParse(hex.Substring(1), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out rgb)) return false;
            value = (rgb >> 16) | (rgb & 0xff00) | ((rgb & 255) << 16);
            return true;
        }

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

        protected override void OnHandleCreated(EventArgs e) {
            base.OnHandleCreated(e);
            ApplyCaption();
        }

        private void ApplyCaption() {
            if (!IsHandleCreated || primary == null || primary.captionColors == null) return;
            int[] colors = primary.captionColors;
            try {
                int dark = 1;
                DwmSetWindowAttribute(Handle, 20, ref dark, 4);
                DwmSetWindowAttribute(Handle, 35, ref colors[0], 4);
                DwmSetWindowAttribute(Handle, 36, ref colors[1], 4);
                DwmSetWindowAttribute(Handle, 34, ref colors[2], 4);
            } catch (DllNotFoundException) { } catch (EntryPointNotFoundException) { }
            // Older Windows builds ignore unsupported DWM attributes.
        }

        private void PostReport(string message) {
            if (Live && IsHandleCreated) BeginInvoke((Action)(() => Report(message)));
        }

        private void Report(string message) {
            if (Live) MessageBox.Show(this, message, "bitssh", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}

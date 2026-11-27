using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;

[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

namespace Bitssh.Windows {
    internal static class Program {
        private const string RuntimeHelp = "Microsoft Edge WebView2 Runtime is required. 安装或修复 x64 Evergreen WebView2 运行时：\nhttps://developer.microsoft.com/microsoft-edge/webview2/";
        internal static Task<CoreWebView2Environment> CreateEnvironment(string dataDir) {
            var options = new CoreWebView2EnvironmentOptions();
            options.AdditionalBrowserArguments = "--disable-background-timer-throttling --disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-features=CalculateNativeWinOcclusion,IntensiveWakeUpThrottling";
            return CoreWebView2Environment.CreateAsync(null, Path.Combine(dataDir, "webview2"), options);
        }
        private static string MutexName(string dataDir) {
            using (var hash = SHA256.Create()) {
                return @"Local\bitssh-" + BitConverter.ToString(hash.ComputeHash(Encoding.UTF8.GetBytes(dataDir.ToUpperInvariant()))).Replace("-", "");
            }
        }
        [STAThread] private static int Main(string[] args) {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            string dataDir = Path.GetFullPath(Environment.GetEnvironmentVariable("BITSSH_CONFIG_DIR") ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "bitssh"));
            bool first;
            using (var single = new Mutex(true, MutexName(dataDir), out first)) {
                if (!first) { MessageBox.Show("bitssh is already running. / bitssh 已在运行。", "bitssh"); return 1; }
                using (var app = new ApplicationContext())
                using (var backend = new Backend(dataDir, AppDomain.CurrentDomain.BaseDirectory))
                using (var watch = new System.Windows.Forms.Timer { Interval = 1000 }) {
                    int code = 0;
                    EventHandler startup = null;
                    startup = async delegate {
                        Application.Idle -= startup;
                        try {
                            Directory.CreateDirectory(dataDir);
                            if (String.IsNullOrEmpty(CoreWebView2Environment.GetAvailableBrowserVersionString())) throw new InvalidOperationException(RuntimeHelp);
                            var env = await CreateEnvironment(dataDir);
                            await backend.StartAsync();
                            if (args.Length > 1) throw new ArgumentException("Usage: bitssh.exe [workspace.bitssh.json]");
                            if (args.Length == 1) await backend.RequestAsync("POST", "/api/workspace/open", new { path = Path.GetFullPath(args[0]) });
                            var win = new ShellWindow(backend, env, null, null);
                            app.MainForm = win;
                            watch.Tick += delegate {
                                if (!backend.HasExited) return;
                                watch.Stop(); code = 2;
                                MessageBox.Show(win, "The backend exited. Please restart bitssh. / 后端已退出，请重新启动。", "bitssh");
                                win.Close();
                            };
                            win.Show(); watch.Start();
                        } catch (Exception ex) {
                            code = 2;
                            MessageBox.Show(ex is WebView2RuntimeNotFoundException ? RuntimeHelp : ex.Message, "bitssh", MessageBoxButtons.OK, MessageBoxIcon.Error);
                            app.ExitThread();
                        }
                    };
                    Application.Idle += startup;
                    Application.Run(app);
                    watch.Stop();
                    return code;
                }
            }
        }
    }
}

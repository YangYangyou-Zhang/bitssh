# bitssh 安装与使用

bitssh 是 Windows / Linux 桌面 SSH 和串口客户端，提供终端、双栏 SFTP、跳板、端口转发和加密凭据。**只有 Windows 提供可执行包；Linux（x86_64 / arm64）用脚本安装源码。** 两端使用同一套后端和 React + xterm.js 前端；Windows 使用系统 WebView2，不随包携带 Qt 或 Chromium。 [English](README.en-US.md)

## Windows：下载即用

1. 在 [GitHub Release v0.1.0](https://github.com/YangYangyou-Zhang/bitssh-dist/releases/tag/v0.1.0) 下载 `bitssh-win-x64.zip` 及 `sha256sums.txt`。可在 PowerShell 运行 `Get-FileHash .\bitssh-win-x64.zip -Algorithm SHA256` 核对。
2. 需要 Windows 10/11 x64、.NET Framework 4.8（或更高就地更新版）及 **Microsoft Edge WebView2 Evergreen Runtime**。一般已经随系统安装；若提示缺少运行时，请从[微软官方页面](https://developer.microsoft.com/microsoft-edge/webview2/)安装 x64 Evergreen Standalone Installer。无需安装 Python、Node 或完整 .NET SDK。
3. **解压整个 ZIP**，双击 `bitssh.exe`。请保留同目录的 `bitssh.exe.config`（高 DPI 配置）、WebView2 DLL 和 `server/`，不要只替换 exe。若已有 v0.1.0，请先关闭旧版，重新下载 ZIP 和校验和，在新目录完整解压后启动；原有工作区和凭据不受影响。

备用[百度网盘](https://pan.baidu.com/s/1m84Fl5vr8ifWX3_YM_AL6A?pwd=yang)，提取码 `yang`。网盘由维护者手动更新，不区分版本；以 GitHub Releases 为准。

## Linux：从源码安装

使用具备桌面会话的 Ubuntu / Debian（x86_64 或 arm64）。选**一个**入口即可；两个入口安装的是同一项目，不依赖预编译的 bitssh、deb、tar.gz 或 PyInstaller。脚本仍需下载 Python 和前端依赖，并在本机构建界面，因此需要网络和磁盘空间。请以普通桌面用户运行，**不要 `sudo bash install-*.sh`**。

**国内 · Gitee**（国内 Python / npm 镜像）：

```bash
curl -fL https://gitee.com/zhangyangyangyou/bitssh/raw/main/install-gitee.sh -o install-gitee.sh
less install-gitee.sh
bash install-gitee.sh
```

**国际 · GitHub**：

```bash
curl -fL https://raw.githubusercontent.com/YangYangyou-Zhang/bitssh/main/install-github.sh -o install-github.sh
less install-github.sh
bash install-github.sh
```

- 先准备 Git、Bash、CPython **3.12.x**（含 `venv` / `ensurepip`）、Node.js **20+** 和 npm **9+**。当前 Qt 的 glibc 门槛：x86_64 ≥ 2.34（Ubuntu 22.04+ / Debian 12+）；arm64 ≥ 2.39（如 Ubuntu 24.04+）。可用 `BITSSH_PYTHON=/path/to/python3.12` 指定解释器。
- **旧 Jetson / Ubuntu 20.04 arm64**：准备 CPython 3.9.x（至少 3.9.2）及 glibc ≥ 2.31，显式运行 `bash install-gitee.sh --legacy`（国际入口同样支持）。它使用 Qt 6.7、asyncssh 2.21 等旧依赖，只建议连接可信设备；不会自动降级。
- 默认安装到 `${XDG_DATA_HOME:-$HOME/.local/share}/bitssh-source/`。要创建桌面菜单，加 `--desktop`（可与 `--legacy` 合用）。再次运行同一脚本会重新从该站的 `main` 构建，成功后切换 `current`，保留上次安装。Gitee 入口使用清华 PyPI 与 npmmirror；国际入口使用 PyPI 与 npm 官方源，不修改全局配置。
- 系统桌面需要 Qt 的 XCB、XKB、NSS、音频和 OpenGL 运行库，中文环境建议 `fonts-noto-cjk`。缺库时根据安装器提示使用发行版包管理器；有些发行版使用 `libasound2t64` 代替 `libasound2`。在 GNOME/KDE 等用户会话中解锁系统密钥环后才能保存凭据。
- 安装完成后运行 `bitssh` 或使用桌面菜单；若 shell 尚未包含 `~/.local/bin`，可直接运行 `~/.local/bin/bitssh`。旧 deb 和新启动器可以同时存在，`command -v bitssh` 可确认运行的是哪一个；新安装器不会卸载系统包。
- Wayland 下主窗口采用 XWayland/XCB，拖出窗口可使用原生 Wayland。保留桌面会话原有的 `WAYLAND_DISPLAY`，不要硬编码为 `wayland-0`。X11 会话不需要该变量。使用串口还需要设备权限（Ubuntu/Debian 通常为 `dialout` 组，改组后重新登录）。

## 第一次连接和日常操作

| 操作 | 方法 |
| --- | --- |
| SSH / 串口 | 点「新建」，选择协议，填主机、端口、用户名和认证方式，或选串口和波特率。保存后双击会话。支持密码、私钥（PEM/OpenSSH/PPK）、SSH Agent 和键盘交互。 |
| 主机指纹 | 首次连接先通过可信渠道核对 SHA-256 指纹，再选择信任。同一 IP 出现密钥变化会阻止连接；确认设备确实换钥后，在「已知主机」删除对应主机、端口和密钥类型的旧记录，再重连核对。不会自动接受新密钥。 |
| 终端 | `Ctrl+Shift+C` 或 `Ctrl+Insert` 复制选区，`Ctrl+Shift+V` 粘贴。支持多标签、独立窗口和移回主窗口。默认 DOM 渲染，可选 WebGL；如 `top` 显得慢，可用 `top -d 1`。 |
| SFTP | 打开 SFTP，选择远程项后点下载，落在本机栏当前目录。支持多选、整目录递归上传下载、重命名与删除。拖入上传；远程项拖到本机栏可下载，拖出面板时从原生列表继续拖到文件管理器。进度见「传输」。双击远程文件可用默认编辑器修改并回传，远端有变化时先处理冲突。窄窗口下工具按钮会换行，上传菜单保持在面板内。 |
| 转发与跳板 | 会话支持逐跳认证。转发面板支持本地、远程和动态 SOCKS5（仅 CONNECT，不支持 UDP）；监听默认 `127.0.0.1`。目前跳板的主机密钥探测要求客户端能直接访问每一跳。 |
| 串口调试 | 可指定数据位、校验和停止位，查看十六进制、时间戳，切换 CRLF、DTR、RTS 或发送 BREAK。 |
| 窗口与会话栏 | Windows 主窗口在鼠标所在屏幕的工作区居中打开，分离的终端窗口在主窗口所在屏幕居中；初始大小随屏幕空间和缩放比例调整。主窗口每次启动时展开左栏；点击顶部「会话」可收起或恢复，不会断开连接或清空筛选。 |
| 外观 | 可切换中英文、修改主题 JSON、窗口透明度和终端颜色；Windows 11 标题栏随主题变化。 |

### 工作区、凭据与架构

- 默认工作区：Windows `%LOCALAPPDATA%\bitssh\profiles.bitssh.json`；Linux `~/.config/bitssh/profiles.bitssh.json`（遵循 XDG 配置目录）。应用恢复上次打开的工作区；修改后约 0.8 秒自动原子保存并留一份 `.bak`，遇外部修改会提示。网络盘不适合多人同时编辑。
- 明文 JSON 导出不包含密码或私钥内容。凭据另存于 AES-256-GCM `vault.bin`，主密钥在系统密钥环。不要随便删除配置目录；换程序或卸载脚本不等于清除工作区。
- Windows：WinForms/WebView2 壳通过同包 `server/bitssh-server.exe` 启动后端；Linux：PyQt6/QtWebEngine 壳通过 venv 运行 `python -m backend --server`。后端随机绑定 IPv4 回环端口，令牌经握手文件和 URL fragment 下发，API 走请求头，终端 WebSocket 走子协议。主机密钥变更仍然阻断。

## 从源码构建 Windows 版（仅开发者）

准备 Python 3.12 x64、Node.js 20+、npm 和 .NET Framework 4.8（含系统 Framework64 的 `csc.exe`），在源码仓库根目录运行：

```powershell
python -m venv .venv
.venv\Scripts\python -m pip install asyncssh==2.24.1 "cryptography>=48.0.1,<51" "fastapi>=0.111" "uvicorn[standard]>=0.30" "pydantic>=2" pyserial==3.5 "keyring>=25" "platformdirs>=4" "pyinstaller>=6.7"
Push-Location frontend
npm ci
Pop-Location
.\packaging\build_windows.ps1
```

脚本构建前端，仅用 PyInstaller 打包 Python 后端；从 NuGet 下载固定版本、校验 SHA-256 的微软 WebView2 SDK，用系统 C# 编译器构建壳。不需要 PyQt，也不会把浏览器打入 ZIP。输出在源码库同级 `bitssh-dist/win/`；可用 `BITSSH_DIST_ROOT` 改输出根，`-NoShortcut` 禁止更新桌面快捷方式。源码仓库不存可执行产物。

维护与测试：`desktop/windows/` 是 Windows 原生壳；`desktop/shell.py` 和 `desktop/dragwin.py` 用于 Linux；`frontend/` 与 `backend/` 两端共用。测试写入仓库自己的 `.test/` 子目录，不用真实工作区或 Downloads。中文输入法、真实串口和 OTP 仍需在目标设备上人工验收。

[源码：Gitee](https://gitee.com/zhangyangyangyou/bitssh) · [GitHub](https://github.com/YangYangyou-Zhang/bitssh)。第三方组件（含 WebView2 SDK、PyQt6、asyncssh、React、xterm.js）按各自许可使用。

# Installing and using bitssh

bitssh is a desktop SSH and serial client with a terminal, dual-pane SFTP, jump hosts, port forwarding and an encrypted vault. **Only Windows gets an executable bundle. Linux (x86_64 / arm64) installs from source using a shell script.** Both platforms share the Python backend and React + xterm.js frontend. Windows uses the system WebView2 runtime; no Qt or Chromium is bundled. [简体中文](README.zh-CN.md)

## Windows: download and run

1. Download `bitssh-win-x64.zip` and `sha256sums.txt` from [GitHub Release v0.1.0](https://github.com/YangYangyou-Zhang/bitssh-dist/releases/tag/v0.1.0). Compare the checksum with `Get-FileHash .\bitssh-win-x64.zip -Algorithm SHA256` in PowerShell.
2. Requires Windows 10/11 x64, .NET Framework 4.8 (or an in-place update) and the **Microsoft Edge WebView2 Evergreen Runtime**. The runtime is normally already present. If it is missing, install the x64 Evergreen Standalone Installer from [Microsoft](https://developer.microsoft.com/microsoft-edge/webview2/). No Python, Node.js or full .NET SDK is required to run the app.
3. **Extract the entire ZIP** and launch `bitssh.exe`. Keep `bitssh.exe.config` (high-DPI settings), the WebView2 DLLs and `server/` next to it; do not replace just the executable. If you already have v0.1.0, close it, download the refreshed ZIP and checksum, and extract into a new folder. Existing workspaces and credentials are kept separately.

Optional [Baidu Netdisk mirror](https://pan.baidu.com/s/1m84Fl5vr8ifWX3_YM_AL6A?pwd=yang), code `yang`. The mirror is maintained manually and is not versioned; GitHub Releases is the versioned source.

## Linux: install from source

Use a graphical Ubuntu or Debian system (x86_64 or arm64). Pick **one** entry point below. Both install the same project; neither requires a precompiled bitssh, deb, tar.gz or PyInstaller. Python and frontend dependencies still need to be downloaded and the UI built locally, so allow for network access and free space. Run as your normal desktop user, **not with `sudo bash install-*.sh`**.

**International · GitHub:**

```bash
curl -fL https://raw.githubusercontent.com/YangYangyou-Zhang/bitssh/main/install-github.sh -o install-github.sh
less install-github.sh
bash install-github.sh
```

**Mainland China · Gitee** (domestic Python/npm mirrors):

```bash
curl -fL https://gitee.com/zhangyangyangyou/bitssh/raw/main/install-gitee.sh -o install-gitee.sh
less install-gitee.sh
bash install-gitee.sh
```

- Have Git, Bash, CPython **3.12.x** with `venv` / `ensurepip`, Node.js **20+** and npm **9+** installed. The current Qt wheels require glibc ≥ 2.34 on x86_64 (Ubuntu 22.04+ / Debian 12+), or ≥ 2.39 on arm64 (e.g. Ubuntu 24.04+). Set `BITSSH_PYTHON=/path/to/python3.12` to select an interpreter.
- **Older Jetson / Ubuntu 20.04 arm64:** with CPython 3.9.x (at least 3.9.2) and glibc ≥ 2.31, run `bash install-github.sh --legacy` (also supported by the Gitee installer). This opts in to older Qt 6.7 and asyncssh 2.21 dependencies; use trusted devices only. The installer does not silently downgrade.
- The default installation is `${XDG_DATA_HOME:-$HOME/.local/share}/bitssh-source/`. Add `--desktop` to create the menu entry; combine with `--legacy` if needed. Rerunning the same script builds a fresh copy from that mirror's `main`, switches `current` only after a successful build and retains the previous install. Gitee uses Tsinghua PyPI and npmmirror; GitHub uses official PyPI/npm registries. Global settings are not changed.
- The desktop needs Qt's XCB and XKB libraries, NSS, audio and OpenGL support. `fonts-noto-cjk` is useful for Chinese text. Install missing system libraries with your distribution's package manager; some distributions name the audio library `libasound2t64` instead of `libasound2`. Unlock your desktop keyring to save credentials.
- Launch `bitssh` or use the desktop menu. If `~/.local/bin` is not on `PATH`, launch `~/.local/bin/bitssh`. An old deb and the new user launcher can coexist; use `command -v bitssh` to check which is active. The source installer does not uninstall system packages.
- In a Wayland session the main window uses XWayland/XCB, while drag-out can use native Wayland. Keep the session's actual `WAYLAND_DISPLAY`; do not hard-code `wayland-0`. X11 does not need this variable. Serial ports need appropriate OS permissions (usually membership in `dialout` on Ubuntu/Debian; log in again after a group change).

## First connection and everyday use

| Task | How |
| --- | --- |
| SSH / serial | Select **New**, choose the protocol, enter the host, port, username and authentication details or select the serial port and baud rate. Save, then double-click the session. SSH supports passwords, PEM/OpenSSH/PPK keys, an SSH agent and keyboard-interactive authentication. |
| Host fingerprints | Verify the SHA-256 fingerprint via a trusted channel before trusting a new host. A different key for the same address blocks the connection. Only after confirming the change, delete that host, port and key type in **Known hosts**, reconnect and verify the new fingerprint. Changes are not accepted automatically. |
| Terminal | `Ctrl+Shift+C` or `Ctrl+Insert` copies the selection; `Ctrl+Shift+V` pastes. Sessions have tabs and can be detached and moved back. DOM rendering is the default; WebGL is optional. For quicker updates in `top`, use `top -d 1`. |
| SFTP | Select remote items and click download to save to the current local pane. Files and whole directories support recursive transfers, multiple selection, renaming and deletion. Drop files to upload, drag remote rows to the local pane to download, or drag from the native drag-out list to your file manager. See **Transfers** for progress. Double-click remote files to edit and sync; resolve conflicts if the remote file changed. In narrow windows the controls wrap and the upload menu stays inside the pane. |
| Forwarding / jumps | Jump hosts have per-hop authentication. The forwarding panel supports local, remote and dynamic SOCKS5 (CONNECT only, not UDP). Listeners default to `127.0.0.1`. Each jump host currently needs to be directly reachable for its host-key probe. |
| Serial debugging | Set data bits, parity and stop bits; enable hex view, timestamps or CRLF, set DTR/RTS or send BREAK. |
| Windows and session sidebar | On Windows the main window opens centered in the working area of the display under the pointer. Detached terminals open centered on the main window’s display. Their initial size accounts for available space and display scaling. The main window opens with the sidebar visible. Click **Sessions** in the toolbar to hide or restore it without disconnecting or clearing the filter. |
| Appearance | Switch Chinese/English, edit the theme JSON, adjust window opacity and terminal colours. Windows 11 supports native title-bar colours. |

### Workspaces, credentials and architecture

- The default workspace is `%LOCALAPPDATA%\bitssh\profiles.bitssh.json` on Windows or `~/.config/bitssh/profiles.bitssh.json` on Linux (XDG config is respected). The last workspace is restored. Changes are saved atomically after about 0.8 s, with one `.bak`; external changes trigger a conflict. Avoid concurrent editing on network shares.
- Plain JSON exports do not include passwords or private key material. The AES-256-GCM `vault.bin` holds credentials; its master key is in the OS keyring. Replacing the program is not a reason to delete the data directory.
- Windows: the WinForms/WebView2 host launches `server/bitssh-server.exe`. Linux: a PyQt6/QtWebEngine shell launches `python -m backend --server` from the venv. The backend selects a random IPv4 loopback port, passes a token via the handshake file and URL fragment, and authenticates API and terminal traffic using a request header and WebSocket subprotocol. Changed host keys remain blocked.

## Building the Windows bundle (developers only)

Install x64 Python 3.12, Node.js 20+, npm and .NET Framework 4.8 with the system Framework64 `csc.exe`. From the source repository root:

```powershell
python -m venv .venv
.venv\Scripts\python -m pip install asyncssh==2.24.1 "cryptography>=48.0.1,<51" "fastapi>=0.111" "uvicorn[standard]>=0.30" "pydantic>=2" pyserial==3.5 "keyring>=25" "platformdirs>=4" "pyinstaller>=6.7"
Push-Location frontend
npm ci
Pop-Location
.\packaging\build_windows.ps1
```

The script builds the frontend and freezes **only the Python backend**. It downloads a pinned, SHA-256-checked Microsoft WebView2 SDK from NuGet and compiles the host with the system C# compiler; no PyQt or private browser engine is shipped. Output goes to `bitssh-dist/win/` next to the source repo. Override the output root with `BITSSH_DIST_ROOT`, or pass `-NoShortcut` to skip the desktop shortcut. Executables are not committed to the source repository.

Development and testing: `desktop/windows/` contains the Windows host; `desktop/shell.py` and `desktop/dragwin.py` are used on Linux. Both share `frontend/` and `backend/`. Keep test data under a dedicated project `.test/` subdirectory, not in real workspaces or Downloads. IME, real serial hardware and OTP still need manual acceptance on target machines.

[Source on GitHub](https://github.com/YangYangyou-Zhang/bitssh) · [Gitee](https://gitee.com/zhangyangyangyou/bitssh). Third-party components (including the WebView2 SDK, PyQt6, asyncssh, React and xterm.js) are subject to their respective licences.

#!/usr/bin/env bash
# Stage an immutable release from the checkout containing this script. The two
# public entrypoints supply a fresh anonymous clone; never update a user's tree.
set +x
set -euo pipefail
umask 077
unset CDPATH
fail() { printf 'bitssh: %s\n' "$1" >&2; exit 1; }
usage() { printf '%s\n' 'Usage: bash packaging/install_source.sh {gitee|github} [--legacy] [--desktop]' \
    'Run from a clean, user-owned clone of that origin, or use the standalone install-{gitee,github}.sh.'; }
case ${1:-} in
    gitee) origin=https://gitee.com/zhangyangyangyou/bitssh.git; index=https://pypi.tuna.tsinghua.edu.cn/simple; registry=https://registry.npmmirror.com/ ;;
    github) origin=https://github.com/YangYangyou-Zhang/bitssh.git; index=https://pypi.org/simple; registry=https://registry.npmjs.org/ ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
route=$1; shift
profile=current; desktop=0
for opt do
    case $opt in
        --legacy) profile=legacy ;;
        --desktop) desktop=1 ;;
        --help|-h) usage; exit 0 ;;
        *) fail 'Unknown option; use --help.' ;;
    esac
done
[[ $(uname -s) == Linux && -r /etc/os-release ]] || fail 'Only Ubuntu/Debian Linux is supported.'
# shellcheck disable=SC1091
. /etc/os-release
case ${ID:-} in ubuntu|debian) ;; *) fail 'Only Ubuntu and Debian are supported.' ;; esac
(( EUID != 0 )) || fail 'Run as your ordinary desktop user, not root or sudo.'
arch=$(uname -m)
case $arch in x86_64|aarch64) ;; *) fail 'Supported architectures: x86_64 and arm64 (aarch64).';; esac
for cmd in git node npm tar flock getconf ldd realpath mktemp; do
    command -v "$cmd" >/dev/null || fail "Missing $cmd. Install git, coreutils, tar, util-linux, libc-bin, Node.js 20+ and npm 9+ first."
done
# The clean environment also keeps inherited package config, credential helpers,
# proxy secrets and caches out of subprocess diagnostics and out of the release.
base_env=(env -i "PATH=$PATH" LANG=C.UTF-8)
proxy_env=()
if [[ $route == github ]]; then
    proxy_env=("HTTPS_PROXY=${HTTPS_PROXY:-${https_proxy:-}}" "ALL_PROXY=${ALL_PROXY:-${all_proxy:-}}" "NO_PROXY=${NO_PROXY:-${no_proxy:-}}")
fi
node_ver=$("${base_env[@]}" node --version 2>/dev/null) && [[ $node_ver =~ ^v([0-9]+)\. && ${BASH_REMATCH[1]} -ge 20 ]] || fail 'Install Node.js 20 or newer (both node and npm must be on PATH).'

if [[ $profile == legacy ]]; then
    printf '%s\n' 'Legacy profile: Python 3.9, Qt 6.7 and AsyncSSH 2.21.1 lack later security fixes. Connect only to trusted devices.' >&2
    minor=9; min_glibc=31
else
    minor=12
    if [[ $arch == aarch64 ]]; then min_glibc=39; else min_glibc=34; fi
fi
glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null) && [[ $glibc =~ ^glibc\ 2\.([0-9]+)$ && ${BASH_REMATCH[1]} -ge $min_glibc ]] ||
    fail "$profile/$arch wheels require glibc >= 2.$min_glibc. On older supported systems (glibc >= 2.31), select --legacy explicitly with CPython 3.9.2+."
python=${BITSSH_PYTHON:-python3.$minor}
if [[ -z ${BITSSH_PYTHON:-} ]] && ! command -v "$python" >/dev/null; then python=python3; fi
python=$(type -P -- "$python") && "$python" -I -c '
import sys, venv, ensurepip
v = sys.version_info
sys.exit(not (sys.implementation.name == "cpython" and v[:2] == (3, int(sys.argv[1])) and v[:3] >= (3, 9, 2)))
' "$minor" >/dev/null 2>&1 || fail "Install CPython 3.$minor.x with matching venv/ensurepip (3.9 needs >=3.9.2), or set BITSSH_PYTHON to its executable."

src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
[[ -O $src && -d $src/.git && ! -L $src/.git && -O $src/.git ]] || fail 'Refusing a non-owned or non-standalone checkout. Use a standalone entrypoint instead.'
# Read only this repository. Avoid inherited safe.directory, external diffs,
# index refreshes, global gitignore, config-based URL rewrites or hooks.
repo_git() { "${base_env[@]}" HOME=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0 \
    git -C "$src" -c core.fsmonitor=false "$@"; }
actual=$(repo_git config --local --get remote.origin.url 2>/dev/null) && [[ ${actual%.git} == "${origin%.git}" ]] || fail 'The source checkout does not have the selected public HTTPS origin.'
changes=$(repo_git status --porcelain --untracked-files=normal 2>/dev/null) && [[ -z $changes ]] || fail 'Refusing a dirty/unreadable checkout. Standalone installers use a fresh clone; your files are never reset or cleaned.'
commit=$(repo_git rev-parse --verify HEAD 2>/dev/null) && [[ $commit =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || fail 'No valid source commit.'

[[ ${HOME:-} == /* ]] || fail 'HOME must be an absolute user directory.'
data=${XDG_DATA_HOME:-$HOME/.local/share}
[[ $data == /* ]] || fail 'XDG_DATA_HOME must be absolute.'
base=$data/bitssh-source
bin=$HOME/.local/bin/bitssh
menu=$data/applications/bitssh-source.desktop
# Refuse unrelated directories (even empty ones), symlinks and collisions. The
# lock is on the directory itself; an interrupted install cannot leave it held.
mkdir -p -- "$data" "${bin%/*}"
if mkdir -- "$base" 2>/dev/null; then printf '%s\n' 'bitssh-source-v1' > "$base/.installer"; fi
[[ -d $base && ! -L $base && -O $base && -f $base/.installer && ! -L $base/.installer && -O $base/.installer && $(<"$base/.installer") == bitssh-source-v1 ]] || fail 'Install directory exists, is not owned, or is not marked as a bitssh source install; leaving it alone.'
exec 9< "$base"
flock -n 9 || fail 'Another source installation is in progress.'
base=$(realpath -- "$base")
releases=$base/releases
[[ ! -L $releases ]] || fail 'Refusing a symlinked releases directory.'
mkdir -p -- "$releases"
[[ -O $releases ]] || fail 'Refusing a non-owned releases directory.'
current=$base/current
if [[ -L $current ]]; then
    prev=$(readlink -- "$current")
    [[ $prev =~ ^releases/(gitee|github)-[0-9a-f]{12}-(current|legacy)\.[[:alnum:]]{8}$ && -d $base/$prev && ! -L $base/$prev && -O $base/$prev ]] || fail 'Unrecognized current link; leaving it alone.'
elif [[ -e $current ]]; then fail 'Refusing to overwrite a non-installer current path.'; fi

# Only install new links; never overwrite an existing regular file, directory,
# or another package's link, including a dangling link.
check_link() {
    if [[ -e $1 || -L $1 ]]; then
        [[ -L $1 && $(readlink -- "$1") == "$2" ]] || fail 'A launcher or desktop entry already exists and is not ours; leaving it untouched.'
    fi
}
launcher_target=$current/run-bitssh
menu_target=$current/bitssh-source.desktop
check_link "$bin" "$launcher_target"
if (( desktop )); then mkdir -p -- "${menu%/*}"; check_link "$menu" "$menu_target"; fi

# venv scripts have absolute shebangs: build at the final, unique path (never
# move a venv). Nothing points at this release until all checks have passed.
release=$(mktemp -d -- "$releases/$route-${commit:0:12}-$profile.XXXXXXXX")
rel=releases/${release##*/}
work=''; bin_added=0; menu_added=0
cleanup() {
    local rc=$?
    trap - EXIT HUP INT TERM
    [[ -z $work ]] || rm -rf -- "$work"
    # Check the actual activation point, even if interrupted just after rename.
    if [[ ! -L $current || $(readlink -- "$current") != "$rel" ]]; then
        if (( menu_added )); then [[ $(readlink -- "$menu") != "$menu_target" ]] || rm -f -- "$menu"; fi
        if (( bin_added )); then [[ $(readlink -- "$bin") != "$launcher_target" ]] || rm -f -- "$bin"; fi
        rm -rf -- "$release"    # only the mktemp directory created by this invocation
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
work=$(mktemp -d -- "$base/.build.XXXXXXXX")
mkdir -- "$work/home" "$work/tmp" "$release/src"
tool_env=("${base_env[@]}" "HOME=$work/home" "TMPDIR=$work/tmp" "${proxy_env[@]}")
npm_env=("${tool_env[@]}" npm_config_userconfig=/dev/null "npm_config_globalconfig=$work/home/empty-global-npmrc" "npm_config_cache=$work/npm")
: > "$work/home/empty-global-npmrc"
# Even npm --version can load the caller's project .npmrc or create cache logs.
npm_ver=$(cd -- "$work" && "${npm_env[@]}" npm --version 2>/dev/null) && [[ $npm_ver =~ ^([0-9]+)\. && ${BASH_REMATCH[1]} -ge 9 ]] || fail 'Install npm 9+ (lockfile v3 and replace-registry-host support required).'
repo_git archive "$commit" | tar -x -C "$release/src" || fail 'Could not stage the source snapshot; check free space.'
front=$release/src/frontend
[[ -f $release/src/desktop/shell.py && -f $front/package-lock.json ]] || fail 'Incomplete source snapshot (shell or npm lockfile missing).'

printf 'Building %s (%s/%s) in a private release...\n' "${commit:0:12}" "$route" "$profile"
venv=$release/venv
"${tool_env[@]}" "$python" -I -m venv "$venv" >/dev/null 2>&1 || fail "Could not create venv. Install the matching python3.$minor-venv/ensurepip, and check available disk space."
py=$venv/bin/python
pip_install() {
    "${tool_env[@]}" PIP_CONFIG_FILE=/dev/null "$py" -I -m pip --isolated --disable-pip-version-check --no-input --no-cache-dir \
        install --index-url "$index" --only-binary=:all: "$@" >/dev/null 2>&1
}
# The system venv seed can be too old to recognize PEP 600 wheel tags. This
# pip is local to this release and also supports 3.9. No uv/get-pip bootstrap.
pip_install pip==25.3 || fail "Cannot install pip 25.3 in the venv from $index; check mirror access and free space."
deps=(cryptography==50.0.2 pyserial==3.5 keyring==25.7.0)
if [[ $profile == legacy ]]; then
    deps+=(asyncssh==2.21.1 fastapi==0.128.8 uvicorn==0.39.0 websockets==15.0.1 pydantic==2.13.5 platformdirs==4.4.0
        eval_type_backport==0.4.0 PyQt6==6.7.1 PyQt6-WebEngine==6.7.0 PyQt6-sip==13.10.2
        PyQt6-Qt6==6.7.3 PyQt6-WebEngine-Qt6==6.7.3 PyQt6-WebEngineSubwheel-Qt6==6.7.3)
else
    deps+=(asyncssh==2.24.1 fastapi==0.165.0 uvicorn==0.54.0 websockets==17.4 pydantic==2.14.4 platformdirs==4.14.8
        PyQt6==6.11.0 PyQt6-WebEngine==6.11.0 PyQt6-sip==13.13.1 PyQt6-Qt6==6.11.0 PyQt6-WebEngine-Qt6==6.11.0)
fi
pip_install "${deps[@]}" || fail "No complete wheel set installed from $index for $profile/$arch. Check the Python/glibc profile, mirror availability and disk space; no source-build or foreign-index fallback."
"${tool_env[@]}" PIP_CONFIG_FILE=/dev/null "$py" -I -m pip --isolated --disable-pip-version-check check >/dev/null 2>&1 || fail 'The staged Python packages failed pip check.'

# npm ci verifies the lockfile integrity. Both native Linux esbuild/rollup
# packages are in the lock, so no install-script secondary bootstrap is needed.
(
    cd -- "$front"
    "${npm_env[@]}" npm ci --include=dev --include=optional --registry="$registry" --replace-registry-host=always --ignore-scripts --no-audit --no-fund &&
    "${npm_env[@]}" npm --ignore-scripts run build
) >/dev/null 2>&1 || fail "Frontend npm ci/build failed. Check Node 20+, npm 9+, $registry and available disk space."
[[ -s $front/dist/index.html ]] || fail 'Frontend build returned no index.html.'
rm -rf -- "$front/node_modules"  # only from this new private build

# Show missing library names, not unfiltered subprocess output/home paths.
qt=$venv/lib/python3.$minor/site-packages/PyQt6/Qt6
soname='^[[:space:]]*([[:alnum:]_.+-]+)[[:space:]]+=>[[:space:]]+not found'
for lib in "$qt/plugins/platforms/libqxcb.so" "$qt/libexec/QtWebEngineProcess"; do
    linked=$(LC_ALL=C ldd "$lib" 2>&1) || fail "Cannot load ${lib##*/}; verify the selected Qt profile and system runtime libraries."
    missing=()
    while IFS= read -r line; do
        if [[ $line =~ $soname ]]; then missing+=("${BASH_REMATCH[1]}"); fi
    done <<< "$linked"
    (( ${#missing[@]} == 0 )) || fail "Install the Ubuntu/Debian runtime packages providing: ${missing[*]} (needed by ${lib##*/})."
    [[ $linked != *'not found'* ]] || fail "Incompatible runtime libraries for ${lib##*/}; check glibc and libstdc++ versions."
done
# Exercise imports, including Pydantic's 3.9 annotations, but never start a
# server, unlock a keyring, open a workspace or require a running display.
"${tool_env[@]}" "$py" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import backend.app, desktop.shell' "$release/src" >/dev/null 2>&1 ||
    fail 'Backend/QtWebEngine imports failed. Check the desktop runtime libraries (NSS, ALSA, GL/EGL, GBM, X11/XCB) and the selected profile.'

cat > "$release/run-bitssh" <<'SH'
#!/usr/bin/env bash
set -eu
# Resolve the complete symlink chain exactly once: an upgrade cannot mix this
# running shell's Python/Qt, backend, frontend or native Wayland drag helper.
self=$(readlink -f -- "${BASH_SOURCE[0]}")
release=${self%/*}
export QT_QPA_PLATFORM=${QT_QPA_PLATFORM:-xcb}
exec "$release/venv/bin/python" "$release/src/desktop/shell.py" "$@"
SH
chmod 700 -- "$release/run-bitssh"
# Exec is not a shell command. Escape the quoted desktop argument, then apply
# the Desktop Entry string escaping layer (including literal percent codes).
"${base_env[@]}" "$python" -I - "$bin" "$release/bitssh-source.desktop" <<'PY'
import sys
from pathlib import Path
path = sys.argv[1]
if any(ord(ch) < 32 for ch in path):
    sys.exit('bitssh: Control characters in the launcher path are not supported.')
arg = ''.join(('\\' if ch in '\\"$`' else '') + ch for ch in path).replace('%', '%%')
Path(sys.argv[2]).write_text('[Desktop Entry]\nType=Application\nName=bitssh\n'
    'Comment=SSH and serial client\nExec="' + arg.replace('\\', '\\\\') + '"\n'
    'Icon=utilities-terminal\nTerminal=false\nCategories=Network;RemoteAccess;\nStartupWMClass=bitssh\n', encoding='utf-8')
PY

ln -s -- "$rel" "$work/current.next"
if [[ ! -L $bin ]]; then ln -sT -- "$launcher_target" "$bin"; bin_added=1; fi
if (( desktop )) && [[ ! -L $menu ]]; then ln -sT -- "$menu_target" "$menu"; menu_added=1; fi
mv -Tf -- "$work/current.next" "$current"   # atomic rename on the same filesystem
printf 'Installed %s (%s/%s). Run: %q\n' "${commit:0:12}" "$route" "$profile" "$bin"
case :$PATH: in *":${bin%/*}:"*) ;; *) printf '%s\n' 'For the short command bitssh, add "$HOME/.local/bin" to PATH.' ;; esac

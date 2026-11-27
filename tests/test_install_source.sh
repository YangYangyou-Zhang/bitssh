#!/usr/bin/env bash
# Offline contract tests. No real clone/package manager/desktop session. Run as
# an ordinary Linux user on Ubuntu or Debian, on a filesystem with POSIX owners.
set -euo pipefail
umask 077
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
case $(uname -s):$EUID in Linux:0) printf '%s\n' 'Run this test as an ordinary user.' >&2; exit 1 ;;
    Linux:*) ;; *) printf '%s\n' 'Run this test on Ubuntu or Debian.' >&2; exit 1 ;; esac
parent=${BITSSH_TEST_ROOT:-$repo/.test/.test-owned}
[[ ${parent##*/} == .test-owned && $parent == /* && ! -L $parent ]] || { printf '%s\n' 'Test parent must be an absolute .test-owned directory.' >&2; exit 1; }
mkdir -p -- "$parent"
t=$(mktemp -d -- "$parent/source-install.XXXXXXXX")
trap 'rm -rf -- "$t"' EXIT
[[ -O $t ]] || { printf '%s\n' 'Use BITSSH_TEST_ROOT on a user-owned Linux filesystem (e.g. /tmp/bitssh-$UID/.test-owned).' >&2; exit 1; }
cd -- "$t"
bad() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
export HOME="$t/home with spaces" TMPDIR="$t/temp with spaces" XDG_DATA_HOME="$t/data with spaces"
mock=$t/mock; tools=$t/tools; fixture=$t/checkout
mkdir -p -- "$HOME/.config/bitssh" "$TMPDIR" "$XDG_DATA_HOME" "$mock" "$tools" "$fixture/packaging" "$fixture/.git" "$fixture/desktop" "$fixture/frontend" "$t/download" "$t/unrelated cwd" "$t/syntax/packaging" "$t/syntax/tests"
cp -- "$repo"/install-{gitee,github}.sh "$t/syntax/"
cp -- "$repo/packaging/install_source.sh" "$t/syntax/packaging/"
cp -- "$repo/tests/test_install_source.sh" "$t/syntax/tests/"
for f in "$t/syntax/"*.sh "$t/syntax/packaging/"*.sh "$t/syntax/tests/"*.sh; do bash -n "$f"; done
cp -- "$t/syntax/"*.sh "$t/download/"
cp -- "$t/syntax/packaging/install_source.sh" "$fixture/packaging/"
: > "$fixture/desktop/shell.py"; printf '%s\n' '{"lockfileVersion":3}' > "$fixture/frontend/package-lock.json"
printf '%040d\n' 1 > "$t/revision"
printf '%s\n' 'user workspace' > "$HOME/.config/bitssh/profiles.bitssh.json"
printf '%s\n' 'user credentials' > "$HOME/.config/bitssh/vault.bin"
mkdir -- "$t/unrelated cwd/.git"; printf '%s\n' 'dirty checkout; never edit' > "$t/unrelated cwd/local change"
printf '%s\n' 'https://unrelated.invalid/repo' > "$t/unrelated cwd/.git/origin"
real_py=$(command -v python3)
ln -s -- "$real_py" "$tools/python-real"
# Keep the public host PATH out of the mocks. Even on a broken test, there is no
# route to a real package manager, sudo, git, curl or wget from the installer.
for cmd in bash env mktemp rm mkdir chmod dirname readlink realpath flock tar cp mv cat ln; do ln -s -- "$(type -P "$cmd")" "$tools/$cmd"; done
cat > "$mock/git" <<'SH'
#!/bin/bash
set -eu
t=$(cd -- "${0%/*}/.." && pwd -P)
if [[ ${1:-} == -c ]]; then
    [[ $* == *' clone '* && $* == *' --depth 1 '* && $* == *' --branch main '* ]]
    args=("$@"); url=${args[${#args[@]}-2]}; dest=${args[${#args[@]}-1]}
    case $url in
        https://gitee.com/zhangyangyangyou/bitssh.git) [[ -z ${HTTPS_PROXY:-} ]]; route=gitee ;;
        https://github.com/YangYangyou-Zhang/bitssh.git) route=github ;;
        *) exit 9 ;;
    esac
    [[ $PWD == "$t/temp with spaces/"* && $dest == src && $HOME == "$PWD" && $GIT_TERMINAL_PROMPT == 0 && $GIT_CONFIG_NOSYSTEM == 1 && $GIT_CONFIG_GLOBAL == /dev/null ]]
    [[ ! -e $t/fail-clone ]] || exit 1
    cp -R -- "$t/checkout" "$dest"; printf '%s\n' "$url" > "$dest/.git/origin"
    printf 'clone %s\n' "$route" >> "$t/events"; exit
fi
[[ $1 == -C ]]; src=$2; shift 2
[[ $1 == -c && $2 == core.fsmonitor=false ]]; shift 2
case $1 in
    config) cat -- "$src/.git/origin" ;;
    status) [[ ! -e $src/dirty ]] || printf '%s\n' ' M user file' ;;
    rev-parse) cat -- "$t/revision" ;;
    archive) [[ $2 == "$(<"$t/revision")" ]]; tar -c -C "$src" frontend desktop ;;
    *) exit 9 ;;
esac
SH
cat > "$mock/python with space" <<'SH'
#!/bin/bash
set -eu
t=$(cd -- "${0%/*}/.." && pwd -P)
[[ $1 == -I ]]; shift
case $1 in
    -c) [[ $3 == "$(<"$t/minor")" ]] && [[ ! -e $t/bad-python ]] ;;
    -) exec "$t/tools/python-real" -I "$@" ;; # real desktop-entry generator
    -m) [[ $2 == venv ]]; mkdir -p -- "$3/bin"; ln -s -- "$t/mock/venv-python" "$3/bin/python" ;;
    *) exit 9 ;;
esac
SH
cat > "$mock/venv-python" <<'SH'
#!/bin/bash
set -eu
self=$(readlink -f -- "$0"); t=$(cd -- "${self%/*}/.." && pwd -P)
if [[ $1 == -I ]]; then
    shift
    [[ $HOME == "$t/data with spaces/bitssh-source/.build."*/home ]]
    if [[ $1 == -c ]]; then [[ $2 == *'import backend.app, desktop.shell'* && ! -e $t/fail-import ]]; exit; fi
    [[ $1 == -m && $2 == pip && $3 == --isolated && $PIP_CONFIG_FILE == /dev/null && -z ${PIP_EXTRA_INDEX_URL:-} ]]
    if [[ ${*: -1} == check ]]; then exit 0; fi
    expected=$(<"$t/index"); [[ " $* " == *" --index-url $expected "* && " $* " == *' --only-binary=:all: '* ]]
    if [[ $(<"$t/route") == gitee ]]; then [[ -z ${HTTPS_PROXY:-} ]]; fi
    printf 'pip %s\n' "$*" >> "$t/events"
    [[ ! -e $t/fail-pip ]]; exit
fi
printf '%s\n' "$0" "$@" "$QT_QPA_PLATFORM" "${WAYLAND_DISPLAY:-unset}" "$PWD" > "$t/launched"
SH
cat > "$mock/node" <<'SH'
#!/bin/bash
set -eu
t=$(cd -- "${0%/*}/.." && pwd -P); [[ $1 == --version ]]; printf 'v%s.0.0\n' "$(<"$t/node-major")"
SH
cat > "$mock/npm" <<'SH'
#!/bin/bash
set -eu
t=$(cd -- "${0%/*}/.." && pwd -P)
if [[ $1 == --version ]]; then
    [[ $PWD == "$t/data with spaces/bitssh-source/.build."* && $HOME == "$PWD/home" && $npm_config_cache == "$PWD/npm" ]]
    if [[ -e $t/old-npm ]]; then printf '8.19.4\n'; else printf '10.8.2\n'; fi
    exit
fi
[[ $PWD == "$t/data with spaces/bitssh-source/releases/"*/src/frontend && -f package-lock.json && $HOME == "$t/data with spaces/bitssh-source/.build."*/home && $npm_config_cache == "$t/data with spaces/bitssh-source/.build."*/npm && $npm_config_userconfig == /dev/null && -z ${npm_config_registry:-} ]]
if [[ $1 == ci ]]; then
    [[ " $* " == *" --registry=$(<"$t/registry") "* && " $* " == *' --replace-registry-host=always '* && " $* " == *' --ignore-scripts '* && " $* " == *' --include=optional '* ]]; mkdir node_modules
else
    [[ $* == '--ignore-scripts run build' && -d node_modules && ! -e $t/fail-build ]] || exit 1
    if [[ ! -e $t/no-bundle ]]; then mkdir -p dist; printf '%s\n' '<!doctype html>' > dist/index.html; fi
fi
printf 'npm %s\n' "$*" >> "$t/events"
SH
cat > "$mock/uname" <<'SH'
#!/bin/bash
set -eu
t=$(cd -- "${0%/*}/.." && pwd -P)
case $1 in -s) printf 'Linux\n';; -m) cat -- "$t/arch";; *) exit 9;; esac
SH
cat > "$mock/getconf" <<'SH'
#!/bin/bash
set -eu
t=$(cd -- "${0%/*}/.." && pwd -P); [[ $1 == GNU_LIBC_VERSION ]]; cat -- "$t/glibc"
SH
cat > "$mock/ldd" <<'SH'
#!/bin/bash
set -eu
t=$(cd -- "${0%/*}/.." && pwd -P); [[ $1 == "$t/data with spaces/bitssh-source/releases/"* ]]; [[ ! -e $t/fail-ldd ]] || printf 'libfixture.so => not found\n'
SH
chmod 700 "$mock/"*
export BITSSH_PYTHON="$mock/python with space"
export PIP_EXTRA_INDEX_URL='https://fixture:fixture-secret@wrong.invalid' npm_config_registry='https://wrong.invalid/' HTTPS_PROXY='https://fixture:fixture-secret@127.0.0.1:9'
base=$XDG_DATA_HOME/bitssh-source; bin=$HOME/.local/bin/bitssh; menu=$XDG_DATA_HOME/applications/bitssh-source.desktop
run() { (cd -- "$t/unrelated cwd" && PATH="$mock:$tools" bash "$@") > "$t/output" 2>&1; }
success() { run "$@" || { cat "$t/output" >&2; bad 'installer was expected to succeed'; }; }
refuse() { if run "$@"; then bad "expected failure: $*"; fi; }
message() { grep -Fq -- "$1" "$t/output" || { cat "$t/output" >&2; bad "expected diagnostic: $1"; }; }
route() {
    printf '%s\n' "$1" > "$t/route"
    case $1 in gitee) printf '%s\n' https://pypi.tuna.tsinghua.edu.cn/simple > "$t/index"; printf '%s\n' https://registry.npmmirror.com/ > "$t/registry" ;;
        github) printf '%s\n' https://pypi.org/simple > "$t/index"; printf '%s\n' https://registry.npmjs.org/ > "$t/registry" ;; esac
}
current_profile() { printf '%s\n' x86_64 > "$t/arch"; printf '%s\n' 'glibc 2.35' > "$t/glibc"; printf '%s\n' 12 > "$t/minor"; }
quiet_secret() { if grep -Fqs -- fixture-secret "$t/output" "$t/events"; then bad 'credential leaked'; fi; }
assert_old() { [[ $(readlink -- "$base/current") == "$old" && -x $bin ]] || bad 'old release no longer active'; }
current_profile; route github; printf '%s\n' 20 > "$t/node-major"
gh=$t/download/install-github.sh; cn=$t/download/install-gitee.sh
success "$gh" --help; message 'Usage: bash install-github.sh'; [[ ! -e $t/events ]]
refuse "$cn" --unknown; [[ ! -e $base && ! -e $t/events ]]
: > "$t/fail-clone"; refuse "$gh"; message 'clone failed'; rm -- "$t/fail-clone"
# A pre-existing directory (even one with plausible contents) isn't adopted.
mkdir "$base"; printf 'untouched\n' > "$base/user"; refuse "$gh"; message 'not marked'; [[ $(<"$base/user") == untouched ]]; mv -- "$base" "$t/not owned by installer"
# No launcher or optional desktop entry should replace an unrelated file/link.
mkdir -p -- "${bin%/*}"; printf 'mine\n' > "$bin"; refuse "$gh"; message 'not ours'; [[ $(<"$bin") == mine ]]; rm -- "$bin"
ln -s -- /nonexistent "$bin"; refuse "$gh"; message 'not ours'; [[ $(readlink -- "$bin") == /nonexistent ]]; rm -- "$bin"
mkdir -p -- "${menu%/*}"; printf 'my desktop\n' > "$menu"; refuse "$gh" --desktop; message 'not ours'; [[ $(<"$menu") == 'my desktop' ]]; rm -- "$menu"
# Make only the fixture .git entry non-owned (or symlinked). Real source and
# the unrelated installer cwd are never checked out, reset, cleaned or modified.
mv -- "$fixture/.git" "$fixture/git-fixture"; ln -s /usr "$fixture/.git"; refuse "$fixture/packaging/install_source.sh" github; message 'non-owned or non-standalone'; rm -- "$fixture/.git"; mv -- "$fixture/git-fixture" "$fixture/.git"
printf '%s\n' 'https://other.invalid/fixture' > "$fixture/.git/origin"; refuse "$fixture/packaging/install_source.sh" github; message 'selected public HTTPS origin'
printf '%s\n' 'https://github.com/YangYangyou-Zhang/bitssh.git' > "$fixture/.git/origin"; : > "$fixture/dirty"; refuse "$fixture/packaging/install_source.sh" github; message 'dirty/unreadable'; [[ -f $fixture/dirty ]]; rm -- "$fixture/dirty"
: > "$t/events"; : > "$t/fail-pip"; refuse "$gh"; quiet_secret; [[ ! -e $base/current && ! -e $bin ]]; rm -- "$t/fail-pip"
success "$gh"; quiet_secret
old=$(readlink -- "$base/current"); [[ $old == releases/github-*-current.* && ! -L $menu && -s $base/$old/src/frontend/dist/index.html && ! -e $base/$old/src/frontend/node_modules ]]
grep -Fq 'asyncssh==2.24.1' "$t/events"; grep -Fq 'PyQt6-WebEngine-Qt6==6.11.0' "$t/events"; grep -Fq 'npm ci ' "$t/events"; grep -Fq 'clone github' "$t/events"
(cd -- "$t/unrelated cwd" && unset QT_QPA_PLATFORM && PATH="$mock:$tools" WAYLAND_DISPLAY=wayland-test "$bin" 'workspace with spaces.bitssh.json')
grep -Fxq "$base/$old/venv/bin/python" "$t/launched"; grep -Fxq "$base/$old/src/desktop/shell.py" "$t/launched"; grep -Fxq 'workspace with spaces.bitssh.json' "$t/launched"; grep -Fxq xcb "$t/launched"; grep -Fxq wayland-test "$t/launched"; grep -Fxq "$t/unrelated cwd" "$t/launched"
# Partial/stale outputs are not enough to switch current, or leave a menu link.
for reason in fail-build no-bundle fail-import fail-ldd; do
    : > "$t/$reason"; refuse "$gh" --desktop; assert_old; [[ ! -L $menu ]]; rm -- "$t/$reason"
done
shopt -s nullglob
left=("$base/releases/"*); [[ ${#left[@]} == 1 ]] || bad 'failed release was left behind'
( exec 8< "$base"; flock -n 8; refuse "$gh"; message 'in progress' ); assert_old
printf '18\n' > "$t/node-major"; refuse "$gh"; message 'Node.js 20'; printf '20\n' > "$t/node-major"
: > "$t/old-npm"; refuse "$gh"; message 'Install npm 9+'; rm -- "$t/old-npm"; assert_old
: > "$t/bad-python"; refuse "$gh"; message 'venv/ensurepip'; rm -- "$t/bad-python"; assert_old
printf 'aarch64\n' > "$t/arch"; printf 'glibc 2.35\n' > "$t/glibc"; refuse "$gh"; message 'glibc >= 2.39'; assert_old
route gitee; printf 'glibc 2.31\n' > "$t/glibc"; printf '9\n' > "$t/minor"; printf '%040d\n' 2 > "$t/revision"; : > "$t/events"
success "$cn" --legacy --desktop; quiet_secret; message 'trusted devices'
new=$(readlink -- "$base/current"); [[ $new == releases/gitee-*-legacy.* && $new != "$old" && -x $base/$old/run-bitssh && -L $menu ]]; grep -Fxq "Exec=\"$bin\"" "$menu"
grep -Fq 'clone gitee' "$t/events"; grep -Fq 'PyQt6==6.7.1' "$t/events"; grep -Fq 'PyQt6-WebEngine==6.7.0' "$t/events"; grep -Fq 'PyQt6-Qt6==6.7.3' "$t/events"; grep -Fq 'PyQt6-WebEngineSubwheel-Qt6==6.7.3' "$t/events"; grep -Fq 'asyncssh==2.21.1' "$t/events"; grep -Fq 'eval_type_backport==0.4.0' "$t/events"
if grep -Eq 'github|registry.npmjs.org|pypi.org/simple' "$t/events"; then bad 'domestic route crossed origins'; fi
(cd -- "$t/unrelated cwd" && PATH="$mock:$tools" WAYLAND_DISPLAY=wayland-test QT_QPA_PLATFORM=wayland "$bin" --dragwin); grep -Fxq wayland "$t/launched"; grep -Fxq -- --dragwin "$t/launched"
success "$cn" --legacy; [[ $(readlink -- "$base/current") != "$new" && -e $menu && -x $base/$new/run-bitssh ]]
[[ $(<"$HOME/.config/bitssh/profiles.bitssh.json") == 'user workspace' && $(<"$HOME/.config/bitssh/vault.bin") == 'user credentials' && $(<"$t/unrelated cwd/local change") == 'dirty checkout; never edit' ]]
left=("$TMPDIR"/* "$base"/.build.*); [[ ${#left[@]} == 0 ]] || bad 'staging/clone directory left behind'
printf '%s\n' 'PASS: bash -n, standalone GitHub/current and Gitee/legacy, launch/menu, upgrade, ownership/collision and failure isolation (offline mocks).'

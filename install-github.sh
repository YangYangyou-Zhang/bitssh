#!/usr/bin/env bash
# Standalone bootstrap: do not source files from the download directory or cwd.
set +x
set -euo pipefail
umask 077
fail() { printf 'bitssh: %s\n' "$1" >&2; exit 1; }
for opt do
    case $opt in
        --desktop|--legacy) ;;
        -h|--help) printf '%s\n' 'Usage: bash install-github.sh [--desktop] [--legacy]' \
            'Ubuntu/Debian x86_64 or arm64; run as your desktop user. Needs git, Node 20+, npm 9+, CPython 3.12 with venv and Qt system libraries.' \
            '--desktop also installs a menu entry. --legacy selects CPython 3.9.2+ (3.9.x) and older SSH/Qt for trusted devices only.' \
            'Set BITSSH_PYTHON to select an interpreter. Launcher: ~/.local/bin/bitssh. Source: GitHub main; packages: PyPI / npmjs.'; exit 0 ;;
        *) fail 'Unknown option; use --help.' ;;
    esac
done
[[ $(uname -s) == Linux ]] || fail 'Only Ubuntu/Debian Linux is supported.'
(( EUID != 0 )) || fail 'Run as your ordinary desktop user, not root or sudo.'
command -v git >/dev/null || fail 'Install git and ca-certificates first.'
[[ ${TMPDIR:-/tmp} == /* ]] || fail 'TMPDIR must be absolute.'
work=$(mktemp -d -- "${TMPDIR:-/tmp}/bitssh-clone.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
printf '%s\n' 'Cloning bitssh main from GitHub...'
# Use anonymous HTTPS, not credential helpers, URL rewrites or hooks. Respect the
# international route's explicit HTTPS proxy without ever printing its value.
(cd -- "$work" && env -i PATH="$PATH" HOME="$PWD" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=https HTTPS_PROXY="${HTTPS_PROXY:-${https_proxy:-}}" \
    ALL_PROXY="${ALL_PROXY:-${all_proxy:-}}" NO_PROXY="${NO_PROXY:-${no_proxy:-}}" \
    git -c http.followRedirects=false clone --quiet --depth 1 --single-branch --no-tags --branch main -- \
    https://github.com/YangYangyou-Zhang/bitssh.git src) >/dev/null 2>&1 ||
    fail 'GitHub clone failed. Check HTTPS access, CA certificates and free space; no installation was changed.'
[[ -f $work/src/packaging/install_source.sh ]] || fail 'The GitHub main checkout does not contain the source installer.'
bash "$work/src/packaging/install_source.sh" github "$@"

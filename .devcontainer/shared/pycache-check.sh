#!/usr/bin/env bash
# Host check before every start: Python on the host loads a .pyc from __pycache__/ in the workspace
# when its header matches the source file (mtime and size). The agent can write one for an
# unchanged .py, and git diff doesn't show it. With PYTHONPYCACHEPREFIX outside the workspace,
# host Python reads and writes bytecode only there and ignores the __pycache__ directories.
# Warns (never fails the start) when it is unset, relative or inside the workspace, and prints the
# command that sets it. Only for workspaces with Python files. Opt out: DEVCONTAINER_PYCACHE_WARN=0
# in .env (host-only).
#
# Runs on the host from the workspace root, called from initialize.sh. It reads the environment
# VS Code passes to initializeCommand, which is the one host tools started from VS Code get.
# Must stay bash 3.2 compatible (macOS system bash).
# Test hook: PYCACHE_CHECK_PROC_VERSION replaces /proc/version (WSL detection).
#
# Usage: pycache-check.sh               the warning (above)
#        pycache-check.sh --prefix-ok   silent; exit 0 iff PYTHONPYCACHEPREFIX is set, absolute and
#                                       outside the workspace (protect-paths.sh honours
#                                       DEVCONTAINER_PYCACHE_MOUNTS=0 only then)
set -uo pipefail

ws="$(pwd -P)"
prefix="${PYTHONPYCACHEPREFIX:-}"
problem=""
if [ -z "$prefix" ]; then
    problem="PYTHONPYCACHEPREFIX is not set on this host"
else
    case "$prefix" in
        /*)
            real="$( (cd "$prefix" 2> /dev/null && pwd -P) || printf '%s' "$prefix")"
            case "$real/" in
                "$ws"/*) problem="PYTHONPYCACHEPREFIX ($prefix) is inside the workspace" ;;
            esac
            ;;
        *) problem="PYTHONPYCACHEPREFIX ($prefix) is relative, so it lands in the workspace when Python runs there" ;;
    esac
fi
if [ "${1:-}" = --prefix-ok ]; then
    [ -z "$problem" ]
    exit
fi
[ -n "$problem" ] || exit 0
grep -qx 'DEVCONTAINER_PYCACHE_WARN=0' .env 2> /dev/null && exit 0
first_py="$(find . \( -path ./.git -o -name node_modules \) -prune -o -name '*.py' -type f -print 2> /dev/null | head -n 1)"
[ -n "$first_py" ] || exit 0
first_py="${first_py#./}"

# The user's login shell (VS Code takes its environment from one at launch): $SHELL, else the user
# database (Linux: getent; macOS: dscl), else unknown (~/.profile, read by most login shells)
login_shell="${SHELL:-}"
if [ -z "$login_shell" ]; then
    user="$(id -un 2> /dev/null)"
    login_shell="$(getent passwd "$user" 2> /dev/null | cut -d: -f7)"
    [ -n "$login_shell" ] || login_shell="$(dscl . -read "/Users/$user" UserShell 2> /dev/null | sed -n 's/^UserShell: *//p')"
fi
sh_name="$(basename "${login_shell:-sh}")"
rc=.profile
case "$sh_name" in
    zsh) rc=.zshenv ;;
    bash) [ -f "${HOME:-}/.bash_profile" ] && rc=.bash_profile ;;
esac
# Printed for the user to paste: $HOME and ~ stay literal
cmd="echo 'export PYTHONPYCACHEPREFIX=\"\$HOME/.cache/pycache\"' >> \$HOME/$rc"
[ "$sh_name" = fish ] && cmd="set -Ux PYTHONPYCACHEPREFIX \$HOME/.cache/pycache"

{
    echo "pycache-check: WARNING $problem."
    echo "  Host Python then loads bytecode from __pycache__/ in the workspace, which the agent can"
    echo "  write (e.g. $first_py's cache), and git diff doesn't show it."
    echo "  Recommended: keep bytecode caches outside the workspace. Run once on the host:"
    echo "    $cmd"
    echo "  then restart VS Code (and open terminals)."
    if grep -qi microsoft "${PYCACHE_CHECK_PROC_VERSION:-/proc/version}" 2> /dev/null; then
        echo "  If you also run Python on Windows itself (not in WSL), in cmd:"
        echo "    setx PYTHONPYCACHEPREFIX \"%LOCALAPPDATA%\\pycache\""
    fi
    echo "  Turn this warning off with DEVCONTAINER_PYCACHE_WARN=0 in .env."
    echo "  See .devcontainer/docs/security.md#protected-paths."
} >&2
exit 0

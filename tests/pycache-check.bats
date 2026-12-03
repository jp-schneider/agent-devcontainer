#!/usr/bin/env bats
# .devcontainer/shared/pycache-check.sh: warns at every start when host Python would load bytecode
# from the workspace's __pycache__/ (PYTHONPYCACHEPREFIX unset, relative or inside the workspace),
# with the command for the user's shell; never fails; opt-out DEVCONTAINER_PYCACHE_WARN=0.

load helpers

setup() {
    setup_workdir
    WS="$WORK/ws"
    mkdir -p "$WS/pkg" "$WORK/home"
    touch "$WS/pkg/m.py" "$WS/.env"
    NOT_WSL="$WORK/proc-version"
    echo "Linux version 6.1.0 (gcc)" > "$NOT_WSL"
}

teardown() {
    teardown_workdir
}

# check [VAR=value…]: run the script in the workspace with a controlled environment
check() {
    cd "$WS" || return 1
    run env -u PYTHONPYCACHEPREFIX HOME="$WORK/home" SHELL=/bin/bash \
        PYCACHE_CHECK_PROC_VERSION="$NOT_WSL" "$@" "$BASH_UNDER_TEST" "$SHARED/pycache-check.sh"
}

@test "unset: warns with the command for ~/.profile (bash without .bash_profile); exit 0" {
    check
    [ "$status" -eq 0 ]
    output_has "WARNING PYTHONPYCACHEPREFIX is not set on this host"
    output_has "pkg/m.py"
    output_has "echo 'export PYTHONPYCACHEPREFIX=\"\$HOME/.cache/pycache\"' >> \$HOME/.profile"
    output_has "DEVCONTAINER_PYCACHE_WARN=0"
    not_grep -e 'setx' <<< "$output"
}

@test "shells: bash with .bash_profile, zsh, fish, unknown" {
    touch "$WORK/home/.bash_profile"
    check
    output_has ">> \$HOME/.bash_profile"
    check SHELL=/usr/bin/zsh
    output_has ">> \$HOME/.zshenv"
    check SHELL=/usr/bin/fish
    output_has "set -Ux PYTHONPYCACHEPREFIX \$HOME/.cache/pycache"
    check SHELL=/bin/dash
    output_has ">> \$HOME/.profile"
}

# fake_cmd <name> <stdout>: a stub on PATH that prints <stdout>
fake_cmd() {
    mkdir -p "$WORK/bin"
    printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$2" > "$WORK/bin/$1"
    chmod +x "$WORK/bin/$1"
}

@test "SHELL unset: login shell from getent, else dscl, else ~/.profile" {
    fake_cmd getent "me:x:1000:1000::/home/me:/usr/bin/zsh"
    fake_cmd dscl "UserShell: /opt/homebrew/bin/fish"
    check SHELL= PATH="$WORK/bin:$PATH"
    output_has ">> \$HOME/.zshenv"
    fake_cmd getent "" # no entry (macOS has no getent): dscl
    check SHELL= PATH="$WORK/bin:$PATH"
    output_has "set -Ux PYTHONPYCACHEPREFIX"
    fake_cmd dscl ""
    check SHELL= PATH="$WORK/bin:$PATH"
    [ "$status" -eq 0 ]
    output_has ">> \$HOME/.profile"
}

@test "the printed command works: pasted into a shell it sets the variable outside the workspace" {
    check
    cmd="$(sed -n 's/^    \(echo .*\)$/\1/p' <<< "$output")"
    [ -n "$cmd" ]
    HOME="$WORK/home" bash -c "$cmd"
    [ "$(HOME="$WORK/home" bash -c '. "$HOME/.profile"; echo "$PYTHONPYCACHEPREFIX"')" = "$WORK/home/.cache/pycache" ]
    check PYTHONPYCACHEPREFIX="$WORK/home/.cache/pycache"
    [ -z "$output" ]
}

@test "WSL: also prints the Windows command" {
    echo "Linux version 5.15.153.1-microsoft-standard-WSL2" > "$NOT_WSL"
    check
    output_has 'setx PYTHONPYCACHEPREFIX "%LOCALAPPDATA%\pycache"'
}

@test "set outside the workspace: silent (also when the dir doesn't exist yet)" {
    check PYTHONPYCACHEPREFIX="$WORK/home/.cache/pycache"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "inside the workspace or relative: warns" {
    mkdir -p "$WS/.cache"
    check PYTHONPYCACHEPREFIX="$WS/.cache"
    [ "$status" -eq 0 ]
    output_has "is inside the workspace"
    check PYTHONPYCACHEPREFIX="$WS/not-yet"
    output_has "is inside the workspace"
    ln -s "$WS/.cache" "$WORK/link"
    check PYTHONPYCACHEPREFIX="$WORK/link"
    output_has "is inside the workspace"
    check PYTHONPYCACHEPREFIX=.pycache
    output_has "is relative"
}

@test "no Python files (outside .git and node_modules): silent" {
    rm "$WS/pkg/m.py"
    mkdir -p "$WS/.git/hooks" "$WS/web/node_modules/x"
    touch "$WS/.git/hooks/h.py" "$WS/web/node_modules/x/gyp.py"
    check
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "opt-out: only DEVCONTAINER_PYCACHE_WARN=0 silences it" {
    echo "DEVCONTAINER_PYCACHE_WARN=0" > "$WS/.env"
    check
    [ -z "$output" ]
    for v in "DEVCONTAINER_PYCACHE_WARN=1" "# DEVCONTAINER_PYCACHE_WARN=0" "DEVCONTAINER_PYCACHE_WARN=00"; do
        echo "$v" > "$WS/.env"
        check
        output_has "WARNING PYTHONPYCACHEPREFIX is not set"
    done
}

@test "--prefix-ok: silent; 0 only for an absolute prefix outside the workspace (opt-out and .py don't matter)" {
    rm "$WS/pkg/m.py"
    echo "DEVCONTAINER_PYCACHE_WARN=0" > "$WS/.env"
    cd "$WS" || return 1
    run env PYTHONPYCACHEPREFIX="$WORK/home/.cache/pycache" "$BASH_UNDER_TEST" "$SHARED/pycache-check.sh" --prefix-ok
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    for v in "" ".pyc" "$WS/x"; do
        run env PYTHONPYCACHEPREFIX="$v" "$BASH_UNDER_TEST" "$SHARED/pycache-check.sh" --prefix-ok
        [ "$status" -eq 1 ] || { echo "PYTHONPYCACHEPREFIX='$v': status $status" >&2; return 1; }
        [ -z "$output" ] || { echo "PYTHONPYCACHEPREFIX='$v': output $output" >&2; return 1; }
    done
}

@test "negative control: output_has rejects a real warning that lacks the text" {
    check SHELL=/usr/bin/zsh
    output_has "WARNING"
    if output_has ">> \$HOME/.profile" 2> /dev/null; then
        echo "output_has matched text that isn't there" >&2
        return 1
    fi
}

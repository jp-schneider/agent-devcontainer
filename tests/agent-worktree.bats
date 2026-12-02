#!/usr/bin/env bats
# .devcontainer/shared/bin/agent-worktree: Claude Code worktree hooks. Container mode (clones in
# $AGENT_WORKTREES_DIR, push guard, remove/prune) and the host fallback (git worktree next to the repo).

load helpers

setup() {
    setup_workdir
    APP="$WORK/app"
    new_repo "$APP"
    mkdir -p "$APP/.claude"
    echo '{"app": 1}' > "$APP/.claude/settings.json"
    git -C "$APP" add -A
    git -C "$APP" commit -q -m settings
    WT="$WORK/worktrees"
    mkdir -p "$WT"
    AW="$SHARED/bin/agent-worktree"
    export AGENT_WORKTREE_APP="$APP" AGENT_WORKTREES_DIR="$WT" AGENT_WORKTREE_IN_CONTAINER=1
    export AGENT_WORKTREE_IDENTITY="$WORK/identity.gitconfig"
    unset AGENT_WORKTREE_BASE CLAUDE_PROJECT_DIR
}

teardown() {
    teardown_workdir
}

# aw <args…>: run the script; hook <create|remove> <json>: run a hook with JSON on stdin
aw() {
    run "$BASH_UNDER_TEST" "$AW" "$@"
}
hook() {
    run "$BASH_UNDER_TEST" -c 'printf "%s" "$2" | "$0" "$1" hook-'"$1" "$BASH_UNDER_TEST" "$AW" "$2"
}

# commit_in <dir> <file> [<content>]: commit a change to <file>
commit_in() {
    mkdir -p "$(dirname "$1/$2")"
    echo "${3:-x}" > "$1/$2"
    git -C "$1" add -f -- "$2"
    git -C "$1" commit -q -m "change $2"
}

# --- container: create

@test "hook-create: clone in the worktrees dir on worktree-<name> at HEAD of /app; path on stdout" {
    hook create '{"session_id":"s","cwd":"/app","hook_event_name":"WorktreeCreate","name":"bold-oak-a3f2"}'
    [ "$status" -eq 0 ]
    [ "$(tail -n 1 <<< "$output")" = "$WT/bold-oak-a3f2" ]
    [ "$(git -C "$WT/bold-oak-a3f2" symbolic-ref --short HEAD)" = worktree-bold-oak-a3f2 ]
    [ "$(git -C "$WT/bold-oak-a3f2" rev-parse HEAD)" = "$(git -C "$APP" rev-parse HEAD)" ]
    [ "$(git -C "$WT/bold-oak-a3f2" remote get-url origin)" = "$APP" ]
    [ -z "$(git -C "$WT/bold-oak-a3f2" status --porcelain)" ]
}

@test "create: AGENT_WORKTREE_BASE picks another branch; an unknown base fails without leftovers" {
    git -C "$APP" checkout -q -b feature
    commit_in "$APP" f feature
    git -C "$APP" checkout -q main
    AGENT_WORKTREE_BASE=feature aw create a
    [ "$status" -eq 0 ]
    [ "$(cat "$WT/a/f")" = feature ]
    AGENT_WORKTREE_BASE=nope aw create b
    [ "$status" -ne 0 ]
    output_has "base 'nope' is not a commit"
    [ ! -e "$WT/b" ]
}

@test "create: invalid names and an existing clone are refused" {
    for n in "" ../x a/b .hidden a..b 'a b'; do
        aw create "$n"
        [ "$status" -ne 0 ]
    done
    [ -z "$(ls -A "$WT")" ]
    aw create a
    aw create a
    [ "$status" -ne 0 ]
    output_has "exists already"
}

@test "create: host-trusted files come from /app, not from the base commit; clone stays clean" {
    git -C "$APP" checkout -q -b evil
    commit_in "$APP" .claude/settings.json '{"hooks": "evil"}'
    git -C "$APP" checkout -q main
    echo '{"mcpServers": {"m": {}}}' > "$APP/.mcp.json" # untracked in /app
    AGENT_WORKTREE_BASE=evil aw create a
    [ "$status" -eq 0 ]
    [ "$(cat "$WT/a/.claude/settings.json")" = '{"app": 1}' ]
    [ "$(cat "$WT/a/.mcp.json")" = '{"mcpServers": {"m": {}}}' ]
    [ ! -e "$WT/a/.claude/settings.local.json" ]
    [ -z "$(git -C "$WT/a" status --porcelain)" ]
}

@test "create: the host identity is included; none configured when the file is empty" {
    git config -f "$AGENT_WORKTREE_IDENTITY" user.name "Host User"
    git config -f "$AGENT_WORKTREE_IDENTITY" user.email "host@example.com"
    aw create a
    [ "$(git -C "$WT/a" config user.name)" = "Host User" ]
    [ "$(git -C "$WT/a" config user.email)" = host@example.com ]
    : > "$AGENT_WORKTREE_IDENTITY"
    aw create b
    [ -z "$(git -C "$WT/b" config --get include.path)" ]
}

@test "create: .worktreeinclude copies gitignored files listed there, nothing else" {
    printf 'local.cfg\nother.cfg\n' > "$APP/.gitignore"
    echo local.cfg > "$APP/.worktreeinclude"
    git -C "$APP" add .gitignore .worktreeinclude
    git -C "$APP" commit -q -m ignore
    echo L > "$APP/local.cfg"
    echo O > "$APP/other.cfg"
    aw create a
    [ "$(cat "$WT/a/local.cfg")" = L ]
    [ ! -e "$WT/a/other.cfg" ]
}

@test "feature off in the container: create fails with a hint for the user" {
    AGENT_WORKTREES_DIR="" aw create a
    [ "$status" -ne 0 ]
    output_has "DEVCONTAINER_AGENT_WORKTREES=1"
}

# --- container: push

@test "push: the clone's branch becomes a branch in /app" {
    aw create a
    commit_in "$WT/a" src/code.py
    aw push "$WT/a"
    [ "$status" -eq 0 ]
    [ "$(git -C "$APP" rev-parse worktree-a)" = "$(git -C "$WT/a" rev-parse HEAD)" ]
}

@test "push guard: commits touching host-executed or trusted paths are refused, at any depth" {
    for f in .devcontainer/x.sh .vscode/tasks.json sub/.vscode/settings.json .mcp.json .gitmodules sub/.devcontainer/devcontainer.json; do
        rm -rf "$WT/a"
        aw create a
        commit_in "$WT/a" "$f"
        aw push "$WT/a"
        [ "$status" -ne 0 ]
        output_has "refusing to push"
        output_has "$f"
        not_grep -q worktree-a <<< "$(git -C "$APP" branch --list)"
    done
}

@test "push guard: also a change to the skip-worktree settings file, and a change reverted later" {
    aw create a
    git -C "$WT/a" update-index --no-skip-worktree .claude/settings.json
    commit_in "$WT/a" .claude/settings.json '{"hooks": "x"}'
    aw push "$WT/a"
    [ "$status" -ne 0 ]
    output_has ".claude/settings.json"
    rm -rf "$WT/a"
    aw create a
    commit_in "$WT/a" .vscode/settings.json
    git -C "$WT/a" rm -q .vscode/settings.json
    git -C "$WT/a" commit -q -m revert
    aw push "$WT/a"
    [ "$status" -ne 0 ]
}

@test "push: refused outside the worktrees dir, on a detached HEAD, and on the host" {
    aw push "$APP"
    [ "$status" -ne 0 ]
    output_has "not an agent worktree"
    aw create a
    git -C "$WT/a" checkout -q --detach
    aw push "$WT/a"
    [ "$status" -ne 0 ]
    output_has "detached HEAD"
    AGENT_WORKTREE_IN_CONTAINER=0 aw push "$WT/a"
    [ "$status" -ne 0 ]
}

# --- container: remove, list, prune, status

@test "remove: a clean, pushed clone goes; unpushed or uncommitted work is kept unless --force" {
    aw create clean
    aw remove clean
    [ "$status" -eq 0 ]
    [ ! -e "$WT/clean" ]
    aw create ahead
    commit_in "$WT/ahead" a.txt
    aw remove ahead
    [ "$status" -ne 0 ]
    output_has "1 unpushed commit"
    [ -d "$WT/ahead" ]
    aw push "$WT/ahead"
    aw remove ahead
    [ "$status" -eq 0 ]
    aw create dirty
    echo x > "$WT/dirty/new.txt"
    aw remove dirty
    [ "$status" -ne 0 ]
    output_has "uncommitted changes: yes"
    aw remove --force dirty
    [ "$status" -eq 0 ]
    [ ! -e "$WT/dirty" ]
}

@test "hook-remove: takes worktree_path; refuses paths outside the worktrees dir" {
    aw create a
    hook remove "{\"worktree_path\":\"$WT/a\"}"
    [ "$status" -eq 0 ]
    [ ! -e "$WT/a" ]
    hook remove "{\"worktree_path\":\"$APP\"}"
    [ "$status" -ne 0 ]
    [ -d "$APP/.git" ]
    mkdir -p "$WORK/other/x/.git"
    aw remove "$WT/../other/x"
    [ "$status" -ne 0 ]
    [ -d "$WORK/other/x/.git" ]
}

@test "list, prune, status: only clones without unpushed or uncommitted work are pruned" {
    aw status
    [ -z "$output" ]
    aw create keep
    commit_in "$WT/keep" k.txt
    aw create finished
    aw list
    [ "$status" -eq 0 ]
    output_has "keep"
    grep -qE '^finished +worktree-finished +0 +no$' <<< "$output"
    grep -qE '^keep +worktree-keep +1 +no$' <<< "$output"
    aw status
    output_has "2 clone(s)"
    output_has "1 without unpushed"
    aw prune < /dev/null
    [ "$status" -eq 0 ]
    output_has "prune --yes"
    [ -d "$WT/finished" ]
    aw prune --yes
    [ "$status" -eq 0 ]
    [ ! -e "$WT/finished" ]
    [ -d "$WT/keep" ]
}

# --- host fallback

@test "host: hook-create makes a git worktree next to the repo (not inside it), with .worktreeinclude" {
    printf 'local.cfg\n' > "$APP/.gitignore"
    echo local.cfg > "$APP/.worktreeinclude"
    git -C "$APP" add .gitignore .worktreeinclude
    git -C "$APP" commit -q -m ignore
    echo L > "$APP/local.cfg"
    AGENT_WORKTREE_IN_CONTAINER=0 CLAUDE_PROJECT_DIR="$APP" hook create '{"name":"h1"}'
    [ "$status" -eq 0 ]
    D="$WORK/app.worktrees/h1"
    [ "$(tail -n 1 <<< "$output")" = "$D" ]
    [ "$(git -C "$D" rev-parse --path-format=absolute --git-common-dir)" = "$APP/.git" ]
    [ "$(git -C "$D" symbolic-ref --short HEAD)" = worktree-h1 ]
    [ "$(cat "$D/local.cfg")" = L ]
    [ ! -e "$WT/h1" ]
}

@test "host: hook-remove removes the git worktree; refuses one with changes unless forced" {
    AGENT_WORKTREE_IN_CONTAINER=0 CLAUDE_PROJECT_DIR="$APP" aw create h1
    D="$WORK/app.worktrees/h1"
    echo x > "$D/new.txt"
    AGENT_WORKTREE_IN_CONTAINER=0 hook remove "{\"worktree_path\":\"$D\"}"
    [ "$status" -ne 0 ]
    [ -d "$D" ]
    AGENT_WORKTREE_IN_CONTAINER=0 aw remove --force "$D"
    [ "$status" -eq 0 ]
    [ ! -e "$D" ]
    not_grep -q h1 <<< "$(git -C "$APP" worktree list)"
}

@test "hook input without jq (hosts often lack it): the sed fallback reads name and worktree_path" {
    # PATH with everything from the usual dirs except jq
    mkdir -p "$WORK/nojq"
    for f in /usr/local/bin/* /usr/bin/* /bin/*; do
        case "${f##*/}" in jq) continue ;; esac
        # skip dangling symlinks (CI runners have some): with /bin -> usr/bin each name comes
        # twice, and [ -e ] is false for a dangling link, so the second ln -s would fail
        [ -e "$f" ] || continue
        [ -e "$WORK/nojq/${f##*/}" ] || ln -s "$f" "$WORK/nojq/${f##*/}"
    done
    PATH="$WORK/nojq" hook create '{"session_id":"s","name":"no-jq","cwd":"/app"}'
    [ "$status" -eq 0 ]
    [ -d "$WT/no-jq/.git" ]
    PATH="$WORK/nojq" hook remove "{\"session_id\":\"s\",\"worktree_path\":\"$WT/no-jq\"}"
    [ "$status" -eq 0 ]
    [ ! -e "$WT/no-jq" ]
}

@test "uv: a clone's venvs link to \${UV_VENVS_ROOT}-worktrees/<name>; remove and prune delete them" {
    commit_in "$APP" pyproject.toml '[project]'
    commit_in "$APP" libs/a/pyproject.toml '[project]'
    export UV_VENVS_ROOT="$WORK/venvs/ws" UV_PROJECT_ENVIRONMENT=.venv-t.ct
    export AGENT_WORKTREE_LINK_VENVS="$SHARED/toolchains/uv/post-start.sh"
    hook create '{"name": "a"}'
    [ "$status" -eq 0 ]
    [ "${lines[${#lines[@]}-1]}" = "$WT/a" ]
    [ "$(readlink "$WT/a/.venv-t.ct")" = "$WORK/venvs/ws-worktrees/a/root" ]
    [ "$(readlink "$WT/a/libs/a/.venv-t.ct")" = "$WORK/venvs/ws-worktrees/a/libs_a" ]
    [ -z "$(git -C "$WT/a" status --porcelain)" ]
    aw remove a
    [ "$status" -eq 0 ]
    [ ! -e "$WT/a" ] && [ ! -e "$WORK/venvs/ws-worktrees/a" ]
    aw create b
    [ -d "$WORK/venvs/ws-worktrees/b/root" ]
    aw prune --yes
    [ "$status" -eq 0 ]
    [ ! -e "$WT/b" ] && [ ! -e "$WORK/venvs/ws-worktrees/b" ]
}

@test "uv off (no UV_VENVS_ROOT): no venv links, nothing outside the worktrees dir" {
    commit_in "$APP" pyproject.toml '[project]'
    unset UV_VENVS_ROOT
    export AGENT_WORKTREE_LINK_VENVS="$SHARED/toolchains/uv/post-start.sh"
    aw create a
    [ "$status" -eq 0 ]
    [ -z "$(find "$WT/a" -name '.venv*' -print)" ]
    [ ! -e "$WORK/venvs" ]
}

@test "usage: unknown command prints the usage and exits 2" {
    aw bogus
    [ "$status" -eq 2 ]
    output_has "agent-worktree hook-create"
}

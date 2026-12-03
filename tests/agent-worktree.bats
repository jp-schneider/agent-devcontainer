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
    chmod -R u+w "$WORK" 2> /dev/null || true # the read-only submodule tests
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

# --- container: submodules

# with_submodules: /app gets submodule lib (a pyproject.toml, nested submodule inner), initialised,
# and submodule cold, not initialised. The original repos are deleted afterwards, so anything that
# reaches for the .gitmodules URLs fails: checkouts must come from /app (offline).
with_submodules() {
    new_repo "$WORK/inner"
    new_repo "$WORK/lib"
    commit_in "$WORK/lib" pyproject.toml '[project]'
    git -C "$WORK/lib" -c protocol.file.allow=always submodule add -q "$WORK/inner" inner
    git -C "$WORK/lib" commit -q -m inner
    new_repo "$WORK/cold"
    git -C "$APP" -c protocol.file.allow=always submodule add -q "$WORK/lib" lib
    git -C "$APP" -c protocol.file.allow=always submodule update -q --init --recursive
    git -C "$APP" -c protocol.file.allow=always submodule add -q "$WORK/cold" cold
    git -C "$APP" submodule deinit -q -f cold
    git -C "$APP" commit -q -m submodules
    rm -rf "${WORK:?}/inner" "${WORK:?}/lib" "${WORK:?}/cold"
}

# no_branch <repo> <branch>: fails if the branch exists (a bare `! cmd` doesn't fail a bats test)
no_branch() {
    if git -C "$1" rev-parse --verify -q "refs/heads/$2" > /dev/null; then
        echo "unexpected branch $2 in $1" >&2
        return 1
    fi
}

# bump <clone>: commit a change in the clone's checkout of lib and record it in the clone
bump() {
    commit_in "$1/lib" g "${2:-sub change}"
    git -C "$1" add lib
    git -C "$1" commit -q -m "bump lib"
}

@test "submodules: create links those initialised in /app (skip-worktree), others stay empty; commit -a keeps the gitlink" {
    with_submodules
    aw create a
    [ "$status" -eq 0 ]
    [ "$(readlink "$WT/a/lib")" = "$APP/lib" ]
    [ -d "$WT/a/cold" ]
    [ ! -L "$WT/a/cold" ]
    [ -z "$(ls -A "$WT/a/cold")" ]
    [ -z "$(git -C "$WT/a" status --porcelain)" ]
    echo y > "$WT/a/f"
    git -C "$WT/a" commit -q -a -m edit
    [ "$(git -C "$WT/a" ls-tree HEAD lib | cut -c1-6)" = 160000 ]
    not_grep -q WARNING <<< "$output"
}

@test "submodules: create warns when /app's checkout of a submodule isn't the recorded commit" {
    with_submodules
    commit_in "$APP/lib" moved
    aw create a
    [ "$status" -eq 0 ]
    output_has "WARNING submodule lib links to $APP/lib"
}

@test "submodules: isolated checkouts from /app's repositories (offline), at the recorded commit, nested too" {
    with_submodules
    aw create a
    cd "$WT/a"
    aw submodules
    [ "$status" -eq 0 ]
    [ ! -L lib ]
    [ -e lib/.git ]
    [ -e lib/inner/.git ]
    [ "$(git -C lib remote get-url origin)" = "$APP/.git/modules/lib" ]
    [ "$(git -C lib rev-parse HEAD)" = "$(git rev-parse HEAD:lib)" ]
    [ "$(git -C lib/inner rev-parse HEAD)" = "$(git -C lib rev-parse HEAD:inner)" ]
    [ -z "$(git status --porcelain)" ]
    aw submodules lib
    [ "$status" -eq 0 ]
    output_has "checked out already"
}

@test "submodules: not initialised in /app, not a submodule: refused" {
    with_submodules
    aw create a
    cd "$WT/a"
    aw submodules cold
    [ "$status" -eq 1 ]
    output_has "submodule cold is not initialised in $APP"
    aw submodules f
    [ "$status" -eq 1 ]
    output_has "f is not a submodule"
}

@test "submodules: refused while /app's repository of it (or of a nested one) is read-only; the link stays" {
    with_submodules
    aw create a
    cd "$WT/a"
    chmod a-w "$APP/.git/modules/lib/refs/heads"
    aw submodules lib
    [ "$status" -eq 1 ]
    output_has "DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1"
    [ -L lib ]
    chmod u+w "$APP/.git/modules/lib/refs/heads"
    chmod a-w "$APP/.git/modules/lib/modules/inner/objects"
    aw submodules lib
    [ "$status" -eq 1 ]
    output_has "submodule lib/inner: its repository"
    [ -L lib ]
}

@test "submodules: AGENT_WORKTREE_SUBMODULES checks out at creation; a refusal leaves no clone" {
    with_submodules
    AGENT_WORKTREE_SUBMODULES=lib aw create a
    [ "$status" -eq 0 ]
    [ ! -L "$WT/a/lib" ]
    [ -e "$WT/a/lib/.git" ]
    chmod a-w "$APP/.git/modules/lib/refs/heads"
    AGENT_WORKTREE_SUBMODULES=lib aw create b
    [ "$status" -eq 1 ]
    output_has "AGENT_WORKTREE_SUBMODULES"
    [ ! -e "$WT/b" ]
}

@test "submodules push: submodule commits first, as worktree-<name> in /app's repository; then the clone" {
    with_submodules
    aw create a
    cd "$WT/a"
    aw submodules lib
    bump "$WT/a"
    aw push
    [ "$status" -eq 0 ]
    [ "$(git -C "$APP/lib" rev-parse worktree-a)" = "$(git -C lib rev-parse HEAD)" ]
    [ "$(git -C "$APP" rev-parse worktree-a)" = "$(git rev-parse HEAD)" ]
    cd "$WORK"
    aw remove a
    [ "$status" -eq 0 ]
}

@test "submodules push: unchanged checked-out submodules get no branch" {
    with_submodules
    aw create a
    cd "$WT/a"
    aw submodules lib
    commit_in "$WT/a" top
    aw push
    [ "$status" -eq 0 ]
    git -C "$APP" rev-parse --verify -q worktree-a
    no_branch "$APP/lib" worktree-a
}

@test "submodules push: refused before anything is written (read-only repo, guard, unavailable recorded commit)" {
    with_submodules
    aw create a
    cd "$WT/a"
    aw submodules lib
    bump "$WT/a"
    chmod a-w "$APP/.git/modules/lib/refs/heads"
    aw push
    [ "$status" -eq 1 ]
    output_has "submodule lib has new commits, but its repository in $APP is read-only"
    chmod u+w "$APP/.git/modules/lib/refs/heads"
    commit_in lib .vscode/settings.json '{}'
    aw push
    [ "$status" -eq 1 ]
    output_has "submodule lib: commits touch paths"
    git -C lib reset -q --hard HEAD~2
    aw push
    [ "$status" -eq 1 ]
    output_has "lib records commit"
    no_branch "$APP" worktree-a
    no_branch "$APP/lib" worktree-a
}

@test "submodules remove/prune: work only in a checked-out submodule keeps the clone" {
    with_submodules
    aw create a
    cd "$WT/a"
    aw submodules lib
    echo z > lib/untracked
    cd "$WORK"
    aw remove a
    [ "$status" -eq 1 ]
    rm "$WT/a/lib/untracked"
    bump "$WT/a"
    git -C "$WT/a" push -q origin HEAD:refs/heads/elsewhere # the clone itself pushed around the tool
    aw remove a
    [ "$status" -eq 1 ]
    output_has "1 unpushed commit(s)"
    aw prune --yes
    [ -d "$WT/a" ]
}

@test "submodules uv: no venv link through a link into /app; a checked-out submodule gets its own" {
    with_submodules
    export UV_VENVS_ROOT="$WORK/venvs/ws" UV_PROJECT_ENVIRONMENT=.venv-t.ct
    export AGENT_WORKTREE_LINK_VENVS="$SHARED/toolchains/uv/post-start.sh"
    aw create a
    [ "$status" -eq 0 ]
    [ ! -e "$APP/lib/.venv-t.ct" ]
    cd "$WT/a"
    aw submodules lib
    [ "$status" -eq 0 ]
    [ "$(readlink lib/.venv-t.ct)" = "$WORK/venvs/ws-worktrees/a/lib" ]
    [ -z "$(git status --porcelain)" ] && [ -z "$(git -C lib status --porcelain)" ]
}

@test "usage: unknown command prints the usage and exits 2" {
    aw bogus
    [ "$status" -eq 2 ]
    output_has "agent-worktree hook-create"
}

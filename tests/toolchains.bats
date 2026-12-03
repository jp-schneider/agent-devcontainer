#!/usr/bin/env bats
# Toolchain hooks: shared/post-start.sh (dispatch to each toolchain's post-start.sh) and the node
# toolchain's init-host.sh (package dir discovery, generated overlay, mount points, host dirs).
# The latex toolchain is in latex.bats.

load helpers

setup() {
    setup_workdir
    fake_docker
    unset AGENT_WORKTREES_DIR # set in containers with agent worktrees on; post-start.sh would print their summary
    WS="$WORK/ws"
    GEN="$WS/.devcontainer/.generated"
    mkdir -p "$GEN"
    : > "$GEN/mountpoints.txt"
    printf 'WORKTREE_NAME=ws\nRESOURCE_PREFIX=agent-sandbox\n' > "$WORK/env"
}

teardown() {
    teardown_workdir
}

# node_init: runs the node init-host.sh from the workspace root, like initialize.sh
node_init() {
    cd "$WS"
    run "$BASH_UNDER_TEST" "$SHARED/toolchains/node/init-host.sh" "$WORK/env"
}

pkg() {
    mkdir -p "$WS/$1"
    echo '{}' > "$WS/$1/package.json"
}

@test "post-start: runs each toolchain's hook in DEVCONTAINER_TOOLCHAINS order, past failures" {
    mkdir -p "$WORK/shared/toolchains/a" "$WORK/shared/toolchains/b" "$WORK/shared/toolchains/c"
    cp "$SHARED/post-start.sh" "$WORK/shared/"
    echo 'echo a >> "$LOG"; exit 3' > "$WORK/shared/toolchains/a/post-start.sh"
    echo 'echo c >> "$LOG"' > "$WORK/shared/toolchains/c/post-start.sh"
    export LOG="$WORK/hooks.log"
    DEVCONTAINER_TOOLCHAINS="c b a" run "$BASH_UNDER_TEST" "$WORK/shared/post-start.sh"
    [ "$status" -eq 0 ]
    [ "$(tr '\n' ' ' < "$LOG")" = "c a " ]
    output_has "WARNING a/post-start.sh failed (exit 3)"
}

@test "post-start: no toolchains is a no-op" {
    DEVCONTAINER_TOOLCHAINS="" run "$BASH_UNDER_TEST" "$SHARED/post-start.sh"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "node init-host: creates the shared volumes with the resource prefix" {
    node_init
    [ "$status" -eq 0 ]
    grep -qx 'docker volume create agent-sandbox-node-fnm' "$WORK/docker.log"
    grep -qx 'docker volume create agent-sandbox-node-cache' "$WORK/docker.log"
}

@test "node init-host: no package.json gives an empty overlay and no mount points" {
    node_init
    [ "$status" -eq 0 ]
    grep -qx 'services: {}' "$GEN/compose.node.yml"
    [ ! -s "$GEN/mountpoints.txt" ]
    [ ! -e "$WS/node_modules" ]
}

@test "node init-host: one volume per package dir; skips node_modules and hidden dirs" {
    pkg .
    pkg packages/a
    pkg packages/@scope/b
    pkg node_modules/dep
    pkg packages/a/node_modules/dep
    pkg .next
    pkg .claude/x
    node_init
    [ "$status" -eq 0 ]
    [ "$(tr '\n' ' ' < "$GEN/mountpoints.txt")" \
        = "/app/node_modules /app/packages/@scope/b/node_modules /app/packages/a/node_modules " ]
    Y="$GEN/compose.node.yml"
    grep -qx '        target: /app/node_modules' "$Y"
    grep -qx '        source: nm-packages_-scope_b' "$Y"
    grep -qxF '    name: ${RESOURCE_PREFIX:-agent-sandbox}-${WORKTREE_NAME:-project}-nm-root' "$Y"
    grep -qxF '    name: ${RESOURCE_PREFIX:-agent-sandbox}-${WORKTREE_NAME:-project}-nm-packages_a' "$Y"
    [ "$(grep -c 'type: volume' "$Y")" = 3 ]
    not_grep -e 'dep' -e '\.next' -e '\.claude/' "$Y"
    # Host mount points exist (so Docker doesn't create them root-owned)
    [ -d "$WS/packages/a/node_modules" ]
    [ -d "$WS/packages/@scope/b/node_modules" ]
}

@test "node init-host: the overlay is valid YAML with the expected mounts" {
    if python3 -c 'import yaml' 2> /dev/null; then
        py() { python3 "$@"; }
    elif command -v uv > /dev/null; then
        py() { uv run -q --with pyyaml python "$@"; }
    else
        skip "neither python3 with PyYAML nor uv available"
    fi
    pkg .
    pkg packages/a
    node_init
    run py -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
for v in d["services"]["claude-code"]["volumes"]:
    print(v["source"], v["target"], d["volumes"][v["source"]]["name"])' "$GEN/compose.node.yml"
    [ "$status" -eq 0 ]
    output_has 'nm-root /app/node_modules ${RESOURCE_PREFIX:-agent-sandbox}-${WORKTREE_NAME:-project}-nm-root'
    output_has 'nm-packages_a /app/packages/a/node_modules'
}

@test "node init-host: leaves an existing host node_modules alone, skips unsafe paths and symlinks" {
    pkg .
    mkdir -p "$WS/node_modules/hostdep"
    pkg 'with space'
    pkg linked
    ln -s /tmp "$WS/linked/node_modules"
    node_init
    [ "$status" -eq 0 ]
    [ -d "$WS/node_modules/hostdep" ]
    output_has "skipping package dir 'with space'"
    output_has "skipping linked/node_modules"
    [ "$(cat "$GEN/mountpoints.txt")" = "/app/node_modules" ]
}

@test "node init-host: colliding volume names are skipped, not merged" {
    pkg a/b
    pkg a_b
    node_init
    [ "$status" -eq 0 ]
    output_has "volume name nm-a_b already used"
    [ "$(grep -c 'type: volume' "$GEN/compose.node.yml")" = 1 ]
}

# uv post-start.sh (venv links into the virtualenvs volume); always with an explicit root, never /app
uv_link() { # <root> [<venvs-dir>]
    UV_VENVS_ROOT="$WORK/venvs" UV_PROJECT_ENVIRONMENT=.venv-t.ct \
        run "$BASH_UNDER_TEST" "$SHARED/toolchains/uv/post-start.sh" "$@"
}

@test "uv post-start: every pyproject dir gets a link into UV_VENVS_ROOT; slugs from the path" {
    R="$WORK/root"
    mkdir -p "$R/libs/a" "$R/.git/x" "$R/web/node_modules/p"
    touch "$R/pyproject.toml" "$R/libs/a/pyproject.toml" "$R/.git/x/pyproject.toml" "$R/web/node_modules/p/pyproject.toml"
    uv_link "$R/"
    [ "$status" -eq 0 ]
    [ "$(readlink "$R/.venv-t.ct")" = "$WORK/venvs/root" ]
    [ "$(readlink "$R/libs/a/.venv-t.ct")" = "$WORK/venvs/libs_a" ]
    [ -d "$WORK/venvs/root" ] && [ -d "$WORK/venvs/libs_a" ]
    [ ! -e "$R/.git/x/.venv-t.ct" ] && [ ! -e "$R/web/node_modules/p/.venv-t.ct" ]
    [ "$(ls "$WORK/venvs" | tr '\n' ' ')" = "libs_a root " ]
}

@test "uv post-start: pyproject.toml files inside venvs (any name) and site-packages get no link" {
    R="$WORK/root"
    mkdir -p "$R/.venv/lib/python3.10/site-packages/pandas" "$R/env/src/pkg" \
        "$R/x/lib/site-packages/p" "$R/venvish"
    touch "$R/pyproject.toml" "$R/.venv/pyvenv.cfg" "$R/.venv/lib/python3.10/site-packages/pandas/pyproject.toml" \
        "$R/env/pyvenv.cfg" "$R/env/src/pkg/pyproject.toml" "$R/x/lib/site-packages/p/pyproject.toml" \
        "$R/venvish/pyproject.toml"
    uv_link "$R"
    [ "$status" -eq 0 ]
    [ -L "$R/.venv-t.ct" ]
    [ -L "$R/venvish/.venv-t.ct" ]
    [ -z "$(find "$R/.venv" "$R/env" "$R/x" -name .venv-t.ct)" ]
    [ "$(ls "$WORK/venvs" | tr '\n' ' ')" = "root venvish " ]
}

@test "uv post-start: an existing link is kept, a real directory is skipped with a warning" {
    R="$WORK/root"
    mkdir -p "$R/a" "$R/b/.venv-t.ct" "$WORK/elsewhere"
    touch "$R/a/pyproject.toml" "$R/b/pyproject.toml"
    ln -s "$WORK/elsewhere" "$R/a/.venv-t.ct"
    uv_link "$R"
    [ "$status" -eq 0 ]
    [ "$(readlink "$R/a/.venv-t.ct")" = "$WORK/elsewhere" ]
    [ -d "$R/b/.venv-t.ct" ] && [ ! -L "$R/b/.venv-t.ct" ]
    output_has "b/.venv-t.ct exists and is not a symlink, skipping"
}

@test "uv post-start: a second argument replaces UV_VENVS_ROOT (agent-worktree clones)" {
    R="$WORK/clone"
    mkdir -p "$R"
    touch "$R/pyproject.toml"
    uv_link "$R" "$WORK/venvs-worktrees/clone"
    [ "$status" -eq 0 ]
    [ "$(readlink "$R/.venv-t.ct")" = "$WORK/venvs-worktrees/clone/root" ]
    [ ! -e "$WORK/venvs" ]
}

@test "uv compose: the uv cache is on the virtualenvs volume (hardlinks need one mount)" {
    Y="$SHARED/toolchains/uv/compose.yml"
    grep -qx '      UV_CACHE_DIR: /home/vscode/.virtualenvs/.uv-cache' "$Y"
    grep -qx '      - virtualenvs:/home/vscode/.virtualenvs' "$Y"
}

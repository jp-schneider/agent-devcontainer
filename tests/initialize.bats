#!/usr/bin/env bats
# .devcontainer/shared/initialize.sh end to end, on a throwaway copy of the repo with a fake docker.

load helpers

setup_file() {
    # One copy of the would-be template per file; each test works on its own copy of that
    TEMPLATE_COPY="$BATS_FILE_TMPDIR/template"
    copy_repo "$TEMPLATE_COPY"
    export TEMPLATE_COPY
}

setup() {
    setup_workdir
    fake_docker
    WS="$WORK/myproj"
    cp -R "$TEMPLATE_COPY" "$WS"
    git -C "$WS" init -q
    git -C "$WS" add -A
    git -C "$WS" commit -q -m init
    GEN="$WS/.devcontainer/.generated"
    printf '# project packages\nffmpeg libsm6   libxext6  # OpenCV\n\ncmake=3.28.3-1build7\n' \
        > "$WS/.devcontainer/apt-packages.txt"
    printf 'nvtop # gpu monitoring\n' > "$WS/.devcontainer/python-uv-gpu/apt-packages.txt"
    printf 'cpu-only-pkg\n' > "$WS/.devcontainer/python-uv-cpu/apt-packages.txt"
}

teardown() {
    teardown_workdir
}

# init <variant> [<toolchain>...]
init() {
    cd "$WS"
    run "$BASH_UNDER_TEST" .devcontainer/shared/initialize.sh "$@"
}

apt_list() {
    tr '\n' ' ' < "$GEN/apt-packages.txt"
}

@test "python-uv-gpu: succeeds and writes all generated files" {
    init python-uv-gpu uv
    [ "$status" -eq 0 ]
    [ -f "$GEN/compose.host.yml" ]
    [ -f "$GEN/compose.protect.yml" ]
    grep -q 'resolved: ok' "$GEN/compose.resolved.yml"
    [ -f "$WS/container.env" ]
    [ -f "$WS/.env" ]
}

@test "apt list: project + started variant, comments and blanks stripped, pins kept" {
    init python-uv-gpu uv
    [ "$(apt_list)" = "ffmpeg libsm6 libxext6 cmake=3.28.3-1build7 nvtop " ]
    init python-uv-cpu uv
    [ "$(apt_list)" = "ffmpeg libsm6 libxext6 cmake=3.28.3-1build7 cpu-only-pkg " ]
}

@test "apt list: the shipped project list (comments only) adds no packages" {
    cp "$REPO_ROOT/.devcontainer/apt-packages.txt" "$WS/.devcontainer/apt-packages.txt"
    rm -f "$WS/.devcontainer/python-uv-gpu/apt-packages.txt"
    init python-uv-gpu uv
    [ "$status" -eq 0 ]
    [ ! -s "$GEN/apt-packages.txt" ]
}

@test "apt list: empty file when there are no lists (Dockerfile COPY still works)" {
    rm -f "$WS/.devcontainer/apt-packages.txt" "$WS/.devcontainer/python-uv-gpu/apt-packages.txt"
    init python-uv-gpu uv
    [ "$status" -eq 0 ]
    [ -f "$GEN/apt-packages.txt" ]
    [ ! -s "$GEN/apt-packages.txt" ]
}

@test "shared/.env: generated values; uv toolchain adds UV_* and creates the shared volume" {
    init python-uv-gpu uv
    E="$WS/.devcontainer/shared/.env"
    grep -qx 'PROJECT_SLUG=myproj' "$E"
    grep -qx "LOCAL_WORKSPACE_FOLDER=$WS" "$E"
    grep -qx "GIT_COMMON_DIR=$WS/.git" "$E"
    grep -qx 'UV_PROJECT_ENVIRONMENT=.venv-myproj.ct' "$E"
    grep -q 'docker volume create claude-code-uv-python-versions' "$WORK/docker.log"
}

@test "workspace is a submodule: GIT_COMMON_DIR is its gitdir in the superproject, pointer relinked" {
    SUP="$WORK/super"
    new_repo "$SUP"
    git -C "$SUP" -c protocol.file.allow=always submodule -q add "$WS" proj
    WS="$SUP/proj"
    init base
    [ "$status" -eq 0 ]
    grep -qx "GIT_COMMON_DIR=$SUP/.git/modules/proj" "$WS/.devcontainer/shared/.env"
    grep -qF -- "-> /app/.git" <<< "$(yaml_mounts "$WS/.devcontainer/.generated/compose.protect.yml")"
    grep -qx "gitdir: $SUP/.git/modules/proj" "$WS/.devcontainer/.generated/git-links/1.git"
}

@test "base variant (no toolchain): no UV_* and no volume creation" {
    init base
    [ "$status" -eq 0 ]
    not_grep '^UV_' "$WS/.devcontainer/shared/.env"
    not_grep 'volume create' "$WORK/docker.log"
}

@test "latex variant: the latex toolchain, overlay listed, shared TeX Live volume created" {
    init latex latex
    [ "$status" -eq 0 ]
    grep -qx 'TOOLCHAINS="latex"' "$WS/.devcontainer/shared/.env"
    case "$output" in *"WARNING toolchain latex"*) false ;; esac
    [ "$(grep 'volume create' "$WORK/docker.log" | cut -d' ' -f4)" = "agent-sandbox-latex-texlive" ]
    [ ! -s "$GEN/mountpoints.txt" ]
}

@test "template-dev variant: project + its dev packages, no toolchain" {
    init template-dev
    [ "$status" -eq 0 ]
    [ "$(apt_list)" = "ffmpeg libsm6 libxext6 cmake=3.28.3-1build7 shellcheck python3-yaml gnupg " ]
    not_grep '^UV_' "$WS/.devcontainer/shared/.env"
}

@test "template-complete-dev variant: every toolchain, no missing overlay, dev packages" {
    echo '{}' > "$WS/package.json"
    init template-complete-dev uv node latex
    [ "$status" -eq 0 ]
    grep -qx 'TOOLCHAINS="uv node latex"' "$WS/.devcontainer/shared/.env"
    case "$output" in *"WARNING toolchain"*) false ;; esac
    [ "$(grep 'volume create' "$WORK/docker.log" | cut -d' ' -f4 | tr '\n' ' ')" \
        = "claude-code-uv-python-versions agent-sandbox-node-fnm agent-sandbox-node-cache agent-sandbox-latex-texlive " ]
    [ "$(apt_list)" = "ffmpeg libsm6 libxext6 cmake=3.28.3-1build7 shellcheck python3-yaml gnupg " ]
}

@test ".env: only DEVCONTAINER_* lines reach compose, unchanged; can't override generated keys" {
    printf '# host config\nDATA_PATH=/home/me/data\nAPI_SECRET=s3cr3t\nDEVCONTAINER_DATA_PATH=/mnt/storage/data\nDEVCONTAINER_LOCAL_WORKSPACE_FOLDER=/evil\n' \
        > "$WS/.env"
    init python-uv-gpu uv
    E="$WS/.devcontainer/shared/.env"
    grep -qx 'DEVCONTAINER_DATA_PATH=/mnt/storage/data' "$E"
    not_grep -e '^DATA_PATH=' -e 's3cr3t' -e 'host config' "$E"
    grep -qx 'DEVCONTAINER_LOCAL_WORKSPACE_FOLDER=/evil' "$E"
    [ "$(grep -c '^LOCAL_WORKSPACE_FOLDER=' "$E")" = 1 ]
    grep -qx "LOCAL_WORKSPACE_FOLDER=$WS" "$E"
}

@test "agent worktrees on: worktree hooks land in settings.local.json and survive protect-paths" {
    echo 'DEVCONTAINER_AGENT_WORKTREES=1' > "$WS/.env"
    rm -f "$WS/.claude/settings.local.json"
    init python-uv-gpu uv
    [ "$status" -eq 0 ]
    grep -q '"WorktreeCreate"' "$WS/.claude/settings.local.json"
    grep -q 'settings.local.json' "$GEN/compose.protect.yml"
}

@test "agent worktrees on, unmergeable settings.local.json: initialize fails" {
    echo 'DEVCONTAINER_AGENT_WORKTREES=1' > "$WS/.env"
    echo '{"hooks": {"Stop": []}}' > "$WS/.claude/settings.local.json"
    init python-uv-gpu uv
    [ "$status" -ne 0 ]
    output_has 'claude-hooks: ERROR'
}

@test "compose order passed to docker: toolchain, compose.project.yml, then generated" {
    init python-uv-gpu uv
    v=".devcontainer/python-uv-gpu/.."
    grep -qF -- "-f $v/shared/toolchains/uv/compose.yml -f $v/compose.project.yml -f $v/.generated/compose.host.yml -f $v/.generated/compose.protect.yml config" \
        "$WORK/docker.log"
}

@test "resolved config is masked in the protect overlay" {
    init python-uv-gpu uv
    grep -q 'compose.resolved.yml' "$GEN/compose.protect.yml"
}

@test "pycache check: warns without PYTHONPYCACHEPREFIX, start still succeeds; opt-out silences it" {
    touch "$WS/run.py"
    PYTHONPYCACHEPREFIX='' init python-uv-gpu uv
    [ "$status" -eq 0 ]
    output_has "pycache-check: WARNING PYTHONPYCACHEPREFIX is not set"
    [ -d "$WS/__pycache__" ] # read-only placeholder from protect-paths
    echo "DEVCONTAINER_PYCACHE_WARN=0" >> "$WS/.env"
    PYTHONPYCACHEPREFIX='' init python-uv-gpu uv
    [ "$status" -eq 0 ]
    not_grep -e 'pycache-check' <<< "$output"
}

@test ".env.example shows the defaults: its settings uncommented give the same start as an empty .env" {
    touch "$WS/run.py" "$WS/container.env"
    : > "$WS/.env"
    PYTHONPYCACHEPREFIX='' init python-uv-gpu uv
    [ "$status" -eq 0 ]
    for f in compose.protect.yml compose.host.yml; do cp "$GEN/$f" "$WORK/empty.$f"; done
    empty_out="$output"
    # every setting with a concrete value (not "<…>") becomes an active line
    sed -n 's/^#\(DEVCONTAINER_[A-Z_]*=[^<]*\)$/\1/p' "$WS/.env.example" > "$WS/.env"
    [ -s "$WS/.env" ]
    PYTHONPYCACHEPREFIX='' init python-uv-gpu uv
    [ "$status" -eq 0 ]
    for f in compose.protect.yml compose.host.yml; do
        cmp "$WORK/empty.$f" "$GEN/$f" || { diff "$WORK/empty.$f" "$GEN/$f" >&2; return 1; }
    done
    [ "$output" = "$empty_out" ] || { diff <(echo "$empty_out") <(echo "$output") >&2; return 1; }
}

@test "negative control: a planted repo makes initialize fail" {
    git init -q "$WS/planted"
    init python-uv-gpu uv
    [ "$status" -ne 0 ]
    output_has "ABORT"
}

@test "toolchains: list and resource prefix in shared/.env; mountpoints.txt always written" {
    init python-uv-gpu uv
    E="$WS/.devcontainer/shared/.env"
    grep -qx 'TOOLCHAINS="uv"' "$E"
    grep -qx 'RESOURCE_PREFIX=agent-sandbox' "$E"
    [ -f "$GEN/mountpoints.txt" ]
    [ ! -s "$GEN/mountpoints.txt" ]
    init base
    grep -qx 'TOOLCHAINS=""' "$E"
    [ -f "$GEN/mountpoints.txt" ]
}

@test "git identity for agent worktrees: the host's user.name/email, empty file when unset" {
    git -C "$WS" config user.name "Host User"
    git -C "$WS" config user.email host@example.com
    init base
    [ "$status" -eq 0 ]
    [ "$(git config -f "$GEN/git-identity.gitconfig" user.name)" = "Host User" ]
    [ "$(git config -f "$GEN/git-identity.gitconfig" user.email)" = host@example.com ]
    git -C "$WS" config --unset user.name
    git -C "$WS" config --unset user.email
    init base
    [ "$status" -eq 0 ]
    [ -f "$GEN/git-identity.gitconfig" ]
    [ ! -s "$GEN/git-identity.gitconfig" ]
}

@test "toolchains: several run their init-host.sh in the given order" {
    echo '{}' > "$WS/package.json"
    init python-uv-cpu uv node
    [ "$status" -eq 0 ]
    grep -qx 'TOOLCHAINS="uv node"' "$WS/.devcontainer/shared/.env"
    grep -q '^UV_PROJECT_ENVIRONMENT=' "$WS/.devcontainer/shared/.env"
    [ "$(grep 'volume create' "$WORK/docker.log" | cut -d' ' -f4 | tr '\n' ' ')" \
        = "claude-code-uv-python-versions agent-sandbox-node-fnm agent-sandbox-node-cache " ]
    grep -qx '/app/node_modules' "$GEN/mountpoints.txt"
    [ -f "$GEN/compose.node.yml" ]
}

@test "toolchains: warns when a toolchain's compose.yml is not in the variant's compose list" {
    init python-uv-cpu uv node
    output_has "WARNING toolchain node: shared/toolchains/node/compose.yml is not in the dockerComposeFile list of python-uv-cpu"
    case "$output" in *"WARNING toolchain uv"*) false ;; esac
}

@test "toolchains: an unknown toolchain aborts" {
    init python-uv-cpu uv nodee
    [ "$status" -ne 0 ]
    output_has "unknown toolchain 'nodee'"
}

@test "nested engine off: no docker info call, no engine in the host overlay" {
    init base
    [ "$status" -eq 0 ]
    not_grep '^docker info' "$WORK/docker.log"
    not_grep 'nested-engine' "$GEN/compose.host.yml"
}

@test "nested engine on with sysbox-runc: start succeeds with a warning, engine in the host overlay" {
    echo "DEVCONTAINER_NESTED_ENGINE=1" > "$WS/.env"
    FAKE_DOCKER_RUNTIMES="io.containerd.runc.v2 runc sysbox-runc " init base
    [ "$status" -eq 0 ]
    output_has "WARNING nested container engine on"
    grep -qx '  nested-engine:' "$GEN/compose.host.yml"
    grep -qx '    runtime: sysbox-runc' "$GEN/compose.host.yml"
}

@test "nested engine on without sysbox-runc (or no docker answer): the start aborts before compose" {
    echo "DEVCONTAINER_NESTED_ENGINE=1" > "$WS/.env"
    for r in "io.containerd.runc.v2 runc " "" "sysbox-runc-old runc "; do
        rm -f "$GEN/compose.host.yml"
        FAKE_DOCKER_RUNTIMES="$r" init base
        [ "$status" -eq 1 ]
        output_has "needs the sysbox-runc runtime"
        [ ! -e "$GEN/compose.host.yml" ]
    done
}

@test "nested engine on with the docker-proxy overlay in the variant: the start aborts" {
    echo "DEVCONTAINER_NESTED_ENGINE=1" > "$WS/.env"
    # sed -i.bak: BSD sed (macOS) needs a suffix argument for -i, GNU accepts it too
    sed -i.bak 's|"../shared/compose.core.yml",|&\n    "../shared/compose.docker-proxy.yml",|' "$WS/.devcontainer/base/devcontainer.json" \
        && rm "$WS/.devcontainer/base/devcontainer.json.bak"
    grep -q 'compose.docker-proxy.yml' "$WS/.devcontainer/base/devcontainer.json"
    FAKE_DOCKER_RUNTIMES="runc sysbox-runc " init base
    [ "$status" -eq 1 ]
    output_has "can't be combined (both set DOCKER_HOST)"
}

#!/usr/bin/env bats
# .devcontainer/shared/host-override.sh: WSL detection → compose.host.yml.

load helpers

setup() {
    setup_workdir
    mkdir -p "$WORK/wsl-lib"
    echo "Linux version 6.18.40.1-microsoft-standard-WSL2 (root@host) #1 SMP" > "$WORK/proc-wsl"
    echo "Linux version 6.8.0-45-generic (buildd@lcy02) #45-Ubuntu SMP" > "$WORK/proc-generic"
}

teardown() {
    teardown_workdir
}

# override <proc-version-file> <wsl-lib-dir>: run the script; writes $WORK/out/compose.host.yml
override() {
    run env PROC_VERSION="$1" WSL_LIB_DIR="$2" \
        "$BASH_UNDER_TEST" "$SHARED/host-override.sh" "$WORK/out/compose.host.yml"
}

@test "WSL kernel + WSL libs: mounts /usr/lib/wsl read-only" {
    override "$WORK/proc-wsl" "$WORK/wsl-lib"
    [ "$status" -eq 0 ]
    grep -qF -- '- /usr/lib/wsl:/usr/lib/wsl:ro' "$WORK/out/compose.host.yml"
}

@test "generic kernel: empty overlay" {
    override "$WORK/proc-generic" "$WORK/wsl-lib"
    [ "$status" -eq 0 ]
    grep -qx 'services: {}' "$WORK/out/compose.host.yml"
    not_grep 'usr/lib/wsl' "$WORK/out/compose.host.yml"
}

@test "WSL kernel but no WSL libs dir: empty overlay (no mount of a missing path)" {
    override "$WORK/proc-wsl" "$WORK/does-not-exist"
    [ "$status" -eq 0 ]
    grep -qx 'services: {}' "$WORK/out/compose.host.yml"
}

@test "agent worktrees: off by default and with =0; =1 adds the volume at /worktrees and its env" {
    for v in "" "DEVCONTAINER_AGENT_WORKTREES=0"; do
        echo "$v" > "$WORK/env"
        ENV_FILE="$WORK/env" override "$WORK/proc-generic" "$WORK/wsl-lib"
        grep -qx 'services: {}' "$WORK/out/compose.host.yml"
    done
    echo "DEVCONTAINER_AGENT_WORKTREES=1" > "$WORK/env"
    ENV_FILE="$WORK/env" override "$WORK/proc-generic" "$WORK/wsl-lib"
    [ "$status" -eq 0 ]
    output_has "agent worktrees on"
    grep -qxF -- '      - agent-worktrees:/worktrees' "$WORK/out/compose.host.yml"
    grep -qxF -- '      AGENT_WORKTREES_DIR: /worktrees' "$WORK/out/compose.host.yml"
    grep -qxF -- '    name: ${RESOURCE_PREFIX:-agent-sandbox}-${WORKTREE_NAME:-project}-worktrees' "$WORK/out/compose.host.yml"
    not_grep 'usr/lib/wsl' "$WORK/out/compose.host.yml"
}

@test "agent worktrees + WSL: both in one overlay" {
    echo "DEVCONTAINER_AGENT_WORKTREES=1" > "$WORK/env"
    ENV_FILE="$WORK/env" override "$WORK/proc-wsl" "$WORK/wsl-lib"
    grep -qF -- '- /usr/lib/wsl:/usr/lib/wsl:ro' "$WORK/out/compose.host.yml"
    grep -qF -- '- agent-worktrees:/worktrees' "$WORK/out/compose.host.yml"
}

@test "all overlays parse as compose YAML with a services mapping (and the volume when on)" {
    echo "DEVCONTAINER_AGENT_WORKTREES=1" > "$WORK/env-on"
    : > "$WORK/env-off"
    for e in env-on env-off; do for p in proc-wsl proc-generic; do
        ENV_FILE="$WORK/$e" override "$WORK/$p" "$WORK/wsl-lib"
        if python3 -c 'import yaml' 2> /dev/null; then py=(python3); else py=(uv run -q --with pyyaml python); fi
        "${py[@]}" -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
assert isinstance(d["services"], dict)
if sys.argv[2] == "env-on":
    assert "agent-worktrees:/worktrees" in d["services"]["claude-code"]["volumes"], d
    assert d["services"]["claude-code"]["environment"]["AGENT_WORKTREES_DIR"] == "/worktrees"
    assert "agent-worktrees" in d["volumes"]' "$WORK/out/compose.host.yml" "$e"
    done; done
}

@test "both overlays parse as compose YAML with a services mapping" {
    for p in proc-wsl proc-generic; do
        override "$WORK/$p" "$WORK/wsl-lib"
        if python3 -c 'import yaml' 2> /dev/null; then py=(python3); else py=(uv run -q --with pyyaml python); fi
        "${py[@]}" -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); assert isinstance(d["services"], dict)' \
            "$WORK/out/compose.host.yml"
    done
}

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

# yaml_check <file> <python-asserts> [<arg>…]: parse with a loader that rejects duplicate keys (PyYAML
# keeps the last one silently), then run the asserts with the document as d (args: sys.argv[2:])
yaml_check() {
    if python3 -c 'import yaml' 2> /dev/null; then py=(python3); else py=(uv run -q --with pyyaml python); fi
    "${py[@]}" -c 'import sys, yaml
class L(yaml.SafeLoader): pass
def mapping(loader, node, deep=False):
    keys = [loader.construct_object(k, deep=deep) for k, _ in node.value]
    dup = {k for k in keys if keys.count(k) > 1}
    assert not dup, "duplicate keys: %s" % dup
    return loader.construct_mapping(node, deep)
L.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, mapping)
d = yaml.load(open(sys.argv[1]), Loader=L)
'"$2" "$1" "${@:3}"
}

@test "nested engine: off by default and with =0; =1 adds the service, the env and build args for claude-code" {
    for v in "" "DEVCONTAINER_NESTED_ENGINE=0" "DEVCONTAINER_NESTED_ENGINE=1 "; do
        echo "$v" > "$WORK/env"
        ENV_FILE="$WORK/env" override "$WORK/proc-generic" "$WORK/wsl-lib"
        grep -qx 'services: {}' "$WORK/out/compose.host.yml"
    done
    echo "DEVCONTAINER_NESTED_ENGINE=1" > "$WORK/env"
    ENV_FILE="$WORK/env" override "$WORK/proc-generic" "$WORK/wsl-lib"
    [ "$status" -eq 0 ]
    output_has "nested container engine on"
    yaml_check "$WORK/out/compose.host.yml" '
cc, e = d["services"]["claude-code"], d["services"]["nested-engine"]
assert cc["environment"] == {"DOCKER_HOST": "tcp://nested-engine:2375"}, cc
assert cc["build"]["args"] == {"DOCKER_CLI": "1", "DOCKER_COMPOSE": "1"}, cc
assert cc["depends_on"] == ["nested-engine"], cc
assert e["runtime"] == "sysbox-runc", e
assert e["image"].startswith("docker@sha256:"), e
assert e["volumes"] == ["nested-engine-data:/var/lib/docker"], e
assert e["networks"] == ["dev"] and e["environment"] == {"DOCKER_TLS_CERTDIR": ""}, e
assert e["container_name"] == "${RESOURCE_PREFIX:-agent-sandbox}-${WORKTREE_NAME:-project}-engine", e
assert d["volumes"]["nested-engine-data"]["name"] == "${RESOURCE_PREFIX:-agent-sandbox}-${WORKTREE_NAME:-project}-engine-data"
assert "mem_limit" in e and "pids_limit" in e, e'
}

@test "nested engine: nothing that widens access (no privileged, capabilities, ports, host mounts, /app)" {
    echo "DEVCONTAINER_NESTED_ENGINE=1" > "$WORK/env"
    ENV_FILE="$WORK/env" override "$WORK/proc-wsl" "$WORK/wsl-lib"
    yaml_check "$WORK/out/compose.host.yml" '
e = d["services"]["nested-engine"]
allowed = {"image", "container_name", "runtime", "environment", "volumes", "networks", "mem_limit", "pids_limit"}
assert set(e) <= allowed, set(e) - allowed
assert all(not v.startswith(("/", ".", "~", "$")) for v in e["volumes"]), e["volumes"]'
}

@test "every combination of WSL, agent worktrees and nested engine: valid YAML, each key once" {
    for wt in 0 1; do for en in 0 1; do for p in proc-wsl proc-generic; do
        printf 'DEVCONTAINER_AGENT_WORKTREES=%s\nDEVCONTAINER_NESTED_ENGINE=%s\n' "$wt" "$en" > "$WORK/env"
        ENV_FILE="$WORK/env" override "$WORK/$p" "$WORK/wsl-lib"
        [ "$status" -eq 0 ]
        yaml_check "$WORK/out/compose.host.yml" '
import sys
wt, en, wsl = sys.argv[2] == "1", sys.argv[3] == "1", sys.argv[4] == "proc-wsl"
s = d["services"]
if not (wt or en or wsl):
    assert s == {}, d
    sys.exit()
cc = s["claude-code"]
assert ("nested-engine" in s) == en and ("nested-engine-data" in d.get("volumes", {})) == en, d
assert ("agent-worktrees:/worktrees" in cc.get("volumes", [])) == wt, d
assert ("/usr/lib/wsl:/usr/lib/wsl:ro" in cc.get("volumes", [])) == wsl, d
assert ("AGENT_WORKTREES_DIR" in cc.get("environment", {})) == wt, d
assert ("DOCKER_HOST" in cc.get("environment", {})) == en, d' "$wt" "$en" "$p" || {
            echo "failed: worktrees=$wt engine=$en $p" >&2
            return 1
        }
    done; done; done
}

@test "negative control: yaml_check rejects a duplicate key and a failing assert" {
    printf 'services:\n  a:\n    environment:\n      X: 1\n    environment:\n      Y: 2\n' > "$WORK/dup.yml"
    ! yaml_check "$WORK/dup.yml" 'pass' 2> /dev/null
    printf 'services: {}\n' > "$WORK/ok.yml"
    yaml_check "$WORK/ok.yml" 'assert d["services"] == {}'
    ! yaml_check "$WORK/ok.yml" 'assert d["services"] == {"x": 1}' 2> /dev/null
}

#!/usr/bin/env bats
# .devcontainer/shared/claude-hooks.sh: Claude Code's worktree hooks in .claude/settings.local.json
# when agent worktrees are on, without a JSON tool.

load helpers

setup() {
    setup_workdir
    cd "$WORK" || return 1
    mkdir .claude
    LOCAL="$WORK/.claude/settings.local.json"
    echo 'DEVCONTAINER_AGENT_WORKTREES=1' > .env
}

teardown() {
    teardown_workdir
}

hooks() {
    run "$BASH_UNDER_TEST" "$SHARED/claude-hooks.sh"
}

# json_get <file> <python expression on d>: prints it; fails if the file isn't valid JSON
json_get() {
    python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2]), sort_keys=True))' "$1" "$2"
}

# The written hooks equal the default's hooks section
has_default_hooks() {
    [ "$(json_get "$1" 'd["hooks"]')" = "$(json_get "$SHARED/claude-settings.default.json" 'd["hooks"]')" ]
}

@test "off: nothing written" {
    : > .env
    hooks
    [ "$status" -eq 0 ]
    [ ! -e "$LOCAL" ]
}

@test "off: only the exact opt-in line counts (=0 and comments don't)" {
    printf 'DEVCONTAINER_AGENT_WORKTREES=0\n# DEVCONTAINER_AGENT_WORKTREES=1\n' > .env
    hooks
    [ "$status" -eq 0 ]
    [ ! -e "$LOCAL" ]
}

@test "missing settings.local.json: written with the default's hooks" {
    hooks
    [ "$status" -eq 0 ]
    output_has "added Claude Code's WorktreeCreate/WorktreeRemove hooks"
    has_default_hooks "$LOCAL"
    [ "$(json_get "$LOCAL" 'sorted(d)')" = '["hooks"]' ]
}

@test "missing .claude directory: created" {
    rmdir .claude
    hooks
    [ "$status" -eq 0 ]
    has_default_hooks "$LOCAL"
}

@test "blank and {} files: replaced by the hooks" {
    printf '  \n' > "$LOCAL"
    hooks
    [ "$status" -eq 0 ]
    has_default_hooks "$LOCAL"
    printf '{ }\r\n' > "$LOCAL"
    hooks
    [ "$status" -eq 0 ]
    has_default_hooks "$LOCAL"
}

@test "existing settings without hooks: hooks inserted, everything else kept" {
    cat > "$LOCAL" << 'EOF'
{
  "permissions": {
    "allow": ["Bash(ls:*)", "Read(**/x {y})"]
  },
  "env": {"A": "1"}
}
EOF
    hooks
    [ "$status" -eq 0 ]
    has_default_hooks "$LOCAL"
    [ "$(json_get "$LOCAL" 'd["permissions"]')" = '{"allow": ["Bash(ls:*)", "Read(**/x {y})"]}' ]
    [ "$(json_get "$LOCAL" 'd["env"]')" = '{"A": "1"}' ]
}

@test "existing one-line settings with CRLF and leading blank lines: valid JSON afterwards" {
    printf '\r\n\r\n{"model": "opus"}\r\n' > "$LOCAL"
    hooks
    [ "$status" -eq 0 ]
    has_default_hooks "$LOCAL"
    [ "$(json_get "$LOCAL" 'd["model"]')" = '"opus"' ]
}

@test "written in place: same inode (a running container's bind mount sees it), no temp file left" {
    echo '{"env": {}}' > "$LOCAL"
    before="$(ls -i "$LOCAL" | awk '{print $1}')"
    hooks
    [ "$status" -eq 0 ]
    [ "$(ls -i "$LOCAL" | awk '{print $1}')" = "$before" ]
    [ -z "$(find .claude -name '*.tmp.*')" ]
}

@test "second run: unchanged (idempotent)" {
    echo '{"env": {"A": "1"}}' > "$LOCAL"
    hooks
    cp "$LOCAL" "$WORK/first"
    hooks
    [ "$status" -eq 0 ]
    cmp -s "$LOCAL" "$WORK/first"
}

@test "WorktreeCreate already in settings.json: nothing written" {
    cp "$SHARED/claude-settings.default.json" .claude/settings.json
    hooks
    [ "$status" -eq 0 ]
    [ ! -e "$LOCAL" ]
}

@test "the user's own WorktreeCreate hook in settings.local.json: left alone" {
    echo '{"hooks": {"WorktreeCreate": [{"hooks": [{"type": "command", "command": "mine"}]}]}}' > "$LOCAL"
    cp "$LOCAL" "$WORK/before"
    hooks
    [ "$status" -eq 0 ]
    cmp -s "$LOCAL" "$WORK/before"
}

@test "other hooks present: aborts with instructions, file unchanged" {
    echo '{"hooks": {"Stop": []}, "env": {}}' > "$LOCAL"
    cp "$LOCAL" "$WORK/before"
    hooks
    [ "$status" -eq 1 ]
    output_has 'already has a "hooks" section'
    output_has 'claude-settings.default.json'
    cmp -s "$LOCAL" "$WORK/before"
    [ -z "$(find .claude -name '*.tmp.*')" ]
}

@test "not a JSON object: aborts, file unchanged" {
    for c in '["a"]' '{"a": 1' 'garbage'; do
        printf '%s\n' "$c" > "$LOCAL"
        hooks
        [ "$status" -eq 1 ]
        output_has "doesn't look like a JSON object"
        [ "$(cat "$LOCAL")" = "$c" ]
    done
}

@test "settings.local.json is a directory: aborts" {
    mkdir "$LOCAL"
    hooks
    [ "$status" -eq 1 ]
    output_has 'is not a regular file'
}

@test "initialize.sh calls it before protect-paths.sh and stops when it fails" {
    init="$SHARED/initialize.sh"
    hooks_line="$(grep -n 'claude-hooks.sh' "$init" | cut -d: -f1)"
    protect_line="$(grep -n 'protect-paths.sh .devcontainer' "$init" | cut -d: -f1)"
    [ -n "$hooks_line" ]
    [ "$hooks_line" -lt "$protect_line" ]
    grep -q 'claude-hooks.sh || exit 1' "$init"
}

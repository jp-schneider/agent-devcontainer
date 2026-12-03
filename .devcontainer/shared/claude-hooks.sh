#!/usr/bin/env bash
set -uo pipefail
# Runs on the host from the workspace root (initialize.sh). Bash 3.2 compatible (macOS).
# With agent worktrees on (DEVCONTAINER_AGENT_WORKTREES=1 in .env), makes sure Claude Code's
# WorktreeCreate/WorktreeRemove hooks are registered (shared/bin/agent-worktree): without them
# Claude Code falls back to `git worktree add`, which can't work in the container. Unless a
# WorktreeCreate hook is already set in .claude/settings.json or .claude/settings.local.json, adds
# the hooks to .claude/settings.local.json (gitignored, per machine like .env).
# No JSON tool on the host: the hooks go in as a top-level key right after the opening brace. When
# the file isn't plainly one JSON object, or already has a "hooks" key (merging needs a parser), the
# start aborts with instructions instead and the file stays as it is.
# Usage: claude-hooks.sh   (env: ENV_FILE, default .env)

grep -qx 'DEVCONTAINER_AGENT_WORKTREES=1' "${ENV_FILE:-.env}" 2>/dev/null || exit 0

local_f=.claude/settings.local.json
for f in .claude/settings.json "$local_f"; do
    grep -q '"WorktreeCreate"' "$f" 2>/dev/null && exit 0
done

# The hooks section of claude-settings.default.json, as a top-level key (tests/claude-hooks.bats
# checks that both stay equal)
hooks() {
    cat << 'EOF'
  "hooks": {
    "WorktreeCreate": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "f=/usr/local/bin/agent-worktree; [ -x \"$f\" ] || f=\"$CLAUDE_PROJECT_DIR/.devcontainer/shared/bin/agent-worktree\"; exec bash \"$f\" hook-create"
          }
        ]
      }
    ],
    "WorktreeRemove": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "f=/usr/local/bin/agent-worktree; [ -x \"$f\" ] || f=\"$CLAUDE_PROJECT_DIR/.devcontainer/shared/bin/agent-worktree\"; exec bash \"$f\" hook-remove"
          }
        ]
      }
    ]
  }
EOF
}

# fail <reason>: abort the start with what to do by hand
fail() {
    {
        echo "claude-hooks: ERROR agent worktrees are on (DEVCONTAINER_AGENT_WORKTREES=1), but Claude Code's"
        echo "  worktree hooks aren't registered, and $local_f $1."
        echo "  Copy the \"WorktreeCreate\" and \"WorktreeRemove\" entries of the \"hooks\" section in"
        echo "  .devcontainer/shared/claude-settings.default.json into $local_f (or .claude/settings.json),"
        echo "  then start again. See .devcontainer/docs/customizing.md#how-do-agents-work-in-parallel-worktrees"
    } >&2
    exit 1
}

if [ -e "$local_f" ] && [ ! -f "$local_f" ]; then
    fail "is not a regular file"
fi
content=""
[ -f "$local_f" ] && content="$(cat "$local_f")"
# Without leading and trailing whitespace (CR included)
body="${content#"${content%%[![:space:]]*}"}"
body="${body%"${body##*[![:space:]]}"}"

case "$body" in
    "" | "{"*"}") ;;
    *) fail "doesn't look like a JSON object (it must start with { and end with })" ;;
esac
inner="${body#\{}"
inner="${inner%\}}"
if [ -z "$(printf '%s' "$inner" | tr -d '[:space:]')" ]; then
    # Missing, blank or {}
    new="{
$(hooks)
}"
else
    case "$inner" in
        *'"hooks"'*) fail "already has a \"hooks\" section (merging into it needs a JSON tool)" ;;
    esac
    new="{
$(hooks),${body#\{}"
fi

mkdir -p .claude
# Written in place, not moved: a running container's file bind mount keeps the old inode
tmp="$local_f.tmp.$$"
if ! { printf '%s\n' "$new" > "$tmp" && cat "$tmp" > "$local_f"; }; then
    rm -f "$tmp"
    echo "claude-hooks: ERROR could not write $local_f" >&2
    exit 1
fi
rm -f "$tmp"
echo "claude-hooks: agent worktrees on, added Claude Code's WorktreeCreate/WorktreeRemove hooks to $local_f"

# Troubleshooting

Problems with `update-from-template.sh`: see [updating.md](updating.md#problems).

| Symptom | Cause / fix |
|---|---|
| Start aborts with `protect-paths: ABORT, nested git repositories` | A repo inside the workspace. Remove it, run `git submodule absorbgitdirs`, or allowlist it: add the lines the message prints to `.devcontainer/allowed-nested-git.txt` (the repo's directory, not its `.git`; see [security.md](security.md#protected-paths)). |
| `protect-paths: WARNING, .devcontainer/allowed-nested-git.txt: …` | An allowlist entry is ignored: absolute, contains `..`, or matches no nested repo. Fix or remove the line; see [security.md](security.md#protected-paths). |
| `Read-only file system` / `Device or resource busy` | A protected path; edit it on the host. |
| `container name ... is already in use` | An old container from a different setup. On the host: `docker rm -f claude-code-<folder>`. |
| A package or extension is missing after editing | Rebuild, not just reopen. |
| `node post-start: WARNING …/node_modules has no volume` | A package directory added since the last build. Rebuild. |
| `node post-start: WARNING …/node_modules is not writable` | Its volume was created before the image had the mount point. On the host, `docker volume rm` it (name in `.devcontainer/.generated/compose.node.yml`), then rebuild. |
| A file looks empty in the container | It matches a mask pattern (`shared/mask-patterns.txt`). Add an `!` exception in `.devcontainer/mask-patterns.txt` if the agent should see it. |
| `claude --worktree`: `agent worktrees are off in this container` | Set `DEVCONTAINER_AGENT_WORKTREES=1` in `.env` on the host, then rebuild. See [customizing.md](customizing.md#how-do-agents-work-in-parallel-worktrees). |
| `claude --worktree`: `Error creating worktree: Failed to resolve base branch "HEAD": Claude Code could not confirm that this repository's .git entry belongs to the folder…` | The worktree hooks aren't registered, so Claude Code falls back to `git worktree add`, which can't work in the container. With `DEVCONTAINER_AGENT_WORKTREES=1` in `.env`, the next start adds them to `.claude/settings.local.json`; restart the container. Without it, see [customizing.md](customizing.md#how-do-agents-work-in-parallel-worktrees). |
| `claude-hooks: ERROR agent worktrees are on …, but Claude Code's worktree hooks aren't registered` | `.claude/settings.local.json` has its own `hooks` section or isn't a plain JSON object, so the start can't add the hooks without a JSON tool. Add them by hand (step 2 in [customizing.md](customizing.md#how-do-agents-work-in-parallel-worktrees)), then start again. |
| `agent-worktree: refusing to push: commits touch paths the host executes or trusts` | The listed paths are host-trusted. Make that change yourself on the host, and have the agent drop it from the branch. |
| `agent-worktree: kept /worktrees/<name> …` | The clone has unpushed commits or uncommitted changes. Push them (`agent-worktree push <path>`) or discard them (`agent-worktree remove --force <name>`). |
| `agent-worktree: submodule <path>: its repository in /app is read-only` (or `refusing to push: submodule <path> has new commits, but …`) | Commits in a submodule can't get back into the workspace. Set `DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1` in `.env` on the host and restart. See [customizing.md](customizing.md#how-do-agents-work-in-parallel-worktrees). |
| `agent-worktree: refusing to push: <path> records commit …, which /app's repository of it won't have` | The clone records a submodule commit that exists only somewhere it can't be pushed from (e.g. committed through the symlink, then reset). Have the agent check the submodule out (`agent-worktree submodules <path>`), commit there, and push again. |
| What config is actually used? | `.devcontainer/.generated/compose.resolved.yml` (written at each start). |

## The agent says a file is read-only. How do I change it?

That's intended for:
- `.devcontainer/`
- git hooks/config
- `.claude/settings*.json`, `.mcp.json`
- `.vscode/`

Edit those files on the host, then restart or rebuild if needed.

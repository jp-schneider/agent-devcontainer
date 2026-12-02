You are running inside a Docker DevContainer.

## Network - IMPORTANT
Use container hostnames, NOT localhost:
- The app container is named after the worktree directory (e.g., `platform-feature-branch`)

## Docker Access
None by default: the Docker socket is not mounted and the `docker` CLI is not installed. If the variant enables the
`compose.docker-proxy.yml` overlay, read-only access is available, see
`devcontainer.docker-proxy.md`.

## Node
None by default. If the variant includes the node toolchain (`DEVCONTAINER_TOOLCHAINS` contains
`node`), see `devcontainer.node.md`.

## LaTeX
None by default. If the variant includes the latex toolchain (`DEVCONTAINER_TOOLCHAINS` contains
`latex`), see `devcontainer.latex.md`.

## Local model
None by default. If the variant enables an LM Studio overlay (`LMSTUDIO_BASE_URL` is set), see
`devcontainer.lmstudio.md`.

## Read-only paths (by design)
These are mounted read-only because the host executes or trusts them. Writes fail with
"Read-only file system" or "Device or resource busy". Don't try to work around this; ask the
user to make the change on the host.
- `.devcontainer/` (container setup), unless the user enabled template development mode
- `.git/hooks`, `.git/config`, `.git/modules`, `.git/worktrees`. Commits work; `git config`,
  `git push -u`, setting upstreams, `git submodule init` and `git worktree add` don't. Committing
  inside submodules doesn't either.
- `.claude/settings.json`, `.claude/settings.local.json`, `.mcp.json`, `.vscode/`
- `.git/`, `.claude/`, submodules and allowlisted nested repos (and the directories above them)
  can't be renamed or moved: "Device or resource busy". Their contents stay writable as usual.
- Don't create git repositories inside `/app` (`git init`, `git clone`): the next container start
  aborts on them. Clone into `/tmp` instead. Submodules and repos the user allowlisted are fine.
- Secret files (`.env*`, `*.env`, private keys, credential files; see `.devcontainer/shared/mask-patterns.txt`)
  are host-only and appear empty here. Container variables come from `container.env`.

## Git Access (Read + Local Commit Only)
- `git log`, `git status`, `git diff` - Full read access to history
- `git commit`, `git branch` - Can make local commits and branches
- `git push` - **BLOCKED** (no SSH keys mounted)

This prevents malicious code from pushing to remote repositories.

## Worktrees (only if `$AGENT_WORKTREES_DIR` is set)
- `claude --worktree` and subagents with `isolation: worktree` get a clone of `/app` in
  `/worktrees/<name>` on branch `worktree-<name>`. `git worktree add` itself doesn't work here.
- Bring work back with `agent-worktree push` in the clone: it creates or updates the branch
  `worktree-<name>` in `/app`. Don't push or fetch around it. It refuses commits touching
  `.devcontainer/`, `.vscode/`, `.claude/settings*.json`, `.mcp.json` or `.gitmodules`; ask the user
  to make those changes on the host.
- `agent-worktree list` shows the clones; `agent-worktree remove <name>` removes one without
  unpushed or uncommitted work. Don't delete clones with work in them.

## File System
- Project is at `/app` (same as app container)

## Privilege Restrictions
- No sudo access - cannot escalate privileges
- Non-root user (vscode) with limited capabilities
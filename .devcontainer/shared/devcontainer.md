You are running inside a Docker DevContainer.

## Network - IMPORTANT
Use container hostnames, NOT localhost:
- The app container is named after the worktree directory (e.g., `platform-feature-branch`)

## Docker Access
None by default: the Docker socket is not mounted and the `docker` CLI is not installed. If the variant enables the
`compose.docker-proxy.yml` overlay, read-only access is available, see
`devcontainer.docker-proxy.md`.
If `DOCKER_HOST` is `tcp://nested-engine:2375`, you have a nested container engine of your own
(full `docker`, `docker compose`), see `devcontainer.nested-engine.md`.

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
- Python venvs created on the host (`.venv/`, `venv/`, `.tox/`, …), and an empty `.venv/` at the
  root and next to every `pyproject.toml`. Don't install into them and don't create venvs in
  `/app` (`python -m venv`, `virtualenv`, `uv venv <dir>`): the user runs workspace venvs on the
  host. With uv, `uv sync`/`uv run` use the container's own venv (`.venv-*.ct`); otherwise create
  venvs outside `/app` (e.g. `~/venvs/`).
- `node_modules` in the workspace, and an empty one next to every `package.json`, unless the node
  toolchain gives that directory its own volume (then it is writable). Don't work around it: the
  user runs workspace `node_modules` on the host.
- `__pycache__/` in every directory with Python code (empty, read-only; container Python keeps its
  caches in `~/.cache/pycache`). Those directories and the ones above them can't be renamed, moved
  or deleted here ("Device or resource busy"): for `git mv`, deleting a package or a
  restructuring, ask the user to do it on the host (or to turn this off, see
  `DEVCONTAINER_PYCACHE_MOUNTS` in the configuration docs). Don't write `.pyc` files into `/app`.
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

## Worktrees
- Don't run `git worktree add`: it fails here, but `-b` still leaves the new branch behind. Clones
  under `/app` abort the next start. For an isolated checkout use `claude --worktree <name>` or a
  subagent with `isolation: worktree`.
- If that fails ("agent worktrees are off", "could not confirm that this repository's .git entry
  belongs to the folder", or any other error), stop and tell the user. Fixing it is a host step.
  Don't work around it: no `git switch`/`git checkout` of another branch in `/app` as a substitute,
  since the user's running jobs and open editors use that checkout.
- When it works (`$AGENT_WORKTREES_DIR` is set), you get a full clone of `/app` in
  `/worktrees/<name>` on branch `worktree-<name>`. Run tests there. Venvs and `node_modules` aren't
  cloned. With uv, the clone's `.venv-*.ct` links already point to its own (empty) venvs, and
  `uv run` fills them from the cache (hardlinks, cheap). `npm install` uses npm's cache. Don't
  relink them to `/app`'s venvs or `node_modules`. The project is installed editable, so the clone
  would import `/app`'s code, and a sync in the clone switches `/app` to the clone's code.
- Submodules in a clone are symlinks to `/app`'s checkout of them: fine for reading and building,
  but an edit there changes the user's checkout. Before changing anything in a submodule, run
  `agent-worktree submodules <path>` in the clone: it replaces the link by an isolated checkout,
  which `push` pushes back. If it refuses (the submodule's repository in `/app` is read-only), stop
  and tell the user; don't edit through the link instead.
- Before you finish, commit, then run `agent-worktree push` in the clone. It creates or updates the
  branch `worktree-<name>` in `/app`. Tell the user the branch name. Work that isn't pushed stays
  in the clone, which the user can't see from the host. Don't push or fetch around it.
- `push` refuses commits touching `.devcontainer/`, `.vscode/`, `.claude/settings*.json`,
  `.mcp.json` or `.gitmodules`. Leave those changes out and describe them to the user, who makes
  them on the host. `.claude/settings*.json` and `.mcp.json` in a clone are copies of `/app`'s,
  and changes to them aren't committed.
- `agent-worktree list` shows the clones. `agent-worktree remove <name>` removes one without
  unpushed or uncommitted work. Don't use `--force` or delete clones with work in them unless the
  user asks.

## File System
- Project is at `/app` (same as app container)

## Privilege Restrictions
- No sudo access - cannot escalate privileges
- Non-root user (vscode) with limited capabilities
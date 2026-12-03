# Upgrade notes

What changes for you when you update the template, and how to get the old behaviour back where
that is possible. `update-from-template.sh` prints the sections between your old and your new
version (and keeps them in `.devcontainer/.generated/upgrade-notes.md`). New features and fixes
that need nothing from you are only in the release notes:
<https://github.com/jp-schneider/agent-devcontainer/releases>.

Each entry has three parts: **What changes for you**, **Old behaviour** (how to get it back, or
that there is no way back) and **Security** (what the change protects against, or what going back
costs). Newest version first.

## 0.1.9 - 2026-12-03

### Host venvs in the workspace are read-only

**What changes for you:** every directory with a `pyvenv.cfg` (a venv you created on the host,
e.g. `.venv/`, `venv/`, `.tox/*`) is read-only in the container. Where none exists, an empty
read-only `.venv/` appears at the workspace root and next to every `pyproject.toml`; it is
gitignored, and your host tools (`uv sync`, `python -m venv .venv`) fill it as usual. A `.venv`
that is a symlink stays as it is, and the start warns about it. The container's own venvs (uv
toolchain, on the virtualenvs volume) are not affected.

**Old behaviour:** no switch. To install packages from the container, use the container's venv
(uv toolchain) instead of the host's.

**Security:** the agent could change a host venv (`bin/activate`, console scripts, a `*.pth` file
that runs at every interpreter start), and the next use on the host ran that code; venvs are
gitignored, so `git diff` didn't show it. See [security.md](security.md#protected-paths).

### Host `node_modules` in the workspace are read-only

**What changes for you:** without the node toolchain, or in package directories it skips, every
`node_modules/` is read-only in the container, and an empty read-only one appears next to every
`package.json` where none exists. `npm install` on the host fills it. With the node toolchain,
nothing changes (its volumes already hid the host copy).

**Old behaviour:** no switch. Use the node toolchain to install packages in the container.

**Security:** `npm test`, `npx` and build scripts on the host run code from `node_modules`, which
the agent could change without a visible diff. See [security.md](security.md#protected-paths).

### Python bytecode caches are read-only; Python directories can't be renamed in the container

**What changes for you:** every `__pycache__/` in the workspace is read-only, and every directory
with a `.py` file gets an empty read-only one (`.gitignore` now ignores `__pycache__/`). Container
Python keeps its caches in `~/.cache/pycache` (`PYTHONPYCACHEPREFIX`). **Cost:** directories with
Python files can't be renamed, moved or deleted inside the container (the agent included): do
that on the host.

**Old behaviour:** set `PYTHONPYCACHEPREFIX` on the host (next entry), then put
`DEVCONTAINER_PYCACHE_MOUNTS=0` in `.env`. While the host variable isn't set outside the
workspace, the switch is ignored with a warning. See
[configuration.md](configuration.md#settings-in-env).

**Security:** host Python loads a `__pycache__/*.pyc` instead of the `.py` when the timestamp and
size match, so bytecode written by the agent ran on the host with no change in `git diff`. With
`DEVCONTAINER_PYCACHE_MOUNTS=0`, host Python processes that don't get the variable (`sudo`, cron,
`env -i`, Python < 3.8) load caches the agent could have written. Not covered either way: a
`.pyc` placed directly next to the code. See [security.md](security.md#known-limitations).

### Start warning: set `PYTHONPYCACHEPREFIX` on the host

**What changes for you:** every start warns while `PYTHONPYCACHEPREFIX` isn't set on the host, or
points into the workspace, and prints the command for your shell (and for Windows under WSL).
Run it once, then open a new terminal.

**Old behaviour:** `DEVCONTAINER_PYCACHE_WARN=0` in `.env` turns the warning off.

**Security:** with the variable set, host Python (3.8+) never reads the workspace's caches, also
in directories the read-only mounts don't cover. Turning only the warning off changes no
protection.

### Agent worktrees: hooks registered automatically

**What changes for you:** with `DEVCONTAINER_AGENT_WORKTREES=1`, the start adds Claude Code's
`WorktreeCreate`/`WorktreeRemove` hooks to `.claude/settings.local.json`, unless
`.claude/settings.json` or `.claude/settings.local.json` already has a `WorktreeCreate` hook. If
`.claude/settings.local.json` already has a `hooks` section or isn't a plain JSON object, the
start stops and explains how to add them by hand.

**Old behaviour:** set your own `WorktreeCreate` hook in either file; the start then adds
nothing.

**Security:** no change: the hooks are in `.claude/settings.local.json` and run
`.devcontainer/shared/bin/agent-worktree`, both read-only in the container, as with hooks you
registered by hand. See
[customizing.md](customizing.md#how-do-agents-work-in-parallel-worktrees).

### Agent worktrees: submodules are links to the workspace's checkout

**What changes for you:** in an agent clone, each submodule that is initialized in the workspace
is a symlink to the workspace's checkout of it, instead of an empty directory. An edit to a
submodule in a clone changes the workspace's checkout. `agent-worktree submodules <path>` (or
`AGENT_WORKTREE_SUBMODULES` in `container.env`) gives a clone its own checkout; that needs
`DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1`.

**Old behaviour:** no switch for empty submodule directories; isolated checkouts as above.

**Security:** no change: the agent could already write the workspace's submodule checkouts.
See [customizing.md](customizing.md#how-do-agents-work-in-parallel-worktrees).

### uv: leftover venv links inside venvs

**What changes for you:** the uv toolchain no longer links a venv for `pyproject.toml` files inside
a real venv (e.g. an old host `.venv`). Links it made there before stay: remove stray links in
`site-packages` and the matching directories on the virtualenvs volume by hand.

**Old behaviour:** none (it was a bug).

**Security:** no change.

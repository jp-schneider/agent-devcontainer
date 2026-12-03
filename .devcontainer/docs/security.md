# Security

Hardening at a glance: no root, all capabilities dropped (`cap_drop: ALL`, `no-new-privileges`), no
SSH/GPG agent, VS Code escape hatches (IPC sockets, credential helpers) cleared, no Docker socket by
default, host-executed paths read-only, secret files masked.

## Protected paths

The agent can't modify files that the host later executes or trusts. These are mounted read-only:
- `.devcontainer/`
- git hooks/config/modules/worktrees, and `commondir` (a read-only placeholder `.`)
- `.claude/settings*.json`, `.mcp.json`
- `.vscode/`
- Python venvs in the workspace (any directory with a `pyvenv.cfg`: `.venv`, `venv`, `.tox/*`, …).
  You run them on the host, and they are gitignored, so a change wouldn't show in `git diff`.
  Missing `.venv` directories at the workspace root and next to every `pyproject.toml` get an
  empty read-only placeholder, so the agent can't create one there either. Create your host venv
  in it as usual (`uv sync`, `python -m venv .venv`). The uv toolchain's container venvs
  (`.venv-<worktree>.ct`) are unaffected. A `.venv` that is a symlink stays writable (the start
  prints a warning); use a directory.
- `node_modules` in the workspace, for the same reason (`npm test`, `npx` and build scripts run
  its code on the host). Missing ones next to every `package.json` get an empty read-only
  placeholder; run `npm install` on the host as usual. With the node toolchain, the container uses
  its own `node_modules` volumes and never sees the host's, so nothing changes there; only package
  directories the toolchain skips are read-only. A `node_modules` symlink stays writable (warning).
- Python bytecode caches (`__pycache__/`): Python on the host loads a cached `.pyc` instead of the
  `.py` when the cache matches the source's timestamp and size, so the agent could hide code there
  that `git diff` doesn't show. Every `__pycache__` is read-only, and every directory with a `.py`
  file gets an empty read-only one. Container Python keeps its caches outside the workspace
  (`PYTHONPYCACHEPREFIX`). **Cost:** these directories, and the ones above them, can't be renamed,
  moved or deleted inside the container ("Device or resource busy"); do that on the host.
  **Set `PYTHONPYCACHEPREFIX` on your host too**, outside the workspace (e.g.
  `$HOME/.cache/pycache`): host Python then ignores the workspace's caches entirely. Every start
  warns until it is set and prints the command for your shell; `DEVCONTAINER_PYCACHE_WARN=0` in
  `.env` turns the warning off. Once it is set, `DEVCONTAINER_PYCACHE_MOUNTS=0` in `.env` drops the
  read-only `__pycache__` directories and their cost; host Python processes that don't get the
  variable (`sudo`, cron, `env -i`, Python < 3.8) are then unprotected, so the default keeps them.

The directories holding them (`.git/`, `.claude/`, submodules, allowlisted nested repos and the
directories above those) can't be renamed or moved, so the protection can't be moved aside.

Commits still work; `git config`, `push -u`, `submodule init`, `worktree add` and commits inside
submodules don't (for the last, see the switch below). Placeholders for these paths are created on first start (`.vscode/`,
`.claude/settings*.json`, `.mcp.json`). Commit them or leave them untracked.

**Secret files** are also denied to Claude Code (`.claude/settings.json`, created from
`shared/claude-settings.default.json` if missing; this matters when you run Claude on the host) and
hidden in the container's VS Code Explorer (`files.exclude` in each variant's `devcontainer.json`).
If you add mask patterns, consider adding matching deny rules.

**Nested git repositories:**
- **Known ones are protected like the main repo:** submodules, and directories listed in
  `.devcontainer/allowed-nested-git.txt` (format below). This includes their `.devcontainer/`, `.vscode/`, `.claude/settings*.json` and `.mcp.json`,
  since you may open them on the host on their own; the rest of their `.claude/` stays writable.
  Missing ones get the same placeholders, so the files show up as untracked in the nested repo
  (commit, ignore or leave them).
- **Unknown ones abort the start,** because host git (and host VS Code, git-aware prompts) would
  run their hooks and config. Remove the repo, run `git submodule absorbgitdirs` for old-style
  submodules, or add the directory to the allowlist on the host. The abort message lists the
  exact lines to add.

**`.devcontainer/allowed-nested-git.txt`** (yours, optional; edit it on the host, it is read-only in
the container). One repository per line: its **directory relative to the workspace root**, not its
`.git` and not an absolute path. For a repo at `<workspace>/libs/foo/.git`:

```text
# vendored SDK, cloned by setup.sh
libs/foo
tools/bar   # comments can also follow an entry
```

- Lenient spellings are accepted: `./libs/foo`, `libs/foo/`, `libs/foo/.git`, surrounding
  whitespace, Windows line endings, blank lines. A `#` starts a comment at the start of a line or
  after whitespace; inside a name (`a#b`) it is part of the name.
- Entries are ignored, with a warning at the start, if they are absolute, contain `..`, name the
  workspace itself, or match no nested repository (typo, or the repo was removed).
- Changes apply at the next container start.

**Workspace that is itself a submodule** (opened in `A/B`, B a submodule of A): only B's gitdir
`A/.git/modules/B` is mounted, at its host path, not the rest of A. B's `.git` pointer and the
gitdir's `core.worktree` are relative to the host layout, so the container gets generated
replacements (`.devcontainer/.generated/git-links/`): `/app/.git` points to the absolute gitdir,
and its `config` includes the host config, then sets `core.worktree = /app`. Host config changes
stay visible. Submodules of B get the same treatment; one added while the container runs works
after a restart. Superproject commands don't work inside the container.

**Commits inside submodules:** set `DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1` in `.env` on the host.
Checked-out submodules (nested ones too) then get the main repo's protection: their gitdir is
writable, its hooks, config, `modules/`, `worktrees/` and `commondir` stay read-only. A submodule
added while the container runs is writable after the next start; `git submodule add`/`init` still
don't work.

**Developing the template from inside the container:** set `DEVCONTAINER_EDITABLE_BY_AGENT=1` in
`.env` to leave `.devcontainer/` writable. The agent can then change what runs on your host at the
next start, so review `git diff -- .devcontainer` before every restart. Don't use it in
projects.

`.vscode/settings.json` sets `"git.autoRepositoryDetection": false`, so a VS Code opened on the
host doesn't auto-open (and run git in) repos it finds in subfolders. Use "Git: Open Repository"
for nested repos you want to see. The file is read-only inside the container.

**Agent worktrees** (`DEVCONTAINER_AGENT_WORKTREES=1`, see
[customizing.md](customizing.md#how-do-agents-work-in-parallel-worktrees)): the clones in
`/worktrees` are fully writable by the agent, including their git config, hooks and `.claude/`
settings. That's acceptable because the host never opens them. What reaches the host is the branch
`worktree-<name>` in the workspace repo: ordinary commits, like the agent committing in `/app`.
Such commits can change `.devcontainer/`, `.vscode/`, `.claude/settings*.json`, `.mcp.json` or
`.gitmodules`. `agent-worktree push` refuses them, but that only guards against accidents; the agent
can get around it. Before you check out or merge a `worktree-*` branch on the host, check that
`git diff HEAD...worktree-<name> -- .devcontainer .vscode .claude .mcp.json .gitmodules` is empty or
expected.

Details: `shared/protect-paths.sh`.

## Known limitations

This setup reduces risk; it doesn't remove it. **What this means for you:**
- Review the agent's changes before running anything from the repo on your machine (point 1).
- Treat everything in the workspace and in `container.env` as something the agent could send
  anywhere (point 2).
- Anything you add yourself (extra mounts, Docker access) is outside the protections (point 7).
- An unexpected password or credential prompt from VS Code while an agent works: cancel it (point 4).

Known gaps, roughly by importance:

1. **Code you run on the host is not protected.** Anything you deliberately run from this repo
   outside the container may have been written or changed by the agent: `make`, `npm`/`uv run`,
   `pytest`, `pre-commit`, build backends, `.envrc` (direnv asks again after a change), IDE run
   configurations. Review the diff first, or run it in the container.
2. **No egress filtering.** The container has unrestricted outbound network access. Workspace
   contents and `container.env` can be sent anywhere.
3. **Container isolation is the boundary.** The container shares the host kernel, and the
   devcontainer tooling and VS Code have their own attack surface. A kernel or runtime
   vulnerability is outside what this template can address.
4. **VS Code stays a channel to your machine.** The template turns off VS Code's credential
   forwarding and limits its other connections to the host, but can't close them completely while
   VS Code is attached. An agent may be able to trigger VS Code actions or show prompts on your
   screen. Never enter credentials into a prompt you didn't expect.
5. **Host details are visible.** `/proc/self/mountinfo` shows host paths, your user name and which
   files are masked. This setup protects integrity and secret *files*, not the shape of your
   machine. Don't encode secrets in paths.
6. **Protection is a snapshot taken at start.**
   - Secret files created during a session aren't masked until the next start.
   - A git repo the agent plants during a session is only caught at the next start. Until then,
     host tools that enter it run its config: VS Code opened on the host (not attached), or a
     git-aware shell prompt. `.vscode/settings.json` turns off VS Code's automatic repository
     detection, but that doesn't cover prompts or other IDEs. Avoid host-side git in the
     workspace between an agent session and the next start.
   - A venv the agent creates during a session under another name or in another directory
     (`venv/`, `env/`, `tools/.venv/`) is writable until the next start and may already contain
     its code. Host tools may pick it up (VS Code's Python extension discovers venvs in the
     workspace). Use only venvs you created on the host. Likewise a `node_modules` in a package
     directory the agent creates during a session, and a `__pycache__` in a directory with Python
     code it creates (set `PYTHONPYCACHEPREFIX` on the host, see above).
   - Python also imports a `.pyc` placed directly next to your code (`json.pyc` in a script's
     directory shadows the standard library), with or without `PYTHONPYCACHEPREFIX`. It shows as
     an untracked file in `git status` unless your `.gitignore` ignores `*.pyc`. Python before 3.8
     ignores `PYTHONPYCACHEPREFIX`.
7. **Your additions are outside the protections.**
   - **Extra mounts:** masking and the nested-repo check don't apply to them.
   - **Dev Container Features:** they run as root at build time and can enable `privileged`
     mode, capabilities or mounts.
   - **The Docker proxy overlay:** it exposes all host containers via `docker inspect`.
   - **The nested container engine** (`DEVCONTAINER_NESTED_ENGINE=1`): the agent can run any
     container, privileged ones included, inside a Sysbox engine. Sysbox's user namespace is the
     boundary, with one shared kernel; for untrusted workloads use a VM. `/app` isn't available
     to those containers.

   See [customizing.md](customizing.md).
8. **Claude deny rules are a second line of defence.** They govern Claude's file tools; a shell
   command like `cat .env` on the host is not reliably covered.
8. **Supply chain.** Base images and the uv/Claude installers are fetched by tag or `curl | sh` at
   build time; only the Docker proxy and nested engine images are pinned by digest. fnm is pinned by checksum; the TeX
   Live installer is checked against TeX Live's signing key (pinned fingerprint).
9. **Projects are told apart by folder name only.** The compose project, container, Docker
   network (`<folder>-dev`) and the volumes (Claude config, uv venvs, node_modules) are named after
   the workspace folder's name, not its path. Two checkouts with the same folder name (`~/a/app` and
   `~/b/app`, or two submodules both called `app`) share all of them: starting one replaces the
   other's container, they share the Claude config (including the login) and the venvs, and the
   sidecars of one (the unauthenticated LM Studio sidecar, the Docker proxy, the nested container
   engine's API) are reachable from the other. Give every workspace a distinct folder name. Unique names are planned for 0.2.
   Independently, every container can reach ports published on the host, including those of other
   projects' containers.
10. **Some volumes are shared across all your projects:** uv's Python installs, node's Node
    versions and caches, and the latex toolchain's TeX Live. The agent in one project can change
    what another project runs from them (e.g. replace `latexmk` or `node`). Projects that must
    not influence each other need separate Docker hosts (or Docker contexts with their own
    daemon).
11. **Details:**
    - Single-file read-only mounts keep showing the old version if the host replaces the file
      (git and Claude write by rename) until the container restarts.
    - `DEVCONTAINER_EDITABLE_BY_AGENT=1` removes the protection of `.devcontainer/` (template
      development only).

Found another gap, or know how to close one of these? Please contribute; see the
[template repository](https://github.com/jp-schneider/agent-devcontainer).

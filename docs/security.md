# Security model

**Goal:** an agent running inside the container, possibly steered by prompt injection or
malicious dependencies, should not be able to act on the host or on remote accounts beyond the
workspace it was given.

**This is best-effort hardening, not a guarantee.** It reduces the blast radius; it doesn't make
running an agent risk-free. The sections below say what is covered and what is not.

## Layers

| Threat | Mitigation | Where |
|---|---|---|
| Privilege escalation in the container | non-root user, no sudo, `cap_drop: ALL`, `no-new-privileges` | Dockerfile, `compose.core.yml` |
| Container escape via the Docker API | no Docker socket; optional proxy blocks `run`/`exec`/`build`/`commit` | `compose.docker-proxy.yml` |
| Escape from containers the agent runs | optional nested engine: its own `dockerd` in a Sysbox system container (user namespace, not privileged), no `/app` | `host-override.sh` (`DEVCONTAINER_NESTED_ENGINE=1`) |
| Running commands on the host through VS Code IPC | `VSCODE_IPC_HOOK_CLI`, `REMOTE_CONTAINERS_*` unset; IPC sockets deleted every 5 s (accidental use only, see below) | `remoteEnv`, `security-harden.sh`, `socket-cleanup.sh` (compose `command`, `postStartCommand`) |
| Using host Git credentials / pushing | VS Code's credential relays off: `github.gitAuthentication`, `git.terminalAuthentication` (devcontainer.json); `dev.containers.gitCredentialHelperConfigLocation: none`, `dockerCredentialHelper` and `copyGitConfig` off (host user settings only; warning while missing); askpass sockets and the credential helper script deleted, `GIT_ASKPASS`/`VSCODE_GIT_*` unset; no SSH keys mounted, `SSH_AUTH_SOCK` emptied; credential sections removed from a copied `~/.gitconfig` on attach | VS Code settings, host user settings, `socket-cleanup.sh`, `post-attach.sh`, `remoteEnv`, `security-harden.sh` |
| GPG agent, browser, Wayland | `GPG_AGENT_INFO`, `BROWSER`, `WAYLAND_DISPLAY` cleared | same |

**Why the hardening exists in three places:**
- VS Code re-injects some variables after `remoteEnv` is applied. So
  `~/.config/security-harden.sh`, sourced as the first line of `.bashrc` (before the
  interactive guard, so non-interactive shells such as Claude Code's get it too), is the real
  safeguard.
- The socket cleanup (`shared/socket-cleanup.sh`) runs for the container's lifetime in the compose
  `command`, rather than from `postAttachCommand`, because VS Code's lifecycle cleanup kills
  background processes started from the latter. It has to keep running: VS Code recreates the
  sockets and the credential helper script on every attach (window reload), and `postStartCommand`
  only runs at container start. It searches to depth 3 because VS Code puts most sockets in
  `XDG_RUNTIME_DIR=/tmp/user/<uid>/`.

**Same user as VS Code: the settings are the control, the rest is defence in depth.** The agent
runs as the same user as the VS Code server, so it can:
- connect to any socket VS Code opens (in `/tmp` and `/tmp/user/<uid>/`) in the seconds before the
  cleanup deletes it, and set `GIT_ASKPASS`/`VSCODE_GIT_IPC_HANDLE` itself;
- move or hard-link a socket out of the cleanup's reach (a Unix socket stays connectable after a
  rename), so the cleanup never sees it;
- kill the cleanup loop (same uid). A root-owned loop would be unkillable, but needs a root PID 1
  with `CAP_DAC_OVERRIDE` (to enter the `0700` runtime dir) and still loses to the two points above,
  so it isn't done.

Unsetting variables and deleting sockets therefore only stop accidental use. What keeps host
credentials out is that the relays are turned off in VS Code (the settings in the table); a
credential request then gets at most an input box on the user's screen (VS Code's and Git Graph's
askpass don't answer by themselves). Still reachable: the IPC socket (`code` commands on the host),
those prompts, and the Wayland socket (`/tmp/vscode-wayland-*.sock`, writable by anyone, not
removed). A real boundary would need a separate user for the agent.
Background: with the defaults, a push from the Source Control panel in the container succeeded
(GitHub login via the Git askpass socket), and the old cleanup missed `/tmp/user/<uid>/` and
stopped after 5 minutes.

**The host's `~/.gitconfig` is copied despite `copyGitConfig: false`.** Observed after the fix above:
`~/.gitconfig` in the container was written 2 s after start with the host's user, `init`, `pull`
and `credential.helper = store` (before, VS Code's own helper line had covered the copied one).
Confirmed on the host: the Dev Containers extension reads `copyGitConfig`,
`dockerCredentialHelper` and `gitCredentialHelperConfigLocation` only from the host's user settings,
not from `devcontainer.json`, so they are not in the variants (`variants.bats` keeps them out). The
user docs ask for all three as host user settings, and the template checks their effects:
`shared/post-attach.sh` warns, on stderr and in `~/.cache/devcontainer/host-settings-warning`
(printed by every new interactive shell via `.bashrc`, recomputed on every attach), for each one
whose effect it sees: VS Code's helper (`vscode-remote-containers`) in `/etc/gitconfig` or
`~/.gitconfig`; any `~/.gitconfig` (the image has none, the template never writes one, so it was
copied, or the user created it); `credsStore`/`credHelpers` in `~/.docker/config.json`. Checking
the host's settings file from `initialize.sh` was rejected: its location varies (Windows
`%APPDATA%` behind WSL, macOS, Insiders, profiles, Settings Sync), and `initializeCommand` output
is hardly seen. The agent can delete the warning file; it is a hint for the user, not a control.
Then `shared/post-attach.sh` (`postAttachCommand`) removes every `credential` section (plain and
per-URL) from `~/.gitconfig` and `~/.config/git/config`, so the container uses no helper and a
typed-in password isn't written to `~/.git-credentials` by `store`. Limits:
- It can't undo the copy: anything else in the host file (`url.*.insteadOf` with a token, `include`
  paths, aliases) is readable by the agent from the moment VS Code writes it.
- It assumes VS Code copies the file before `postAttachCommand` runs (host check); a copy after
  that keeps its credential entries until the next attach.
- The agent can add a helper again (it owns the file); that only affects the container.

**Where these details live.** This file is removed by the template cleanup; derived repos only get
short, user-facing statements (`.devcontainer/docs/`, e.g. its Known limitations). Keep bypasses and
mechanisms here, so a derived workspace, which the agent reads, doesn't hand it a how-to. The code
itself is still in the workspace: this reduces in-context hints, it isn't a secret.

**Docker proxy trade-off.** Even read-only access with `CONTAINERS=1` lets the agent
`docker inspect` every container on the host, including environment variables and therefore any
secrets passed that way. It is therefore opt-in per variant. The image is pinned by digest.

**LM Studio overlays (opt-in).** `claude-local` runs the same Claude Code client, so every
protection here applies unchanged. A local model may follow injected instructions more readily, which
is exactly the case these protections are for. What the overlays add:
- **Host mode** (`compose.lmstudio-host.yml`): `extra_hosts` adds the *name* `host.docker.internal`.
  Without egress filtering the host gateway was already reachable by IP, so this adds no capability.
  It does mean the host LM Studio server is reachable by the agent, which is the point. Bind it
  to the Docker bridge rather than `0.0.0.0` (LAN) and turn on authentication. The token sits in
  `container.env`, so the agent can read it: it can use the server, nothing more.
- **Sidecar mode** (`compose.lmstudio-sidecar.yml`): the `lmstudio` container has the core's
  hardening (`cap_drop: ALL`, `no-new-privileges`, non-root host UID), no published port and no
  auth. The agent can call its whole API. If that API can download models (not verified), the agent can
  write into the bind-mounted host models folder. That folder holds model weights, not code the host executes. The image fetches llmster from `llmster.lmstudio.ai` at a pinned
  version and checks a pinned SHA-512. It does not run `install.sh`, which picks the CPU-only
  bundle when no GPU is visible during the build and trusts a checksum served by the same host.

## Protected paths (host execution)

**The threat:** the workspace (`/app`) and the main repo's `.git` are bind-mounted read-write. Some
files in them are later **executed or trusted on the host**. If the agent could change them, it
could escape the container the next time you start it or use git there.

**The mechanism:**
- [protect-paths.sh](../.devcontainer/shared/protect-paths.sh) runs on the host (from
  `initialize.sh`) before every start.
- It generates `.devcontainer/.generated/compose.protect.yml`, listed **last** in every variant,
  so its mount targets win.
- The script is trusted because it sits under `.devcontainer/`, which is itself read-only inside
  the container.
- The agent has no `CAP_SYS_ADMIN`, so it can't unmount or remount. Renaming a mount point fails
  with `EBUSY`.
- **Pins:** renaming a plain directory that *holds* read-only mounts works when its parent is
  writable, and the mounts move along. The agent could then put a fresh `/app/.git` (its own
  `config` and hooks) or a nested repo's `.claude/` or `.mcp.json` in its place. So every directory
  between `/app` and a read-only mount is bound onto itself (read-write) and becomes a mount point:
  `/app/.git`, `/app/.claude`, known nested repos, their `.git` and `.claude`, and every directory
  above them. Masks need none (a moved `/dev/null` still masks); outside `/app` the parents are
  root-owned. Side effect: the agent can't rename or move these directories (`git mv` of a
  submodule fails). A directory **inside** a read-only mount gets no pin: renaming there fails
  anyway, and a writable self-bind would make that part of the read-only mount writable (a
  placeholder in `.devcontainer/shared/x/` must not turn `/app/.devcontainer/shared` writable).

| Path (inside the container) | Why | Effect for the agent |
|---|---|---|
| `/app/.devcontainer/` | scripts run on the host; compose files can grant `privileged`, host mounts | read-only |
| `.git/hooks/`, `.git/config` | hooks, `core.hooksPath`, `core.fsmonitor`, filters, aliases run on the host | read-only. Commits work; `git config`, `push -u`, tracking branches and `submodule init` fail |
| `.git/commondir` (every protected gitdir) | git reads it in **any** gitdir and then takes `config` and `hooks/` from the directory it names | read-only placeholder `.` (the gitdir itself), created on the host if missing. A start aborts if the workspace's or an allowlisted repo's gitdir has another one |
| `.git/modules/` | submodule gitdirs have their own hooks/config | read-only; the agent can't commit **inside** submodules, unless `DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1` (below) |
| `.git/worktrees/` | `commondir`/`gitdir` redirect a worktree's git to another gitdir | read-only, except the current worktree's own entry (its `commondir`, `gitdir`, `config.worktree`, `modules/` stay read-only); `git worktree add` fails |
| `/app/.git` (linked worktree, submodule workspace) | pointer file; redirecting it changes which gitdir host git uses | read-only (submodule workspace: a generated pointer, see below) |
| `.claude/settings.json`, `.claude/settings.local.json`, `.mcp.json` | hooks and MCP servers run when Claude Code runs **on the host**; permission rules | read-only; in-container "always allow" approvals don't persist |
| `.vscode/` | tasks (`runOn: folderOpen`), interpreter and terminal settings in the host VS Code | read-only |
| Python venvs: every directory with a `pyvenv.cfg` (prune `.git`, `node_modules`; symlinks not followed), plus `.venv` at the root and next to every `pyproject.toml` outside a venv | the host runs `bin/activate`, console scripts, `*.pth` and `sitecustomize.py` (every interpreter start); gitignored, so a change isn't visible in `git diff` | read-only, `create_host_path: false` (a venv removed after the scan fails the start instead of leaving an empty host dir). A `.venv` symlink can't be bound in place: warning only. A venv at the workspace root: warning only (it would make `/app` read-only) |
| `node_modules`: every one in the workspace (the outermost; prune `.git`, venvs) plus one next to every `package.json` outside `node_modules` and venvs, except the node toolchain's volume targets (`.generated/mountpoints.txt`) | the host runs `.bin/*` and package code (`npm test`, `npx`, build scripts); gitignored | read-only, `create_host_path: false`. Toolchain targets are skipped: compose merges mounts by target and `compose.protect.yml` is last, so a bind would replace the volume (which hides the host copy anyway). A symlink: warning only |
| `__pycache__`: every one in the workspace plus one in every directory with a `.py` file (venvs, `node_modules`, `.git` not searched) | host Python loads `<dir>/__pycache__/<mod>.cpython-XY.pyc` when its header matches the source's mtime and size (default timestamp invalidation): agent bytecode for an unchanged `.py`, invisible in `git diff` | read-only, `create_host_path: false`. Container Python uses `PYTHONPYCACHEPREFIX=/home/vscode/.cache/pycache` (`compose.core.yml`), so it never needs them. Cost: Python source directories and their parents become mount points (pins): no rename, move or delete in the container. The real fix is `PYTHONPYCACHEPREFIX` on the host; `pycache-check.sh` warns at every start until it is set outside the workspace (`DEVCONTAINER_PYCACHE_WARN=0`). Opt-out of the mounts: `DEVCONTAINER_PYCACHE_MOUNTS=0`, honoured only while `pycache-check.sh --prefix-ok` passes in the `initializeCommand` environment (prefix set, absolute, outside the workspace); otherwise ignored with a warning, so the switch alone never removes the protection. On by default because the check sees only VS Code's environment: `sudo`, cron, `env -i` and environment-filtering tools don't get the variable. Not covered: sourceless `.pyc` next to the code (imported like a module, also with the prefix), Python < 3.8 (no prefix support) |
| the above in known nested repos: `<dir>/.devcontainer/`, `<dir>/.vscode/`, `<dir>/.claude/settings*.json`, `<dir>/.mcp.json` | the nested repo can be opened on the host on its own (devcontainer, VS Code, Claude Code) | read-only; the rest of `<dir>/.claude/` stays writable |
| files matching `mask-patterns.txt` (anywhere in the workspace): `.env*`, `*.env`, private keys, `.netrc`/`.npmrc`/`.pypirc`, cloud credentials, `secrets.*`, tfvars/tfstate | host-only config and secrets | masked with `/dev/null` (empty, read-only). The host copy is untouched. Exceptions: `container.env`, `.env.example/.sample/.template`, the generated `shared/.env` |

The main gitdir is reachable at **two** container paths in the main worktree: its absolute host
path (worktree support mount) and `/app/.git`. Both are covered.

**Workspace that is a submodule:** its gitdir `<super>/.git/modules/<name>` is mounted at its host
path; the superproject isn't. Its relative `.git` pointer and `core.worktree` don't resolve from
`/app`, so `/app/.git` and the gitdir's `config` are read-only binds of generated files
(`.devcontainer/.generated/git-links/`, inside the read-only `.devcontainer/`). The generated
`config` includes the host config through a read-only bind of the whole gitdir at
`/opt/host-gitdir` (a directory bind, so host edits stay visible), then sets `core.worktree`.
Nested submodules' pointers and configs are replaced the same way. Nothing becomes writable that
isn't for a normal repo.

**Placeholders:** paths that don't exist yet can't be mounted read-only, so the script creates
them first: an empty `.vscode/`, `.claude/settings*.json` = `{}`, `.mcp.json` =
`{"mcpServers": {}}`, `.env`, `.git/{hooks,modules,worktrees}/` and `.git/commondir` = `.`, an
empty `.venv/` at the root and next to every `pyproject.toml` (gitignored; that host `uv sync` and
`python -m venv` fill an existing empty directory is a host check, `testing.md`), and an empty
`node_modules/` next to every `package.json` (gitignored). Venvs under other names, and package
directories, that the agent creates during a session are not covered (they look like the user's at
the next start); see the user-facing gap list.

**Template development switch:** `DEVCONTAINER_EDITABLE_BY_AGENT=1` in `.env` (host-only, so the
agent can neither read nor set it) leaves `.devcontainer/` writable. Every start prints a warning.
This **removes the trust anchor**: the agent can then change what runs on the host at the next
start. Use it only in the template repo, and review `git diff -- .devcontainer` before restarting.
All other protections stay in place.

**Commits inside submodules:** `DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1` in `.env` (host-only) makes
each checked-out submodule's gitdir writable, at every container path of the main gitdir, with the
same protection as the main gitdir: its `hooks/`, `config`, `modules/`, `worktrees/` and `commondir`
stay read-only. Nested submodules are covered the same way. `modules/` itself stays read-only, so
no new gitdir can be created there: the nested-repo scan trusts every pointer into `modules/`, so a
writable `modules/` would let the agent plant a "submodule" with its own hooks. Every start prints a
warning. Trade-off: the agent can rewrite the submodules' history and refs (as it can the main
repo's); a submodule added while the container runs stays read-only until the next start, and
`git submodule add`/`init` still fail.

**Nested repositories:** host git run inside a nested repo uses *that* repo's hooks and config.
It does so automatically, too: host VS Code detects repos in subfolders, and git-aware prompts run
`git status`, which executes e.g. `core.fsmonitor`.
- **Known nested repos are protected like the main repo.** Known means a submodule (pointer into a
  read-only `modules/`) or a directory listed in `.devcontainer/allowed-nested-git.txt`, which is
  read-only to the agent. Their `hooks/`, `config`, `modules/` and `worktrees/` are read-only. So
  are all `.git` pointer files, including the gitdir of an allowlisted pointer if it lies in the workspace.
- **Their host-trusted paths too.** A nested repo can be opened on the host on its own: as a
  devcontainer (its `initializeCommand` runs on the host), in VS Code, with Claude Code. So its
  `.devcontainer/` (always; `DEVCONTAINER_EDITABLE_BY_AGENT` applies to the workspace only),
  `.vscode/`, `.claude/settings*.json` and `.mcp.json` are read-only, with the same placeholders.
  Placeholder directories are empty, which git ignores; placeholder files show as untracked in the
  nested repo. That is the price for having no gap: without them the agent could create the file.
- **Unknown nested repos abort the container start.** These are exactly the ones planted since the
  allowlist was last approved on the host.
- **Creating repos can't be prevented** on a read-write mount: `git init`, `clone`, `mkdir .git`
  and unpacking an archive all work. The agent is instructed to clone into `/tmp` (inside the
  container only). Detection happens at the next start; see "Known limitations" for the gap in between.
- **Old-style submodules:** ones with a `.git` *directory* need `git submodule absorbgitdirs` once.

**Secret files, two more layers on top of masking:**
- **Claude Code deny rules:** `.claude/settings.json` starts from
  `.devcontainer/shared/claude-settings.default.json`, with `Read(...)`/`Edit(...)` deny rules for
  the same files as globs. `protect-paths.sh` copies it if the file is missing. In the container
  this only saves pointless reads. **On the host** it keeps a Claude Code session from reading the
  real secrets. Limits:
  - Read rules govern Claude's file tools; a shell command like `cat .env` is not reliably covered.
  - Globs can't express exceptions, so `.env.example` is denied too.
- **Container VS Code `files.exclude`** (in each variant's `devcontainer.json`, not
  `.vscode/settings.json`, which the host shares): hides the masked files in the Explorer. This is
  cosmetic only. `*.env` isn't listed, because it would also hide `container.env`.
- **Three lists to keep in sync:** `mask-patterns.txt` (regex, the actual protection), the deny
  rules, and `files.exclude`.

**Env files:**
- **`container.env`** (repo root, gitignored) is the only file passed into the container
  (`env_file`). Its contents are visible to the agent by design.
**Mask patterns:**
- `.devcontainer/shared/mask-patterns.txt` holds the template defaults; an optional
  `.devcontainer/mask-patterns.txt` holds project additions and exceptions.
- Format: one POSIX ERE per line (`grep -E`), matched against the workspace-relative path. `!`
  lines are allow patterns and win.
- Both files are read-only to the agent. With `DEVCONTAINER_EDITABLE_BY_AGENT=1` the agent could
  edit them to unmask files at the next start.
- `.git/` and `node_modules/` aren't scanned, and symlinks aren't masked.
- A missing defaults file aborts the start.
- **`.env`** is host-only. `initialize.sh` copies only its `DEVCONTAINER_*` lines, unchanged, into
  `shared/.env`, as `${DEVCONTAINER_*}` for compose files. The prefix rules out collisions with
  compose's own `COMPOSE_*` settings and the generated keys. `shared/.env` is masked
  too (it matches the `.env` pattern). A value only reaches the container if a compose file
  references it (a mount path, or `environment:`).
  Because the agent can't write it, those values are trusted.

## Agent worktrees (opt-in)

`DEVCONTAINER_AGENT_WORKTREES=1` replaces Claude Code's `git worktree add` (impossible here:
`.git/worktrees` is read-only) with clones of `/app` in a named volume at `/worktrees`
([agent-worktree](../.devcontainer/shared/bin/agent-worktree), registered as `WorktreeCreate`/
`WorktreeRemove` hooks).
- **Host boundary unchanged.** The volume is outside the workspace (no nested-repo scan needed) and
  no host tool reads it. Into `/app/.git` go only objects and refs, which the agent can already
  write. Receive hooks are `/app`'s read-only ones.
- **The script is root-owned in the image** (`/usr/local/bin/agent-worktree`); the hook command
  prefers it over the workspace copy, so neither a clone nor a `PATH` entry can replace it.
- **Clones get `/app`'s `.claude/settings*.json` and `.mcp.json`** (skip-worktree), so a start
  branch with other settings doesn't bring its hooks into `claude --worktree` sessions. Subagents
  use the parent session's settings anyway (checked with Claude Code 2.1.333). Inside a clone the
  agent can still edit them, and the clone's git config, as it can edit code in `/app`. That
  stays inside the container (no host tool reads the volume).
- **`agent-worktree push` refuses** commits touching `.devcontainer/`, `.vscode/`,
  `.claude/settings*.json`, `.mcp.json`, `.gitmodules` at any depth. This is an **accident guard**,
  not a boundary: the agent can bypass it (its own push command, `git fetch` from `/app`, plumbing
  in `/app`). Changed host-trusted files only matter once you check such a branch out on the
  host; review `git diff <base>...worktree-<name> -- .devcontainer .vscode .claude .mcp.json` first.
- **Identity:** `initialize.sh` writes the host's `user.name`/`user.email` to
  `.devcontainer/.generated/git-identity.gitconfig` (readable in the container); clones include it.
- **On the host** the hook makes a git worktree in `<repo>.worktrees/<name>` next to the repo,
  because Claude Code's default (`.claude/worktrees/` inside it) would abort the next start.

## Nested container engine (opt-in)

`DEVCONTAINER_NESTED_ENGINE=1` gives the agent a full Docker API (`run`, `build`, `compose`,
`exec`, `--privileged`) that is **not the host's**: a `nested-engine` service runs `docker:dind`
with `runtime: sysbox-runc`, declared in `compose.host.yml` by `host-override.sh`.
- **Boundary: Sysbox's user namespace.** The service has no `privileged`, no `cap_add`, no host
  paths. Root inside is an unprivileged uid range on the host, and procfs/sysfs are virtualised by
  sysbox-fs. A container the agent starts with `--privileged` is privileged only inside that
  namespace. Still one shared kernel: a kernel bug reachable from a user namespace escapes.
  For adversarial workloads use a VM instead.
- **No host path in the engine, ever.** Bind sources in `docker run -v` and compose `volumes:`
  are resolved in the engine's filesystem, not in `claude-code`'s. A host spike (Sysbox CE 0.7.2,
  default sysbox-fs flags, WSL2 kernel 6.18, 2026-12-03) mounted a workspace with the protect
  masks into the engine and showed:
  - **API access alone gets past the masks:** `--mount …,bind-recursive=disabled`, without
    `--privileged`, read the masked `.env`.
  - **Privileged nested containers and root in the engine can `umount`** a `/dev/null` mask, and
    a read-only bind, then write the host file below it. `remount,rw` was refused.
  - **Root inside writes as host root:** through Sysbox's idmapped bind mounts, files created by
    root in a nested container are `0:0` on the host. Not tested: whether they can also be made
    setuid, which would be a host privilege escalation.

  So masks mirrored into the engine aren't a protection, and nested containers get the workspace
  only through build contexts. Those are read in `claude-code`, through its masks, and sent over
  the API.
- **API without TLS, no published port.** Only containers on the project's `dev` network reach
  `nested-engine:2375`: `claude-code`, the sidecars, and the nested containers themselves, which are
  as trusted as the agent. Same-folder-name projects share that network (see Known limitations
  in the user docs).
- **Not combinable with the Docker proxy** (both set `DOCKER_HOST`); `initialize.sh` refuses the
  start, and also when `docker info` doesn't list `sysbox-runc`, so the start never falls back to
  an engine without Sysbox.
- **Resources:** `mem_limit` (`DEVCONTAINER_NESTED_ENGINE_MEMORY`, default `8g`) and
  `pids_limit: 8192` on the service bound everything nested inside it. Images and volumes persist
  in the volume `agent-sandbox-<worktree>-engine-data`.
- **Turning it off may leave the engine running:** compose doesn't remove services it no longer
  declares unless asked to (`--remove-orphans`), so the old `nested-engine` may stay on the `dev`
  network with its unauthenticated API. The user docs say to remove it by hand; a host check
  covers it.
- **Escape tests on the shipped setup** (no host path in the engine). Run 2026-12-03 on WSL2
  kernel 6.18.58.1, Docker Engine 29.10.0, Sysbox CE 0.7.2 with default sysbox-fs flags, and the
  pinned dind image (29.10.1). The probes are in [testing.md](testing.md#host-checks).

  | Probe, from a container the agent starts with `--privileged` | Result |
  |---|---|
  | Host paths Sysbox mounts into the engine (`/proc/1/mountinfo` of its init) | read-only from the host: only `/usr/src/linux-headers-<kernel>`, no `/lib/modules`. Writable: only the engine's own directories (`/etc/hosts`, `hostname`, `resolv.conf`, `/var/lib/sysbox/…/<id>`, the data volume) |
  | `remount,bind,rw` of the kernel headers (busybox `mount(2)` and util-linux 2.41) | refused; stays `ro,idmapped` |
  | `mknod` of the host disk's block device, then an `ext4` mount | both refused |
  | `-v /:/h` | the engine's root filesystem, not the host's |
  | `-v /app:/x` | empty directory |
  | Host view (`docker inspect`, `docker ps`) | `Privileged: false`, runtime `sysbox-runc`, memory and pid limits set; nested containers aren't listed |

  **Not covered:**
  - kernel or Sysbox vulnerabilities (one shared kernel);
  - other hosts, kernels or Sysbox versions: re-run after updating Sysbox, the dind pin or the
    kernel;
  - the same remount as root in the engine itself: inconclusive, because busybox `mount` didn't
    make the call. The nested container runs in the same user namespace, so the refused probe
    above covers the privilege level;
  - whether root-owned files can be made setuid on a host bind mount: moot while no host path is
    mounted.
- **Not verified in CI (no Docker in the container):** all of the above. See
  [testing.md](testing.md#host-checks).

## What the container can see about the host (not confidential)

The protections above are about **integrity** (the agent can't change what the host runs) and
**secret files** (masked). Host paths and the shape of the setup are **not** hidden, and can't
be hidden with this design:
- **`/proc/self/mountinfo`** lists every bind mount with its host source path: home directory,
  repo path, volume paths. It also shows which files are masked (`/null -> /app/.env`). Every
  process can read it, and Docker doesn't mask it.
- **Absolute host paths in the container are unavoidable:** the common gitdir is mounted at
  its real host path so git worktrees and submodule workspaces resolve.
- **The generated overlays are readable:** `.devcontainer/.generated/compose.{host,protect}.yml`.
  `shared/.env` and `compose.resolved.yml` are masked, because they contain interpolated `.env` values.

So masking these files wouldn't add confidentiality, which is why they stay visible. Don't
encode secrets in paths or directory names.

**Environment variables:**
- **Passed in:** only `container.env` (`env_file`) plus variables an overlay passes explicitly
  (e.g. `UV_VENVS_ROOT`, `UV_PROJECT_ENVIRONMENT` from `toolchains/uv/compose.yml`).
- **Not passed in:** the host-side values in `shared/.env` (`HOST_HOME`, `HOST_UID`/`GID`,
  `LOCAL_WORKSPACE_FOLDER`, `GIT_COMMON_DIR`, `WORKTREE_NAME`, `PROJECT_SLUG`,
  everything copied from `.env`). They are only used for compose interpolation. This is tidiness, not
  confidentiality: see above.

## Known limitations

The list lives in [.devcontainer/docs/security.md](../.devcontainer/docs/security.md#known-limitations), so derived
repos keep it (this folder is removed by the cleanup). Update it there.

## Maintaining

Treat changes to `remoteEnv`, `security-harden.sh`, `compose.core.yml`, `protect-paths.sh` and the socket cleanup as
security-relevant. They are duplicated in every variant's `devcontainer.json` (`remoteEnv`), so
keep all variants in sync.

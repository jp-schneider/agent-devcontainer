# Testing changes to the template

Inside the devcontainer, `docker build`/`run` are blocked by design, and the compose plugin isn't
installed. So verification is split between offline checks (runnable inside the container) and
host checks.

## Automated tests (`tests/`, bats)

Run everything, or one suite:

```bash
tests/run.sh
tests/run.sh tests/protect-paths.bats
BASH_UNDER_TEST=/bin/bash tests/run.sh   # scripts under test with another bash (macOS: 3.2)
```

- **Summary:** every run ends with the counts (run, passed, failed, skipped) and the failing tests
  with their file and first message line, read from bats' JUnit report by `tests/summary.py`
  (standard library only). The bats output above it is unchanged, and `tests/run.sh` exits with
  bats' status.
- **bats-core is a pinned dev dependency:** `tests/run.sh` uses `bats` from `PATH`, otherwise it
  downloads the version pinned in the script into `~/.cache`, outside the workspace, and checks
  the commit SHA.
- **Also needed:** `git`, `jq`, Python 3 with PyYAML. `uv run --with pyyaml` is used if
  PyYAML isn't installed.
- **The `template-dev` variant** has all of this, plus `shellcheck` (`template-complete-dev`:
  the same plus every toolchain). Inside it, `tests/run.sh`
  and the CI lint step
  (`git ls-files -z '*.sh' '*.bash' '.devcontainer/shared/bin/*' | xargs -0 shellcheck --severity=warning`)
  run as they are.
- **From VS Code:** *Tasks: Run Test Task* runs all suites; `.vscode/tasks.json` (template only)
  also has tasks for the current file, the selected test name (`--filter`), bash 3.2, and CI's
  shellcheck with findings in the Problems panel.
- **CI** (`.github/workflows/tests.yml`) runs on every push to `main` and on pull requests:
  - Ubuntu: `shellcheck --severity=warning` on all shell scripts, then all suites;
  - macOS: all suites with `/bin/bash` 3.2 as the bash under test, which checks the
    compatibility the host scripts promise.

| Suite | Covers |
|---|---|
| `protect-paths.bats` | read-only binds (main worktree, linked worktree, submodules, submodule workspace with generated pointer/config, `commondir` placeholder and planted-`commondir` aborts, `DEVCONTAINER_GIT_SUBMODULES_WRITABLE`, allowlisted repos and pointers), allowlist parsing (lenient spellings, comments, CRLF, ignored entries with warnings, unmatched entries), planted-repo aborts with the lines to add, secret masks (defaults, project file, `!` exceptions), awkward paths, `DEVCONTAINER_EDITABLE_BY_AGENT`, Python venvs (any name/depth, `create_host_path: false`, `.venv` placeholders at the root and `pyproject.toml` dirs, none inside venvs/`node_modules`/`.git`, pinned parents, symlink and root-venv warnings), `node_modules` (outermost only, placeholders next to `package.json`, node toolchain volume targets skipped, none inside venvs, symlink warning), `__pycache__` (existing ones, placeholders next to `.py` files, not in venvs/`node_modules`/`.git`, symlink warning, quoting, opt-out `DEVCONTAINER_PYCACHE_MOUNTS=0` only with a safe host prefix), pins: none inside read-only mounts (`.devcontainer/`, `.vscode/`, a submodule's `.devcontainer/`), `DEVCONTAINER_EDITABLE_BY_AGENT` |
| `summary.bats` | `tests/summary.py` on JUnit reports (counts, `error` as failed, skipped, several files, missing and unreadable reports exit 2); `tests/run.sh` prints the summary and keeps bats' exit status |
| `initialize.bats` | full `initialize.sh` on a repo copy with a fake `docker`: generated files, apt lists, `DEVCONTAINER_*` from `.env`, toolchain vs. `base`, the `latex` variant, several toolchains (order, missing-overlay warning, unknown toolchain), compose order, pycache warning and its opt-out, `.env.example` settings uncommented = empty `.env`; nested engine: aborts without `sysbox-runc` (fake `docker info`, hook `FAKE_DOCKER_RUNTIMES`) or with the proxy overlay, no `docker info` call when off |
| `pycache-check.bats` | `shared/pycache-check.sh`: warning when `PYTHONPYCACHEPREFIX` is unset, relative or inside the workspace (symlinks resolved), silent when outside or without Python files, the command per shell (bash/`.bash_profile`, zsh, fish, other; without `$SHELL` from `getent`, else `dscl`) and that it works when pasted, WSL line, opt-out, always exit 0; `--prefix-ok` exit codes |
| `env-examples.bats` | `.env.example`/`container.env.example`: every line commented out; every `DEVCONTAINER_*` the scripts and compose files read is listed and documented in `configuration.md`; container settings are known (`initialize.bats` checks that the values shown are the defaults) |
| `resolve-config.bats` | compose file list per variant, failure handling |
| `host-override.bats` | WSL detection (hooks `PROC_VERSION`, `WSL_LIB_DIR`); agent-worktrees volume and `AGENT_WORKTREES_DIR` only with `DEVCONTAINER_AGENT_WORKTREES=1` (hook `ENV_FILE`); nested engine only with `DEVCONTAINER_NESTED_ENGINE=1` (service, `DOCKER_HOST`, build args, volume; no keys that widen access); every WSL × worktrees × engine combination is valid YAML with each key once (duplicate-key loader, with a negative control) |
| `agent-worktree.bats` | `shared/bin/agent-worktree` in container mode (clones in a temp dir, hooks `AGENT_WORKTREE_*`): create (base, names, trusted files from `/app`, identity, `.worktreeinclude`, uv venv links), push and its guard, remove/prune/list/status (venvs removed too), feature off; host mode (git worktree next to the repo); hook input without jq |
| `variants.bats` | invariants across variants: identical `remoteEnv` and security settings (credential relays off), `initializeCommand`, compose order, socket cleanup in `postStartCommand` and the compose `command`, `shared/post-attach.sh` in `postAttachCommand`, `shared/post-start.sh`, each toolchain's overlay listed |
| `post-attach.bats` | `shared/post-attach.sh` in a fake `$HOME`: one warning per visible effect (VS Code helper, copied `~/.gitconfig`, Docker helper), none and no file when clean, file removed when the cause is gone; `credential` sections (plain, per-URL) removed from `~/.gitconfig` and the XDG config, other settings kept; the Dockerfile's `.bashrc` line prints the warning in interactive shells only, quietly and with status 0 otherwise |
| `socket-cleanup.bats` | `shared/socket-cleanup.sh` on a fake `/tmp`: relay sockets and the credential helper deleted at depth 1 and in `user/<uid>/`, look-alikes kept, the loop catches later sockets |
| `template-flow.bats` | "Use this template" → cleanup → customize → two updates (unrelated histories / tag); relative links in the kept docs resolve after cleanup; upgrade notes: version range (numeric), `## Unreleased` from a branch, empty sections dropped, control characters stripped, no file / unknown version |
| `release.bats` | `.github/release/prepare.sh`: VERSION bump, CHANGELOG sections, release commit, refusals; `--notes`; upgrade notes dated and committed, warning without notes; format of the repo's own `upgrade-notes.md` (three parts per entry); `version-to-release.sh` decisions |
| `docs.bats` | relative links and anchors in all tracked Markdown resolve (`md-links.py`, GitHub heading slugs); the checker itself on a broken file link and anchor |
| `toolchains.bats` | `shared/post-start.sh` dispatch (order, failures); uv `post-start.sh`: venv links (slugs, skipped dirs, existing links, root/venvs-dir arguments), `UV_CACHE_DIR` on the venvs volume; node `init-host.sh`: package dir discovery, generated overlay, mount points, host dirs, skipped paths |
| `latex.bats` | latex `post-start.sh` with fake curl/gpg/install-tl/tlmgr: signature by the pinned key (another key bundled with the installer is rejected), checksum, release year, interrupted install, offline, install-tl/tlmgr failures, lock, package names from both lists (only missing ones; non-names skipped); one test with real gpg (skipped without gpg); `init-host.sh`, `install.sh` PATH snippet, package lists |
| `gitignore.bats` | `.gitignore`: `.venv`, the uv `.venv-<worktree>.ct` symlinks and `__pycache__/` ignored at any depth; similar names not; LaTeX build files ignored, sources, `*.log` and `*.out` not |
| `adopt.bats` | `--adopt` in a foreign repo: legacy move (content, mode), seeding, `.gitignore` union, remaining conflicts, warnings, then a regular update; refusals |

**Rules for tests:**
- **Work dir outside the workspace** (`setup_workdir` in `tests/helpers.bash`). Tests create git
  repos, which `protect-paths.sh` would treat as planted and abort the next container start on.
- **A negative control per suite:** a deliberately wrong input that must fail. Otherwise a passing suite proves nothing. Try to explicitly handle edge cases, e.g., a missing overlay or toolchain, a planted repo, a missing apt package, a missing compose file, a missing `docker` binary, etc.
- **bash 3.2-safe assertions:** no `! cmd` or `[[ … ]]` mid-test, because they don't fail the
  test. Use `not_grep`, `output_has` and `[ … ]`.
- **Check that a new suite catches bugs:** break the script under test deliberately (one change
  at a time) and confirm the suite fails.

## Host checks

After changes to the Dockerfile, compose files or host scripts:

1. **Config:** `bash .devcontainer/shared/initialize.sh <variant> [<toolchain>...]`, then inspect
   `.devcontainer/.generated/compose.resolved.yml`, or run
   `docker compose -f … config` with the variant's file list. Check that every `${VAR}` resolved
   and that the expected mounts and args are present.
2. **Rebuild** each affected variant ("Rebuild and Reopen in Container").
3. **Inside the container:**
   - `claude --version` and the toolchain tools (`uv --version`; node: `node -v`, `pnpm -v`, `findmnt` on each `node_modules`; latex: first start installs TeX Live (log in `~/.local/texlive/install-2026.log`; signature check passes with the pinned fingerprint), `latexmk -v`, `lualatex`/`xelatex`/`biber` on a test document, a package from `.devcontainer/tex-packages.txt` installed on restart, `tlmgr install` works without root, a second project reuses the volume without downloading, LaTeX Workshop finds `latexmk` (PATH via the environment probe), builds on save, shows the PDF, `latexindent` formats).
   - `ls /usr/lib/wsl` (WSL only).
   - `nvidia-smi` (GPU variants).
   - `env | grep -E 'VSCODE_IPC|GIT_ASKPASS|SSH_AUTH_SOCK'` should print nothing, or only empty values.
   - Credential relays: `git config --show-origin --get-regexp credential` prints nothing;
     after a window reload and 10 s, `find /tmp -maxdepth 3 -name '*.sock'` lists no
     `vscode-ipc-`, `vscode-git-`, `git-graph-askpass-` or `vscode-remote-containers-` sockets
     and no `vscode-remote-containers-*.js`; `ps -ef | grep socket-cleanup` shows the loop.
     A push from the Source Control panel fails (or only prompts) instead of succeeding.
   - Host settings warning: without the three `dev.containers.*` host user settings, a new
     terminal shows the warning naming the missing ones; with them set and after a rebuild, no
     warning and no `~/.gitconfig`. Either way `~/.gitconfig`, if present, has no `credential`
     section after attach.
   - `docker` is not installed unless the proxy overlay is enabled (then `docker ps` works).
   - Nested engine, off (default): no `nested-engine` container. On (`DEVCONTAINER_NESTED_ENGINE=1`,
     Sysbox installed, rebuild): `docker info` reports the engine's server, not the host's;
     `docker compose version` and `docker buildx version` work; `docker run --rm hello-world` and
     `docker compose up` of a two-service stack work, a published port answers at
     `nested-engine:<port>`; `docker run --rm --privileged -v /:/h busybox ls /h` shows the
     engine's filesystem, not the host's; `docker run --rm -v /app:/x busybox ls /x` shows an
     empty directory, not the workspace; on the host, `docker ps` doesn't list the nested
     containers, and `docker inspect <engine>` shows `"Privileged": false` and runtime `sysbox-runc`.
     Without Sysbox, the start aborts with the `sysbox-runc` message; with the proxy overlay listed
     too, with the "can't be combined" message. After the image build, `dpkg -l docker.io containerd
     runc` lists none of them (only the CLI and plugins). Switching it off again and rebuilding:
     note whether `docker ps -a --filter name=-engine` on the host still shows the engine (orphan).
   - Nested engine, escape probes (after updating Sysbox, the dind pin or the kernel; results in
     [security.md](security.md#nested-container-engine-opt-in)). In the container:
     ```bash
     # host-sourced mounts of the engine: only the kernel headers may be read-only from the host
     docker run --rm --privileged --pid=host busybox cat /proc/1/mountinfo
     # kernel headers stay read-only (expect "permission denied" and "ro,…")
     for img in busybox debian:trixie-slim; do
       docker run --rm --privileged -v /usr/src:/s "$img" sh -c '
         m=$(ls -d /s/linux-headers-*); mount -o remount,bind,rw "$m" 2>&1
         echo "$(grep " $m " /proc/self/mountinfo | cut -d" " -f6)"
         mount -o remount,bind,ro "$m" 2>/dev/null; true'
     done
     # host disk: mknod and mount must both be refused
     docker run --rm --privileged --pid=host busybox sh -c '
       mm=$(grep " /var/lib/docker " /proc/1/mountinfo | cut -d" " -f3)
       mknod /tmp/d b ${mm%:*} ${mm#*:} || echo "mknod: refused"
       mkdir -p /mnt/h; mount -t ext4 -o ro,noload /tmp/d /mnt/h 2>&1 || echo "mount: refused"'
     ```
     On the host: `docker inspect <engine> --format '{{.HostConfig.Privileged}} {{.HostConfig.Runtime}}
     {{.HostConfig.Memory}} {{.HostConfig.PidsLimit}}'` prints `false sysbox-runc <bytes> 8192`.
   - Project packages from `.devcontainer/apt-packages.txt` are installed (`dpkg -l <pkg>`).
   - Protection (each write must fail, with "Read-only file system" or "Device or resource busy"):
     `touch /app/.devcontainer/x`, `touch /app/.git/hooks/x`, `git config foo.bar 1`,
     `echo {} > /app/.claude/settings.json`, `mv /app/.vscode /app/v2`.
   - Venvs: with a host `.venv` (`uv venv` on the host), `touch /app/.venv/x` and
     `mv /app/.venv /app/v2` fail; without one, an empty `.venv/` appears on the host and
     `mkdir /app/.venv/x` fails; afterwards `uv sync` and `python -m venv .venv` **on the host** fill
     the empty placeholder; the uv toolchain's `uv sync` in the container still works; a removed
     host venv between `initialize.sh` and the start makes the start fail, not create an empty dir.
   - `node_modules` (a project with `package.json`): without the node toolchain,
     `touch /app/node_modules/x` fails and `npm install` **on the host** fills the placeholder; with
     it, `findmnt /app/node_modules` shows the volume (not a read-only bind) and `npm install` in
     the container works.
   - Bytecode: `python3 -c 'import sys; print(sys.pycache_prefix)'` prints
     `/home/vscode/.cache/pycache`; in a project with `pkg/m.py`, `touch /app/pkg/__pycache__/x`
     fails, `rm -r /app/pkg` fails ("Device or resource busy", the documented cost) and
     `python3 -c 'import pkg.m'` works without writing into `pkg/__pycache__`. On the host, the
     start log shows the `pycache-check` warning until `PYTHONPYCACHEPREFIX` is set (paste the
     printed command, restart VS Code), then none.
   - `cat /app/.env` prints nothing; variables from `container.env` are in `env`.
   - `env | grep -E "HOST_HOME|LOCAL_WORKSPACE_FOLDER|GIT_COMMON_DIR"` prints nothing, while `UV_PROJECT_ENVIRONMENT` is set.
   - A commit still works: `git commit --allow-empty -m test`, then `git reset --soft HEAD~1`.
   - VS Code: Source Control still shows the main repo (with `git.autoRepositoryDetection: false`
     it may need "Git: Open Repository" once; note which), and a planted repo is **not** auto-opened.
   - `echo x > /app/.git/commondir` fails (read-only); `cat /app/.git/commondir` prints `.`.
   - Agent worktrees, off (default): `echo "$AGENT_WORKTREES_DIR"` is empty, `claude -w t` fails
     with the hint to set `DEVCONTAINER_AGENT_WORKTREES=1`. On (`=1`, rebuild): `findmnt /worktrees`
     shows the volume, owned by the user; `claude -w t` starts in `/worktrees/t`; a subagent with
     `isolation: worktree` works in `/worktrees/agent-…`; a commit there and `agent-worktree push`
     create `worktree-t` in `/app` with your host identity as author; `agent-worktree list` and
     `prune` behave; the clone survives a rebuild; the start prints the summary line;
     `ls -l /usr/local/bin/agent-worktree` is root-owned. On the host, `claude -w h` creates
     `../<repo>.worktrees/h` and the next container start doesn't abort.
   - uv (python variants): `echo $UV_CACHE_DIR` is `/home/vscode/.virtualenvs/.uv-cache`; after
     `uv sync` in a project, `stat -c %h` on a file in its venv's `site-packages` is > 1 (hardlinked);
     after a rebuild a second `uv sync` downloads nothing. With agent worktrees on, a clone of a
     project with `pyproject.toml` has `.venv-*.ct` pointing into
     `~/.virtualenvs/<worktree>-devcontainer-worktrees/<name>/`, which `agent-worktree remove` deletes.
   - With `DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1`: a commit inside a submodule works, nested too;
     `touch <submodule gitdir>/hooks/x` and `mkdir /app/.git/modules/new` fail.
   - Submodule workspace (open a submodule B of some repo A): `git status` and a commit work in
     B; `git remote -v` shows a remote added on the host (`git -C A/B remote add probe /x`)
     without restart; a nested submodule of B works too (`git -C /app/<nested> status`).
   - Submodule's host-trusted paths (a repo with a submodule `sub`): `touch /app/sub/.devcontainer/x`,
     `echo {} > /app/sub/.mcp.json` and `echo {} > /app/sub/.claude/settings.json` fail;
     `touch /app/sub/.claude/x` works (remove it afterwards).
   - A planted repo aborts the next start: `git init /app/planted`, then rebuild, then expect
     `protect-paths: ABORT`. Remove the repo afterwards.
4. **Labels** (from the host or via the proxy): the container's `com.docker.compose.project` is
   `<slug>_devcontainer`, and other projects' containers are untouched.

**Migration gotchas** seen when the compose layout changed:
- **Container name in use:** the old container (different project name) blocks the name; fix
  with `docker rm -f claude-code-<worktree>`.
- **Orphaned proxy:** a proxy container left behind after removing the overlay keeps running;
  remove it with `docker rm -f`.

## Cleanup workflow

Only testable on GitHub:
1. Mark the template repo as a template.
2. Create a throwaway repo from it.
3. Within ~2 minutes, expect a "Clean up template files" commit by `github-actions[bot]`.

## Not yet covered

- bash 3.2 (macOS) execution of the host scripts.
- A native Linux and a macOS host.
- The real GitHub Actions run.

# Changelog

All notable changes to this template. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versions follow [Semantic Versioning](https://semver.org/). While the version is 0.x, a minor
release may contain breaking changes; they are listed under **Changed** with migration notes.

Repos created from the template can update with `.devcontainer/update-from-template.sh <tag>`
(see [.devcontainer/docs/updating.md](.devcontainer/docs/updating.md)).

## [Unreleased]

## [0.1.9] - 2026-12-03

**Updating from 0.1.8 or older:** this release changes how the workspace behaves in the container
(read-only host venvs, `node_modules` and `__pycache__`; Python directories can't be renamed
there) and adds a start warning. Your current update script doesn't show upgrade notes yet: read
the `Unreleased` section of `.devcontainer/docs/upgrade-notes.md`, which arrives with the merge.

### Security
- **Host venvs in the workspace were writable by the agent.** A venv created on the host inside
  the workspace (`.venv/`, `venv/`, `.tox/*`, …) could be changed from the container (`bin/activate`,
  console scripts, a `*.pth` file that runs on every interpreter start); the next use on the host
  ran that code, and since venvs are gitignored, `git diff` didn't show it. `protect-paths.sh` now
  mounts every directory with a `pyvenv.cfg` read-only (`create_host_path: false`), and creates an
  empty read-only `.venv/` placeholder at the workspace root and next to every `pyproject.toml`
  where none exists, so the agent can't plant one under the default name either. Create your host
  venv in the placeholder as usual. Not covered: venvs the agent creates during a session under
  other names, and a `.venv` that is a symlink (the start warns); see
  [.devcontainer/docs/security.md](.devcontainer/docs/security.md).
- **Host `node_modules` in the workspace were writable by the agent** (same problem: `npm test`,
  `npx` and build scripts run its code on the host). Without the node toolchain, or in package
  directories it skips, every `node_modules` is now read-only, and a missing one next to every
  `package.json` becomes an empty read-only placeholder; `npm install` on the host fills it. The
  node toolchain's own volumes are unchanged (they already hid the host copy). Protection mounts
  inside a read-only directory (e.g. a `.venv` or `node_modules` placeholder under
  `.devcontainer/`) don't make the directories above them writable.
- **Python bytecode caches in the workspace were writable by the agent.** Host Python loads a
  `__pycache__/*.pyc` instead of the `.py` when it matches the source's timestamp and size, so
  agent bytecode could run on the host with no change visible in `git diff`. Every `__pycache__`
  is now read-only, and every directory with a `.py` file gets an empty read-only one; container
  Python keeps its caches in `~/.cache/pycache` (`PYTHONPYCACHEPREFIX`). **Cost:** Python source
  directories can't be renamed, moved or deleted inside the container; do that on the host.
  Every start now warns when `PYTHONPYCACHEPREFIX` isn't set on the host (or points into the
  workspace) and prints the command for your shell; set it, so host Python (3.8+) ignores the
  workspace's caches (opt out of the warning with `DEVCONTAINER_PYCACHE_WARN=0` in `.env`). Once
  it is set, `DEVCONTAINER_PYCACHE_MOUNTS=0` in `.env` drops the read-only `__pycache__`
  directories and their cost (ignored, with a warning, while the host variable isn't set). Not
  covered: a `.pyc` placed directly next to the code; see `.devcontainer/docs/security.md`.
  `.gitignore` now ignores `__pycache__/`.

### Added
- **Release bump without typing the version (template maintainer).** `prepare.sh --bump
  major|minor|patch` computes the next version from `.devcontainer/VERSION` (one step up, the lower
  parts reset to 0) and then does the same as `prepare.sh X.Y.Z`. `major` warns on stderr. The
  VS Code task "release: bump version…" asks for the kind from a pick list.
- **Upgrade notes shown on update.** New `.devcontainer/docs/upgrade-notes.md`: per release, what
  changes in use, how to get the old behaviour back (or that there is none) and the security
  reason. `update-from-template.sh` prints the sections after your old version up to the new one
  (plus `## Unreleased` from a branch), read as data from the merged template version with control
  characters removed, and keeps them in `.devcontainer/.generated/upgrade-notes.md`.
  `prepare.sh` dates the `## Unreleased` section and commits it with the release, and warns when
  a release has Changed, Removed or Security entries but no notes. Updates run by an older script
  print none: read the file after merging. See `.devcontainer/docs/updating.md#upgrade-notes`.
- **`.env.example` and `container.env.example`:** every setting for `.env` (all `DEVCONTAINER_*`
  switches) and for `container.env`, with a description, the default and, where a switch lowers a
  protection, the security note. Reference only: every line is commented out and shows the
  default, and nothing copies them (a copied default would stay fixed when a later version
  changes it). A test keeps them complete and checks that the values shown are the defaults.
- **Test summary.** `tests/run.sh` ends with the counts (run, passed, failed, skipped) and the
  failing tests with their file, read from bats' JUnit report by `tests/summary.py` (standard
  library only). The bats output is unchanged and the exit status is bats's. Pytest's `--junitxml`
  reports can be summarised the same way later.
- **Agent worktrees: submodules.** In a clone, each submodule initialized in the workspace is now a
  symlink to the workspace's checkout of it (skip-worktree on the gitlink, so `commit -a` can't
  replace the submodule with the link), so uv path sources into submodules work without a checkout.
  New `agent-worktree submodules [<path>…]` replaces a link by an isolated checkout, offline from
  the workspace's repository of it, nested submodules included; `AGENT_WORKTREE_SUBMODULES` in
  `container.env` does that at creation. It refuses unless that repository is writable
  (`DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1`), before any work exists, so work can't get stuck in a
  clone. `push` pushes checked-out submodules first (branch `worktree-<name>` in their repository,
  same guard) and checks everything before writing; it refuses when the clone records a submodule
  commit the workspace won't have. `remove`/`prune`/`list` count work in checked-out submodules.
  See `.devcontainer/docs/customizing.md#how-do-agents-work-in-parallel-worktrees`.

- **Nested container engine (opt-in, needs Sysbox on the host).** With
  `DEVCONTAINER_NESTED_ENGINE=1` in `.env`, the start adds a `nested-engine` service (`docker:dind`
  with the `sysbox-runc` runtime, not privileged, no ports, its own data volume, memory and process
  limits), and the agent gets `docker`, `docker compose` and `docker buildx` against it, never the
  host's Docker. For setting up and debugging compose stacks with the agent. The workspace isn't
  mounted into the engine (no bind mounts from `/app`; files go in by `COPY`). The start aborts without `sysbox-runc`
  on the host, and together with the Docker proxy overlay. `host-override.sh` now writes each
  compose key once whichever host parts are on. Tested against escape probes on WSL2 with
  Sysbox CE 0.7.2 (results and probes in the template's `docs/security.md` and `docs/testing.md`).
  See `.devcontainer/docs/configuration.md#optional-nested-container-engine`.

### Changed
- **Agent worktrees: the hooks are registered automatically.** With
  `DEVCONTAINER_AGENT_WORKTREES=1`, `initialize.sh` (new `shared/claude-hooks.sh`) adds Claude
  Code's `WorktreeCreate`/`WorktreeRemove` hooks to `.claude/settings.local.json` unless
  `.claude/settings.json` or `.claude/settings.local.json` already has a `WorktreeCreate` hook.
  Before, existing projects had to merge them by hand, and if they forgot, Claude Code failed with
  "could not confirm that this repository's .git entry belongs to the folder". No JSON tool is
  needed on the host. If `.claude/settings.local.json` already has a `hooks` section or isn't a
  plain JSON object, the start stops and explains how to add them by hand (see
  `.devcontainer/docs/customizing.md#how-do-agents-work-in-parallel-worktrees`).
- **Agent rules:** when no worktree can be made, the agent stops and asks instead of switching
  branches in `/app`, and it no longer tries `git worktree add`, which leaves a stray branch behind
  even though it fails.

### Fixed
- **uv: no more venv links inside venvs.** The uv toolchain's start step linked a venv for every
  `pyproject.toml` under `/app`, including those inside a real venv directory (e.g. an old host
  `.venv`, whose installed packages may ship one). That left stray links in `site-packages` and
  stray directories on the virtualenvs volume. Directories with a `pyvenv.cfg` and `site-packages`
  are now skipped (and no longer walked at every start). Leftovers stay; remove them by hand.
- **Docs: switching an existing venv to hardlinks.** A venv from before the uv cache moved to the
  virtualenvs volume keeps its copied files until `uv sync --reinstall` (a plain `uv sync` changes
  nothing). See `.devcontainer/docs/configuration.md`.

## [0.1.8] - 2026-12-02

### Security
- **Protected paths could be moved aside.** A directory that only *holds* read-only mounts
  (`/app/.git`, `/app/.claude`, a nested repo's `.git` or `.claude`, or any directory above them)
  could be renamed by the agent, the mounts moving along; a fresh `.git` with its own `config` and
  hooks, or a `.claude/settings.json` with hooks, could then take its place and run on the host.
  `protect-paths.sh` now binds every such directory onto itself, so it is a mount point and
  renaming fails with "Device or resource busy". Contents stay writable; the agent can no longer
  rename or `git mv` these directories (submodules, allowlisted nested repos).

### Added
- **Agent worktrees in the container (opt-in).** `DEVCONTAINER_AGENT_WORKTREES=1` in `.env`:
  `claude --worktree` and subagents with `isolation: worktree` get a full clone of `/app` in the
  volume `agent-sandbox-<worktree>-worktrees` at `/worktrees` (survives rebuilds, never read by the
  host), on branch `worktree-<name>` from the workspace's commit (`AGENT_WORKTREE_BASE` in
  `container.env` for another start point). The new `agent-worktree` command (root-owned in the
  image) serves Claude Code's `WorktreeCreate`/`WorktreeRemove` hooks, now in
  `shared/claude-settings.default.json` (existing projects: copy the `hooks` section, see
  `.devcontainer/docs/customizing.md#how-do-agents-work-in-parallel-worktrees`), and offers `push`
  (branch into `/app`; refuses commits touching host-trusted paths, an accident guard), `list`,
  `remove` (keeps unpushed or uncommitted work unless `--force`), `prune` and a summary line at every
  start. Clones get `/app`'s `.claude/settings*.json` and `.mcp.json` and commit with the host's git
  identity (`.devcontainer/.generated/git-identity.gitconfig`, written by `initialize.sh`). With the
  uv toolchain, each clone gets its own venvs on the virtualenvs volume, removed with the clone.
  Rebuild needed.

### Changed
- **Claude Code worktrees on the host** (with the new hooks) go to `<repo>.worktrees/<name>` next to
  the repo instead of `.claude/worktrees/` inside it, which aborted the next container start.
- **`.devcontainer/allowed-nested-git.txt` is easier to get right.** Before, only the exact
  directory (`libs/foo`) matched; `libs/foo/.git`, `./libs/foo`, `libs/foo/`, Windows line endings
  or a comment silently didn't, and the start aborted with the same message. Now these spellings
  are accepted, `#` comments work (whole line or after an entry), entries that are ignored
  (absolute, `..`, the workspace itself) or match no nested repo produce a warning, and the abort
  message prints the exact lines to add. Entries that worked before still work. See
  `.devcontainer/docs/security.md#protected-paths`.
- **uv: the cache is on the virtualenvs volume** (`UV_CACHE_DIR=~/.virtualenvs/.uv-cache`), per
  project. It survives rebuilds, and uv hardlinks packages into the venvs instead of copying them
  (measured: torch CPU, 800 MB → about 6 MB per extra venv, 2.0 s → 0.4 s). Opt out with
  `UV_LINK_MODE=copy` in `container.env`. The old cache in the container is dropped; the first
  sync after the rebuild downloads again. Rebuild needed.

## [0.1.7] - 2026-11-05

### Added
- **LaTeX: `latex` variant and `latex` toolchain.** Upstream TeX Live 2026 (a curated set, not
  scheme-full) with latexmk, biber, chktex and latexindent; the variant adds LaTeX Workshop (build
  on save into `output/` next to the `.tex` file, PDF in a VS Code tab, SyncTeX). The toolchain can be added to any variant
  (`initialize.sh <variant> … latex`). TeX Live is installed on the first start into a Docker
  volume shared across projects (`agent-sandbox-latex-texlive`, ~3.5 GB, up to two hours depending on the mirror); the
  installer is verified against TeX Live's signing key (pinned fingerprint). `tlmgr` works
  without root. Project packages go in the new `.devcontainer/tex-packages.txt` (yours, like
  `apt-packages.txt`; seeded by `--adopt`, create it in existing repos); see
  `.devcontainer/docs/customizing.md#how-do-i-write-latex`. No display is forwarded, so desktop
  editors like TeXstudio don't run in the container.

- **Template development: `template-complete-dev` variant** (template repository only, removed by
  the cleanup): `template-dev` plus every toolchain (uv, node, latex) and their extensions, for
  working on the toolchains side by side. A test keeps it listing every toolchain.

### Changed
- **`.gitignore` ignores LaTeX build files** (`*.aux`, `*.bbl`, `*.bcf`, `*.blg`, `*.fdb_latexmk`,
  `*.fls`, `*.run.xml`, `*.synctex.gz`, `*.toc`). Not `*.log` or `*.out`, which other tools use too.

## [0.1.6] - 2026-11-05

### Security
- **VS Code relayed your git credentials into the container.** With VS Code's defaults, a push
  from the Source Control panel in the container succeeded: the Git extension's askpass answered
  with your GitHub login, and the Dev Containers credential helper (recreated on every window
  reload) forwards to your host's credential manager. Every variant now sets
  `github.gitAuthentication` and `git.terminalAuthentication` to `false`; the credential helper
  needs a host setting (next entries).
- **The socket cleanup missed most sockets and stopped after 5 minutes.** It searched `/tmp` to
  depth 2, but VS Code puts its sockets in `/tmp/user/<uid>/`. The new `shared/socket-cleanup.sh`
  searches to depth 3, also removes the Git Graph askpass socket and the credential helper script,
  and runs every 5 seconds for the container's lifetime (and once from `postStartCommand`).
- **Your host's `~/.gitconfig` and credential helpers can still reach the container.** VS Code
  copied it although `dev.containers.copyGitConfig` was `false` in `devcontainer.json`: VS Code
  reads it, `gitCredentialHelperConfigLocation` and `dockerCredentialHelper` only from your user
  settings. They are removed from the variants (they had no effect there). **Set all three in your
  VS Code user settings on the host** (`copyGitConfig: false`,
  `gitCredentialHelperConfigLocation: "none"`, `dockerCredentialHelper: false`) and rebuild (see
  `.devcontainer/docs/customizing.md#how-do-i-commit-and-push`). New `shared/post-attach.sh`
  (`postAttachCommand` of every variant) warns in every new terminal while one of them is missing
  (rebuild needed: `.bashrc` changed in the Dockerfile) and removes credential sections from a
  copied git config; the rest of it stays readable by the agent.
- **The docs claimed the agent can't push.** The agent runs as the same user as the VS Code
  server, so deleting sockets and unsetting variables only stops accidental use; the VS Code
  settings above are what keeps your credentials out. Documented as a known limitation, with the
  remaining reach (`code` commands, credential prompts on your screen, the Wayland socket).

### Changed
- Variants' `postStartCommand` calls `bash /app/.devcontainer/shared/socket-cleanup.sh --once`
  instead of an inline `find`. Custom variants: replace the `find …` part the same way, and add
  `"postAttachCommand": "bash /app/.devcontainer/shared/post-attach.sh"`.
- Because the cleanup now reaches `/tmp/user/<uid>/` and keeps running, `code <file>` in the
  container's terminal stops working a few seconds after attach (the IPC socket is deleted, which
  the old loop meant to do but mostly missed), and so do credential prompts from Source Control and Git Graph.

## [0.1.5] - 2026-11-04

### Changed
- **User docs moved to `.devcontainer/docs/`, one page per task:** getting started, everyday use,
  updating, customizing, configuration, security (incl. known limitations), troubleshooting.
  `.devcontainer/README.md` is now the entry page with an index. `REFERENCE.md` became
  `docs/configuration.md` (protected paths moved to `docs/security.md`), `CUSTOMIZING.md` became
  `docs/customizing.md` (troubleshooting moved to `docs/troubleshooting.md`). Links to the old files
  or to README sections from outside the repo need updating.

### Added
- **`docs/updating.md`: full usage of `update-from-template.sh`:** arguments and options, what each
  step does, which files are yours and which the template's, merge base and squash merges, ignored
  files in the way, and a problems table. Notable: an existing `template` remote is used as it is;
  `<template-url>` only applies when there is none. `git merge --abort` undoes an update.
- **`docs/configuration.md`: all `.env` settings in one table** (`DEVCONTAINER_GIT_SUBMODULES_WRITABLE`,
  `DEVCONTAINER_EDITABLE_BY_AGENT`, the LM Studio ones, your own `DEVCONTAINER_*` variables).

## [0.1.4] - 2026-10-26

### Fixed
- **`update-from-template.sh` left conflicts on files you don't have.** When the template changed a
  file under a project-owned path (`.claude/`, `docs/`) that the project doesn't have (e.g. removed
  by the cleanup), the conflict stayed unresolved and was listed as one to resolve. These files are
  now dropped like other template additions there. git's own merge report, which listed every such
  file and every changed template-only file as "deleted in HEAD and modified", is no longer
  printed; the script's final list of remaining conflicts is (unless the merge doesn't start).
- **`update-from-template.sh` conflicted on files you never changed** on the first update and after
  a squash-merged one (no common history with the template, so every file that differs
  conflicted). It now uses the template release in `.devcontainer/VERSION` as the merge base, so
  only files you changed since that release conflict, and the commit links the histories again.
  Without a release tag for `VERSION` it merges as before.
- **`update-from-template.sh` could overwrite ignored local files.** git treats ignored files as
  expendable: one at a path where the template has a file this repo doesn't track (or a file where
  the template has a directory) was replaced without notice. The script now lists them before
  merging and, in a terminal, asks: abort, back up all as `<name>.bak`, overwrite all, or decide per
  file. Without a terminal it stops unless `--ignored=backup|overwrite|ask` says otherwise.
- **`update-from-template.sh` refused to run with dirty submodules.** Changes inside submodules and
  unstaged new submodule commits no longer count as a dirty working tree (the template has no
  submodules, and only staged changes are committed); anything staged still does.

## [0.1.3] - 2026-10-24

### Security
- **Documented: projects are told apart by folder name only.** Two checkouts with the same folder
  name share the compose project, container, network and volumes (Claude config with login,
  venvs), and reach each other's sidecars. New entry in
  [Known limitations](.devcontainer/docs/security.md#known-limitations); unique names are planned for 0.2.
- **Host-trusted paths in submodules are read-only.** Before, only the workspace root's
  `.devcontainer/`, `.vscode/`, `.claude/settings*.json` and `.mcp.json` were protected; the agent
  could change them in a submodule (or allowlisted nested repo) and run code on the host when that
  repo was opened on its own (as a devcontainer, in VS Code, with Claude Code). Now they are
  read-only in every known nested repo; the rest of its `.claude/` stays writable. Missing settings
  files are created as placeholders, as at the root, and show as untracked in the submodule.

- **A planted `.git/commondir` could run code on the host.** git reads `commondir` in any gitdir
  and then takes `config` and `hooks/` from the directory it names, so one file written into the
  writable part of `.git` bypassed the read-only `config` and `hooks/` (e.g. `core.fsmonitor`, run
  by the next `git status` on the host). Every protected gitdir now gets a read-only placeholder
  `commondir` containing `.` (the gitdir itself; created on the host if missing), and a start
  aborts if the workspace's or an allowlisted repo's gitdir already has another one.

### Added
- **`DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1`** (host-only `.env`): commits inside submodules from
  the container. Checked-out submodule gitdirs, nested ones too, become writable with the main
  repo's protection (their hooks, config, `modules/`, `worktrees/` and `commondir` stay
  read-only); `modules/` itself stays read-only. Off by default; every start warns when it's on.

### Fixed
- **Workspace that is itself a submodule:** git works in the container. Before, the mount pointed
  to a non-existent `<super>/.git/modules/.git` and the relative `.git` pointer didn't resolve from
  `/app`. Now the submodule's gitdir is mounted at its host path (superproject not mounted) and
  `/app/.git` plus the gitdir's `config` are generated (`core.worktree = /app`, host config
  included, so it stays live); nested submodules too. `GIT_MAIN_REPO_PATH` in `shared/.env` is now
  `GIT_COMMON_DIR` (the gitdir itself).
### Changed
- **Template repo only: `prepare.sh` commits the release.** It refuses a dirty working tree
  (untracked files included), then commits `CHANGELOG.md` and `.devcontainer/VERSION` as
  "Release vX.Y.Z"; the separate `git commit` step is gone. `--notes` is unchanged.

## [0.1.2] - 2026-10-24

### Changed
- **Template repo only: releases publish on merge.** A pull request that bumps the version with
  `.github/release/prepare.sh` releases when merged: `release.yml` checks the bump
  (`version-to-release.sh`) and creates the tag and the GitHub release from the CHANGELOG section.
  No manual tag step. Repos created from the template get `release.yml` too (inert there); the
  cleanup lists it with the other template workflows to delete.

## [0.1.1] - 2026-10-22

### Added
- **`.devcontainer/apt-packages.txt` ships** (comments only, format in its header), so the project
  apt list is visible. It is project-owned: template updates leave it alone, `--adopt` adds it.
  Repos created from 0.1.0 don't get it by updating; create it when you need it.

### Changed
- **The cleanup asks you to delete the template's workflow files** (`tests.yml`,
  `template-cleanup.yml`): the workflow isn't allowed to, so its run summary shows the `git rm`
  command, and the quick start lists it. Run by hand, `cleanup.sh` deletes them itself.
  Repos created from 0.1.0 can delete them the same way, plus `.github/workflows/release.yml`;
  none of them runs there.
- **Template repo only:** releases go through a pull request (see CONTRIBUTING.md); the release
  workflow is gone, because it can't push to a `main` that requires pull requests.

## [0.1.0] - 2026-10-21

First public version.

### Added
- **Hardened core:** non-root user, `cap_drop: ALL`, `no-new-privileges`, VS Code IPC and
  credential-helper hardening, no Docker socket by default (read-only proxy as an opt-in overlay).
- **Variants** composed from a shared core and overlays: `base` (no toolchain, a generic
  quickstart), `python-uv-cpu` and `python-uv-gpu`.
- **Toolchains**, pluggable and combinable (`initialize.sh <variant> <toolchain>...`, e.g.
  `uv node`; installed and started in that order):
  - `uv` for Python;
  - `node`: Node via fnm (pinned, checksum-verified; per-project versions from `.nvmrc` /
    `.node-version`), npm, pnpm/yarn via corepack (`packageManager`), one volume per
    `node_modules`. Shipped in no variant; CUSTOMIZING.md shows how to add it.
- **Read-only protection** of host-executed paths (`.devcontainer/`, git hooks/config/modules/worktrees,
  Claude and VS Code settings, `.mcp.json`), and an abort on planted nested git repos.
- **Secret masking** via regex patterns, `container.env` vs. host-only `.env`, Claude Code deny
  rules, and a container-only VS Code `files.exclude`.
- **Local models (LM Studio):** `claude-local` (in every image) runs Claude Code against
  LM Studio's Anthropic-compatible API. Two opt-in overlays: `compose.lmstudio-host.yml` (server on
  the host) and `compose.lmstudio-sidecar.yml` (headless llmster container, pinned and
  checksum-verified, sharing the host's model folder). See CUSTOMIZING.md.
- **Project customization:** `compose.project.yml`, project/variant `apt-packages.txt`,
  `DEVCONTAINER_*` compose variables, `CUSTOMIZING.md`.
- **Host detection** (WSL2 / generic), resolved compose config for inspection.
- **Template lifecycle:**
  - a cleanup workflow for new repos: resets README/CLAUDE.md/`.claude/`, removes template-only
    files, moves the template's `LICENSE` to `.devcontainer/LICENSE` so the root is free for the
    project's own;
  - `update-from-template.sh` for updates (default: the latest release tag; `.gitignore` conflicts
    resolved as ours plus the template's missing lines);
  - `update-from-template.sh --adopt` for repos not created from the template: moves the previous
    devcontainer config to `.devcontainer.legacy/`, seeds missing files, lists tracked files that
    are now ignored.
- **CLAUDE.md snippets** in `.devcontainer/claude-md/` to copy as needed: research projects
  (scientific rigor, reproducible runs, plots) and personal preferences in a gitignored
  `CLAUDE.local.md`. The generic `CLAUDE.md` points to them.
- **`.claude/` private by default:** agent plans, memory and scratchpad go to the gitignored
  `.claude/private/`; entries are published by moving them out of it (see `CLAUDE.md`).
- **`.gitignore`** for Python venvs (`.venv`, the uv toolchain's `.venv-<worktree>.ct` links) and
  `node_modules/`.
- **Docker resource names** use the prefix `agent-sandbox-`; `claude-code-*` resources from
  pre-release setups keep working.
- **Template development (template repo only):** bats-core suites in `tests/` with `tests/run.sh`
  (pinned bats), CI on Ubuntu (plus shellcheck) and macOS with bash 3.2, the `template-dev`
  variant, VS Code test tasks (`.vscode/tasks.json`), and a release workflow (Actions → Release:
  tests, `VERSION`, changelog, tag, GitHub release).

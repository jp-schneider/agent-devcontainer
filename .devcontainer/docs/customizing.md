# Customizing the devcontainer

How to adapt the container to your project without weakening its protections. Getting started:
[getting-started.md](getting-started.md); how it works: [configuration.md](configuration.md).

## Ground rules

- **Make changes on the host.** Everything under `.devcontainer/` is read-only inside the container,
  so the agent can't change what runs on your host. You edit it from the host, then **rebuild**
  (VS Code: "Dev Containers: Rebuild Container"). A plain reopen doesn't pick up image changes.
- **Leave `shared/` alone where you can.** It belongs to the template; local edits there conflict
  when you pull template updates (`update-from-template.sh`). Put project changes in the files
  named below (variant folder, project files). Keep edits to a variant's `devcontainer.json` small.
- **There is no `sudo` in the container.** System-level changes happen at image build, never at
  runtime.

## FAQ

### How do I install a VS Code extension?

While you can install extensions in the container via the Extensions view, they are not saved in the image and don't survive a rebuild. To have them persist across rebuilds, add them to the variant's `devcontainer.json` so they are installed at build time.
Add its ID (the unique identifier mentioned in the extension's details) to the variant's `devcontainer.json` optionally perform a rebuild to test it. For example, to add the "Even Better TOML" extension:

```jsonc
// .devcontainer/<variant>/devcontainer.json
"customizations": {
  "vscode": {
    "extensions": [
      "ms-python.python",
      "tamasfe.even-better-toml"   // new
    ]
  }
}
```

- **Find the ID** in the Extensions view: right-click → "Copy Extension ID".
- **Personal extensions** that only you want (themes, keymaps) belong in your host VS Code user
  setting `dev.containers.defaultExtensions`, not in the repo.
- **Extensions run inside the container with the agent's permissions** and can read the workspace.
  Prefer well-known publishers.

### How do I install system (apt) packages?

List them in an apt package file, then rebuild:

| File | Applies to |
|---|---|
| `.devcontainer/apt-packages.txt` | all variants (ships empty, with the format in its header; template updates leave it alone) |
| `.devcontainer/<variant>/apt-packages.txt` | one variant (the Python variants ship the OpenCV runtime here) |

```
# whitespace-separated, # comments, optional version pins
libpq-dev
graphviz=2.42.2-9ubuntu0.1
```

- **Pins are passed to apt as-is.** Ubuntu removes old versions from its archive, so a pin can
  break a later rebuild. Pin only when you must.
- **The container can't do this at runtime:** there's no `sudo`.

### How do I install other software (not from apt)?

Pick by what it is:

| What | Where | Persists across rebuilds? |
|---|---|---|
| Node (npm, pnpm, yarn) | the `node` toolchain, see [How do I use Node?](#how-do-i-use-node-npm-pnpm) | yes (volumes) |
| LaTeX | the `latex` variant or toolchain, see [How do I write LaTeX?](#how-do-i-write-latex) | yes (shared volume) |
| Other language runtime / common tool (Go, Rust, AWS CLI, …) | [Dev Container Feature](https://containers.dev/features) in `devcontainer.json` | yes (in the image) |
| Python CLI tools (pre-commit, nox, …) | your project's dev dependencies (`uv add --dev …`), run via `uv run` | yes (venv volume) |
| User-level tools for everyone in the project | `postCreateCommand` in `devcontainer.json` (e.g. `uv tool install …`) | re-run on each container creation |
| A reusable stack for several projects | a new toolchain in `shared/toolchains/` (template change; see the template's `docs/extending.md`) | yes |

Feature example:

```jsonc
// .devcontainer/<variant>/devcontainer.json
"features": {
  "ghcr.io/devcontainers/features/node:1": { "version": "22" }
}
```

> **Security: check a Feature before adding it.** Features run as root at build time, and their
> metadata can change the container: `privileged`, `capAdd`, `securityOpt`, `mounts`, `init`.
> For example, `docker-in-docker` sets `privileged: true`, which undoes most of this setup. Read
> the Feature's `devcontainer-feature.json` and pin a major version (`:1`).

Tools installed by hand inside a running container (`uv tool install`, `npm -g`, `curl | sh` into
`~/.local`) disappear when the container is recreated. That's on purpose: write the install down
in one of the places above.

### How do I mount other files or folders (datasets, model weights, …)?

Add the mount to **`.devcontainer/compose.project.yml`**. That's your project's compose file:
- every variant already lists it, after the template files and before the generated protection
  overlay;
- template updates leave it alone.

```yaml
# .devcontainer/compose.project.yml
services:
  claude-code:
    volumes:
      - type: bind
        source: ${DEVCONTAINER_DATA_PATH}   # from .env on the host
        target: /data
        read_only: true                     # default to read-only
    environment:
      DATA_PATH: /data                      # optional: your code reads the same name everywhere
```

Define the host path in `.env` (host-only), **with the `DEVCONTAINER_` prefix**:
```
DATA_PATH=/home/me/data                    # for running locally on the host (not used by the devcontainer)
DEVCONTAINER_DATA_PATH=/mnt/storage/data   # for the devcontainer's compose files
```

**Variables:** `DEVCONTAINER_*` lines in `.env` are **compose-time** variables. They are available
as `${DEVCONTAINER_…}` in compose files, for mounts, build args and service settings. They are not
environment variables in the container, and the Dockerfile doesn't see them unless you map one
via `build.args` or `environment:`.
- **The prefix keeps the namespaces apart:** `DATA_PATH` for local runs and
  `DEVCONTAINER_DATA_PATH` for the devcontainer can have different values. The prefix also means
  no variable of yours can collide with compose's own settings (`COMPOSE_PROJECT_NAME`, …) or the
  generated ones.
- **Only prefixed lines reach compose.** Unprefixed `.env` lines (secrets, host settings) never do.
- **Nothing reaches the container unless you reference it:** a mount path (visible via
  `/proc/self/mountinfo`), or a value you put under `environment:`. So don't put secrets in
  `DEVCONTAINER_*` variables you reference.
- **The difference to `container.env`:** that file sets environment variables *inside* the
  container; compose can't use it for mounts or the build.

**What to know about extra mounts:**
- **They are outside the protections.** Secret masking and the nested-repo check only cover the
  workspace, so mounted folders are fully visible to the agent.
- **Read-write mounts give the agent write access** to that data. Use `read_only: true` unless it
  must write (e.g. a runs/output folder).
- **Mount narrowly:** the folder you need, not `$HOME` or `/`.
- **Never mount:**
  - `~/.ssh`, `~/.aws`, `~/.config`, `~/.gitconfig` or other credential stores;
  - `/var/run/docker.sock`;
  - other git repositories with write access (their hooks would run on your host).
- **Prefer targets outside `/app`** (e.g. `/data`, `/runs`). A target inside the workspace is
  fine, but should be gitignored.

### How do I pass environment variables or API keys?

Put them in `container.env` (repo root, gitignored), then rebuild or recreate the container:
```
WANDB_API_KEY=...
HF_HOME=/data/hf-cache
```
- **The agent can read everything in `container.env`.** Give it scoped, short-lived or read-only
  tokens, never your main credentials.
- **Host-only values belong in `.env`.** That file is masked in the container.

### How do I add a database or another service?

Add a service to `.devcontainer/compose.project.yml`:
```yaml
services:
  db:
    image: postgres:16.4          # pin a version
    environment:
      POSTGRES_PASSWORD: dev-only
    networks: [dev]
```
- **Reach it by service name** from the container (`db:5432`), not `localhost`.
- **Use `forwardPorts`** in `devcontainer.json` to open a port in your host browser.

### How do I add Python dependencies?

Use uv as usual (`uv add …`, `uv sync`). Each project's venv lives in a persistent volume and
survives rebuilds; the link is `.venv-<worktree>.ct`, see [configuration.md](configuration.md#uv-details). Don't
create `.venv` by hand.

### How do I use Node (npm, pnpm)?

Add the `node` toolchain to your variant. It works alone or next to uv. In the variant's
`devcontainer.json`, add two compose files before `compose.project.yml`, and `node` to
`initializeCommand`:

```jsonc
"dockerComposeFile": [
  "../shared/compose.core.yml",
  "../shared/toolchains/uv/compose.yml",
  "../shared/toolchains/node/compose.yml",
  "../.generated/compose.node.yml",
  "../compose.project.yml",
  "../.generated/compose.host.yml",
  "../.generated/compose.protect.yml"
],
"initializeCommand": ["bash", ".devcontainer/shared/initialize.sh", "<variant>", "uv", "node"],
```

Then rebuild. Pin the Node version with `.nvmrc` or `.node-version` and the package manager with
`"packageManager": "pnpm@<version>"` in `package.json`. `node_modules` of every package directory
lives in its own volume. **After adding a package directory, rebuild** to give it one. Details:
[configuration.md](configuration.md#node-details).

### How do I write LaTeX?

Use the `latex` variant, or add the `latex` toolchain to yours (e.g. LaTeX next to Python). In the
variant's `devcontainer.json`, add its compose file before `compose.project.yml`, `latex` to
`initializeCommand`, and the LaTeX Workshop extension:

```jsonc
"dockerComposeFile": [
  "../shared/compose.core.yml",
  "../shared/toolchains/uv/compose.yml",
  "../shared/toolchains/latex/compose.yml",
  "../compose.project.yml",
  "../.generated/compose.host.yml",
  "../.generated/compose.protect.yml"
],
"initializeCommand": ["bash", ".devcontainer/shared/initialize.sh", "<variant>", "uv", "latex"],
// in customizations.vscode:
"settings": {
  "latex-workshop.latex.autoBuild.run": "onSave",
  "latex-workshop.latex.outDir": "%DIR%/output",
  "latex-workshop.formatting.latex": "latexindent"
},
"extensions": [ "james-yu.latex-workshop" ]
```

Then rebuild. **The first start on a machine installs TeX Live** (upstream, the current release,
~3.5 GB; from half an hour to two hours, depending on the mirror) into a Docker volume shared by
all your projects. LaTeX works once that's done; progress is in
`~/.local/texlive/install-<year>.log`, then in the start log. Later starts take seconds. Saving a `.tex` file builds it with latexmk into `output/` next to it
(the PDF and all build files; change `latex-workshop.latex.outDir` to move them). The PDF opens
in a VS Code tab (SyncTeX:
Ctrl+Alt+J jumps to the PDF, Ctrl+click in the PDF jumps back). No display is forwarded:
TeXstudio and other desktop editors don't run in the container by design.

**More packages:** list them in `.devcontainer/tex-packages.txt` (package or collection names,
e.g. `siunitx collection-langgerman`) and restart the container; only missing ones are
installed. `tlmgr search --global --file x.sty` names the package of a missing file. The list is
yours: template updates don't touch it, and it records what the project needs. Repos that adopted
the template before the latex toolchain don't have the file yet; create it.
- `tlmgr install <pkg>` in a terminal works too, without a restart. It lands in the shared volume
  (all projects see it) and isn't recorded anywhere: prefer the list.
- A single `.sty`/`.cls` (a conference template, a package not on CTAN): put it next to the
  document, or in a folder of the project, and commit it.
- **Updates:** `tlmgr update --self --all` updates every package in the volume, for all projects.
  Nothing updates automatically.
- **A new TeX Live release** (each spring): `tlmgr` can't install from the new release's repository
  into the old one, and the start warns. Update the template; the new release installs next to
  the old one in the volume (remove the old directory from the volume when no project needs it).

**`-shell-escape`** (minted, some TikZ externalisation setups) lets a document run arbitrary
commands. The default recipe doesn't pass it; enable it in your own LaTeX Workshop recipe or
`latexmkrc` only for documents you trust. `.gitignore` ignores the usual build files (`*.aux`,
`*.fdb_latexmk`, `*.synctex.gz`, …) but not `*.log` or the PDF; `latexmk -c -outdir=output`
removes them. Building in a terminal: pass `-outdir=output` too, or the files land next to the
`.tex` file.

### How do I use the GPU or give the container more resources?

- **GPU:** use a `*-gpu` variant (needs the NVIDIA container toolkit on the host).
- **Limits and shared memory:** set them in `.devcontainer/compose.project.yml`, e.g. for PyTorch data loaders:
```yaml
services:
  claude-code:
    shm_size: "8gb"
    deploy:
      resources:
        limits: { cpus: "8", memory: 32G }
```

### How do I commit and push?

- **The agent can commit locally.** Pushing needs your credentials, which the container doesn't
  get: no SSH keys, VS Code's credential relays are off (`github.gitAuthentication` and
  `git.terminalAuthentication` in `devcontainer.json`, plus the host settings below). Review and
  push from the host. Pushing from the Source Control panel in the container fails too.
- **Set these in your VS Code user settings on the host** (required: VS Code reads them only there,
  not from `devcontainer.json`). Without them, VS Code copies your host's `~/.gitconfig` into the
  container, where the agent can read it. They apply to all your dev containers:
  ```json
  "dev.containers.copyGitConfig": false,
  "dev.containers.gitCredentialHelperConfigLocation": "none",
  "dev.containers.dockerCredentialHelper": false
  ```
  Then rebuild the container. While one is missing, every new terminal in the container shows a
  warning naming it. Credential entries in a copied git config are removed on attach
  (`shared/post-attach.sh`); everything else stays, so keep tokens out of your host's `~/.gitconfig`.
- **Check it:** `git config --show-origin --get-regexp credential` in the container should print
  nothing. See also [Known limitations](security.md#known-limitations), point 4.
- **Commit identity:** set it in `container.env`:
  ```
  GIT_AUTHOR_NAME=...
  GIT_AUTHOR_EMAIL=...
  GIT_COMMITTER_NAME=...
  GIT_COMMITTER_EMAIL=...
  ```
- **Repo git config** (`.git/config`) is read-only in the container. Change remotes and settings
  on the host.

### Claude keeps asking for the same permission. How do I make it stick?

"Always allow" can't be saved from inside the container: `.claude/settings*.json` are read-only.
Add the rule on the host to `.claude/settings.json` (shared with the team) or
`.claude/settings.local.json` (just you):
```json
{ "permissions": { "allow": ["Bash(uv run pytest:*)"] } }
```
Keep the `deny` rules that the template ships.

### How do I adapt CLAUDE.md to my project or to me?

`CLAUDE.md` is yours: template updates never touch it. Ready-made rule sets are in
[claude-md/](../claude-md/README.md): `research.md` (scientific rigor, reproducible runs, plots) to
copy into `CLAUDE.md`, and `personal-preferences.md` for a gitignored `CLAUDE.local.md` with
who you are and how you like to work, so it stays out of the repo.

### Can I use submodules or other repositories inside the workspace?

- **Submodules:** yes. Their host-trusted paths (`.devcontainer/`, `.vscode/`,
  `.claude/settings*.json`, `.mcp.json`) are read-only like the workspace's; missing settings files
  are created as placeholders and show as untracked in the submodule. Commits inside submodules
  need `DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1` in `.env` (see
  [security.md](security.md#protected-paths)).
- **The workspace itself as a submodule of another repo:** yes, open the submodule's folder. Only
  its own gitdir is mounted, not the superproject (see
  [security.md](security.md#protected-paths)).
- **Other nested repositories:** the start aborts and prints the line to add. If you need one,
  list its directory (relative to the workspace root, e.g. `libs/foo`, not `libs/foo/.git`) in
  `.devcontainer/allowed-nested-git.txt`; it is then protected like the main repo. Format and
  example: [security.md](security.md#protected-paths).
- **Clones the agent makes** belong in `/tmp`.

### How do agents work in parallel (worktrees)?

Claude Code gives an agent its own checkout with `claude --worktree <name>` or, for a subagent,
`isolation: worktree`. Plain git worktrees don't work in the container (`.git/worktrees` is
read-only, and a worktree inside the workspace aborts the next start), so the template replaces
them through Claude Code's `WorktreeCreate`/`WorktreeRemove` hooks
([agent-worktree](../shared/bin/agent-worktree)).

**Set it up** (once per project, on the host):
1. Add `DEVCONTAINER_AGENT_WORKTREES=1` to `.env`.
2. Rebuild the container (**"Dev Containers: Rebuild Container"**). At the start, `initialize.sh`
   registers Claude Code's `WorktreeCreate`/`WorktreeRemove` hooks (from
   `shared/claude-settings.default.json`) in `.claude/settings.local.json` (only you, gitignored),
   unless `.claude/settings.json` or `.claude/settings.local.json` already has a `WorktreeCreate`
   hook. New projects have them in `.claude/settings.json` already. If `.claude/settings.local.json`
   already has a `hooks` section, the start stops and asks you to add them by hand: merging needs a
   JSON tool, which the host isn't required to have. With `jq`:
   ```bash
   f=.claude/settings.local.json   # or .claude/settings.json (shared with everyone using the repo)
   jq -s '.[0] * {hooks: .[1].hooks}' "$f" .devcontainer/shared/claude-settings.default.json > "$f.tmp" && mv "$f.tmp" "$f"
   ```
   Both files are read-only in the container, so this is a host step. With the hooks, Claude Code
   on the host also puts its worktrees in `<repo>.worktrees/<name>` (see below).
3. Check in a container terminal: `echo $AGENT_WORKTREES_DIR` prints `/worktrees`, and
   `claude -w try` starts in `/worktrees/try`. Afterwards `agent-worktree remove try`.

**Use it:**
- **Parallel sessions:** one terminal per task, `claude -w <name>`. Within a session, Claude Code
  can also start subagents with `isolation: worktree` (clones named `agent-<id>`). Each clone is a
  full clone of `/app` in `/worktrees/<name>` (a Docker volume: survives restarts and rebuilds,
  never read by the host), on branch `worktree-<name>`, starting from the workspace's current
  commit. Another start point: `AGENT_WORKTREE_BASE=<branch or commit>` in `container.env`.
- **Getting work back:** the agent commits and runs `agent-worktree push` in its clone (ask for it
  before you end a session). The branch then exists in the workspace repo as `worktree-<name>`.
  Review and merge it on the host:
  ```bash
  git log --oneline HEAD..worktree-<name>
  git diff HEAD...worktree-<name> -- .devcontainer .vscode .claude .mcp.json .gitmodules   # expect nothing
  git merge worktree-<name> && git branch -d worktree-<name>
  ```
  Push refuses commits that touch `.devcontainer/`, `.vscode/`, `.claude/settings*.json`,
  `.mcp.json` or `.gitmodules`: make such changes yourself on the host. This is a guard against
  accidents, not a security boundary (see [security.md](security.md#protected-paths)), hence the
  `git diff` above.
- **Submodules:** in a clone, each submodule initialized in the workspace is a symlink to the
  workspace's checkout of it (no disk, no network; uv path sources into submodules work). Edits
  through the link change your checkout, so the agent first runs `agent-worktree submodules <path>`
  for an isolated checkout, made offline from the workspace's repository of that submodule (nested
  submodules too). `push` then pushes its commits first, as branch `worktree-<name>` in that
  repository, and `remove`/`prune` count work in it. This only works if those commits can get back:
  set `DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1` in `.env` (and restart) before agents work in
  submodules; without it `agent-worktree submodules` refuses, before any work exists. Submodules
  every clone needs as checkouts: `AGENT_WORKTREE_SUBMODULES="<path> <path>"` in `container.env`.
  To review: `git -C <submodule> log worktree-<name>` on the host.
- **Commit identity:** clones commit as you: `initialize.sh` takes `user.name`/`user.email` from
  your host git config (`GIT_AUTHOR_*`/`GIT_COMMITTER_*` in `container.env` still take precedence).
- **Settings in clones:** `.claude/settings*.json` and `.mcp.json` are copied from the workspace
  when the clone is made, whatever the start branch contains.
- **Cleaning up:** `agent-worktree list` shows the clones with unpushed commits and uncommitted
  changes; `agent-worktree prune` removes the ones without either (asks first; `--yes` doesn't).
  Every container start prints a one-line summary. Claude Code keeps subagent worktrees, so prune
  now and then. `agent-worktree remove [--force] <name>` removes one. A VS Code task for it, in
  your `.vscode/tasks.json` on the host:
  ```json
  { "label": "Prune agent worktrees", "type": "shell", "command": "agent-worktree prune" }
  ```
- **Error messages:** see [troubleshooting.md](troubleshooting.md).
- **On the host,** the same hooks make a normal git worktree next to the repo
  (`<repo>.worktrees/<name>`) instead of Claude Code's default `.claude/worktrees/`, which would
  abort the next container start. You can open it as its own devcontainer.
- **Environments:** each clone builds its own (`uv run`, `npm install`). With the uv toolchain its
  venvs hardlink packages from the uv cache, so they cost almost no extra disk
  ([configuration.md](configuration.md#uv-details)). It can't share the workspace's venv: the
  project is installed editable, so a shared venv runs the workspace's code in the clone, and a sync
  in the clone switches the workspace to the clone's code.
- **Limits:** all clones share one container (processes, ports, GPU). For long-lived parallel work
  with full separation, use host worktrees, each opened as its own devcontainer.

### How do I use local models (LM Studio)?

LM Studio (≥ 0.4.1) serves an Anthropic-compatible API, so Claude Code itself talks to it. You get
the same tools (Read/Edit/Write/Bash), permissions, CLAUDE.md and container protections; only the
model differs. Uses: working entirely with local models, with no Claude account; keeping code
on your machine; or switching to a local model now and then. `claude-local [args]` sets this up for one
process. Plain `claude` and the VS Code extension keep talking to Anthropic.

**1. Pick where LM Studio runs** and add that overlay to the variant's `dockerComposeFile`, before
`compose.project.yml`. Then rebuild:

```jsonc
"dockerComposeFile": [
  "../shared/compose.core.yml",
  "../shared/toolchains/uv/compose.yml",
  "../shared/compose.lmstudio-host.yml",   // or compose.lmstudio-sidecar.yml, not both
  "../compose.project.yml",
  ...
```

| | `compose.lmstudio-host.yml` (default) | `compose.lmstudio-sidecar.yml` |
|---|---|---|
| Runs | LM Studio app or `llmster` on the host | `llmster` in a container on the dev network |
| Pick models | GUI, or `lms get` / `lms load` on the host | `docker exec lmstudio-<worktree> lms get …` / `lms load …` |
| GPU | the host's, outside Docker | NVIDIA container runtime; competes for VRAM with the dev container |
| Auth | turn on "Require Authentication" | none (no published port) |

**Host mode, server start.** Bind to the Docker bridge, not to all interfaces:
```bash
lms server start --port 1234 --bind "$(ip -4 -o addr show docker0 | awk '{print $4}' | cut -d/ -f1)"
```
`docker0` must exist (Docker running) before the server starts. On Docker Desktop,
`host.docker.internal` points at the Desktop host, so which bind is reachable depends on where LM
Studio runs; check with the `curl` from step 3. A server elsewhere:
`DEVCONTAINER_LMSTUDIO_URL=http://<host>:1234` in the root `.env`.

**Sidecar mode.** The models folder (default `~/.lmstudio/models`, or
`DEVCONTAINER_LMSTUDIO_MODELS_DIR` in `.env`) must exist on the host. Rebuild to update llmster:
version and checksum are pinned in `shared/lmstudio/Dockerfile`. On WSL, if the sidecar doesn't see
the GPU, mount the WSL driver libraries for it in `compose.project.yml`:
```yaml
services:
  lmstudio:
    volumes: ["/usr/lib/wsl:/usr/lib/wsl:ro"]
    environment: {LD_LIBRARY_PATH: /usr/lib/wsl/lib}
```

**2. `container.env`:**
```bash
LMSTUDIO_MODEL=openai/gpt-oss-20b     # the key `lms ls` / /v1/models shows; --model overrides it
LMSTUDIO_API_TOKEN=...                 # host mode with authentication; visible to the agent
```

**3. In the container:** `curl -s $LMSTUDIO_BASE_URL/v1/models` should list the model; then `claude-local`.

**What to expect:**
- **Context:** Claude Code's system prompt plus CLAUDE.md files is large. Load the model with ≥ 64k
  context (`lms load <model> --context-length 65536`); LM Studio's stated minimum is about 25k.
- **Quality:** multi-step edits depend on the model's tool calling. Larger, tool-tuned coding models
  work better.
- **Not verified, likely unavailable:** WebSearch/WebFetch (Anthropic server-side) and claude.ai connectors.
  Without prompt caching every turn re-reads the context, which is slow on long sessions. Images
  need a vision model.
- History and memory live in the same `~/.claude`. Resuming a session that started on Claude may
  fail.

### Which variant should I keep?

- **Delete the variant folders you don't use.** VS Code then stops asking.
- **One container per worktree:** switching variants replaces the container.

## Best practices

- **Least privilege first:** no Docker proxy unless needed; read-only mounts; scoped tokens in
  `container.env`.
- **Everything reproducible:** every package, tool and mount is declared in a file and installed at
  build or create time, never by hand in a running container.
- **Pin what you depend on:** Feature major versions, service image tags, apt versions only when
  needed.
- **Review before running on the host:** `git diff` after an agent session, especially build files,
  scripts, CI config and anything you'll run outside the container.
- **Keep template files untouched** where possible. Project changes belong in the project files:
  `compose.project.yml`, `apt-packages.txt`, `mask-patterns.txt`, `allowed-nested-git.txt`, and
  the variant's `apt-packages.txt`. Template updates then merge cleanly.
- **New secret file types:** add a regex to `.devcontainer/mask-patterns.txt` and a matching
  `Read(...)` deny rule to `.claude/settings.json`.

#!/usr/bin/env bash
# Generates the protection overlay (listed last in each variant's dockerComposeFile):
# read-only binds over every workspace path that the host executes or trusts, so
# the agent can't tamper with it, and /dev/null over host-only env files.
# Exits non-zero, aborting the container start, if a nested git repository was
# planted in the workspace (host git would run its hooks).
#
# Runs on the host from the workspace root, called from initialize.sh. It is
# trusted because .devcontainer/ is read-only inside the container.
# Must stay bash 3.2 compatible (macOS system bash).
#
# Usage: protect-paths.sh <output-file>
set -uo pipefail

out="$1"
ws="$(pwd -P)"
allowlist=".devcontainer/allowed-nested-git.txt"
defaults_patterns="$(cd "$(dirname "$0")" && pwd -P)/mask-patterns.txt"
project_patterns=""
[ -f .devcontainer/mask-patterns.txt ] && project_patterns=".devcontainer/mask-patterns.txt"

# Fail closed: no stale overlay survives an abort (compose then refuses to start)
rm -f "$out"
mkdir -p "$(dirname "$out")"
if [ ! -f "$defaults_patterns" ]; then
    echo "protect-paths: ABORT, $defaults_patterns is missing" >&2
    exit 1
fi

# --- Git layout. Mirrors GIT_COMMON_DIR in initialize.sh: the common gitdir is mounted
# at the same absolute path (and is also /app/.git in the main worktree).
main_git=""
self_git=""
if common="$(git rev-parse --git-common-dir 2> /dev/null)"; then
    main_git="$(cd "$common" && pwd -P)"
    self_git="$(cd "$(git rev-parse --git-dir)" && pwd -P)"
fi
# git reads commondir in any gitdir and then takes config and hooks from the directory it names, so a
# planted one in the workspace's gitdir would also make main_git above point there. Only a linked
# worktree (a .git file) has a gitdir that differs from main_git, and it is main_git/worktrees/<name>.
if [ -e "$ws/.git" ]; then
    gitdir_ok=0
    if [ -n "$main_git" ] && [ "$self_git" = "$main_git" ]; then
        gitdir_ok=1
    elif [ -n "$main_git" ] && [ -f "$ws/.git" ]; then
        case "$self_git" in "$main_git"/worktrees/*) gitdir_ok=1 ;; esac
    fi
    if [ "$gitdir_ok" = 0 ]; then
        echo "protect-paths: ABORT, git doesn't resolve this workspace's repository to its own gitdir:" >&2
        echo "  gitdir: ${self_git:-?}, common dir: ${main_git:-?}" >&2
        echo "A 'commondir' file in the gitdir makes git use another directory's config and hooks." >&2
        echo "Check it on the host; if you didn't create it, remove it." >&2
        exit 1
    fi
fi
# Gitdir outside the workspace and not a linked worktree's: the workspace is a submodule
# (<super>/.git/modules/<name>) or uses --separate-git-dir. Its .git pointer and core.worktree
# can be relative to the host layout and are replaced (see relink below).
external=0
if [ -n "$main_git" ] && [ "$self_git" = "$main_git" ] && [ "$main_git" != "$ws/.git" ]; then
    external=1
fi

# resolve_pointer <.git file>: the gitdir it points to, physical path; empty if unresolvable
resolve_pointer() {
    local gitdir
    gitdir="$(sed -n 's/^gitdir: //p' "$1" | head -n 1)"
    (cd "$(dirname "$1")" 2> /dev/null && cd "$gitdir" 2> /dev/null && pwd -P) || true
}

# --- Allowlist of nested repos: each line is a repo's directory, relative to the workspace root
# (e.g. "libs/foo" for libs/foo/.git). Lenient about spelling, so a near-miss doesn't silently fail
# to match: blank lines and comments ("#" at the start of a line, or after whitespace) are skipped;
# CR (Windows line endings), surrounding whitespace, leading "./", trailing "/" and a trailing "/.git"
# are stripped. A "#" inside a name ("a#b") stays part of it. Absolute paths, ".."
# and the workspace itself are ignored with a warning. Ignoring an entry only ever allows less.
allowed="" # normalized entries, one per line
allowlist_warn() { echo "protect-paths: WARNING, $allowlist: $*" >&2; }
if [ -f "$allowlist" ]; then
    n=0
    while IFS= read -r e || [ -n "$e" ]; do
        n=$((n + 1))
        case "$e" in "" | "#"*) continue ;; esac
        orig="$e"
        case "$e" in
            /*)
                allowlist_warn "line $n ('$orig') is an absolute path, ignored; use the path relative to the workspace root"
                continue
                ;;
        esac
        while :; do case "$e" in ./*) e="${e#./}" ;; *) break ;; esac; done
        while :; do case "$e" in */) e="${e%/}" ;; *) break ;; esac; done
        case "$e" in .git | */.git) e="${e%.git}" ;; esac
        while :; do case "$e" in */) e="${e%/}" ;; *) break ;; esac; done
        case "/$e/" in
            */../*)
                allowlist_warn "line $n ('$orig') contains '..', ignored; nested repos must be inside the workspace"
                continue
                ;;
        esac
        if [ -z "$e" ] || [ "$e" = . ]; then
            allowlist_warn "line $n ('$orig') names the workspace itself, ignored; its own repo needs no entry"
            continue
        fi
        allowed="${allowed}${e}"$'\n'
    done < <(tr -d '\r' < "$allowlist" | sed -e 's/[[:space:]]#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
fi
allowed_hits="" # entries that matched a nested repo

# --- Nested repositories. Known ones are protected like the main repo; unknown ones abort.
violations=""
suggest=""        # allowlist lines for the violations
nested_gitdirs="" # host gitdirs of allowlisted nested repos inside the workspace
pointers=""       # workspace-relative .git pointer files (submodules, allowlisted)
trees=""          # workspace-relative working trees of known nested repos
while IFS= read -r g; do
    rel="${g#./}"
    resolved=""
    [ -f "$g" ] && resolved="$(resolve_pointer "$g")"
    dir="$(dirname "$rel")"
    if [ -n "$allowed" ] && printf '%s' "$allowed" | grep -qxF -- "$dir"; then
        allowed_hits="${allowed_hits}${dir}"$'\n'
        trees="${trees}${dir}"$'\n'
        if [ -d "$g" ]; then
            nested_gitdirs="${nested_gitdirs}${ws}/${rel}"$'\n'
        else
            pointers="${pointers}${rel}"$'\n'
            # Its gitdir needs protecting too if the container can reach it (main gitdir: covered below)
            under_main=0
            if [ -n "$main_git" ]; then
                case "$resolved" in "$main_git" | "$main_git"/*) under_main=1 ;; esac
            fi
            if [ "$under_main" = 0 ]; then
                case "$resolved" in "$ws"/*) nested_gitdirs="${nested_gitdirs}${resolved}"$'\n' ;; esac
            fi
        fi
        continue
    fi
    if [ -n "$resolved" ] && [ -n "$main_git" ]; then
        # Submodule pointer: allowed iff its gitdir lives in a protected modules/ dir
        case "$resolved" in
            "$main_git"/modules/* | "$self_git"/modules/*)
                pointers="${pointers}${rel}"$'\n'
                trees="${trees}$(dirname "$rel")"$'\n'
                continue
                ;;
        esac
    fi
    violations="${violations}  ${rel}"$'\n'
    suggest="${suggest}  ${dir}"$'\n'
done < <(find . -path ./.git -prune -o -name .git -print 2> /dev/null)

# Entries that match nothing: typos, stale entries, or a spelling the normalization doesn't cover
while IFS= read -r e; do
    [ -n "$e" ] || continue
    printf '%s' "$allowed_hits" | grep -qxF -- "$e" && continue
    allowlist_warn "'$e' matches no nested repository (expected $e/.git), ignored"
done <<EOF
$allowed
EOF

if [ -n "$violations" ]; then
    {
        echo "protect-paths: ABORT, nested git repositories found in the workspace:"
        printf '%s' "$violations"
        echo "Host git would use their hooks and config. Remove them; convert old-style submodules"
        echo "with 'git submodule absorbgitdirs'; or, if intended, allow them (they are then protected"
        echo "like the main repo) by adding these lines to $allowlist:"
        printf '%s' "$suggest"
        echo "Each line is the repository's directory relative to the workspace root, not its .git."
    } >&2
    exit 1
fi

# --- Overlay
tmp="$out.tmp"

# YAML single-quoted scalar; '$' doubled so compose doesn't interpolate
quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g; s/\\\$/\$\$/g")"
}
bound=""          # every bind target
ro_under_app=""   # read-only bind targets in the workspace, except /dev/null masks (see pins below)
bind() { # <host-source> <container-target> <read_only: true|false> [nocreate]
    printf '      - type: bind\n        source: %s\n        target: %s\n        read_only: %s\n' \
        "$(quote "$1")" "$(quote "$2")" "$3" >> "$tmp"
    # nocreate: fail the start if the source vanished since the scan, instead of an empty host dir
    [ "${4:-}" = nocreate ] && printf '        bind:\n          create_host_path: false\n' >> "$tmp"
    bound="${bound}$2"$'\n'
    if [ "$3" = true ] && [ "$1" != /dev/null ]; then
        case "$2" in /app/*) ro_under_app="${ro_under_app}$2"$'\n' ;; esac
    fi
}
# protect_trusted <prefix>: paths in a working tree that the host trusts when it is opened on its own
# (VS Code, Claude Code); "" for the workspace, "<dir>/" for a nested repo. A path must exist to be
# bind-mounted read-only, so missing ones get placeholders. settings.json starts from the template
# default: Read/Edit deny rules for secret files, mirroring mask-patterns.txt as globs (matters for
# Claude Code run on the host; keep both in sync)
protect_trusted() {
    mkdir -p "$1.vscode" "$1.claude"
    [ -e "$1.claude/settings.json" ] || cp "$(dirname "$defaults_patterns")/claude-settings.default.json" "$1.claude/settings.json"
    [ -e "$1.claude/settings.local.json" ] || echo '{}' > "$1.claude/settings.local.json"
    [ -e "$1.mcp.json" ] || echo '{"mcpServers": {}}' > "$1.mcp.json"
    bind "$ws/$1.vscode" "/app/$1.vscode" true
    bind "$ws/$1.claude/settings.json" "/app/$1.claude/settings.json" true
    bind "$ws/$1.claude/settings.local.json" "/app/$1.claude/settings.local.json" true
    bind "$ws/$1.mcp.json" "/app/$1.mcp.json" true
}
protect_gitdir() { # <host-gitdir> <container-gitdir> [<config-source>]: everything in it that host git executes or follows
    mkdir -p "$1/hooks" "$1/modules" "$1/worktrees"
    # git reads commondir in any gitdir and then takes config and hooks from the directory it names.
    # Placeholder "." (this gitdir itself; an empty file breaks git). A main gitdir never has another one.
    [ -e "$1/commondir" ] || echo . > "$1/commondir"
    if [ "$(cat "$1/commondir" 2> /dev/null)" != . ]; then
        echo "protect-paths: ABORT, $1/commondir redirects git to another config and hooks:" >&2
        echo "  $(cat "$1/commondir" 2> /dev/null)" >&2
        echo "Check it on the host; if you didn't create it, remove it (or replace its content with '.')." >&2
        rm -f "$tmp"
        exit 1
    fi
    bind "$1/hooks" "$2/hooks" true
    bind "${3:-$1/config}" "$2/config" true
    bind "$1/modules" "$2/modules" true
    bind "$1/worktrees" "$2/worktrees" true
    bind "$1/commondir" "$2/commondir" true
}

# Relinked gitdirs (gitdir outside the workspace, mounted at its own path; see external above):
# relink <host-gitdir> <container-worktree> writes $link.git, a pointer with the absolute gitdir,
# and $link.config, which includes the host config and then sets core.worktree. The include reads
# the host config through a read-only bind of main_git at $host_git_view, so host changes stay
# live (git rewrites config by rename; a single-file bind would keep the old inode).
links="$(cd "$(dirname "$out")" && pwd -P)/git-links"
host_git_view=/opt/host-gitdir
rm -rf "$links"
n=0
link=""
gitconfig_quote() { # double-quoted git config value
    printf '"%s"' "$(printf '%s' "$1" | sed 's/[\\"]/\\&/g')"
}
relink() {
    mkdir -p "$links"
    n=$((n + 1))
    link="$links/$n"
    printf 'gitdir: %s\n' "$1" > "$link.git"
    printf '[include]\n\tpath = %s\n[core]\n\tworktree = %s\n' \
        "$(gitconfig_quote "$host_git_view${1#"$main_git"}/config")" "$(gitconfig_quote "$2")" > "$link.config"
}

cat > "$tmp" <<'EOF'
# Auto-generated by .devcontainer/shared/protect-paths.sh, do not edit.
# Read-only binds over host-executed/trusted paths; /dev/null over host-only env files.
services:
  claude-code:
    volumes:
EOF

# Workspace paths the host executes or trusts.
# DEVCONTAINER_EDITABLE_BY_AGENT=1 in .env (host-only, masked in the container) leaves
# .devcontainer/ writable, e.g. for developing this template from inside the container.
# That removes the trust anchor: the agent can then change what runs on the host at the
# next start.
if grep -qx 'DEVCONTAINER_EDITABLE_BY_AGENT=1' .env 2> /dev/null; then
    echo "protect-paths: WARNING .devcontainer/ is writable by the agent (DEVCONTAINER_EDITABLE_BY_AGENT=1 in .env)." >&2
    echo "protect-paths: WARNING review 'git diff -- .devcontainer' before every container start." >&2
else
    bind "$ws/.devcontainer" /app/.devcontainer true
fi
# DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1 in .env: commits inside submodules (see the pointer loop)
submodules_writable=0
if grep -qx 'DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1' .env 2> /dev/null; then
    submodules_writable=1
    echo "protect-paths: WARNING submodule gitdirs are writable by the agent (DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1 in .env);" >&2
    echo "protect-paths: WARNING their hooks, config, modules/, worktrees/ and commondir stay read-only." >&2
fi
protect_trusted ""
# Known nested repos can be opened on the host on their own (as a devcontainer, too), so the same
# paths; their .devcontainer/ always (the switch above is for this workspace only). Empty
# placeholder dirs don't show in git; placeholder files show as untracked in the nested repo.
while IFS= read -r d; do
    [ -n "$d" ] || continue
    mkdir -p "$d/.devcontainer"
    bind "$ws/$d/.devcontainer" "/app/$d/.devcontainer" true
    protect_trusted "$d/"
done <<< "$trees"

# Python venvs: the host runs them (bin/activate, console scripts, *.pth and sitecustomize.py on
# every interpreter start), and they are gitignored, so a change doesn't show in a diff. Every venv
# in the workspace (a pyvenv.cfg: venv, virtualenv, uv, tox, nox, …) is read-only. A venv planted
# during a session can't be prevented under every name, but host tools pick .venv by default: at the
# root and next to every pyproject.toml outside a venv, a missing .venv becomes an empty read-only
# placeholder dir. find doesn't follow symlinks (the uv toolchain's .venv-<worktree>.ct links
# point into its volume); a .venv that is a symlink can't be bound in place and only gets a warning.
venvs=""      # workspace-relative venv dirs
py_dirs="."   # the root and pyproject.toml dirs: candidates for a .venv placeholder
while IFS= read -r f; do
    f="${f#./}"
    case "$f" in
        pyvenv.cfg) echo "protect-paths: WARNING the workspace root is a venv (pyvenv.cfg), not protected" >&2 ;;
        */pyvenv.cfg) venvs="${venvs}${f%/pyvenv.cfg}"$'\n' ;;
        */pyproject.toml) py_dirs="${py_dirs}"$'\n'"${f%/pyproject.toml}" ;;
    esac
done < <(find . \( -name .git -o -name node_modules \) -prune -o \
    \( -name pyvenv.cfg -o -name pyproject.toml \) -type f -print 2> /dev/null)
in_venv() { # <workspace-relative dir>: it is a venv or inside one
    local v
    while IFS= read -r v; do
        [ -n "$v" ] || continue
        case "$1/" in "$v"/*) return 0 ;; esac
    done <<< "$venvs"
    return 1
}
while IFS= read -r d; do
    [ -n "$d" ] || continue
    in_venv "$d" && continue
    p="$d/.venv"
    [ "$d" = . ] && p=.venv
    if [ -L "$p" ]; then
        echo "protect-paths: WARNING $p is a symlink and stays writable by the agent (it could point it at its own venv); use a directory" >&2
        continue
    fi
    in_venv "$p" && continue # a real venv, in the list already
    if [ ! -e "$p" ] && ! mkdir "$p"; then
        echo "protect-paths: ABORT, can't create the read-only placeholder $p" >&2
        rm -f "$tmp"
        exit 1
    fi
    venvs="${venvs}${p}"$'\n'
done <<< "$py_dirs"
while IFS= read -r v; do
    [ -n "$v" ] && bind "$ws/$v" "/app/$v" true nocreate
done <<< "$venvs"

# node_modules: the host runs .bin/* and package code (npm test, npx, build scripts), and it is
# gitignored too. The node toolchain mounts a volume at each package dir's node_modules (listed in
# mountpoints.txt next to the output), which hides the host's copy; those are skipped (compose merges
# mounts by target and this overlay comes last, so a bind would replace the volume). Every other
# node_modules is read-only (the outermost; nested ones are inside it), and next to every
# package.json outside node_modules and venvs a missing one becomes an empty read-only placeholder.
# A node_modules symlink can't be bound in place and only gets a warning.
toolchain_mounts="$(dirname "$out")/mountpoints.txt"
nms=""            # workspace-relative node_modules dirs to bind
pkg_dirs=""       # package.json dirs: candidates for a placeholder
while IFS= read -r f; do
    f="${f#./}"
    case "$f" in
        package.json) pkg_dirs="${pkg_dirs}."$'\n' ;;
        */package.json) pkg_dirs="${pkg_dirs}${f%/package.json}"$'\n' ;;
        *) nms="${nms}${f}"$'\n' ;; # a node_modules dir (-type d: not a symlink)
    esac
done < <(find . -name .git -prune -o -name node_modules -type d -prune -print -o \
    -name package.json -type f -print 2> /dev/null)
while IFS= read -r d; do
    [ -n "$d" ] || continue
    in_venv "$d" && continue
    p="$d/node_modules"
    [ "$d" = . ] && p=node_modules
    if [ -L "$p" ]; then
        echo "protect-paths: WARNING $p is a symlink and stays writable by the agent (it could point it at its own packages); use a directory" >&2
        continue
    fi
    printf '%s' "$nms" | grep -qxF -- "$p" && continue
    if [ ! -e "$p" ] && ! mkdir "$p"; then
        echo "protect-paths: ABORT, can't create the read-only placeholder $p" >&2
        rm -f "$tmp"
        exit 1
    fi
    nms="${nms}${p}"$'\n'
done <<< "$pkg_dirs"
while IFS= read -r m; do
    [ -n "$m" ] || continue
    in_venv "$m" && continue # inside a read-only venv already
    [ -f "$toolchain_mounts" ] && grep -qxF -- "/app/$m" "$toolchain_mounts" && continue
    bind "$ws/$m" "/app/$m" true nocreate
done <<< "$nms"

# Bytecode caches: host Python loads <dir>/__pycache__/<module>.cpython-XY.pyc when its header
# matches the source's mtime and size, so the agent could write one for an unchanged .py, invisible
# in git diff. Container Python doesn't use them (PYTHONPYCACHEPREFIX in compose.core.yml); on the
# host, PYTHONPYCACHEPREFIX is the real fix (pycache-check.sh warns). Here: every __pycache__ is
# read-only, and every directory with a .py file gets an empty read-only one. Venvs (read-only
# already) and node_modules aren't searched. A __pycache__ symlink only gets a warning.
# Opt-out DEVCONTAINER_PYCACHE_MOUNTS=0 in .env (host-only): skips all of this, so Python
# directories can be renamed and deleted in the container again; honoured only while this host's
# PYTHONPYCACHEPREFIX is set, absolute and outside the workspace (pycache-check.sh --prefix-ok).
pycache_mounts=1
if grep -qx 'DEVCONTAINER_PYCACHE_MOUNTS=0' .env 2> /dev/null; then
    if bash "$(dirname "$defaults_patterns")/pycache-check.sh" --prefix-ok; then
        pycache_mounts=0
        echo "protect-paths: __pycache__ directories stay writable (DEVCONTAINER_PYCACHE_MOUNTS=0; host PYTHONPYCACHEPREFIX=$PYTHONPYCACHEPREFIX)." >&2
    else
        echo "protect-paths: WARNING DEVCONTAINER_PYCACHE_MOUNTS=0 ignored: this host's PYTHONPYCACHEPREFIX isn't set outside the workspace, so __pycache__ directories stay read-only (see the pycache-check warning)." >&2
    fi
fi
prune=(-name .git -o -name node_modules)
while IFS= read -r v; do
    [ -n "$v" ] && prune+=(-o -path "./$v")
done <<< "$venvs"
pycaches=""
while IFS= read -r f; do
    f="${f#./}"
    case "$f" in
        __pycache__ | */__pycache__) pycaches="${pycaches}${f}"$'\n' ;;
        */*) pycaches="${pycaches}${f%/*}/__pycache__"$'\n' ;;
        *) pycaches="${pycaches}__pycache__"$'\n' ;;
    esac
done < <([ "$pycache_mounts" = 1 ] && find . \( "${prune[@]}" \) -prune -o -name __pycache__ \( -type d -o -type l \) -prune -print -o \
    -name '*.py' -type f -print 2> /dev/null)
while IFS= read -r p; do
    [ -n "$p" ] || continue
    if [ -L "$p" ]; then
        echo "protect-paths: WARNING $p is a symlink and stays writable by the agent (it could point it at its own bytecode); use a directory" >&2
        continue
    fi
    if [ ! -e "$p" ] && ! mkdir "$p"; then
        echo "protect-paths: ABORT, can't create the read-only placeholder $p" >&2
        rm -f "$tmp"
        exit 1
    fi
    bind "$ws/$p" "/app/$p" true nocreate
done < <(printf '%s' "$pycaches" | LC_ALL=C sort -u)

# Secrets and host-only files: /dev/null over every file matching mask-patterns.txt
# (template defaults next to this script + optional project file; "!" lines allow)
deny="$out.deny"
allow="$out.allow"
cat "$defaults_patterns" ${project_patterns:+"$project_patterns"} | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$' > "$out.patterns"
grep -v '^!' "$out.patterns" > "$deny"
sed -n 's/^!//p' "$out.patterns" > "$allow"
while IFS= read -r f; do
    bind /dev/null "/app/$f" true
done < <(find . \( -path ./.git -o -name node_modules \) -prune -o -type f -print 2> /dev/null \
    | sed 's|^\./||' | grep -E -f "$deny" | { if [ -s "$allow" ]; then grep -v -E -f "$allow"; else cat; fi; })
rm -f "$out.patterns" "$deny" "$allow"

# Generated files with interpolated .env values: shared/.env (matches the .env patterns above)
# and the resolved config (written after this script by resolve-config.sh, so mask it explicitly;
# the placeholder makes the mount target exist on the very first start)
resolved="$ws/.devcontainer/.generated/compose.resolved.yml"
[ -e "$resolved" ] || : > "$resolved"
bind /dev/null /app/.devcontainer/.generated/compose.resolved.yml true

targets="" # container paths of main_git
if [ -n "$main_git" ]; then
    config="$main_git/config"
    pointer="$ws/.git"
    if [ "$external" = 1 ]; then
        relink "$main_git" /app
        config="$link.config"
        pointer="$link.git"
    fi
    targets="$main_git"
    # Main worktree: the same gitdir is also reachable through the workspace mount
    [ "$main_git" = "$ws/.git" ] && targets="$targets
/app/.git"
    while IFS= read -r t; do
        protect_gitdir "$main_git" "$t" "$config"
        if [ "$self_git" != "$main_git" ]; then
            # Linked worktree: its own gitdir stays writable (HEAD, index), its pointers don't
            name="${self_git#"$main_git"/worktrees/}"
            mkdir -p "$self_git/modules"
            bind "$self_git" "$t/worktrees/$name" false
            for f in commondir gitdir config.worktree; do
                [ -e "$self_git/$f" ] && bind "$self_git/$f" "$t/worktrees/$name/$f" true
            done
            bind "$self_git/modules" "$t/worktrees/$name/modules" true
        fi
    done <<< "$targets"
    # Linked worktree or external gitdir: the .git pointer file in the workspace
    [ -f "$ws/.git" ] && bind "$pointer" /app/.git true
fi

# Allowlisted nested repos: same protection as the main gitdir
while IFS= read -r d; do
    [ -n "$d" ] && protect_gitdir "$d" "/app/${d#"$ws"/}"
done <<< "$nested_gitdirs"
# .git pointer files (submodules, allowlisted): redirecting one changes which gitdir host git uses.
# For one into main_git (submodule gitdirs live in main_git/modules or a worktree's modules/):
# - relinked if main_git is outside the workspace (submodules of a submodule workspace);
# - with DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1, its gitdir is writable at every container path
#   of main_git, protected like the main gitdir. modules/ itself stays read-only, so no new gitdir
#   can be planted there (the scan trusts pointers into it). Nested submodules have their own
#   pointers, so this applies recursively. Docker mounts parents before children.
while IFS= read -r p; do
    [ -n "$p" ] || continue
    src="$ws/$p"
    r=""
    [ -n "$main_git" ] && r="$(resolve_pointer "$ws/$p")"
    case "$r" in "$main_git"/*) ;; *) r="" ;; esac
    config="$r/config"
    if [ -n "$r" ] && [ "$external" = 1 ]; then
        relink "$r" "/app/$(dirname "$p")"
        src="$link.git"
        config="$link.config"
    fi
    if [ -n "$r" ] && [ "$submodules_writable" = 1 ]; then
        while IFS= read -r t; do
            bind "$r" "$t${r#"$main_git"}" false
            protect_gitdir "$r" "$t${r#"$main_git"}" "$config"
        done <<< "$targets"
    elif [ -n "$r" ] && [ "$config" != "$r/config" ]; then
        bind "$config" "$r/config" true
    fi
    bind "$src" "/app/$p" true
done <<< "$pointers"
[ "$n" -gt 0 ] && bind "$main_git" "$host_git_view" true

# Pins: rename(2) refuses only a mount point itself (EBUSY). A plain directory that holds read-only
# mounts can be renamed when its parent is writable, and the mounts move along; the agent could
# then put a fresh /app/.git (own config, hooks) or /app/<nested>/.mcp.json in its place for host
# tools. So every directory between /app and a read-only mount becomes a mount point itself
# (a writable bind onto itself). Masks need none: a moved /dev/null still masks. Docker mounts
# parents before children. Outside /app (the gitdir at its own path) the parents are root-owned.
# A directory inside a read-only mount gets no pin: rename there fails anyway (EROFS), and a
# writable self-bind would make that part of the read-only mount writable (e.g. a placeholder in
# .devcontainer/shared/x/ must not turn /app/.devcontainer/shared writable).
# Membership tests on newline-delimited strings, without a subprocess per directory: there can be
# hundreds of targets (__pycache__ placeholders).
nl=$'\n'
ro_set="$nl$ro_under_app"
taken="$nl$bound"
in_ro() { # <container dir>: strictly inside a read-only bind target
    local a="${1%/*}"
    while [ -n "$a" ] && [ "$a" != /app ]; do
        case "$ro_set" in *"$nl$a$nl"*) return 0 ;; esac
        a="${a%/*}"
    done
    return 1
}
pins=""
while IFS= read -r t; do
    [ -n "$t" ] || continue
    d="${t%/*}"
    while [ "$d" != /app ]; do
        case "$d" in /app/*) ;; *) break ;; esac
        case "$taken" in
            *"$nl$d$nl"*) ;;
            *)
                in_ro "$d" || pins="${pins}${d}$nl"
                taken="$taken$d$nl"
                ;;
        esac
        d="${d%/*}"
    done
done <<< "$ro_under_app"
while IFS= read -r d; do
    [ -n "$d" ] && bind "$ws${d#/app}" "$d" false
done <<< "$pins"

mv "$tmp" "$out"
echo "protect-paths: wrote $out"

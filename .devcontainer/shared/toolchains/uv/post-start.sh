#!/usr/bin/env bash
# Symlinks each project's venv dir (any directory under <root> containing a
# pyproject.toml) into the persisted virtualenvs volume, so venv contents
# survive container restarts/rebuilds without living on the bind-mounted
# /app. The link name matches $UV_PROJECT_ENVIRONMENT (a relative path,
# e.g. ".venv-nagv2.ct", written per-worktree by toolchains/uv/init-host.sh and passed in by
# toolchains/uv/compose.yml), which uv itself resolves relative to each project's own
# root. Named ".venv-<worktree>.ct" (not ".venv") so it never collides with
# a venv created on the host outside the container, and so each worktree's
# link name stays distinct.
# The uv cache ($UV_CACHE_DIR, compose.yml) is on the same volume, so uv hardlinks packages into
# the venvs instead of copying them (hardlinks can't cross mounts).
# Idempotent — safe to re-run (e.g. from postStartCommand) as new
# submodules/projects are added.
#
# Usage: post-start.sh [<root> [<venvs-dir>]]   default /app and $UV_VENVS_ROOT; agent-worktree
# passes a clone and its own venvs dir (one venv per checkout: projects are installed editable).
set -uo pipefail

ROOT="${1:-/app}"
ROOT="${ROOT%/}"
VENVS_ROOT="${2:-${UV_VENVS_ROOT:-/home/vscode/.virtualenvs/default}}"
VENV_LINK_NAME="${UV_PROJECT_ENVIRONMENT:-.venv.ct}"
echo "link-venvs: linking project venvs to $VENVS_ROOT (link name $VENV_LINK_NAME)..."
mkdir -p "$VENVS_ROOT"

# Projects, not packages: a pyproject.toml inside a venv (a dir with pyvenv.cfg, any name, e.g. an
# old host .venv; installed packages may ship one) is skipped, as in protect-paths.sh. site-packages
# is pruned by name too, so the walk doesn't cross gigabytes of packages at every start.
venvs=""
pyprojects=()
while IFS= read -r -d '' f; do
    case "$f" in
        */pyvenv.cfg) venvs="${venvs}${f%/pyvenv.cfg}/"$'\n' ;;
        *) pyprojects+=("$f") ;;
    esac
done < <(find "$ROOT" \( -name .git -o -name node_modules -o -name site-packages \) -prune -o \
    \( -name pyvenv.cfg -o -name pyproject.toml \) -type f -print0)
in_venv() { # <dir>: it is a venv or inside one
    local v
    while IFS= read -r v; do
        [ -n "$v" ] || continue
        case "$1/" in "$v"*) return 0 ;; esac
    done <<< "$venvs"
    return 1
}

for pyproject in ${pyprojects[@]+"${pyprojects[@]}"}; do
    project_dir="$(dirname "$pyproject")"
    in_venv "$project_dir" && continue
    rel="${project_dir#"$ROOT"}"
    rel="${rel#/}"
    slug="${rel:-root}"
    slug="${slug//\//_}"
    target="$VENVS_ROOT/$slug"
    mkdir -p "$target"

    venv_link="$project_dir/$VENV_LINK_NAME"
    if [ -L "$venv_link" ]; then
        continue
    elif [ -e "$venv_link" ]; then
        echo "link-venvs: $venv_link exists and is not a symlink, skipping (move it aside to enable persistence)" >&2
        continue
    fi
    ln -s "$target" "$venv_link"
    echo "link-venvs: linked $venv_link -> $target"
done

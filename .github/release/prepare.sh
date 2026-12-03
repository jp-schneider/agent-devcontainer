#!/usr/bin/env bash
# Prepares a release: sets .devcontainer/VERSION, turns the CHANGELOG's [Unreleased] section into
# [<version>] - <date> with a fresh empty [Unreleased] above it, renames "## Unreleased" in
# .devcontainer/docs/upgrade-notes.md (if any) to "## <version> - <date>", commits these files as
# "Release v<version>", and prints that section's body (the release notes) to stdout. Needs a clean
# working tree (untracked files count), so the commit holds only the release. The maintainer opens
# a pull request with it; merging it publishes the release (release.yml).
# --notes prints the body of an already dated section (what release.yml publishes) and changes
# nothing.
# --bump computes the version from .devcontainer/VERSION: patch, minor or major (one step up, the
# lower parts reset to 0). Everything else is the same.
# Run from the repo root. Bash 3.2 compatible.
#
# Usage: .github/release/prepare.sh <X.Y.Z> [<YYYY-MM-DD>]   (default date: today, UTC)
#        .github/release/prepare.sh --bump <major|minor|patch> [<YYYY-MM-DD>]
#        .github/release/prepare.sh --notes <X.Y.Z>
set -euo pipefail

notes_only=""
bump=""
if [ "${1:-}" = "--notes" ]; then
    notes_only=1
    shift
elif [ "${1:-}" = "--bump" ]; then
    [ $# -ge 2 ] || { echo "prepare: --bump needs major, minor or patch" >&2; exit 1; }
    bump="$2"
    shift 2
fi
if [ -n "$bump" ]; then
    version=""
    date="${1:-$(date -u +%Y-%m-%d)}"
else
    version="${1:-}"
    date="${2:-$(date -u +%Y-%m-%d)}"
fi
changelog=CHANGELOG.md
upgrade_notes=.devcontainer/docs/upgrade-notes.md

fail() {
    echo "prepare: $*" >&2
    exit 1
}

# section_body <heading prefix>: body of the CHANGELOG section whose heading starts with the prefix
# (fixed string, so the dots in a version are not regex wildcards), without leading and trailing
# blank lines
section_body() {
    awk -v h="$1" '
        index($0, h) == 1 { inside = 1; next }
        inside && /^## / { exit }
        inside { print }
    ' "$changelog" | sed -e '/./,$!d'
}

if [ -n "$bump" ]; then
    case "$bump" in
        major | minor | patch) ;;
        *) fail "--bump takes major, minor or patch (got '$bump')" ;;
    esac
    [ -f .devcontainer/VERSION ] || fail ".devcontainer/VERSION not found (run from the repo root)"
    current="$(cat .devcontainer/VERSION)"
    printf '%s\n' "$current" | grep -Eqx '(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)' \
        || fail ".devcontainer/VERSION must be X.Y.Z to bump (got '$current')"
    IFS=. read -r major minor patch < .devcontainer/VERSION
    case "$bump" in
        major) version="$((major + 1)).0.0" ;;
        minor) version="$major.$((minor + 1)).0" ;;
        patch) version="$major.$minor.$((patch + 1))" ;;
    esac
    echo "prepare: $current -> $version ($bump)" >&2
    if [ "$bump" = major ]; then
        echo "prepare: WARNING a major bump to $version is a promise of stability; while at 0.x, a minor bump is the usual choice (CONTRIBUTING.md#releases-maintainer)" >&2
    fi
fi
printf '%s\n' "$version" | grep -Eqx '(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)' \
    || fail "version must be X.Y.Z without a leading v (got '$version')"
[ -f "$changelog" ] || fail "$changelog not found (run from the repo root)"

if [ -n "$notes_only" ]; then
    grep -qF "## [$version] - " "$changelog" || fail "$changelog has no dated section for $version"
    notes="$(section_body "## [$version] - ")"
    [ -n "$notes" ] || fail "the section for $version in $changelog is empty"
    printf '%s\n' "$notes"
    exit 0
fi

printf '%s\n' "$date" | grep -Eqx '[0-9]{4}-[0-9]{2}-[0-9]{2}' \
    || fail "date must be YYYY-MM-DD (got '$date')"
[ -f .devcontainer/VERSION ] || fail ".devcontainer/VERSION not found (run from the repo root)"
grep -q '^## \[Unreleased\]' "$changelog" || fail "$changelog has no '## [Unreleased]' section"
if awk -v h="## [$version]" 'index($0, h) == 1 { found = 1 } END { exit !found }' "$changelog"; then
    fail "$changelog already has a section for $version"
fi

notes="$(section_body "## [Unreleased]")"
[ -n "$notes" ] || fail "the [Unreleased] section in $changelog is empty"
git rev-parse --is-inside-work-tree > /dev/null 2>&1 || fail "not inside a git repository"
[ -z "$(git status --porcelain)" ] || fail "working tree not clean, commit or stash first"

tmp="$changelog.tmp.$$"
awk -v v="$version" -v d="$date" '
    !done && /^## \[Unreleased\]/ { print; print ""; print "## [" v "] - " d; done = 1; next }
    { print }
' "$changelog" > "$tmp"
mv "$tmp" "$changelog"
printf '%s\n' "$version" > .devcontainer/VERSION
files="$changelog .devcontainer/VERSION"
if [ -f "$upgrade_notes" ]; then
    if grep -qx '## Unreleased' "$upgrade_notes"; then
        # No fresh "## Unreleased": a release without usage changes has no section
        tmp="$upgrade_notes.tmp.$$"
        awk -v v="$version" -v d="$date" '$0 == "## Unreleased" { print "## " v " - " d; next } { print }' \
            "$upgrade_notes" > "$tmp"
        mv "$tmp" "$upgrade_notes"
        files="$files $upgrade_notes"
    elif printf '%s\n' "$notes" | grep -Eqx '### (Changed|Removed|Security)'; then
        echo "prepare: WARNING the release has Changed/Removed/Security entries but $upgrade_notes has no" >&2
        echo "  '## Unreleased' section. If anything changes how the template is used, add a '## $version - $date'
  section and amend the release commit." >&2
    fi
fi
# shellcheck disable=SC2086 # $files: fixed paths without spaces, split on purpose
git commit -q -m "Release v$version" -- $files \
    || fail "$files are updated but the commit failed; commit them yourself"

printf '%s\n' "$notes"

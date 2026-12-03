#!/usr/bin/env bats
# .github/release/prepare.sh: VERSION bump, CHANGELOG [Unreleased] → [X.Y.Z] - date, release commit,
# release notes on stdout; refusals leave both files and the history untouched.

load helpers

PREPARE="$REPO_ROOT/.github/release/prepare.sh"

setup() {
    setup_workdir
    R="$WORK/repo"
    mkdir -p "$R/.devcontainer"
    echo "0.1.0" > "$R/.devcontainer/VERSION"
    cat > "$R/CHANGELOG.md" << 'EOF'
# Changelog

Intro.

## [Unreleased]

### Added
- New thing.

### Changed
- Old thing.

## [0.1.0] - 2026-10-01

### Added
- First.
EOF
    cp "$R/CHANGELOG.md" "$WORK/CHANGELOG.orig"
    git -C "$R" init -q
    git -C "$R" add -A
    git -C "$R" commit -q -m init
}

teardown() {
    teardown_workdir
}

# prepare <args...>: run prepare.sh in the scratch repo (run uses a subshell, so cd stays local)
prepare() {
    run _prepare "$@"
}
_prepare() {
    cd "$R" && "$BASH_UNDER_TEST" "$PREPARE" "$@"
}

# untouched: CHANGELOG and VERSION are as set up, no commit added (chained: errexit is off inside `if`)
untouched() {
    cmp -s "$R/CHANGELOG.md" "$WORK/CHANGELOG.orig" \
        && [ "$(cat "$R/.devcontainer/VERSION")" = "0.1.0" ] \
        && [ "$(git -C "$R" rev-list --count HEAD)" = 1 ]
}

@test "release: VERSION set, [Unreleased] dated, fresh empty [Unreleased] above it" {
    prepare 0.2.0 2026-10-21
    [ "$status" -eq 0 ]
    [ "$(cat "$R/.devcontainer/VERSION")" = "0.2.0" ]
    [ "$(grep '^## ' "$R/CHANGELOG.md" | tr '\n' '|')" = "## [Unreleased]|## [0.2.0] - 2026-10-21|## [0.1.0] - 2026-10-01|" ]
    # Nothing between the new [Unreleased] and the new version heading but a blank line
    [ "$(sed -n '/^## \[Unreleased\]/,/^## \[0.2.0\]/p' "$R/CHANGELOG.md" | wc -l | tr -d ' ')" = "3" ]
    # Everything else unchanged
    diff <(grep -v '^## \[\(Unreleased\|0\.2\.0\)\]' "$R/CHANGELOG.md" | cat -s) \
        <(grep -v '^## \[Unreleased\]' "$WORK/CHANGELOG.orig" | cat -s)
}

@test "release: notes are the [Unreleased] body without surrounding blank lines" {
    prepare 0.2.0 2026-10-21
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf '### Added\n- New thing.\n\n### Changed\n- Old thing.')" ]
}

@test "release: refuses bad versions and dates, files untouched" {
    for v in v0.2.0 0.2 0.2.0-rc1 01.2.0 "" "0.2.0 "; do
        prepare "$v" 2026-10-21
        [ "$status" -eq 1 ] || { echo "accepted: '$v'" >&2; return 1; }
    done
    prepare 0.2.0 21.10.2026
    [ "$status" -eq 1 ]
    untouched
}

@test "release: refuses an existing version (exact match) and an empty [Unreleased]" {
    prepare 0.1.0 2026-10-21
    [ "$status" -eq 1 ]
    output_has "already has a section for 0.1.0"
    untouched
    # A longer version with the same prefix is a different version: [0.1.10] doesn't block 0.1.1
    sed -i.bak 's/^## \[0\.1\.0\]/## [0.1.10]/' "$R/CHANGELOG.md" && rm "$R/CHANGELOG.md.bak"
    git -C "$R" commit -q -am "0.1.10"
    prepare 0.1.1 2026-10-21
    [ "$status" -eq 0 ]
    printf '# Changelog\n\n## [Unreleased]\n\n## [0.1.0] - 2026-10-01\n' > "$R/CHANGELOG.md"
    git -C "$R" commit -q -am "empty unreleased"
    prepare 0.3.0 2026-10-21
    [ "$status" -eq 1 ]
    output_has "is empty"
}

@test "release: the repo's own CHANGELOG is in a releasable format" {
    # Format only: right after a release [Unreleased] is empty, so add an entry to the copy first
    awk '{ print } /^## \[Unreleased\]/ { print ""; print "- format check entry" }' \
        "$REPO_ROOT/CHANGELOG.md" > "$R/CHANGELOG.md"
    git -C "$R" commit -q -am "format check"
    prepare 99.0.0 2026-10-21
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | head -n 1)" = "- format check entry" ]
    grep -qx '## \[99.0.0\] - 2026-10-21' "$R/CHANGELOG.md"
}

@test "release: commits exactly CHANGELOG and VERSION as 'Release vX.Y.Z', tree clean" {
    prepare 0.2.0 2026-10-21
    [ "$status" -eq 0 ]
    [ "$(git -C "$R" log -1 --format=%s)" = "Release v0.2.0" ]
    [ "$(git -C "$R" diff --name-only HEAD~1 HEAD | LC_ALL=C sort | tr '\n' ' ')" = ".devcontainer/VERSION CHANGELOG.md " ]
    [ -z "$(git -C "$R" status --porcelain)" ]
}

@test "release: refuses a dirty tree (tracked change or untracked file), files untouched" {
    echo "x" > "$R/other"
    prepare 0.2.0 2026-10-21
    [ "$status" -ne 0 ]
    output_has "working tree not clean, commit or stash first"
    untouched
    rm "$R/other"
    sed -i.bak 's/Intro/Intro2/' "$R/CHANGELOG.md" && rm "$R/CHANGELOG.md.bak"
    cp "$R/CHANGELOG.md" "$WORK/CHANGELOG.orig"
    prepare 0.2.0 2026-10-21
    [ "$status" -ne 0 ]
    output_has "working tree not clean"
    untouched
}

@test "release: refuses outside a git repository, files untouched" {
    rm -rf "$R/.git"
    run env GIT_CEILING_DIRECTORIES="$WORK" "$BASH_UNDER_TEST" -c 'cd "$1" && "$2" "$3" 0.2.0 2026-10-21' _ \
        "$R" "$BASH_UNDER_TEST" "$PREPARE"
    [ "$status" -ne 0 ]
    output_has "not inside a git repository"
    cmp -s "$R/CHANGELOG.md" "$WORK/CHANGELOG.orig"
}

# --- Upgrade notes (.devcontainer/docs/upgrade-notes.md)

# notes_fixture <body>: commit an upgrade-notes file with the given sections
notes_fixture() {
    mkdir -p "$R/.devcontainer/docs"
    printf '# Upgrade notes\n\nIntro.\n\n%b' "$1" > "$R/.devcontainer/docs/upgrade-notes.md"
    git -C "$R" add -A
    git -C "$R" commit -q -m notes
}
# notes_incomplete <file>: the "### " entries that lack one of the three parts
notes_incomplete() {
    awk '
        function check() { if (title != "" && parts != 7) print "incomplete entry: " title }
        /^### / { check(); title = $0; parts = 0; next }
        /^## / { check(); title = ""; next }
        /^\*\*What changes for you:\*\*/ { parts += 1 }
        /^\*\*Old behaviour:\*\*/ { parts += 2 }
        /^\*\*Security:\*\*/ { parts += 4 }
        END { check() }
    ' "$1"
}
# prepare_split <args...>: prepare.sh with stdout and stderr in $WORK/out and $WORK/err
prepare_split() {
    (cd "$R" && "$BASH_UNDER_TEST" "$PREPARE" "$@" > "$WORK/out" 2> "$WORK/err")
}

@test "upgrade notes: '## Unreleased' dated (no fresh one), file in the release commit, tree clean" {
    notes_fixture '## Unreleased\n\n### new\n\n## 0.1.0 - 2026-10-01\n\n### old\n'
    prepare_split 0.2.0 2026-10-21
    [ ! -s "$WORK/err" ]
    [ "$(cat "$WORK/out")" = "$(printf '### Added\n- New thing.\n\n### Changed\n- Old thing.')" ]
    [ "$(grep '^## ' "$R/.devcontainer/docs/upgrade-notes.md" | tr '\n' '|')" = "## 0.2.0 - 2026-10-21|## 0.1.0 - 2026-10-01|" ]
    [ "$(git -C "$R" diff --name-only HEAD~1 HEAD | LC_ALL=C sort | tr '\n' ' ')" = ".devcontainer/VERSION .devcontainer/docs/upgrade-notes.md CHANGELOG.md " ]
    [ -z "$(git -C "$R" status --porcelain)" ]
}

@test "upgrade notes: warning (stderr only) when Changed/Security entries have no notes; silent otherwise" {
    notes_fixture '## 0.1.0 - 2026-10-01\n\n### old\n'
    prepare_split 0.2.0 2026-10-21
    grep -qF "WARNING the release has Changed/Removed/Security entries" "$WORK/err"
    not_grep WARNING "$WORK/out"
    [ "$(git -C "$R" log -1 --format=%s)" = "Release v0.2.0" ]
    # Next release with only a Fixed entry: no warning
    awk '{ print } /^## \[Unreleased\]/ { print ""; print "### Fixed"; print "- A fix." }' \
        "$R/CHANGELOG.md" > "$WORK/cl"
    cat "$WORK/cl" > "$R/CHANGELOG.md"
    git -C "$R" commit -q -am "fix entry"
    prepare_split 0.2.1 2026-10-22
    [ ! -s "$WORK/err" ]
}

@test "upgrade notes: the repo's own file has dated or Unreleased sections, newest first, three parts per entry" {
    f="$REPO_ROOT/.devcontainer/docs/upgrade-notes.md"
    prev=""
    while IFS= read -r h; do
        v="${h#\#\# }"
        if [ "$v" = Unreleased ]; then
            [ -z "$prev" ] || { echo "Unreleased not first" >&2; return 1; }
            prev=Unreleased
            continue
        fi
        printf '%s\n' "$v" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+ - [0-9]{4}-[0-9]{2}-[0-9]{2}' \
            || { echo "bad heading: $h" >&2; return 1; }
        v="${v%% *}"
        if [ -n "$prev" ] && [ "$prev" != Unreleased ]; then
            [ "$(printf '%s\n%s\n' "$v" "$prev" | sort -V | tail -n 1)" = "$prev" ] && [ "$v" != "$prev" ] \
                || { echo "not newest first: $prev then $v" >&2; return 1; }
        fi
        prev="$v"
    done <<< "$(grep '^## ' "$f")"
    run notes_incomplete "$f"
    [ "$output" = "" ] || { echo "$output" >&2; return 1; }
}

@test "negative control: an entry without its Security part is caught" {
    awk '/^\*\*Security:\*\*/ && !done { done = 1; next } { print }' \
        "$REPO_ROOT/.devcontainer/docs/upgrade-notes.md" > "$WORK/notes"
    run notes_incomplete "$WORK/notes"
    [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ]
    output_has "incomplete entry: ### "
}

@test "negative control: untouched() detects a change" {
    echo "x" >> "$R/CHANGELOG.md"
    if untouched; then
        echo "untouched() missed a change" >&2
        return 1
    fi
}

# --- prepare.sh --notes

@test "notes: prints a dated section's body, changes nothing" {
    prepare 0.2.0 2026-10-21
    cp "$R/CHANGELOG.md" "$WORK/CHANGELOG.released"
    prepare --notes 0.2.0
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf '### Added\n- New thing.\n\n### Changed\n- Old thing.')" ]
    prepare --notes 0.1.0
    [ "$output" = "$(printf '### Added\n- First.')" ]
    cmp -s "$R/CHANGELOG.md" "$WORK/CHANGELOG.released"
}

@test "notes: works on a dirty tree (CI and version-to-release.sh call it)" {
    prepare 0.2.0 2026-10-21
    echo "x" > "$R/other"
    prepare --notes 0.2.0
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | head -n 1)" = "### Added" ]
}

@test "notes: refuses a missing or undated version, an empty section, a bad version" {
    prepare --notes 0.3.0
    [ "$status" -eq 1 ]
    output_has "no dated section for 0.3.0"
    # 0.1.1 must not match the section [0.1.10]
    sed -i.bak 's/^## \[0\.1\.0\]/## [0.1.10]/' "$R/CHANGELOG.md"
    prepare --notes 0.1.1
    [ "$status" -eq 1 ]
    printf '# Changelog\n\n## [Unreleased]\n\n## [0.4.0] - 2026-10-21\n\n## [0.1.0] - 2026-10-01\n' > "$R/CHANGELOG.md"
    prepare --notes 0.4.0
    [ "$status" -eq 1 ]
    output_has "is empty"
    prepare --notes v0.1.0
    [ "$status" -eq 1 ]
}

# --- version-to-release.sh: on a scratch repo with tags, as release.yml runs it after a push

DECIDE="$REPO_ROOT/.github/release/version-to-release.sh"

# released_repo: $G with v0.1.0 tagged, then a commit bumping to 0.2.0 via prepare.sh (the merged
# release PR); $BEFORE = the commit before it
released_repo() {
    G="$WORK/git"
    new_repo "$G"
    cp "$WORK/CHANGELOG.orig" "$G/CHANGELOG.md"
    echo "0.1.0" > "$G/.devcontainer/VERSION"
    git -C "$G" add -A
    git -C "$G" commit -q -m "v0.1.0"
    git -C "$G" tag -a v0.1.0 -m v0.1.0
    BEFORE="$(git -C "$G" rev-parse HEAD)"
    (cd "$G" && "$BASH_UNDER_TEST" "$PREPARE" 0.2.0 2026-10-21 > /dev/null)
}

# decide <before>
decide() {
    run _decide "$@"
}
_decide() {
    cd "$G" && "$BASH_UNDER_TEST" "$DECIDE" "$@"
}

@test "decide: a merged version bump releases that version" {
    released_repo
    decide "$BEFORE"
    [ "$status" -eq 0 ]
    [ "$output" = "0.2.0" ]
}

@test "decide: unchanged VERSION releases nothing (exit 0, no version)" {
    released_repo
    echo "docs" > "$G/f"
    git -C "$G" commit -q -am "docs only"
    decide "$(git -C "$G" rev-parse HEAD~1)"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -cx '[0-9.]*')" = "0" ]
    output_has "nothing to release"
}

@test "decide: inconsistent bumps fail (existing tag, not greater, no dated section)" {
    released_repo
    git -C "$G" tag -a v0.2.0 -m v0.2.0
    decide "$BEFORE"
    [ "$status" -eq 1 ]
    output_has "tag v0.2.0 already exists"
    git -C "$G" tag -d v0.2.0 > /dev/null
    git -C "$G" tag -a v0.10.0 -m v0.10.0 # numerically greater than 0.2.0 (not as a string)
    decide "$BEFORE"
    [ "$status" -eq 1 ]
    output_has "not greater than the existing tag v0.10.0"
    git -C "$G" tag -d v0.10.0 > /dev/null
    echo "0.3.0" > "$G/.devcontainer/VERSION" # bumped by hand, without prepare.sh
    git -C "$G" commit -q -am "bump without changelog"
    decide "$BEFORE"
    [ "$status" -eq 1 ]
    output_has "no usable section for 0.3.0"
}

@test "decide: no previous commit (all-zero before) counts as a change" {
    released_repo
    decide 0000000000000000000000000000000000000000
    [ "$status" -eq 0 ]
    [ "$output" = "0.2.0" ]
}

# --- prepare.sh --bump

@test "bump: patch steps VERSION 0.1.0 to 0.1.1, same changelog and commit as an explicit version" {
    prepare_split --bump patch 2026-10-21
    [ "$(cat "$R/.devcontainer/VERSION")" = "0.1.1" ]
    grep -qxF "## [0.1.1] - 2026-10-21" "$R/CHANGELOG.md"
    [ "$(git -C "$R" log -1 --format=%s)" = "Release v0.1.1" ]
    # LC_ALL=C: en_US sorts "CHANGELOG.md" before ".devcontainer/VERSION", C sorts the dot first
    [ "$(git -C "$R" show --name-only --format= HEAD | LC_ALL=C sort | tr '\n' ' ')" = ".devcontainer/VERSION CHANGELOG.md " ]
    grep -qxF "prepare: 0.1.0 -> 0.1.1 (patch)" "$WORK/err"
    not_grep WARNING "$WORK/err"
}

@test "bump: the step is taken from VERSION, and minor resets the patch part" {
    echo "0.3.4" > "$R/.devcontainer/VERSION"
    git -C "$R" commit -q -am "VERSION by hand"
    prepare_split --bump minor 2026-10-21
    [ "$(cat "$R/.devcontainer/VERSION")" = "0.4.0" ]
    grep -qxF "## [0.4.0] - 2026-10-21" "$R/CHANGELOG.md"
    not_grep WARNING "$WORK/err"
}

@test "bump: major resets minor and patch, and warns on stderr" {
    prepare_split --bump major 2026-10-21
    [ "$(cat "$R/.devcontainer/VERSION")" = "1.0.0" ]
    grep -qxF "## [1.0.0] - 2026-10-21" "$R/CHANGELOG.md"
    grep -qF "WARNING a major bump to 1.0.0" "$WORK/err"
    not_grep WARNING "$WORK/out"
}

@test "bump: without a date, today (UTC) is used" {
    prepare_split --bump patch
    grep -qE '^## \[0\.1\.1\] - [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$R/CHANGELOG.md"
}

@test "bump: a bad date is refused, files untouched" {
    prepare --bump patch 21.10.2026
    [ "$status" -eq 1 ]
    untouched
}

@test "bump: refuses an unknown or missing kind, files untouched" {
    for k in build Patch "" ; do
        prepare --bump "$k" 2026-10-21
        [ "$status" -eq 1 ] || { echo "accepted kind: '$k'" >&2; return 1; }
    done
    prepare --bump
    [ "$status" -eq 1 ]
    untouched
}

@test "bump: refuses a VERSION that is not X.Y.Z, files untouched" {
    echo "v0.1" > "$R/.devcontainer/VERSION"
    git -C "$R" commit -q -am "bad VERSION"
    before="$(git -C "$R" rev-parse HEAD)"
    prepare --bump patch 2026-10-21
    [ "$status" -eq 1 ]
    cmp -s "$R/CHANGELOG.md" "$WORK/CHANGELOG.orig"
    [ "$(git -C "$R" rev-parse HEAD)" = "$before" ]
    [ "$(cat "$R/.devcontainer/VERSION")" = "v0.1" ]
}

#!/usr/bin/env bats
# .devcontainer/shared/protect-paths.sh: generated read-only binds, secret masks, nested-repo abort.

load helpers

setup() {
    setup_workdir
    # Main worktree with an absorbed submodule and some env files
    LIB="$WORK/lib"
    WS="$WORK/main"
    new_repo "$LIB"
    new_repo "$WS"
    git -C "$WS" -c protocol.file.allow=always submodule -q add "$LIB" sub
    git -C "$WS" commit -q -m sub
    echo "SECRET=1" > "$WS/.env"
    echo "X=1" > "$WS/sub/.env.local"
    echo "EX=1" > "$WS/.env.example"
    echo "C=1" > "$WS/container.env"
    G="$WS/.git"
    OUT=".devcontainer/.generated/compose.protect.yml"
}

teardown() {
    teardown_workdir
}

# protect <workspace> [env assignments…]: run the script there; sets $status/$output and $MOUNTS
protect() {
    local ws="$1"
    shift
    cd "$ws"
    run env "$@" "$BASH_UNDER_TEST" "$SHARED/protect-paths.sh" "$OUT"
    MOUNTS=""
    if [ -f "$OUT" ]; then MOUNTS="$(yaml_mounts "$OUT")"; fi
}

# non_pin_rw <workspace>: the writable binds in $MOUNTS other than pins (a workspace directory bound
# onto itself, which makes it a mount point that can't be renamed)
non_pin_rw() {
    local line src tgt
    while IFS= read -r line; do
        case "$line" in rw\ *) ;; *) continue ;; esac
        src="${line#rw }"
        src="${src% -> *}"
        tgt="${line##* -> }"
        case "$tgt" in /app/*) [ "$src" = "$1${tgt#/app}" ] && continue ;; esac
        printf '%s\n' "$line"
    done <<< "$MOUNTS"
}

# --- A: main worktree

@test "main worktree: succeeds and creates placeholders" {
    protect "$WS"
    [ "$status" -eq 0 ]
    [ -d "$WS/.vscode" ]
    cmp -s "$WS/.claude/settings.json" "$SHARED/claude-settings.default.json"
    grep -qF 'Read(**/.env)' "$WS/.claude/settings.json"
    [ "$(cat "$WS/.claude/settings.local.json")" = "{}" ]
    grep -q mcpServers "$WS/.mcp.json"
}

@test "main worktree: host-trusted workspace paths are read-only" {
    protect "$WS"
    has_mount "ro $WS/.devcontainer -> /app/.devcontainer"
    has_mount "ro $WS/.vscode -> /app/.vscode"
    has_mount "ro $WS/.claude/settings.json -> /app/.claude/settings.json"
    has_mount "ro $WS/.claude/settings.local.json -> /app/.claude/settings.local.json"
    has_mount "ro $WS/.mcp.json -> /app/.mcp.json"
}

@test "main worktree: git hooks/config/modules/worktrees/commondir read-only at both container paths, nothing rw but pins" {
    protect "$WS"
    for t in "$G" /app/.git; do
        for x in hooks config modules worktrees commondir; do
            has_mount "ro $G/$x -> $t/$x"
        done
    done
    [ -z "$(non_pin_rw "$WS")" ]
    [ "$(cat "$G/commondir")" = . ]
}

@test "commondir: a planted one in the workspace gitdir aborts (target existing or not), no overlay" {
    # Verified separately: git takes config and hooks from the directory commondir names. An
    # existing target is what an attack looks like: git then resolves the common dir to it.
    mkdir -p "$WORK/evil/objects" "$WORK/evil/refs"
    printf '[core]\n\trepositoryformatversion = 0\n' > "$WORK/evil/config"
    for target in "$WORK/evil" "$WORK/missing"; do
        echo "$target" > "$G/commondir"
        protect "$WS"
        [ "$status" -ne 0 ]
        output_has "ABORT, git doesn't resolve this workspace's repository to its own gitdir"
        [ ! -e "$WS/$OUT" ]
    done
    [ ! -e "$WORK/evil/commondir" ] # nothing written into the redirect target
}

@test "commondir: a planted one in an allowlisted repo's gitdir aborts" {
    git init -q "$WS/planted"
    echo "planted" > "$WS/.devcontainer/allowed-nested-git.txt"
    echo "$WORK/evil" > "$WS/planted/.git/commondir"
    protect "$WS"
    [ "$status" -ne 0 ]
    output_has "ABORT, $WS/planted/.git/commondir redirects git"
    [ ! -e "$WS/$OUT" ]
    [ ! -e "$WS/$OUT.tmp" ]
}

@test "commondir: the '.' placeholder keeps git working (status, commit, worktree add)" {
    protect "$WS"
    [ "$status" -eq 0 ]
    git -C "$WS" status --short > /dev/null
    git -C "$WS" commit -q --allow-empty -m after
    [ "$(cd "$WS" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" = "$G" ]
    git -C "$WS" worktree add -q "$WORK/wt2" -b wt2
    git -C "$WORK/wt2" status --short > /dev/null
    # and a second start accepts its own placeholder
    protect "$WS"
    [ "$status" -eq 0 ]
}

@test "env files: masked except container.env and .env.example" {
    protect "$WS"
    has_mount "ro /dev/null -> /app/.env"
    has_mount "ro /dev/null -> /app/sub/.env.local"
    not_grep -e '/app/.env.example' -e '/app/container.env' <<< "$MOUNTS"
}

@test "generated files with .env values are masked; resolved-config placeholder is created" {
    mkdir -p "$WS/.devcontainer/shared"
    echo "DEVCONTAINER_X=1" > "$WS/.devcontainer/shared/.env"
    protect "$WS"
    has_mount "ro /dev/null -> /app/.devcontainer/shared/.env"
    has_mount "ro /dev/null -> /app/.devcontainer/.generated/compose.resolved.yml"
    [ -f "$WS/.devcontainer/.generated/compose.resolved.yml" ]
}

# --- B: nested repositories

@test "planted repo dir: aborts, names it, leaves no overlay" {
    git init -q "$WS/planted"
    protect "$WS"
    [ "$status" -ne 0 ]
    output_has "  planted/.git"
    [ ! -e "$WS/$OUT" ]
    [ ! -e "$WS/planted/.mcp.json" ] # no placeholders in an unknown repo
}

@test "deeply nested planted repo: aborts" {
    mkdir -p "$WS/n/m"
    git init -q "$WS/n/m"
    protect "$WS"
    [ "$status" -ne 0 ]
    output_has "n/m/.git"
}

@test "pointer to a foreign gitdir: aborts" {
    mkdir -p "$WORK/evil" "$WS/p2"
    echo "gitdir: $WORK/evil" > "$WS/p2/.git"
    protect "$WS"
    [ "$status" -ne 0 ]
    output_has "p2/.git"
}

@test "pointer into .git/worktrees: aborts" {
    mkdir -p "$G/worktrees/fake" "$WS/p3"
    echo "gitdir: ../.git/worktrees/fake" > "$WS/p3/.git"
    protect "$WS"
    [ "$status" -ne 0 ]
    output_has "p3/.git"
}

@test "submodule: allowed, its pointer file is read-only" {
    protect "$WS"
    [ "$status" -eq 0 ]
    has_mount "ro $WS/sub/.git -> /app/sub/.git"
}

@test "allowlisted repo dir: allowed and protected like the main repo" {
    git init -q "$WS/planted"
    echo "planted" > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
    for x in hooks config modules worktrees commondir; do
        has_mount "ro $WS/planted/.git/$x -> /app/planted/.git/$x"
    done
}

@test "allowlisted pointer: pointer read-only, its in-workspace gitdir protected" {
    mkdir -p "$WS/gd"
    git init -q --separate-git-dir="$WS/gd/ext" "$WS/ext"
    echo "ext" > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
    has_mount "ro $WS/ext/.git -> /app/ext/.git"
    has_mount "ro $WS/gd/ext/hooks -> /app/gd/ext/hooks"
    has_mount "ro $WS/gd/ext/config -> /app/gd/ext/config"
}

@test "allowlist: lenient spellings, comments, CRLF and blank lines; no warnings" {
    for r in a b c d e/f g 'x#y'; do git init -q "$WS/$r"; done
    printf '%s\r\n' \
        '# vendored repos' \
        '' \
        './a/' \
        'b/.git' \
        '  c   # trailing comment' \
        'd/.git/' \
        'e/f' \
        "	./g//" \
        'x#y' > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
    not_grep -F WARNING <<< "$output"
    for r in a b c d e/f g 'x#y'; do
        has_mount "ro $WS/$r/.git/hooks -> /app/$r/.git/hooks"
    done
}

@test "allowlist: last line without newline is read" {
    git init -q "$WS/planted"
    printf 'planted' > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
}

@test "allowlist: absolute path, '..' and the workspace itself ignored with warnings; repo still aborts" {
    git init -q "$WS/planted"
    printf '%s\n' "$WS/planted" 'sub/../planted' '.git' > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -ne 0 ]
    output_has "line 1 ('$WS/planted') is an absolute path, ignored"
    output_has "line 2 ('sub/../planted') contains '..', ignored"
    output_has "line 3 ('.git') names the workspace itself, ignored"
    output_has "ABORT, nested git repositories"
    [ ! -e "$WS/$OUT" ]
}

@test "allowlist: an entry matching no repo warns, the start continues" {
    printf '%s\n' 'libs/nothere' > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
    output_has "'libs/nothere' matches no nested repository (expected libs/nothere/.git), ignored"
}

@test "allowlist: a listed repo doesn't allow an unlisted one; abort names the exact line to add" {
    git init -q "$WS/listed"
    git init -q "$WS/deep/dir/unlisted"
    echo "listed" > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -ne 0 ]
    output_has "  deep/dir/unlisted/.git"
    output_has "adding these lines to .devcontainer/allowed-nested-git.txt:
  deep/dir/unlisted
Each line is the repository's directory relative to the workspace root, not its .git."
    not_grep -F "  listed/.git" <<< "$output"
}

# has_trusted <workspace> <dir>: the root's host-trusted paths are read-only in the nested tree <dir>
has_trusted() {
    local p
    for p in .devcontainer .vscode .claude/settings.json .claude/settings.local.json .mcp.json; do
        has_mount "ro $1/$2/$p -> /app/$2/$p" || return 1
    done
}

@test "submodule: host-trusted paths read-only with placeholders; rest of its .claude writable" {
    protect "$WS"
    [ "$status" -eq 0 ]
    has_trusted "$WS" sub
    [ -d "$WS/sub/.devcontainer" ]
    [ -d "$WS/sub/.vscode" ]
    cmp -s "$WS/sub/.claude/settings.json" "$SHARED/claude-settings.default.json"
    [ "$(cat "$WS/sub/.claude/settings.local.json")" = "{}" ]
    grep -q mcpServers "$WS/sub/.mcp.json"
    [ "$(grep -c -- '-> /app/sub/\.claude' <<< "$MOUNTS")" -eq 3 ] # two files + the pin
    has_mount "rw $WS/sub/.claude -> /app/sub/.claude"
}

@test "submodule: existing host-trusted files are kept" {
    mkdir -p "$WS/sub/.devcontainer" "$WS/sub/.claude"
    echo '{"name": "sub"}' > "$WS/sub/.devcontainer/devcontainer.json"
    echo '{"permissions": {}}' > "$WS/sub/.claude/settings.json"
    echo '{"mcpServers": {"x": {}}}' > "$WS/sub/.mcp.json"
    protect "$WS"
    [ "$status" -eq 0 ]
    has_trusted "$WS" sub
    [ "$(cat "$WS/sub/.devcontainer/devcontainer.json")" = '{"name": "sub"}' ]
    [ "$(cat "$WS/sub/.claude/settings.json")" = '{"permissions": {}}' ]
    [ "$(cat "$WS/sub/.mcp.json")" = '{"mcpServers": {"x": {}}}' ]
}

@test "allowlisted repo dir and pointer: host-trusted paths read-only, not in the separate gitdir" {
    git init -q "$WS/planted"
    mkdir -p "$WS/gd"
    git init -q --separate-git-dir="$WS/gd/ext" "$WS/ext"
    printf '%s\n' planted ext > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
    has_trusted "$WS" planted
    has_trusted "$WS" ext
    [ ! -e "$WS/gd/ext/.vscode" ]
    not_grep -- '-> /app/gd/ext/\.' <<< "$MOUNTS"
}

# --- B2: the workspace is a submodule (gitdir in the superproject, relative pointers)

# submodule_ws <superproject-dir> [<nested-path>]: $SUP with the repo $LIB as submodule "proj" (absorbed
# gitdir), which has a nested submodule (default "inner", a clone of $WS, so it has its own submodule
# "sub"); sets SUP, B (the workspace), M (its gitdir), L (generated links)
submodule_ws() {
    SUP="$1"
    new_repo "$SUP"
    git -C "$LIB" -c protocol.file.allow=always submodule -q add "$WS" "${2:-inner}"
    git -C "$LIB" commit -q -m inner
    git -C "$SUP" -c protocol.file.allow=always submodule -q add "$LIB" proj
    git -C "$SUP" -c protocol.file.allow=always submodule -q update --init --recursive
    B="$SUP/proj"
    M="$SUP/.git/modules/proj"
    L="$B/.devcontainer/.generated/git-links"
    mkdir -p "$B/.devcontainer"
}

# link_for <container .git target>: $L/<n> of the generated pointer bound there (fails if none). Nested
# pointers are numbered in find order, which differs between filesystems (APFS vs ext4).
link_for() {
    local src
    src="$(T="$1" awk '{ i = index($0, " -> "); if (substr($0, i + 4) == ENVIRON["T"]) print substr($0, 4, i - 4) }' <<< "$MOUNTS")"
    src="${src//\$\$/\$}" # compose's $ escape, kept in the parsed YAML
    case "$src" in
        "$L"/*.git) printf '%s\n' "${src%.git}" ;;
        *)
            printf 'no generated pointer bound to %s (source: %s)\n--- mounts:\n%s\n' "$1" "$src" "$MOUNTS" >&2
            return 1
            ;;
    esac
}

@test "submodule workspace: pointer and config replaced, gitdir protected at its own path only" {
    submodule_ws "$WORK/super"
    grep -qx 'gitdir: ../.git/modules/proj' "$B/.git" # the layout this is about
    protect "$B"
    [ "$status" -eq 0 ]
    has_mount "ro $L/1.git -> /app/.git"
    has_mount "ro $L/1.config -> $M/config"
    for x in hooks modules worktrees commondir; do
        has_mount "ro $M/$x -> $M/$x"
    done
    has_mount "ro $M -> /opt/host-gitdir"
    not_grep -- '-> /app/.git/' <<< "$MOUNTS"
    not_grep "$SUP/\.git/config\|-> $SUP/\.git ->" <<< "$MOUNTS"
    [ -z "$(non_pin_rw "$B")" ]
    [ "$(cat "$L/1.git")" = "gitdir: $M" ]
    [ "$(git config -f "$L/1.config" include.path)" = /opt/host-gitdir/config ]
    [ "$(git config -f "$L/1.config" core.worktree)" = /app ]
}

@test "submodule workspace: nested submodule pointer and config relinked" {
    submodule_ws "$WORK/super"
    protect "$B"
    [ "$status" -eq 0 ]
    # <dir> <gitdir relative to M>; spelled out, bash 3.2 keeps the backslashes of ${d//\//\/modules\/}
    while read -r d rg; do
        g="$M/$rg"
        k="$(link_for "/app/$d/.git")"
        has_mount "ro $k.config -> $g/config"
        [ "$(cat "$k.git")" = "gitdir: $g" ]
        [ "$(git config -f "$k.config" include.path)" = "/opt/host-gitdir${g#"$M"}/config" ]
        [ "$(git config -f "$k.config" core.worktree)" = "/app/$d" ]
        has_trusted "$B" "$d"
    done << 'EOF'
inner modules/inner
inner/sub modules/inner/modules/sub
EOF
}

@test "submodule workspace: generated files make git work at another worktree path, host config live" {
    submodule_ws "$WORK/super"
    protect "$B"
    [ "$status" -eq 0 ]
    # What the container sees, with its paths moved under $C: the workspace at $C/app, the gitdir
    # (config replaced by the generated one) and the read-only view of it
    C="$WORK/ctr"
    mkdir -p "$C/app"
    cp -R "$M" "$C/gitdir"
    sed "s|/opt/host-gitdir|$M|; s|= /app|= $C/app|" "$L/1.config" > "$C/gitdir/config"
    echo "gitdir: $C/gitdir" > "$C/app/.git"
    [ "$(git -C "$C/app" rev-parse --show-toplevel)" = "$C/app" ]
    git -C "$B" remote add probe /nonexistent
    git -C "$C/app" remote | grep -qx probe
}

@test "submodule workspace: awkward paths; nested path quoted in the generated config" {
    N='in \"q\" #;x\\y'
    submodule_ws "$WORK/sup 'q' \$HOME" "$N"
    protect "$B"
    [ "$status" -eq 0 ]
    [ "$(cat "$L/1.git")" = "gitdir: $M" ]
    k="$(link_for "/app/$N/.git")"
    [ "$(cat "$k.git")" = "gitdir: $M/modules/$N" ]
    [ "$(git config -f "$k.config" core.worktree)" = "/app/$N" ]
    [ "$(git config -f "$k.config" include.path)" = "/opt/host-gitdir/modules/$N/config" ]
}

@test "main worktree: no relinked files, no gitdir view" {
    protect "$WS"
    [ "$status" -eq 0 ]
    not_grep 'git-links\|/opt/host-gitdir' <<< "$MOUNTS"
}

# --- C: linked worktree

@test "linked worktree: main gitdir only at its absolute path, own entry rw with ro pointers" {
    git -C "$WS" worktree add -q "$WORK/wt" -b wt
    mkdir -p "$WORK/wt/.devcontainer"
    protect "$WORK/wt"
    [ "$status" -eq 0 ]
    S="$G/worktrees/wt"
    has_mount "ro $G/hooks -> $G/hooks"
    has_mount "ro $G/commondir -> $G/commondir"
    [ "$(cat "$S/commondir")" = ../.. ] # the worktree's own one is real and stays
    not_grep -- '-> /app/.git/hooks' <<< "$MOUNTS"
    has_mount "rw $S -> $S"
    has_mount "ro $S/commondir -> $S/commondir"
    has_mount "ro $S/gitdir -> $S/gitdir"
    has_mount "ro $S/modules -> $S/modules"
    has_mount "ro $WORK/wt/.git -> /app/.git"
}

# --- D: awkward paths

@test "workspace path with space, \$ and ': escaped for compose and YAML" {
    ODD="$WORK/my proj \$HOME 'q'"
    new_repo "$ODD"
    protect "$ODD"
    [ "$status" -eq 0 ]
    # Raw file: $ doubled (compose escape), ' doubled (YAML single-quoted scalar)
    grep -qF "my proj \$\$HOME ''q''/.devcontainer" "$ODD/$OUT"
    # Parsed YAML: exact path, still with compose's \$\$ (compose unescapes it)
    has_mount "ro $WORK/my proj \$\$HOME 'q'/.devcontainer -> /app/.devcontainer"
}

# --- E: not a git repo

@test "not a git repo: no git mounts" {
    mkdir -p "$WORK/plain/.devcontainer"
    protect "$WORK/plain" GIT_CEILING_DIRECTORIES="$WORK"
    [ "$status" -eq 0 ]
    not_grep '\.git' <<< "$MOUNTS"
}

@test "not a git repo: allowlisted pointer's gitdir is still protected (regression: empty main_git)" {
    P="$WORK/plain2"
    mkdir -p "$P/.devcontainer" "$P/gd"
    (cd "$P" && GIT_CEILING_DIRECTORIES="$WORK" git init -q --separate-git-dir="$P/gd/r" r)
    echo "r" > "$P/.devcontainer/allowed-nested-git.txt"
    protect "$P" GIT_CEILING_DIRECTORIES="$WORK"
    [ "$status" -eq 0 ]
    has_mount "ro $P/gd/r/hooks -> /app/gd/r/hooks"
    has_mount "ro $P/r/.git -> /app/r/.git"
}

# --- F: template development switch

# --- F2: DEVCONTAINER_GIT_SUBMODULES_WRITABLE

# no_duplicate_targets: every container path in $MOUNTS is bound once (compose refuses duplicates)
no_duplicate_targets() {
    local dup
    dup="$(sed 's/.* -> //' <<< "$MOUNTS" | LC_ALL=C sort | uniq -d)"
    [ -z "$dup" ] && return 0
    printf 'duplicate mount targets:\n%s\n' "$dup" >&2
    return 1
}

@test "submodules writable: off by default and with =0, submodule gitdir only under read-only modules/" {
    for v in "" "DEVCONTAINER_GIT_SUBMODULES_WRITABLE=0"; do
        [ -z "$v" ] || echo "$v" >> "$WS/.env"
        protect "$WS"
        [ "$status" -eq 0 ]
        [ -z "$(non_pin_rw "$WS")" ]
        not_grep -- "-> $G/modules/sub" <<< "$MOUNTS"
        [ ! -e "$G/modules/sub/commondir" ]
    done
}

@test "submodules writable: =1 warns; gitdir rw at both container paths, its host-executed parts ro" {
    echo "DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1" >> "$WS/.env"
    protect "$WS"
    [ "$status" -eq 0 ]
    output_has "WARNING submodule gitdirs are writable"
    S="$G/modules/sub"
    for t in "$G" /app/.git; do
        has_mount "ro $G/modules -> $t/modules" # no new gitdirs
        has_mount "rw $S -> $t/modules/sub"
        for x in hooks config modules worktrees commondir; do
            has_mount "ro $S/$x -> $t/modules/sub/$x"
        done
    done
    [ "$(cat "$S/commondir")" = . ]
    # exactly: the gitdir at both paths, plus the pins (the /app one of the gitdir looks like a pin)
    [ "$(grep '^rw' <<< "$MOUNTS" | LC_ALL=C sort)" = "$(LC_ALL=C sort << EOF
rw $S -> $G/modules/sub
rw $S -> /app/.git/modules/sub
rw $G -> /app/.git
rw $WS/.claude -> /app/.claude
rw $WS/sub -> /app/sub
rw $WS/sub/.claude -> /app/sub/.claude
EOF
)" ]
    no_duplicate_targets
}

@test "submodules writable: =1 in a submodule workspace, nested levels too, relinked config used" {
    submodule_ws "$WORK/super"
    echo "DEVCONTAINER_GIT_SUBMODULES_WRITABLE=1" >> "$B/.env"
    protect "$B"
    [ "$status" -eq 0 ]
    while read -r d rg; do
        g="$M/$rg"
        k="$(link_for "/app/$d/.git")"
        has_mount "rw $g -> $g"
        has_mount "ro $k.config -> $g/config"
        for x in hooks modules worktrees commondir; do
            has_mount "ro $g/$x -> $g/$x"
        done
    done << 'EOF'
inner modules/inner
inner/sub modules/inner/modules/sub
EOF
    has_mount "ro $M/modules -> $M/modules"
    [ "$(non_pin_rw "$B" | grep -c .)" = 2 ]
    no_duplicate_targets
}

@test "negative control: no_duplicate_targets catches a duplicate" {
    MOUNTS="ro /a -> /x
ro /b -> /x"
    if no_duplicate_targets 2> /dev/null; then
        echo "no_duplicate_targets missed a duplicate" >&2
        return 1
    fi
}

@test "DEVCONTAINER_EDITABLE_BY_AGENT=1: warns, .devcontainer writable, rest still protected" {
    echo "DEVCONTAINER_EDITABLE_BY_AGENT=1" >> "$WS/.env"
    protect "$WS"
    [ "$status" -eq 0 ]
    output_has "WARNING .devcontainer/ is writable"
    not_grep -- '-> /app/.devcontainer$' <<< "$MOUNTS"
    has_mount "ro $WS/sub/.devcontainer -> /app/sub/.devcontainer" # the switch is for the workspace only
    has_mount "ro $G/hooks -> /app/.git/hooks"
    has_mount "ro /dev/null -> /app/.env"
}

@test "DEVCONTAINER_EDITABLE_BY_AGENT=0: .devcontainer protected" {
    echo "DEVCONTAINER_EDITABLE_BY_AGENT=0" >> "$WS/.env"
    protect "$WS"
    has_mount "ro $WS/.devcontainer -> /app/.devcontainer"
}

# --- G: mask patterns

@test "mask patterns: defaults + project additions masked; exceptions and code files not" {
    for f in prod.env keys/server.pem keys/public.pem .npmrc config/secrets.yaml data/token.txt \
        src/secrets.py src/credentials.py .aws/credentials; do
        mkdir -p "$WS/$(dirname "$f")"
        echo x > "$WS/$f"
    done
    printf '%s\n' "# project additions" '^data/token\.txt$' '!^keys/public\.pem$' \
        > "$WS/.devcontainer/mask-patterns.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
    for f in prod.env keys/server.pem .npmrc config/secrets.yaml .aws/credentials data/token.txt; do
        has_mount "ro /dev/null -> /app/$f"
    done
    for f in keys/public.pem src/secrets.py src/credentials.py container.env .env.example; do
        lacks_mount "ro /dev/null -> /app/$f"
    done
}

@test "missing default mask patterns: aborts, leaves no overlay" {
    mkdir -p "$WORK/iso"
    cp "$SHARED/protect-paths.sh" "$WORK/iso/"
    cd "$WS"
    run "$BASH_UNDER_TEST" "$WORK/iso/protect-paths.sh" "$OUT"
    [ "$status" -ne 0 ]
    output_has "mask-patterns.txt is missing"
    [ ! -e "$WS/$OUT" ]
}

# --- H: Python venvs (host runs bin/, *.pth, sitecustomize.py)

# mkvenv <dir>: a minimal venv as the scan sees it (a pyvenv.cfg), with a site-packages
mkvenv() {
    mkdir -p "$1/lib/python3.12/site-packages" "$1/bin"
    printf 'home = /usr/bin\nversion = 3.12.0\n' > "$1/pyvenv.cfg"
}

@test "venvs: existing ones read-only under any name and depth, the source must exist" {
    for v in .venv venv pkg/.venv .tox/py312 sub/.nox/tests; do mkvenv "$WS/$v"; done
    protect "$WS"
    [ "$status" -eq 0 ]
    for v in .venv venv pkg/.venv .tox/py312 sub/.nox/tests; do
        has_mount "ro $WS/$v -> /app/$v"
    done
    # every venv bind has create_host_path: false (no empty host dir if it vanished after the scan)
    [ "$(grep -c 'create_host_path: false' "$OUT")" -eq "$(grep -c -e "-> /app/.*venv" -e '-> /app/.*\.tox/' -e '-> /app/.*\.nox/' <<< "$MOUNTS")" ]
    no_duplicate_targets
}

@test "venvs: .venv placeholder at the root and next to every pyproject.toml, read-only" {
    mkdir -p "$WS/libs/a" "$WS/docs"
    touch "$WS/libs/a/pyproject.toml" "$WS/pyproject.toml"
    protect "$WS"
    [ "$status" -eq 0 ]
    for d in .venv libs/a/.venv; do
        [ -d "$WS/$d" ]
        [ -z "$(ls -A "$WS/$d")" ]
        has_mount "ro $WS/$d -> /app/$d"
    done
    [ ! -e "$WS/docs/.venv" ]
    [ ! -e "$WS/libs/.venv" ]
    # parents of the nested one are pinned, so the agent can't move libs/a away and plant a new one
    has_mount "rw $WS/libs/a -> /app/libs/a"
    has_mount "rw $WS/libs -> /app/libs"
    no_duplicate_targets
}

@test "venvs: no placeholder inside a venv, node_modules or .git; a pyproject dir's real venv kept" {
    mkdir -p "$WS/web/node_modules/p" "$WS/app"
    touch "$WS/web/node_modules/p/pyproject.toml" "$WS/app/pyproject.toml" "$G/pyproject.toml"
    mkvenv "$WS/app/.venv"
    touch "$WS/app/.venv/lib/python3.12/site-packages/pyproject.toml"
    protect "$WS"
    [ "$status" -eq 0 ]
    [ ! -e "$WS/web/node_modules/p/.venv" ]
    [ ! -e "$G/.venv" ]
    [ ! -e "$WS/app/.venv/lib/python3.12/site-packages/.venv" ]
    [ -f "$WS/app/.venv/pyvenv.cfg" ]
    has_mount "ro $WS/app/.venv -> /app/app/.venv"
    not_grep -e 'node_modules/p/.venv' -e 'site-packages' <<< "$MOUNTS"
    no_duplicate_targets
}

@test "venvs: a placeholder from an earlier start (or any non-venv .venv) is bound once" {
    mkdir "$WS/.venv"
    protect "$WS"
    protect "$WS"
    [ "$status" -eq 0 ]
    has_mount "ro $WS/.venv -> /app/.venv"
    no_duplicate_targets
}

@test "venvs: symlinks aren't followed; a .venv symlink warns and isn't bound" {
    mkvenv "$WORK/elsewhere"
    ln -s "$WORK/elsewhere" "$WS/.venv"
    ln -s "$WORK/elsewhere" "$WS/.venv-t.ct" # the uv toolchain's link into its volume
    protect "$WS"
    [ "$status" -eq 0 ]
    output_has "WARNING .venv is a symlink and stays writable by the agent"
    [ -L "$WS/.venv" ]
    not_grep -e '/app/.venv' -e 'elsewhere' <<< "$MOUNTS"
}

@test "venvs: a venv at the workspace root warns and doesn't make /app read-only" {
    printf 'home = /usr/bin\n' > "$WS/pyvenv.cfg"
    protect "$WS"
    [ "$status" -eq 0 ]
    output_has "WARNING the workspace root is a venv"
    not_grep -- '-> /app$' <<< "$MOUNTS"
}

# --- I: node_modules (host runs .bin/*, package code)

@test "node_modules: existing ones read-only (outermost only), placeholders next to package.json" {
    mkdir -p "$WS/node_modules/a/node_modules/b" "$WS/web/app" "$WS/tools/node_modules/.bin" "$WS/docs"
    touch "$WS/package.json" "$WS/web/app/package.json" "$WS/node_modules/a/package.json"
    protect "$WS"
    [ "$status" -eq 0 ]
    for m in node_modules tools/node_modules web/app/node_modules; do
        has_mount "ro $WS/$m -> /app/$m"
    done
    [ -d "$WS/web/app/node_modules" ]
    [ -z "$(ls -A "$WS/web/app/node_modules")" ]
    not_grep -e 'node_modules/a' <<< "$MOUNTS"
    [ ! -e "$WS/docs/node_modules" ]
    [ ! -e "$WS/node_modules/a/node_modules/node_modules" ]
    has_mount "rw $WS/web/app -> /app/web/app" # pinned parents
    [ "$(grep -c 'create_host_path: false' "$OUT")" -ge 3 ]
    no_duplicate_targets
}

@test "node_modules: the node toolchain's volume targets (mountpoints.txt) are not bound" {
    mkdir -p "$WS/web" "$WS/.devcontainer/.generated" "$WS/.hidden"
    touch "$WS/web/package.json" "$WS/.hidden/package.json"
    printf '/app/web/node_modules\n' > "$WS/.devcontainer/.generated/mountpoints.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
    not_grep -e '-> /app/web/node_modules$' <<< "$MOUNTS"
    # a package dir the toolchain skips (hidden) is protected instead
    has_mount "ro $WS/.hidden/node_modules -> /app/.hidden/node_modules"
}

@test "node_modules: none inside venvs; a symlink warns and isn't bound" {
    mkvenv "$WS/.venv"
    mkdir -p "$WS/.venv/share/ext/node_modules" "$WORK/elsewhere"
    touch "$WS/.venv/share/ext/package.json" "$WS/package.json"
    ln -s "$WORK/elsewhere" "$WS/node_modules"
    protect "$WS"
    [ "$status" -eq 0 ]
    output_has "WARNING node_modules is a symlink and stays writable by the agent"
    not_grep -e 'share/ext' -e '-> /app/node_modules$' <<< "$MOUNTS"
    no_duplicate_targets
}

# --- I2: pins inside read-only mounts

# Placeholders inside an already read-only dir must not pin its subdirs: a writable self-bind there
# would make part of .devcontainer/ (the trust anchor) or .vscode/ writable
plant_in_ro() {
    for d in .devcontainer/shared/x .vscode/sub sub/.devcontainer/y; do
        mkdir -p "$WS/$d"
        touch "$WS/$d/m.py" "$WS/$d/pyproject.toml" "$WS/$d/package.json"
    done
}

@test "pins: placeholders inside read-only dirs (.devcontainer, .vscode, a submodule's .devcontainer) pin nothing there" {
    plant_in_ro
    protect "$WS"
    [ "$status" -eq 0 ]
    not_grep -e '^rw .* -> /app/\.devcontainer' -e '^rw .* -> /app/\.vscode' -e '^rw .* -> /app/sub/\.devcontainer' <<< "$MOUNTS"
    has_mount "ro $WS/.devcontainer/shared/x/__pycache__ -> /app/.devcontainer/shared/x/__pycache__"
    has_mount "ro $WS/.vscode/sub/node_modules -> /app/.vscode/sub/node_modules"
    has_mount "ro $WS/sub/.devcontainer/y/.venv -> /app/sub/.devcontainer/y/.venv"
    has_mount "rw $WS/sub -> /app/sub" # still pinned: it isn't inside a read-only mount
    no_duplicate_targets
}

@test "pins: with DEVCONTAINER_EDITABLE_BY_AGENT=1 .devcontainer is writable anyway; its subdirs pinned, .vscode not" {
    plant_in_ro
    echo "DEVCONTAINER_EDITABLE_BY_AGENT=1" >> "$WS/.env"
    protect "$WS"
    [ "$status" -eq 0 ]
    has_mount "rw $WS/.devcontainer/shared/x -> /app/.devcontainer/shared/x"
    not_grep -e '^rw .* -> /app/\.vscode' -e '^rw .* -> /app/sub/\.devcontainer' <<< "$MOUNTS"
    no_duplicate_targets
}

# --- J: __pycache__ (host Python loads a .pyc whose header matches the source)

@test "__pycache__: existing ones read-only, placeholders next to every .py, the source must exist" {
    mkdir -p "$WS/pkg/sub/__pycache__" "$WS/docs" "$WS/old/__pycache__"
    touch "$WS/run.py" "$WS/pkg/__init__.py" "$WS/pkg/sub/m.py" "$WS/docs/notes.md"
    protect "$WS"
    [ "$status" -eq 0 ]
    for p in __pycache__ pkg/__pycache__ pkg/sub/__pycache__ old/__pycache__; do
        has_mount "ro $WS/$p -> /app/$p"
    done
    [ -d "$WS/pkg/__pycache__" ]
    [ -z "$(ls -A "$WS/pkg/__pycache__")" ]
    [ ! -e "$WS/docs/__pycache__" ]
    has_mount "rw $WS/pkg/sub -> /app/pkg/sub" # pinned parents
    [ "$(grep -c 'create_host_path: false' "$OUT")" -ge 4 ]
    no_duplicate_targets
}

@test "__pycache__: not inside venvs, node_modules or .git; a symlink warns and isn't bound" {
    mkvenv "$WS/.venv"
    mkdir -p "$WS/.venv/lib/python3.12/site-packages/p/__pycache__" "$WS/web/node_modules/x" "$WORK/elsewhere" "$WS/lib"
    touch "$WS/.venv/lib/python3.12/site-packages/p/m.py" "$WS/web/node_modules/x/gyp.py" "$G/hooks/h.py" "$WS/lib/m.py"
    ln -s "$WORK/elsewhere" "$WS/lib/__pycache__"
    protect "$WS"
    [ "$status" -eq 0 ]
    output_has "WARNING lib/__pycache__ is a symlink and stays writable by the agent"
    not_grep -e 'site-packages' -e 'node_modules/x' -e 'hooks/__pycache__' -e 'lib/__pycache__' <<< "$MOUNTS"
    [ ! -e "$WS/.venv/lib/python3.12/site-packages/p/__pycache__/x" ]
    [ ! -e "$WS/web/node_modules/x/__pycache__" ]
    [ ! -e "$G/hooks/__pycache__" ]
    no_duplicate_targets
}

@test "__pycache__ opt-out: DEVCONTAINER_PYCACHE_MOUNTS=0 with the host prefix outside: no binds, no placeholders" {
    mkdir -p "$WS/pkg/__pycache__" "$WS/lib"
    touch "$WS/pkg/m.py" "$WS/lib/n.py"
    echo "DEVCONTAINER_PYCACHE_MOUNTS=0" >> "$WS/.env"
    protect "$WS" PYTHONPYCACHEPREFIX="$WORK/pycache"
    [ "$status" -eq 0 ]
    output_has "__pycache__ directories stay writable (DEVCONTAINER_PYCACHE_MOUNTS=0"
    not_grep -e '__pycache__' <<< "$MOUNTS"
    [ ! -e "$WS/lib/__pycache__" ]
    not_grep -e '-> /app/pkg$' -e '-> /app/lib$' <<< "$MOUNTS" # nothing pinned for them
}

@test "__pycache__ opt-out: ignored with a warning while the host prefix is unset, relative or inside the workspace" {
    touch "$WS/m.py"
    echo "DEVCONTAINER_PYCACHE_MOUNTS=0" >> "$WS/.env"
    for v in "" ".pyc-cache" "$WS/.cache/pycache"; do
        protect "$WS" PYTHONPYCACHEPREFIX="$v"
        [ "$status" -eq 0 ]
        output_has "WARNING DEVCONTAINER_PYCACHE_MOUNTS=0 ignored"
        has_mount "ro $WS/__pycache__ -> /app/__pycache__"
    done
}

@test "__pycache__ opt-out: only the exact line counts; default with the prefix set is still read-only" {
    touch "$WS/m.py"
    for v in "" "DEVCONTAINER_PYCACHE_MOUNTS=1" "# DEVCONTAINER_PYCACHE_MOUNTS=0" "DEVCONTAINER_PYCACHE_MOUNTS=00"; do
        [ -z "$v" ] || echo "$v" >> "$WS/.env"
        protect "$WS" PYTHONPYCACHEPREFIX="$WORK/pycache"
        has_mount "ro $WS/__pycache__ -> /app/__pycache__"
        not_grep -e 'stay writable' <<< "$output"
    done
}

@test "__pycache__: a name with spaces and quotes is bound and quoted" {
    mkdir -p "$WS/my dir's code"
    touch "$WS/my dir's code/m.py"
    protect "$WS"
    [ "$status" -eq 0 ]
    has_mount "ro $WS/my dir's code/__pycache__ -> /app/my dir's code/__pycache__"
}

# --- Negative control

# --- E: pins (directories above read-only mounts can't be renamed)

@test "pins: /app/.git and /app/.claude are mount points; nothing else writable, no duplicates" {
    protect "$WS"
    [ "$status" -eq 0 ]
    has_mount "rw $G -> /app/.git"
    has_mount "rw $WS/.claude -> /app/.claude"
    has_mount "rw $WS/sub -> /app/sub"
    has_mount "rw $WS/sub/.claude -> /app/sub/.claude"
    [ -z "$(non_pin_rw "$WS")" ]
    no_duplicate_targets
}

@test "pins: every directory between /app and a deep nested repo's read-only mounts" {
    git init -q "$WS/x/y/planted"
    echo "x/y/planted" > "$WS/.devcontainer/allowed-nested-git.txt"
    protect "$WS"
    [ "$status" -eq 0 ]
    for d in x x/y x/y/planted x/y/planted/.git x/y/planted/.claude; do
        has_mount "rw $WS/$d -> /app/$d"
    done
    no_duplicate_targets
}

@test "pins: none for masks, none over an existing mount, none for a linked worktree's /app/.git" {
    mkdir -p "$WS/conf/deep"
    echo "S=1" > "$WS/conf/deep/.env"
    protect "$WS"
    [ "$status" -eq 0 ]
    has_mount "ro /dev/null -> /app/conf/deep/.env"
    not_grep -- '-> /app/conf' <<< "$(grep '^rw' <<< "$MOUNTS")"
    lacks_mount "rw $WS/.devcontainer -> /app/.devcontainer"
    git -C "$WS" worktree add -q "$WORK/wt" -b wt
    mkdir -p "$WORK/wt/.devcontainer"
    protect "$WORK/wt"
    [ "$status" -eq 0 ]
    has_mount "ro $WORK/wt/.git -> /app/.git"
    not_grep -- '-> /app/\.git$' <<< "$(grep '^rw' <<< "$MOUNTS")"
    no_duplicate_targets
}

@test "negative control: non_pin_rw reports a writable bind that isn't a pin" {
    MOUNTS="rw $WS/a -> /app/a
rw $WS/src -> /app/other
rw /elsewhere -> /app/b
ro $WS/c -> /app/c"
    [ "$(non_pin_rw "$WS")" = "rw $WS/src -> /app/other
rw /elsewhere -> /app/b" ]
}

@test "negative control: has_mount fails for a mount that isn't there" {
    protect "$WS"
    run has_mount "rw $WS/.devcontainer -> /app/.devcontainer"
    [ "$status" -ne 0 ]
}

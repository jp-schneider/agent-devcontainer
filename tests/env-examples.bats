#!/usr/bin/env bats
# .env.example and container.env.example: reference files, every line commented out; every
# DEVCONTAINER_* setting the template reads is listed and documented. (That the values shown are
# the defaults is checked end to end in initialize.bats.)

load helpers

ENV_EXAMPLE="$REPO_ROOT/.env.example"
CONTAINER_EXAMPLE="$REPO_ROOT/container.env.example"
CONFIG_DOC="$REPO_ROOT/.devcontainer/docs/configuration.md"

# DEVCONTAINER_* names the template's scripts and compose files read (generated ones excluded)
used_settings() {
    grep -rhoE 'DEVCONTAINER_[A-Z][A-Z_]*' \
        "$REPO_ROOT"/.devcontainer/shared/*.sh "$REPO_ROOT"/.devcontainer/shared/*.yml \
        "$REPO_ROOT"/.devcontainer/shared/toolchains "$REPO_ROOT"/.devcontainer/shared/bin \
        "$REPO_ROOT"/.devcontainer/compose.project.yml "$REPO_ROOT"/.devcontainer/*/devcontainer.json \
        | grep -vx 'DEVCONTAINER_TOOLCHAINS' | sort -u
}

# example_settings <file>: the NAME of every "#NAME=" setting line
example_settings() {
    sed -n 's/^#\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$1" | sort -u
}

@test "both examples exist and every line is a comment or blank (nothing set by copying them)" {
    for f in "$ENV_EXAMPLE" "$CONTAINER_EXAMPLE"; do
        [ -f "$f" ] || { echo "missing: $f" >&2; return 1; }
        not_grep -vE '^(#.*)?$' < "$f"
    done
}

@test ".env.example lists every DEVCONTAINER_* setting the template reads" {
    listed="$(example_settings "$ENV_EXAMPLE")"
    [ -n "$(used_settings)" ]
    while IFS= read -r v; do
        grep -qxF -- "$v" <<< "$listed" || { echo "not in .env.example: $v" >&2; return 1; }
    done <<< "$(used_settings)"
}

@test "every setting in .env.example is a DEVCONTAINER_* line and documented in configuration.md" {
    while IFS= read -r v; do
        case "$v" in DEVCONTAINER_*) ;; *) echo "not a DEVCONTAINER_ setting: $v" >&2; return 1 ;; esac
        grep -qF -- "\`$v" "$CONFIG_DOC" || { echo "not documented in configuration.md: $v" >&2; return 1; }
    done <<< "$(example_settings "$ENV_EXAMPLE")"
}

@test "every setting in container.env.example is mentioned in the docs or read by a script" {
    while IFS= read -r v; do
        case "$v" in npm_config_*) v=npm_config_ ;; esac # a family: npm_config_<key>
        grep -rqF -- "$v" "$REPO_ROOT"/.devcontainer/docs "$REPO_ROOT"/.devcontainer/shared \
            || { echo "unknown container setting: $v" >&2; return 1; }
    done <<< "$(example_settings "$CONTAINER_EXAMPLE")"
}

@test "negative control: a setting missing from the example is caught" {
    grep -v '^#DEVCONTAINER_AGENT_WORKTREES=' "$ENV_EXAMPLE" > "$BATS_TEST_TMPDIR/env"
    listed="$(example_settings "$BATS_TEST_TMPDIR/env")"
    if grep -qxF DEVCONTAINER_AGENT_WORKTREES <<< "$listed"; then
        echo "example_settings still lists a removed setting" >&2
        return 1
    fi
    grep -qxF DEVCONTAINER_AGENT_WORKTREES <<< "$(used_settings)"
}

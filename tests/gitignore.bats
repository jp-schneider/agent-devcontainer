#!/usr/bin/env bats
# The template's .gitignore, checked with git check-ignore in a scratch repo: venv dirs and the uv
# toolchain's .venv-<worktree>.ct symlinks (post-start.sh) and __pycache__/ are ignored at any depth; .claude/private/
# is ignored, the public .claude/ tier is not; LaTeX build artefacts are, sources and logs aren't.

load helpers

setup() {
    setup_workdir
    R="$WORK/repo"
    new_repo "$R"
    cp "$REPO_ROOT/.gitignore" "$R/.gitignore"
    mkdir -p "$R/sub/pkg" "$WORK/venvs"
}

teardown() {
    teardown_workdir
}

# ignored <path>: git ignores <path> in the scratch repo
ignored() {
    git -C "$R" check-ignore -q --no-index -- "$1"
}

@test "uv venv links (symlinks) are ignored, at the root and nested, any worktree name" {
    for p in ".venv-myproj.ct" "sub/pkg/.venv-myproj.ct" ".venv-my proj.v2.ct"; do
        ln -s "$WORK/venvs" "$R/$p"
        ignored "$p" || { echo "not ignored: $p" >&2; return 1; }
    done
}

@test "plain .venv is ignored as a dir and as a symlink, at the root and nested" {
    mkdir "$R/.venv"
    ln -s "$WORK/venvs" "$R/sub/pkg/.venv"
    ignored .venv
    ignored .venv/bin/python
    ignored sub/pkg/.venv
}

@test "__pycache__ dirs are ignored at any depth; .py sources and a file named like it are not" {
    mkdir -p "$R/__pycache__" "$R/sub/pkg/__pycache__"
    touch "$R/__pycache__/m.cpython-312.pyc" "$R/sub/pkg/__pycache__/m.cpython-312.pyc" "$R/sub/pkg/m.py" "$R/sub/__pycache__.txt"
    ignored __pycache__/m.cpython-312.pyc
    ignored sub/pkg/__pycache__/m.cpython-312.pyc
    for p in sub/pkg/m.py sub/__pycache__.txt; do
        if ignored "$p"; then
            echo "unexpectedly ignored: $p" >&2
            return 1
        fi
    done
}

@test "negative control: similar names stay visible" {
    for p in "x.venv-a.ct" ".venv-a.ct.bak" ".venv.ct.txt" "venv" "notes.ct"; do
        touch "$R/$p"
        if ignored "$p"; then
            echo "unexpectedly ignored: $p" >&2
            return 1
        fi
    done
}

@test ".claude/private/ is ignored; the public .claude/ tier is not" {
    mkdir -p "$R/.claude/private/plans" "$R/.claude/private/memory" "$R/.claude/plans" "$R/.claude/memory"
    for p in .claude/private/overview.md .claude/private/plans/p.md .claude/private/memory/MEMORY.md; do
        touch "$R/$p"
        ignored "$p" || { echo "not ignored: $p" >&2; return 1; }
    done
    for p in .claude/overview.md .claude/plans/p.md .claude/memory/MEMORY.md .claude/settings.json; do
        touch "$R/$p"
        if ignored "$p"; then
            echo "unexpectedly ignored: $p" >&2
            return 1
        fi
    done
}

@test "LaTeX build artefacts are ignored, at the root and nested" {
    for p in main.aux main.bbl main.bcf main.blg main.fdb_latexmk main.fls main.run.xml main.synctex.gz \
        main.toc sub/pkg/paper.aux; do
        ignored "$p" || { echo "not ignored: $p" >&2; return 1; }
    done
}

@test "negative control: LaTeX sources, the PDF and generic logs stay visible" {
    for p in main.tex refs.bib main.pdf main.log slurm-123.out sub/pkg/paper.tex; do
        if ignored "$p"; then echo "ignored: $p" >&2; return 1; fi
    done
}

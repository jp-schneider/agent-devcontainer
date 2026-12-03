#!/usr/bin/env bats
# tests/summary.py (JUnit summary printed by tests/run.sh) and the exit status of tests/run.sh.

load helpers

# A JUnit report with one test of each outcome; the error element counts as a failure
write_report() {
    cat > "$1" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<testsuites time="0.01">
<testsuite name="a.bats" tests="4" failures="1" errors="1" skipped="1" time="0.01">
    <testcase classname="a.bats" name="passes" time="0.001" />
    <testcase classname="a.bats" name="fails" time="0.002">
        <failure type="failure">(in test file a.bats, line 3)
  `@test "fails" { false; }' failed</failure>
    </testcase>
    <testcase classname="b.bats" name="errors" time="0.001">
        <error type="error">boom</error>
    </testcase>
    <testcase classname="b.bats" name="skipped one" time="0"><skipped>why</skipped></testcase>
</testsuite>
</testsuites>
EOF
}

@test "the summary counts passed, failed and skipped, and names each failing test with its file" {
    setup_workdir
    write_report "$WORK/report.xml"
    run python3 "$REPO_ROOT/tests/summary.py" "$WORK/report.xml"
    teardown_workdir
    [ "$status" -eq 0 ]
    [ "$output" = "tests: 4 run, 1 passed, 2 failed, 1 skipped
  FAILED a.bats: fails
    (in test file a.bats, line 3)
  FAILED b.bats: errors
    boom" ]
}

@test "reports from several files are summed" {
    setup_workdir
    write_report "$WORK/one.xml"
    write_report "$WORK/two.xml"
    run python3 "$REPO_ROOT/tests/summary.py" "$WORK/one.xml" "$WORK/two.xml"
    teardown_workdir
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | head -n 1)" = "tests: 8 run, 2 passed, 4 failed, 2 skipped" ]
}

@test "a missing report exits 2 with a message" {
    setup_workdir
    run python3 "$REPO_ROOT/tests/summary.py" "$WORK/missing.xml"
    teardown_workdir
    [ "$status" -eq 2 ]
    output_has "cannot read"
}

@test "a report that is not XML exits 2 with a message" {
    setup_workdir
    echo "not xml at all" > "$WORK/broken.xml"
    run python3 "$REPO_ROOT/tests/summary.py" "$WORK/broken.xml"
    teardown_workdir
    [ "$status" -eq 2 ]
    output_has "cannot read"
}

@test "run.sh prints the summary and keeps bats' exit status (failing suite: 1)" {
    setup_workdir
    cat > "$WORK/mixed.bats" << 'EOF'
@test "passes" { true; }
@test "fails" { false; }
EOF
    run "$REPO_ROOT/tests/run.sh" "$WORK/mixed.bats"
    teardown_workdir
    [ "$status" -eq 1 ]
    output_has "tests: 2 run, 1 passed, 1 failed, 0 skipped"
    output_has "FAILED mixed.bats: fails"
}

@test "run.sh exits 0 and reports no failures when the suite passes" {
    setup_workdir
    cat > "$WORK/green.bats" << 'EOF'
@test "passes" { true; }
EOF
    run "$REPO_ROOT/tests/run.sh" "$WORK/green.bats"
    teardown_workdir
    [ "$status" -eq 0 ]
    output_has "tests: 1 run, 1 passed, 0 failed, 0 skipped"
    printf '%s\n' "$output" | not_grep -F FAILED
}

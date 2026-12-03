#!/usr/bin/env python3
"""Summarise JUnit XML test reports: counts, and the failing tests with their file.

Usage: python3 summary.py <report.xml>...
Written for `bats --report-formatter junit` (classname = test file); pytest's `--junitxml` uses the
same format. Standard library only.
Exit status: 0 summary printed; 2 a report is missing or unreadable (the caller decides what that means).
"""
import sys
import xml.etree.ElementTree as ET
from collections import Counter


def outcomes(path):
    """Yield (classname, name, outcome, message) per testcase; outcome is passed, failed or skipped."""
    for case in ET.parse(path).getroot().iter("testcase"):
        node = case.find("failure")
        if node is None:
            node = case.find("error")
        if node is not None:
            lines = [line.strip() for line in (node.text or "").splitlines() if line.strip()]
            message = lines[0] if lines else (node.get("message") or "")
            outcome = "failed"
        elif case.find("skipped") is not None:
            outcome, message = "skipped", ""
        else:
            outcome, message = "passed", ""
        yield case.get("classname") or "", case.get("name") or "", outcome, message


def main(paths):
    if not paths:
        print("usage: summary.py <report.xml>...", file=sys.stderr)
        return 2
    results = []
    for path in paths:
        try:
            results.extend(outcomes(path))
        except (OSError, ET.ParseError) as error:
            print(f"summary: cannot read {path}: {error}", file=sys.stderr)
            return 2
    counts = Counter(outcome for _, _, outcome, _ in results)
    print(f"tests: {len(results)} run, {counts['passed']} passed, "
          f"{counts['failed']} failed, {counts['skipped']} skipped")
    for classname, name, outcome, message in results:
        if outcome == "failed":
            print(f"  FAILED {classname}: {name}")
            if message:
                print(f"    {message}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

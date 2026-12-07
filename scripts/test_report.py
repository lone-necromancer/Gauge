#!/usr/bin/env python3
"""Turns `swift test` console output into a markdown report.

Usage: scripts/test_report.py build/test.log [--status success|failure] [--run-url URL] [--sha SHA] > report.md

Parses XCTest lines such as
  Test Case '-[GaugeTests.FormatTests testPercent]' passed (0.001 seconds).
  /path/File.swift:12: error: -[GaugeTests.FormatTests testPercent] : XCTAssertEqual failed: ("1") is not equal to ("2")
and prints totals, a per-suite breakdown, failures with their messages and the slowest tests.
"""
import argparse
import re
import sys
from collections import OrderedDict

MARKER = "<!-- gauge-test-report -->"

CASE = re.compile(r"Test Case '-\[(?P<module>[\w.]+)\.(?P<suite>\w+) (?P<test>\w+)\]' (?P<result>passed|failed|skipped) \((?P<time>[\d.]+) seconds\)")
FAILURE = re.compile(r"^(?P<location>[^:\s][^:]*:\d+): error: -\[(?P<module>[\w.]+)\.(?P<suite>\w+) (?P<test>\w+)\] : (?P<message>.*)$")
BUILD_ERROR = re.compile(r"^(?P<location>/[^:]+:\d+:\d+): error: (?P<message>.*)$")


def parse(text):
    tests = OrderedDict()
    failures = {}
    build_errors = []
    for line in text.splitlines():
        line = line.rstrip()
        match = CASE.search(line)
        if match:
            key = (match["suite"], match["test"])
            tests[key] = (match["result"], float(match["time"]))
            continue
        match = FAILURE.match(line)
        if match:
            key = (match["suite"], match["test"])
            location = match["location"].split("/Tests/", 1)[-1]
            failures.setdefault(key, []).append((location, match["message"].strip()))
            continue
        match = BUILD_ERROR.match(line)
        if match and ("/Tests/" in line or "/Sources/" in line):
            build_errors.append(match["location"].split("/Gauge/", 1)[-1] + ": " + match["message"])
    return tests, failures, build_errors


def escape(text):
    return text.replace("|", "\\|").replace("\n", " ")


def render(tests, failures, build_errors, status, run_url, sha):
    passed = sum(1 for r, _ in tests.values() if r == "passed")
    failed = sum(1 for r, _ in tests.values() if r == "failed")
    skipped = sum(1 for r, _ in tests.values() if r == "skipped")
    total_time = sum(t for _, t in tests.values())
    ok = failed == 0 and not build_errors and status != "failure" and tests

    lines = [MARKER]
    if ok:
        lines.append(f"## ✅ Unit tests passed: {passed}/{len(tests)}")
    elif not tests:
        lines.append("## ❌ Unit tests didn't run")
    else:
        lines.append(f"## ❌ Unit tests failed: {failed} of {len(tests)}")

    meta = [f"**{passed}** passed", f"**{failed}** failed"]
    if skipped:
        meta.append(f"**{skipped}** skipped")
    meta.append(f"{total_time:.2f}s")
    if sha:
        meta.append(f"commit `{sha[:7]}`")
    if run_url:
        meta.append(f"[run log]({run_url})")
    lines.append(" · ".join(meta))
    lines.append("")

    if build_errors:
        lines.append("### Build errors")
        lines.append("```")
        lines.extend(build_errors[:20])
        lines.append("```")
        lines.append("")

    if failures or failed:
        lines.append("### Failures")
        lines.append("| Test | Where | Message |")
        lines.append("|---|---|---|")
        for (suite, test), (result, _) in tests.items():
            if result != "failed":
                continue
            for location, message in failures.get((suite, test), [("", "(no message)")]):
                lines.append(f"| `{suite}.{test}` | `{escape(location)}` | {escape(message)[:300]} |")
        lines.append("")

    if tests:
        suites = OrderedDict()
        for (suite, _test), (result, time) in tests.items():
            entry = suites.setdefault(suite, {"passed": 0, "failed": 0, "skipped": 0, "time": 0.0})
            entry[result] += 1
            entry["time"] += time
        lines.append("### By suite")
        lines.append("| Suite | Tests | Passed | Failed | Time |")
        lines.append("|---|---:|---:|---:|---:|")
        for suite, entry in sorted(suites.items(), key=lambda item: (-item[1]["failed"], item[0])):
            icon = "❌" if entry["failed"] else "✅"
            count = entry["passed"] + entry["failed"] + entry["skipped"]
            lines.append(f"| {icon} {suite} | {count} | {entry['passed']} | {entry['failed']} | {entry['time']:.2f}s |")
        lines.append("")

        slowest = sorted(tests.items(), key=lambda item: -item[1][1])[:5]
        lines.append("<details><summary>Slowest tests</summary>")
        lines.append("")
        lines.append("| Test | Time |")
        lines.append("|---|---:|")
        for (suite, test), (_result, time) in slowest:
            lines.append(f"| `{suite}.{test}` | {time:.3f}s |")
        lines.append("")
        lines.append("</details>")
        lines.append("")

        lines.append("<details><summary>All tests</summary>")
        lines.append("")
        for (suite, test), (result, time) in tests.items():
            icon = {"passed": "✅", "failed": "❌", "skipped": "⏭️"}[result]
            lines.append(f"- {icon} `{suite}.{test}` ({time:.3f}s)")
        lines.append("")
        lines.append("</details>")

    return "\n".join(lines) + "\n", bool(ok)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("log")
    parser.add_argument("--status", default="")
    parser.add_argument("--run-url", default="")
    parser.add_argument("--sha", default="")
    args = parser.parse_args()
    with open(args.log, encoding="utf-8", errors="replace") as handle:
        text = handle.read()
    tests, failures, build_errors = parse(text)
    report, _ok = render(tests, failures, build_errors, args.status, args.run_url, args.sha)
    sys.stdout.write(report)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Quiet, parallel SwiftPM test runner for Oxys.

Modes:
  fast   Skip *CorpusTests and *StressTests suites (Tier 0 / Tier 1).
  full   Run every Swift Testing test across packages (Tier 3).
  corpus Run only *CorpusTests and *StressTests suites sequentially (Tier 2).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import os
import pathlib
import re
import subprocess
import sys
import time
from dataclasses import dataclass

ROOT = pathlib.Path(__file__).resolve().parent.parent
PACKAGES_DIR = ROOT / "Packages"
LOG_DIR = ROOT / "build" / "test-logs"

RE_SUITE_TAGGED = re.compile(r"@Suite\b[^\n]*\b\w*(?:CorpusTests|StressTests)\b")
RE_TEST_COUNT = re.compile(r"Test run with (\d+) tests?")
RE_DIAGNOSTIC = re.compile(
    r"(?:\berror:|\bwarning:|✘|Issue recorded|Expectation failed|recorded an issue|failed after|timed out|Fatal error|SIGKILL|SIGSEGV|SIGABRT)",
    re.IGNORECASE,
)

DEFAULT_JOBS = {"fast": 4, "full": 4, "corpus": 1}
DEFAULT_TIMEOUT = {"fast": 60, "full": 120, "corpus": 180}


@dataclass(frozen=True)
class PackageResult:
    name: str
    returncode: int
    tests: int
    duration: float
    output: str
    timed_out: bool = False
    log_path: pathlib.Path | None = None


def discover_packages() -> dict[str, pathlib.Path]:
    result: dict[str, pathlib.Path] = {}
    if not PACKAGES_DIR.is_dir():
        return result
    for manifest in sorted(PACKAGES_DIR.glob("*/Package.swift")):
        result[manifest.parent.name] = manifest.parent
    return result


def has_corpus_or_stress_suite(pkg_dir: pathlib.Path) -> bool:
    tests_dir = pkg_dir / "Tests"
    if not tests_dir.is_dir():
        return False
    for swift_file in tests_dir.rglob("*.swift"):
        try:
            text = swift_file.read_text(encoding="utf-8")
        except OSError:
            continue
        if RE_SUITE_TAGGED.search(text):
            return True
    return False


def parse_test_count(output: str) -> int:
    counts = [int(m.group(1)) for m in RE_TEST_COUNT.finditer(output)]
    return sum(counts)


def extract_failure_lines(output: str, max_lines: int = 60) -> list[str]:
    raw_lines = output.splitlines()
    keep: set[int] = set()
    for idx, line in enumerate(raw_lines):
        if RE_DIAGNOSTIC.search(line):
            start = max(0, idx - 1)
            end = min(len(raw_lines), idx + 4)
            for j in range(start, end):
                keep.add(j)
    if not keep:
        return raw_lines[-min(25, len(raw_lines)) :]
    selected = [raw_lines[i] for i in sorted(keep)]
    if len(selected) > max_lines:
        return selected[:max_lines] + [f"... ({len(selected) - max_lines} more failure lines truncated)"]
    return selected


def run_package(
    name: str,
    pkg_dir: pathlib.Path,
    mode: str,
    extra_filter: str | None,
    timeout: int,
) -> PackageResult:
    cmd = ["swift", "test", "-Xswiftc", "-warnings-as-errors", "--disable-xctest"]
    if mode == "fast":
        cmd.extend(["--skip", "(CorpusTests|StressTests)"])
    elif mode == "corpus":
        cmd.extend(["--filter", "(CorpusTests|StressTests)"])
    if extra_filter:
        cmd.extend(["--filter", extra_filter])

    t0 = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            cwd=pkg_dir,
            capture_output=True,
            text=True,
            timeout=timeout,
            env=os.environ.copy(),
        )
        duration = time.monotonic() - t0
        output = (proc.stdout or "") + (proc.stderr or "")
        rc = proc.returncode
        timed_out = False
    except subprocess.TimeoutExpired as exc:
        duration = time.monotonic() - t0
        out = exc.stdout if isinstance(exc.stdout, str) else (exc.stdout or b"").decode("utf-8", "replace")
        err = exc.stderr if isinstance(exc.stderr, str) else (exc.stderr or b"").decode("utf-8", "replace")
        output = out + err
        rc = 124
        timed_out = True

    log_path: pathlib.Path | None = None
    if rc != 0:
        LOG_DIR.mkdir(parents=True, exist_ok=True)
        log_path = LOG_DIR / f"{name}.log"
        log_path.write_text(output, encoding="utf-8")

    return PackageResult(
        name=name,
        returncode=rc,
        tests=parse_test_count(output),
        duration=duration,
        output=output,
        timed_out=timed_out,
        log_path=log_path,
    )


def normalize_pkg_arg(raw: str) -> str:
    value = raw.strip().rstrip("/")
    if value.startswith("Packages/"):
        value = value[len("Packages/") :]
    return value


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Quiet parallel SwiftPM test runner for Oxys.")
    parser.add_argument("--mode", choices=("fast", "full", "corpus"), default="full")
    parser.add_argument("--pkg", action="append", default=[], help="Package name (repeatable or comma-separated).")
    parser.add_argument("--filter", dest="extra_filter", default=None, help="Additional swift test --filter regex.")
    parser.add_argument("--jobs", type=int, default=None, help="Max concurrent package test runs.")
    parser.add_argument("--timeout", type=int, default=None, help="Per-package timeout in seconds.")
    parser.add_argument("--verbose", action="store_true", help="Print full raw swift test output.")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    all_pkgs = discover_packages()
    if not all_pkgs:
        print("run-tests: ERROR no packages found under Packages/", file=sys.stderr)
        return 2

    selected_names: list[str]
    if args.pkg:
        requested: list[str] = []
        for item in args.pkg:
            for part in item.split(","):
                name = normalize_pkg_arg(part)
                if not name:
                    continue
                if name not in all_pkgs:
                    print(
                        f"run-tests: ERROR unknown package '{name}' (available: {', '.join(sorted(all_pkgs))})",
                        file=sys.stderr,
                    )
                    return 2
                if name not in requested:
                    requested.append(name)
        if not requested:
            print("run-tests: ERROR --pkg requires a package name", file=sys.stderr)
            return 2
        selected_names = sorted(requested)
    else:
        selected_names = sorted(all_pkgs)

    if args.mode == "corpus":
        selected_names = [n for n in selected_names if has_corpus_or_stress_suite(all_pkgs[n])]
        if not selected_names:
            print("test-corpus: FAIL (no CorpusTests/StressTests suites matched)", file=sys.stderr)
            return 1

    jobs = args.jobs if args.jobs is not None else (1 if len(selected_names) == 1 else DEFAULT_JOBS[args.mode])
    jobs = max(1, min(jobs, len(selected_names)))
    timeout = args.timeout if args.timeout is not None else DEFAULT_TIMEOUT[args.mode]

    t_start = time.monotonic()
    results_by_name: dict[str, PackageResult] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
        futures = {
            pool.submit(run_package, name, all_pkgs[name], args.mode, args.extra_filter, timeout): name
            for name in selected_names
        }
        for future in concurrent.futures.as_completed(futures):
            res = future.result()
            results_by_name[res.name] = res

    wall = time.monotonic() - t_start
    total_tests = 0
    failed = 0
    max_name = max(len(n) for n in selected_names)

    for name in selected_names:
        res = results_by_name[name]
        total_tests += res.tests
        if args.verbose:
            print(f"=== {name} (rc={res.returncode}, {res.tests} tests, {res.duration:.1f}s) ===")
            if res.output:
                print(res.output, end="" if res.output.endswith("\n") else "\n")
        if res.returncode == 0:
            if not args.verbose:
                print(f"PASS {name:<{max_name}}  {res.tests:4d} tests  {res.duration:4.1f}s")
        else:
            failed += 1
            reason = "TIMEOUT" if res.timed_out else f"rc={res.returncode}"
            rel_log = res.log_path.relative_to(ROOT).as_posix() if res.log_path else "(no log)"
            print(f"FAIL {name:<{max_name}}  ({reason}, {res.duration:4.1f}s) -> {rel_log}")
            if not args.verbose:
                for line in extract_failure_lines(res.output):
                    print(f"  {line}")

    if args.mode == "corpus" and failed == 0 and total_tests == 0 and (ROOT / "TestData").is_dir():
        print(f"test-corpus: FAIL (0 tests executed with TestData/ present, {wall:.1f}s)", file=sys.stderr)
        return 1

    status = "PASS" if failed == 0 else f"FAIL ({failed} failed)"
    print(f"test-{args.mode}: {status} ({len(selected_names)} packages, {total_tests} tests, {wall:.1f}s)")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

#!/usr/bin/env python3
"""Verify Oxys architectural boundaries, safety escapes, and Swift strictness rules."""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

APPKIT_ALLOWLIST = {
    "Packages/Canvas/Sources/Canvas/LoupeView.swift",
    "Packages/Commands/Sources/Commands/KeyLayout.swift",
}

RE_IMPORT_SWIFTUI = re.compile(r"^\s*import\s+SwiftUI\b")
RE_IMPORT_APPKIT = re.compile(r"^\s*import\s+AppKit\b")
RE_OXYS_ENV = re.compile(r"\bOXYS_")
RE_FORCE_OP = re.compile(r"(?:\btry!|\bas!)")
RE_CONCURRENCY_ESCAPE = re.compile(r"@unchecked\s+Sendable|nonisolated\(unsafe\)")
RE_SAFETY_COMMENT = re.compile(r"//\s*SAFETY:")


def iter_production_swift_files() -> list[tuple[pathlib.Path, str, bool]]:
    """Return (absolute_path, relative_posix_path, is_package_file) for production Swift files."""
    files: list[tuple[pathlib.Path, str, bool]] = []

    packages_dir = ROOT / "Packages"
    if packages_dir.is_dir():
        for path in sorted(packages_dir.rglob("*.swift")):
            rel = path.relative_to(ROOT).as_posix()
            parts = path.relative_to(packages_dir).parts
            if ".build" in parts or "Tests" in parts or path.name == "Package.swift":
                continue
            files.append((path, rel, True))

    app_dir = ROOT / "App" / "Oxys"
    if app_dir.is_dir():
        for path in sorted(app_dir.rglob("*.swift")):
            rel = path.relative_to(ROOT).as_posix()
            files.append((path, rel, False))

    return files


def strip_comments_and_strings(text: str) -> tuple[list[str], list[str]]:
    """Return (code_only_lines, code_without_strings_lines), preserving 1-to-1 line count."""
    raw_lines = text.splitlines()
    code_lines: list[str] = []
    no_string_lines: list[str] = []

    block_depth = 0
    for line in raw_lines:
        i = 0
        n = len(line)
        code_chars: list[str] = []
        nostr_chars: list[str] = []
        in_string = False

        while i < n:
            ch = line[i]
            nxt = line[i + 1] if i + 1 < n else ""

            if block_depth > 0:
                if ch == "/" and nxt == "*":
                    block_depth += 1
                    i += 2
                    continue
                if ch == "*" and nxt == "/":
                    block_depth -= 1
                    i += 2
                    continue
                i += 1
                continue

            if in_string:
                code_chars.append(ch)
                if ch == "\\" and i + 1 < n:
                    code_chars.append(line[i + 1])
                    i += 2
                    continue
                if ch == '"':
                    in_string = False
                    nostr_chars.append('"')
                i += 1
                continue

            if ch == "/" and nxt == "/":
                break
            if ch == "/" and nxt == "*":
                block_depth += 1
                i += 2
                continue
            if ch == '"':
                in_string = True
                code_chars.append(ch)
                nostr_chars.append(ch)
                i += 1
                continue

            code_chars.append(ch)
            nostr_chars.append(ch)
            i += 1

        code_lines.append("".join(code_chars))
        no_string_lines.append("".join(nostr_chars))

    return code_lines, no_string_lines


def has_safety_comment(raw_lines: list[str], index: int) -> bool:
    """Return True if raw_lines[index] or up to 3 preceding lines contain a SAFETY comment."""
    start = max(0, index - 3)
    for j in range(start, index + 1):
        if RE_SAFETY_COMMENT.search(raw_lines[j]):
            return True
    return False


def check_file(path: pathlib.Path, rel: str, is_package: bool) -> list[str]:
    text = path.read_text(encoding="utf-8")
    raw_lines = text.splitlines()
    code_lines, no_string_lines = strip_comments_and_strings(text)
    violations: list[str] = []

    for idx, (code_line, nostr_line) in enumerate(zip(code_lines, no_string_lines)):
        lineno = idx + 1

        if is_package:
            if RE_IMPORT_SWIFTUI.search(code_line):
                violations.append(f"{rel}:{lineno}: import SwiftUI is forbidden in Packages/")
            if RE_IMPORT_APPKIT.search(code_line) and rel not in APPKIT_ALLOWLIST:
                violations.append(f"{rel}:{lineno}: import AppKit is not allowlisted in Packages/")
            if RE_OXYS_ENV.search(code_line):
                violations.append(f"{rel}:{lineno}: OXYS_ reference is forbidden in Packages/")

        if RE_FORCE_OP.search(nostr_line):
            violations.append(f"{rel}:{lineno}: try! and as! are forbidden in production targets")

        if RE_CONCURRENCY_ESCAPE.search(nostr_line):
            if not has_safety_comment(raw_lines, idx):
                violations.append(
                    f"{rel}:{lineno}: @unchecked Sendable / nonisolated(unsafe) requires a // SAFETY: comment"
                )

    return violations


def main() -> int:
    files = iter_production_swift_files()
    all_violations: list[str] = []

    for path, rel, is_package in files:
        all_violations.extend(check_file(path, rel, is_package))

    if all_violations:
        for v in all_violations:
            print(v, file=sys.stderr)
        print(f"check-boundaries: FAILED ({len(all_violations)} violation(s) in {len(files)} files)", file=sys.stderr)
        return 1

    print(f"check-boundaries: OK ({len(files)} files checked)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

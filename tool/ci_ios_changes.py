#!/usr/bin/env python3
"""Determine whether a CI run must execute iOS release build and simulator smoke.

Used by `.github/workflows/ci.yml` (`changes` job). Design principles:
- Fail closed on unexpected git errors (non-zero exit).
- Always build iOS for non-PR events (`push` to main, `workflow_dispatch`, etc.).
- Always build iOS when a PR touches iOS host files, native C/Rust packages,
  dependencies, CI/smoke scripts, core cold-start composition root
  (`lib/main.dart` and `lib/app_*.dart` other than `app_background_sync.dart` /
  `app_anime_*.dart`), non-OHOS `lib/device/*.dart`, or `lib/theme/native_glass.dart`.
- For other `lib/**/*.dart` files, scan only added/removed diff lines (`-U0`)
  rather than whole files, and ignore `superxd/*` (plus `flutter/nativevsync`)
  channel literals proven to exist only in `ohos/entry/src/main` or
  `android/app/src/main` while absent from `ios/`.
"""

from __future__ import annotations

import argparse
import os
import pathlib
import re
import subprocess

ALWAYS_TRIGGER_PATTERNS = (
    re.compile(r"^ios/"),
    re.compile(r"^packages/superxd_qjs/"),
    re.compile(r"^packages/superxd_manga_native/"),
    re.compile(r"^pubspec\.(yaml|lock)$"),
    re.compile(r"^\.github/workflows/ci\.yml$"),
    re.compile(r"^tool/ios_engine_smoke\.dart$"),
    re.compile(r"^tool/ci_ios_changes\.py$"),
    re.compile(r"^lib/theme/native_glass\.dart$"),
    re.compile(r"^lib/main\.dart$"),
)

APP_ROOT_DART_RE = re.compile(r"^lib/app_[a-z_]+\.dart$")
DIFF_SCANNED_APP_FILES = frozenset({"lib/app_background_sync.dart"})
DIFF_SCANNED_APP_PREFIXES = ("lib/app_anime_",)

DEVICE_DART_RE = re.compile(r"^lib/device/.+\.dart$")
OHOS_BASENAME_RE = re.compile(r"(^|_)ohos(_|\.)")

IOS_DIRECT_RE = re.compile(
    r"\b(?:Platform\.isIOS|TargetPlatform\.iOS|UiKitView|UiKitViewSurface|AppKitView|campusIos|campusSystemTabBar)\b"
)
CHANNEL_TYPE_RE = re.compile(
    r"\b(?:MethodChannel|EventChannel|BasicMessageChannel|OptionalMethodChannel)\b"
)
CHANNEL_CTOR_RE = re.compile(
    r"\b(?:MethodChannel|EventChannel|BasicMessageChannel|OptionalMethodChannel)\s*\(\s*['\"]([^'\"]+)['\"]"
)
# Only classify our own `superxd/*` channels (plus OHOS-specific `flutter/nativevsync`)
# into host channel sets; standard `flutter/*` engine channels stay conservatively
# unclassified so editing them always triggers iOS.
APP_CHANNEL_LITERAL_RE = re.compile(
    r"['\"]((?:superxd/[a-zA-Z0-9_.-]+)|flutter/nativevsync)['\"]"
)


def _scan_channel_literals(
    root: pathlib.Path,
    subdir: str,
    suffixes: set[str],
    *,
    exclude_dirs: set[str] = frozenset(),
) -> set[str]:
    found: set[str] = set()
    base = root / subdir
    if not base.is_dir():
        return found
    for path in base.rglob("*"):
        if not path.is_file() or path.suffix not in suffixes:
            continue
        if exclude_dirs and any(part in exclude_dirs for part in path.relative_to(base).parts):
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        found.update(APP_CHANNEL_LITERAL_RE.findall(text))
    return found


def _collect_channel_sets(repo: pathlib.Path) -> tuple[set[str], set[str]]:
    ios_channels = _scan_channel_literals(
        repo, "ios", {".swift", ".m", ".mm", ".h"}, exclude_dirs={"RunnerTests"}
    )
    ohos_channels = _scan_channel_literals(
        repo, "ohos/entry/src/main", {".ets", ".ts", ".cpp", ".c", ".h"}
    )
    android_channels = _scan_channel_literals(
        repo, "android/app/src/main", {".kt", ".java"}
    )
    non_ios_only = (ohos_channels | android_channels) - ios_channels
    return ios_channels, non_ios_only


def _git_bytes(repo: pathlib.Path, args: list[str]) -> bytes:
    proc = subprocess.run(
        ["git", *args],
        cwd=repo,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"git {' '.join(args)} failed (exit {proc.returncode}): {err}")
    return proc.stdout


def _is_always_trigger_path(rel_path: str) -> bool:
    if any(p.match(rel_path) for p in ALWAYS_TRIGGER_PATTERNS):
        return True
    if APP_ROOT_DART_RE.match(rel_path):
        if rel_path not in DIFF_SCANNED_APP_FILES and not rel_path.startswith(
            DIFF_SCANNED_APP_PREFIXES
        ):
            return True
    if DEVICE_DART_RE.match(rel_path):
        basename = pathlib.PurePosixPath(rel_path).name
        if not OHOS_BASENAME_RE.search(basename):
            return True
    return False


def _line_triggers_ios(line: str, ios_channels: set[str], non_ios_only: set[str]) -> str | None:
    stripped = line.lstrip()
    if not stripped or stripped.startswith("//"):
        return None
    if IOS_DIRECT_RE.search(line):
        return "iOS platform/UI reference"
    for lit in APP_CHANNEL_LITERAL_RE.findall(line):
        if lit in ios_channels:
            return f"iOS channel literal ({lit})"
    ch_types = CHANNEL_TYPE_RE.findall(line)
    if not ch_types:
        return None
    ctor_literals = CHANNEL_CTOR_RE.findall(line)
    if len(ctor_literals) < len(ch_types):
        return "dynamic or multi-line platform channel"
    for lit in ctor_literals:
        if lit in ios_channels:
            return f"iOS channel ({lit})"
        if not (lit.startswith("superxd/ohos_") or lit in non_ios_only):
            return f"unclassified channel ({lit})"
    return None


def detect_ios_needed(
    repo: pathlib.Path,
    event: str,
    base: str | None,
    head: str = "HEAD",
) -> tuple[bool, str]:
    if event != "pull_request":
        return True, f"non-PR event ({event})"
    if not base:
        raise ValueError("--base is required when --event=pull_request")

    raw_names = _git_bytes(
        repo,
        ["diff", "--name-only", "-z", "--no-renames", f"{base}...{head}"],
    )
    changed_files = [
        item.decode("utf-8", errors="surrogateescape")
        for item in raw_names.split(b"\0")
        if item
    ]

    for rel_path in changed_files:
        if _is_always_trigger_path(rel_path):
            return True, f"path:{rel_path}"

    dart_files = [f for f in changed_files if f.startswith("lib/") and f.endswith(".dart")]
    if not dart_files:
        return False, "no iOS-related paths or lib/*.dart changes"

    ios_channels, non_ios_only = _collect_channel_sets(repo)

    for rel_path in dart_files:
        raw_diff = _git_bytes(
            repo,
            [
                "diff",
                "--unified=0",
                "--no-renames",
                "--no-color",
                f"{base}...{head}",
                "--",
                rel_path,
            ],
        )
        text = raw_diff.decode("utf-8", errors="replace")
        for raw_line in text.splitlines():
            if raw_line.startswith("+++") or raw_line.startswith("---"):
                continue
            if not (raw_line.startswith("+") or raw_line.startswith("-")):
                continue
            reason = _line_triggers_ios(raw_line[1:], ios_channels, non_ios_only)
            if reason is not None:
                return True, f"diff:{rel_path} ({reason})"

    return False, "no iOS-related diff lines"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Detect whether CI needs iOS build & smoke.")
    parser.add_argument("--repo", default=".", help="Path to git repository root.")
    parser.add_argument("--event", default=os.environ.get("EVENT", "pull_request"))
    parser.add_argument("--base", default=os.environ.get("BASE", ""))
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--github-output", default=os.environ.get("GITHUB_OUTPUT", ""))
    args = parser.parse_args(argv)

    needed, reason = detect_ios_needed(
        pathlib.Path(args.repo).resolve(),
        event=args.event,
        base=args.base,
        head=args.head,
    )
    val = "true" if needed else "false"
    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as out:
            out.write(f"ios={val}\n")
    print(f"iOS 构建：{val}（{reason}）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

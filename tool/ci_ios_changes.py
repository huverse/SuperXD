#!/usr/bin/env python3
"""Determine whether a CI run must execute iOS release build and simulator smoke.

Used by `.github/workflows/ci.yml` (`changes` job). Design principles:
- Fail closed on invalid refs or unexpected git/IO errors (non-zero exit).
- Always build iOS for non-PR events (`push` to main, `workflow_dispatch`, etc.).
- Always build iOS when a PR touches iOS host files, native C/Rust packages,
  dependencies, CI/smoke scripts, `lib/domain/campus_platform.dart`, core
  cold-start composition root (`lib/main.dart` and `lib/app_*.dart` other than
  `app_background_sync.dart` / `app_anime_*.dart`), non-OHOS `lib/device/*.dart`,
  or `lib/theme/native_glass.dart`.
- For other `lib/**/*.dart` files, inspect changed diff lines (`-U0`) against
  parsed file-level Dart channel declarations and invocations at BOTH base and
  head commits:
  - Direct iOS platform/UI predicates always trigger `ios=true`.
  - Channel constructors and channel invocations (`invokeMethod`,
    `invokeMapMethod`, `invokeListMethod`, `setMethodCallHandler`,
    `receiveBroadcastStream`, `setMessageHandler`, and `send` on bound channel
    symbols) trigger `ios=true` unless every resolved channel is a single
    static literal verified in `ohos/entry/src/main` or `android/app/src/main`
    and absent from `ios/`.
  - Dynamic, interpolated, concatenated, multi-line unclassified, or standard
    `flutter/*` engine channels conservatively trigger `ios=true`.
"""

from __future__ import annotations

import argparse
import dataclasses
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
    re.compile(r"^lib/domain/campus_platform\.dart$"),
    re.compile(r"^lib/main\.dart$"),
)

APP_ROOT_DART_RE = re.compile(r"^lib/app_[^/]+\.dart$")
DIFF_SCANNED_APP_FILES = frozenset({"lib/app_background_sync.dart"})
DIFF_SCANNED_APP_PREFIXES = ("lib/app_anime_",)

DEVICE_DART_RE = re.compile(r"^lib/device/.+\.dart$")
OHOS_ONLY_DEVICE_FILES = frozenset({"lib/device/anime_ohos_media.dart"})
OHOS_ONLY_DEVICE_RE = re.compile(r"^lib/device/ohos_[^/]+\.dart$")

IOS_DIRECT_RE = re.compile(
    r"\b(?:"
    r"Platform\.isIOS|"
    r"Platform\.operatingSystem|"
    r"TargetPlatform\.iOS|"
    r"CampusOs\.ios|"
    r"campusIsIos|"
    r"campusIos|"
    r"campusSystemTabBar|"
    r"campusUsesInProcessDownload|"
    r"campusSupportsInAppPackageInstall|"
    r"UiKitView|"
    r"UiKitViewSurface|"
    r"AppKitView"
    r")\b"
)

CHANNEL_TYPES = frozenset(
    {
        "MethodChannel",
        "EventChannel",
        "BasicMessageChannel",
        "OptionalMethodChannel",
    }
)
CHANNEL_METHODS = frozenset(
    {
        "invokeMethod",
        "invokeMapMethod",
        "invokeListMethod",
        "setMethodCallHandler",
        "receiveBroadcastStream",
        "setMessageHandler",
    }
)
CHANNEL_TYPE_RE = re.compile(r"\b(?:" + "|".join(sorted(CHANNEL_TYPES)) + r")\b")
APP_CHANNEL_LITERAL_RE = re.compile(
    r"['\"](superxd/[a-zA-Z0-9_.-]+(?:/[a-zA-Z0-9_.-]+)*)['\"]"
)
HUNK_HEADER_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
IDENT_RE = re.compile(r"[A-Za-z_$][A-Za-z0-9_$]*")
PURE_SINGLE_STRING_RE = re.compile(
    r"""^(?P<raw>r?)(?P<quote>'''|\"\"\"|'|\")(?P<body>.*)(?P=quote)$""",
    re.DOTALL,
)


@dataclasses.dataclass(frozen=True)
class _Token:
    kind: str  # 'IDENT', 'STRING', 'PUNCT', 'OTHER'
    text: str
    start_line: int
    end_line: int


@dataclasses.dataclass(frozen=True)
class _ChannelSpan:
    start_line: int
    end_line: int
    channels: frozenset[str | None]  # None means dynamic / unclassified
    label: str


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


def _resolve_commit(repo: pathlib.Path, ref: str, label: str) -> str:
    cleaned = ref.strip()
    if not cleaned:
        raise ValueError(f"--{label} must be a non-empty git revision in pull_request mode")
    if cleaned.startswith("-"):
        raise ValueError(f"--{label} must not start with '-': {cleaned!r}")
    out = _git_bytes(repo, ["rev-parse", "--verify", "--quiet", f"{cleaned}^{{commit}}"])
    sha = out.decode("ascii").strip()
    if not sha:
        raise ValueError(f"--{label} did not resolve to a commit: {cleaned!r}")
    return sha


def _git_show_text(repo: pathlib.Path, sha: str, rel_path: str) -> str | None:
    proc = subprocess.run(
        ["git", "show", f"{sha}:{rel_path}"],
        cwd=repo,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if proc.returncode != 0:
        # File may not exist in base (newly added) or in head (deleted).
        # Verify whether the path actually exists in that commit's tree so real git errors fail closed.
        tree_check = subprocess.run(
            ["git", "ls-tree", "-z", sha, "--", rel_path],
            cwd=repo,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        if tree_check.returncode != 0:
            err = tree_check.stderr.decode("utf-8", errors="replace").strip()
            raise RuntimeError(f"git ls-tree failed for {sha}:{rel_path}: {err}")
        if not tree_check.stdout:
            return None
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"git show {sha}:{rel_path} failed: {err}")
    return proc.stdout.decode("utf-8", errors="replace")


def _scan_host_channels_at_commit(
    repo: pathlib.Path,
    sha: str,
    subdir: str,
    suffixes: set[str],
    *,
    exclude_dirs: set[str] = frozenset(),
) -> set[str]:
    found: set[str] = set()
    raw = _git_bytes(repo, ["ls-tree", "-r", "-z", "--name-only", sha, "--", subdir])
    rel_paths = [p.decode("utf-8", errors="surrogateescape") for p in raw.split(b"\0") if p]
    for rel_path in rel_paths:
        pure = pathlib.PurePosixPath(rel_path)
        if pure.suffix not in suffixes:
            continue
        if exclude_dirs and any(part in exclude_dirs for part in pure.parts):
            continue
        text = _git_show_text(repo, sha, rel_path)
        if text is None:
            raise RuntimeError(f"Listed host file could not be read: {sha}:{rel_path}")
        found.update(APP_CHANNEL_LITERAL_RE.findall(text))
    return found


def _collect_channel_sets(repo: pathlib.Path, head_sha: str) -> tuple[set[str], set[str]]:
    ios_channels = _scan_host_channels_at_commit(
        repo, head_sha, "ios", {".swift", ".m", ".mm", ".h"}, exclude_dirs={"RunnerTests"}
    )
    ohos_channels = _scan_host_channels_at_commit(
        repo, head_sha, "ohos/entry/src/main", {".ets", ".ts", ".cpp", ".c", ".h"}
    )
    android_channels = _scan_host_channels_at_commit(
        repo, head_sha, "android/app/src/main", {".kt", ".java"}
    )
    non_ios_only = (ohos_channels | android_channels) - ios_channels
    return ios_channels, non_ios_only


def _is_always_trigger_path(rel_path: str) -> bool:
    if any(p.match(rel_path) for p in ALWAYS_TRIGGER_PATTERNS):
        return True
    if APP_ROOT_DART_RE.match(rel_path):
        if rel_path not in DIFF_SCANNED_APP_FILES and not rel_path.startswith(
            DIFF_SCANNED_APP_PREFIXES
        ):
            return True
    if DEVICE_DART_RE.match(rel_path):
        if rel_path not in OHOS_ONLY_DEVICE_FILES and not OHOS_ONLY_DEVICE_RE.match(rel_path):
            return True
    return False


def _tokenize_dart(source: str) -> tuple[list[_Token], dict[int, str], bool]:
    """Lex Dart source into tokens while preserving exact 1-based line numbers.

    Properly handles Dart string interpolation `${...}` containing nested strings
    and braces (e.g. `RegExp(r'[\\/:*?"<>|\\s]+')`), and returns `(tokens,
    code_lines, had_unterminated)` so malformed/unterminated literals fail safe.
    """
    tokens: list[_Token] = []
    code_chars: list[str] = []
    n = len(source)
    i = 0
    line = 1
    had_unterminated = False

    def scan_string(start_pos: int) -> None:
        nonlocal i, line, had_unterminated
        is_raw = source[start_pos] == "r"
        quote_pos = start_pos + 1 if is_raw else start_pos
        q = source[quote_pos]
        if source[quote_pos : quote_pos + 3] == q * 3:
            delim = q * 3
            j = quote_pos + 3
        else:
            delim = q
            j = quote_pos + 1

        start_line = line
        has_interp = False
        # Preserve raw quote prefix in code_chars for line-level matching; nested
        # interpolation code is also appended to code_chars as it is tokenized.
        code_chars.append(source[start_pos:j])
        i = j

        while i < n:
            if not is_raw and source[i] == "\\":
                if i + 1 < n:
                    if source[i + 1] == "\n":
                        line += 1
                    code_chars.append(source[i : i + 2])
                    i += 2
                    continue
                code_chars.append(source[i])
                i += 1
                break
            if not is_raw and source[i : i + 2] == "${":
                has_interp = True
                code_chars.append("${")
                i += 2
                scan_code(stop_on_rbrace=True)
                if i < n and source[i] == "}":
                    code_chars.append("}")
                    i += 1
                else:
                    had_unterminated = True
                continue
            if source[i : i + len(delim)] == delim:
                code_chars.append(delim)
                i += len(delim)
                literal = source[start_pos:i]
                kind = "INTERP_STRING" if has_interp else "STRING"
                tokens.append(_Token(kind, literal, start_line, line))
                return
            if source[i] == "\n":
                line += 1
            code_chars.append(source[i])
            i += 1

        # Unterminated string literal: emit conservative token and mark failure.
        had_unterminated = True
        tokens.append(_Token("INTERP_STRING", source[start_pos:i], start_line, line))

    def scan_code(*, stop_on_rbrace: bool) -> None:
        nonlocal i, line, had_unterminated
        brace_depth = 0
        while i < n:
            ch = source[i]
            # Line comment
            if ch == "/" and i + 1 < n and source[i + 1] == "/":
                i += 2
                while i < n and source[i] != "\n":
                    i += 1
                continue
            # Block comment (Dart supports nested /* ... */)
            if ch == "/" and i + 1 < n and source[i + 1] == "*":
                depth = 1
                i += 2
                while i < n and depth > 0:
                    if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                        depth += 1
                        i += 2
                    elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                        depth -= 1
                        i += 2
                    else:
                        if source[i] == "\n":
                            line += 1
                            code_chars.append("\n")
                        i += 1
                if depth > 0:
                    had_unterminated = True
                code_chars.append(" ")
                continue
            if ch == "\n":
                line += 1
                code_chars.append("\n")
                i += 1
                continue
            if ch.isspace():
                code_chars.append(ch)
                i += 1
                continue
            # End of `${...}` interpolation expression
            if stop_on_rbrace and ch == "}" and brace_depth == 0:
                return
            # Raw or regular string literal
            if (ch == "r" and i + 1 < n and source[i + 1] in ("'", '"')) or ch in (
                "'",
                '"',
            ):
                scan_string(i)
                continue
            m = IDENT_RE.match(source, i)
            if m:
                txt = m.group(0)
                tokens.append(_Token("IDENT", txt, line, line))
                code_chars.append(txt)
                i = m.end()
                continue
            if source[i : i + 2] in ("?.", "??", "=="):
                op = source[i : i + 2]
                tokens.append(_Token("PUNCT", op, line, line))
                code_chars.append(op)
                i += 2
                continue
            if ch == "{":
                brace_depth += 1
            elif ch == "}":
                brace_depth = max(0, brace_depth - 1)
            tokens.append(_Token("PUNCT", ch, line, line))
            code_chars.append(ch)
            i += 1

    scan_code(stop_on_rbrace=False)
    code_lines: dict[int, str] = {}
    for idx, text in enumerate("".join(code_chars).splitlines(), start=1):
        code_lines[idx] = text
    return tokens, code_lines, had_unterminated


def _extract_static_string(token: _Token) -> str | None:
    if token.kind != "STRING":
        return None
    m = PURE_SINGLE_STRING_RE.match(token.text)
    if not m:
        return None
    raw = bool(m.group("raw"))
    body = m.group("body")
    if not raw:
        # Reject interpolation (unescaped '$') or escape sequences that could hide dynamic/unexpected chars.
        idx = 0
        out: list[str] = []
        while idx < len(body):
            c = body[idx]
            if c == "$":
                return None
            if c == "\\":
                if idx + 1 >= len(body):
                    return None
                nxt = body[idx + 1]
                if nxt in ("'", '"', "\\", "$"):
                    out.append(nxt)
                    idx += 2
                    continue
                # Conservative: reject other escapes (e.g., \u, \x, \n) from static channel exemption.
                return None
            out.append(c)
            idx += 1
        return "".join(out)
    return body


def _find_matching_paren(tokens: list[_Token], open_idx: int) -> int | None:
    depth = 0
    for idx in range(open_idx, len(tokens)):
        t = tokens[idx]
        if t.kind == "PUNCT" and t.text == "(":
            depth += 1
        elif t.kind == "PUNCT" and t.text == ")":
            depth -= 1
            if depth == 0:
                return idx
    return None


def _skip_optional_type_args(tokens: list[_Token], idx: int) -> int:
    if idx >= len(tokens) or tokens[idx].text != "<":
        return idx
    depth = 0
    j = idx
    while j < len(tokens):
        if tokens[j].text == "<":
            depth += 1
        elif tokens[j].text == ">":
            depth -= 1
            if depth == 0:
                return j + 1
        elif tokens[j].text in (";", "{", "}", "("):
            return idx
        j += 1
    return idx


def _parse_channel_ctor(tokens: list[_Token], type_idx: int) -> tuple[int, str | None] | None:
    """If tokens[type_idx] starts a channel constructor call, return (close_paren_idx, static_name_or_None)."""
    if tokens[type_idx].kind != "IDENT" or tokens[type_idx].text not in CHANNEL_TYPES:
        return None
    open_idx = _skip_optional_type_args(tokens, type_idx + 1)
    if open_idx >= len(tokens) or tokens[open_idx].text != "(":
        return None
    close_idx = _find_matching_paren(tokens, open_idx)
    if close_idx is None:
        return len(tokens) - 1, None

    # Extract first top-level argument tokens (before first top-level comma).
    arg_tokens: list[_Token] = []
    depth = 0
    for j in range(open_idx + 1, close_idx):
        tj = tokens[j]
        if tj.kind == "PUNCT" and tj.text in ("(", "[", "{"):
            depth += 1
        elif tj.kind == "PUNCT" and tj.text in (")", "]", "}"):
            depth = max(0, depth - 1)
        elif depth == 0 and tj.kind == "PUNCT" and tj.text == ",":
            break
        arg_tokens.append(tj)

    # Exempt ONLY if first arg is a single static string literal (no adjacent concat, +, interpolation, or var).
    if len(arg_tokens) == 1:
        return close_idx, _extract_static_string(arg_tokens[0])
    return close_idx, None


def _analyze_dart_file(source: str) -> tuple[dict[int, str], list[_ChannelSpan], bool]:
    tokens, code_lines, had_unterminated = _tokenize_dart(source)
    ctor_spans: list[_ChannelSpan] = []
    ctor_by_close: dict[int, str | None] = {}
    symbol_channels: dict[str, set[str | None]] = {}

    # Pass 1: parse all channel constructor calls and record symbol bindings.
    for idx, tok in enumerate(tokens):
        if tok.kind != "IDENT" or tok.text not in CHANNEL_TYPES:
            continue
        parsed = _parse_channel_ctor(tokens, idx)
        if parsed is None:
            continue
        close_idx, ch_name = parsed
        ctor_by_close[close_idx] = ch_name
        ctor_spans.append(
            _ChannelSpan(
                start_line=tok.start_line,
                end_line=tokens[close_idx].end_line,
                channels=frozenset({ch_name}),
                label=f"{tok.text}({ch_name or 'dynamic'})",
            )
        )

        # Look backward for `ident = [const] MethodChannel<T>(...)` or `ident = x ?? [const] MethodChannel<T>(...)`.
        back = idx - 1
        if back >= 0 and tokens[back].kind == "IDENT" and tokens[back].text in ("const", "new"):
            back -= 1
        # Optional `channel ?? const MethodChannel(...)`
        if back >= 0 and tokens[back].text == "??":
            back -= 1
            while back >= 0 and tokens[back].text not in ("=", ";", "{", "}", ","):
                back -= 1
        if back >= 1 and tokens[back].text == "=":
            lhs = tokens[back - 1]
            if lhs.kind == "IDENT":
                symbol_channels.setdefault(lhs.text, set()).add(ch_name)

    # Also mark any parameter/field typed as MethodChannel/BasicMessageChannel<T>/etc. without static binding as unknown (None).
    for idx, tok in enumerate(tokens):
        if tok.kind == "IDENT" and tok.text in CHANNEL_TYPES:
            nxt = _skip_optional_type_args(tokens, idx + 1)
            if nxt < len(tokens) and tokens[nxt].text == "?":
                nxt += 1
            if nxt < len(tokens) and tokens[nxt].kind == "IDENT":
                sym = tokens[nxt].text
                # If followed by `=`, Pass 1 already handled static initializer; otherwise it's an injected/dynamic field/param.
                if nxt + 1 >= len(tokens) or tokens[nxt + 1].text != "=":
                    symbol_channels.setdefault(sym, set()).add(None)

    # Pass 2: parse channel method invocations (`recv.invokeMethod(...)`, `BasicMessageChannel.send(...)`).
    call_spans: list[_ChannelSpan] = []
    for idx, tok in enumerate(tokens):
        if tok.kind != "IDENT":
            continue
        is_chan_method = tok.text in CHANNEL_METHODS
        is_send = tok.text == "send"
        if not (is_chan_method or is_send):
            continue
        if idx < 2 or tokens[idx - 1].text not in (".", "?."):
            continue
        after_name = _skip_optional_type_args(tokens, idx + 1)
        if after_name >= len(tokens) or tokens[after_name].text != "(":
            continue
        close_idx = _find_matching_paren(tokens, after_name)
        end_tok = tokens[close_idx] if close_idx is not None else tokens[-1]

        recv_idx = idx - 2
        if recv_idx >= 1 and tokens[recv_idx].text == "!":
            recv_idx -= 1
        recv_tok = tokens[recv_idx]
        resolved: set[str | None] | None = None
        if recv_tok.text == ")" and recv_idx in ctor_by_close:
            resolved = {ctor_by_close[recv_idx]}
        elif recv_tok.kind == "IDENT":
            if recv_tok.text in symbol_channels:
                resolved = set(symbol_channels[recv_tok.text])
            elif is_send:
                # Ignore non-channel `.send(...)` calls (e.g., http.Client.send).
                continue
            else:
                resolved = {None}
        else:
            if is_send:
                continue
            resolved = {None}

        call_spans.append(
            _ChannelSpan(
                start_line=min(recv_tok.start_line, tok.start_line),
                end_line=end_tok.end_line,
                channels=frozenset(resolved),
                label=f"{tok.text}()",
            )
        )

    return code_lines, ctor_spans + call_spans, had_unterminated


def _extract_changed_line_numbers(diff_text: str) -> tuple[set[int], set[int]]:
    """Return (removed_base_lines, added_head_lines) from a `git diff --unified=0` output."""
    base_lines: set[int] = set()
    head_lines: set[int] = set()
    for raw in diff_text.splitlines():
        m = HUNK_HEADER_RE.match(raw)
        if not m:
            continue
        b_start = int(m.group(1))
        b_count = 1 if m.group(2) is None else int(m.group(2))
        h_start = int(m.group(3))
        h_count = 1 if m.group(4) is None else int(m.group(4))
        for ln in range(b_start, b_start + b_count):
            base_lines.add(ln)
        for ln in range(h_start, h_start + h_count):
            head_lines.add(ln)
    return base_lines, head_lines


def _channels_trigger_ios(
    channels: frozenset[str | None],
    ios_channels: set[str],
    non_ios_only: set[str],
) -> str | None:
    if not channels:
        return "unresolved channel"
    for ch in channels:
        if ch is None:
            return "dynamic/unclassified channel"
        if ch in ios_channels:
            return f"iOS channel ({ch})"
        if ch not in non_ios_only:
            return f"unclassified channel ({ch})"
    return None


CHANNEL_METHOD_RE = re.compile(r"\b(?:" + "|".join(sorted(CHANNEL_METHODS)) + r")\b")


def _check_file_version_lines(
    source: str | None,
    changed_lines: set[int],
    ios_channels: set[str],
    non_ios_only: set[str],
) -> str | None:
    if not source or not changed_lines:
        return None
    code_lines, spans, had_unterminated = _analyze_dart_file(source)
    raw_lines = source.splitlines()

    if had_unterminated:
        # Fail-safe fallback when lexical parsing encounters an unterminated literal/comment.
        for ln in sorted(changed_lines):
            raw_code = raw_lines[ln - 1] if 1 <= ln <= len(raw_lines) else ""
            if IOS_DIRECT_RE.search(raw_code) or CHANNEL_TYPE_RE.search(raw_code) or CHANNEL_METHOD_RE.search(raw_code):
                return f"line {ln}: conservative trigger on unterminated Dart literal"

    for ln in sorted(changed_lines):
        code = code_lines.get(ln, "")
        if IOS_DIRECT_RE.search(code):
            return f"line {ln}: iOS platform/UI predicate"
        for lit in APP_CHANNEL_LITERAL_RE.findall(code):
            if lit in ios_channels:
                return f"line {ln}: iOS channel literal ({lit})"

    for span in spans:
        if any(span.start_line <= ln <= span.end_line for ln in changed_lines):
            reason = _channels_trigger_ios(span.channels, ios_channels, non_ios_only)
            if reason is not None:
                return f"lines {span.start_line}-{span.end_line} ({span.label}): {reason}"

    # Fallback: if a changed line mentions a channel type name outside any constructor call
    # (e.g., type annotation or tear-off), check whether it's covered by a classified span.
    for ln in sorted(changed_lines):
        code = code_lines.get(ln, "")
        if not CHANNEL_TYPE_RE.search(code):
            continue
        covered = any(span.start_line <= ln <= span.end_line for span in spans)
        if not covered:
            return f"line {ln}: platform channel type reference"

    return None


def detect_ios_needed(
    repo: pathlib.Path,
    event: str,
    base: str | None,
    head: str = "HEAD",
) -> tuple[bool, str]:
    if event != "pull_request":
        return True, f"non-PR event ({event})"

    base_sha = _resolve_commit(repo, base or "", "base")
    head_sha = _resolve_commit(repo, head or "", "head")
    merge_base_sha = (
        _git_bytes(repo, ["merge-base", base_sha, head_sha]).decode("ascii").strip()
    )
    diff_range = f"{base_sha}...{head_sha}"

    raw_names = _git_bytes(
        repo,
        ["diff", "--name-only", "-z", "--no-renames", diff_range],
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

    ios_channels, non_ios_only = _collect_channel_sets(repo, head_sha)

    for rel_path in dart_files:
        raw_diff = _git_bytes(
            repo,
            [
                "diff",
                "--unified=0",
                "--no-renames",
                "--no-color",
                diff_range,
                "--",
                rel_path,
            ],
        )
        base_lines, head_lines = _extract_changed_line_numbers(
            raw_diff.decode("utf-8", errors="replace")
        )
        if head_lines:
            head_src = _git_show_text(repo, head_sha, rel_path)
            reason = _check_file_version_lines(head_src, head_lines, ios_channels, non_ios_only)
            if reason is not None:
                return True, f"diff:{rel_path} ({reason})"
        if base_lines:
            base_src = _git_show_text(repo, merge_base_sha, rel_path)
            reason = _check_file_version_lines(base_src, base_lines, ios_channels, non_ios_only)
            if reason is not None:
                return True, f"diff-removed:{rel_path} ({reason})"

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

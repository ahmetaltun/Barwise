#!/usr/bin/env python3
"""Offline Markdown documentation QA: relative links, headings, draft tokens, fences.

Designed for repository docs, not a fully compliant CommonMark/GFM parser.
No network or package installation. Python 3.9+, standard library only.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import unicodedata
from pathlib import Path
from urllib.parse import unquote, urlsplit

SKIP = {
    ".git", ".hg", "node_modules", "venv", ".venv", "__pycache__",
    "target", "build", "dist", ".next", ".cache", "vendor",
}
SKILL_PATHS = ("/.agents/skills/", "/.claude/skills/", "/.github/skills/", "/.copilot/skills/")
LINK_RE = re.compile(r"!?\[[^\]\n]*\]\(\s*(?:<([^>]+)>|([^\s)]+))(?:\s+['\"][^'\"]*['\"])?\s*\)")
HEADING_RE = re.compile(r"^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$")
FENCE_RE = re.compile(r"^\s{0,3}(`{3,}|~{3,})(.*)$")
PLACEHOLDER_RE = re.compile(r"\{\{[A-Z][A-Z0-9_]+\}\}|\[(?:REPLACE|YOUR_[A-Z_]+|INSERT_[A-Z_]+)\]|<YOUR_[A-Z_]+>")


def headings(text: str) -> set[str]:
    found: set[str] = set()
    counts: dict[str, int] = {}
    inside = None
    for line in text.splitlines():
        fence = FENCE_RE.match(line)
        if fence:
            char, size = fence.group(1)[0], len(fence.group(1))
            if inside is None:
                inside = (char, size)
            elif inside[0] == char and size >= inside[1] and not fence.group(2).strip():
                inside = None
            continue
        if inside:
            continue
        match = HEADING_RE.match(line)
        if not match:
            continue
        raw = re.sub(r"<[^>]*>", "", match.group(2))
        raw = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", raw)
        raw = re.sub(r"[*_~`]", "", raw)
        raw = unicodedata.normalize("NFKC", raw).lower()
        slug = re.sub(r"[^\w\- ]", "", raw, flags=re.UNICODE).replace(" ", "-")
        # GitHub de-duplicates repeated slugs with suffixes.
        count = counts.get(slug, 0)
        counts[slug] = count + 1
        found.add(slug if count == 0 else f"{slug}-{count}")
    return found


def targets(text: str) -> tuple[list[tuple[int, str]], int]:
    """Return Markdown inline links (line number, URI) outside code fences."""
    found: list[tuple[int, str]] = []
    inside = None
    for n, line in enumerate(text.splitlines(), 1):
        fence = FENCE_RE.match(line)
        if fence:
            char, size = fence.group(1)[0], len(fence.group(1))
            if inside is None:
                inside = (char, size)
            elif inside[0] == char and size >= inside[1] and not fence.group(2).strip():
                inside = None
            continue
        if inside:
            continue
        line = re.sub(r"`[^`]+`", "", line)  # ignore simple inline code
        for match in LINK_RE.finditer(line):
            found.append((n, match.group(1) or match.group(2)))
    return found, int(inside is not None)


def candidate_docs(root: Path) -> list[Path]:
    docs: list[Path] = []
    for directory, dirs, names in os.walk(root, followlinks=False):
        dirs[:] = sorted(d for d in dirs if d not in SKIP and not (Path(directory) / d).is_symlink())
        for name in names:
            if not name.lower().endswith((".md", ".markdown")):
                continue
            p = Path(directory) / name
            if p.is_symlink() or not p.is_file():
                continue
            r = "/" + p.relative_to(root).as_posix()
            if any(prefix in r for prefix in SKILL_PATHS) or "/assets/templates/" in r:
                continue
            docs.append(p)
    return sorted(docs)


def is_inside(path: Path, root: Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False


def lint(root: Path) -> dict:
    problems: list[dict] = []
    docs = candidate_docs(root)
    scanned = 0
    for p in docs:
        try:
            if p.stat().st_size > 2_000_000:
                continue
            data = p.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        scanned += 1
        relative = p.relative_to(root).as_posix()
        links, unclosed = targets(data)
        if unclosed:
            problems.append({"severity": "error", "file": relative, "line": None,
                             "kind": "unclosed-code-fence", "detail": "A fenced code block is not closed"})
        # Ignore placeholders inside code fences and HTML comments.
        prose = re.sub(r"<!--.*?-->", "", data, flags=re.S)
        prose_lines = []
        fence_open = None
        for line in prose.splitlines():
            m = FENCE_RE.match(line)
            if m:
                if fence_open is None:
                    fence_open = (m.group(1)[0], len(m.group(1)))
                elif m.group(1)[0] == fence_open[0] and len(m.group(1)) >= fence_open[1] and not m.group(2).strip():
                    fence_open = None
                prose_lines.append("")
            else:
                prose_lines.append("" if fence_open else line)
        for line_no, line in enumerate(prose_lines, 1):
            if PLACEHOLDER_RE.search(re.sub(r"`[^`]+`", "", line)):
                problems.append({"severity": "error", "file": relative, "line": line_no,
                                 "kind": "draft-placeholder", "detail": "Template placeholder remains in published docs"})
        for line, url in links:
            url = url.strip()
            if not url:
                continue
            parsed = urlsplit(url)
            if parsed.scheme.lower() in {"http", "https", "mailto", "tel", "ftp"} or url.startswith("//"):
                continue
            if parsed.scheme:
                problems.append({"severity": "warning", "file": relative, "line": line,
                                 "kind": "unsupported-link-scheme", "detail": f"Review link scheme: {parsed.scheme}"})
                continue
            # On GitHub, / leading path means root *of domain*, not of repo. Flag it.
            if parsed.path.startswith("/"):
                problems.append({"severity": "warning", "file": relative, "line": line,
                                 "kind": "absolute-path", "detail": f"Use repo-relative path if intended: {url}"})
                continue
            destination = (p.parent / unquote(parsed.path)).resolve() if parsed.path else p
            if not is_inside(destination, root):
                problems.append({"severity": "warning", "file": relative, "line": line,
                                 "kind": "outside-repo", "detail": f"Link points outside repo: {url}"})
            elif not destination.exists():
                problems.append({"severity": "error", "file": relative, "line": line,
                                 "kind": "missing-relative-target", "detail": f"Cannot find: {url}"})
            elif parsed.fragment and destination.is_file() and destination.suffix.lower() in {".md", ".markdown"}:
                try:
                    dest_text = destination.read_text(encoding="utf-8", errors="replace")
                    frag = unquote(parsed.fragment)
                    if frag not in headings(dest_text):
                        problems.append({"severity": "warning", "file": relative, "line": line,
                                         "kind": "unconfirmed-anchor", "detail": f"Check anchor: {url}"})
                except OSError:
                    pass
    return {"root": str(root), "markdown_files_checked": scanned,
            "errors": sum(x["severity"] == "error" for x in problems),
            "warnings": sum(x["severity"] == "warning" for x in problems),
            "issues": problems,
            "limitations": ["Does not check external URL availability or legal factual accuracy",
                            "Simple regex parser; may not recognize complex GFM reference-style links, HTML links, or custom anchors"]}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", type=Path, required=True)
    ap.add_argument("--strict", action="store_true", help="Exit nonzero for errors (including unresolved placeholders)")
    ap.add_argument("--json", action="store_true", help="Print JSON rather than summary")
    args = ap.parse_args()
    root = args.root.expanduser().resolve()
    if not root.is_dir():
        ap.error("--root must be an existing directory")
    result = lint(root)
    if args.json:
        print(json.dumps(result, indent=2, ensure_ascii=False))
    else:
        print(f"Checked {result['markdown_files_checked']} Markdown files: {result['errors']} errors, {result['warnings']} warnings")
        for issue in result["issues"]:
            print(f"{issue['severity'].upper()}: {issue['file']}:{issue['line'] or '-'} [{issue['kind']}] {issue['detail']}")
    return 1 if args.strict and result["errors"] else 0


if __name__ == "__main__":
    raise SystemExit(main())

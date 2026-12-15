#!/usr/bin/env python3
"""Generate a Sparkle 2 appcast.xml for Barwise GitHub Releases.

Signs the release DMG using Sparkle's official `sign_update` binary (EdDSA/Ed25519),
extracts release notes for the given version from CHANGELOG.md, and optionally merges
prior <item> entries from an existing appcast.xml so release history is preserved.
"""
from __future__ import annotations

import argparse
import html
import os
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"

ET.register_namespace("sparkle", SPARKLE_NS)
ET.register_namespace("dc", DC_NS)


def run_sign_update(
    sign_update_bin: Path,
    dmg_path: Path,
    ed_key_file: Path | None,
    ed_key_env: str | None = None,
) -> tuple[str, int]:
    cmd = [str(sign_update_bin)]
    stdin_data: str | None = None
    if ed_key_env:
        raw_key = os.environ.get(ed_key_env, "").strip()
        if not raw_key:
            raise RuntimeError(f"Environment variable '{ed_key_env}' is empty or unset.")
        cmd.extend(["--ed-key-file", "-"])
        stdin_data = raw_key + "\n"
    elif ed_key_file is not None:
        cmd.extend(["--ed-key-file", str(ed_key_file)])
    cmd.append(str(dmg_path))

    proc = subprocess.run(cmd, input=stdin_data, text=True, capture_output=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(
            f"sign_update failed (exit {proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}"
        )

    output = proc.stdout.strip()
    sig_match = re.search(r'sparkle:edSignature="([^"]+)"', output)
    len_match = re.search(r'length="(\d+)"', output)
    if not sig_match or not len_match:
        raise RuntimeError(f"Unexpected sign_update output: {output!r}")

    return sig_match.group(1), int(len_match.group(1))


def extract_changelog_section(changelog_path: Path, version: str) -> str:
    if not changelog_path.is_file():
        return f"Barwise {version} release."

    text = changelog_path.read_text(encoding="utf-8")
    pattern = re.compile(
        rf"^##\s+\[?v?{re.escape(version)}\]?[^\n]*\n(.*?)(?=^##\s+|\Z)",
        re.MULTILINE | re.DOTALL,
    )
    match = pattern.search(text)
    if not match:
        return f"Barwise {version} release."
    return match.group(1).strip()


def markdown_to_simple_html(md: str, release_url: str) -> str:
    lines = md.splitlines()
    out: list[str] = []
    in_list = False

    def close_list() -> None:
        nonlocal in_list
        if in_list:
            out.append("</ul>")
            in_list = False

    def render_inline(raw: str) -> str:
        escaped = html.escape(raw)
        escaped = re.sub(r"`([^`]+)`", r"<code>\1</code>", escaped)
        escaped = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", escaped)
        escaped = re.sub(r"\*([^*]+)\*", r"<em>\1</em>", escaped)
        return escaped

    for line in lines:
        stripped = line.strip()
        if not stripped:
            close_list()
            continue
        if stripped.startswith("### "):
            close_list()
            out.append(f"<h3>{render_inline(stripped[4:].strip())}</h3>")
        elif stripped.startswith("- ") or stripped.startswith("* "):
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append(f"<li>{render_inline(stripped[2:].strip())}</li>")
        else:
            close_list()
            out.append(f"<p>{render_inline(stripped)}</p>")

    close_list()
    out.append(
        f'<p><a href="{html.escape(release_url, quote=True)}">View full release notes on GitHub</a></p>'
    )
    return "\n".join(out)


def load_previous_items(previous_appcast: Path | None, exclude_version: str, max_items: int) -> list[ET.Element]:
    if previous_appcast is None or not previous_appcast.is_file():
        return []
    try:
        tree = ET.parse(previous_appcast)
        channel = tree.getroot().find("channel")
        if channel is None:
            return []
        kept: list[ET.Element] = []
        for item in channel.findall("item"):
            ver_el = item.find(f"{{{SPARKLE_NS}}}shortVersionString")
            if ver_el is not None and (ver_el.text or "").strip() == exclude_version:
                continue
            kept.append(item)
            if len(kept) >= max_items:
                break
        return kept
    except ET.ParseError as exc:
        print(f"WARNING: Ignoring unreadable previous appcast {previous_appcast}: {exc}", file=sys.stderr)
        return []


def build_item_xml(
    version: str,
    build_number: str,
    min_system_version: str,
    download_url: str,
    release_url: str,
    ed_signature: str,
    byte_length: int,
    notes_html: str,
    pub_date: str,
) -> str:
    return (
        "    <item>\n"
        f"      <title>Barwise {html.escape(version)}</title>\n"
        f"      <link>{html.escape(release_url)}</link>\n"
        f"      <pubDate>{html.escape(pub_date)}</pubDate>\n"
        f"      <sparkle:version>{html.escape(build_number)}</sparkle:version>\n"
        f"      <sparkle:shortVersionString>{html.escape(version)}</sparkle:shortVersionString>\n"
        f"      <sparkle:minimumSystemVersion>{html.escape(min_system_version)}</sparkle:minimumSystemVersion>\n"
        f"      <description><![CDATA[\n{notes_html}\n      ]]></description>\n"
        f'      <enclosure url="{html.escape(download_url, quote=True)}"\n'
        f'                 sparkle:edSignature="{html.escape(ed_signature, quote=True)}"\n'
        f'                 length="{byte_length}"\n'
        '                 type="application/octet-stream" />\n'
        "    </item>"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dmg", required=True, type=Path, help="Path to signed/notarized release DMG")
    parser.add_argument("--info-plist", required=True, type=Path, help="Path to Barwise.app/Contents/Info.plist")
    parser.add_argument("--sign-update", required=True, type=Path, help="Path to Sparkle's sign_update binary")
    parser.add_argument("--ed-key-file", type=Path, default=None, help="Path to Sparkle EdDSA private key file")
    parser.add_argument("--ed-key-env", type=str, default=None, help="Env var holding Sparkle EdDSA private key (piped via stdin; never touches disk)")
    parser.add_argument("--repo", default="ahmetaltun/Barwise", help="GitHub owner/repo")
    parser.add_argument("--tag", required=True, help="Git release tag (e.g., v1.0.0)")
    parser.add_argument("--changelog", type=Path, default=Path("CHANGELOG.md"), help="Path to CHANGELOG.md")
    parser.add_argument("--previous-appcast", type=Path, default=None, help="Optional previous appcast.xml to preserve history")
    parser.add_argument("--max-history", type=int, default=10, help="Max historical items to retain")
    parser.add_argument("--output", required=True, type=Path, help="Destination appcast.xml path")
    args = parser.parse_args()

    if not args.dmg.is_file():
        print(f"Error: DMG not found at {args.dmg}", file=sys.stderr)
        return 2
    if not args.info_plist.is_file():
        print(f"Error: Info.plist not found at {args.info_plist}", file=sys.stderr)
        return 2
    if not args.sign_update.is_file():
        print(f"Error: sign_update binary not found at {args.sign_update}", file=sys.stderr)
        return 2

    with args.info_plist.open("rb") as f:
        plist_data = plistlib.load(f)

    version = str(plist_data["CFBundleShortVersionString"])
    build_number = str(plist_data["CFBundleVersion"])
    min_system_version = str(plist_data.get("LSMinimumSystemVersion", "27.0"))

    ed_signature, byte_length = run_sign_update(args.sign_update, args.dmg, args.ed_key_file, args.ed_key_env)

    release_url = f"https://github.com/{args.repo}/releases/tag/{args.tag}"
    download_url = f"https://github.com/{args.repo}/releases/download/{args.tag}/{args.dmg.name}"
    pub_date = format_datetime(datetime.now(timezone.utc), usegmt=True)

    notes_md = extract_changelog_section(args.changelog, version)
    notes_html = markdown_to_simple_html(notes_md, release_url)

    new_item_xml = build_item_xml(
        version=version,
        build_number=build_number,
        min_system_version=min_system_version,
        download_url=download_url,
        release_url=release_url,
        ed_signature=ed_signature,
        byte_length=byte_length,
        notes_html=notes_html,
        pub_date=pub_date,
    )

    prev_items = load_previous_items(args.previous_appcast, exclude_version=version, max_items=args.max_history)
    prev_xml_blocks = [
        "    " + ET.tostring(item, encoding="unicode").strip()
        for item in prev_items
    ]

    all_items_xml = "\n".join([new_item_xml, *prev_xml_blocks])
    appcast_xml = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        f'<rss version="2.0" xmlns:sparkle="{SPARKLE_NS}" xmlns:dc="{DC_NS}">\n'
        "  <channel>\n"
        "    <title>Barwise Updates</title>\n"
        f"    <link>https://github.com/{html.escape(args.repo)}</link>\n"
        "    <description>Signed updates for Barwise on macOS 27 (Apple Silicon).</description>\n"
        "    <language>en</language>\n"
        f"{all_items_xml}\n"
        "  </channel>\n"
        "</rss>\n"
    )

    # Validate well-formed XML before writing
    ET.fromstring(appcast_xml)

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(appcast_xml, encoding="utf-8")
    print(f"[generate-appcast] Wrote {args.output} for Barwise {version} ({build_number}), length={byte_length}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

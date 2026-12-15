#!/usr/bin/env python3
"""Inspect a macOS project and emit conservative, evidence-backed DMG metadata."""
import argparse
import json
import os
import plistlib
import subprocess
import sys
from pathlib import Path


def cmd(args):
    try:
        p = subprocess.run(args, text=True, capture_output=True, check=False, timeout=12)
        return p.stdout.strip() if p.returncode == 0 else None
    except (OSError, subprocess.TimeoutExpired):
        return None


def inspect_bundle(app):
    plist = app / "Contents" / "Info.plist"
    if not plist.is_file():
        raise ValueError(f"Not a valid macOS .app bundle: {app} (no Contents/Info.plist)")
    with plist.open("rb") as f:
        data = plistlib.load(f)
    if not isinstance(data, dict):
        raise ValueError("Info.plist is not a dictionary")

    name = (data.get("CFBundleDisplayName") or data.get("CFBundleName") or app.stem)
    exe_name = data.get("CFBundleExecutable")
    exe = app / "Contents" / "MacOS" / str(exe_name) if exe_name else None
    archs = []
    if exe and exe.is_file():
        output = cmd(["lipo", "-archs", str(exe)])
        if output:
            archs = output.replace("Architectures in the fat file:", "").split()
            # For 'Architectures in the fat file: path are: arm64 x86_64', take trailing arch tokens only.
            archs = [a for a in archs if a in ("arm64", "arm64e", "x86_64", "i386", "ppc")]
        if not archs:
            out = cmd(["file", "-b", str(exe)]) or ""
            archs = [a for a in ("arm64", "x86_64") if a in out]
    icon_ref = data.get("CFBundleIconFile") or "AppIcon"
    candidates = [app / "Contents" / "Resources" / str(icon_ref)]
    if not Path(str(icon_ref)).suffix:
        candidates = [app / "Contents" / "Resources" / f"{icon_ref}.icns", app / "Contents" / "Resources" / str(icon_ref)]
    icon = next((str(x) for x in candidates if x.is_file()), None)
    if not icon:
        icons = sorted((app / "Contents" / "Resources").glob("*.icns")) if (app / "Contents" / "Resources").is_dir() else []
        icon = str(icons[0]) if len(icons) == 1 else None
    signature = cmd(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)])
    # codesign often reports success via stderr; verify the exit status separately.
    try:
        proc = subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], capture_output=True, timeout=25)
        sign_status = "valid" if proc.returncode == 0 else "invalid-or-unsigned"
    except (OSError, subprocess.TimeoutExpired):
        sign_status = "not-checked"
    return {
        "path": str(app.resolve()),
        "bundle_name": app.name,
        "name": str(name),
        "bundle_id": data.get("CFBundleIdentifier"),
        "version": data.get("CFBundleShortVersionString"),
        "build_version": data.get("CFBundleVersion"),
        "min_macos": data.get("LSMinimumSystemVersion"),
        "executable": str(exe) if exe and exe.is_file() else None,
        "architectures": archs,
        "architecture_verified": bool(archs),
        "icon": icon,
        "code_signature": sign_status,
    }


def find_apps(root):
    # Prioritize canonical distribution locations without exhaustively scanning huge repos.
    patterns = ("dist/*.app", "dist/mac/*.app", "dist/mac-*/**/*.app", "build/*.app", "build/Release/*.app",
                "out/*.app", "out/**/Release/*.app", "target/release/bundle/macos/*.app", "src-tauri/target/release/bundle/macos/*.app",
                ".build/**/*.app")
    found = []
    for pattern in patterns:
        for path in root.glob(pattern):
            if path.is_dir() and (path / "Contents" / "Info.plist").exists():
                found.append(path.resolve())
    return sorted(set(found), key=str)


def project_frameworks(root):
    names = []
    if list(root.glob("*.xcodeproj")) or list(root.glob("*.xcworkspace")):
        names.append("Xcode")
    if (root / "Package.swift").exists():
        names.append("SwiftPM")
    if (root / "src-tauri" / "tauri.conf.json").exists() or (root / "src-tauri" / "tauri.conf.json5").exists():
        names.append("Tauri")
    pkg = root / "package.json"
    if pkg.exists():
        try:
            data = json.loads(pkg.read_text(encoding="utf-8"))
            deps = {**(data.get("dependencies") or {}), **(data.get("devDependencies") or {})}
            if "electron" in deps or "electron-builder" in deps or "@electron-forge/cli" in deps:
                names.append("Electron")
            else:
                names.append("Node")
        except (ValueError, OSError):
            pass
    return names or ["unknown"]


def read_config(root):
    path = root / "dmg.config.json"
    if not path.exists():
        return {}, None
    try:
        config = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(config, dict):
            raise ValueError("top-level JSON must be an object")
        return config, str(path)
    except Exception as e:
        raise ValueError(f"Invalid DMG config {path}: {e}") from e


def first_accent(root):
    for path in root.glob("**/AccentColor.colorset/Contents.json"):
        if any(x in path.parts for x in ("node_modules", ".git", "DerivedData")):
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            for entry in data.get("colors", []):
                c = (entry.get("color") or {}).get("components") or {}
                if all(k in c for k in ("red", "green", "blue")):
                    def cv(x):
                        return float(x) if not str(x).lower().startswith("0x") else int(x, 16) / 255
                    values = [round(max(0.0, min(1.0, cv(c[k]))) * 255) for k in ("red", "green", "blue")]
                    return "#" + "".join(f"{v:02X}" for v in values), str(path)
        except (ValueError, OSError, TypeError):
            pass
    return None, None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=".", help="Project root")
    parser.add_argument("--app", help="Explicit compiled .app bundle")
    parser.add_argument("--output", help="Write output JSON to this path")
    args = parser.parse_args()
    root = Path(args.root).expanduser().resolve()
    if not root.is_dir():
        parser.error(f"project root does not exist: {root}")
    config, config_path = read_config(root)
    apps = [Path(args.app).expanduser().resolve()] if args.app else find_apps(root)
    note = None
    if len(apps) > 1 and not args.app:
        note = "Multiple app candidates found; specify --app for the release bundle."
    if not apps:
        note = "No built .app found; packaging is blocked until a release bundle is available."
    target = apps[0] if len(apps) == 1 else None
    accent, accent_file = first_accent(root)
    data = {
        "root": str(root),
        "project_frameworks": project_frameworks(root),
        "app_candidates": [str(p) for p in apps],
        "app": inspect_bundle(target) if target else None,
        "brand": {"project_accent": accent, "project_accent_file": accent_file,
                  "config": config, "config_path": config_path},
        "note": note,
    }
    result = json.dumps(data, indent=2, ensure_ascii=False)
    if args.output:
        Path(args.output).expanduser().write_text(result + "\n", encoding="utf-8")
    print(result)
    if not target:
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)

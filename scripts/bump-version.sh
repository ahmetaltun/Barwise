#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CARGO_TOML="$ROOT_DIR/rust/Cargo.toml"
INFO_PLIST="$ROOT_DIR/macos/Resources/Info.plist"

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <MAJOR.MINOR.PATCH>" >&2
  echo "Example: $0 1.0.1" >&2
  exit 2
fi

VERSION="$1"
if [[ ! "$VERSION" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "Error: version '$VERSION' must be semantic MAJOR.MINOR.PATCH (e.g., 1.0.1)." >&2
  exit 2
fi

MAJOR="${BASH_REMATCH[1]}"
MINOR="${BASH_REMATCH[2]}"
PATCH="${BASH_REMATCH[3]}"
BUILD_NUMBER=$(( MAJOR * 10000 + MINOR * 100 + PATCH ))

python3 - "$CARGO_TOML" "$VERSION" <<'PY'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
version = sys.argv[2]
text = path.read_text(encoding="utf-8")
updated, count = re.subn(
    r'(^\[workspace\.package\][^\[]*?^version\s*=\s*")([^"]+)(")',
    rf'\g<1>{version}\g<3>',
    text,
    count=1,
    flags=re.MULTILINE | re.DOTALL,
)
if count != 1:
    raise SystemExit(f"Failed to update workspace.package.version in {path}")
path.write_text(updated, encoding="utf-8")
PY

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$INFO_PLIST"

echo "[bump-version] Updated Barwise to v$VERSION (build $BUILD_NUMBER):"
echo "  - rust/Cargo.toml (workspace.package.version = \"$VERSION\")"
echo "  - macos/Resources/Info.plist (CFBundleShortVersionString = $VERSION, CFBundleVersion = $BUILD_NUMBER)"
echo ""
echo "Next steps:"
echo "  1. Update CHANGELOG.md with a [## [$VERSION] - $(date +%Y-%m-%d)] section."
echo "  2. Run ./scripts/test-all.sh"
echo "  3. Commit, tag 'v$VERSION', and push with tags: git tag v$VERSION && git push && git push --tags"

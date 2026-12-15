"""Run: python3 -m unittest discover -s tests -v (from skill directory)."""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SKILL = Path(__file__).resolve().parents[1]
INSPECT = SKILL / "scripts" / "inspect_repo.py"
LINT = SKILL / "scripts" / "lint_docs.py"


class ScriptTests(unittest.TestCase):
    def test_inventory_safe_and_project_signals(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "package.json").write_text(json.dumps({
                "name": "demo-cli", "version": "1.0.0", "bin": {"demo": "index.js"},
                "license": "MIT", "scripts": {"test": "node test.js"},
                "dependencies": {"openai": "^1.0.0", "posthog-js": "^1.0.0"}
            }))
            (root / ".env").write_text("PRIVATE_KEY=super-secret-do-not-print")
            (root / "README.md").write_text("# Demo\n")
            r = subprocess.run([sys.executable, str(INSPECT), "--root", str(root)],
                               capture_output=True, text=True, check=True)
            data = json.loads(r.stdout)
            self.assertNotIn("super-secret-do-not-print", r.stdout)
            self.assertEqual(data["scan"]["sensitive_named_files_skipped"], 1)
            self.assertIn("cli", data["project_type_hypotheses"])
            self.assertTrue(data["privacy_or_external_provider_review_signals"])

    def test_markdown_link_detection_and_ignore_code(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "README.md").write_text(
                "# Hello\n[good](docs/guide.md#install)\n[bad](does-not-exist.md)\n"
                "```md\n[not-a-link](nothing.md)\n```\n"
            )
            (root / "docs").mkdir()
            (root / "docs" / "guide.md").write_text("# Guide\n## Install\n")
            r = subprocess.run([sys.executable, str(LINT), "--root", str(root), "--strict", "--json"],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 1)
            parsed = json.loads(r.stdout)
            self.assertEqual(parsed["errors"], 1)
            self.assertEqual(parsed["warnings"], 0)

    def test_clean_markdown_passes(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "README.md").write_text("# Title\n[Read this](SECURITY.md#report)\n")
            (root / "SECURITY.md").write_text("# Security\n## Report\nContact through private channel.\n")
            r = subprocess.run([sys.executable, str(LINT), "--root", str(root), "--strict"],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Read-only, offline repository inventory for project-docs-architect.

Only file names, selected public-looking manifest metadata, and analysis signals
are reported. No .env/private keys or arbitrary source file bodies are printed.
This inventory is heuristic, not proof of privacy, safety, or supported behavior.
Python 3.9+, standard library only (tomllib used on 3.11+ when available).
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections import Counter
from pathlib import Path

SKIP_DIRS = {
    ".git", ".hg", ".svn", "node_modules", ".venv", "venv", "__pycache__",
    ".next", ".nuxt", ".turbo", "target", "dist", "build", "coverage",
    ".pytest_cache", ".mypy_cache", ".tox", "vendor", ".gradle", ".idea",
    ".cache", "site-packages", "bower_components", "Pods", "DerivedData",
    "secrets", ".secrets", "private_keys", "credentials", "certs",
}
SENSITIVE = re.compile(
    r"(^|/)(\.env(?:\..*)?|\.npmrc|\.pypirc|id_(?:rsa|ed25519)|"
    r".*\.(?:pem|key|p12|pfx|jks|keystore|sqlite|db)|"
    r"(?:secrets?|credentials?|tokens?)(?:[._-].*)?)$", re.I
)
DOC_NAMES = {
    "README.md", "LICENSE", "LICENSE.md", "LICENSE.txt", "COPYING", "COPYING.md",
    "SECURITY.md", "PRIVACY.md", "CONTRIBUTING.md", "CODE_OF_CONDUCT.md",
    "SUPPORT.md", "CHANGELOG.md", "HISTORY.md", "CITATION.cff", "NOTICE",
    "NOTICE.md", "TERMS.md", "TERMS_OF_SERVICE.md", "ACCESSIBILITY.md",
    "GOVERNANCE.md", "ARCHITECTURE.md", "API.md", "DEPLOYMENT.md",
    "AGENTS.md", "MAINTAINERS.md", "ROADMAP.md", "THIRD_PARTY_NOTICES.md",
}
MANIFESTS = {
    "package.json", "pyproject.toml", "Cargo.toml", "go.mod", "Gemfile",
    "composer.json", "pubspec.yaml", "mix.exs", "pom.xml", "build.gradle",
    "build.gradle.kts", "requirements.txt", "setup.cfg", "setup.py",
    "Dockerfile", "docker-compose.yml", "compose.yml", "CMakeLists.txt",
}
EXTENSIONS = {
    ".py": "Python", ".js": "JavaScript", ".jsx": "JavaScript",
    ".ts": "TypeScript", ".tsx": "TypeScript", ".rs": "Rust",
    ".go": "Go", ".java": "Java", ".kt": "Kotlin", ".swift": "Swift",
    ".rb": "Ruby", ".php": "PHP", ".cs": "C#", ".dart": "Dart",
    ".cpp": "C++", ".cc": "C++", ".c": "C", ".ipynb": "Notebook",
    ".sh": "Shell", ".tf": "Terraform", ".sql": "SQL",
}
SIGNALS = {
    "framework": {
        "next": "Next.js", "react": "React", "vue": "Vue", "angular": "Angular",
        "svelte": "Svelte", "fastapi": "FastAPI", "flask": "Flask",
        "django": "Django", "express": "Express", "nestjs": "NestJS",
        "@nestjs/core": "NestJS", "hono": "Hono", "rails": "Rails",
        "streamlit": "Streamlit", "gradio": "Gradio", "langchain": "LangChain",
        "langgraph": "LangGraph", "openai": "OpenAI API SDK",
        "anthropic": "Anthropic API SDK", "transformers": "Transformers",
        "torch": "PyTorch", "tensorflow": "TensorFlow",
        "prisma": "Prisma", "drizzle-orm": "Drizzle",
    },
    "privacy_review": {
        "@sentry/": "crash monitoring", "sentry-sdk": "crash monitoring",
        "@google-analytics/": "analytics", "google-analytics": "analytics",
        "posthog": "analytics", "mixpanel": "analytics", "segment": "analytics",
        "stripe": "payments", "firebase": "hosted backend / analytics / auth",
        "supabase": "hosted backend / auth", "auth0": "authentication",
        "clerk": "authentication", "next-auth": "authentication",
        "openai": "AI provider data transfer review", "anthropic": "AI provider data transfer review",
        "twilio": "messaging", "sendgrid": "transactional email",
    },
}


def safe_rel(p: Path, root: Path) -> str | None:
    try:
        r = p.relative_to(root).as_posix()
    except ValueError:
        return None
    if SENSITIVE.search(r):
        return None
    return r


def walk_files(root: Path, limit: int) -> tuple[list[Path], bool, int]:
    files: list[Path] = []
    sensitive = 0
    truncated = False
    for directory, dirs, names in os.walk(root, followlinks=False):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS and not Path(directory, d).is_symlink())
        for name in sorted(names):
            p = Path(directory) / name
            if p.is_symlink() or not p.is_file():
                continue
            rel = p.relative_to(root).as_posix()
            if SENSITIVE.search(rel):
                sensitive += 1
                continue
            files.append(p)
            if len(files) >= limit:
                truncated = True
                return files, truncated, sensitive
    return files, truncated, sensitive


def read_small(path: Path, limit: int = 131072) -> str:
    try:
        if path.stat().st_size > limit or path.is_symlink():
            return ""
        return path.read_text(encoding="utf-8", errors="replace")
    except (OSError, UnicodeError):
        return ""


def manifest_data(p: Path, root: Path) -> dict:
    result: dict = {"path": p.relative_to(root).as_posix()}
    data = read_small(p)
    if not data:
        return result
    try:
        if p.name == "package.json":
            parsed = json.loads(data)
            if isinstance(parsed, dict):
                result["name"] = str(parsed.get("name", ""))[:100]
                result["version"] = str(parsed.get("version", ""))[:80]
                result["scripts_available"] = sorted(parsed.get("scripts", {}).keys()) if isinstance(parsed.get("scripts"), dict) else []
                result["has_bin"] = "bin" in parsed
                result["private_package"] = parsed.get("private") is True
                result["license_field"] = str(parsed.get("license", ""))[:100] if parsed.get("license") else None
                deps = {}
                for key in ("dependencies", "devDependencies", "peerDependencies"):
                    part = parsed.get(key)
                    if isinstance(part, dict):
                        deps.update({str(k): str(v) for k, v in part.items()})
                result["dependency_names_for_signals"] = sorted(deps.keys())[:400]
                result["workspaces_declared"] = bool(parsed.get("workspaces"))
        elif p.name in {"pyproject.toml", "Cargo.toml"}:
            try:
                import tomllib  # Python >= 3.11
                parsed = tomllib.loads(data)
                section = parsed.get("project", {}) if p.name == "pyproject.toml" else parsed.get("package", {})
                if isinstance(section, dict):
                    for k in ("name", "version", "license"):
                        if isinstance(section.get(k), str):
                            result[k if k != "license" else "license_field"] = section[k][:100]
                    deps = section.get("dependencies", [])
                    if isinstance(deps, list):
                        result["dependency_names_for_signals"] = [str(x).split(" ")[0].split("[")[0].split("=")[0] for x in deps][:400]
                    elif isinstance(deps, dict):
                        result["dependency_names_for_signals"] = list(deps)[:400]
                tool = parsed.get("tool", {}) if isinstance(parsed.get("tool"), dict) else {}
                poetry = tool.get("poetry", {}) if isinstance(tool.get("poetry"), dict) else {}
                if isinstance(poetry.get("dependencies"), dict):
                    result.setdefault("dependency_names_for_signals", []).extend(list(poetry["dependencies"])[:400])
                project_scripts = section.get("scripts") if isinstance(section, dict) else None
                if isinstance(project_scripts, dict):
                    result["scripts_available"] = sorted(project_scripts.keys())
            except (ImportError, ValueError, TypeError):
                pass
        elif p.name == "go.mod":
            match = re.search(r"(?m)^module\s+(\S+)", data)
            if match:
                result["name"] = match.group(1)[:100]
        elif p.name == "requirements.txt":
            deps = re.findall(r"(?m)^([a-zA-Z0-9_.-]+)\s*(?:[<>=!~]|\[|$)", data)
            result["dependency_names_for_signals"] = deps[:400]
    except (json.JSONDecodeError, TypeError, AttributeError):
        result["parse_warning"] = "Could not parse manifest"
    return result


def detect(root: Path, paths: list[Path], truncated: bool, sensitive: int) -> dict:
    rels = [p.relative_to(root).as_posix() for p in paths]
    langs = Counter(EXTENSIONS[p.suffix.lower()] for p in paths if p.suffix.lower() in EXTENSIONS)
    manifests = [manifest_data(p, root) for p in paths if p.name in MANIFESTS and len(p.relative_to(root).parts) <= 4][:75]
    names = [d.lower() for manifest in manifests for d in manifest.get("dependency_names_for_signals", [])]
    detected: dict[str, list[dict]] = {"framework": [], "privacy_review": []}
    for group, mapping in SIGNALS.items():
        seen = set()
        for name in names:
            for pattern, label in mapping.items():
                if pattern in name and label not in seen:
                    seen.add(label)
                    detected[group].append({"signal": label, "example_dependency": name})

    type_evidence: dict[str, list[str]] = {}
    def note(kind: str, evidence: str) -> None:
        type_evidence.setdefault(kind, [])
        if len(type_evidence[kind]) < 5 and evidence not in type_evidence[kind]:
            type_evidence[kind].append(evidence)

    for manifest in manifests:
        p = manifest["path"]
        if manifest.get("has_bin"):
            note("cli", f"{p} declares bin")
        if manifest.get("workspaces_declared"):
            note("monorepo", f"{p} declares workspaces")
        if manifest.get("private_package"):
            note("private-package", f"{p} has private=true (not repository visibility)")
        if manifest.get("scripts_available"):
            note("build-or-test-tooling", f"{p} declares scripts")
        if manifest["path"].endswith("Dockerfile") or Path(p).name in ("compose.yml", "docker-compose.yml"):
            note("deployable", p)
    for path in rels:
        name = Path(path).name
        if re.search(r"(^|/)(apps|packages|services|modules)/[^/]+", path):
            note("monorepo", path)
        if name == "manage.py" or re.search(r"(^|/)(server|api|routes)/", path):
            note("api-or-service", path)
        if name in {"openapi.yaml", "openapi.yml", "openapi.json", "swagger.json"}:
            note("api-or-service", path)
        if name in {"cli.py", "__main__.py", "main.go"}:
            note("cli-possible", path)
        if Path(path).suffix == ".ipynb":
            note("research-or-notebooks", path)
        if re.search(r"(^|/)(models|checkpoints|weights|datasets)/", path):
            note("ml-or-dataset", path)
        if name in {"terraform.tf", "main.tf", "Chart.yaml", "kustomization.yaml"}:
            note("infrastructure", path)
        if name in {"app.json", "AndroidManifest.xml", "pubspec.yaml"}:
            note("mobile-or-app", path)
    if any(x["signal"] in {"FastAPI", "Flask", "Django", "Express", "NestJS", "Hono"} for x in detected["framework"]):
        note("api-or-service", "server framework dependency")
    if any(x["signal"] in {"Next.js", "React", "Vue", "Angular", "Svelte"} for x in detected["framework"]):
        note("web-app", "frontend framework dependency")
    if any(x["signal"] in {"Transformers", "PyTorch", "TensorFlow"} for x in detected["framework"]):
        note("ml-or-dataset", "ML dependency")
    if any(x["signal"] in {"LangChain", "LangGraph", "OpenAI API SDK", "Anthropic API SDK"} for x in detected["framework"]):
        note("ai-integration", "AI-related dependency")

    docs = sorted(r for r in rels if Path(r).name.upper() in {x.upper() for x in DOC_NAMES} and len(Path(r).parts) <= 4)
    root_docs = [r for r in docs if "/" not in r]
    missing = [x for x in ["README.md", "SECURITY.md", "CONTRIBUTING.md", "CHANGELOG.md", "PRIVACY.md", "LICENSE"] if x not in root_docs]
    has_license = any(Path(r).name.upper().startswith(("LICENSE", "LICENCE", "COPYING")) for r in root_docs)
    questions = []
    if not has_license:
        questions.append("Who owns copyright, and is an approved project license already chosen? Do not auto-select one.")
    if "SECURITY.md" not in root_docs:
        questions.append("Is there an approved private vulnerability reporting route (and is GitHub private reporting enabled if used)?")
    if detected["privacy_review"] or "web-app" in type_evidence or "api-or-service" in type_evidence:
        questions.append("What data do actual deployments collect/share/retain (including third-party analytics and hosting logs), and who approves the privacy notice?")

    def strip_deps(m: dict) -> dict:
        # Avoid dumping dependency inventories to user reports; retain higher-value metadata only.
        return {k: v for k, v in m.items() if k != "dependency_names_for_signals" and v not in (None, "", [])}

    return {
        "root": str(root),
        "scan": {"inspected_files": len(paths), "truncated_at_limit": truncated,
                 "sensitive_named_files_skipped": sensitive, "network_used": False,
                 "file_content_dumped": False},
        "top_languages_by_file_count": langs.most_common(8),
        "manifests": [strip_deps(x) for x in manifests],
        "project_type_hypotheses": type_evidence,
        "framework_signals": detected["framework"],
        "privacy_or_external_provider_review_signals": detected["privacy_review"],
        "existing_key_documents": docs,
        "root_document_gaps_to_evaluate_not_automatically_create": missing,
        "questions_for_maintainers": questions,
        "warnings": ["Signals are hypotheses, not evidence of deployed processing, licensing obligations, or supported features."]
                    + (["Scan truncated: some evidence may be missing."] if truncated else []),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True, help="Repository directory to inspect")
    parser.add_argument("--out", type=Path, help="Optional output JSON filename (prefer a private temporary path)")
    parser.add_argument("--max-files", type=int, default=12000, help="Stop after this many non-sensitive files")
    args = parser.parse_args()
    root = args.root.expanduser().resolve()
    if not root.is_dir():
        parser.error("--root must point to an existing directory")
    if args.max_files < 1:
        parser.error("--max-files must be positive")
    paths, truncated, sensitive = walk_files(root, args.max_files)
    output = json.dumps(detect(root, paths, truncated, sensitive), indent=2, ensure_ascii=False) + "\n"
    if args.out:
        out = args.out.expanduser().resolve()
        if out.is_relative_to(root) if hasattr(out, "is_relative_to") else str(out).startswith(str(root) + os.sep):
            print("Warning: consider storing audit output outside a distributable repo", file=sys.stderr)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(output, encoding="utf-8")
        print(f"Inventory written to {out}")
    else:
        print(output, end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

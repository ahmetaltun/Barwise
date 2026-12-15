# Project Documentation Architect — Agent Skill

A reusable, repository-aware [Agent Skills](https://agentskills.io/specification) skill for generating and auditing a great `README.md` and the **right** companion files, not every possible file. Research and reference links were checked on **2026-11-04**.

## Install

Copy the entire `project-docs-architect/` folder (not just `SKILL.md`) to a supported skills directory:

| Agent | Project location | Personal location |
| --- | --- | --- |
| OpenAI Codex | `.agents/skills/project-docs-architect/` | `~/.agents/skills/project-docs-architect/` |
| Claude Code | `.claude/skills/project-docs-architect/` | `~/.claude/skills/project-docs-architect/` |
| GitHub Copilot in VS Code | `.github/skills/project-docs-architect/` | `~/.copilot/skills/project-docs-architect/` |

Check your agent's version and installed skill locations. See the [VS Code agent skills documentation](https://code.visualstudio.com/docs/agent-customization/agent-skills).

## Use

Open the target repository with the agent, then ask:

> Use the project-docs-architect skill to inspect this repository. Rewrite `README.md` for accurate onboarding, recommend and create only justified companion docs, identify license/privacy/security decisions that need my approval, and validate links and commands. Don't fabricate facts or replace existing policies.

The skill can also be invoked automatically in compatible agents for matching documentation tasks.

## Contents

- `SKILL.md` — portable activation metadata and end-to-end workflow.
- `references/` — project-type decision matrix, README guide, legal/security safeguards, quality checks, and citations.
- `assets/templates/` — conditional drafting templates. **Do not publish these without filling and verifying facts.**
- `scripts/inspect_repo.py` — offline, read-only inventory of project signals without exposing environment variables or secret file contents.
- `scripts/lint_docs.py` — offline Markdown lint for relative links, placeholders, and unbalanced code fences.
- `tests/` — script smoke tests.

## Optional manual audit

```sh
python3 project-docs-architect/scripts/inspect_repo.py --root /path/to/project --out /tmp/project-inventory.json
python3 project-docs-architect/scripts/lint_docs.py --root /path/to/project --strict
python3 -m unittest discover -s project-docs-architect/tests -v
```

Both scripts use only the Python standard library. The inventory does not claim to detect everything; always review actual source and deployment practices before stating facts in documentation.

## Important boundaries

The skill never chooses a license for a project without owner approval, invents a security disclosure contact, or certifies a legal privacy notice. It can create **drafts for review** when crucial facts are unknown. The package does not contain a repository-specific license or privacy policy because no target repository was supplied.

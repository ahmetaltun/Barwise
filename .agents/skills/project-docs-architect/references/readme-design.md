# README architecture: write for the repository's actual users

## First-screen test

After 15–30 seconds, a new visitor should be able to answer:

1. What is this and who is it for?
2. What real problem does it solve, and what does it not do?
3. Can I try a minimal working example right now?
4. How stable/maintained is it, and where do I find help?

## Suggested story arc

1. **Name and value proposition**: a concrete sentence (`Acme CLI validates OpenAPI schemas locally`) instead of marketing (`next-gen revolutionary toolkit`). Add maturity status when material.
2. **Proof**: short truthful features, before/after, real screenshot or minimal program output. Never embed placeholder product imagery as if genuine.
3. **Quick start**: smallest safe working setup. Include runtime versions and package manager *only when validated*; show shell-specific commands as needed.
4. **How to use it**: documented options/examples, inputs and outputs, configuration, failure modes. Link advanced API/config pages.
5. **For contributors/operators**: tests, local development, deployment, architecture links as appropriate.
6. **Project health**: support and vulnerability reporting, release notes, license and contribution links; credit if relevant.

Use readable, relatively short paragraphs and examples rather than a giant marketing feature grid. Prefer one excellent copy-paste example over ten unverified examples.

## Project-type emphasis

| Project | Make the first practical example | Other high-priority content |
| --- | --- | --- |
| CLI | install + `mycli --help` + one real invocation | flags, exit codes, shell, input/output |
| Package/library | install + import/use + expected value | public API, environment support, version compatibility |
| Developer tool | realistic repo command + result | prerequisites, integrations, CI |
| SaaS/web app | demo/onboarding or dev startup | credentials, hosting, privacy, support, limitations |
| REST/GraphQL API | real HTTP request/response | auth, rate limits, error handling, schema/docs |
| Docker/IaC | dry-run or explicit safe local setup | permissions, cost, deployment, teardown/rollback |
| Mobile | verified app install/build + screenshot | permissions, compatibility, privacy, release channel |
| AI agent or LLM tool | example with permissions and expected behavior | provider cost, failure modes, security/privacy boundaries |
| ML/research | reproduce minimal experiment or inference | model/data cards, licensing, evals, citation |
| Monorepo | workspace map and fastest start per relevant package | dependency relations, per-package docs |

## Evidence hierarchy

- **Strong:** successfully run deterministic command in a safe environment; tests reflecting behavior; implementation and public API; current manifests, workflow definitions.
- **Moderate:** source configuration examined but not executed; recent official releases; repository tests not run.
- **Weak:** outdated README, TODO comments, examples that cannot be located, stale hosted page, package descriptions.

Do not mark a command verified merely because it appears in a manifest. For optional platform checks, state which OS/runtime were tested. If the repo lacks dependencies or cannot be built safely, provide the best static documentation and list verification gaps.

## Good patterns

- Bash: `sh` for portable shell; `bash` only for Bash syntax. For PowerShell, use `powershell` and appropriate commands.
- Link names: `[Security reporting](SECURITY.md)` rather than `[here](SECURITY.md)`.
- Alt text: describe what an image communicates, not just `screenshot`.
- Images: prefer repository-tracked, licensed, maintained media; avoid externally hotlinked images with uncertain availability.
- Relative docs links: make them valid from the **current file's location**.
- Badges: only meaningful, source-linked, and verifiably real. A stale green "secure" badge is worse than no badge.
- Status: mention experimental/deprecated/archived projects explicitly, but only when repo evidence supports it.
- Configuration: provide safe dummy values and explicit names. Do not paste live `.env` or secret examples that resemble genuine credentials.

## README editorial checks

- Remove duplicate "installation" sections and automatically generated empty tables of contents. GitHub already supplies an outline.
- Avoid claiming a tool is "simple," "secure," "fully tested," "production-ready," "private," or "compliant" without evidence.
- Put code behavior and limitations ahead of broad claims; use the project's naming conventions and spelling consistently.
- Keep license details short in README and link actual approved license text; **a README mention is not a substitute for a LICENSE file**.
- Don't promise a support email or response time without verified organizational commitment.
- Prioritize searchability, accessible navigation, and maintenance cost rather than a particular README word count.

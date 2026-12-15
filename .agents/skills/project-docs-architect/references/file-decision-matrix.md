# Documentation file decision matrix

The best document set depends on audience, risk, and maintenance capacity. Classify each file as **publish**, **draft/approval**, **keep**, **not applicable**, or **merge into an existing page**. Existing relevant docs take precedence over new clones. Root files should be immediately discoverable; detailed topics generally go in `docs/`. All triggers are heuristics, not definitive legal requirements.

| File / location | Trigger and reader | Required evidence / decisions | Do **not** add when |
| --- | --- | --- | --- |
| `README.md` | Virtually every project or meaningful package; first-time visitors | Verified purpose, install, usage, support links | Existing README already fits; update it instead |
| `LICENSE` or `LICENSE.md` | Code distribution, open-source plans, reuse permission | Owner-authorized license, exact authoritative text, copyright implications | License is undecided; report blocker instead |
| `SECURITY.md` | Maintained public software, hosted service, auth/crypto/sensitive data; vulnerability reporters | Real private disclosure route, supported versions if known | No safe contact is approved; provide unpublished draft and blocker |
| `CONTRIBUTING.md` | Public/community contribution process; contributors | Actual setup, lint/test commands, PR and issue practices | Private one-off repo without contributors or owner workflow |
| `CODE_OF_CONDUCT.md` | Community/discussion contributions; community members | Approved standard policy and private enforcement contact | No functioning enforcement contact or community engagement |
| `SUPPORT.md` | Users need product support distinct from bugs and disclosures | Verified forum/discussions/email/help desk | Help is covered by a short clear README section |
| `CHANGELOG.md` | Versioned deliverables or user-facing release milestones | Tags, release notes, verified issues/changes | No release history and no intention to maintain it; never invent versions |
| `PRIVACY.md` or site privacy page | Service, telemetry, accounts, user tracking, analytics, uploads, app store distribution | Data map, actual processing, controller, notice jurisdiction, approval | Pure offline code without service data collection and no other obligations (verify first) |
| `TERMS.md` / `TERMS_OF_SERVICE.md` | Hosted user-facing commercial service or access agreement | Owner-approved commercial/legal terms and applicable jurisdiction | Generic code/library; no product service terms need publication |
| `ACCESSIBILITY.md` | Public app/site, accessibility commitments, user-facing interfaces | Audited status, reporting route, reasonable scope | No actual accessibility claim or reporting plan; consider web page instead |
| `GOVERNANCE.md` | Multi-maintainer OSS, foundation, formal decision-making | Actual roles, selection and decision rules | Sole-maintainer project with simple contribution process |
| `MAINTAINERS.md` | Ownership and escalation are complex | Approved maintainer identities/roles, verified contact | Private personal information would be exposed |
| `ROADMAP.md` | Public planned work, active release strategy | Approved and non-confidential plans | Priorities are unstable or speculative; use issues/projects instead |
| `FAQ.md` | Recurring user questions with stable answers | Support/issue history | Short Q&A belongs in README or troubleshooting |
| `TROUBLESHOOTING.md` | Complex installation or operational failure modes | Known errors and verified remediation | No real failure patterns are known |
| `ARCHITECTURE.md` / `docs/architecture.md` | Multi-component system, substantial complexity | Source and deploy topology; accurate data flow | Simple package with no need for architecture diagrams |
| `API.md`, `docs/api.md`, or generated API docs | Public callable API, SDK, service | Implemented routes/schemas/examples/auth/errors | API is purely internal and covered by generated canonical docs |
| `DEPLOYMENT.md` / `docs/deployment.md` | Deployable service, infrastructure automation | Verified env var names, dependencies, migration/rollback, deployment targets | No user-managed deployment path |
| `CONFIGURATION.md` | Many settings, env vars, feature flags | Config source, defaults, safe redaction | Only a few settings fit README |
| `DEVELOPMENT.md` | Complex local dev beyond quick start | Working build/test/debug instructions | CONTRIBUTING covers it clearly |
| `MIGRATION.md` / `UPGRADING.md` | Breaking config, API, or schema upgrades | Verified before/after instructions, rollback | No upgrade path or breaking changes |
| `BACKUP_AND_RECOVERY.md` | Stateful services / operators | Data storage, restore procedure, RPO/RTO if approved | Stateless project |
| `RUNBOOK.md` / `docs/runbooks/` | On-call operated production service | Approved ops escalation, safe procedures | Public repo should not reveal production access details |
| `THREAT_MODEL.md` | Security-critical/auth/crypto/agent tooling | Scoped assets, trust boundaries, real mitigations | Will expose exploitable implementation detail or give false assurance; internal doc may be better |
| `AI_USAGE.md` / `AI_POLICY.md` | AI-generated output or automated decisions are product features | Data provider, retention, limitations, human oversight | AI tooling only used to write code, not product feature |
| `MODEL_CARD.md` / `docs/model-card.md` | Trained model or model weights are released | Intended use, evals, datasets, limits, license and risks | Merely calls external model API and provides no model artifact |
| `DATA_CARD.md` / `DATASET.md` | Research or data set distribution | Provenance, license, collection consent, schema, biases | No dataset released |
| `CITATION.cff` *(not Markdown)* | Citable academic/research software or published artifact | Authors' approved metadata, version, identifiers | No citation need or author confirmation |
| `REPRODUCIBILITY.md` | Scientific research, ML benchmark, experiment | Pinned environment, data access, seed, reproduction procedure | No reproducibility claim to support |
| `THIRD_PARTY_NOTICES.md` / `NOTICE` | Redistribution with third-party attribution obligations | Dependency/asset notices and license requirements | No applicable notices (confirmed) |
| `ATTRIBUTION.md`, `CREDITS.md` | Significant assets/contributors requiring credit | Verifiable names, permitted attribution | Duplicate license notices or automatic contributor rollups |
| `SPONSORS.md` | Established sponsor program and recognition obligations | Sponsor consent and current names | No sponsor program |
| `AGENTS.md` | Repo wants ongoing AI agent instructions | True file conventions, permitted tools, verified commands | Agent instructions already exist or are not wanted |
| `.github/ISSUE_TEMPLATE/*.yml` *(not Markdown)* | Public repo with regular issues | Supported issue types, labels, public security warning | Issues disabled or repo not on GitHub |
| `.github/pull_request_template.md` | PR contributors benefit from a shared checklist | Actual checks and change-review process | A template would be friction with no payoff |
| `.github/DISCUSSION_TEMPLATE/*.yml` *(not Markdown)* | Active GitHub Discussions | Established discussion categories | Discussions not enabled |
| `.github/FUNDING.yml` *(not Markdown)* | Approved donation/sponsor links | Actual sponsorship program | No verified funding destination |
| `.github/VULNERABILITY_REPORT.yml` *(not Markdown)* | GitHub private vulnerability reporting enabled | Verified GitHub feature and custom fields | Reporting feature not enabled or hosted elsewhere |
| `docs/index.md` | Multiple docs pages require navigation | Valid relative cross-links | Only one short README exists |

## Signals by project type

- **CLI**: inspect actual `--help`, binary/entrypoint, install paths, command output, shells, exit codes. Prioritize README quick start, options, troubleshooting, and completions only if implemented.
- **Library/SDK**: package registry/version, supported runtimes, minimal import snippet, API surface, compatibility, examples, versioning and release notes.
- **Web/mobile app**: user setup, deployment, screenshots (accessibly labeled), auth, permissions, external providers, privacy/terms decisions, data deletion support.
- **API/service**: base URL only when verified, auth, error model, pagination, versioning, rate limits, self-host instructions; security/privacy docs when the service processes data.
- **Infrastructure/IaC**: threat of destructive commands, cloud cost, IAM, prerequisites, drift, teardown, backups, secrets and deployment docs; explicit command impact warnings.
- **AI agent/LLM integration**: model/service providers, prompt-injection boundary, tool permissions, generated-output risks, telemetry, pricing/rate limits, human review; don't imply robust safety guarantees.
- **Model/dataset/research**: data/model cards, reproducibility, license of weights/data (can differ from code), citation metadata; sensitive dataset constraints.
- **Monorepo**: root README for navigation and component READMEs for independent packages; avoid copy-pasting each package's install steps into root.
- **Private enterprise**: design for internal onboarding, contacts by role, incident escalation; do not leak private URLs, security topology, or production runbooks into public docs.

## Location guidance

GitHub recognizes repository `README.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `SUPPORT.md` and other community files in supported paths; the best conventional choice for discoverability is the root (or `.github/` when intentional). GitHub also recognizes certain files under `docs/`. Keep `CITATION.cff` at the **repository root**. A site's canonical privacy notice may live on the deployed website instead of the code repository; link to it if authoritative.

**Decision example:** A local Python CLI with no network traffic but accepting outside contributions probably needs README, LICENSE (after choice), CONTRIBUTING, SECURITY with valid private reporting contact, and CHANGELOG if versioned; it usually does **not** need TERMS, a fabricated privacy policy, or architecture/deployment docs.

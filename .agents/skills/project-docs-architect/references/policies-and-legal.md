# Security, privacy, licensing, and legal/policy guardrails

These topics require source-of-truth verification and sometimes a maintainer or legal professional. The skill should **not** use generic legal boilerplate as if it matches a project.

## `SECURITY.md`: private and actionable

Gather: supported versions or maintenance status; product/security issue scope; reporting contact; whether the actual GitHub repository has **private vulnerability reporting enabled**; desired responsible disclosure process; confirmed timeframe expectations if any. A `SECURITY.md` file does *not* enable GitHub private vulnerability reporting by itself. Do not point reporters at a public issue tracker for sensitive details. Avoid claiming end-to-end encryption, bug bounties, CVE issuance, or 90-day commitments unless approved. If a private reporting route is unknown, produce a private draft with a prominent blocker rather than a deceptive published policy. A website `/.well-known/security.txt` is a **separate** machine-readable mechanism, not a substitute for repository docs.

A good policy explains what to include (affected versions, minimal repro, impact, safe contact details), how the team coordinates disclosure, the boundaries of scope, and how reporters should avoid collecting others' data. Link real release advisories when available. Keep response-timing promises realistic and reviewed.

## `PRIVACY.md` and privacy notices

A repo's privacy statement can concern its **maintained online service** even when source code contains no analytics. A package processing data locally may have a very different profile. Examine backend, hosting, logging, telemetry, authentication, cookies, payment/analytics, SDKs, third-party processors, support email, crash reports, storage, backups, AI provider transmissions, data deletion, and regional availability. Distinguish controller, processor, and independent operators when legally relevant; do not assume which role applies.

For each relevant data processing purpose, gather:

| Information | Evidence to seek |
| --- | --- |
| Controller/operator and privacy contact | Legal name, business contact, DPO if appointed |
| Data categories and sources | Forms, API payloads, events, auth, logs, cookies, device identifiers, user uploads |
| Purposes and lawful basis | Actual product and legal decisions; don't assign GDPR basis by guess |
| Processors, recipients and transfers | Hosting, monitoring, analytics, payments, email, AI providers, geographic flow |
| Retention/deletion | Configuration, database TTL, backup practices, account deletion process |
| User rights and complaints | Applicable regimes, functional request channels, supervisory authority where required |
| Automated decisions and profiling | What the system does, significance, human intervention where relevant |
| Effective date and changes | Approved publication details and change process |

**Block publication** of an external privacy notice when material facts about data flows, entity identity, legal basis, or contact are missing. Mark as `needs maintainer/legal review` instead. A mere `PRIVACY.md` does not establish GDPR, UK GDPR, CCPA/CPRA, or app-store compliance. Do not claim "we do not collect any data" merely from repository code; deployment analytics, host logs, and third parties may collect data.

For customer-facing services, ask whether a **canonical hosted privacy URL** exists and link to it; duplicating policies can cause drift. Where the user expressly wants a markdown source of the notice, document its publication workflow.

## `LICENSE`: do not choose rights on behalf of owners

Check existing `LICENSE`, `COPYING`, SPDX manifest fields, source-file SPDX headers, package metadata, third-party assets, git history, and contribution terms. Where they conflict, **escalate** instead of reconciling by guessing. If a license is selected by the copyright holder, use the complete exact current license text from an authoritative source, preserve its required notices, and update metadata consistently. Do not casually edit boilerplate legal text.

Useful discussion for maintainers (not an automatic selection): MIT (short permissive), Apache-2.0 (permissive with express patent grant), GPL (copyleft obligations), or custom/proprietary terms. Compatibility with dependencies, dual-licensing, patents, corporate approval, code vs content vs data vs model weights, and outside contributions may affect the decision. Open source cannot be inferred from the fact that a GitHub repository is public. No license generally means others lack broad default reuse permissions beyond platform-specific rights.

Use an exact [SPDX license identifier](https://spdx.org/licenses/) when one exists. For detailed file-level licensing, consider the [REUSE specification](https://reuse.software/spec/). Include attribution/`NOTICE`/third-party license files as the actual dependencies and redistributed assets require.

## `CODE_OF_CONDUCT.md`

Prefer an adopted, complete, maintained code of conduct such as [Contributor Covenant](https://www.contributor-covenant.org/version/2/1/code_of_conduct/), with required attribution and a tested confidential enforcement contact. Pick a version deliberately; do not mix text from different versions. Confirm moderators can process complaints and privacy handling. A generic placeholder email is not a viable enforcement process.

## `TERMS.md` / `TERMS_OF_SERVICE.md`

Terms of service, refunds, subscriptions, warranties, availability commitments, liability, age eligibility, and dispute provisions have commercial and legal impact. Draft only from approved facts or owner instructions; flag for legal review. For OSS, avoid fabricating a separate ToS simply because the repo is public. Keep acceptable use policies separate when the service truly has such requirements.

## `ACCESSIBILITY.md`

State tested scope/known barriers and a contact for access needs. Do not claim WCAG conformance, certifications, or audit results without documented evidence. A published accessibility statement is a commitment that must match reality.

## Research sources

For authoritative and current legal references see [research sources](research-sources.md), especially GDPR Articles 12–14 and regulator guidance; consult qualified counsel for jurisdiction-specific wording. This skill supplies drafting safeguards, **not** legal advice.

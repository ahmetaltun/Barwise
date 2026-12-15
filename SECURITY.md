# Security Policy

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues or discussions.

Instead, submit a confidential report using **GitHub Private Vulnerability Reporting**:

- **Report privately:** [Open a private security advisory](https://github.com/ahmetaltun/Barwise/security/advisories/new)

### What to Include

To help reproduce and assess the issue quickly, please include:

- Affected Barwise version (`Barwise.app` version and build number) and macOS 27 build (`sw_vers`).
- Clear steps to reproduce or a minimal proof of concept.
- Security impact assessment (for example: privilege boundary, Accessibility/event-tap abuse, plist corruption, or Sparkle update verification).
- Any suggested mitigation or patch, if you have one.

Avoid accessing or collecting other users' data while testing.

## Supported Versions

Security fixes are prioritized for the latest `1.x` release line on **macOS 27 (Golden Gate, Apple Silicon `arm64`)**.

## Scope

In scope for Barwise security reports:

- **`Barwise.app` and `barwise-core`:** Memory safety, binary plist parsing/patching (`plist_store`), WAL recovery journal integrity, and JSON `.barwise.json` import validation.
- **Permissions & OS boundaries:** Least-privilege Accessibility / System & App Protection Override handling, demand-driven `CGEventTap` lifecycle, and explicit two-file security-scoped bookmarks.
- **Software update supply chain:** Sparkle `appcast.xml`, EdDSA (Ed25519) signature enforcement, Developer ID code signing, and notarized DMG artifacts published under [`ahmetaltun/Barwise/releases`](https://github.com/ahmetaltun/Barwise/releases).

## Disclosure Process

Maintainers review private advisories on a best-effort basis, coordinate remediation and release timing with the reporter, and publish release notes (and a GitHub Security Advisory when appropriate) once a fix is available. Barwise is a free, open-source project and does not currently offer a monetary bug bounty program.

# Documentation QA and acceptance gate

## Four-stage review

### A. Inventory and accuracy

- [ ] Every project fact is traceable to code/config, verified execution, an up-to-date authoritative site, or confirmed owner instruction.
- [ ] Names, installation methods, version constraints, workspace paths, supported OS/runtime, and package registry links match actual project state.
- [ ] First runnable example provides an observable result; syntax and working directory are clear.
- [ ] The README explains audience and purpose in the opening screen.
- [ ] No unsupported claims about security, correctness, privacy, performance, or compatibility.
- [ ] No secrets, private tokens, production hostnames, personal contact data, or internal infrastructure accidentally appear.
- [ ] Public URLs and badges are confirmed or omitted; relative links resolve.

### B. File selection and policy consistency

- [ ] Each new file has a clear reader and use case; no redundant or empty pages.
- [ ] LICENSE text, manifest SPDX, README license line, and third-party notices align, or gaps are reported.
- [ ] Privacy notice covers actual collected/processed data and third parties or is withheld for approval.
- [ ] Security reporting channel is real, private and workable; `SECURITY.md` is not falsely described as enabling private advisories.
- [ ] Support, moderation, governance, disclosure, maintenance, and response promises are authorized.
- [ ] All policy contacts and supported-version claims are owner-approved, not invented.
- [ ] Existing docs preserve author intent and required attributions; no automatic deletion of prior license/policy language.

### C. Presentation and accessibility

- [ ] Headings are hierarchical and descriptive; code fences have appropriate language tags.
- [ ] Code and commands are copy-pastable and use safe example values.
- [ ] Screenshots/images are current, have meaningful alt text, and are licensed for inclusion.
- [ ] README is short enough to scan; deep technical docs live in linked pages.
- [ ] Navigation and internal links work both locally and on GitHub; no placeholder URLs remain.
- [ ] Terminology, path capitalization, versions, and product names are consistent.

### D. Verification report

Record a table like:

| Item | Method | Result | Evidence or explanation |
| --- | --- | --- | --- |
| Install command | execution / static / not tested | pass / fail / unverified | environment and commands |
| Quick start | execution / static / not tested | pass / fail / unverified | output/constraints |
| Local links | `scripts/lint_docs.py` | pass / fail | count and paths |
| Security contact | owner confirmation / source | confirmed / pending | where documented |
| License | owner confirmation + files | aligned / pending | SPDX + exact file |
| Privacy facts | data flow audit + owner review | approved / draft / n/a | applicable service |

Run the offline lint:

```sh
python3 <skill-dir>/scripts/lint_docs.py --root <project-root> --strict
```

This detects many broken relative links and draft placeholders but does not establish legal compliance or internet link validity. If setup might create cloud resources, modify data, incur costs, or expose secrets, **do not execute without informed approval**.

## Severity guide

- **Blocker:** published fake license/contact/claims, exposed secret, unverified policy required as a legal notice, unsafe or wrong installation commands.
- **Major:** broken primary quick start, misleading features/support, broken critical links, conflicting version information.
- **Minor:** typos, redundant sections, awkward heading, extra but harmless explanation.

## Final agent response format

1. **Summary:** user-facing improvement achieved.
2. **Files:** list changed/created/kept/deferred/not applicable with one reason each.
3. **Verification:** what was actually run; exact failures; static-only limitations.
4. **Owner decisions:** at most the few consequential pending questions, with context and suggested choices, without making the choice for the owner.

For audit-only requests provide a proposal/diff instead of edits. If access to the repo was not supplied, explain that the reusable skill was built but project-specific file selection requires running it in the repo.

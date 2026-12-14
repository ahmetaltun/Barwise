---
description: Enforces Barwise's continuous learning and self-improvement workflow across sessions and VM test runs.
---

# Continuous Learning & Improvement Rule

1. **Check prior lessons before coding:**
   - Before modifying `MenuBar`, `Accessibility`, `plist_store`, `Overlay`, `SecondaryBar`, or build scripts, check `docs/mistakes.md` and `docs/learnings.md` for known pitfalls and verified VM facts.
2. **Record every mistake immediately:**
   - Whenever a compilation error, UniFFI mismatch, broken assumption, or VM runtime bug occurs, append a concise post-mortem entry (`M-XXX`) to `docs/mistakes.md` including Symptom, Root Cause, Fix, and a concrete Prevention Rule.
3. **Separate research from VM-verified facts:**
   - Tag every entry in `docs/learnings.md` with `[Research]`, `[Hypothesis]`, or `[Verified in VM — macOS 27.x (build)]`.
   - When the user shares macOS 27 VM test results, immediately update `docs/learnings.md` to promote confirmed hypotheses or correct disproved ones.
4. **Promote recurring patterns:**
   - If the same class of mistake occurs twice or a VM test uncovers a critical platform constraint, add a crisp rule to `docs/guard-rails.md` or `.agents/rules/`.
5. **Maintain momentum & freshness:**
   - Update checkboxes in `docs/roadmap.md` upon completing work items.
   - Run `graphify update .` after structural or code changes.
   - Use the project-local `continuous-learning` skill (`.agents/skills/continuous-learning/SKILL.md`) at the end of substantial milestones or VM test cycles.

---
name: continuous-learning
description: >-
  Run a structured continuous-learning retrospective after completing a milestone,
  fixing a bug, or receiving macOS 27 UTM VM test feedback. Updates docs/mistakes.md,
  docs/learnings.md, docs/roadmap.md, and promotes recurring lessons to guard-rails.
---

# Continuous Learning & Improvement Skill

Invoke this skill after any bug fix, VM test cycle, architectural surprise, or completed roadmap milestone.

## Steps

1. **Audit what happened during the task or VM test:**
   - Did anything fail unexpectedly (build, UniFFI, plist schema, AX behavior, overlay z-order, TCC/signing)?
   - Did we empirically prove or disprove any `[Research]` or `[Hypothesis]` item from `docs/learnings.md` or `docs/macos27-research.md`?
2. **Update `docs/mistakes.md` (if any failure or wasted turn occurred):**
   - Append a numbered entry (`M-XXX`) with: Date, Source (`[Host Build]` or `[VM Test — macOS 27.x (build)]`), Area, Symptom, Root Cause, Fix, and concrete Prevention Rule.
3. **Update `docs/learnings.md` (if any new technical fact was verified):**
   - Add a new `L-XXX` entry or upgrade an existing `[Research]` / `[Hypothesis]` entry to `[Verified in VM — macOS 27.x (build)]`.
   - Mark any disproved hypothesis clearly as superseded so future sessions do not rely on stale notes.
4. **Promote high-impact or recurring rules:**
   - If a lesson represents a hard invariant (or occurred more than once), distill it into a short rule in `docs/guard-rails.md` or `.agents/rules/`. Keep rule files concise and avoid duplicating prose.
5. **Sync roadmap & code graph:**
   - Check off completed tasks in `docs/roadmap.md`.
   - Run `graphify update .` at the workspace root so the code knowledge graph stays current.
6. **Report briefly:**
   - Summarize which docs/rules were updated so the user has full visibility into how the project's memory improved.

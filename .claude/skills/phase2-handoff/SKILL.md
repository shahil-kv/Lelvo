---
name: phase2-handoff
description: Wrap up a Phase 2 task cleanly before ending a session or running /clear. Updates PROGRESS.md, PLAN.md checkboxes (only with proof), and QUESTIONS.md.
---

Run before ending any Phase 2 session:

1. Verify proof: only tick `[x]` in `docs/phase2/PLAN.md` (`Core | iOS | macOS | Android`) for work whose verification command (`verify`, `android-verify`, or `Scripts/build.sh test`) actually passed in this session.
2. If you touched `Shared/` or `Packages/`, confirm `rules-reviewer` has run before committing.
3. Log any unresolved decision in `docs/phase2/QUESTIONS.md` (`ID | Phase | Question | Recommendation | Pending`) instead of guessing.
4. Update `docs/phase2/PROGRESS.md`:
   - Refresh **Resume here** (current phase, task, branch, last commit, check status, exact next step, blockers).
   - Clear or update **Active Claims**.
   - Append a 1-line entry to **Session Log** (`YYYY-MM-DD (<agent>): ...`). Keep `PROGRESS.md` under 150 lines.
5. Check `git status` and tell the user the branch is ready for `/clear` or the next session.

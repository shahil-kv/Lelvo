---
name: phase2-resume
description: Resume Phase 2 work cleanly in a fresh session. Reads only the current state, active task, and required contracts before claiming work.
---

Follow this order and do not read unrelated docs:

1. Read `docs/phase2/PROGRESS.md` (**Resume here** and **Active Claims**).
2. Read the active phase and task in `docs/phase2/PLAN.md` (check `Locked Decisions` so you never contradict them).
3. If the task references a phase spec (`docs/phase2/phase-N-*.md`), `docs/phase2/CONTRACTS.md`, or `docs/CLOUD_FORMAT.md`, read only the referenced section.
4. Check `docs/phase2/QUESTIONS.md` for any open blocker on the task. If blocked, stop and ask the owner.
5. Claim the task in `docs/phase2/PROGRESS.md` (`in progress: <agent>, <date>`) before editing code. If another agent holds a claim on the same branch, use a separate git worktree.
6. Report a 3-line summary of what you are resuming and the exact verification command you will run when done.

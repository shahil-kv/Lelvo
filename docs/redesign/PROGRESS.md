# Redesign Progress (1.5.0 — Studio Craft)

Keep this file short (< 120 lines). Any agent (Claude, Gemini, or Antigravity) reads **Resume here** first, claims a task before coding, and updates **Resume here** + **Session Log** before ending.

Full roadmap and visual rules: [`docs/redesign/PLAN.md`](PLAN.md).

## Resume here

- **Current Phase:** Phase 0 (In progress — **0.1 done**: 8 open-source UI/UX skills installed locally in `.agents/skills/` and wired into `.claude/rules/ui.md`; branch `redesign/1.5.0` created from `1.4.3` @ `c9648dc`)
- **Next immediate task:**
  1. **Phase 0.2–0.3:** Capture Before screenshots (Light + Dark) of Onboarding, Backup, Settings, Photos, Collections, Viewer.
  2. **Phase 1 + Phase 2:** Start with `DesignSystem.swift` + `BackupDashboardView.swift` (fixes the misaligned `Back up now` button, duplicate cloud icon, 2×2 dark KPI cards, and premature `Keep iPhone awake` card).
- **Blocked on:** Nothing — ready to begin Phase 0.2/1/2 on `redesign/1.5.0`.

## Phase Checklist

| Phase | Scope | Status |
|---|---|---|
| Phase 0 | Free HIG skills, reference study, Before screenshots | Pending |
| Phase 1 | Design System (`DS`), color restraint, aligned `PrimaryActionButton` | Pending |
| Phase 2 | Backup Tab (`BackupDashboardView`) redesign | Pending |
| Phase 3 | Onboarding & Storage Chooser (`OnboardingView`, `TurnOnBackup`) | Pending |
| Phase 4 | Settings & sub-screens (`SettingsView`, `StorageSettingsView`, etc.) | Pending |
| Phase 5 | Photos timeline, Collections, Search & Viewer final 5% polish | Pending |
| Phase 6 | macOS + Android M3 parity, Before/After audit, ship `1.5.0` | Pending |

## Active Claims

| Task | Agent | Date | Branch |
|---|---|---|---|
| None yet | — | — | — |

## Before / After Screenshot Log

| Screen | Before | After | Verified (Light / Dark / A11y) |
|---|---|---|---|
| Backup (Pending) | Captured by user (2026-12-17) | — | — |
| Backup (Running / Complete) | — | — | — |
| Onboarding (Welcome / Chooser / Passphrase) | — | — | — |
| Settings (Root / Backup Options / Storage) | — | — | — |
| Photos / Collections / Viewer | — | — | — |

## Session Log

- **2026-12-17:** Audited uploaded iOS 26 Backup screenshot and codebase (`BackupDashboardView`, `OnboardingView`, `SettingsView`, `DesignSystem`). Researched free Mobbin alternatives (Lazyweb, VP0, Screenlane, UX Archive) and free open-source SwiftUI/HIG agent skills (`heyimjames/ios-design-skills`, `twostraws/Swift-Agent-Skills`, `dickwu/apple-design-skill`, `wshobson/agents`). Created `docs/redesign/PLAN.md` and `docs/redesign/PROGRESS.md` for a structured Phase 0 → Phase 6 redesign targeting `1.5.0`.

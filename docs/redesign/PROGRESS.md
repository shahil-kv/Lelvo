# Redesign Progress (1.5.0 — Studio Craft)

Keep this file short (< 120 lines). Any agent (Claude, Gemini, or Antigravity) reads **Resume here** first, claims a task before coding, and updates **Resume here** + **Session Log** before ending.

Full roadmap and visual rules: [`docs/redesign/PLAN.md`](PLAN.md).

## Resume here

- **Current Phase:** Phases 1–6 implemented & verified (builds + tests green on Core, iOS, macOS, Android) on branch `redesign/1.5.0`.
- **Build & test status (verified 2026-12-17):**
  - `Scripts/build.sh test` — **passed**
  - `Scripts/build.sh ios` — **BUILD SUCCEEDED**
  - `Scripts/build.sh mac` — **BUILD SUCCEEDED**
  - `cd android && ./gradlew :app:compileDebugKotlin --no-daemon` — **BUILD SUCCESSFUL**
- **Next immediate task:**
  - Visually review the updated screens on physical iPhone / iOS Simulator (Light + Dark + Dynamic Type) and Android, capture After screenshots for the PR, and bump to `1.5.0` when ready to release.
- **Blocked on:** Visual device sign-off by owner.

## Phase Checklist

| Phase | Scope | Status |
|---|---|---|
| Phase 0 | Free HIG skills installed in `.agents/skills/`, wired in `.claude/rules/ui.md`, Before audit | Done |
| Phase 1 | Design System (`DS`), borderless iOS surfaces, optically centered `PrimaryActionButton`, monochrome toolbar chrome | Done |
| Phase 2 | Backup Tab (`BackupDashboardView`): fixed button centering, removed duplicate cloud icon, replaced 2×2 KPI grid with compact native summary strip, hid `Keep awake` unless running | Done |
| Phase 3 | Onboarding & Storage Chooser (`OnboardingView`, `TurnOnBackup`, `HowBackupWorksSheet`): removed SF Symbol squircles & orange-bordered warning box, unified `PrimaryActionButton` | Done |
| Phase 4 | Settings & sub-screens (`SettingsView`, `SettingsParts`): removed `sparkles` icons, tightened `AccountCard` and `ToolLabel` (28pt), trimmed verbose row subtitles | Done |
| Phase 5 | Cross-screen audit (removed remaining `sparkles` icons and off-center `borderedProminent` list buttons) | Done |
| Phase 6 | macOS (`MacSettingsView`, `MainWindowView`) + Android Material 3 (`BackupScreen` tonal summary strip) parity + full 4-platform build & test verification | Done |

## Active Claims

| Task | Agent | Date | Branch |
|---|---|---|---|
| Owner visual review on device (Light / Dark / A11y) & 1.5.0 release | Ready for review | 2026-12-17 | `redesign/1.5.0` |

## Before / After Screenshot Log

| Screen | Before | After | Verified (Light / Dark / A11y) |
|---|---|---|---|
| Backup (Pending) | Captured by user (2026-12-17) | Pending device capture | Pending |
| Backup (Running / Complete) | — | Pending device capture | Pending |
| Onboarding (Welcome / Chooser / Passphrase) | — | Pending device capture | Pending |
| Settings (Root / Backup Options / Storage) | — | Pending device capture | Pending |
| Photos / Collections / Viewer | — | Pending device capture | Pending |

## Session Log

- **2026-12-17 (Session 6 — Ente-style Help & Support + monochrome social footer):**
  - `AppLinks.swift` & `HelpScreens.kt`: added clean tracking-free links for Telegram, WhatsApp community, Instagram (`lelvo.app`), X (`shahileee`), and GitHub (`shahil-kv/Lelvo`).
  - `SettingsView.swift`, `SettingsParts.swift` (iOS & macOS) and `SettingsScreen.kt` + 5 vector drawables (Android): consolidated the 5–6 row Help section into 2 clean rows (**Help & support** → Guides, Telegram/WhatsApp communities, Feedback; and **About**), and added an Ente-style monochrome social icon row centered above the version footer.
- **2026-12-17 (Session 5 — Android Settings parity):**
  - `SettingsScreen.kt` & `DesignTokens.kt` (Android): replaced `ic_auto_awesome` (sparkles) with `ic_photo_library` on Memories, trimmed verbose Settings subtitles to match iOS/macOS, and removed artificial hairline `BorderStroke` from `LelvoSectionCard` so Settings cards use pure Material 3 tonal elevation.
- **2026-12-17 (Session 4 — 3-page Welcome Intro redesign):**
  - `IntroView.swift` (iOS & macOS) and `IntroScreen.kt` (Android): streamlined the Welcome Intro from 5 pages to 3 focused pages (1. Drifting `PhotoWall` Hook → 2. Interactive `SealArt` Encryption → 3. Photo Access & Your Memories), removing the SaaS comparison table (`ComparePage`) and rainbow bento grid (`FeaturesPage`), and replacing the boxed `64×64`/`56dp` pre-permission icon tile with a bare hierarchical glyph.
- **2026-12-17 (Session 3 — Wave 2 cross-platform polish):**
  - `IntroView.swift`: refined `PageHeader` display tracking (`-0.4`) across the 5-page Welcome Intro.
  - `SettingsView.swift` (`StorageSettingsView`): Apple iPhone Storage-style pill-clipped segmented storage bar (`12pt`) with crisp dot legend rows.
  - `MacBackupView.swift`: removed duplicate icon badge overlay on `CatchingMark` next to `StatusPill`.
  - `OnboardingKit.kt` & `StorageChooserSheet.kt` (Android): replaced 64dp/56dp tinted icon squircles with clean bare 36dp Material 3 vector glyphs and removed artificial hairline border on `TurnOnBackupCard`.
- **2026-12-17 (Session 2 — Phases 1–6):** Executed full Studio Craft redesign across iOS, macOS, and Android on `redesign/1.5.0`:
  - `DesignSystem.swift` & `SettingsButton.swift`: added optically centered `PrimaryActionButton`, removed artificial hairline borders from iOS `SurfaceCard`/`MetricTile`, set monochrome `.primary` tint on toolbar chrome.
  - `BackupDashboardView.swift`: replaced `Label`-in-`borderedProminent` CTAs with `PrimaryActionButton` (fixes off-center `"Back up now"`), removed duplicate cloud icon from `statusHeader`, replaced 2×2 dark KPI grid with compact 1-row native `Library` summary strip, hid `Keep iPhone awake` until actively running, replaced `sparkles` with `book.pages` / `star.fill`, tightened `ToolLabel` to 28pt Apple Settings proportions.
  - `OnboardingView.swift`, `TurnOnBackup.swift`, `HowBackupWorksSheet.swift`: replaced repeated 64×64 tinted SF Symbol squircles with clean hierarchical glyphs, replaced orange-bordered `PassphraseSetup.warning` box with calm native grouped surface, unified Storage Chooser CTA on `PrimaryActionButton`.
  - `SettingsView.swift`, `SettingsParts.swift`, `MacSettingsView.swift`, `MainWindowView.swift`: removed all `sparkles` icons, tightened `AccountCard` (48pt) and trimmed verbose Settings subtitles.
  - `BackupScreen.kt` (Android): replaced 2×2 `LelvoMetricTile` grid with a clean Material 3 `surfaceContainerLow` horizontal summary strip (`SummaryStatColumn`).
  - Verified all unit tests + iOS, macOS, and Android builds green.
- **2026-12-17 (Session 1 — Plan & Skills):** Audited uploaded iOS 26 Backup screenshot and codebase. Installed 8 free open-source UI/UX skills locally in `.agents/skills/` and created `docs/redesign/PLAN.md` and `docs/redesign/PROGRESS.md`.

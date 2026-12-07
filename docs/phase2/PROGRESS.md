# Phase 2 Progress

Keep this file short (< 150 lines). Any agent (Claude or Gemini) reads **Resume here** first after `/clear`, claims a
task before coding, and updates **Resume here** plus the session log before ending.

## Resume here

- **Phase:** 3 of 8 (Google Drive code complete — Debug-only; waiting on live/40k tests & Release flip). Phase 1
  (Onboarding), Phase 2 (Storage abstraction), and Phase 3 Drive stage 1 + stage 2 parity (incl. multi-device Recently
  Deleted, Favorites, Albums, and Locked Folder notes on Drive) are built on Core, iOS, macOS, and Android.
- **Branch:** `phase2` (synced to `main` @ `80a79e1` — `phase2` had been squash-merged into `main` at `470b332`, so `phase2` now includes all `1.1.0`–`1.2.2` releases plus Drive P0/P1 audit fixes ready to commit).
- **Build & test status (verified 2026-12-07):**
  - Swift core (`Scripts/build.sh test`): **708/708 pass** (98 suites)
  - iOS (`Scripts/build.sh ios`) & macOS (`Scripts/build.sh mac`): **build succeeded**
  - Android (`:core:test`, `:data:testDebugUnitTest`, `:app:assembleDebug`, `:data:compileReleaseKotlin`): **all pass**
- **In the uncommitted working tree (2026-12-01):**
  - **Phase 3 Drive stage 2 parity (Swift + Kotlin):** Recently Deleted (`CGT1E:`) and Favorites/Albums/Locked Folder
    (`CGM1E:`) multi-device notes on Google Drive using §10.4 `DriveFormat.OrderKey` (`createdTime`, then UTF-8 file id),
    stored by `objectId` (`LibraryStore` on Apple; Room v6→v7 `MIGRATION_6_7` on Android), sent via `provider.put` with
    opaque `.cg` names + SHA-256 confirmation, read in `scanDrive`, pruned on `followDriveChanges`, confirmed/deleted by
    `note.ref`, and unit-tested (`TrashLogTests`, `MetaLogTests`, `DriveNotesOrderTest`). Settings library switching for
    Drive already wired on iOS, macOS, and Android.
  - **Edge-case audit & fixes (F1–F9, P1–P7, N1–N5)** on Swift + Kotlin (`EDGE_CASES.md`, `PRIOR_ART.md`): F1 Drive
    header second copy in folder `appProperties` + auto-repair (`format2-drive.json` `headerCopy`), F2 generated folder
    IDs, F3 late checksum wait (~7 s), F4 captive portal / Play services transient wait, F5 unreadable Keychain wait, F6
    `noLibrary` doesn't stop a run, F7 streaming ranged reads, F8 `describeAll` batch listing, F9 Drive change-list sync
    for external deletes, P1 Background App Refresh card, P2/P4 explicit shared-album & burst rules, P3/P6 Live Photo &
    video date round-trip on sim, P5 Save to Files fallback, P7 boot-clock Locked Folder grace, N1–N4 fixes.
  - **Settings redesign + Delete library** (approved preview `claude.ai/artifact/Lu4iWBmnzzMfx6HW8gtDRx`):
    `StorageProvider.removeLibrary()` (Telegram channel delete if permitted; Drive folder moved to trash, Q14), account
    card, Privacy/Photos/Your data/Help/Account groups, Change storage, Danger zone (`DeleteLibraryView` /
    `DeleteLibraryScreen` with review → type name → device lock).
  - **UI & gallery polish:** Search suggestions/home (`SearchSuggestions`, `SearchHomeView`, `SearchTiles`), album
    headers (`AlbumHeaderView` / `AlbumHeader.kt`), design tokens (`DesignSystem.swift` / `DesignTokens.kt`), `ImportSourcesView`,
    and easy access to `Save All to Photos`.
- **Next steps / what's open:**
  1. **Commit hygiene:** run `rules-reviewer` on the 158-file uncommitted diff, then split and commit logically on `phase2`.
  2. **Owner device & live checks:**
     - Phase 2 **2.7** real-Telegram check on iPhone ("Lelvo Trace") and Android (`Pixel_9`), plus re-sign in "Lelvo QA" sim.
     - Live Drive E2E + both **Delete library** paths (Telegram test account + Drive) + Android `DriveLiveConformanceTest`
       (after Google consent on `Pixel_9`).
     - Phase 1 Release animation-hitch trace on iPhone 12-class device & Mac.
  3. **Phase 3 remaining (non-code / release gating):** **3.8** 40k-photo Drive benchmark & hitch traces, **3.9**
     update `PRIVACY.md` (Google Limited Use statement) + store review notes + flip Drive on in Release (owner approval).
  4. **Open questions (`QUESTIONS.md`):** **Q1** (when to update `docs/not-planned.md`) and **Q15** (Plus/Pro feature
     list for the Settings plan row).
- **Blocked on:** nothing for engineering/commits; live Telegram/Drive device checks and Q1/Q15 wait on the owner.

## Active Claims

| Task | Agent | Date | Branch / Worktree |
|---|---|---|---|
| Review & commit uncommitted batch; Drive stage 2 parity | Unclaimed (ready for next session) | 2026-12-01 | `phase2` |

## Session Log

- **2026-12-07 (Gemini):** Synced `phase2` cleanly to `main` (`80a79e1`, bringing in `1.1.0`–`1.2.2`), locked **Q15**
  (**Free** = 1 library on Telegram OR Google Drive; **Plus** = multi-copy, multiple libraries, Smart search/OCR,
  Locked Folder, Smart cleanup, Desktop folder backup, S3/WebDAV/NAS, Encrypted share links; **Pro** = Lelvo Cloud) in
  `QUESTIONS.md` and `marketing/PRO_STRATEGY.md`, and completed full Apple + Android Telegram-hardcoding / Drive audit.
  Fixed all P0/P1 Drive bugs on both platforms (`LockedFolderStore` keying by `location.key`, `LibrarySnapshots` /
  `LibraryChoices` keyed by `location.key`, `scanDrive(full:)` stale note pruning + `followDriveChanges` trash sync,
  Android `Duplicates.removeCloudDuplicates` using `allRefs`, Android `LibraryScanner.merge` reading queued meta by
  `location.key`, `DriveUploadSessionFile` backup exclusion + reset cleanup, `TakeoutImporter` Drive part limit,
  bypassing Telegram upload pacing on Drive, and provider-neutral error/UI copy). All Swift/iOS/macOS/Android builds
  and unit tests pass.

- **2026-12-01 (Gemini):** Audited repo state and verified all builds/tests green (Swift core 684/684, iOS & macOS clean,
  Android `:core:test` + `:data:testDebugUnitTest` + `:app:assembleDebug` pass). Refreshed `PROGRESS.md`, `PLAN.md`, and
  stale `EDGE_CASES.md` rows to match actual progress (8 commits on `phase2` + 158 uncommitted files).
- **2026-12-01 (Claude):** Settings redesign + Delete library (`StorageProvider.removeLibrary()`, `DeleteLibraryView` /
  `DeleteLibraryScreen`, Danger zone, Q14). Tests: Swift `DriveProviderTests`, `LibraryDeletionTests`; Kotlin
  `StorageProviderTest`. iOS/Mac/Android build with 0 warnings.
- **2026-12-01 (Claude):** Fixed remaining `EDGE_CASES.md` items on Swift + Kotlin with tests: F1 (header second copy in
  Drive `appProperties` + repair), F7 (streaming ranged reads), F8 (`describeAll`), F9 (Drive change-list deletes),
  P2/P4/P6/P7, N1–N4. Simulator Live Photo + video round-trip verified (`-QALocalRoundTrip`). "Lelvo QA" sim Telegram
  session expired externally (owner to sign in again).
- **2026-12-01 (Claude):** Fixed `EDGE_CASES.md` F2–F6, P1, P5 on Swift + Kotlin; made `Save All to Photos` easy to find
  on iOS/Mac/Android; added Immich + Ente comparison to `PRIOR_ART.md` and full ~150-row audit in `EDGE_CASES.md`.
- **2026-12-01 (Claude):** Reviewed Gemini's uncommitted Swift Drive/sync changes (no rule breaks; fixed `TrashSync` Drive
  poll not restarting after library switch).
- **2026-11-30 (both):** Completed Phase 0 groundwork, Phase 1 onboarding (5-page provider-neutral intro + no-storage
  timeline + chooser on iOS/Mac/Android, Q3–Q7), Phase 2 storage abstraction (`StorageProvider`, `TelegramProvider`,
  `provider-conformance.json`, index migration v5→v6 / 40k tests, 2.8 cross-review), and Phase 3 Drive foundation:
  spikes closed (Q8–Q13, `#148` `play-services-auth`, `#149` Format v2 `CLOUD_FORMAT.md` §10 + `format2-drive.json`),
  Swift + Kotlin `DriveProvider` + `KeptPart` + `LibraryLocation` + Drive stage 1 library & chooser UI (committed up to
  `80e18d1` on `phase2`). Live Drive conformance passed on Mac (42.6 s).

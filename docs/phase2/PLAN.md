# Phase 2 Plan

Engineering plan for Lelvo Phase 2 (multi-provider backup, plans/entitlements, sharing, and Lelvo Cloud).
Pricing and business notes stay in untracked `marketing/`. Detailed specs (`phase-N-*.md`) are written just before each
phase starts—never all up front.

## Locked Decisions

Decisions change only with owner approval and a dated reason.

| ID | Date | Decision |
|---|---|---|
| D-001 | 2026-11-30 | Phase 2 engineering docs live publicly in `docs/phase2/` on the `phase2` branch; business and pricing stay in untracked `marketing/`. |
| D-002 | 2026-11-30 | Format v2 (metadata for non-Telegram providers) lives in `docs/CLOUD_FORMAT.md` + `docs/test-vectors/`. `CONTRACTS.md` never duplicates the storage format. |
| D-003 | 2026-11-30 | Provider conformance tests are shared JSON scenarios (`docs/test-vectors/provider-conformance.json`) executed by both Swift (`Packages/LelvoCore`) and Kotlin (`android/`). |
| D-004 | 2026-11-30 | Phase 2 (storage-provider abstraction) lands on `main` without a feature flag so Release and Debug run the exact same Telegram path. New providers (Google Drive and later) stay behind a debug-only flag (`#if DEBUG` / Android debug) until ready to ship. |
| D-005 | 2026-11-30 | **One app on three platforms, native to each.** Every feature ships on Core, iOS, macOS, and Android. UI on iOS/macOS follows Apple HIG (Photos, Settings); UI on Android follows Material 3 / Google Photos / native Android conventions—never a direct iOS port. |
| D-006 | 2026-11-30 | **Agent discipline:** Read `PROGRESS.md` first; claim a task before coding; never guess a decision (log in `QUESTIONS.md` and stop that task); look up external APIs in official docs and cite URLs in `phase-N-*.md`; never tick a box without command proof in the session; run `rules-reviewer` before commits touching `Shared/` or `Packages/`; merge `main` into `phase2` weekly. |
| D-007 | 2026-11-30 | **Onboarding comes first (Phase 1)** and is provider-neutral: Lelvo is "one app for every photo"; storage is a choice made inside the app. Storage layer and later phases shift down one number. |
| D-008 | 2026-11-30 | **No sign-in, registration or account creation in onboarding.** Users reach the app first; storage sign-in starts from "Turn on backup". |
| D-009 | 2026-11-30 | **Store-safe by design.** Before a feature is specced, check it against the App Store Review Guidelines and Google Play policies and record the result in its `phase-N-*.md`. Copy and the UI show only what ships in that build (no disabled "coming soon" rows; no "unlimited", "free storage" or "never lose"). |
| D-010 | 2026-11-30 | **End-to-end encryption on every provider, always.** Every new library on every storage kind (Telegram, Drive, Dropbox, S3/WebDAV, Lelvo Cloud) is E2E with no off switch. Providers receive only CGFE ciphertext: file contents, thumbnails, captions/metadata and file names are all encrypted or opaque. Keys never leave the device unwrapped; Lelvo Cloud is zero-knowledge (our servers can't open a photo). Share links keep the key in the URL fragment. Older plain Telegram libraries still open and back up (format compatibility), but no new plain library can be made anywhere. `provider-conformance.json` includes a check that no plaintext bytes or real file names reach a provider. |

## Phases Overview

| # | Phase | Done when | Spec |
|---|---|---|---|
| 0 | Groundwork: tracker, rules, skills, initial decisions | Groundwork committed; Phase 1 blockers resolved | (this file) |
| 1 | Onboarding: one app, any storage; enter the app without sign-in | Fresh install reaches the timeline in 5 pages with no sign-in, on iOS, macOS, Android | [`phase-1-onboarding.md`](phase-1-onboarding.md) |
| 2 | Storage-provider layer: Telegram moved behind `StorageProvider`; format v2 spec + test vectors + shared conformance scenarios | All tests pass; Telegram backup/restore behaves identically; lands on `main` with no flag | [`phase-2-storage-abstraction.md`](phase-2-storage-abstraction.md) (approved) |
| 3 | Google Drive provider (debug-flagged until launch); chooser offers Telegram + Google Drive | Back up and restore 40k photos on Drive across iOS, macOS, Android | [`phase-3-drive.md`](phase-3-drive.md) (approved) |
| 4 | Multi-copy backup (e.g. Telegram + Drive) | Item counts as backed up only after every configured copy confirms | [`phase-4-multi-copy.md`](phase-4-multi-copy.md) (draft) |
| 5 | Plans & Billing: Free / Plus / Pro, StoreKit 2 + Play Billing | Purchase, restore, and entitlements work on iOS, macOS, Android | `phase-5-plans-billing.md` (TBD) |
| 6 | Encrypted share links + web viewer | A share link opens in the apps and in a browser | `phase-6-sharing.md` (TBD) |
| 7 | Additional providers: S3/B2/R2/WebDAV, OneDrive, Dropbox | Each passes `provider-conformance.json` on Swift and Kotlin | `phase-7-providers.md` (TBD) |
| 8 | Lelvo Cloud (Pro): account server, B2 + cold copy | Only started once demand is clear | `phase-8-lelvo-cloud.md` (TBD) |

## Task Checklist

Columns: `Core` (`Packages/LelvoCore` + Android core), `iOS`, `macOS`, `Android`. Use `[x]` only with proof output in the
session, `[ ]` pending, `[-]` N/A.

### Phase 0 — Groundwork

| Task | Description | Core | iOS | macOS | Android | Done when |
|---|---|---|---|---|---|---|
| 0.1 | Create `phase2` branch, `docs/phase2/*`, skills, and rule updates | [x] | [-] | [-] | [-] | Files exist on `phase2` branch |
| 0.2 | Walk through owner's Phase 2 requirements & resolve initial `QUESTIONS.md` | [x] | [-] | [-] | [-] | Locked decisions recorded in `PLAN.md` (Q2–Q14 resolved) |
| 0.3 | Open approved GitHub issue for Format v2 bump (`AGENTS.md` rule 2) | [x] | [-] | [-] | [-] | Issue #149 (`approved`) linked; CLOUD_FORMAT §10 done |

### Phase 1 — Onboarding

Owners and file split are in [`phase-1-onboarding.md`](phase-1-onboarding.md#tasks-and-owners).

| Task | Description | Owner | Core | iOS | macOS | Android | Done when |
|---|---|---|---|---|---|---|---|
| 1.1 | Owner approves spec and copy; Q3 answered | Owner | [x] | [x] | [x] | [x] | Approved 2026-11-30 |
| 1.2 | Store-policy check of the approved spec | Claude | [-] | [x] | [x] | [x] | Findings recorded, none open (Apple + Android F2–F4 done 2026-11-30) |
| 1.3 | Enabled-storage list + copy builder | Claude / Gemini | [x] | [-] | [-] | [x] | Unit tests pass |
| 1.4 | Intro rewrite, Apple platforms | Claude | [-] | [ ] | [ ] | [-] | Screenshots + hitch trace (built; device hitch proof open) |
| 1.5 | Enter the app with no storage; "Turn on backup"; chooser | Claude | [-] | [x] | [ ] | [-] | Fresh install → timeline, Telegram path unchanged |
| 1.6 | Intro rewrite, Android (Material 3) | Gemini | [-] | [-] | [-] | [x] | 5-page M3 intro + sheets, light/dark screenshots, frame timing |
| 1.7 | Enter the app with no storage, Android | Gemini | [-] | [-] | [-] | [x] | Same as 1.5 |
| 1.8 | UI tests | Claude / Gemini | [-] | [ ] | [ ] | [x] | Android `OnboardingFlowTest` 6/6 on `Pixel_9` |
| 1.9 | Store and test-plan docs | Gemini | [-] | [x] | [x] | [x] | Checklists match the flow (`PLAYSTORE.md`, `APP_STORE_RELEASE.md`, `MANUAL_TEST_PLAN.md`) |
| 1.10 | Cross-review | Both | [-] | [ ] | [ ] | [ ] | Comments resolved |

### Phase 2 — Storage-Provider Layer

Tasks 2.1–2.8 are in [`phase-2-storage-abstraction.md`](phase-2-storage-abstraction.md#tasks) (approved; 2.1–2.6 & 2.8 done, 2.7 real-Telegram device proof open).

### Phase 3 — Google Drive

Tasks 3.1–3.9 are in [`phase-3-drive.md`](phase-3-drive.md#tasks) (approved). Format v2: issue #149, CLOUD_FORMAT §10.

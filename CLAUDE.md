@AGENTS.md

# Notes for Claude Code

Only what the code can't tell you. Area rules load from `.claude/rules/` when you touch those files; procedures live
in `.claude/skills/`. Personal settings go in `CLAUDE.local.md` (ignored by git).

## Priorities (owner, 2026-11-30)

- **Phase 2 is approved on the `phase2` branch** (multi-provider storage, Plus/Pro plans, sharing, Lelvo Cloud). Read
  `docs/phase2/PROGRESS.md` first before starting any Phase 2 work. Stability remains non-negotiable on `main` and
  across all Phase 2 changes.
- **One app on three platforms, native to each.** A bug found on iPhone, Mac or Android is checked and fixed on the
  other two in the same change. Every feature ships on all three, using Apple-native UI on iOS/macOS and Material 3 /
  Google-native UI on Android.
- **Polished-product bar.** No main-thread work, no whole-library reads in automatic paths (launch, every backup,
  every sync), no stutter on a 40k-photo library. Every Telegram call honours `FLOOD_WAIT`.
- **Code reviews run at low effort** (`/code-review low`) unless the owner asks for more.

## Check your work

- Core tests, seconds: `Scripts/build.sh test`. One suite: `cd Packages/LelvoCore && swift test --filter FormatTests`
- iOS build: `Scripts/build.sh ios > build/ios.log 2>&1; tail -5 build/ios.log; Scripts/check-warnings.sh build/ios.log`
- Mac build: same with `mac` and `build/mac.log`
- UI tests are slow (minutes): `Scripts/build.sh uitest`, only for UI changes
- Never print a full `xcodebuild` log into the conversation. Redirect to `build/*.log`, then `tail` or
  `grep -E 'error:|warning:'`.

## Where to look first

| Task | Start in |
|---|---|
| Upload, retry, job states | `Shared/Services/BackupEngine.swift`, `Packages/LelvoCore/Sources/LelvoCore/Backup/JobQueue.swift` |
| TDLib calls, sign-in, ranged reads | `Shared/Services/Telegram/TDService.swift` |
| Channel, header, restore scan | `Shared/Services/Telegram/LibraryService.swift`, `.../Format/LibraryIndexer.swift` |
| Caption JSON, roles, parts | `Packages/LelvoCore/Sources/LelvoCore/Format/`, `docs/CLOUD_FORMAT.md` |
| Encryption | `Packages/LelvoCore/Sources/LelvoCore/Crypto/FileCrypto.swift` |
| SQLite index | `Packages/LelvoCore/Sources/LelvoCore/Index/LibraryStore.swift` |
| Video streaming | `Shared/Services/Telegram/MediaReader.swift`, `StreamingAsset.swift`, `Shared/Views/Gallery/CloudVideo.swift` |
| Deleting from the phone | `Shared/Services/FreeUpSpaceService.swift` |
| Gallery state | `Shared/Views/Gallery/GalleryModel.swift`; grids are `iOS/Views/Gallery/NativePhotoGrid.swift`, `macOS/Views/MacPhotoGrid.swift` |
| Services wiring | `Shared/App/AppEnvironment.swift` |
| Targets, Info.plist keys | `project.yml` |
| Colours, web type, app icon | `design/tokens.json` → `python3 Scripts/design-tokens.py`; roles in `docs/DESIGN.md` |

## Save context

- Large files (`BackupEngine`, `OnboardingView`, `ViewerView`, `TDService`: 1,000+ lines each): grep for the symbol,
  then read only that range.
- Read `docs/ARCHITECTURE.md` or `docs/CLOUD_FORMAT.md` only for the section you need, not whole.
- Handoff when resuming: `docs/phase2/PROGRESS.md` (Phase 2), `docs/OPEN_ISSUES.md` (bugs), `docs/MANUAL_TEST_PLAN.md` (test runs), `docs/ANDROID_PLAN.md` (Android).
- Hand wide searches ("every caller of X across both apps") to the Explore agent so only the answer comes back.
- Start a fresh session (`/clear`) between unrelated tasks. Before `/compact`, say what to keep.

## Gotchas

- `Lelvo.xcodeproj` is generated from `project.yml` and ignored. Edit `project.yml`; `Scripts/build.sh` regenerates.
- `Packages/LelvoCore/Sources/LelvoCore/BotAPI/` is the old v1 Bot API client. The apps use TDLib; don't extend it.
- Stale `CloudGalleryCore` folders under `.build/` are from the old name. Ignore them.
- `marketing/` is excluded through `.git/info/exclude`. Never commit it.
- Don't relaunch the app on the owner's iPhone without asking. They may be using it.
- After `docs/CHANGELOG.md`, `docs/ABOUT.md` or `PRIVACY.md` changes, `website/*.html` must be regenerated in the same commit. A hook
  runs `python3 Scripts/website-pages.py` for you; check its output.

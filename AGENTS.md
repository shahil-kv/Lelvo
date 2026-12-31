# Working on Lelvo

House rules for everyone who changes the code: contributors, maintainers and coding assistants. The automated
review (CodeRabbit) checks pull requests against this file.

## What the app is

Native iOS and macOS apps that back up a user's Photos library, as original files, to a private channel in the user's
own Telegram account through TDLib, and show phone and cloud items in one timeline. No servers. The channel is the
source of truth; the local SQLite index is a cache rebuilt by scanning it. Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
and [docs/CLOUD_FORMAT.md](docs/CLOUD_FORMAT.md) before changing anything in `Shared/Services` or `Packages/`.

## Non-negotiables

1. **Never lose a photo.** Nothing deletes from the device unless the user chose it and the system confirms. Nothing
   counts as backed up until Telegram has confirmed every part with the expected size. When in doubt, keep data.
2. **Keep the storage format compatible.** Caption JSON, encryption (CGFE), split parts and the library header are a
   public contract with test vectors (`docs/test-vectors/format1.json`). Changing them needs an approved issue, a format
   version bump and migration.
3. **Respect Telegram.** Honour `FLOOD_WAIT` exactly, keep at most two parallel uploads and the pacing between them,
   only act on the user's own library channel, never act without the user's request. Follow the
   [Telegram API terms](https://core.telegram.org/api/terms).
4. **No secrets or personal data in logs, UI text, tests or commits.** Phone numbers, `api_hash`, login codes,
   passwords, passphrases, keys and file ids never appear. Log through `AppLog`, which redacts.
5. **Nothing heavy on the main thread.** PhotoKit fetches, SQLite, hashing, file IO and network run off the main actor;
   UI updates hop back with `MainActor`.
6. **Both platforms build.** `Shared/` compiles for iOS and macOS. Use `Shared/Support/Platform.swift` helpers; put
   platform-only code in `iOS/` or `macOS/`.
7. **No new dependencies** without an approved issue.
8. **Store-safe by design.** Before building a feature, check it against the
   [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and
   [Google Play policies](https://support.google.com/googleplay/android-developer/topic/9858052), and write the result in
   its spec. The app shows only what works in that build: no disabled "coming soon" features, and no "unlimited",
   "free storage" or "never lose" in any text. No sign-in or account creation before the user reaches the app.
9. **Decouple organization from storage and sharing.** Folders, album trees, tags and views are pure metadata layered
   over immutable media blobs—never an encryption-key boundary, storage container or sharing permission tree. If Lelvo
   adds servers or sharing later, keep sharing/key boundaries flat and explicit and folders as an optional metadata layer
   so older clients degrade cleanly to a flat list without migrations (see `docs/phase2/PRIOR_ART.md`, Ente #552).

## Style

- Match the surrounding code: naming, file layout, access control, comment density. Read the file before changing it.
- Comments explain *why* (a TDLib quirk, a platform limit, an Apple bug), not what the next line does.
- Small, focused changes. No unrelated reformatting, renames or "while I was here" refactors.
- Errors shown to users are `LocalizedError`s with one or two plain sentences that say what to do next.
- UI is native to each platform: on iOS and macOS it follows Apple's own apps (Photos, Settings) with system controls,
  solid grouped forms, Dynamic Type, VoiceOver labels, and dark/light mode; on Android it follows Material 3 / Google
  Photos / native Android conventions rather than porting iOS patterns.
- **Brand color & button tokens (iOS/macOS):** Use `DS.ColorToken.brandFill` (`#4E01F1` light / `#6E3DFF` dark) with
  `Capsule()` for every filled primary CTA button with white text (WCAG AA contrast). Use `DS.ColorToken.brand`
  (`#4E01F1` light / `#9B7BFF` dark) for icons, active tabs, toolbar actions, links, toggles, checkmarks, and `PlusBadge`
  text on dark/light surfaces. Never put white text on `DS.ColorToken.brand` / `Color.accentColor` in Dark Mode, and
  keep grouped-card row selection fills rectangular (`in: Rectangle()`) with `.clipShape(RoundedRectangle(...))` on the
  outer card.
- User-facing text: short sentences, plain words, no jargon, no exclamation marks. Say "your Telegram library".
- Test hooks (launch arguments) are compiled only in Debug (`#if DEBUG`).

## Learn from prior art

Before specifying a feature or sub-feature (a storage provider, sharing, multi-copy, sync, a viewer behaviour), study two
or three mature, widely used open-source projects that already solved it (for example rclone, restic, Cryptomator,
Ente, Immich, Duplicati, Joplin). For each, read its docs, its known limitations and its open or long-standing issues,
then write down in [`docs/phase2/PRIOR_ART.md`](docs/phase2/PRIOR_ART.md) and the feature's spec:

- what they do, and what still hurts them (bugs they couldn't fix, platform limits they hit);
- how Lelvo handles each of those edge cases, with a test for each one where it can be tested.

Use their lessons, not their code: most are GPL/AGPL, so nothing is copied, and nothing becomes a dependency without
an approved issue (rule 7). Lelvo's own rules still win: a project that cuts a corner on rules 1–4 is an example of
what not to do. Cite the pages you read and the date.

## Phase 2 workflow

When working on Phase 2 (`phase2` branch or `phase2/*` branches), read [`docs/phase2/PROGRESS.md`](docs/phase2/PROGRESS.md)
first, then the active task in [`docs/phase2/PLAN.md`](docs/phase2/PLAN.md) and the relevant section of
[`docs/phase2/CONTRACTS.md`](docs/phase2/CONTRACTS.md). Claim a task before coding, log open decisions in
[`docs/phase2/QUESTIONS.md`](docs/phase2/QUESTIONS.md) instead of guessing, and update `PROGRESS.md` before ending a
session.

## Releasing

When asked to prepare or publish a new version (GitHub Releases, App Store / TestFlight, or Google Play), read
[`docs/RELEASING.md`](docs/RELEASING.md) (and [`docs/APP_STORE_RELEASE.md`](docs/APP_STORE_RELEASE.md) for App Store):

1. **Release PR**: Bump `MARKETING_VERSION` and increment `CURRENT_PROJECT_VERSION` in `project.yml`, set `versionName`
   in `android/app/build.gradle.kts` to the same new semver (`1.3.1` patch, `1.4.0` minor, `2.0.0` major), move
   `docs/CHANGELOG.md` Unreleased items under the new version and date, and run `python3 Scripts/website-pages.py`.
2. **GitHub Release (automatic)**: Merging the release PR to `main` automatically runs `.github/workflows/release.yml`,
   building iOS, macOS, and Android in parallel and publishing `v<version>` (`Lelvo <version>`) as Latest with all four
   installers (`Lelvo.ipa`, `Lelvo.dmg`, `Lelvo-mac.zip`, `Lelvo-<version>.apk`) plus the Play Store `.aab` artifact.
3. **iOS App Store (one-click Distribute)**: Always leave iOS ready so the user only has to click **Distribute App**
   with no manual version edits or extra steps:
   - Ensure `MARKETING_VERSION` and incremented `CURRENT_PROJECT_VERSION` are already set in `project.yml` and
     `xcodegen generate` has been run.
   - Build the signed Release `.xcarchive` locally into `~/Library/Developer/Xcode/Archives/<YYYY-MM-DD>/` and open it
     in Xcode Organizer (`open <archive>.xcarchive`) so the user just clicks **Distribute App** (or, if uploading via
     CI, trigger `release.yml` on `main` with `app=ios`, `channel=stable`, and `testflight=true`).
4. **Google Play**: Download the `lelvo-android-play` artifact (`.aab` + `mapping.txt`) from the `Release` workflow
   run and upload it in Google Play Console.

## Before you push

```sh
Scripts/build.sh test          # core unit tests
Scripts/build.sh ios           # no new warnings
Scripts/build.sh mac
```

Logic changes come with unit tests in `Packages/LelvoCore`. UI changes are checked on a device or simulator,
with before and after screenshots in the pull request.

## Commits and pull requests

- Commit subject: what changed, in plain words, optionally prefixed by the area (`ios:`, `mac:`, `backup:`, `docs:`).
- A pull request links an issue labelled `approved` (`Closes #123`), except docs-only changes.
- If a coding assistant helped, the human who opens the pull request is the author and reviews every line.
- Coding assistants (Claude Code, Cursor, Codex, Gemini CLI, Copilot and others) and bots never appear as authors or
  co-authors. No `Co-authored-by:`, `Signed-off-by:` or "Generated with …" lines for them in commits, pull request
  bodies or squash-merge messages. GitHub lists every co-author as a contributor, so one stray trailer puts the tool
  on the repo page. Turn off each tool's commit attribution setting, and remove such lines before merging.
- Assistant and third-party skill folders (`.agents/`, `.cursor/`, `.codex/`, `.gemini/` and the like) stay local;
  `.gitignore` covers them. Only `.claude/` rules, project skills, agents and hooks are shared.

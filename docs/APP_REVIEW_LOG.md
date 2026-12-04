# App Review log

Every App Store, TestFlight external and Google Play decision, newest first. Read this before any submission; each
"Rule learned" is a check for the next build. Copy Apple's message without names, phone numbers or case contact
details. The checklist itself lives in [APP_STORE_RELEASE.md](APP_STORE_RELEASE.md) and [PLAYSTORE.md](PLAYSTORE.md).

## Before every submission

- [ ] Read every "Rule learned" below and check this build against it.
- [ ] Review notes ([APP_STORE_RELEASE.md §2.3](APP_STORE_RELEASE.md)) match this build's screens, button labels and
      order step by step. Walk the demo path on a Release build of this exact version.
- [ ] Nothing in the build is unfinished, disabled or "coming soon" (Drive, Pro, sharing stay hidden until they work).
- [ ] Privacy label, `PrivacyInfo.xcprivacy` and `PRIVACY.md` agree with what this build sends.
- [ ] "What's New" names what changed in plain words.
- [ ] `CURRENT_PROJECT_VERSION` bumped; `MARKETING_VERSION` bumped for a new App Store version.

## Entry template

```
### YYYY-MM-DD · iOS|Mac|Android · version (build) · App Store|TestFlight external|Play production
- What changed since the last submission:
- Outcome: Approved | Rejected | Metadata rejected | Information needed
- Guideline and Apple's words:
- What we changed (commit / metadata only):
- Reply sent:
- Rule learned:
```

## Log

### 2026-12-03 · iOS · 1.1.0 (9) · App Store
- What changed since the last submission: `phase1` release build (new onboarding, redesigned Settings, Delete library,
  album headers, search home, updated Face ID and privacy copy; Drive and Pro hidden).
- Outcome: Approved. Live at `https://apps.apple.com/app/lelvo-photo-backup/id6831005023`.

### 2026-12-02 · iOS · 1.0.0 (8) · TestFlight
- What changed: the `phase1` branch (new onboarding, Settings redesign, Delete library, album headers, search home;
  Drive and Pro hidden), uploaded from Xcode Organizer → App Store Connect. Not submitted for App Store review.
- Upload warning: "Upload Symbols Failed" for `TDLibFramework.framework` (the prebuilt TDLib binary ships without a
  dSYM). Harmless: the build is accepted; only crashes inside TDLib won't be symbolicated.
- Outcome: _fill in after TestFlight beta review_.
- Rule learned: Upload with "App Store Connect", not "TestFlight Internal Only", or the build can't reach external
  testers. If `xcodebuild -exportArchive` says "Failed to Use Accounts", sign in again in Xcode → Settings → Accounts.

### Before 2026-11 · iOS · 0.1.0 · App Store
- Outcome: Rejected, Guideline 5.1.1(iv).
- Cause: the screen before the Photos permission request had a "Not now" button, so the user could skip the system
  request.
- What we changed: the button says "Continue" and always leads to the system request; same after sign-in, on Mac and
  Android (0d4e483, 092b114). Review notes gained a "Previous rejection" paragraph.
- Rule learned: never put a skip, "Not now" or "Allow Access" button before a system permission request. Only
  "Continue", which always shows the system prompt.

### 2026-11-05 · iOS · build 3 · TestFlight external
- Submitted with the demo-mode approval request in the review notes. Outcome: _fill in_.

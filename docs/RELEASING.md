# Releasing

Releases are one button. Versions follow [Semantic Versioning](https://semver.org): `0.MINOR.PATCH` until the App
Store launch makes it 1.0.0. MINOR for new features, PATCH for fixes only.

## Steps

1. **Bump the version in your release pull request**:
   - Set the new version (`1.3.1` for fixes, `1.4.0` for features, `2.0.0` for major changes) in `project.yml`
     (`MARKETING_VERSION`, and increment `CURRENT_PROJECT_VERSION`) and `android/app/build.gradle.kts` (`versionName`).
     CI fails if `MARKETING_VERSION` and `versionName` do not match.
   - Move **[CHANGELOG.md](CHANGELOG.md)** "Unreleased" items under the new version and date, and run
     `python3 Scripts/website-pages.py`, so [lelvo.app/changelog](https://lelvo.app/changelog) updates when it merges.
   - For an iOS App Store release, run `xcodegen generate`, archive the signed Release build into
     `~/Library/Developer/Xcode/Archives/<YYYY-MM-DD>/`, and open the `.xcarchive` in Xcode Organizer so the user only
     clicks **Distribute App** with the version and build number already filled in.
2. **Test on real devices** with a real (spare) Telegram account, on the oldest and newest supported OS:
   - fresh install → sign in → create a library → back up photos, a Live Photo and a video;
   - view and stream from the cloud, share, save to Photos;
   - kill the app mid-backup and relaunch: it resumes without duplicates;
   - reinstall → sign in → the library restores and links to the photos on the device;
   - an end-to-end encrypted library: create, back up, unlock on a second device;
   - Free Up Space on a couple of items;
   - Mac: the same flow, plus hourly automatic backup with the window closed.
3. **Merge the pull request to `main`** (once CI is green). That's it: `.github/workflows/release.yml` sees that the
   version is newer than the latest `v*.*.*` tag and automatically builds **iOS, macOS and Android in parallel**, then
   publishes one **`Lelvo <version>`** (`v<version>`) release marked **Latest** with all four installers
   (`Lelvo.ipa`, `Lelvo.dmg`, `Lelvo-mac.zip`, `Lelvo-<version>.apk`).
   - Normal pull requests that do not bump the version never trigger a release and never touch the latest release page.
   - On a version-bump push to `main`, CI skips the duplicate macOS UI-test job (already verified on the PR) so the
     release runners start immediately.
4. **Manual releases, betas and TestFlight**: **GitHub → Actions → Release → Run workflow** on `main`, and choose:
   - **app**: `all`, `ios`, `macos` or `android`;
   - **channel**: `stable` or `beta` (publishes `v<version>-beta.<run>` as a Pre-release without touching Latest);
   - **version**: optional (defaults to `MARKETING_VERSION` in `project.yml`);
   - **testflight**: tick to also sign and upload the iPhone build to App Store Connect.

| | Beta (manual) | Stable (automatic or manual) |
|---|---|---|
| Version in the app | `<version>` (Apple), `<version>-beta.<run>` (Android) | `<version>` |
| Build number | workflow run number (`run + 10` for Android `versionCode`) | same |
| Tags | `ios-v<version>-beta.<run>`, `macos-v…`, `android-v…` | `ios-v<version>`, `macos-v<version>`, `android-v<version>` |
| Release page | `v<version>-beta.<run>` (Pre-release) | `v<version>`, titled `Lelvo <version>`, marked Latest |
| Files | `Lelvo.ipa`, `Lelvo.dmg`, `Lelvo-mac.zip`, `Lelvo-<version>.apk` | same (plus Play Store `.aab` and mapping artifact) |
| Notes | merged pull requests since the previous stable version, grouped by label (`.github/release.yml`) | same |

It refuses to run off `main`, refuses a malformed or mismatched version, and refuses a tag that already exists.

5. **Check the release page** and edit the notes into a short summary for users if needed.

## Platform builds and caching

CI builds only what changed: Apple jobs for Apple code, Android jobs for `android/`, and shared test vectors for both.
Each job (`ci`, `ios-release`, `macos-release`) keeps its own Xcode cache scope in `.github/actions/setup/action.yml`
so parallel release builds do not overwrite each other's `DerivedData`. The first Android run builds TDLib (about 40
minutes); later runs restore it from the cache.

### Android signing key

The release key is `~/.config/lelvo/android-release.jks` on the owner's Mac (alias `lelvo`, password in the macOS
Keychain item "Lelvo Android release key"), and in GitHub secrets `ANDROID_KEYSTORE_B64`,
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. Keep an offline backup: an APK signed
with another key can't update the installed app. Certificate SHA-256:
`70:A7:91:44:33:EA:8C:AB:CF:EE:55:03:C5:85:65:C7:A1:08:D7:B0:F3:FA:2E:CB:61:19:65:60:95:C4:57:F2`.

## Website

Merging to `main` deploys [lelvo.app](https://lelvo.app) (Cloudflare, [WEBSITE.md](WEBSITE.md)), so the site can go live
before the app does. Don't promise a feature or link to a download on the site until the release is out.

The app opens its privacy policy at `https://lelvo.app/privacy` (`Shared/Support/AppLinks.swift`). Older builds link to
`lelvo.mshahilkv.workers.dev`, so `website-worker.js` has to keep redirecting that address, and the page paths have to
stay the same.

## App keys in releases

Release builds include the project's Telegram app keys from the repository secrets `TD_API_ID` and `TD_API_HASH`, so
users start sign-in at the phone number. The keys belong to a separate Telegram account kept only for this purpose
(see [APP_STORE_RELEASE.md](APP_STORE_RELEASE.md#phase-0--accounts-and-keys-do-first)). Without the secrets, builds
ask users for their own keys.

```sh
gh secret set TD_API_ID --body "<id>"
gh secret set TD_API_HASH --body "<hash>"
```

## TestFlight

With **Also upload the iPhone build to TestFlight** ticked on the Run workflow form, the iOS job also signs the build
and uploads it to App Store Connect. It needs these repository secrets (without them the step is skipped and only the
unsigned build is published):

| Secret | Where it comes from |
|---|---|
| `APPLE_TEAM_ID` | developer.apple.com → Membership details → Team ID |
| `ASC_KEY_ID` | App Store Connect → Users and Access → Integrations → App Store Connect API → your key's Key ID |
| `ASC_ISSUER_ID` | The same page, "Issuer ID" above the key list |
| `ASC_KEY_P8` | The `AuthKey_<id>.p8` file downloaded when the key was made (one download only): `gh secret set ASC_KEY_P8 -R shahil-kv/Lelvo < AuthKey_<id>.p8` |

Give the key the **App Manager** role (Admin works too); Xcode then signs with the team's cloud-managed distribution
certificate and creates the provisioning profile itself. The app record must exist in App Store Connect first
(APP_STORE_RELEASE.md, Phase 5). The build appears in TestFlight after Apple's processing, 10–30 minutes later.
The workflow is written but untested until the Apple account exists; the first run may need a fix.

## Mac signing and notarization

The Mac job signs the app with the Developer ID certificate, has Apple notarize the app and the DMG, and staples the
tickets, so both open without a Gatekeeper prompt. It uses the App Store Connect API key from the table above (the
App Manager role covers notarization) and two more secrets:

| Secret | Where it comes from |
|---|---|
| `MAC_DEVID_P12` | developer.apple.com → Certificates → **Developer ID Application**, exported from Keychain Access (My Certificates, with its private key) as a `.p12`: `base64 -i devid.p12 \| gh secret set MAC_DEVID_P12` |
| `MAC_DEVID_P12_PASSWORD` | The password chosen when exporting the `.p12`: `gh secret set MAC_DEVID_P12_PASSWORD` |

Without them the app ships ad-hoc signed and the release notes tell users to allow it in Privacy & Security. If
Apple rejects a submission, the job prints the notary log and publishes nothing. The current certificate expires on 10 December
2027; before then, make a new one, export a new `.p12` and replace both secrets. Apps signed earlier keep opening.

## Later

- **App Store (iOS):** follow [APP_STORE_RELEASE.md](APP_STORE_RELEASE.md); a TestFlight build is submitted for review
  from App Store Connect.
- **Homebrew cask:** possible now that releases are notarized.
- **Mac App Store:** needs the App Sandbox (`com.apple.security.app-sandbox`) and a review of file locations in
  `AppPaths`; plan it as its own project.

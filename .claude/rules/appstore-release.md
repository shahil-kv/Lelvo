---
paths:
  - "project.yml"
  - "docs/APP_REVIEW_LOG.md"
  - "docs/APP_STORE_RELEASE.md"
  - "docs/CHANGELOG.md"
---

# App Store release archives

- When preparing an iOS App Store or TestFlight release from the active branch's latest code, do not stop at `xcodegen generate`: always build the signed Release archive automatically so it appears straight in Xcode Organizer → Archives.
- Steps to run automatically:
  1. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, then run `xcodegen generate`.
  2. Read `DEVELOPMENT_TEAM` from `CLAUDE.local.md` (never hardcode or print team IDs in committed files or logs) and run:
     ```sh
     ARCHIVE_DIR="$HOME/Library/Developer/Xcode/Archives/$(date +%F)"
     mkdir -p "$ARCHIVE_DIR"
     xcodebuild archive \
       -project Lelvo.xcodeproj \
       -scheme Lelvo \
       -configuration Release \
       -destination "generic/platform=iOS" \
       -archivePath "$ARCHIVE_DIR/Lelvo <version> (<build>).xcarchive" \
       DEVELOPMENT_TEAM="$TEAM" \
       CODE_SIGN_STYLE=Automatic \
       -allowProvisioningUpdates \
       > "build/archive-<version>-<build>.log" 2>&1
     ```
  3. Verify `** ARCHIVE SUCCEEDED **` and confirm `CFBundleShortVersionString` / `CFBundleVersion` in the archive's `Info.plist`.
  4. Run `open "$ARCHIVE_DIR/Lelvo <version> (<build>).xcarchive"` so Xcode Organizer opens straight to the new archive.
- Once Xcode Organizer opens, the owner only needs to click **Distribute App → App Store Connect → Upload** (not *TestFlight Internal Only*).
- Keep App Store Connect **Review Notes** under **4,000 characters** and verify every demo step matches the current branch's exact button labels before handing them over.

# Changelog

What's new in Lelvo for iPhone, Mac and Android, newest first. Get Lelvo on the
[App Store](https://apps.apple.com/app/lelvo-photo-backup/id6831005023) for iPhone, or download Mac and Android builds
from [GitHub Releases](https://github.com/shahil-kv/Lelvo/releases).

## Unreleased

- **Faster start for videos on Google Drive (iPhone, iPad & Mac):** opening a fast version uses the whole first megabyte it downloads instead of a quarter of it, so the player needs fewer requests before it can play.
- **Videos on Google Drive start from this device the next time (iPhone, iPad & Mac):** keeps the encrypted first megabyte of videos you opened, or that the grid loaded ahead, in a cache of up to 150 MB. Settings → Storage shows and clears it. Locked Folder videos are left out.
- **Cloud videos start first while a Google Drive backup runs (iPhone, iPad & Mac):** the backup starts no new upload request while a video you opened waits to play, for a few seconds at most.

## 1.5.8, 2026-12-26

- **Faster startup, calmer sync & Apple Silicon Mac builds (Mac & iPhone):** removes duplicate relink work on app launch, defers background Search indexing by 4 seconds so cold launches stay responsive, adds idle backoff to Google Drive foreground polling, caps grid video preloads to avoid competing with tapped photos and videos, and ships Apple Silicon (`arm64`) Mac builds at half the download size.
- **Faster Google Drive & large-library decoding (Android):** keeps Drive HTTPS sockets alive for connection reuse with 64 KB stream buffers, and decodes large local library indexes in parallel across CPU cores.

## 1.5.7, 2026-12-26

- **Faster macOS app launch:** moves the background Photos change observer registration off the main thread during startup so the app window opens immediately instead of stalling in the Dock for 15+ seconds while `photolibraryd` wakes up.
- **Native macOS Settings redesign:** replaces the broken Settings sidebar with a standard macOS top-tabbed Settings window (**General**, **Backup**, **Libraries**, **Storage**, **Logs**) and a clean, non-overlapping native Mac Logs console with date filtering, Copy, Show in Finder, and Clear controls.

## 1.5.6, 2026-12-26

- **One-click in-app updates on Mac:** clicking **Update & Relaunch** in the update banner or Settings downloads the signed update inside Lelvo with live progress, verifies its Apple code signature and developer team ID, installs it automatically, and relaunches without opening a browser or dragging a DMG.

## 1.5.5, 2026-12-26

- **Instant Library launch on Mac & iPhone:** renders your backed-up cloud library directly from local SQLite on startup instead of waiting for Apple PhotoKit's cold `photolibraryd` fetch (which could stall Mac launches for 20+ seconds), then merges local Photos in the background once PhotoKit responds.

## 1.5.4, 2026-12-26

- **Faster cloud video playback & no more quality fallback loops (iPhone, iPad, Mac & Android):** stops grid video preloading from restarting while a viewer is open so tapped videos don't wait behind off-screen preloads, prevents a failed fast version from bouncing back and stalling playback on iOS, macOS, and Android, and raises Google Drive HTTP connection concurrency from 6 to 16.
- **Instant cloud thumbnails after relaunch (iPhone, iPad & Mac):** checks the local disk thumbnail cache on the fast path during relaunch and scrolling instead of RAM only, and raises parallel cloud thumbnail loading from 8 to 12.

## 1.5.3, 2026-12-26

- **Nested Apple Photos folders & cross-device folder sync (iPhone, iPad & Mac):** preserves your Apple Photos folder hierarchy (`2017 → chicago`, `2017 → Europe → Italy`) as expandable folders in the macOS sidebar and nested folder cards in iPhone Collections, and syncs folder paths in Format 1 cloud metadata so your folder structure survives Free Up Space and restores cleanly on your other devices without album name collisions.

## 1.5.2, 2026-12-25

- **Instant backup start & lag-free Backup tab (iPhone, iPad & Mac):** removes upfront PhotoKit filename stalls, redundant full-database decodes, and repeated PhotoKit stat scans so tapping **Back up now** or **Resume backup** begins uploading almost immediately, and throttles live upload-progress UI redraws so scrolling the Backup tab stays smooth while uploading.
- **Faster SQLite, Search, Collections & ThumbHash placeholders (iPhone, iPad & Mac):** parallelizes multi-core SQLite JSON decoding across `allItems()`, `items(status:)`, and `cloudOnlyBackedUpItems()`, adds indexed lookups and local 25-byte ThumbHash placeholders for instant cloud tiles, moves Search chip filtering and Oldest-first sorting off the main thread, skips duplicate Search index builds for Pro, and upgrades the macOS sidebar to a single-pass `O(N)` count.
- **Free duplicate-upload cleanup & clearer Telegram pause status (iPhone, iPad & Mac):** adds one-tap duplicate upload cleanup right inside **Settings → Libraries** for all users, and clarifies that paused Telegram backups keep completed items and split parts.
- **Better Diagnostics Logs & Mac auto-update check (iPhone, iPad & Mac):** fixes the Logs screen header spacing and single-line date selector, makes sharing export all retained logs (up to 10 days) in one tap, and adds in-app Mac update notifications.
- **Video playback & Android scrubber polish (iPhone, iPad, Mac & Android):** improves cloud video streaming quality/buffering and smooths the Android timeline date scrubber.

## 1.5.1, 2026-12-23

- **Fixed large-video out-of-memory crashes & smoother large-library backups (iPhone, iPad & Mac):** fixes Jetsam OOM crashes when preparing multi-GB videos by eliminating autoreleased `NSData` buildup across hashing, PhotoKit export, encryption, uploads, and imports; scales in-memory image caches to device RAM for 3–6 GB iPhones; skips redundant grid snapshot rebuilds during backup; defers timeline/search/memories/collections refreshes while on the Backup tab; and serializes fast-version video encodes.
- **Instant folder import & duplicate prevention (iPhone, iPad & Mac):** replaces full-file folder scanning with a fast 128 KB head-and-tail fingerprint so selecting folders with large videos finishes immediately without hanging on `Reading…` or crashing, and prevents adding the same folder twice.
- **Video & photo preview before deleting (iPhone, iPad, Mac & Android):** tap any thumbnail or row in **Collections → Largest files**, **Backup → Free up space**, or **Smart Cleanup → Large Videos** to play/preview it before removing, or long-press a thumbnail for a quick peek preview.
- **Cleaner photo swipe-down & paused count fix (iPhone & iPad):** hides the top bar, filmstrip, video controls, and `LIVE` badge immediately when swiping down from a photo (and hides the destination grid tile cleanly), and fixes paused backups displaying `0 items left to back up` when items remain.
- **WhatsApp & Telegram community prompt + better diagnostics (iPhone, iPad, Mac & Android):** adds both **WhatsApp** and **Telegram** to the one-time community sheet, and logs privacy-safe memory footprint, thermal state, and active backup stage/size diagnostics locally for faster troubleshooting.

## 1.4.3, 2026-12-17

- **Redesigned Backup, Settings & 3-page Onboarding (iPhone, iPad, Mac & Android):** cleaner Backup tab with an optically centered primary action button, compact single-row library summary strip, and progressive `Keep awake` disclosure; calm monochrome Settings with text-aligned dividers, consolidated **Help & support** + **About**, and a monochrome community/social footer (**Telegram**, **WhatsApp**, **Instagram**, **X**, **GitHub**); and a streamlined 3-page Welcome Intro (**PhotoWall** → **Encryption Seal** → **Your Memories**).
- **Recently Saved collection (iPhone & iPad):** replaces the duplicate pinned Map shortcut with **Recently Saved** (ordered newest saved/AirDropped first) so AirDropped photos, WhatsApp saves, and downloads are one tap away at the top of Collections.
- **Instant Telegram library discovery (iPhone, iPad, Mac & Android):** inspects `#cloudgallery-library` matches first with inline header parsing and strict cancellation checks so existing libraries appear in under a second instead of paging through hundreds of unrelated chats.
- **Local storage, viewer delete & fresh-install fixes (iPhone, iPad & Mac):** fixes local TDLib/staging cache buildup, fixes deleting local and cloud items from the photo viewer, clears stale Keychain state on fresh install, and restores the labeled **Back up** media picker (`Photos and videos`, `Photos only`, `Videos only`).
- **Clearer library setup & Drive restore (iPhone, iPad, Mac & Android):** adds clear progress labels while creating, unlocking, or opening an encrypted library, progressive Google Drive restore with "found so far" status, and a cleaner pill-clipped Storage breakdown bar.

## 1.4.2, 2026-12-16

- **Reliable cross-device library discovery & muted library channels (iPhone, iPad, Mac & Android):** signing in on another device (such as an iPad) now reliably finds existing Telegram libraries even when no photos have been backed up yet, when the channel is archived, or when it sits deep in the chat list (by searching `#cloudgallery-library`, paging through Main and Archive chats, and falling back to the channel description if reading the pinned message fails). Newly created Telegram library channels are also muted automatically so uploads don't trigger notifications on other devices. The cloud storage format is unchanged and 100% compatible with all existing libraries.
- **Cleaner timeline date scrubber (iPhone, iPad & Android):** removed conflicting floating year labels over the grid, switched the scrubber bubble to a calm **Month + Year** label tracked at the handle's exact position, and anchored handle drags to your finger so scrubbing never jumps.
- **Separate Photos & Videos backup switches (iPhone, iPad, Mac & Android):** Settings › Backup options now shows separate **Photos** and **Videos** switches so you can back up photos only (or videos only) for both automatic and manual backups without extra clutter.
- **Import from a folder or external drive (iPhone, iPad & Mac):** the Import screen now includes **Folder or external drive** so you can back up photos and videos straight from an external hard drive, SD card, or local folder — with preview before uploading, one-tap **Cancel import** / **Clear list**, and automatic date handling for folders without Takeout sidecars.
- **Calmer active-backup UI & app-wide keep-awake (iPhone, iPad & Android):** added a subtle live **`Backing up · X of Y`** pill at the top of the Photos timeline, tucked **Dim screen** into a compact moon button beside **Pause backup**, and kept the screen awake anywhere in the app while backing up (returning to normal auto-lock as soon as backup pauses or finishes).

## 1.4.1, 2026-12-10

- **Privacy & safety hardening (iPhone & Mac):** **Share without location** now refuses to share unstripped geotagged videos and stops cleanly if location stripping fails; Locked Folder items are excluded from **Largest files** and the **How Lelvo Works** guide; **Largest files** local deletions now verify each item in the cloud before removing the device copy.
- **Performance & stability (iPhone & Mac):** Emergency Recovery Sheet PDF rendering now runs off the main thread, and caption duration/size parsing guards against out-of-range values.

## 1.4.0, 2026-12-10

- **How Lelvo Works guide & contextual help (iPhone, Mac & Android):** a calm 4-page visual guide explaining where photos live, why deleting from your phone keeps your cloud copy safe, how to download everything back, and realistic backup speed expectations — available anytime from Backup and Settings, plus tappable cloud status pills in the viewer.
- **Better organization & Free Up Space (iPhone, Mac & Android):** sort Videos and Free Up Space by **Largest files** (with file size and duration), browse a new **Not in an album** utility collection, bulk-select by day or month header in Select mode, and see a clear media-type storage breakdown plus a configurable local cache limit in Settings.
- **Privacy & recovery upgrades (iPhone, Mac & Android):** one-tap **Share without location** (strips GPS metadata before sharing), a printable/saveable 1-page **Emergency Recovery Sheet** PDF in Encryption settings, Face ID / device lock on Recently Deleted, clear delete wording contrasting device-only vs. cloud deletion, and a standalone offline decryptor ([lelvo-decrypt](https://github.com/shahil-kv/lelvo-decrypt)) for Telegram Desktop exports.
- **Calmer overnight backups & search polish (iPhone & Mac):** OLED-safe **Dim screen** mode during active backups, Background App Refresh guidance when off, newest/oldest search sorting with file-type and camera-model matching plus quick filter chips, and a "Verified in your cloud" row in photo Info.

## 1.3.0, 2026-12-07

- **Google Drive backup (iPhone, Mac & Android):** back up your photos and videos with end-to-end encryption to a
  private `Lelvo` folder in your own Google Drive, alongside Telegram. Lelvo uses only the non-sensitive `drive.file`
  scope, so it only sees files it creates.
- **Faster, smoother Google Drive uploads & playback (iPhone, Mac & Android):** single-request uploads for files up to
  5 MiB, 4 parallel upload lanes on Google Drive (while keeping Telegram strictly at 2), real-time byte-level progress
  bars, binary Drive free-space display, and larger HTTPS Range reads + prefetch for faster cloud video playback.
- **Calmer Backup screen & smarter ETA (iPhone, Mac & Android):** compact single active upload view with zero-flicker
  sticky progress, rolling recent-speed remaining-time estimates, and a calm "Continues while charging" status on large
  backups instead of multi-hour countdowns.
- **Cooler backups (iPhone, Mac & Android):** pauses on-device Search ML indexing during active uploads, skips optional
  video/RAW transcoding when the device gets warm or Battery Saver is on, and scales Drive lanes down smoothly under
  thermal pressure without interrupting backups.
- **Reliability fixes (iPhone, Mac & Android):** fixes per-library Locked Folder keying, offline choices on Drive
  switches/resets, full-scan stale note pruning, Android Drive duplicate removal, and provider-neutral permission and
  error wording.

## 1.2.2, 2026-12-06

- **Faster, resumable library restore (iPhone & Mac):** after signing in, Lelvo loads your newest items first so your
  gallery opens in seconds, then restores older cloud items in the background with a compact top banner. Closing the
  app resumes where it left off instead of starting over, and photos already on your device relink per batch without
  duplicate tiles.
- **Clearer Backup progress & Dynamic Island (iPhone & Mac):** shows an overall remaining-time estimate right on the
  progress row, displays "Finishing…" while Telegram confirms completed uploads, keeps iOS continued-processing
  progress advancing smoothly during large videos and file preparation, and surfaces failure counts and wait notices
  directly in the Dynamic Island.
- **Faster Free Up Space & smoother thumbnails (iPhone & Mac):** skips redundant verification round-trips for items
  verified moments earlier, batches PhotoKit lookups, reports confirmation progress, and improves thumbnail pipeline
  handling.
- **Passphrase setup & device polish (iPhone, Mac & Android):** clearer passphrase validation and encryption settings,
  readable device model names in Telegram sessions, and safer Android app startup.
- **Sign-in, viewer, and safety hardening (iPhone, Mac & Android):** fixes Telegram sign-in initialization races and
  send timeouts with friendlier error messages, prevents PhotoKit and Google Sign-In continuation crashes, stages
  library exports on the destination volume off the main thread, blocks Free Up Space while locked, and clarifies
  Failed Uploads cleanup.

## 1.2.1, 2026-12-05

- **Encryption & header hardening (iPhone, Mac & Android):** an encrypted library can no longer silently downgrade to
  unencrypted if its channel header is replaced or damaged, Swift and Kotlin header parsers now agree on malformed
  headers, and encrypted libraries refuse plaintext items during scans.
- **Adaptive upload pacing & clearer status (iPhone, Mac & Android):** keeps healthy accounts at full speed while
  gently warming up brand-new Telegram sessions, spaces every message send (including thumbnails and screen copies),
  backs off automatically after a `FLOOD_WAIT` and recovers once sends succeed, shows clear minute-based wait notices,
  and gives plain next steps if Telegram ends a session externally.
- **Android share & video fixes:** validates incoming share URIs to `content://` from external apps only, and backs up
  videos with unsupported codecs (such as `.avi`) even when Android can't generate a thumbnail instead of retrying
  them endlessly.
- **Build & privacy transparency:** pinned Android TDLib to its full 40-character commit hash, added the Gradle
  wrapper SHA-256 checksum, and documented what metadata Telegram can still see (approximate file size, upload time,
  and file role) in [PRIVACY.md](../PRIVACY.md).

## 1.2.0, 2026-12-03

- **Faster photo and video viewer (iPhone & Mac):** interruptible Apple-Photos-style open and swipe-down dismiss, RAM
  pre-decoding for adjacent photos so swiping lands without black frames, and smoother zoom and pan handling.
- **New video scrubber (iPhone):** direct drag and tap seeking with a buffer progress bar, accurate remaining-time
  clock, automatic fallback if a cloud video fails to play, and clean pause on calls or screen lock.
- **Optimize library:** new one-tap maintenance tool in Settings that builds missing screen copies for large/RAW photos
  (5 MB or larger) and fast versions for large videos, and cleans up redundant copies on smaller photos without
  touching originals.
- **iCloud Keychain recovery (iPhone & Mac):** optional Face ID / Touch ID-protected recovery key backup in iCloud
  Keychain, and passphrase reset directly from sign-in.
- **Timeline filters & Collections status:** filter the timeline by All Photos, In the cloud, Only in the cloud, or Not
  backed up; Collections now shows cloud backup status at the top.
- **Better Save All to Photos:** checks free disk space before saving, handles Photos permission states clearly, offers
  a Save to Files fallback for files Photos refuses, and evicts temporary downloads during bulk restores.
- **Backup & Android fixes:** manually chosen items now jump to the front of an active backup queue; ignores brief iOS
  Wi-Fi Assist flickers on normal Wi-Fi; verifies trashed items before recovery; drops queued items outside tightened
  filters; and on Android improves WorkManager constraint updates, offline queuing, single-slot MediaCodec transcoding,
  and temp-folder cleanup.

## 1.1.0 (iOS), 2026-12-03

- **Now on the App Store:** Lelvo for iPhone is available on the [App Store](https://apps.apple.com/app/lelvo-photo-backup/id6831005023).
- **Clearer setup:** new onboarding walkthrough explaining how your library stays private and encrypted on your device.
- **Redesigned Settings and Delete library:** cleaner Settings layout, and the option to delete your Telegram library
  from **Settings → Delete library** with Face ID confirmation.
- **Album headers and Search home:** albums now open with a header showing their cover and count, and Search shows
  places, months and photo types before you type.

## 0.5.0, 2026-11-28

- **Switching libraries stops the backup:** switching to another library, or creating one, stops a backup that's
  running without turning automatic backup off. The old library's stop message goes away. Anything that didn't finish
  uploads on the next run.
- **Clearer stop messages:** when a backup stops, the Backup tab offers the next step, **Sign in again** or **Open
  library settings**. On iPhone, Mac and Android.
- **New library screen:** the Create library button no longer covers the passphrase fields while the keyboard is up.
- **Dynamic Type:** the country code field and the rounded buttons grow with larger text sizes. Counts of one now
  read "1 item", "1 file" and "1 upload".
- **Android, ready for Google Play:** Lelvo no longer asks for location access (it only reads the place saved in each
  photo), and Google's on-device image labelling sends no usage statistics. MapLibre and ML Kit are now in the
  acknowledgements.
- **Privacy policy:** now covers Google Play's Data safety section and the Android Keystore, and says plainly that
  Lelvo has no ads and no payments.

## 0.4.0, 2026-11-24

- **Reliability, speed and privacy across iPhone, Mac and Android:** fixed TDLib startup deadlocks and infinite download retries, made PhotoKit exports and background backups stop cleanly when cancelled or expired, shared Telegram `FLOOD_WAIT` pauses across uploads and sync, improved video playback (keep screen awake, replay from the end, pause when headphones unplug, smoother gestures), moved heavy Photos/Collections/Settings work off the main thread, stopped an idle 60Hz scroll loop on Android, and kept Locked Folder items out of exports, Save All, geocoding and Similar Photos.
- **Mac backs up new photos within a minute:** while Lelvo is open, even with its window closed, new photos are backed up about a minute after they reach Photos, not once an hour. Turn on **Open at login** in Settings so this continues after a restart.
- **Android backs up new photos on its own:** new photos are noticed without waiting for Wi-Fi or the charger, and the upload continues in short runs, including on battery. Opening Lelvo starts a backup when photos are waiting. If the phone is blocking background backup, the Backup tab says so and opens the setting that fixes it. A long backup that Android stops continues in the background. An optional morning note and a stuck reminder show counts only.
- **Backup runs without opening Lelvo:** opening Lelvo starts backing up new photos at once, and iPhone's short
  background moments upload new photos and small videos. Overnight, Lelvo backs up everything still waiting, also
  when the iPhone isn't charging (unless Only while charging is on).
- **Faster backup (optional):** a Camera automation in Shortcuts backs up new photos within about a minute. Lelvo
  shows each step, checks that it works, and tells you in Settings if it stops. Back Up New Photos is also quicker
  when there's nothing new.
- **Backup notifications (optional):** a short note after an overnight backup, and a reminder when photos have been
  waiting for days. They show only counts.
- **Automatic backup is offered at setup:** the last setup screen now asks whether Lelvo should back up new photos
  automatically, and it starts switched on. If you finished setup before this, the Backup tab asks once.
- **Import from Google Photos or Google Drive:** Backup → Tools walks through Google Takeout. Lelvo reads each zip and
  uploads the photos and videos to your Telegram library, with the date, place, albums and favourite Google kept.
  When a zip is done, you can delete it and add the next one. Nothing is deleted unless you confirm. The import
  screen shows one step at a time, the photos as they arrive, and a button to see everything you imported. Live
  Photos and edited copies are never uploaded twice, and a large Takeout stays fast.
- **Always end-to-end encrypted:** every new library is locked on your device before upload, so Telegram stores only
  files it can't open. There's no unencrypted choice any more. Libraries you already have keep working exactly as
  before.
- **Creating a library:** a short card says what matters before you start: your passphrase opens your library, a
  recovery key comes next, and losing both means nobody can open your photos. The recovery key screen is calmer,
  with the key in easy-to-copy groups. A second library gets its own name, like "Lelvo Library 2".
- **Saved in Passwords (iPhone):** your iPhone offers to save a new library's passphrase in the Passwords app and
  fills it in when you set up a new iPhone.
- **Passphrases work everywhere:** one typed with curly quotes or dashes on iPhone now opens your library on a Mac
  too, and the other way round.
- **Fixed:** after reopening the app, Libraries could show nothing and signing in again could hang. Lelvo now asks
  you to sign in again instead, and your library stays as it is.
- **Videos stop when you close them:** the sound stops the moment you tap ✕ or start a swipe down, like Photos. A
  swipe you let go keeps playing, nothing plays after the viewer has closed, and music a video paused comes back.
- **Signing in:** the code screen shows where your code went. When Telegram sends it to the Telegram app, a short
  picture of the Telegram chat says so, and **Open** takes you straight to that chat. SMS codes say "Check your
  messages". If nothing arrives, **Didn't get it?** asks Telegram to send it by SMS or call once its wait is over.
- **Favorites:** a small heart marks favorite photos and videos in every grid, like Photos, on iPhone and Mac. It
  follows hearts set in Lelvo and in Apple Photos.
- **Mac:** the app is now signed and notarized by Apple, so it opens straight away. No more trip to Privacy &
  Security on first launch.
- **New look:** a new logo, a camel whose neck flows into a cloud, and a new violet across the app, the app icon
  (with dark and tinted versions on iPhone) and the website.
- **Opening:** a cold launch zooms through the logo into your library in under a second. Coming back from another
  app shows nothing, and a tap skips it.
- **Backing up:** each photo flies into the logo's cloud the moment Telegram confirms it, the counts roll instead of
  jumping, and a check appears when everything is safe.
- **Free up space:** after you confirm, the photos fly into the cloud and the space freed counts up on the page,
  instead of an alert. Cancelling iOS's prompt no longer shows an error.
- **End of setup:** once your first photo is safe, a short animation pulls your recent photos into the logo.
- **Talk to us:** Report a problem and Suggest a feature offer two ways: **Post in the Lelvo group** copies a
  ready-to-fill report (app version and phone model, nothing personal) and opens the right topic in the Lelvo group on
  Telegram, or **Email**. Settings → Help has the Lelvo group too, and a short note after your photos first appear
  explains why we ask: Lelvo collects nothing, so we can't see when something goes wrong.
- **Privacy policy:** now says plainly what place names and maps ask Apple, and covers Android.
- **Smoother and calmer:** haptics arrive with the touch and only for results and picks, messages at the bottom
  never block the buttons under them, a library that takes a moment to load shows its grid instead of a spinner, and
  decorative motion rests in Low Power Mode and with Reduce Motion.
- **Selecting photos on iPhone, like Photos:** once you pick something, the tabs make way for three floating
  buttons: Share, Back Up in violet, and Delete. Tap the count at the top to see only what you picked. Select All,
  Add to Album, Save and Favorite are in the ••• menu with their names. Delete asks in words whether to remove items
  from this iPhone, delete them from the backup only, or delete them everywhere, and says first if any aren't backed
  up yet.
- **Albums and Favorites, in beta:** add photos to an album or make a new one, and favorite them, on iPhone and Mac,
  including photos only in your Telegram library. Every device shows the same albums and favorites, and saving a
  photo to Photos puts it in its albums and Favorites there.
- **Favorites match Apple Photos:** a favorite you add or remove on one device now changes in Apple Photos on your
  other devices too, and a heart you tap in the Photos app reaches your other devices. Changes arrive in about 15
  seconds instead of up to a minute. Re-scan the Telegram library also checks favorites and tidies up.
- **Photos behind the tab bar (iPhone):** like Photos, your photos now run behind the glass tab bar, with no black
  strip under it.
- **Fixed:** messages shown while Settings was open on iPhone were hidden behind it.
- **New web address:** the website is now [lelvo.app](https://lelvo.app), with a new About page.
- **Removed from backup:** photos you deleted from your backup but kept on your iPhone or Mac now have their own row
  on the Backup page. Back them up from there whenever you like. They never upload again on their own.
- **Stop a download:** the × on a video or photo download now stops it straight away, and Share shows progress on
  iPhone, so you can see it working instead of tapping again. On Mac, Share, Export and Save to Photos show progress
  with a stop button.
- **Better search:** searching "beach" also finds shore, ocean, sand and coast, and other common words work the same
  way. On Mac, the Search page has a new design, and letters are no longer lost while the results appear.
- **Clearer Similar:** the button now says "Select extras to delete", and photos that will be deleted show a red
  trash icon.
- **Backup page (iPhone):** Duplicates now has one button, in Collections, and Retry says what it did.
- **Memories:** Pause now responds to a tap, and a photo that can't load says so and moves on.
- **Large libraries:** big photo grids now update without holding up the screen, and temporary share copies are
  cleaned up after a day.
- **Mac grid:** photos sit evenly when scroll bars are always shown, and VoiceOver can now read each photo.

- **Picture in Picture removed:** videos now stop when you leave Lelvo. AirPlay and playback speed stay.
- **Keep a second copy (Mac):** pick a folder on an external drive, a NAS or your Mac once, and Lelvo keeps your
  whole library there, up to date, in Year/Month folders. Nothing is ever deleted from it, and an unplugged drive
  just pauses until you connect it again.
- **New icon:** a sunset photo folded into an L, with a padlock for your private library.
- **Recently Deleted on all your devices:** delete a photo from your backup on your Mac or iPhone, and it moves to
  Recently Deleted on your other devices too, with the same days left. Recover it from any of them. A photo still
  in Apple Photos stays there, and Lelvo doesn't upload it again unless you tap Back up.
- **Swipe to select, like Photos (iPhone):** in Select mode, swipe sideways across your photos to select everything
  between, across rows. Hold near the top or bottom edge to keep scrolling. Starting on a selected photo deselects.

## 0.2.0, 2026-10-31

- **New name: Lelvo** (was Memvo, and CloudGallery before that), with new bundle IDs, so it installs as a new app:
  sign in once and your library comes back. Existing libraries in Telegram keep working unchanged.
- **Report a problem or suggest a feature** from Settings. Lelvo opens Telegram or GitHub with your message ready
  and adds what the app runs on; nothing is sent until you press send.
- **Backups that don't get stuck:** photos you delete from your phone while they wait in the queue are dropped, an
  upload that stops moving for 3 minutes is retried, and photos go before videos. Each upload shows about how long
  is left.
- **Sign out and reset** shows the welcome screen at once, instead of leaving Settings on screen for a few seconds.
- **Own repository.** Lelvo is now a standalone, community-driven project under the GPL-3.0, with a
  contributor agreement, issue forms, an `approved`-issue rule for pull requests, CI on every pull request and
  automated reviews. The iOS and Mac apps live side by side (`iOS/`, `macOS/`, `Shared/`).
- **Sign-in:** login codes of any length (Telegram sends 5 or 6 digits) and codes sent as a word or phrase.
- **Telegram account problems** are explained plainly: frozen accounts, and limits on creating channels.
- **About** shows the source code, license, privacy policy, help and the licenses of included libraries.
- **Privacy manifests** for both apps (no tracking, no data collected).
- Release builds no longer contain the test switches used by UI tests.
- **Sign-in starts at your phone number** in every build; a build without Telegram app keys asks for them after.
- **iPhone only** for now (it still runs on iPad in iPhone mode), and a **demo library** for App Review that never
  connects to Telegram.
- New website pages: [changelog](https://lelvo.app/changelog) and
  [privacy policy](https://lelvo.app/privacy).
- **Fast cloud videos:** each video you back up also gets a small fast version (about a tenth of the size), so it
  plays at once from your Telegram library. The quality button in the viewer switches to the original at any time,
  and older videos can get one with Make Fast Version. Cloud videos seek instantly, keep playing when you switch
  between Wi-Fi and mobile data, and the videos on screen and the photos next to the one you're viewing are fetched
  ahead so they open at once.
- **Saving a cloud video** shows its progress and can be cancelled.
- **Recently Deleted for your backup:** deleting from the cloud keeps the item for 30 days, so you can recover it.
- Versions restart at **0.1.0** for both apps in this repository, released with a one-button Release workflow. Compiler warnings fixed on both platforms.
- **Backups keep everything Photos keeps**, and **Save to Photos puts photos back as they were:** the original with
  its edit (Revert in Photos still works), the RAW of RAW + JPEG photos, Live Photos, favourites, hidden photos and
  the same albums. Photos backed up earlier get the missing pieces from your iPhone or Mac at the next backup.
- **Include hidden photos** in the backup (off by default). Lelvo never shows them, and they come back hidden.
- **Share Original** (touch and hold Share on iPhone) and **Export Unmodified Original** on the Mac.
- **Save all to Photos** (Backup → Tools): everything that's only in your Telegram library back to Photos in one go,
  with a space check first, progress and Stop. If it stops, run it again and it continues.
- **Your library comes back faster on a new device:** Lelvo keeps a compact index of your library in your Telegram
  library, so a new iPhone or Mac shows everything after reading only the latest changes, then checks the rest in the
  background.
- **Change your passphrase, and a recovery key** for encrypted libraries: if you forget the passphrase, the recovery
  key opens your library. Libraries created before get one in Settings → Libraries → Add a recovery key; your photos in
  Telegram stay exactly as they are.
- **Big photos open at once from the cloud:** RAW photos and photos over 3 MB get a small screen copy when backed up,
  shown immediately while the original loads when you zoom in. Photos backed up earlier get one gradually, from files
  already on your iPhone or Mac. Sharing, saving and exporting always use the original.
- **Smoother timeline during a backup** in large libraries: only the photos that changed are updated, instead of
  the whole library being read again every second or two.
- **Your other device's changes show at once:** while Lelvo is open, photos backed up or deleted on your iPhone or Mac
  appear on the other one within seconds, instead of at the next scan.
- **Faster, lighter backups:** new photos are found from Photos' list of changes instead of reading the whole library
  each time, a photo is no longer exported and checked again when its upload is retried, and big videos in an
  end-to-end encrypted library no longer need a full encrypted copy on disk. When space runs out, the item says how
  much to free up.
- **Fixed:** resuming an interrupted upload of a very large video in an end-to-end encrypted library could store a copy
  that couldn't be opened. Such uploads now start that file again.
- **Smoother cloud videos** with less battery: playback waits for Telegram's progress instead of asking every 40 ms,
  and encrypted videos decrypt each piece once.
- **Four tabs, like Google Photos:** Photos, Collections, Search and Backup. Settings opens from the gear at the top of
  every tab.
- **Collections:** Memories (trips included), recent days, albums (Favorites and Screenshots first, then WhatsApp, Instagram and
  your other albums), a map of your photos, media types, documents and receipts, and duplicates. Each shows the first
  few; Show More opens the rest.
- **Memories,** made on your iPhone or Mac: years ago on this day, recent highlights, trips with their place names, and
  themes like pets, beaches and food. Play one like a story; swipe down to close.
- **Search** for places, months, text in photos and things in them, all on your device. Your recent searches come first.
- **Map** of every photo and video with a location, phone and cloud alike.
- **Similar photos** in Duplicates: bursts and near-identical shots grouped, with the best one marked.
- **Video viewer:** double-tap a side to skip 10 seconds, see frames while you scrub, and long videos continue where you
  stopped.
- **Big videos on a full phone:** before backing up, Lelvo checks there's room for the copy it uploads, and tells you
  how much space to free instead of failing with an unclear error.
- **New first run:** a short intro that shows what Lelvo does with real app screens, who can see your photos,
  straight answers to the questions people ask before trusting a backup app, and your own library in numbers.
  A new library gets a name for you, and you only choose Standard or end-to-end encrypted, with a preview of what
  Telegram stores. Then you pick your first photo and watch it arrive. Returning users get a welcome back with their
  library count.
- **Encrypted backups pick up where they stopped:** if a big video's upload is interrupted (the app closes or the
  connection drops), it continues from the next part instead of starting the whole file over.

## Before this repository

Released from the earlier fork, under the name CloudGallery, as iOS 1.0.0 and 2.0.0 betas. If you installed one of those, delete it and install
0.1.0; your library comes back when you sign in.

### 2.0.0-beta.1 (iOS), 2026-10-23
- **Telegram user account via TDLib** replaces the Bot API: no 50 MB / 20 MB limits; files over 2 GB (4 GB Premium) are split automatically.
- **Cloud format 1** (docs/CLOUD_FORMAT.md): one document per resource with versioned caption JSON; restore by scanning channel history (no index file).
- Persistent upload queue with verification, FLOOD_WAIT handling, 2 concurrent uploads, failed-items screen with Retry.
- Streaming video playback with instant seeking, PiP, AirPlay and playback speed; prefetching of adjacent videos.
- Optional end-to-end encryption chosen at library creation (PBKDF2 600k, chunked AES-GCM, encrypted captions).
- Albums tab, year/month/day timeline, date scrubber, drag-to-select, delete from iPhone, codec/HDR info.
- Selection filters: photos/videos only, date range, charging only; capped caches with TDLib storage optimizer.
- UI smoke tests; cross-platform test vectors.
- Docs: issues analysis, architecture, cloud format.

### 1.0.0 (iOS), 2026-10-23
- First native iOS app (SwiftUI) using the Telegram Bot API: original-quality backup, Live Photos, SHA-256 de-duplication, background `URLSession` uploads, an encrypted pinned index for restore, optional E2E encryption, gallery and viewer, Free Up Space (off by default), and Shortcuts actions.
- CI builds an unsigned IPA with Xcode 26.6 and Xcode 27.1.

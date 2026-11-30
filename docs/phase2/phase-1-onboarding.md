# Phase 1 — Onboarding: one app, any storage

Status: **design approved by the owner, 2026-11-30.** Build from this file and the mock-up.

- **Mock-up (source of truth for look and motion):** [`onboarding-mockup.html`](onboarding-mockup.html). Open it in a
  browser; tap through the phone, open every sheet. Where this file and the mock-up disagree, this file wins.
- The mock-up is drawn as iOS in dark mode. Ship light and dark on every platform. Android follows Material 3 (see
  [Platform mapping](#platform-mapping)); never copy iOS chrome onto Android.

## Goal

The welcome flow sells Lelvo, not a storage company. Lelvo is the one app for keeping every photo; where photos are
stored is chosen later, inside the app. Onboarding ends in the app, never on a sign-in or account screen.

## What onboarding gets across

Value density, not length. Five pages, under 30 seconds, one decision per page. Each page proves one thing and has
one motion that plays once. Depth is one tap away in sheets, so people see that the app does a lot without longer pages.

1. A feeling first: their memories, safe.
2. Why switch from a regular photo cloud (comparison).
3. How much it does (features).
4. Why it's trustworthy: end-to-end encrypted, always, on any storage (D-010).
5. Proof with their own library: their memories, counts and space to get back.

## Rules

- **No sign-in, registration or account creation in onboarding** (D-008). Storage sign-in starts from "Turn on
  backup" inside the app.
- **Show only what ships in that build** (D-009). Lelvo Cloud, Plus tags and storage kinds appear only once they work
  and can be bought. No "coming soon", no disabled rows (Q3).
- **Never** "unlimited", "free storage" or "never lose" (Q4). Say "no storage bill".
- **No competitor names in the app** (Q7). Compare with "Most clouds".
- **Telegram notice stays visible on page 1** while Telegram is offered: Telegram API terms 2.2 require it "in the
  in-app intro" (Q5). Other companies (Google, Dropbox) appear only in the "Learn more" sheet, and only once they ship;
  Google's own disclosure goes in context, on its sign-in step.
- **Telegram API terms 3.2:** once Plus or Pro can be bought, every store description lists how the app makes money.
- **Every row, tile and FAQ answer must be true on that platform in that build.** Drop a line rather than over-promise.
  Before release, check "Search runs on your iPhone", "No ads, no tracking", albums and Android parity.
- **Every line that names a storage kind is built from one list of enabled kinds**, so Debug and Release can't drift.
- Copy: Calm voice (Q6), plain words, no exclamation marks. "iPhone" is `Device.name` on Apple, "phone" on Android.

## Layout and hierarchy (every page)

One rule, so the flow reads as one product:

- **Read text starts at the left edge:** titles, body, lists, links. Centred multi-line text is hard to read and
  breaks titles badly (an orphaned "photo." on page 1 was the reason for this rule).
- **Centred only:** the page dots, the full-width button, the fine print under the button (as in Apple's own setup
  screens), and pictures as objects (photo wall, seal, memories cover). Sheet hero blocks (icon + title) are centred.
- **One reading order per page:** title → body (1–2 lines) → the page's content → link (if any) → dots → button →
  fine print. Nothing competes with the title: no accent-coloured line above it.
- **Type scale (iOS pt / Android sp):** page 1 title 40, other titles 34, bold, at most 2 lines with balanced breaks
  (break by hand where needed: "One app for / every photo."). Body 17, secondary colour, at most 2 lines. Rows and
  tiles 15. Captions 13. Fine print 12, secondary colour, at most 2 lines. Links 15, accent. Respect Dynamic Type /
  font scale: text grows, the page scrolls if it must, nothing is cut off.
- **Spacing (8 pt grid):** side margins 24; title → body 8; body → content 16–24; content → link 12; dots → button 16;
  button → fine print 12; bottom safe area respected.
- **Contrast:** primary text full white / black; all smaller grey text (body, captions, fine print, "Most clouds"
  column) uses the secondary colour, about 60% (≈ 6:1 on black), never lighter: 45% is only ≈ 3.9:1 and fails WCAG AA
  for small text. Use the system secondary label colours (`.secondary` / `onSurfaceVariant`). Accent is for the
  button, checks, links and the lock only.

- **Light and dark, both required on iOS, macOS and Android.** The mock-up has a "Phone theme" switch; check every
  page and sheet in both. Use system colours so the theme follows the device: iOS/macOS `systemBackground`,
  `secondarySystemBackground` for cards, grouped backgrounds for sheets, `.primary` / `.secondary` labels,
  `separator`; Android Material 3 `surface`, `surfaceContainer` / `surfaceContainerHigh`, `onSurface`,
  `onSurfaceVariant`, `outlineVariant`. Accent: `AccentColor` light `#4E01F1` / dark `#9B7BFF` (from
  `design/tokens.json`); white button text on it in both. Text over photos (memories cover) stays white on a dark
  gradient in both themes. Shadows are lighter in light mode. No hard-coded black or white backgrounds.

## Flow

```
1 One app for every photo        photo wall (top 60%), left-aligned text (bottom 40%)
2 How Lelvo compares             8 rows · sheet: full comparison (23 rows)
3 Everything in one app          8 tiles · each tile opens a detail sheet · sheet: everything Lelvo does (17)
4 End-to-end encrypted. Always.  lock and seal · storage choices · sheet: Questions (FAQ, 8)
5 12,408 memories                Photos permission first, then their memories and numbers
  ↓ Start using Lelvo
Timeline of phone photos + "Back up your photos" card → Turn on backup → storage chooser → sign-in → library
```

Back: a Back button (iOS) / system back and predictive back (Android) on pages 2–5. Swipe moves between pages.

## Pages

### 1 · One app for every photo

- **Layout:** photo wall fills the top 60% and fades to the background; the text block sits in the bottom 40%,
  left-aligned. Clear space between text and the page dots.
- **Photo wall:** three columns tilted about −8°. Before Photos permission there are no user photos, so use bundled
  demo images (small, pre-decoded). Motion: columns drift in opposite directions for about 9 s, then stop.
- **Title (40, bold, left, two lines):** "One app for / every photo."
- **Body (17, secondary):** "Back up every original, free up space, and keep it all private."
- **Trust line under the body (13, secondary; lock symbol in accent):** "End-to-end encrypted · Open source"
- **Button:** Get started
- **Fine print (12, secondary, centred under the button, two lines, always visible):** "Lelvo uses the Telegram API and
  is part of the Telegram ecosystem. It's independent of every storage company. **Learn more**"
- **Learn more sheet — "Independent, by design":** "Lelvo is an independent, open-source app. It isn't made, endorsed
  or approved by any storage company, and none of them can open your photos." Section "Storage Lelvo works with", one
  row per shipped kind. Telegram row: "Lelvo uses the Telegram API and is part of the Telegram ecosystem. Not made,
  reviewed or approved by Telegram." When Google Drive ships: "Not affiliated with or endorsed by Google."

### 2 · How Lelvo compares

- **Title:** "How Lelvo compares" · **Body:** "What you get, next to most photo clouds."
- **Grouped list**, columns *Lelvo* (filled accent check) and *Most clouds* (secondary text). Checks pop in 90 ms
  apart, once.

| Row | Most clouds |
|---|---|
| End-to-end encrypted, always | Usually not |
| Choose where it's stored | No |
| Every original, full quality | Not always |
| No ads, no tracking | Not always |
| Keep a second copy on a drive | Rarely |
| Import from another photo service | Rarely |
| Readable without the app | Rarely |
| Open source | Rarely |

- **Link:** "See the full comparison ›" opens a sheet titled "Lelvo and other photo clouds", in four groups.
  ✓ = check mark; text = what's shown.

| Group | Row (detail line) | Lelvo | Most clouds |
|---|---|---|---|
| Privacy | End-to-end encrypted, always (No setting to turn it off) | ✓ | Usually not |
| | Locked on your iPhone before upload | ✓ | Usually not |
| | Search runs on your iPhone (Your photos aren't scanned in the cloud) | ✓ | Often in the cloud |
| | No ads, no tracking | ✓ | Not always |
| | Open source (Anyone can check the code) | ✓ | Rarely |
| Storage | Choose where it's stored (An account you already have, your own cloud, or Lelvo Cloud — name only shipped kinds) | ✓ | No |
| | Every original, full quality (Nothing compressed) | ✓ | Not always |
| | Readable without the app (A documented format) | ✓ | Rarely |
| | Download everything, any time | ✓ | ✓ |
| | Keep a second copy on a drive (Mac, external drive or NAS) | ✓ | Rarely |
| Photos and videos | Phone and cloud in one timeline | ✓ | ✓ |
| | Free up space safely (Only what's checked as backed up) | ✓ | ✓ |
| | Search by places, dates and kinds | ✓ | ✓ |
| | Memories and a map | ✓ | ✓ |
| | Albums and favorites (Stay in sync with Photos) | ✓ | ✓ |
| | Duplicates and similar photos | ✓ | Sometimes |
| | Videos play at once (No full download) | ✓ | ✓ |
| | Live Photos kept | ✓ | ✓ |
| | Import from another photo service | ✓ | Rarely |
| Where others are ahead | Search by faces and people | No | ✓ |
| | Edit photos in the app (Use Photos for edits) | No | ✓ |
| | Web app | No | ✓ |
| | Shared albums | No | ✓ |

"Where others are ahead" is deliberate: being straight about gaps makes the rest believable. Remove a row when Lelvo
gains the feature. "Keep a second copy on a drive" is Mac-only today: on iPhone and Android write "(on Mac)".

### 3 · Everything in one app

- **Title:** "Everything in one app" · **Body:** "Tap any feature to learn more." (tells people the tiles open).
  Eight tiles in a 2-column grid, rising in 60 ms apart, once. Each tile has a
  chevron and opens a detail sheet (icon, title, text, link "See everything Lelvo does ›").

| Tile | Subtitle | Detail sheet text | Symbol (iOS / Android) |
|---|---|---|---|
| Every original, backed up | Full quality, nothing compressed | The same files you took, at full quality, with their dates, places, albums, favorites and Live Photos. Big videos are split automatically. | `icloud.and.arrow.up` / `cloud_upload` |
| Free up space safely | Only what's backed up | Remove photos from your iPhone only when you choose, and only after Lelvo checks each one is complete in your backup. They stay in Recently Deleted for 30 days. | `internaldrive` / `storage` |
| Duplicates and similar | Pick the extras to delete | Lelvo finds exact copies and near-identical shots. You pick the extras to delete, and see each one marked before anything goes. | `square.on.square` / `content_copy` |
| Easy restore | Everything on a new phone | Sign in on a new iPhone or Mac, pick your library, unlock it, and everything is there. (Android: "on a new phone".) | `arrow.counterclockwise` / `restore` |
| Videos play at once | No full download | Long videos start in a moment, streamed from your backup without a full download. AirPlay and playback speed work too. | `play.fill` / `play_arrow` |
| Find any photo | Places, dates and kinds | Search by place, date, album and kind of photo. It all runs on your iPhone. (Add "Searching "beach" also finds shore, ocean and sand." only in builds where that search can be used, F3.) | `magnifyingglass` / `search` |
| Your best days | Picked for you | Memories gathers your best days and trips, picked for you on your iPhone. | `sparkles` / `auto_awesome` |
| Every trip on a map | See where you were | See every photo where it was taken, from the place saved in each photo. | `map` / `map` |

- **Link:** "See everything Lelvo does ›" opens a sheet with 17 features in groups:
  - **Backup:** Every original, backed up · Automatic backup (new photos in the background) · Easy restore · A second
    copy on a drive (Mac: external drive, NAS or folder)
  - **Space:** Free up space safely · Duplicates and similar photos · Recently Deleted on all devices (30 days)
  - **Find and relive:** Search · Memories · Map · Albums and favorites (stay in sync with Photos) · Videos play
    at once (AirPlay, playback speed)
  - **Privacy:** End-to-end encrypted, always · Passphrase and recovery key (saved in Passwords if you like) · Open source
  - **Everywhere:** iPhone and Mac (Android build: iPhone, Mac and Android) · Import from another photo service
  - Footnote (only once Plus can be bought): "Plus features have a Plus tag."

### 4 · End-to-end encrypted. Always.

- **Picture:** a photo card; a round accent lock snaps onto it (spring); the photo fades into a sealed file card
  ("094f94fb.cge", a line of ciphertext, "Only you can open it"). Once.
- **Title:** "End-to-end encrypted. Always." · **Body:** "Every photo is locked on your iPhone before upload, on any
  storage you choose."
- **Storage choices** (grouped list, lock symbol per row, only shipped kinds): "An account you already have — No storage bill" ·
  "Your own cloud — Plus" (once Plus can be bought) · "Lelvo Cloud — Pro" (once it ships).
- **Link:** "Questions? ›" opens the Questions sheet: "Straight answers, including the parts that aren't in our
  favor." Rows expand on tap (iOS `DisclosureGroup`, Android expandable list item):
  1. **Can Lelvo see my photos?** No. Every photo is locked on your iPhone before upload, and only your passphrase
     opens it. We have no way to see your library.
  2. **Can the storage company see them?** No. Wherever you keep your library, it only stores files it can't open.
  3. **Will Lelvo delete photos from my iPhone?** Only when you choose Free Up Space, and only items Lelvo has checked
     are complete in your backup. You confirm every deletion, and they stay in Recently Deleted for 30 days.
  4. **What does storage cost?** It depends on where you keep your library. With an account you already have, there's
     no storage bill. With your own cloud, it uses your plan there. (Add Lelvo Cloud only once it ships.)
  5. **What if I forget my passphrase?** Your recovery key opens the library and lets you set a new passphrase. If you
     lose both, nobody can open your photos, including us. Keep them in a password manager.
  6. **What if I lose my storage account?** Your library goes with it. For a second copy, download a copy of your
     library to a drive or folder at any time.
  7. **What if Lelvo stops being developed?** Your photos stay where you keep them, as normal files in a documented
     format. The code is open source, so anyone can keep it going.
  8. **Is Lelvo made by Telegram?** No. Lelvo uses the Telegram API and is part of the Telegram ecosystem, but it's an
     independent project, not made or approved by Telegram.

  The same answers go in Help. Keep the existing longer FAQ on the website.

### 5 · 12,408 memories

Photos permission is asked first (pre-prompt explains why; App Review 5.1.1(iv): no skip, button says "Continue").
After access is granted:

- **Memories cover:** three of the user's own photos deal in like an Apple Memories cover (two tilted behind, one in
  front). The front card shows their year range ("2018 – 2026") and "Eight years of memories", and slowly zooms out
  (about 7 s, once).
- **Big number (62, bold, left):** the item count (count-up once), then "memories. Let's keep them safe." (20, semibold).
- **Row of three:** Photos · Videos · Years (count-up once).
- **Space bar:** "86 GB on this iPhone" and, in accent, "about 38 GB to free"; the bar fills to that share once.
  Below: "You can free that space once it's backed up. Counted on this iPhone; nothing is uploaded yet."
- **Button:** Start using Lelvo
- **Data:** all counts off the main thread. Years from one fetch of the oldest item. "To free" counts only items that
  would be backed up and are stored on the device; label it "about". Cover photos: three recent or favourite photos as
  small thumbnails (about 300 px), requested asynchronously; until they arrive, show the demo images, never a spinner.
- **Limited or denied access:** keep the existing limited / no-access states. Never show a made-up number.

### After onboarding: the app

Timeline of phone photos with a card at the top: icon, "Back up your photos", "Choose where to keep them.", button
"Turn on backup" → storage chooser → that provider's sign-in → library → passphrase.

## Motion and speed

- One motion per page, played once when the page becomes current: transform and opacity only, 300–650 ms springs; the
  photo wall drift (9 s) and cover zoom (7 s) are slow single passes. Nothing loops.
- Reduce Motion (iOS) / Remove animations (Android): show the final frame.
- No animated blur or material, no per-tile shadows, no per-frame layout. Images are bundled, downsampled and decoded
  off the main thread before the page is reached.
- Budget: no hitch over one frame during swipes and sheet opens on an iPhone 12-class phone and a low-end Android. Proof
  in each PR: Instruments "Animation Hitches" (iOS); Macrobenchmark frame timing or JankStats (Android).
- Haptics: light tap on "Get started", on Photos access granted, and when the lock snaps on page 4.

### Smooth from low-end to high-end

Supported floor: Android 10 (`minSdk 29`, includes 2–3 GB phones) and iOS 17 (iPhone XS / XR and newer). Each motion
has a full version and a reduced version for weak phones.

| Motion | Cost | Full | Reduced |
|---|---|---|---|
| Page swipe | Low | System pager | Same |
| Photo wall drift (page 1) | Medium: one large layer | 9 s, once | Still wall, 300 ms fade in |
| Checks, tiles, lock and seal (pages 2–4) | Low: under 10 small views | Spring, once | Same, 200 ms |
| Memories cover zoom (page 5) | Medium: one image scaled | 7 s, once | No zoom; cards still deal in |
| Count-ups (page 5) | Low: about 10 steps | Once | Same |
| Sheets | Low | System sheet | Same |

- **Reduced when:** Android `ActivityManager.isLowRamDevice()`, or `Build.VERSION.MEDIA_PERFORMANCE_CLASS` below 31
  together with under 4 GB RAM, or Battery Saver on, or "Remove animations"; iOS Low Power Mode (the existing
  `Motion.decorative` check) or Reduce Motion (final frame only).
- **Never in onboarding:** blur or material over moving content, animated shadows, video or Lottie backgrounds,
  infinite loops, full-size images, work on the main thread while a page animates.
- **Android:** transforms through `Modifier.graphicsLayer` (no relayout per frame); images loaded at display size
  (Coil `size()`), decoded off the main thread; add a Baseline Profile covering cold start and the intro (none exists
  yet); measure release (R8) builds only.
- **iOS:** transforms and opacity only; thumbnails via `preparingThumbnail(of:)` off the main actor; no `TimelineView`
  in onboarding.
- **Proof in each PR:** Android Macrobenchmark `FrameTimingMetric` (or JankStats) on a low-end device or an emulator
  limited to 2 cores and 2 GB, plus one mid/high-end phone; iOS Instruments "Animation Hitches" on the oldest iPhone
  available. Target: no frame over 16.7 ms during swipes, sheet opens and page motions.

### Performance findings in today's intro (from the code; confirm with Instruments)

- **Hook photo wall (high):** `TimelineView(.animation)` re-renders 64 tiles every frame, forever; each tile's badge has
  its own `.shadow`; an `.ultraThinMaterial` label over the moving wall re-blurs every frame. Replace with one layer,
  one offset animation, then still; no per-tile shadows; solid fill, not blur.
- **Privacy flow (medium):** `TimelineView` loop that never ends. Replace with the page 4 lock and seal, once.
- **Feature carousel (medium):** auto-advances every 2.6 s forever; 506×1100 JPEGs decode on the main thread on first
  show under a 20 pt shadow. Replace with the symbol tiles.
- **Count-up (low):** 36 state changes at 40 ms. Use about 10 steps with `.contentTransition(.numericText())`.
- **Android (low):** animations already run only on the visible page.

## Platform mapping

| Element | iOS / macOS (SwiftUI) | Android (Compose, Material 3) |
|---|---|---|
| Pages | `TabView(.page)` or custom pager; Back button pages 2–5 | `HorizontalPager`; system back and predictive back |
| Title / body | `.largeTitle.bold()` / `.body` secondary, Dynamic Type | `headlineLarge` / `bodyLarge` `onSurfaceVariant`, font scaling |
| Primary button | Capsule, accent fill, full width | Filled `Button`, full width, 56 dp |
| Grouped lists | Inset grouped rows like Settings | `Card` groups with `ListItem`s |
| Sheets | `.sheet` with `NavigationStack`, "Done", `.presentationDetents([.large])` | `ModalBottomSheet` with drag handle |
| FAQ rows | `DisclosureGroup` | Expandable `ListItem` with rotating chevron |
| Icons | SF Symbols (see page 3 table, `lock.fill`, `checkmark`) | Material Symbols (see page 3 table, `lock`, `check`) |
| Page dots | System page indicator | Small dots row, current one in `onSurface` |
| Colours | `Color.accentColor`, system backgrounds | `Lelvo.colors.accent`, Material surfaces; dynamic colour off for brand accent |

### macOS

The same five pages and sheets (`Shared/Views/Onboarding`), adapted to a Mac window, not a stretched phone:

- Window about 640 × 760 pt, content column max 520 pt, centred in the window; text inside it still left-aligned.
- No swipe: Continue / Back buttons, plus ← → arrow keys and Return for the primary button; Escape closes a sheet.
  Every control reachable with Tab and VoiceOver.
- Sheets are standard macOS sheets with a "Done" button; hover states on tiles, rows and links; pointer cursor
  on links.
- "iPhone" in copy becomes `Device.name` ("Mac"); "Free up space safely" and "Easy restore" text says "your Mac".
- Photos permission uses the macOS prompt; limited/denied states as today.
- Motion: same rules; reduce when Low Power Mode is on (`ProcessInfo.isLowPowerModeEnabled`) or Reduce Motion is set.
- Light and dark follow the system appearance.

## Tasks and owners

File ownership keeps Claude and Gemini off each other's files. Each agent reviews the other's PR against this spec.

| Task | What | Owner | Files | Status / done when |
|---|---|---|---|---|
| 1.1 | Approve design and copy | Owner | this file, mock-up | **Done 2026-11-30** |
| 1.2 | Store-policy check of this spec, findings recorded below | Claude | this file | **Done 2026-11-30** (Apple; F2–F4 open on Android) |
| 1.3 | Enabled-storage list + copy builder | Claude (Swift) / Gemini (Kotlin, done) | `Packages/LelvoCore`, `Shared/`; `android/core/.../onboarding/` | **Swift done 2026-11-30** (`OnboardingCopyTests`) |
| 1.4 | iOS/macOS intro: the 5 pages and sheets above | Claude | `Shared/Views/Onboarding/IntroView.swift` | **Built**; screenshots done; hitch proof on device open |
| 1.5 | iOS/macOS: app with no storage, "Turn on backup" card, chooser, sign-in behind it | Claude | `OnboardingView.swift`, `AppModel`, gallery | **Built**; iOS tour test passes; `rules-reviewer` clean; Mac tour not run |
| 1.6 | Android intro: the 5 pages and sheets above, Material 3 | Gemini | `android/app/.../onboarding/` | Screenshots light/dark, frame-timing proof |
| 1.7 | Android: app with no storage, card, chooser sheet | Gemini | `android/app/` | **Done 2026-11-30** (Gemini, verified on `Pixel_9`) |
| 1.8 | UI tests for the new flow | Claude (Apple) / Gemini (Android) | `UITests/`, `android/app/src/androidTest` | Tests pass |
| 1.9 | Docs: `PLAYSTORE.md`, `APP_STORE_RELEASE.md`, `MANUAL_TEST_PLAN.md`, review notes (no sign-in needed to try the app) | Gemini | `docs/` | Checklists match the new flow |
| 1.10 | Cross-review | Both | — | Comments resolved |

## Apple implementation notes (Claude, 2026-11-30)

Decisions made while building, for the cross-review (1.10):

- **State:** `onboardingComplete` still means "a library is set up" and gates everything that talks to storage (TDLib,
  sync, auto-backup, background tasks; the Mac no longer starts TDLib at launch without a library). A new `introDone`
  means "welcome pages seen": without a library the app opens as the same full app (tabs on iPhone, sidebar on Mac,
  same grids, viewer, Collections, Search, Settings), with the "Turn on backup" card over Photos/Library and a
  no-storage Backup tab/page.
- **Back Up without storage** (gallery, viewer, Mac toolbar, Move to Locked Folder) opens the chooser instead of
  queueing photos; queued items would otherwise upload later to whichever library came next.
- **Chooser** lists only kinds whose sign-in works in the build (Telegram today). Picking Telegram opens the existing
  sign-in at the phone step (`OnboardingView(signInOnly:)`); Back returns to the photos.
- **Settings** without storage: a "Storage: Not connected" row with Turn on backup replaces the Telegram and library
  rows; Sign out and reset, and on the Mac the Libraries and Export tabs, appear once a library exists.
- **Feature tiles** (page 3 and the "everything" sheet) use Settings-style coloured icon squares, as Android does.
- **Pager:** a system paging scroll view, so a swipe never counts as a tap on a tile; on the Mac a trackpad swipe also
  pages, next to ← → and Back/Continue.
- **Colour:** onboarding uses the brand `AccentColor` on the Mac too, not the system accent (`docs/DESIGN.md`).
- **Accessibility sizes:** comparison rows stack, the feature grid is one column, page 1 drops the photo wall and the
  Telegram notice scrolls with the text.
- **Motion:** each page's motion waits for the page slide to settle; the photo wall appears once its photos are decoded.

## Done when

- Fresh install on iPhone, Mac and Android reaches the timeline in 5 pages, with no sign-in, in under 30 seconds.
- Every sheet opens and scrolls smoothly; every line in it is true for that platform and build.
- Choosing Telegram from "Turn on backup" gives the exact same sign-in and backup behaviour as today.
- Release builds name only Telegram; Debug with Drive enabled names both.
- Store-policy check (1.2) has no open item. Core tests, iOS, Mac and Android builds pass with no new warnings.

## Store-policy findings

Task 1.2, Claude, 2026-11-30. Spec-level check (not a submission audit) against the
[App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and the
[Telegram API terms](https://core.telegram.org/api/terms) (fetched 2026-11-30), plus the code the copy describes.
Play policy for Android copy is Gemini's (1.9).

### Decided by the owner, 2026-11-30 (copy above updated)

| # | Rule | Finding | Fix (approved) |
|---|---|---|---|
| F1 | App Review 2.3.10 | Apple copy names another mobile platform: "Easy restore" detail ("…a new iPhone, Mac or Android phone…") and the "everything" sheet row "iPhone, Mac and Android". 2.3.10 bars names of other mobile platforms in the app unless there is approved interactive functionality; reviewers apply it unevenly. | Apple builds: "Sign in on a new iPhone or Mac…" and "iPhone and Mac". Android builds keep their own wording. Name Android on the website. |
| F2 | App Review 2.2 | "Albums and favorites (…; beta)" and the footnote "Albums are in beta." 2.2: betas don't belong on the App Store; an in-app "beta" label is a common flag. | Drop "beta" on Apple: either albums count as shipped (row stays, no label) or the row goes until they're finished. |
| F3 | App Review 2.1, 2.3.1 | "Find any photo" detail says "Searching 'beach' also finds shore, ocean and sand." That match uses the Vision labels in the full search index, which only Pro unlocks (`SearchModel.swift:128`), and Pro is off in Release (`ProStore.offered = false`). Release builds search places, dates, albums and kinds only. The line is untrue in today's build. | Release: "Search by place, date, album and kind of photo. It all runs on your iPhone." Restore the beach line when "things in a photo" search ships free or when Pro/Plus can be bought (built from the enabled-features list, like storage kinds). |
| F4 | App Review 2.3.1, 5.2.2; Q4 | Page 4 row "An account you already have — Free" sits next to storage and can read as "free storage", which the store rules ban. | "An account you already have — No storage bill", matching FAQ 4. |

### Fixed by rule (no decision needed; enforced by the 1.3 builder)

| # | Rule | Finding | Fix |
|---|---|---|---|
| F5 | App Review 2.1, 2.3.1; D-009 | "everything" footnote "Plus features get a Plus tag once Plus can be bought." promises an unreleased paid tier. | Omitted until Plus can be bought. Same for "Your own cloud — Plus", "Lelvo Cloud — Pro", FAQ 4's "your own cloud" sentence and the comparison "Storage" detail line: each built from the enabled list. |
| F6 | App Review 5.1.1(ii) | `NSPhotoLibraryUsageDescription` (iOS and Mac, `project.yml`) names "your own private Telegram channel". True while Telegram is the only kind; Info.plist strings can't follow the enabled list. | Keep for 1.x. When a second kind ships, change both to "…backs up your photos and videos to the storage you choose and shows them in one timeline." |
| F7 | App Review 5.1.1(iv) | Page 5 pre-prompt has one "Continue" button and no skip. If access is denied, the person must still reach the app (no-access state, link to Settings), never a dead end. | Required in 1.5; covered by a 1.8 UI test. |

### Clear

- **2.1 completeness:** every other row, tile and FAQ answer matches shipped code: Takeout import (`TakeoutImportView`),
  duplicates and similar (`SimilarPhotosService`), Memories, map (`PhotoMapView`), second copy is Mac-only
  (`SecondCopyService`, `#if os(macOS)`), which the spec already marks "(on Mac)". Drive stays `#if DEBUG` (D-004).
  App Review notes must now say the app opens without sign-in, and still give a Telegram test account for the backup path.
- **4.8 Login Services:** onboarding has no sign-in and Lelvo has no app account. Telegram (and later Drive) sign-in
  is access to the person's own content in that service, the exemption for clients of a third-party service. When
  Lelvo Cloud (Phase 8) adds a Lelvo account: offer Sign in with Apple or an equal option, and in-app account deletion
  (5.1.1(v)).
- **5.1.1:** no personal data collected in onboarding; counts on page 5 are computed on the device and the copy says
  nothing is uploaded. Moving sign-in behind "Turn on backup" removes sign-in for non-account features (5.1.1(v)).
- **Comparison (2.3.1):** generic "Most clouds", no names or logos (Q7); "Where others are ahead" keeps it fair.
- **Telegram 2.2:** notice stays visible on page 1 with "Learn more"; the store description already leads with it
  (`docs/APP_STORE_RELEASE.md`, description section). **2.3:** app title has no "Telegram".
- **Telegram 3.2:** nothing is sold today (`ProStore.offered = false`, Play side the same). The release that first sells
  Plus or Pro must list every monetization method in both store descriptions; already a checklist item in
  `docs/APP_STORE_RELEASE.md` and `docs/PLAYSTORE.md`.
- **Telegram 3.3** (sponsored messages in channels): Lelvo only opens the person's own private library channel; no
  change from today.

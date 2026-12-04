# Architecture

Two native apps, iOS and macOS, share one codebase for everything below the screens and one storage contract
([CLOUD_FORMAT.md](CLOUD_FORMAT.md)). Each signs in to the user's **own Telegram account through TDLib** and stores
everything in one private channel.

```
                ┌──────────────── Telegram (user account, MTProto) ────────────────┐
                │  Private channel "Lelvo Library"                           │
                │  one document message per resource/part, caption = CG1 JSON        │
                └──────────────────────────────▲───────────────────────────────────┘
                                               │ TDLib (TDLibKit / TDLibFramework)
 ┌─────────────────────────────────────────────┴──────────────────────────────────────────┐
 │ Shared/Services/Telegram                                                                 │
 │   TDService         one TDLib client: sign-in, sends confirmed by Telegram, ranged reads │
 │   LibraryService    create/pick channel, header, E2E keys, restore = scan history         │
 │   CloudUploader     encrypt (optional), split, one confirmed message per part, size check │
 │   MediaReader       byte ranges over parts + CGFE decryption (viewer, streaming, export)  │
 │   StreamingAsset    AVAssetResourceLoader on cgstream:// URLs → MediaReader               │
 │ Shared/Services                                                                           │
 │   BackupEngine      job queue: pending → uploading → verified | failed(reason), 2 lanes    │
 │   PhotoLibraryService  PhotoKit: candidates, original export, edits, save back            │
 │   FreeUpSpaceService   verify in Telegram, then delete through PhotoKit                   │
 │   BackgroundTasks   iOS: BGProcessing, BGAppRefresh, BGContinuedProcessing · Mac: hourly   │
 │ Packages/LelvoCore (no UIKit/AppKit, unit-tested)                                  │
 │   caption codec · CGFE encryption · part layout · LibraryIndexer · LibraryStore (SQLite)  │
 │   JobMachine · Deduplicator · RestoreLinker · LRUDiskCache · Redactor                      │
 └─────────────────────────────────────────────▲──────────────────────────────────────────┘
                                               │
 ┌──────────────────────────────┬──────────────┴───────────────────────────────────────────┐
 │ iOS/                         │ macOS/                                                     │
 │ SwiftUI + UICollectionView   │ SwiftUI + NSCollectionView                                 │
 │ grid, viewer, App Intents    │ sidebar window, viewer, inspector, menu bar extra           │
 ├──────────────────────────────┴───────────────────────────────────────────────────────────┤
 │ Shared/Views: sign-in, settings, backup dashboard, free up space, duplicates, gallery model│
 └──────────────────────────────────────────────────────────────────────────────────────────┘
```

`AppEnvironment` (in `Shared/App`) creates the services once per process; the UI, background tasks and App Intents all
use the same instance. `AppModel` holds UI-wide state (onboarding, tabs, sign-in sheet). `onboardingComplete` means a
library is set up and gates everything that talks to storage; `introDone` means the welcome pages were seen, so without
a library the app shows the device's photos and a "Turn on backup" card (Phase 2, D-008).

## Principles

1. **The channel is the truth.** The local SQLite index is a cache rebuilt by scanning history. Counts come from
   verified items.
2. **Bit-for-bit originals** are sent as documents with content-type detection disabled.
3. **Nothing is "backed up" until verified**: Telegram has confirmed the message and the document size equals the
   uploaded stream size, for every part.
4. **Resumable and durable**: job states and finished parts live in the index; a killed app resumes where it stopped.
5. **Honest limits**: `FLOOD_WAIT` is honoured exactly, at most 2 uploads run at once, 1.5 s apart, one account.
6. **Small caches**: LRU caps plus TDLib `optimizeStorage`. Viewing never permanently uses storage.
7. **No secrets in code or logs**: app keys come from an ignored xcconfig or the user, session and keys live in the
   Keychain (this device only), and every log line is redacted.

## Job queue state machine

```
          enqueue                  start                  sent + size ok
 (none) ─────────▶ pending ─────────────▶ uploading ─────────────────────▶ verified
                     ▲  ▲                    │  │
          retry/     │  └──── FLOOD_WAIT ────┘  │ error
          resume     │       (wait, same state) ▼
                     └────────────────────── failed(reason, attempts)
```

- `uploading → pending` on app kill. Before re-uploading, a run first scans recent channel history so an upload that
  finished while the app was gone isn't sent twice.
- Transient errors retry with exponential backoff, up to 5 attempts; then the item waits for a manual **Retry**.
- `verified` items with a local asset are eligible for Free Up Space, after a fresh check in Telegram.

## Import

Google Photos and Google Drive libraries come in through Google Takeout. Lelvo doesn't sign in to Google. The user
picks zip files, or an unzipped folder, in Files on iPhone or Finder on Mac. A security-scoped bookmark is kept so a
later launch can continue with the same files.

`TakeoutImporter` (`Shared/Services/Import`) reads each zip's central directory, plans one item per photo in
`TakeoutPlanner` (`Packages/LelvoCore`), and uploads through `BackupEngine`'s lane slots. Backup and import together
stay at two uploads, with the same gap and the same `FLOOD_WAIT` pause. Wi-Fi only applies. Charging only doesn't.
The cloud format doesn't change: each file is an ordinary item, encrypted like any other backup.

`import_sources` and `import_items` in the local index remember the zips and each item's status (`pending`,
`waitingForDetails`, `uploading`, `done`, `duplicate`, `skipped`, `failed`). They are a cache of this import, not
part of the channel. A zip is finished only when every photo and video in it is done, already in the library, or
skipped. Deleting it is a separate step the user confirms, through the security-scoped URL. The importer never
deletes a zip on its own. Files that aren't photos or videos are counted and listed, and never uploaded.

A photo with no date yet waits, because its JSON file may be in a zip that hasn't been added. **That's all my files**
uploads those with the date stored on the zip entry and lists them afterwards as imported without a date from Google.
A Live Photo video or an edited copy that arrives after its photo is already in the library is imported as its own
item, and the delete step names it.

## Streaming

`MediaReader.read(item, role, range)`:
1. Map the plaintext range to the stream range (identity for plain files; chunk-aligned ciphertext range for CGFE).
2. Map the stream range to parts (`PartLayout.segments`).
3. For each part, read through TDLib: the player keeps one continuous `downloadFile` window ahead of the playhead
   (`TDService.streamRead`); other reads fetch exactly their range (`TDService.read`), serialised per file because
   TDLib keeps one download per file.
4. Decrypt the needed chunks and slice them to the requested range.

`StreamingAsset` answers AVPlayer's content-information and data requests on a unique `cgstream://` URL per player.
Seeking works even when a MOV's `moov` atom sits at the end of the file, because the player requests that range first.
iPhone camera videos always put it there, so the neighbour prefetch fetches the start and, using
`MovieLayout.trailingIndexRange`, the `moov` box too.

### Video quality

A video can have a fast version (role `sp`): HEVC at ~2 Mbit/s, at most 1080p and 30 fps, `moov` first, encoded by
`StreamingCopyEncoder` (AVAssetReader/Writer, because export presets can't set a bitrate). Telegram sends free
accounts about 1 MB/s, so iPhone originals (15–60 Mbit/s) can't stream smoothly while the fast version plays at once.
It's made while the video is backed up, from the file already on the device (`StreamingCopyPolicy`: over 4 MB and
4 Mbit/s), or on request ("Make Fast Version" in the viewer, which downloads the original once). Optional: a failure
never affects the backup. When the iPhone grid comes to rest, `VisibleVideoPreloader` fetches the first 512 KB of
the fast versions on screen (Wi-Fi only), so tapping one starts at once. `CloudVideoSession` picks the version when a video opens (`VideoQualityPolicy`): with Automatic, always the fast
version when there is one; the original with the Original Quality setting or when the user switches. With Automatic, a 3 s stall on the original switches to the copy. The
viewer's quality pill switches either way at the same moment; the user's choice always wins.

## Platform specifics

| | iOS | macOS |
|---|---|---|
| Grid | `NativePhotoGrid` (UICollectionView, pinch between column counts, swipe to select) | `MacPhotoGrid` (NSCollectionView, zoom slider, keyboard, drag to Finder) |
| Viewer | `ViewerView`: paging, zoom, Live Photos, custom video controls, AirPlay | `MacViewer`: hero zoom from the tile, arrow keys, trackpad swipe, AVPlayerView |
| Background | `BGContinuedProcessingTask` (iOS 26+, user-started or started on open), `BGAppRefreshTask` (short upload runs), `BGProcessingTask` (overnight), App Intents (Camera automation) | `NSBackgroundActivityScheduler` hourly while the app runs; App Nap held off during a backup |
| Files | App container | `~/Library/Application Support/<bundle id>`, `~/Library/Caches/<bundle id>` (not sandboxed) |

Background reality on iOS: MTProto uploads can't use background `URLSession`, and Apple's photo backup extension
would send photos unencrypted, so Lelvo works with what iOS allows. With automatic backup on: opening the app starts a
backup (continued-processing task on iOS 26+, at most every 5 minutes, only when something is new); the app-refresh
task, requested every 15 minutes, uploads for about 22 s (photos and small videos only, `UploadOrder.forShortRun`);
the processing task runs off the charger unless "Only while charging" is on and is requested again at once while
photos wait; and a Shortcuts "Camera closed" automation runs the App Intent for about 25 s. Every run goes through
`BackupEngine.run` (two uploads at most, FLOOD_WAIT honoured) and is recorded as a `RunRecord` (counts only). Local
notifications (opt-in) carry a morning summary and a reminder after 2, 6, 14 days of waiting. No server is involved.

On Android the same engine runs inside the app process, scheduled by WorkManager. A MediaStore trigger notices new photos and has no network or charging constraint. The upload is a separate job that stops itself at 9 minutes and books another 15 minutes later, so a backlog finishes on battery. Overnight work still waits for the charger and then reads photos for search. Opening the app starts a backup when something is waiting and does not cancel a run already going. Telegram's wait is stored, so a new process does not send early. Opt-in notifications use a second low-importance channel and show counts only.
# Phase 3 — Google Drive

Status: **approved by the owner 2026-11-30** (Q8–Q11 answered). Spike 3.1 needs the OAuth client ids from 3.3; the
rest starts after Phase 2 lands.

## Goal

"Turn on backup" offers two choices, **Telegram** and **Google Drive**, on iPhone, Mac and Android. Picking Drive signs
in to Google, creates an end-to-end encrypted library in the user's own Drive, and from then on the app is the same
full app Telegram users get: one timeline, the Backup dashboard, the same Settings, Free Up Space, Recently Deleted,
streaming, restore on a new device. Per D-004 Drive shows only in Debug builds (`-storageKinds telegram,drive`) until
3.9 passes; then it ships in Release.

## The flow

1. Photos → **Turn on backup** → chooser sheet with two rows (copy from `OnboardingCopy`, already built and tested):
   - **Telegram**: no storage bill, uses your Telegram account.
   - **Google Drive**: "Uses the storage plan you have there." Footnote: "Not affiliated with or endorsed by Google."
2. Google Drive → a short page before the browser opens: what Lelvo will do ("Lelvo makes one folder, Lelvo Library,
   and can only see files it put there. Everything in it is end-to-end encrypted."), and **Continue with Google**.
3. Google's own consent page in the system browser session (never a web view). Scope: `drive.file` only.
4. Back in the app: the passphrase / recovery key step, the same screens Telegram uses today (E2E always, D-010).
5. Free space check: Drive's quota from `about.get` against the size of the photos to back up. If it won't fit, say so
   in one plain sentence before the first upload ("Your Google Drive has 3.2 GB free. Your photos need 41 GB. Lelvo
   backs up the newest photos first and pauses when Drive is full.").
6. The app. Same as after Telegram sign-in.

Signing out: Settings → "Sign out and reset this iPhone" removes this device's Google token and local data (whether it also revokes the grant is Q13: a revoke signs every device out). The library
stays in Drive; signing in again restores it.

## How the library sits in Drive

(CLOUD_FORMAT §10.1, owner 2026-11-30.) Treated with the same care as Telegram channels: these are people's photos.

- **Layout:** My Drive → `Lelvo` → one folder per library, named after it (default `Lelvo Library`). Several
  libraries per user, like channels. Lelvo's colour on the folders (Drive can't take a custom folder icon) and a
  plain-text read-me in each library folder: "encrypted, opens only in Lelvo; rename or move the folder if you like,
  don't edit, move or delete the files inside".
- **Identity:** hidden `appProperties` tags only (`lelvoKind`, `lelvoLibraryId`), never names, descriptions or places.
  Renaming or moving either folder changes nothing; the title shown is the folder's current name. Spike 3.1 showed the
  tags are visible to every client of the one Cloud project (iPhone, Mac, Android).
- **Never deleted by Lelvo:** no delete, trash, rename or move of a library folder or `Lelvo`, as with channels.
- **Trash:** a library folder in Drive's trash stops backups with a plain message (restore it from Drive's trash);
  its empty listing never reads as "all deleted".
- **Objects:** one file per object (resource part, thumbnail, note), CGFE ciphertext, opaque names (32 hex + `.cg`),
  caption in `description`. Restore: one `files.list` of the folder, then the same indexer and notes as Telegram.

## Provider details (Drive API v3, REST over `URLSession` / OkHttp; no Google SDK on Apple)

| Need | Drive call | Notes |
|---|---|---|
| Upload a part | Resumable upload, `POST /upload/drive/v3/files?uploadType=resumable` → session URI | Chunks of 8 MiB (a multiple of 256 KiB as required). The session URI is saved with the job, so a killed app resumes within a week. [manage-uploads] |
| Resume | Empty `PUT` with `Content-Range: bytes */<total>` | `308` + `Range` = bytes received; `404` = start again. [manage-uploads] |
| Confirm | Upload response `id`, `size`, checksum field | Backed up only when `size` equals bytes sent and the checksum matches the ciphertext (field to confirm in 3.1). |
| Read a range | `GET /drive/v3/files/{id}?alt=media` with `Range` | Streaming and the viewer use the same CGFE random reader. |
| List | `files.list`, `q = '<folder>' in parents and trashed = false` | Paged scan. |
| Delete | `files.delete` | `404` counts as deleted (idempotent). |
| Free space | `about.get?fields=storageQuota` | Shown in Backup and Settings. |
| Server time | `Date` header of any response | Recently Deleted 30 days (§7.2). |

**Limits and backoff** [limits, handle-errors]: on `403 userRateLimitExceeded` / `rateLimitExceeded`, `429` and `5xx`,
wait `min(2^n s + up to 1 s jitter, 64 s)` and retry; any other `4xx` during a resumable upload starts that upload again.
Workspace accounts have a 750 GB a day upload cap: on that error, pause backups for 24 hours and say why. Full quota:
pause, say "Your Google Drive is full", keep every photo on the phone. Parallel uploads: 2, like Telegram, until 3.8
measures more.

**Sign-in** (Q10):
- iPhone and Mac: OAuth 2.0 with PKCE (S256) in `ASWebAuthenticationSession`, Google's iOS client type, its
  reversed-client-id redirect. No GoogleSignIn or AppAuth package (AGENTS.md 7). Refresh token in the Keychain via
  `KeychainStore`. Google blocks sign-in in web views (`disallowed_useragent`), which this avoids. [native-app]
- Android: Google's Authorization API in Google Play services, which needs `play-services-auth`: a new dependency, so
  an approved issue first (Q10).
- Tokens, codes and file ids never reach logs (AGENTS.md 4); `AppLog` redaction gets a test for Google token shapes.

## Prior art

rclone, Duplicati and Cryptomator's Drive experience, and the edge cases each one turns into for Lelvo (access reset,
duplicate names, empty listings, the 750 GB cap, missing hashes, trash), are in
[`PRIOR_ART.md`](PRIOR_ART.md#google-drive-specifically-phase-3). `DriveProvider` must pass every row.

## Store-policy check (D-009)

| Rule | Finding |
|---|---|
| App Store 4.8 Login Services | Google connects storage; it is not a login to a Lelvo account (there is none). Sign in with Apple is not required. Write this in the review notes. |
| App Store 5.1.1 / privacy labels | Photos go to the user's own Drive; Lelvo collects nothing and has no server. Labels stay "Data Not Collected". `PRIVACY.md` names Google Drive. |
| App Store 2.1 / D-009 | Drive shows only in builds where it works (Debug until 3.9). No "coming soon". |
| App Store 2.3.1 / 5.2 | "Not affiliated with or endorsed by Google." under the Drive row. Drive name and icon follow Google's brand rules (checked in 3.2). |
| Google API Services User Data Policy | `PRIVACY.md` adds the Limited Use statement; the step-2 page says what Lelvo accesses. `drive.file` is non-sensitive, so no security assessment, but the OAuth consent screen needs brand verification (owner, Q11). |
| Google Play Data safety | No data collected or shared by the developer; same answers as today. |
| Copy | No "free storage", "unlimited" or "never lose". "Uses the storage plan you have there." |

## Tasks

| Task | Description | Owner | Done when |
|---|---|---|---|
| 3.1 | Spike (Debug only, not merged): sign in on iPhone and Mac, create the folder, resumable upload + resume, read a range, list from a **second device** with `drive.file`, confirm the checksum field and where captions fit (Q9), **re-grant access through Google's file picker after revoking it (Q12)**, and every edge case in [`PRIOR_ART.md`](PRIOR_ART.md#google-drive-specifically-phase-3) | Claude | Findings written here, Q9 and Q12 answered |
| 3.2 | Format v2 section in `CLOUD_FORMAT.md` + test vectors (after Q2) | Claude | Vectors pass on Swift and Kotlin |
| 3.3 | Google Cloud project, OAuth clients (iOS, Android), consent screen, brand verification | Owner | Client ids in `Config/` (not in git) |
| 3.4 | `DriveProvider` Swift + sign-in + Keychain | Claude | Conformance suite passes against real Drive (Debug) |
| 3.5 | `DriveProvider` Kotlin + Authorization API | Gemini | Same |
| 3.6 | Chooser with Drive, step-2 page, free-space check, Drive errors in Backup (iOS, Mac) | Claude | Light/dark screenshots, VoiceOver, largest text |
| 3.7 | Same on Android, Material 3 | Gemini | Same |
| 3.8 | 40k-photo back up and restore on Drive, all three platforms; parallel upload count measured | Both | Times and stutter traces recorded |
| 3.9 | Store docs, `PRIVACY.md` (+ website regenerate), review notes; flip Drive on in Release | Both | Owner approves release |

Sources: [api-specific-auth](https://developers.google.com/workspace/drive/api/guides/api-specific-auth),
[appdata](https://developers.google.com/workspace/drive/api/guides/appdata),
[manage-uploads](https://developers.google.com/workspace/drive/api/guides/manage-uploads),
[limits](https://developers.google.com/workspace/drive/api/guides/limits),
[handle-errors](https://developers.google.com/workspace/drive/api/guides/handle-errors),
[native-app](https://developers.google.com/identity/protocols/oauth2/native-app),
[User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
[App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/). Read 2026-11-30.

## Android sign-in spike findings (2026-11-30, Gemini, branch `spike/drive-android`, not merged)

Verified on `Pixel_9` (API 36, Google Play services `26.26.34`) against live Google Drive using `com.google.android.gms:play-services-auth:21.3.0` (approved in #148, Debug-only) and plain `HttpURLConnection` for Drive REST API v3 (no Drive SDK):

- **Authorization API (`Identity.getAuthorizationClient`, scope `drive.file`):** Worked with zero client ID in the app (matched by package name `app.lelvo.android` + debug signing-key SHA-1 in Google Cloud Console). First call returned `hasResolution = true` and opened Google's native consent sheet (`AuthorizationActivity`), returning a valid access token with `drive.file` granted. A second call returned `hasResolution = false` with a token silently (no UI).
- **Quota & server time:** `GET /drive/v3/about?fields=storageQuota` returned HTTP `200` with `storageQuota.limit`, `storageQuota.usage`, and a `Date` response header.
- **Folder & resumable upload + resume probe:** Creating a folder returned HTTP `200`. Resumable init (`POST /upload/drive/v3/files?uploadType=resumable`) returned HTTP `200` with a `Location` session URI. Uploading 512 KiB in two 256 KiB chunks returned HTTP `308` (`Range: bytes=0-262143`) after chunk 1; an empty `PUT` resume probe (`Content-Range: bytes */524288`) also returned HTTP `308` (`Range: bytes=0-262143`); chunk 2 finished with HTTP `200` and exact `size`.
- **Checksum field confirmed:** Drive API v3 returned both `sha256Checksum` and `md5Checksum` on upload completion (requested via `fields`), and `sha256Checksum` matched the local SHA-256 of the uploaded bytes — ready for `StorageConfirmation.confirms`.
- **Caption in `description` (Q9 input):** A 425-char `CG1E:`-shaped caption stored in `description` round-tripped verbatim on upload and came back intact in a single `files.list` call (`fields=nextPageToken,files(id,name,size,sha256Checksum,description)`), keeping restore to one listing pass.
- **Ranged read & idempotent delete:** `GET /drive/v3/files/{id}?alt=media` with `Range: bytes=1024-1151` returned HTTP `206` with an exact 128-byte match. `DELETE` returned `204`, and a second `DELETE` on the same id returned `404`. All test objects were cleaned up.
- **Still for Apple spike 3.1:** second-device `drive.file` listing, Q12 revoke + file-picker re-grant, and `PRIOR_ART.md` edge cases.

## Apple spike findings (2026-11-30, Claude, worktree `../Memvo-spike-drive`, branch `spike/drive`, not merged)

Mac (Debug copy `app.lelvo.mac.drivespike`, borrowing the iOS OAuth client because `GOOGLE_MAC_CLIENT_ID` was empty at the time; the Mac's own iOS-type client was
added 2026-11-30, so later runs use it and need a fresh sign-in),
live Google Drive, plain `URLSession`, no Google SDK. Report: `~/Documents/DriveSpike/results-Mac.md` (ids hashed).

- **Sign-in:** PKCE (S256) in `ASWebAuthenticationSession` with the reversed-client-id redirect returns an access and a
  refresh token; the refresh grant works. No client secret needed with the iOS client type. Release needs its own
  iOS-type client for bundle id `app.lelvo.mac` (owner).
- **Own Mac client, same project (2026-11-30, 12:31Z run):** after switching to the Mac's own iOS-type client, the
  refresh token from the iOS client was dropped ("Forget tokens") and sign-in ran again (no secret). The new client
  found the "Lelvo Spike" folder and its `appProperties`, and listed all 7 objects the iOS client had made earlier
  (13 in the folder after the second run's uploads). `drive.file` access follows the Cloud project, not the client id,
  so separate iPhone, Mac and Android clients in one project see one library. A second full run repeated every
  result above (clock off by 1.1 s; 13 objects in 5 pages, 2.4 s). 12 objects are kept for the iPhone check.
- **Quota / clock:** `about.get` 200 with `limit` and `usage`; `Date` header within 0.3 s of the device clock.
- **Resumable upload:** 20 MiB in 8 MiB chunks. First chunk `308`. A new `URLSession` (an "app killed" stand-in) asked
  `Content-Range: bytes */N` and got `308` with exactly 8 MiB received, resumed from there, finished `200`. A finished
  session asked again answers `200`.
- **Confirmation:** `size` equals the bytes sent; `sha256Checksum` and `md5Checksum` both come back in the upload
  response and match. `StorageConfirmation` can require SHA-256 for Drive.
- **Ranged read:** `alt=media` with `Range` → `206`, the exact 64 KiB.
- **Captions (Q9):** `description` keeps 1.2 KB, 4 KB and 16 KB verbatim; 25 KB and 32 KB are refused (`400 invalid`).
  `appProperties` refuses key + value of 125 bytes (`403 propertyLengthLimitExceeded`): too small for captions.
- **Listing:** paged `files.list` (3 a page) returned all 7 objects with their `description` in the same pass (1.6 s for
  3 round trips): restore stays one listing pass.
- **Duplicates / delete / errors:** two files with the same name both exist; `delete` `204`, again `404`; a bad token
  `401 authError`; an unknown id `404 notFound`.
- **Q12 (revoke + re-grant):** revoke `200`; the old access token then gets `401 authError`; after a fresh consent the
  app sees the same folder and lists all 12 objects (`200`). Answered in QUESTIONS.md: keep `drive.file`.
- **Second device:** the iPhone copy (`app.lelvo.ios.drivespike`, iOS client) signed in with PKCE, no secret, refresh
  works (12:37Z). `List only` (13:33Z, after a fresh sign-in): the Mac's folder is visible (1), its 12 objects list
  with captions (`200`), and a ranged read of a Mac-made file answers `206`. `drive.file` follows the Cloud project
  across devices and clients.
- **A revoke signs every device out (13:18Z → 13:34Z):** the iPhone's Q12 revoke also killed the Mac's refresh token
  (`400 invalid_grant` on the next refresh), though the Mac uses its own client. So `DriveProvider` treats
  `invalid_grant` as `authRevoked` (stop the run, "Sign in again"), never as a passing error, and Sign out on one
  device must not revoke the grant (only forget the local token), or it signs the user's other devices out too.
- **Clean up (Mac, 13:34Z):** after signing in again, the "Lelvo Spike" folder was deleted (`204`). Spike 3.1 closed;
  branch `spike/drive` is never merged.

**Q9 decision:** the caption goes in the file's `description`, capped at 16 KB in format v2 (Lelvo's captions are about
1 KB; a caption over the cap is a writer bug and never uploaded). One `files.list` pass returns it.

## Apple 3.4 status (2026-11-30, Claude)

Built in `Packages/LelvoCore/Sources/LelvoCore/Storage/Drive/`: `DriveClient` (plain `URLSession`, 8 MiB resumable
upload with saved session URI, ranged reads, paged `files.list`, idempotent delete, `min(2^n + jitter, 64 s)` backoff on
403 rate limits/429/5xx/offline, exact `Retry-After`, 750 GB/day cap → `rateLimited(86400)` with no sleep,
`storageQuotaExceeded` → `quotaExceeded`, `invalid_grant` → `authRevoked`), `DriveProvider` (pinned folder, header
`library.cg` never replaced, 16 KB caption cap, 2 uploads at once, `requiresChecksum`: confirmed only on size + SHA-256,
empty-listing guard), `GoogleOAuth` + `GoogleTokenSource` (PKCE S256, no secret, `drive.file` scope checked in the
callback, one refresh at a time). App: `Shared/Services/Drive/GoogleSignIn.swift` (`ASWebAuthenticationSession`,
refresh token in `KeychainStore.googleRefreshToken`, sign-out never revokes, Q13), `DriveUploadSessionFile`.
`CloudUploader` hashes each part while writing it and, for Drive, keeps the part in `Staging/kept/` with its
encryption point (`KeptPart`) until confirmed: CGFE nonces are random, so a part made again after an app kill would
not match the saved session. Sessions are keyed by the part's SHA-256 + size, so a session is only resumed with the
same bytes. Drive objects get opaque names (`KeptPart.opaqueName()`). Google tokens, codes and `upload_id` are redacted
by `Redactor`. The conformance player moved to `LelvoCore.ProviderConformance` (tests and the live run share it).

**Live check, real Drive (Mac Debug, `-driveConformance`, 13:58Z):** both shared scenarios PASS; resumable upload
continues from the saved session at 8 MiB after a simulated kill; size + SHA-256 confirm; ranged read across a chunk
edge; describe; free space; server clock; 16 KB caption refused. **ALL PASSED in 42.6 s.** The run works in its own
"Lelvo Conformance" folder and deletes it.

**Not yet (next Apple tasks):** Drive is not a library yet. Library identity is a Telegram `chatId` across
`LibraryService` (~100 uses), `TrashSync`, `MetaSync`, `LibrarySnapshots`, keys and `MediaReader`. Next: a
`LibraryLocation` (Telegram chat | Drive folder) so create/verify/scan/notes/snapshots/streaming go through the provider,
then 3.6 (chooser row, step-2 page, free-space check, Drive errors in Backup), then the feature parity list (backup,
restore scan, Free Up Space verify, Recently Deleted, video seek, Save all to Photos, albums/favourites sync) on Drive.
**3.2 done (2026-11-30):** issue #149 (`approved`); `CLOUD_FORMAT.md` §10 (Drive libraries: `library.cg` header,
opaque `^[0-9a-f]{32}\.cg$` names, caption in `description` ≤ 16,384 UTF-8 bytes, size + SHA-256 confirmation, object
order `createdTime` then file id in place of message ids, one-listing restore, no snapshots on Drive, 2,000 MiB parts);
vectors `docs/test-vectors/format2-drive.json`. Swift `DriveFormat` + `DriveFormatTests` 9/9, Kotlin `DriveFormat` +
`DriveFormatVectorTest` 9/9; `format1.json` unchanged.

**Rules review (2026-11-30):** 2 blockers in `CloudUploader`'s kept-part path fixed (a kept part is checked against
where the current ciphertext stands, not the saved point; the master key is held for the whole upload). Chunk failures
now probe the session before sending more. Two items are requirements of the Drive-library step:
- **Orphan copies after a crash.** Drive can finish an upload the app never checkpointed; the part is then made again
  with new nonces and stored twice. Restore keeps the earliest copy (format v2 draft), which may not chain with the next
  part. The indexer must check that a part decrypts in place (or fall back to the next copy) before calling an item
  complete. Telegram has the same, narrower window.
- **A 404 under `drive.file` can mean "not visible to this client's project", not "gone".** All OAuth clients stay in
  one Cloud project (3.3, checked by the owner); and when every ref of a batch is 404 while the folder still lists,
  `exists`/`describe` must answer `libraryUnavailable`, never "deleted".


## Done when

A fresh install on iPhone, Mac and Android can pick Google Drive, back up 40k photos, restore them on another device,
and use every feature Telegram users have, with no stutter and no plaintext in Drive.

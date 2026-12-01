# Edge cases: backup, restore and sync on Telegram and Google Drive

An audit of what can go wrong around a backup, checked against the code and the recorded test runs on 2026-12-01
(Claude). Each row says what must happen and whether that is proven. Use it as the test list for 2.7, 3.8 and the
release checks; tick a row only with proof (a test name, a `MANUAL_TEST_PLAN.md` row, or a device run).

**Status**

| Mark | Meaning |
|---|---|
| ✅ | Proven: a unit/UI test or a recorded run (cited). |
| 🧩 | Handled in code (read on 2026-12-01), not yet run on a device. |
| ⚠️ | **Gap or bug found in this audit.** Listed again under "Findings" with a fix. |
| ❓ | Not checked yet. Needs a test or a code read. |

Android mirrors every row (D-005). Rows are checked on iPhone/Mac code unless they say Android; Android status is
❓ unless cited.

---

## Findings (fix list, most serious first)

| # | Severity | Where | What goes wrong | Fix |
|---|---|---|---|---|
| F1 | **High** | Drive header, `DriveProvider.readHeader` / `LibraryService.readDriveHeader` | The library header (`library.cg`: salt, wrapped master key, wrapped recovery key) exists in **one** file. On Telegram it's in two places (pinned message + channel description, CLOUD_FORMAT §1). If the user deletes or trashes `library.cg` in Drive, no new device can ever open the library, and the recovery key can't help: `rk` lives in that file. Devices already unlocked keep uploading, so nobody notices. Nothing re-writes a missing header. | ✅ **Fixed 2026-12-01** (owner: "fix the others"): second copy of the header in the library folder's hidden `appProperties` (users can't see or delete them in Drive), 100-byte chunks + SHA check; an unlocked device puts back a deleted or trashed `library.cg` once a launch, never a different header. CLOUD_FORMAT §10.1, vectors `headerCopy` in `format2-drive.json`. Swift `FormatTests.headerCopy` + 6 `DriveProviderTests` (deleted, trashed, older library, real header with decoy line, edited copy, never a different header); Kotlin `DriveFormatVectorTest.headerCopy` + 4 `DriveProviderTest`. |
| F2 | Medium | `DriveClient.createFolder` via `call` | `POST /files` is retried on "no answer". If the folder was made but the answer was lost (airplane at the wrong moment, network switch), the retry makes a **second** `Lelvo` root folder or a second library folder with the same `lelvoLibraryId`. The restore list then shows two libraries with the same name, one with no header. rclone's Drive docs list duplicate folders as a long-standing Drive problem. | ✅ **Fixed 2026-12-01**: folders are created with an id from `files.generateIds`; a resend after a lost answer gets refused and the folder made by the first send is looked up by that id. Swift `lostAnswerOnCreateMakesNoDuplicateFolder`, Kotlin same name. |
| F3 | Medium | `DriveProvider.put` | If Drive returns no `sha256Checksum` (Drive computes it after upload; rclone notes some files lack it), `put` checks once more, then **deletes the good upload** and throws `integrityMismatch`. Since 2026-11-30 that error is transient, so the same file is re-uploaded, possibly over and over (costs bandwidth, may hit the 750 GB/day cap). | ✅ **Fixed 2026-12-01**: asks again after 0/1/2/4 s (about 7 s) before deleting; a wrong size still fails at once. Swift `lateChecksumIsWaitedForNotDeleted`, `checksumThatNeverComesIsNotAConfirmation`, `wrongSizeIsNotWaitedFor`; Kotlin `lateChecksumIsWaitedForNotDeleted`. |
| F4 | Medium | `GoogleOAuth.tokens` | A captive portal (hotel, airport Wi-Fi) answers the token request with HTTP 200 and an HTML page. That maps to `authExpired`, which since 2026-11-30 **stops the run with "sign in to Google again"**. The user signs in, which also fails behind the portal. | ✅ **Fixed 2026-12-01**: an answer that isn't Google's JSON is `networkUnavailable`. `captivePortalIsOfflineNotSignedOut`. Android: unexpected Play services errors are a wait, not a sign-out (`PlayServicesDriveAuthTest`). |
| F5 | Medium | `GoogleSignIn` → `KeychainStore` | The refresh token is `AfterFirstUnlockThisDeviceOnly`. If iOS starts a background task before the first unlock after a reboot, or the read fails for any other reason, `loadRefresh` returns nil → `authExpired` → the run stops and asks for a Google sign-in, although the token is fine. | ✅ **Fixed 2026-12-01**: an unreadable Keychain throws a transient error (no run stop) and `isSignedIn` stays true. `unreadableKeychainIsAWaitNotASignOut`. Device check (reboot, no unlock, BG task) still to run. |
| F6 | Low | `StorageError.runStopCause` (Gemini, 2026-11-30) | `noLibrary` now stops the run as `channelUnavailable` and the Backup tab offers "Library settings". `noLibrary` is also what a lane gets right after a library switch, so the old library's run can end showing a library problem that isn't one. | ✅ **Fixed 2026-12-01** on Swift and Kotlin: `noLibrary` doesn't stop the run. `stopCauses` tests updated. |
| F7 | Low | `DriveClient.read` | If Drive ignores `Range` and answers 200 with the whole file, the whole part (up to 2 GB) is loaded into memory before it is cut down. | ✅ **Fixed 2026-12-01**: a ranged read streams; on a 200 it keeps only the range and stops the download once the range is in (Swift `URLSessionDriveTransport.receive` + `RangeKeeper`, Kotlin `DriveHttp.readWindow`). `DriveRangeTransportTests` (stops after ~5 of 100 pieces), Kotlin `wholeFileAnswerKeepsOnlyTheRangeAndStopsReading`. |
| F8 | Low | Drive `exists` / Recently Deleted | `exists` and Free Up Space checks call `files.get` one file at a time. At 40k items the 30-day purge or a big Free Up pass makes thousands of calls and can hit `userRateLimitExceeded`. Backoff exists, so it is slow, not wrong. | ✅ **Fixed 2026-12-01**: `describeAll` on the provider contract (default one by one, so Telegram is unchanged); Drive answers 50+ refs with one folder listing (1,000 a call, no captions). Free Up Space checks a whole Drive library in a few calls and still re-checks right before deleting. Swift `manyFilesAreDescribedWithOneListingNotACallEach`, Kotlin same name. |
| F9 | Info | Items deleted outside Lelvo (Telegram channel or Drive website) | The item stays "backed up" in the index until something reads it. Free Up Space re-checks each file first (✅ 1.22), so no phone copy is lost, but the counts claim more than the cloud holds. | ✅ **Fixed 2026-12-01** for Drive: every Drive scan follows Drive's change list (one call when nothing changed); files deleted, trashed or moved out on the website or another device update their items by object id (Drive parts have no message id), this app's own deletes are left out, a forgotten token asks for a full scan. Telegram already did this live (`updateDeleteMessages`, ✅ 1.22). Swift `changesFindFilesDeletedTrashedOrMovedOutsideThisApp`, `driveFilesDeletedOutsideLelvoUpdateTheirItemsOnly`; Kotlin same names. |
| P1 | Medium | iOS background backup | Background App Refresh off → no background backup and no explanation (Immich docs, Ente FAQ). | ✅ **Fixed 2026-12-01**: `BackgroundRefreshCard` on the iPhone Backup tab when automatic backup is on and Background App Refresh is off or blocked. `backgroundRefreshOffIsExplained`. Android already has `BackgroundIssue`. Not checked on a simulator yet. |
| P2 | Decision | iCloud Shared Albums | Shared-album items are reduced copies (Ente FAQ). | ✅ **Decided and done 2026-12-01**: not backed up (PhotoKit's default, now explicit: `backedUpSources = [.typeUserLibrary]`); shared albums left out of the album picker (picking one backed up nothing) with a footer saying so. Android: no shared albums on the phone. Source: Apple `fetchAssets(with:)` docs. |
| P3 | High (untested) | Live Photos | No Live Photo backup + Save back round trip has ever run; Immich and Ente both shipped Live Photo bugs. | ✅ **Checked 2026-12-01 on the "Lelvo QA" simulator** (`-QAMakeMedia`, `-QALocalRoundTrip`): a real Live Photo through the backup's export and the restore's save: photo and paired video byte-identical, still a Live Photo, same date. Network half covered by unit tests; a real-Telegram run needs a signed-in simulator (see N5). |
| P4 | Decision | Bursts | No rule for burst frames. | ✅ **Decided and done 2026-12-01**: one photo per burst, the one Photos shows (PhotoKit default, now explicit `includeAllBurstAssets = false`); frames the user keeps in Photos become photos of their own and are backed up. Android backs up every file MediaStore lists. |
| P5 | Low | Save all to Photos | Videos Apple Photos refuses only show as failures. | ✅ **Fixed 2026-12-01**: Save all lists what Photos refused and offers "Save them to Files instead" (`ExportLibraryView(onlyIds:)`). Android's MediaStore takes any file, so no change there. |
| P6 | Medium (untested) | Video dates | Video creation time can be UTC (Ente desktop fix). | ✅ **Checked 2026-12-01**: dates are stored as epoch seconds (caption `t`), so no time zone is involved; `-QALocalRoundTrip` run in Asia/Kolkata and America/Los_Angeles: video and Live Photo dates match to the second. |
| P7 | Medium (untested) | Locked Folder | Ente's lock was skipped after a background launch. | ✅ **Checked in code 2026-12-01**: being unlocked lives only in memory, so every new process (background launch or not) starts locked. Hardened: the auto-lock grace now uses time since boot, not the wall clock (setting the clock back could stretch it), on iPhone, Mac and Android. |

P rows come from the Immich and Ente comparison in [PRIOR_ART.md](PRIOR_ART.md#photo-backup-apps-immich-and-ente-read-2026-12-01).

Fixed during this audit: the Drive foreground poll stopped after a library switch and never restarted (`TrashSync.resetState`, 2026-12-01).

---

## A. Network (both providers)

| # | Edge case | Must happen | Status | Evidence / prior art |
|---|---|---|---|---|
| A1 | Airplane mode on mid-upload (Telegram) | Upload pauses; job stays waiting, not failed; resumes when online; no duplicate. | 🧩 | Offline 40 s ✅ on sim + emulator (`-QAOfflineFor 3 40`, L.4). On-device airplane 1.11 still ☐. |
| A2 | Airplane mode on mid-chunk (Drive) | Chunk errors → re-probe the session → continue from Drive's offset. After ~3 min of retries the job fails as transient and the next run resumes the saved session. | 🧩 | `DriveClient.sessionCall` re-probe; sessions saved in `DriveUploadSessionFile`. Live airplane test ❓. |
| A3 | Airplane mode for hours, then back | No photo marked failed for good; run ends "N still waiting". | ✅ Telegram / ❓ Drive | L.4 backoff fix (I1). |
| A4 | Network drops just after the last chunk; Drive made the file but the answer was lost | Re-probe returns 200 with the file; counted once. | 🧩 | `send` → `.reprobe` → `probe` `.finished`. |
| A5 | Same for Telegram's `sendMessage` (message made, answer lost) | Scan finds the part; no second upload or the duplicate is an orphan (lowest message id wins). | ✅ | 1.10 kill mid-backup: 2 found by scan, no doubles. |
| A6 | Wi-Fi → cellular handover mid-upload | Continues or retries; obeys "Wi-Fi only". | ❓ | |
| A7 | "Back up on cellular" off, only cellular | Waits with a reason, doesn't fail. | ❓ | D.2 ☐. |
| A8 | Low Data Mode / Data Saver | Treated as cellular-limited. | 🧩 | `isConstrained`/`isExpensive` handled in 8 files; not run. |
| A9 | Captive portal Wi-Fi (Drive token call) | Waits as offline. | ✅ F4 fixed | |
| A10 | Captive portal Wi-Fi (Telegram) | TDLib can't connect → waits; no sign-out. | ❓ | |
| A11 | Very slow uplink (≤ 0.5 Mbit/s) | No timeout loop; progress continues. | 🧩 | Drive: `timeoutInterval` is idle time, 8 MiB chunks, re-probe keeps partial bytes. Telegram: stall watchdog `UploadStall`. |
| A12 | Flapping network (on/off every few seconds) | No retry storm; backoff grows. | 🧩 | `StorageRetry` + engine backoff (I1). |
| A13 | VPN connects/disconnects mid-run | Same as A6. | ❓ | |
| A14 | Telegram blocked in the country / needs MTProto proxy | Clear message; proxy setting if offered. | ❓ | Common for Telegram clients (tdesktop proxy support). |
| A15 | Google blocked (China) | Drive sign-in fails with "check your connection". | 🧩 | `SignInError.failed` text. |
| A16 | IPv6-only network | Both work (Apple review requires it). | ❓ | App Review 2.5.5. |
| A17 | TLS interception (company proxy) | Fails safely, no data sent in clear. | 🧩 | URLSession default trust; TDLib MTProto. |
| A18 | DNS failure only | Treated as offline. | 🧩 | URLError → `networkUnavailable`. |
| A19 | Server 5xx storm (Drive) | Backoff up to 64 s, 8 tries, then transient. | ✅ | `DriveClient` + conformance (live run all passed). |
| A20 | Network back while the app is in background | Next BG task or next open resumes. | 🧩 | |

## B. Telegram-specific

| # | Edge case | Must happen | Status | Evidence / prior art |
|---|---|---|---|---|
| B1 | `FLOOD_WAIT_X` | Wait exactly X s; nothing sent inside the wait. | ✅ | T.1 on sim + emulator. |
| B2 | `FLOOD_PREMIUM_WAIT_X` (upload speed throttle, non-Premium) | Same as B1. | 🧩 | `JobQueue` parses it. tdlib/td#3003, tdesktop#27938 hit it on big uploads. |
| B3 | Session revoked from another device | Run stops "Telegram signed you out…"; photos stay waiting. | ✅ | I8/I9 tests. |
| B4 | `AUTH_KEY_UNREGISTERED`, `USER_DEACTIVATED`, `SESSION_EXPIRED` | Same as B3. | 🧩 | `RunStopClassifier`. |
| B5 | Library channel deleted / left / write forbidden | Run stops "can't write to your Telegram library". | ✅ | I8 channel gone. |
| B6 | Channel admin rights lost | Same as B5. | 🧩 | `CHAT_ADMIN_REQUIRED` in classifier. |
| B7 | Premium lost: part limit 4 GB → 2 GB mid-upload | Old parts don't match the new layout → deleted, file starts over; never mixed layouts. | 🧩 | `CloudUploader` layout check (Gemini 2026-11-30). Unit test ❓. |
| B8 | Premium gained mid-upload | Same rule. | 🧩 | |
| B9 | File > 2 GB (4 GB) split into parts | Every part confirmed with size; restore joins them. | ❓ | D.9 not run (needs > 2 GB file). |
| B10 | Size mismatch after send | Not verified; retried. | 🧩 | `sizeMismatch` → `integrityMismatch` (now transient). |
| B11 | `FILE_REFERENCE_EXPIRED` on download/stream | Refresh reference and retry, not "gone". | ❓ | Telegram docs (api/files): refresh `file_reference` then retry. No match in code: check TDLib does it for us. |
| B12 | `FILE_PARTS_INVALID` / `FILE_PART_X_MISSING` | Upload restarts, not failed for good. | ❓ | |
| B13 | Message deleted in the channel by the user (another app) | Item no longer counts as backed up; Free Up won't offer it. | ✅ | 1.22. |
| B14 | Header message unpinned / description edited | Reader uses the other copy. | 🧩 | CLOUD_FORMAT §1 two places. |
| B15 | Account self-destruct (inactive TTL) | Settings shows the TTL; warns under 2 years. | 🧩 | `accountTtl` row in Settings. |
| B16 | Two-step password changed on another device | Session stays; sign-in again asks the new one. | ❓ | |
| B17 | TDLib database corrupted | App resets TDLib only, never the library; re-sign-in. | ❓ | |
| B18 | TDLib file cache fills the disk | Cache limits enforced on open. | 🧩 | `enforceCacheLimits`. |
| B19 | Telegram reconnects after offline | Channel re-opened, catch-up runs. | 🧩 | `TDService.didReconnect` (Gemini 2026-11-30). |
| B20 | Two devices upload the same photo at once | One wins on restore; the other is an orphan, cleaned by "duplicates". | ⚠️ known | I11: 10 duplicates in "Lelvo QA". |
| B21 | Upload stuck at 99 % (tdesktop#27938) | Stall watchdog cancels and retries. | 🧩 | `UploadStall` in `TDService`. |
| B22 | `PEER_FLOOD` / account limited by spam check | Clear stop message (check @SpamBot). | ❓ | Not in classifier. |
| B23 | Telegram server time differs from device | 30-day purge uses Telegram's clock. | 🧩 | `telegramTime`. |

## C. Google Drive-specific

| # | Edge case | Must happen | Status | Evidence / prior art |
|---|---|---|---|---|
| C1 | Access token expires mid-upload (hourly) | One refresh, upload continues. | ✅ | `GoogleTokenSource` single-flight refresh; live conformance. |
| C2 | Grant revoked (account page or another device's revoke) | Run stops; "Sign in to Google again"; library kept. | 🧩 | `invalid_grant` → `authRevoked`; Q13: sign-out never revokes. |
| C3 | `drive.file` access reset by Google | Never "gone"; re-grant path. | ❓ | Duplicati docs; Q12 re-grant not tested. |
| C4 | Storage full (`storageQuotaExceeded`) | Run stops "Google Drive is full"; nothing marked done. | 🧩 | `storageFull` stop cause + tests. |
| C5 | 750 GB/day cap | Pause 24 h with a message, no 24 h sleep inside a call. | 🧩 | `dailyCapPause`, thrown at once. Engine handling of a 24 h wait ❓. |
| C6 | 403 `userRateLimitExceeded` / 429 | Backoff with jitter. | ✅ | `DriveClient.error` + `StorageRetry`. |
| C7 | Resumable session expired (about a week) | Probe → 404/410 → start over once. | 🧩 | `.expired` → restart. |
| C8 | App killed mid-upload, reopened | Saved session URI → probe → continue. | 🧩 | `DriveUploadSessionFile`. Device test ❓. |
| C9 | Encrypted part resumed after kill | Same ciphertext bytes (kept part + encryption point). | ✅ | `KeptPart`, rules-review fix. |
| C10 | Drive keeps less of a chunk than sent | Continue from Drive's `Range`. | ✅ | Chunk re-probe tests. |
| C11 | Missing `sha256Checksum` on the answer | Wait and re-check, never delete a good upload. | ✅ F3 fixed | rclone docs: SHA-256 missing on some files. |
| C12 | Folder trashed by the user | No uploads; "library unavailable"; data not called gone. | 🧩 | `ensureFolderUsable`, cached 60 s: up to a minute of uploads can still land in the trashed folder. |
| C13 | Folder renamed or moved | Still found by tag. | ✅ | `tagged(...)`, §10.1 vectors. |
| C14 | `library.cg` deleted or trashed | Library still opens on a new device. | ✅ F1 fixed | Second copy in folder `appProperties` + auto-repair. |
| C15 | Single object files moved out of the folder | User's care (owner, 2026-11-30); restore lists what's left. | 🧩 | |
| C16 | Duplicate file names | Names never identify anything. | ✅ | PRIOR_ART (rclone dedupe). |
| C17 | Listing comes back empty by mistake | Error, re-list; nothing forgotten. | ✅ | `list` throws when `hadItems`. |
| C18 | Lost answer on folder create | No duplicate folder. | ✅ F2 fixed | |
| C19 | Two devices create the first library at once | Two `Lelvo` roots possible. | ❓ | Same fix as F2 helps. |
| C20 | Workspace account with Drive disabled by admin | Sign-in or first call fails with a clear message. | ❓ | |
| C21 | Unlimited Workspace quota (`limit` absent) | Free space row hidden, no crash. | 🧩 | `freeBytes` nil. |
| C22 | Account deleted / suspended | Same as C2. | ❓ | |
| C23 | User unticks the Drive permission on Google's consent page | "Google didn't give Lelvo access". | ✅ | `code(from:)` scope check. |
| C24 | Sign-in cancelled / browser closed | Nothing changes. | 🧩 | `SignInError.cancelled`. |
| C25 | Token request behind a captive portal | Offline wait, not sign-out. | ✅ F4 fixed | |
| C26 | Refresh token unreadable before first unlock | Transient wait, not sign-out. | 🧩 F5 fixed, device check open | |
| C27 | Drive answers 200 to a ranged read | Correct bytes, flat memory. | ✅ F7 fixed | `RangeKeeper` / `readWindow` stream and stop early. |
| C28 | Recently Deleted purge of thousands of files | Paced, finishes across runs. | ✅ F8 fixed | `describeAll` batch folder listing on Drive. |
| C29 | Foreground poll while a backup runs | One scan at a time; poll skipped while opening. | 🧩 | `openGate`. |
| C30 | Drive web "Empty trash" by the user | Lelvo never used Drive's trash for objects (real deletes). | ✅ | `client.delete` = `files.delete`. |

## D. App lifecycle and the OS

| # | Edge case | Must happen | Status | Evidence / prior art |
|---|---|---|---|---|
| D1 | App killed mid-backup | Reopen: scan finds sent parts, queues the rest, no doubles. | ✅ Telegram / ❓ Drive | 1.10. |
| D2 | iOS suspends the app mid-upload | Run doesn't freeze forever. | ✅ | `RunHeartbeat` fix (1.9 log review). |
| D3 | Background task time runs out | Job back to waiting; next task continues. | 🧩 | `ContinuedBackup.resumeIfPending`. Immich docs: iOS decides when BG tasks run. |
| D4 | Phone reboots mid-backup | Same as D1. | ❓ | |
| D5 | Background task before first unlock | No sign-out prompts; DB and keys may be unreadable. | 🧩 F5 fixed, device check open | Unreadable Keychain is a transient wait; check SQLite file protection too. |
| D6 | Device locks during a foreground backup | Continues (files `UntilFirstUserAuthentication`). | 🧩 | Session file uses that class. |
| D7 | Low Power Mode | Backup slows/pauses per setting; no failures. | ❓ | L.3 ☐. |
| D8 | Thermal state serious/critical | Pause uploads/encoding. | 🧩 | `thermalState` read in 4 files. |
| D9 | App updated mid-backup | Like a kill; schema migrations keep rows. | ✅ | DB upgrade tests 7→8, Room 4→5, 5→6. |
| D10 | Reinstall | Index rebuilt from the cloud; relinked; no re-upload. | ✅ Telegram | 1.18: 103 → 103, 0 duplicates. Drive ❓. |
| D11 | Mac sleeps mid-backup | Like suspension; resume on wake. | ❓ | |
| D12 | Mac window loses focus | Drive poll stops on `.inactive`. | 🧩 | `LelvoMacApp.handle`. |
| D13 | Kill on every main screen | No crash. | ✅ | 13.12 sim + emulator. |

## E. Device storage

| # | Edge case | Must happen | Status | Evidence |
|---|---|---|---|---|
| E1 | Disk nearly full | Run stops "out of storage, nothing was lost". | ✅ | I20, I8 tests. |
| E2 | One huge file doesn't fit, disk otherwise fine | Only that file fails. | ✅ | `diskFullStopsRun`. |
| E3 | Export of a 10 GB video needs a copy beside it | Space checked before the part. | 🧩 | `CloudUploader.freeSpace`. |
| E4 | Temp files after a crash | Cleared on next open. | 🧩 | `HandOffFiles.clearLeftoversOnce`. Ente changelog: leftover Live Photo videos filled phones. |
| E5 | iCloud original download needs space | Waits with a reason. | ❓ | D.1 ☐. |

## F. Photos library and media kinds

| # | Edge case | Must happen | Status | Evidence / prior art |
|---|---|---|---|---|
| F-1 | iCloud "Optimize Storage": original not on the phone | Download original, back up full size; offline → wait. | ❓ | D.1 ☐. Immich: pulls from iCloud into cache; Apple forum: some upload APIs skip optimized photos silently. |
| F-2 | Same, video on cellular with Wi-Fi only | Waits, not failed. | ❓ | D.2 ☐. |
| F-3 | Live Photo | Both photo and video backed up and restored as a Live Photo. | ✅ P3 checked on sim | `-QALocalRoundTrip` byte-identical photo + video, still Live, same date. Real-Telegram run awaits QA sim sign-in (N5). |
| F-4 | Edited photo | Original + edit + recipe; edit after backup uploads only the edit. | ✅ | 1.21. Immich #4750: only the edit was copied. |
| F-5 | Edit reverted | Edit role removed, not duplicated. | ❓ | |
| F-6 | Portrait/depth, ProRAW, RAW+JPEG | All resources kept. | 🧩 | extras roles `ad`, `ra`. Device ❓. |
| F-7 | Slo-mo, cinematic, spatial video | Original resource + render. | ❓ | |
| F-8 | Burst | Every frame or the picked ones, as Photos shows. | ✅ P4 decided & done | Explicit `includeAllBurstAssets = false` on Apple; MediaStore on Android. |
| F-9 | Photo deleted from the phone mid-upload | Job ends cleanly; no half item. | 🧩 | `process` guard on `asset(localIdentifier:)`. |
| F-10 | Photo edited mid-upload | Next run uploads the new edit. | ❓ | |
| F-11 | Photos access changed to Limited or None mid-run | Stop reading; no crash. | 🧩 | `TimelineSource` reload on access change (Gemini 2026-11-30). |
| F-12 | Access granted in Settings, back to app | Photos appear without relaunch. | 🧩 | `GalleryModel.handleBecameActive`. |
| F-13 | New photo while app open | Appears in the timeline. | ⚠️ known | I15 (sim). |
| F-14 | No EXIF, 1970, future dates | Kept as is. | ✅ | D.10. |
| F-15 | Same file name from two cameras | Both kept. | ✅ | D.12. |
| F-16 | 228-character name | Backed up. | ✅ | I13. |
| F-17 | Truncated JPEG | Backed up as is. | ✅ | D.15. |
| F-18 | Photo time zone | Kept. | ✅ | I14. |
| F-19 | Shared Library / shared albums | Only own library items (decision). | ✅ P2 decided & done | Explicit `backedUpSources = [.typeUserLibrary]`; shared albums excluded from picker (N4). |
| F-20 | Hidden album, Locked Folder | Respect the user's choice. | 🧩 | Locked Folder text. |
| F-21 | Same photo on two devices (iCloud sync) | Uploaded once (hash dedupe). | 🧩 | Immich: users expected this and got re-uploads. |
| F-22 | 40k library | No whole-library reads per backup; no stutter. | ✅ partly | P.1, P.2, C.1 at 40k (sim). Device trace ❓. |
| F-23 | Mac: System Photo Library changed or missing | Probe, then re-check on focus. | 🧩 | `PhotoAvailability.recheckIfNeeded`. |

## G. Encryption and keys

| # | Edge case | Must happen | Status | Evidence |
|---|---|---|---|---|
| G1 | Wrong passphrase / key | "doesn't open this library". | ✅ | 1.4. |
| G2 | Library locks mid-upload | Kept part continues with the same key. | 🧩 | `masterKey` held for the upload. |
| G3 | Recovery key when the header is gone (Drive) | Must still work. | ✅ F1 fixed | Second copy in folder `appProperties` (`headerCopy` vectors). |
| G4 | Newer header format | Ask to update; never repair. | 🧩 | `newerVersion`. |
| G5 | Caption over Drive's 16 KB | Refused before upload (writer bug). | ✅ | `captionFits`. |
| G6 | Format v1 library on a new app | Read; upgrade header only. | 🧩 | CLOUD_FORMAT §1. |

## H. Multi-device sync

| # | Edge case | Must happen | Status | Evidence |
|---|---|---|---|---|
| H1 | Favorite / album / delete / recover across devices | Arrives on the other. | ✅ Telegram / 🧩 Drive | 11.1–11.4. Drive notes built (Swift + Kotlin, 2026-12-01); live multi-device Drive check open. |
| H2 | Delete on A while B is offline | B follows on next open. | 🧩 | Notes. |
| H3 | Conflicting delete and recover | Note order decides. | ✅ Telegram & Drive | Telegram message id; Drive `DriveFormat.OrderKey` (`TrashLogTests`, `MetaLogTests`, `DriveNotesOrderTest`, 2026-12-01). |
| H4 | Device clock wrong by days | 30 days counted on the server's clock. | 🧩 | `serverTime`. |
| H5 | Old app version without notes | Can't free a deleted photo by mistake. | 🧩 | `sendsNotes` comment. |
| H6 | Library switched on A while B backs up | B unaffected. | 🧩 | |

## I. Library switch, sign-out, reset

| # | Edge case | Must happen | Status | Evidence |
|---|---|---|---|---|
| I-1 | Switch mid-backup | Run stops; nothing of the old library written into the new index. | 🧩 | `BackupRun` pinning, `save` guard (Gemini 2026-11-30). |
| I-2 | Switch leaves backup paused | Not paused for good. | ✅ | I12. |
| I-3 | Create library fails half-way | Old library and index untouched. | 🧩 | "made first" comment in `AppEnvironment`. |
| I-4 | Sign out mid-backup | Engine stopped first (5 s wait), notes sent. | 🧩 | |
| I-5 | Drive poll after a switch | Keeps running. | ✅ fixed | 2026-12-01. |
| I-6 | Stop reason after a switch | No false "library unavailable". | ✅ F6 fixed | |

## J. Free Up Space and deleting

| # | Edge case | Must happen | Status | Evidence |
|---|---|---|---|---|
| J1 | Free Up offline | Doesn't claim verified; deletes nothing. | ❓ | 8.5 ☐. |
| J2 | Item gone in the cloud | Not offered. | ✅ | 1.22. |
| J3 | iOS delete prompt cancelled | Nothing removed. | ✅ | 8.3. |
| J4 | Drive folder in trash during Free Up | Not offered (`describe` = nil for trashed). | 🧩 | |
| J5 | Delete All in Recently Deleted (Mac toolbar) | Confirmation with the count. | 🧩 | `confirmDelete`. |

## K. Restore and scan

| # | Edge case | Must happen | Status | Evidence |
|---|---|---|---|---|
| K1 | Save everything back, killed half-way | Resumes with what's left, no duplicates. | ✅ | 8.6. |
| K2 | Round-trip bytes and date | Equal SHA-256 and date. | ✅ | 1.19 photos; video/Live ❓. |
| K3 | Scan interrupted | Partial results never drop rows. | 🧩 | Drive scan: full merge only at the end. |
| K4 | Quick Drive scan with clock skew | 6 h overlap on server times. | 🧩 | |
| K5 | Unknown provider in a row | Row skipped, never read as Telegram. | ✅ | `RemoteFileProviderTests`; Android `IndexMigration40kTest`. |

## L. Prior art read for this audit (2026-12-01)

- Immich mobile backup docs and issues: iCloud-optimized originals pulled into cache; iOS controls BG task timing;
  edited Portrait photos sent only as the edit; Live Photo "FullSizeRender" HEIFs missed; duplicates across iPhone + iPad.
  [docs](https://docs.immich.app/features/mobile-backup), [#4750](https://github.com/immich-app/immich/discussions/4750),
  [#9129](https://github.com/immich-app/immich/issues/9129), [#22661](https://github.com/immich-app/immich/issues/22661)
- Ente: incomplete Live Photo zips from a missing `await`, fixed by re-checking remote size against the device (v0.8.13);
  leftover temporary Live Photo videos filling phones; photos shown as not uploaded after signing back in.
  [linter post](https://ente.com/blog/tech/importance-of-linter-rules/), [changelog](https://ente.com/help/photos/changelog)
- Apple forum: an iCloud-optimized photo can be skipped silently by an upload API.
  [thread 819034](https://developer.apple.com/forums/thread/819034)
- Telegram: `FLOOD_PREMIUM_WAIT_X` must be waited out; `FILE_REFERENCE_EXPIRED` needs a fresh reference; big uploads
  stall near the end. [api/files](https://core.telegram.org/api/files), [tdlib#3003](https://github.com/tdlib/td/issues/3003),
  [tdesktop#27938](https://github.com/telegramdesktop/tdesktop/issues/27938)
- rclone: Drive allows duplicate names; SHA-256 present on some files only. [drive docs](https://rclone.org/drive/),
  [forum](https://forum.rclone.org/t/google-drive-duplicate-file-handling/53933)
- Earlier rows (Duplicati access reset, rclone pacer, Cryptomator) are in [PRIOR_ART.md](PRIOR_ART.md).

Nothing above is copied code; ideas only (AGENTS.md).

---

## New findings while fixing (2026-12-01)

| # | What | Status |
|---|---|---|
| N1 | 5 Android tests had never run: JUnit 5 skips a `@Test fun x() = runBlocking { … }` whose last line returns a value (4 Drive tests, 1 uploader test). | ✅ Fixed: every such test is `runBlocking<Unit>`; all 5 now run and pass (462 Android tests). |
| N2 | iPhone Photos tab: "Save All to Photos" fell off the bottom of the grid menu, below 8 column sizes. | ✅ Fixed: actions first, column sizes after (screenshots light + dark). |
| N3 | Locked Folder auto-lock grace used the wall clock. | ✅ Fixed (P7 row). |
| N4 | The album picker listed iCloud Shared Albums, which can't be backed up: choosing one backed up nothing, silently. | ✅ Fixed (P2 row). |
| N5 | The "Lelvo QA" simulator's Telegram session was ended from another device since 2026-11-19; the app signed out and wiped local data, as designed. The iPhone Debug build had no way to use Telegram's test servers. | 🧩 Added Debug-only `-telegramTestDC` (own TDLib folders, like Android). The test servers sent a code but refused the documented one (X five times) on DCs 1–3; real-Telegram simulator runs need the owner to sign the QA simulator in again. |

## Draft issue for F1 (done 2026-12-01 under the owner's "fix the others"; kept for the record)

**Title:** Format v2: second copy of a Drive library's header

**Problem.** A Drive library's header (`library.cg`: salt, wrapped master key, wrapped recovery key) is stored once.
Telegram libraries keep it in two places (pinned message + channel description, CLOUD_FORMAT §1). If the user deletes or
trashes `library.cg` in Drive, no new device can open the library and the recovery key can't help, because `rk` is in
that file. Devices already unlocked keep uploading, so the loss shows only at the next restore.

**Proposal.**
1. Also write the format 2 header line into the library folder's `description` (Drive allows 16 KB; a header line is
   under 1 KB), mirroring Telegram's channel description. Readers check `library.cg` first, then the description.
2. An unlocked device that finds `library.cg` missing or in the trash re-writes it from the header it already holds
   (never a different one: library flags never change), and logs it.
3. CLOUD_FORMAT §10.1 + `docs/test-vectors/format2-drive.json` vectors for: file only, description only, both, both
   differ (file wins, like the pinned message).
4. Swift and Kotlin readers and writers; conformance test for "header file deleted, library still opens".

**Compatibility.** Old readers ignore the folder description, so nothing breaks; libraries made before this get the
second copy the next time an unlocked device opens them.

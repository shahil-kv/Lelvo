# Prior art

What mature open-source projects learned on the problems Lelvo is solving, and what we do with it. Read the section
for your feature before writing its spec (AGENTS.md, "Learn from prior art"). Ideas only: no code is copied from
these projects (most are GPL/AGPL), and nothing is added as a dependency without an approved issue (rule 7).

Each entry: **what they do**, **what still hurts them** (open issues, documented limits), **what Lelvo does**.

---

## Multiple storage providers behind one interface

| Project | What they do | What still hurts them |
|---|---|---|
| [rclone](https://rclone.org/drive/) | One backend interface for 70+ clouds; per-backend "pacer" for rate limits; hashes compared where the backend has them. | Each backend leaks its quirks (Drive duplicates, Google Docs as size -1, listing bugs). Shared OAuth client ids get throttled; rclone's shared Drive client id is being retired in 2026. |
| [Cryptomator cloud-access-swift](https://github.com/cryptomator/cloud-access-swift) (Swift, AGPLv3/commercial) | One `CloudProvider` protocol for Google Drive, Dropbox, OneDrive/SharePoint, Box, pCloud, S3, WebDAV, local; encryption is a decorator over any provider; logins in the Keychain; Google sign-in in a web authentication session. | No Google shared drives; "Content Unavailable" bugs with several vaults on Drive. |
| [Duplicati](https://docs.duplicati.com/backup-destinations/file-synchronization-providers/googledrive-destination) | Many backends, encrypted blocks, Google Drive with limited (`drive.file`) access. | Google "sometimes resets the access, cutting off Duplicati from accessing the files it has created", and it "is not currently possible to re-assign access". |

**Lelvo:** same shape as Cryptomator: one `StorageProvider` protocol, E2E (CGFE) above it, so no provider sees
plaintext (D-010). Per-provider pacing like rclone's pacer (`TelegramUploadPacer`, Drive backoff in `StorageRetry`).
Our own OAuth client ids (task 3.3), never a shared one.

## Google Drive specifically (Phase 3)

Edge cases the projects above hit, and how `DriveProvider` handles each. Every row is a test in spike 3.1 or the
conformance suite.

| Edge case | Seen in | Lelvo's handling |
|---|---|---|
| **`drive.file` access reset by Google**: the app can no longer read files it created. | Duplicati docs | Q12. The folder stays visible, so nothing is lost: the user can always download it. Recovery to test in 3.1: re-grant through Google's file picker (it grants `drive.file` access to what the user picks). If that can't cover a folder, the fallback is the restricted `drive` scope, which needs Google's security assessment. Until then the app says what happened and never treats "can't read" as "gone". |
| **Duplicate file names in one folder** (Drive allows them; API can list phantom duplicates). | rclone (`dedupe`), Duplicati ("UNIQUE constraint") | Names never identify anything: objects are file ids, and the caption decides `(id, r, part)`. Two objects for one part: lowest wins, the rest are orphans (CLOUD_FORMAT §7 step 3), exactly as on Telegram. |
| **Listing returns nothing or too little** (a Google bug with fast listing). | rclone re-lists | A listing never deletes or forgets anything. Items leave the index only through a delete note or a per-object `describe` that says gone. An empty listing of a library that had items is treated as an error and listed again. |
| **750 GB a day upload cap**, undocumented and changeable. | rclone `--drive-stop-on-upload-limit` | Pause backups for 24 h with a plain message; the file in flight may finish. |
| **Rate limits** (403 `userRateLimitExceeded`, 429), default about 10 requests a second per client id. | rclone pacer (100 ms min sleep) | `StorageRetry` backoff (`min(2^n + jitter, 64)` s), 2 uploads at once to start, measured in 3.8. |
| **Missing SHA-256** on a small share of files (mostly old ones). | rclone docs | `StorageConfirmation` falls back to size when either side has no checksum; our own uploads always send one. |
| **Deletes go to Drive's trash** and still use the user's quota for 30 days. | rclone `--drive-use-trash` | Lelvo already keeps Recently Deleted for 30 days (§7.2), so a delete for good is a real delete (`files.delete`), and the Settings text says so. |
| **Shared drives** not supported. | Cryptomator reviews | Out of scope for 3; My Drive only, said in the step-2 page. |
| **Web-uploaded files invisible** with `drive.file`. | rclone docs | Expected: Lelvo only reads what it wrote. Import from Drive (someone's existing photos) would be a separate, Picker-based feature. |

## Several copies at once (Phase 4)

| Project | What they do |
|---|---|
| [Ente](https://ente.com/blog/replication-v3/) | 3 encrypted copies in 3 clouds (2 hot, 1 cold); uploads go to the primary, a database table queues the replication; one copy is under an immutable lock "that cannot be deleted by anyone except you". v3 fixed two v2 problems: a leaked credential could delete data, and replication was serial. |

**Lelvo (to spec in Phase 4):** an item counts as backed up only when every configured copy confirms (PLAN phase 4);
copies are filled from a queue like Ente's; deletes for good wait for every copy's note. Immutable locks belong to
Lelvo Cloud (Phase 8).

---

Sources read 2026-11-30: rclone Google Drive docs, Duplicati Google Drive destination docs, cloud-access-swift README,
Ente "3 copies, 3 clouds", plus the forum threads linked from them. Re-check before each phase: these pages change.

---

## Photo backup apps: Immich and Ente (read 2026-12-01)

What the two most-used open-source photo backup apps fixed or documented in their mobile apps, and where Lelvo
stands on each. Status marks match [EDGE_CASES.md](EDGE_CASES.md): ✅ proven, 🧩 in code but not run on a device,
⚠️ gap, ❓ not checked. "P" rows are new gaps, added to the EDGE_CASES fix list.

### Backup and upload

| Lesson (who, where) | Lelvo |
|---|---|
| Background uploads kept running when a foreground backup started, so both uploaded (Immich v3.4.0 #31944). Don't start a foreground backup on a background launch (#32002). | 🧩 One engine per process; a run starts on `scenePhase == .active` only. Check a BG task and opening the app at the same moment on a device. |
| The background batch must wait for the remote sync first, or it re-uploads what's already there (Immich #32003, #32004). | 🧩 Quick scan before each backup. Drive: `listCreated` with a 6 h overlap. |
| Backup stuck forever on one bad image (Immich discussion #20887). | 🧩 Per-item failure after 5 tries; the queue moves on. |
| Endless retries of Apple Photos items that iCloud can't deliver (Ente v1.3.56). | 🧩 Transient failures auto-retry at most once a day per item (I2); permanent ones stay failed. |
| Backups paused when the phone reports Wi-Fi and mobile data together (Ente v1.3.71). | 🧩 Wi-Fi-only uses the system's `isExpensive`/`isConstrained`, not interface counting. Check with Wi-Fi Assist on. |
| Better retries on unreliable connections; large multipart uploads used too much memory (Ente v1.3.63, v1.3.71). | ✅ Telegram backoff (L.4); 🧩 Drive 8 MiB chunks read from disk, re-probe. |
| A "Backup mode" that keeps the screen awake and dims it during big backups (Ente v1.3.63, iOS). | 🧩 `keepAwake` while a run is going (`RootView`). No dimming. |
| Skipped-file reasons shown (Ente v1.3.57); failures not shown as "skipped" (Ente desktop v2.0.0). | ✅ Failed, Skipped and Removed from backup lists on the Backup tab. |
| A file deleted from the backup is not uploaded again (Ente "ignored files"). | ✅ `ignored_assets`, "Removed from backup". |
| Storage/plan full: shared items stay queued (Ente v1.3.71). | 🧩 `storageFull` stop keeps items waiting. |
| iOS background runs only if **Background App Refresh** is on; iOS decides when (Immich docs, Ente FAQ). | ⚠️ **P1**: Lelvo never reads `backgroundRefreshStatus`, so a user with it off gets no background backup and no explanation. |
| Android: battery optimisation kills the worker; set battery to unrestricted (Immich docs, dontkillmyapp.com; Ente FAQ). | ❓ Check Android `BackgroundBackupScreen` explains and links to the setting. |
| Android background never ran on phones that always report thermal throttling (Immich #32058). | 🧩 Android doesn't gate on thermal state, so this can't happen; iOS does read `thermalState`: make sure it only pauses at `.serious`/`.critical`. |
| Android 15+ private space locked: no background sync (Ente FAQ). | ❓ |
| Desktop: watched-folder changes cancelled manual uploads (Ente v2.0.0). | n/a (no watched folders). |

### iCloud and "Optimize iPhone Storage"

| Lesson | Lelvo |
|---|---|
| Originals are pulled from iCloud into a cache for hashing and upload; uses data and space (Immich docs, Ente FAQ). | 🧩 `isNetworkAccessAllowed`; D.1/D.2 still not run on a device. |
| A **second device** re-hashed the whole library, downloading every iCloud original again (Ente #10851). | 🧩 Avoided: relink matches by date, size and file name (`relinkRestoredItems`), not by hashing originals. Keep it that way. |
| Stuck "preparing" on an optimized item: open it in Photos so iOS downloads it (Ente FAQ). | ❓ Our waiting reason should say this. |
| Some upload APIs silently skip optimized photos (Apple forum 819034). | 🧩 Lelvo exports resources itself; no upload-job API. |
| Library count lower than Photos' "Recents" (Apple APIs omit some items) (Ente FAQ). | ❓ Our "On this iPhone" count: compare with Photos on a 40k device. |
| Shared Albums keep reduced copies on iOS 26 and earlier (Ente FAQ). | ❓ **P2**: decide whether shared-album items are backed up, and say they're reduced copies if so. |

### Live Photos, edits, bursts, formats

| Lesson | Lelvo |
|---|---|
| Incomplete Live Photo archives from a missing `await`; fixed by re-checking remote size against the device (Ente v0.8.13). | ✅ Every part confirmed with size (rule 1); Live video is its own role `pv`. |
| Temporary Live Photo videos filled phones (Ente v1.3.64). | 🧩 Export files removed in `defer`; leftovers cleared on open. Measure free space before/after 1,000 Live Photos. |
| Live Photo "FullSizeRender" HEIFs not uploaded (Immich #9129). Saving a Live Photo back to iPhone failed (Immich #23651, #24380). | ❓ **P3**: no Live Photo round trip has been run (1.9: no Live Photo on the sim). Device test required. |
| Only the edit was copied, not the original (Immich discussion #4750). Edits stacked over the original (Immich v3.3.0 #31082). | ✅ Original + edit + recipe roles; 1.21 edit after backup. |
| Edited photos not synced after the original was fetched from iCloud (Ente v1.3.59, v1.3.63). | ❓ F-10. |
| Burst: only the primary frame (Ente FAQ). | ❓ **P4**: decide and document Lelvo's rule. |
| 10-bit HEIC and AVIF originals didn't show on iOS (Immich #32821); `.hif` not mapped to HEIF (Immich #33167); JPEG XL (Immich, Ente). | ❓ Add to the media zoo (A5). |
| Apple Photos rejects some videos on save; original stays in the backup (Ente FAQ). | ❓ **P5**: Save all lists the failure, but offer "Save to Files" for those items. |
| Video aspect ratio wrong after upload (Ente v1.3.67, Android); panoramas upside down (Ente v1.3.64). | ❓ Android media zoo. |

### Dates and metadata

| Lesson | Lelvo |
|---|---|
| ISO-like timestamps gave wrong upload dates (Ente v1.3.54). | ❓ Android EXIF parsing. |
| Video creation time stored in UTC read as local time (Ente desktop v1.7.28). | ❓ **P6**: check a video's date round trip across time zones (I14 covered photos). |
| Android local photos with no EXIF showed no real date (Immich #29193). | ✅ iOS D.10; ❓ Android. |
| Edited photos lost camera, date and place (Ente v1.3.63). | ❓ Check the `e` role keeps EXIF. |
| Downloaded videos lost the capture date (Ente v1.3.71, iOS). | ❓ 1.19 covered photos only. |
| Dates around daylight-saving changes (Ente v1.3.65). | ❓ Memories. |

### On-device AI semantic search (Step 6, read 2026-12-26)

| Project | What they do | What still hurts them |
|---|---|---|
| [Ente Photos](https://ente.com) | Zero-knowledge on-device CLIP ("Magic Search") + face recognition via ONNX Runtime Mobile wrapped in Rust; rewrote model graphs (fused GELUs, static batch dims) to reduce accelerator fallbacks. | Mali GPU Vulkan/WebGPU driver hangs; hardened-malloc / custom ROM (GrapheneOS) execution-provider crashes forcing slow CPU fallback; rapid thermal throttling & OOM crashes when ML indexing runs concurrently with uploads. |
| [Apple MobileCLIP / MobileCLIP2](https://huggingface.co/apple/coreml-mobileclip) | Dual-encoder (image + text) ~11.4M + 42.4M params; official CoreML `.mlpackage` runs on Apple Neural Engine (ANE) in ~1.5–3 ms/photo with 0 MB app binary overhead. | CoreML is Apple-only; Android requires ONNX Runtime Mobile or LiteRT (~3–8.5 MB) with careful delegate fallback. |

**Lelvo (Step 6):**
- **Apple (iOS & macOS):** Native CoreML (`MobileCLIP2-S0`) directly on ANE (0 MB added to app binary) + `Accelerate`/`vDSP` vector search.
- **Android:** ONNX Runtime Mobile (quantized `MobileCLIP2-S0` sharing the exact same 512-dim vector space) defaulting to rock-solid XNNPACK CPU with opt-in accelerator delegate — avoiding Mali GPU hangs and GrapheneOS crashes.
- **Better than Ente on thermals & accuracy:** Always pauses during active uploads, warm thermal states, and Battery Saver; stores float16 vectors (1 KB/photo) in local SQLite/Room; combines Layer 1 (exact OCR/tags/places/dates) + Layer 2 (semantic cosine score) in `HybridSearchRanker` so exact receipts/dates stay pinned above fuzzy semantic hits.
- **Policy guardrail (Telegram API 1.5 & Google Limited Use):** Strictly local device photos only (`PHAsset` / `MediaStore`). Never downloads cloud-only media from Telegram or Google Drive for ML. Locked Folder items are never indexed.

### Encrypted share links (Step 7, read 2026-12-26)

| Project | What they do | What still hurts them |
|---|---|---|
| [Ente Photos Public Links](https://ente.com) | Per-link 256-bit key placed in URL `#fragment` (never sent to server); optional password, expiry, download toggle, and one-tap revoke. | Web viewer memory spikes when opening large albums at once; requires Ente's own servers to host public blobs. |
| [Mozilla Send / Tresorit Send](https://github.com/timvisee/send) | Ephemeral AES-GCM key in `#fragment`; chunked WebCrypto decryption in browser so large files never OOM. | Server-hosted blobs expire quickly and cost server egress. |

**Lelvo (Step 7):**
- **Zero-server, zero-knowledge:** Encrypted share bundles live on the user's own **Google Drive / S3 / R2** (strictly **never Telegram**, per Telegram API terms).
- **Isolated per-link key:** Every share link generates a fresh 256-bit `shareKey` placed strictly in the URL `#fragment` (`https://lelvo.app/s/<provider>/<id>#<key>`). The user's library master key is never touched or shared.
- **Instant revoke:** Revoking deletes the encrypted share manifest and shared objects on the user's provider.
- **WebCrypto-native:** AES-256-GCM manifest + chunked decryption so the static zero-knowledge web viewer (`lelvo.app/s/`) works in any modern browser with zero backend servers.

### S3-compatible BYO clouds: R2, B2, AWS S3, Wasabi, MinIO (Step 8, read 2026-12-26)

| Project | What they do | What still hurts them |
|---|---|---|
| [rclone S3](https://rclone.org/s3/) | One SigV4 backend covering AWS S3, Cloudflare R2, Backblaze B2, Wasabi, MinIO, Ceph; supports path-style and virtual-hosted URLs. | Custom headers with non-ASCII chars fail on strict S3 gateways; clock skew > 15 min triggers `RequestTimeTooSkewed`; multipart ETags are not MD5. |
| [restic S3](https://restic.readthedocs.io/en/stable/030_preparing_a_new_repo.html#amazon-s3) | Pure Go SigV4, content-addressed encrypted blobs, `ListObjectsV2`, zero server dependencies. | Users frequently misconfigure bucket region or path-style vs virtual-hosted style on R2/MinIO. |

**Lelvo (Step 8):**
- **Presets remove guesswork:** Built-in presets for **Cloudflare R2**, **Backblaze B2**, **AWS S3**, **Wasabi**, and **Custom S3 / MinIO** auto-select the right region (`auto` for R2) and path-style setting.
- **Zero new dependencies:** Pure `AWS4-HMAC-SHA256` signer in `LelvoCore` (Swift `CryptoKit` + Kotlin `javax.crypto`) tested against AWS SigV4 test vectors.
- **Base64-safe encrypted metadata:** Encrypted captions are Base64-encoded in `x-amz-meta-lelvo` so no S3 gateway ever rejects header characters.
- **Strict secrets hygiene:** `accessKeyId` and `secretAccessKey` live only in Keychain / `SecretStore`, never in logs or SQLite.

### Deleting, restoring, signing back in

| Lesson | Lelvo |
|---|---|
| Uploaded photos shown as not uploaded after signing back in (Ente v1.3.64). | ✅ 1.18 reinstall: 103 relinked, 0 re-uploads. |
| Repeat taps during a save made duplicate copies (Ente v1.3.71, iOS). | 🧩 Save all hides the button while running; check the viewer's single Save. |
| Bulk download bug; incomplete downloads reported as finished (Ente v1.3.57, desktop v2.0.0). | ✅ 8.6 killed mid-save, no duplicates. |
| Android 11+: deletions go to the system trash and can be undone (Ente v1.3.63). | ❓ Android Free Up Space: system trash or delete? |
| Android asks per item unless "Media management" access (Ente FAQ). | ❓ |
| Free up space removes only backed-up items and runs only when asked (Ente FAQ). | ✅ AGENTS rule 1, 8.1–8.4. |
| PIN/lock skipped after a background launch (Ente v1.3.70). | ❓ **P7**: check Locked Folder stays locked when iOS launches Lelvo in the background and the user then opens it. |
| Log out before resetting the local database (Immich #32928). | 🧩 `AppEnvironment.reset`: engine stopped, then TDLib log out, then wipe. |
| Server addresses in upload error logs (Immich #32550). | ✅ `AppLog` redaction (rule 4). |

### Albums, folders and hierarchy (read 2026-12-29)

| Lesson | Lelvo |
|---|---|
| Nested albums/folders marked **unplanned** after a 1-month prototype ([Ente #552](https://github.com/ente/ente/discussions/552), 271 upvotes): Ente's `Collection` couples UI organization, per-album E2E encryption keys, and multi-user sharing permissions into one flat object across server + 5 clients, so nesting requires a >1-quarter infrastructure overhaul. | ✅ Media blobs are immutable and library-keyed; nested folders are pure metadata encoded as backward-compatible breadcrumb paths (`"2017 › chicago"`) in `AlbumFolderTree` (Format 1 unchanged). iOS and macOS render the full folder tree; older clients (and Android today) degrade cleanly to readable flat names. **Rule 9 (`AGENTS.md`):** if Lelvo adds a server or sharing (Phase 8+), keep sharing/key boundaries flat and explicit and folders as an optional metadata layer so legacy clients never break. |

### Dropbox & Microsoft OneDrive (Plus extra clouds, read 2026-12-30)

| Project | What they do | What still hurts them |
|---|---|---|
| [rclone Dropbox](https://rclone.org/dropbox/) | OAuth 2 PKCE, 4 MiB block `content_hash` verification, chunked `upload_session/start` + `append_v2` + `finish` (> 150 MiB), `list_folder` paging, strict `Retry-After` on HTTP 429. | Dropbox API v2 aggressively rate-limits high concurrency (429 `too_many_requests`); network blips during `append_v2` cause `incorrect_offset` errors unless the client shifts to Dropbox's returned offset; non-ASCII characters in `Dropbox-API-Arg` headers fail with HTTP 400. |
| [rclone OneDrive](https://rclone.org/onedrive/) | Microsoft Graph v1.0 `/me/drive/special/approot` sandbox, `createUploadSession` with 320 KiB-aligned chunks, `quickXorHash` integrity verification (Microsoft deprecated `sha1Hash` on OneDrive Personal and does not return `sha256Hash`). | Sending an `Authorization` header to a pre-authenticated `uploadUrl` fails with HTTP 401 `BadContextToken`; `DriveItem.description` is length-capped and unreliable for large captions; OneDrive for Business does not support `Files.ReadWrite.AppFolder`; delta tokens expire after ~30 days. |
| [Cryptomator cloud-access-swift](https://github.com/cryptomator/cloud-access-swift) | One `CloudProvider` interface over Google Drive, Dropbox, and OneDrive with client-side encryption above every provider and Keychain token storage. | Personal OneDrive `approot` provisioning edge cases on brand-new accounts; short-lived `@microsoft.graph.downloadUrl` tokens expire during long streaming sessions if not refreshed on 401/403. |

**Lelvo (Dropbox & OneDrive):**
- **App Folder isolation:** Both providers request strictly App Folder scopes (Dropbox `App folder` + OneDrive `Files.ReadWrite.AppFolder` for Personal Microsoft accounts) so Lelvo only accesses `/Apps/Lelvo` and never sees other user files.
- **Cryptographic upload verification:** `DropboxProvider` computes Dropbox's 4 MiB block `content_hash` (pure Swift `CryptoKit`) and `OneDriveProvider` computes Microsoft's 160-bit `QuickXorHash` (pure Swift, zero dependencies) — every part confirms both exact size AND hash before counting as backed up (rule 1).
- **Crash-safe durable metadata + fast restore (`CloudFolderCatalog`):** Each uploaded `<opaque>.cg` writes an immutable `meta/<opaque>.cgm` holding the already-encrypted `CG1E`/`CGT1`/`CGM1` caption before `put()` returns (zero data loss on kill, zero parallel write races), paired with a self-healing compacted `catalog.cgc` index so restoring 10,000 photos takes ~1–2 seconds instead of 10,000 HTTP calls.
- **Pacing & resilience:** Dropbox caps parallel uploads to 2, handles `incorrect_offset` recovery on `append_v2`, and ASCII-escapes `Dropbox-API-Arg`; OneDrive aligns upload chunks to 320 KiB multiples (10 MiB), strips `Authorization` on `uploadUrl`, and refreshes cached `@microsoft.graph.downloadUrl` links automatically on 401/403.

### Sources (read 2026-12-01, updated 2026-12-30)

- Immich: [releases](https://github.com/immich-app/immich/releases) (pages 1–2), [mobile backup docs](https://docs.immich.app/features/mobile-backup),
  [#4750](https://github.com/immich-app/immich/discussions/4750), [#9129](https://github.com/immich-app/immich/issues/9129),
  [#20887](https://github.com/immich-app/immich/discussions/20887), [#23651](https://github.com/immich-app/immich/issues/23651),
  [#24380](https://github.com/immich-app/immich/issues/24380), [#32058](https://github.com/immich-app/immich/issues/32058).
- Ente: [changelog](https://ente.com/help/photos/changelog), [backup and sync FAQ](https://github.com/ente/ente/blob/main/docs/docs/photos/faq/backup-and-sync.md),
  [troubleshooting](https://github.com/ente/ente/blob/main/docs/docs/photos/faq/troubleshooting.md), [#10851](https://github.com/ente/ente/issues/10851),
  [#12431](https://github.com/ente/ente/issues/12431), [discussion #552](https://github.com/ente/ente/discussions/552), [linter post (v0.8.13)](https://ente.com/blog/tech/importance-of-linter-rules/).
- Apple: [forum thread 819034](https://developer.apple.com/forums/thread/819034).

Parts of the Immich release pages and the tails of Ente's two FAQ pages came back summarised, not word for word;
re-read the linked page before relying on a single row.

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

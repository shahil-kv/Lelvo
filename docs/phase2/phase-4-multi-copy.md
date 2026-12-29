# Phase 4 — Multi-Copy Backup

Status: **draft (UX & architecture locked 2026-12-29; starts after Phase 3 Google Drive ships)**.

## Goal

Let Plus / Pro users connect **two (or more) storage providers at the same time** (for example, **Telegram + Google
Drive**, and later S3 / WebDAV / NAS in Phase 7) under one library encryption key. Every photo and video is encrypted
once on the device and uploaded independently to each connected storage. If one account or provider is ever unavailable,
any surviving copy restores 100% of the library.

All three platforms (iPhone, Mac, Android) share the same mental model, safety rules, and plain-English wording, while
keeping the UI native to each platform (`AGENTS.md` Style).

---

## Non-negotiable UX rules (anti-clutter & user trust)

Multi-copy must feel calm and obvious to non-technical users, never like an enterprise backup dashboard.

1. **Zero clutter for single-storage users (progressive disclosure).**
   - When only **1 storage** is connected, the Timeline, Backup tab, Photo Info, and Free Up Space look **identical** to
     single-storage mode. No "1 of 1 copies", no empty second slot, no extra banners.
   - The only entry point is one clean row in **Settings → Storage**: `Add a second backup copy ›`.
2. **When 2+ storages are connected, every connected provider is clearly visible where it matters:**
   - **Settings → Storage:** Shows each connected storage (`Telegram · Active`, `Google Drive · Active / Paused`) with a
     one-sentence footer: *"New photos are saved to every active storage. If one is ever unavailable, you can restore
     your library from the other."*
   - **Backup tab:** One calm summary card at the top (*"Saved in 2 places"* when synced, or *"18 waiting for Google
     Drive"* when one copy is behind) with one combined progress bar, followed by a compact grouped list with **one row
     per connected storage** (`Telegram — Up to date`, `Google Drive — 18 waiting`). Tapping a row opens that provider's
     detail sheet (pause, quota, disconnect) so controls never crowd the main tab.
   - **Photo Info (`ⓘ`):** Shows per-storage verification rows (`Telegram · Saved ✓`, `Google Drive · Saved ✓ / Queued`)
     so a user can verify trust on any individual photo.
   - **Free Up Space:** Explicitly tells the user in plain words how many items are verified in **all** connected places
     and ready to remove, and how many items are kept on the device because a copy is still waiting (e.g., *"394 items
     are verified in both places and ready to remove. 18 items are still waiting for Google Drive and will stay on this
     iPhone."*).
3. **Keep the Timeline & Grid 100% clean.**
   - **Never** show provider icons or `1/2` badges on photo thumbnails.
   - Keep only the existing states: no badge = all configured copies confirmed; subtle upload indicator = still syncing
     (whether 0/2 or 1/2).
4. **Plain words, no jargon, no hype (`AGENTS.md` Style & Rule 8).**
   - Use **"Saved in 2 places"** and **"Backup copies"** — never *"primary"*, *"replica"*, *"mirror"*, or
     *"replication queue"*.
   - Never use *"unlimited"*, *"free storage"*, or *"never lose"*.
   - One mental model: **every active storage gets a copy**. No complex sync rules or primary/secondary toggles.

---

## Architecture & data model

### 1. Encrypt once, upload to each independently
- `BackupEngine` exports and CGFE-encrypts each resource (`o`, `t`, `pv`, `e`, `r`) **once** under the shared library
  key (`D-010` in `PLAN.md`).
- The same ciphertext + SHA-256 checksum is queued to each active `StorageProvider`'s independent queue and pacer:
  - Telegram uses `TelegramUploadPacer` (max 2 parallel, honours `FLOOD_WAIT`).
  - Google Drive uses `DriveProvider` (8 MiB chunks, honours `429`/`403` backoff and 750 GB/day cap).
- One slow, offline, or rate-limited provider **never blocks** uploads to the other provider.

### 2. Single source of truth in `LibraryStore`
- Track confirmation per provider in one table (`item_copies`):
  `(item_id, provider_id, remote_id, status, confirmed_bytes, updated_at)`.
- **Single safety gate (`isFullyBackedUp`):** true **only** when every active provider has `status == confirmed` with
  the expected byte size and checksum (`AGENTS.md` Rule 1).
- Timeline grid badges, Backup tab totals, and **Free Up Space** all read `isFullyBackedUp` — no duplicated logic across
  iOS, macOS, and Android.

### 3. Safe lifecycle rules
- **Disconnecting a storage:** Removes that provider from the active copy list and stops future uploads. It **never**
  deletes existing encrypted data on that provider.
- **Deletes for good:** Moving an item to Recently Deleted writes the encrypted delete note (`CLOUD_FORMAT §7.2`) to
  every active provider. Permanent deletion after 30 days waits for every copy to confirm before clearing the index so
  deleted items never reappear as ghosts from a second copy.
- **Failover & auto-heal:**
  - Signing in on a new device with **any** surviving provider + passphrase restores 100% of the library (media +
    `MetaLog` albums, nested folders, favorites, Locked Folder).
  - Connecting a replacement 2nd provider automatically queues missing copies in the background until all items reach
    `2/2`.

---

## Tiering & Store Policy (`AGENTS.md` Rule 8)

- **Free:** Full E2E backup on 1 provider with zero compromises.
- **Plus / Pro (Phase 5):** Connecting 2+ cloud providers simultaneously for automatic multi-copy backup.
- **Store safety:** No disabled "coming soon" switches in Release builds; multi-copy UI is enabled only when at least
  two providers are live and tested. Subscriptions use StoreKit 2 (Apple) and Google Play Billing (Android).
- **Prior art:** Follows Ente's queued multi-copy replication model (`docs/phase2/PRIOR_ART.md`), adapted for client-side
  BYO providers so Lelvo has zero server/storage overhead per multi-copy user.

---

## Storage breakdown, fast video copies (`sp`), and safe cleanup

Paid BYOS users (Google Drive, S3, B2, R2, WebDAV/NAS) care about every gigabyte. Never hide helper storage behind a
black box, and never risk an original file when cleaning up helper copies.

### 1. Transparent breakdown per storage (Settings → Storage → [Provider])
Computed directly from local SQLite (instant, 0 network calls):
- **Originals & edits** (`o`, `e`, `pv`)
- **Thumbnails & previews** (`t`, `d`)
- **Fast video copies** (`sp`) with an **`ⓘ`** info button
- **Per-provider toggle (`Prefs.streamingCopies(for: kind)`):** `Fast video copies for large videos` — saved independently
  per storage provider (defaults to **On** until manually turned off):
  - **Telegram:** Recommended On (no per-GB bill; TDLib benefits from `sp`).
  - **Google Drive / OneDrive / Dropbox:** Recommended On for heavy/4K videos (`~3–5%` space; prevents buffering on
    4K/60fps), toggleable Off anytime to upload originals only.
  - **S3 / Cloudflare R2 / Backblaze B2 / Local NAS (WebDAV):** Easy to turn Off (high-throughput BYOS streams 4K
    originals directly with `0%` extra video storage; users can keep it On for smooth 4G playback).
- **Multi-copy interaction (2+ storages connected):**
  - Each connected storage uses its own `Fast video copies` toggle independently during backup (e.g., Telegram keeps
    `sp` On while Drive or BYOS has `sp` Off).
  - `Remove fast video copies` inside a provider's Storage sheet filters strictly by `part.provider == targetProvider`,
    so removing `sp` on BYOS or Drive never touches Telegram's `sp` copies (and vice versa).
  - During playback, `MediaReader` streams from the fastest connected provider on Wi-Fi (e.g., 4K original from BYOS)
    and automatically falls back to `sp` from whichever connected provider holds it (e.g., Telegram) on slow 4G.
- **Info sheet (`ⓘ`):** Explains in plain words why fast copies exist (720p HEVC ~1.1 Mbps, ~3–5% size, same E2E key),
  that originals are always kept untouched for saving/sharing/restoring, and how to turn them off per provider.
- **Cleanup action:** `Remove fast video copies (free X.X GB)` (shown only when `sp` bytes > 0), with confirmation sheet
  and interruptible progress (`Removing 42 of 180 · 640 MB freed` + **Stop**).

### 2. Five-layer original-protection lock (`AGENTS.md` Rule 1 — Never lose a photo)
Removing fast video copies (`sp`) MUST enforce all five checks before any `storage.delete(...)` call:
1. **Fresh SQLite verification:** Re-read `store.item(id:)` right before deleting; require `status == .backedUp`,
   `kind == .video`, `parts("o")` non-empty and complete (`count == expectedParts["o"] ?? 1`), and if `hasEdit == true`,
   `parts("e")` complete as well.
2. **Disjoint-ref guard:** Build `protectedRefs = Set(parts("o") + parts("e") + parts("pv") + parts("t") + parts("d"))`.
   Assert every ref in `spRefs` is strictly **not** in `protectedRefs`. If any ref overlaps, skip the item and never
   delete it.
3. **Never touch headers or metadata:** Only `role == "sp"` object refs are ever passed to `storage.delete`; library
   headers (`library.cg`), `MetaLog`, and `TrashLog` notes are unreachable from this code path.
4. **Delete-then-clear order:** Clear `cloudParts["sp"]`, `expectedParts["sp"]`, `roleHashes["sp"]`, and call
   `reader.forget(item, role: "sp")` **only after** `storage.delete(spRefs)` succeeds (404 counts as idempotent success).
   Killing the app or tapping Stop mid-way leaves the library 100% consistent and resumable.
5. **Unit-tested guard:** Core unit tests in `Packages/LelvoCore` must verify that incomplete originals, overlapping
   refs, and non-`sp` roles can never be deleted by the cleanup planner.

### 3. Provider-safe delete pacing (`AGENTS.md` Rule 3 — Respect every provider)
Never fire an unthrottled burst of deletes when removing hundreds or thousands of `sp` files:
- **Telegram:** Batch `deleteMessages` (up to 50–100 message ids per call), paced with `paceUploadStart()`, honouring
  `FLOOD_WAIT` exact seconds (`holdForFlood`).
- **Google Drive:** At most 1–2 concurrent `DELETE` calls (~3–4 req/s max, well under Google's ~10 req/s client limit),
  with `StorageRetry` exponential backoff on `429` / `403 userRateLimitExceeded`.
- **S3 / Cloudflare R2 / Backblaze B2:** Use batch `DeleteObjects` (up to 1,000 keys/call where supported), honouring
  `429` / `503 SlowDown`.
- **WebDAV / NAS:** Strictly cap at 2 concurrent deletes with gentle pacing and retry on `423` / `429` / `503`.


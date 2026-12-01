# Lelvo cloud format, versions 1 and 2

This is the contract for every app that reads or writes a Lelvo library: the iOS and Mac apps in this repository, and any compatible app someone else writes. A library written by one **must** be readable by all. If an implementation disagrees with this document, the implementation is wrong. Test vectors live in [`docs/test-vectors/`](test-vectors/), and every implementation's unit tests must pass them.

The app was called CloudGallery when this format was defined. Its identifiers (`#cloudgallery-library`, `CG1:`,
`cg:1`, the `CloudGallery … v1` key-derivation labels) are part of the format and never change with the app's name.

Version 2 adds one thing: a library can also live in the user's own **Google Drive** (§10). Sections 1 to 9 are
unchanged, and a Telegram library written by a version 2 app is byte for byte a version 1 library.

All integers are unsigned and big-endian unless noted otherwise. "UTF-8" always means NFC-normalised UTF-8.

---

## 1. The library

- A library is one **private Telegram channel** owned by the user. The default title is `Lelvo Library`; the user can pick any existing channel instead.
- The library is identified by a **header** string:
  - plain library: `cg:1`
  - end-to-end encrypted library, header format 2 (all new libraries): `cg:2;e2e:1;a2:<t>,<m>,<p>;s:<salt-b64>;wk:<locked-b64>;rk:<locked-b64>`
    (§6.1). `a2` is the Argon2id cost: passes, memory in KiB, lanes.
  - end-to-end encrypted library, header format 1: `cg:1;e2e:1;it:<iterations>;s:<salt-b64>;kc:<keycheck-b64>`.
    `s` is the 16-byte PBKDF2 salt and `kc` the 16-byte key-check value (§6.1).

  Binary values are standard Base64 with padding. Header format 2 changes only the header: files and captions are
  the same in both.
- The header is written in two places. Readers check them in this order:
  1. a pinned **text message** with one or more lines, each `#cloudgallery-library ` followed by a header;
  2. the channel **description** (a line beginning with `cg:`).
- Of several header lines, readers use the newest format they support. A format 2 pinned message also carries a
  format 1 line with random `s` and `kc`: readers from before format 2 read that line and find every passphrase
  wrong, instead of treating the channel as one without a header. The description holds only the format 2 line.
- A header line from a **newer format than the reader supports** means the library was set up by a newer app. Readers
  then don't read, write or repair the channel and ask the user to update. Never treat it as a missing header.
- Library flags never change after creation. Switching encryption on or off means creating a new library.

## 2. Items and resources

An **item** is what the user sees as one photo or video. It has a random UUID `id` (lowercase, 36 characters) and one or more **resources**, each stored as one or more document messages.

| Item kind `k` | Required resources (`r`) |
|---|---|
| `p` photo | `o` |
| `v` video | `o` |
| `l` Live Photo | `o` (still) + `pv` (paired video) |

Optional resources:
- `t`: encrypted thumbnail (E2E libraries only, §4)
- `sp`: smooth-streaming copy, a 1080p HEVC preview of a large or high-bitrate video, with its `moov` box first (always optional; the original is never replaced; it never counts towards an item being complete). Its caption describes the copy itself: `h`, `s`, `n`, `wh` and `c` are the copy's.
- `d`: screen copy of a photo (`k` `p` or `l`): a JPEG of what Photos shows (the edit, if any), at most 2048 px on the long side, made only for big or RAW photos so viewers can show it before the original has downloaded (always optional; the original is never replaced; it never counts towards an item being complete). Its caption describes the copy itself: `h`, `s`, `n`, `wh` and `m` are the copy's. Readers that don't know the role skip the message.
- `ad`: the edit's adjustment data as Photos stores it (`Adjustments.plist`), when the item was edited; `ad2`: its secondary data (`AdjustmentsSecondary.data`) when Photos has one. Lets a restore keep the edit in Photos.
- `ra`: the RAW of a RAW + JPEG pair (the JPEG is `o`).
- `epv`: the edited paired video of an edited Live Photo.
- `md`: metadata that doesn't fit the caption, as compact JSON (`{"a":["Album", …]}` today). Readers merge its fields into the original's caption metadata; a field in `md` wins over the same field in the caption.
- `e`: edited version (Photos' rendered edit: crop, filter, trim…) when the item was edited; required when the original's caption has `ed: 1`. The original is always stored untouched as `o`.

## 3. Messages

Each resource (or each part of a split resource, §5) is **one message** in the channel:

- Content: a **document**. Send it with content-type detection disabled: TDLib `inputMessageDocument.disable_content_type_detection = true`.
- File: the original bytes, **bit for bit** (or their CGFE ciphertext in E2E libraries). Never recompress or re-encode them; EXIF, GPS, HEIC, HEVC, HDR and Dolby Vision metadata survive.
- File name on Telegram:
  - plain library: the original file name (`IMG_0001.HEIC`); split parts append `.partNNN` (3 digits, 1-based)
  - E2E library: `<id>.<r>.cge`, or `<id>.<r>.pNNN.cge` for split parts
- Thumbnail (plain libraries): attach a JPEG of at most 320 px on the long side and under 200 KB as the document thumbnail (TDLib `inputThumbnail`). For videos, use a frame about 1 s in (or the first frame).
- Caption: the metadata line (§3.1).

### 3.1 Caption

- Plain library: `CG1:` followed by compact JSON (no whitespace).
- E2E library: `CG1E:` followed by Base64 of `nonce(12) ‖ ciphertext ‖ tag(16)`, the AES-256-GCM encryption of the same compact JSON (§6.3).
- The whole caption must be at most **1000 characters**. If it is too long, writers drop `th`, move `a` into an `md` resource (§2), then drop `c`, then truncate `n` keeping its extension. (Writers before `md` dropped `a`.)
- Readers **ignore unknown fields** and ignore messages whose caption doesn't start with `CG1:` or `CG1E:`.

| Key | Type | Required | Meaning |
|---|---|---|---|
| `v` | int | ✓ | Format version. Always `1`. |
| `id` | string | ✓ | Item UUID, shared by every resource and part of the item. |
| `r` | string | ✓ | Resource role: `o`, `pv`, `t`, `sp`, `e`, `d`, `ad`, `ad2`, `ra`, `epv`, `md`. |
| `k` | string | ✓ | Item kind: `p`, `v`, `l`. |
| `h` | string | ✓ | SHA-256 (lowercase hex) of this resource's **original plaintext** bytes. The same on every part. |
| `n` | string | ✓ | Original file name. |
| `m` | string |  | MIME type of the original. |
| `s` | int | ✓ | Size in bytes of the original plaintext resource (whole file, not the part). |
| `t` | int |  | Capture time, Unix seconds UTC. |
| `tz` | int |  | Capture time-zone offset from UTC, in minutes. |
| `g` | [num, num] or [num, num, num] |  | Latitude, longitude, optional altitude in metres; 6 decimal places. |
| `wh` | [int, int] |  | Pixel width and height (display orientation). |
| `d` | num |  | Duration in seconds (videos and `pv`). |
| `c` | string |  | Video codec: `hevc`, `h264`, `prores`, `av1`, … |
| `hdr` | int |  | `0` SDR, `1` HDR10/HLG, `2` Dolby Vision. |
| `a` | [string] |  | Album names at backup time. |
| `fav` | int |  | `1` if marked favourite. |
| `p` | [int, int, int] |  | Split info: part index (0-based), part count, part size in bytes of the **uploaded** stream (§5). |
| `e` | int |  | `1` if the file content is CGFE ciphertext (§6.2). Always present in E2E libraries. |
| `src` | string |  | Writer, informational only: `ios` (the iOS and Mac apps), or another implementation's name. |
| `l` | string |  | Photos/MediaStore local id of the source asset on the uploading device. Lets a reinstall on that device re-link items exactly (otherwise: name + `t` + `wh`). Dropped before `n` is truncated when the caption is too long. |
| `ed` | int |  | On the original (`r: "o"`): `1` when the item also has an edited version stored as role `e`. Lets readers detect a missing edit. |
| `hid` | int |  | `1` if the item was hidden in Photos. Readers don't show hidden items in their timeline and restore them hidden. |
| `th` | string |  | ThumbHash of the photo (github.com/evanw/thumbhash, MIT), standard Base64, at most about 34 characters: a blurred placeholder shown before the thumbnail has downloaded. Optional on every role; writers add it to the original only. Readers that don't know it ignore it (§3.1). It is the first field dropped when a caption is too long, before `a`. Vectors: `docs/test-vectors/thumbhash1.json`. |

Example (plain):

```
CG1:{"v":1,"id":"0b7c0e3e-6f1e-4c55-9a33-1f3f0c0a9d10","r":"o","k":"v","h":"9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08","n":"IMG_4821.MOV","m":"video/quicktime","s":734003200,"t":1729677600,"tz":330,"g":[12.971599,77.594566],"wh":[3840,2160],"d":63.2,"c":"hevc","hdr":2,"src":"ios"}
```

## 4. Thumbnails

- Plain libraries: the Telegram document thumbnail (§3) is the thumbnail. Clients download it through the document's `thumbnail.file`.
- E2E libraries: Telegram must not see image content, so there is no document thumbnail. Instead, upload one extra message per item with `r:"t"`, whose file is the CGFE-encrypted 320 px JPEG. Its caption follows §3.1 with `h`/`s` describing the JPEG.

## 5. Split files

- Per-file upload limit `L`: 2,000 MiB (2,097,152,000 bytes), or 4,000 MiB with Telegram Premium. Read it from TDLib option `premium_upload_limit` / `is_premium`, and fall back to 2,000 MiB.
- If the uploaded stream (the plaintext, or the CGFE ciphertext in E2E) is larger than `L`, cut it into parts of exactly `ps` bytes, where `ps = L − 1 MiB` rounded down to a multiple of 1 MiB. Only the last part may be shorter.
- Every part is its own message with the same `id`, `r`, `h` and `s`, and `p = [index, count, ps]`.
- Readers treat the parts as one continuous byte stream: stream offset `x` lives in part `x / ps` at offset `x mod ps`. A read range that crosses a part boundary is served from both parts.
- For E2E files, the split applies to the **ciphertext**, so decryption is unaffected (§6.2).

## 6. End-to-end encryption

### 6.1 Master key

**Header format 2** (new libraries; format 1 libraries are upgraded to it):
- The master key is 32 random bytes (an upgraded library keeps the master key it had). It is stored only locked:
  - `pk = Argon2id(password = NFC-UTF-8(passphrase), salt = s, t, m, p, tagLength = 32)` (RFC 9106, version 0x13).
    New libraries use `t = 3`, `m = 262144` (256 MiB), `p = 1` and a random 16-byte salt. Readers refuse `m < 19456`, and refuse to unlock with
    `m > 1048576` (1 GiB) or `t > 10`, which no Lelvo writes.
    Input handling, not a change to the stored format: since November 2026 Lelvo sets a passphrase after turning
    typographic quotes (U+2018–U+201F), the em dash (U+2014), the ellipsis (U+2026) and no-break spaces into the
    ASCII characters typed to make them (`'`, `"`, `--`, `...`, space), because iOS Smart Punctuation changes them
    in a visible field and a Mac doesn't. Any other passphrase is used exactly as typed. Readers try the passphrase
    as typed, then in that form, then that form without spaces at either end.
  - `wk = nonce(12) ‖ AES-256-GCM(pk, nonce, master, aad = UTF-8("Memvo master key v2 passphrase")) ‖ tag(16)`.
  - Recovery key: 32 random bytes, shown to the user as RFC 4648 base32 without padding in 13 groups of 4 joined by
    `-` (52 characters). Readers accept any case, spaces or dashes, and read `0`, `1`, `8` as `O`, `I`, `B`.
    `rkk = HKDF-SHA256(ikm = recovery key, salt = 32 zero bytes, info = UTF-8("Memvo recovery key v2"), L = 32)`,
    `rk = nonce(12) ‖ AES-256-GCM(rkk, nonce, master, aad = UTF-8("Memvo master key v2 recovery")) ‖ tag(16)`.
- The `"Memvo …"` strings above keep the app's old name on purpose. They are part of the format and never change.
- A wrong passphrase or recovery key fails to open `wk` / `rk` (the GCM tag). There is no key-check value.
- Changing the passphrase writes a new `s` and `wk`; a new recovery key writes a new `rk`. Nothing else changes.
- Upgrading a format 1 library: unlock it with the passphrase, lock its master key as above, then replace the header in
  both places (edit the pinned message in place, so the format 1 salt and key check don't stay readable in the channel).
- Changing the passphrase protects the library from now on. Whoever already had both the old passphrase (or a format 1
  header, which allows guessing it) and access to the channel can still open the master key they learned. For that
  case, create a new library.
- Test vector: [`docs/test-vectors/format2-header.json`](test-vectors/format2-header.json).

**Header format 1:**
- `master = PBKDF2-HMAC-SHA256(password = NFC-UTF-8(passphrase), salt = s, iterations = it, dkLen = 32)`.
- Libraries used `it = 600000` and a random 16-byte salt. Readers accept any `it ≥ 100000`, and refuse to unlock with `it > 10000000`.
- Key check: `kc = HMAC-SHA256(master, UTF-8("CloudGallery key check v1"))[0..<16]`. A wrong passphrase is detected by comparing `kc` before any decryption.

**Both:** the master key is stored only in the platform's secure storage (the Keychain on Apple platforms). Without
the passphrase and the recovery key, the data can't be opened; apps must say so plainly at library creation.

### 6.2 File content: CGFE (chunked AES-256-GCM)

```
header  = "CGFE" (4) | version = 0x01 (1) | chunkSize (UInt32 BE, 4) | fileSalt (16)      → 25 bytes
chunk_i = nonce (12, random) | ciphertext (chunkSize bytes, or fewer for the last) | tag (16)
file    = header | chunk_0 | chunk_1 | … | chunk_last
```

- `chunkSize` is 1,048,576 (1 MiB) for new files, and 262,144 (256 KiB) for fast versions (`r: "sp"`), which are
  streamed and can start playing after a smaller first chunk. Readers take the size from the header and accept any
  value from 4 KiB to 64 MiB.
- Per-file key: `fk = HKDF-SHA256(ikm = master, salt = fileSalt, info = UTF-8("CloudGallery file v1"), L = 32)`.
- Additional authenticated data for chunk `i`: `header (25 bytes) | i (UInt64 BE) | final (1 byte: 0x01 if last chunk, else 0x00)`.
- An empty plaintext produces exactly one final chunk with empty ciphertext.
- **Random access:** chunk `i` starts at ciphertext offset `25 + i × (chunkSize + 28)`. Given the ciphertext size `C`, the chunk count is `n = ceil((C − 25) / (chunkSize + 28))` and the last index is `n − 1`. Plaintext offset `x` is in chunk `x / chunkSize`. Players decrypt only the chunks they need.
- Plaintext size = `C − 25 − n × 28`.

### 6.3 Captions

- `ck = HKDF-SHA256(ikm = master, salt = 32 zero bytes, info = UTF-8("CloudGallery caption v1"), L = 32)`.
- `caption = "CG1E:" + Base64(nonce(12) ‖ AES-GCM(ck, nonce, json, aad = UTF-8("CG1E")) ‖ tag(16))`.

## 7. Reading a library (restore)

1. Resolve the channel and read the header (§1). For E2E, ask for the passphrase and verify `kc`.
2. Page through **all** history with `getChatHistory` (newest to oldest, 100 per page) and parse each document message with a CG caption.
3. Group by `id`, then `r`, then part index. If the same `(id, r, part)` appears more than once, keep the message with the **lowest message ID**; the others are orphans. An `id` with only optional resources (`d`, `sp`, `t`, `ad`, `ad2`, `ra`, `epv`, `md`) and no `o` is left over from a delete by an older reader: its messages are orphans too, not an item.
4. An item is **complete** when every required resource (§2) is present and, for split resources, parts `0..count−1` all exist with matching `h`. Incomplete items are shown as "incomplete in cloud" and never offered for Free Up Space.
5. The local database is only a cache of this. Deleting it never loses data.

### 7.1 Index snapshots (optional)

So that a new device doesn't have to read every message, writers may upload an **index snapshot** now and then:

- One document message. Its caption is `CGX1:` followed by compact JSON `{"h":…,"n":…,"upto":…,"v":1}`, or in E2E
  libraries `CGX1E:` followed by Base64 of `nonce(12) ‖ AES-256-GCM(ck, nonce, json, aad = UTF-8("CGX1E")) ‖ tag(16)`
  (`ck` as in §6.3). `upto` is the newest message id the snapshot covers, `n` the number of records, `h` the SHA-256
  (lowercase hex) of the document's plaintext.
- The document is compact JSON `{"messages":[…],"upto":…,"v":1}` compressed with raw DEFLATE (RFC 1951), and
  CGFE-encrypted (§6.2) in E2E libraries. Each record is one Lelvo message as a scan reads it:
  `{"c":<caption metadata as in §3.1>,"f":<file id>,"m":<message id>,"s":<document size>,"u":<unique file id>}`.
- It is **not pinned**: Telegram reports only the newest pinned message, which must stay the header (§1).
- A reader with an empty index reads history from the newest message as in step 2, and at the first snapshot whose
  caption and checksum are valid stops paging: it takes the records with message ids up to `upto` from the snapshot,
  and the messages it already read win over records with the same message id. It then does a full scan as above,
  which corrects anything deleted since the snapshot. A snapshot that doesn't check out is ignored.
- Readers that don't know snapshots ignore them: the caption doesn't start with `CG1:` or `CG1E:`.
- Writers keep one: after a new snapshot is confirmed, the previous one is deleted.

### 7.2 Recently Deleted notes (optional)

So that Recently Deleted is the same on every device, writers record each change as a **note**: one small document message, added and never edited.

- Its caption is `CGT1:` followed by compact JSON `{"h":…,"n":…,"v":1}`, or in E2E libraries `CGT1E:` followed by Base64 of `nonce(12) ‖ AES-256-GCM(ck, nonce, json, aad = UTF-8("CGT1E")) ‖ tag(16)` (`ck` as in §6.3). `n` is the number of ids, `h` the SHA-256 (lowercase hex) of the document's plaintext.
- The document is compact JSON `{"ids":[…],"op":…,"v":1}`, CGFE-encrypted (§6.2) in E2E libraries. `ids` are item ids (§3.1). `op` is `del` (the items moved to Recently Deleted) or `recover` (the items came back).
- For each item, the note with the **highest message id** wins. Readers ignore a note that doesn't check out, or has a newer `v` or an unknown `op`: when in doubt, keep data.
- An item whose newest note is `del` is in Recently Deleted. Its 30 days start at the **message date** Telegram gave the note, not at a device's clock.
- A note may arrive before its item, or during its upload. Readers keep notes and apply them once the item is complete.
- After 30 days, or when the user chooses, a device deletes the item's messages. For the 30-day cleanup it must first read newer notes, know Telegram's time, and confirm the note is still in the channel; if not, it keeps the item. Deleting twice is harmless.
- **Nothing stays behind.** A `del` note is deleted as soon as each of its items is deleted for good or has a newer note. A `recover` note is deleted as soon as no older `del` note still lists its items.
- A reader's item in Recently Deleted that no `del` note in the channel keeps there must not get a new note, which could delete a photo the user recovered. If its messages are gone, the item is deleted. If they're still there, it's a normal backup again.
- Writers group changes for 5 seconds and send at most one note every 10 seconds (a minute after a failed send).
- Because notes go early, a device that wasn't listening can miss a delete altogether, so readers read the whole channel at least once a week. Until then the item fails to open, and checks right before deleting a phone copy (§8) still protect the photo.
- Readers that don't know notes ignore them: the caption doesn't start with `CG1:` or `CG1E:`. They show the item as a normal backup until its messages are deleted.
- Test vector: `docs/test-vectors/trashlog1.json`.

### 7.3 Favorites, albums and Locked Folder notes (optional)

So that a favorite, an album, or Locked Folder membership changed after the backup is the same on every device, and favorites/albums reach Photos when an item is saved there, writers record each change as a **note**, like §7.2 but with its own prefix. Locked Folder notes never move or delete media messages: they only change visibility inside Lelvo.

- Its caption is `CGM1:` followed by compact JSON `{"h":…,"n":…,"v":1}`, or in E2E libraries `CGM1E:` followed by Base64 of `nonce(12) ‖ AES-256-GCM(ck, nonce, json, aad = UTF-8("CGM1E")) ‖ tag(16)`. `n` and `h` as in §7.2.
- The document is compact JSON with sorted keys, CGFE-encrypted (§6.2) in E2E libraries: `{"ids":[…],"op":"fav","v":1}` or `"unfav"`, `{"ids":[…],"op":"lock","v":1}` or `"unlock"`, and `{"album":"Goa Trip","ids":[…],"op":"album-add","v":1}` or `"album-remove"`. An album is its name as Photos shows it, without surrounding spaces. At most 2000 ids per note. `ids` are item caption ids (§3.1), never platform asset ids.
- Each note sets one **key** for its items: the favorite, Locked Folder membership (`locked`), or membership of one album. For each item and key, the note with the **highest message id** wins. A key no note sets keeps the backup's caption (`fav`, `a`, and `md`); Locked Folder defaults to not locked.
- Readers ignore a note that doesn't check out, has a newer `v` or an unknown `op`, has an album op without an album, or has `album` on a favorite/lock op: when in doubt, keep data. A note may arrive before its item; readers keep it and apply it once the item is there.
- Saving an item to Photos (a restore, or "Save to iPhone") applies its current favorite and albums, making albums that don't exist. Locked Folder is Lelvo-only and is not written into Photos.
- Writers send changes made after the item's backup only, grouped like §7.2: one note per action and album, at most one note every 10 seconds.
- **Nothing stays behind.** A note is deleted once every item it lists has a newer note for the same key, or, for a note over 31 days old, is no longer in the library (deleted for good) right after the channel was read. With more than 200 notes, a writer reads the newest messages, then sends the current state of the items still in the library as fresh notes, which makes every older one removable.
- Readers that don't know these notes skip them without downloading: the caption starts with neither `CG1:`, `CG1E:`, `CGT1:` nor `CGT1E:`. Old MetaLog readers that don't know `lock`/`unlock` ignore those notes (unknown `op`).
- Test vector: `docs/test-vectors/metalog1.json` (album-add). Locked Folder uses the same encoding with `"op":"lock"` / `"unlock"`.
- Issue: #129.

## 8. Writing rules

- An item is "backed up" only after Telegram confirms every required message (`updateMessageSendSucceeded`) and each document's size equals the uploaded stream size (or part size).
- De-duplicate before uploading: platform asset ID first, then `h` of the `o` resource against the local index (which mirrors the channel).
- Respect `FLOOD_WAIT_X` by waiting X seconds. Run at most 2 uploads at once. Use one account only.
- Deleting from the cloud first moves the item to Recently Deleted (§7.2). Deleting it for good deletes every message of the item (all resources and parts).

## 9. Compatibility with the v1.0 iOS bot format

iOS 1.0 uploaded with a bot, with captions `#cloudgallery id:… role:…` and a pinned encrypted index (`cloudgallery-index.cgx`). Those messages are **not** format 1. The iOS app offers a one-time import: it reads the pinned index with the old passphrase and re-captions nothing. It only links the old messages so they show in the gallery, and lists them as "legacy" until re-uploaded.

## 10. Google Drive libraries (format 2)

A Drive library holds the same objects as a Telegram library: the same CGFE ciphertext (§6.2), the same captions
(§3.1, §6.3, §7.1–7.3) and the same item rules. Only where things are kept changes. Issue: #149.

### 10.1 The library

- Libraries live in the user's **My Drive** under Google's `drive.file` scope (the app sees only files it made). No
  shared drives. Like Telegram channels, a user can have several libraries.
- **Layout.** One folder named `Lelvo` in My Drive; inside it, one folder per library, named after the library
  (default `Lelvo Library`). Both use Lelvo's colour (`folderColorRgb` `#4E01F1`; Drive shows its nearest colour).
- **Identity is a hidden tag, never a name or a place.** The user may rename either folder, move a library folder
  anywhere in My Drive, or edit a description; nothing breaks. Readers find folders and files only by their
  `appProperties`, which only apps of Lelvo's Google Cloud project see and Drive's own apps can't edit:

  | What | `appProperties` |
  |---|---|
  | the `Lelvo` folder | `lelvoKind` = `root` |
  | a library folder | `lelvoKind` = `library`, `lelvoLibraryId` = 32 random lowercase hex characters, fixed for life |
  | the header file | `lelvoKind` = `header` |
  | the read-me | `lelvoKind` = `readme` |

  A folder without `lelvoKind` = `library` and a valid `lelvoLibraryId` is not a library, whatever its name.
  The library's **title** is its folder's name as it is now.
- The header (§1) is a file `library.cg` (tagged `header`) in the library folder. Its content is UTF-8 text: one
  header line per text line, each `#cloudgallery-library ` followed by a header, as in the pinned message. Readers find
  it by its tag (by the name `library.cg` only if no file has the tag), split on `\n`, drop a trailing `\r`, trim
  spaces and skip empty lines, then use the newest format they support (§1). Of several headers, the first in object
  order (§10.4) wins. Writers never replace or edit it: library flags never change.
- **The header's second copy** (as Telegram keeps one in the channel description) is in the library folder's
  `appProperties`, which a user can't see or delete in Drive, so deleting `library.cg` never locks a library for good
  (the recovery key is no help without a header). The text is `library.cg`'s content, ASCII only, cut into chunks of
  at most 100 bytes in tags `lelvoHeader00` … `lelvoHeader24`, plus `lelvoHeaderSha` = the first 16 lowercase hex
  characters of the text's SHA-256. Writers set all 25 chunk tags (unused ones to null, which removes them).
  Readers join chunks from `00` until one is missing, keep the result only if its SHA matches, and split it like
  `library.cg`. Readers use `library.cg` when it has header lines, else the copy.
- **Repair.** A device that has unlocked the library and finds `library.cg` gone (deleted or in Drive's trash) writes
  it again, with the copy's text when the copy holds the same header (the same line a reader uses; the format 1 decoy
  line is random), else from the header it unlocked with; if the copy holds a different header, it changes nothing.
  It sets the copy when the copy is missing or differs from `library.cg`. Old readers ignore both.
- Drive libraries are end-to-end encrypted only (header format 2). A reader that finds a header without `e2e:1`, or a
  newer format, doesn't read, write or repair the folder and asks the user to update.
- Writers may leave a plain-text read-me (`Read me - Lelvo.txt`, tagged `readme`) saying the files are encrypted and
  must not be edited, moved or deleted. Readers skip it.
- **Nothing is deleted by the app at this level on its own.** Lelvo never deletes, trashes, renames or moves a library
  folder or the `Lelvo` folder, with one exception: Settings › Delete library, after the user has read what will be
  lost, typed the library's name and confirmed with the device passcode, moves **that library's folder** to Drive's
  trash (owner, 2026-12-01, QUESTIONS Q14). It is never a real delete, so the user can restore it from Drive for 30
  days, and the `Lelvo` folder itself is never touched.
- **A library folder in Drive's trash** (trashed by the user) is not usable: anything written into it would be purged
  with it. Writers stop and say so; readers never take its empty listing as "everything was deleted". The user can
  restore it from Drive's trash, and it works again.

### 10.2 Objects

- Every Telegram document message of §3–§7 is **one Drive file** in the folder: each resource part, each encrypted
  thumbnail (`r:"t"`), each Recently Deleted note, each favorites/albums/Locked Folder note.
- File content: exactly the bytes a Telegram document would hold (CGFE ciphertext).
- File name: 32 random lowercase hex characters followed by `.cg` (`^[0-9a-f]{32}\.cg$`). Names carry no meaning: no
  item id, role, file name or date ever reaches Google. Readers never use a name except to find `library.cg`.
- Caption: the file's **`description`**, holding exactly the caption string (`CG1E:…`, `CGT1E:…`, `CGM1E:…`). At most
  **16,384 UTF-8 bytes** (Drive keeps 16 KB and refuses 25 KB). A writer never uploads an object whose caption is
  longer: that is a writer bug, and the object is not written.
- A file whose `description` is not a Lelvo caption, or that has a `lelvoKind` tag, is not an object. Readers skip
  it and never delete it.
- Index snapshots (§7.1) are not written to Drive libraries; readers ignore `CGX1`/`CGX1E` objects there. One listing
  returns every caption (§10.5), so a new device doesn't need one.

### 10.3 Confirmation

An object is stored only when Drive's answer for the finished upload has a **`size` equal to the bytes sent** and a
**`sha256Checksum` equal to the SHA-256 (lowercase hex) of those bytes**. An answer without `sha256Checksum` is not a
confirmation: the writer asks Drive for the file again, and if it still has no checksum (or a different one), deletes
it and uploads again. This replaces §8's first rule for Drive.

### 10.4 Object order (in place of message ids)

Drive has no message ids. Where §7 says **lowest message id** or **highest message id**, Drive readers use the
**object order**: ascending by the file's `createdTime` (RFC 3339, compared as instants, so `…:00Z` equals
`…:00.000Z`), then by file id compared as UTF-8 bytes. Lowest message id means first in this order; highest means last.
Where §7.2 uses the **message date** (the start of Recently Deleted's 30 days), Drive readers use `createdTime`, set by
Google's clock.

### 10.5 Reading a Drive library (restore)

1. Find the library folder by its tag (§10.1), read its header and unlock as in §7 step 1.
2. List the folder with `files.list` (`'<folder>' in parents and trashed = false`, up to 1,000 a page), asking for
   `id`, `name`, `size`, `sha256Checksum`, `description` and `createdTime`, until there is no `nextPageToken`. Parse each
   `description` as a caption.
3. Continue with §7 steps 3–5 and §7.2–7.3, with the object order of §10.4.
4. An empty listing of a folder this device has seen items in is an error, never "everything was deleted": list again.

### 10.6 Split files

As §5, with a fixed per-file limit `L` = 2,000 MiB (2,097,152,000 bytes), so parts are 1,999 MiB
(2,096,103,424 bytes). Drive itself would take larger files; the limit keeps one part on disk beside the export.

### 10.7 Writing rules

- At most 2 uploads at once. On `403 userRateLimitExceeded`/`rateLimitExceeded`, `429` and `5xx`, wait
  `min(2^n s + up to 1 s, 64 s)` before trying again, or exactly `Retry-After` when Drive sends one. On the 750 GB a day
  upload cap, stop uploading for 24 hours. On `storageQuotaExceeded`, stop and keep every photo on the device.
- Deleting for good is `files.delete`, not Drive's trash: Recently Deleted (§7.2) already keeps 30 days. A `404` counts
  as deleted.
- Test vector: `docs/test-vectors/format2-drive.json`.


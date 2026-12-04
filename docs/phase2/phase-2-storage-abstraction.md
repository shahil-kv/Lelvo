# Phase 2 — Storage-provider layer

Status: **approved by the owner 2026-11-30.** Format v2 (`CLOUD_FORMAT.md`) waits for Q2's approved issue; the
interface and Telegram move (2.2–2.6) don't change the format and can start.

## Goal

Move every Telegram call behind one `StorageProvider` interface on Swift and Kotlin, so Google Drive (Phase 3) and
later providers plug in without touching the backup engine, the gallery or the viewer. **Telegram users see no
change**: same channel, same captions, same speed, same `FLOOD_WAIT` handling. Per D-004 this lands on `main` with no
flag, so Release and Debug run the same Telegram path through the new layer.

## What the user sees

Nothing new. This phase is done when a Telegram user can't tell it happened. The only visible effect is in Phase 3:
"Turn on backup" offers a second choice.

After signing in with Telegram the app is exactly today's signed-in app (already true on `phase2`): Photos shows phone
and cloud items in one timeline, the Backup tab is the real dashboard, and Settings gains the Telegram, Backup
("Back up new photos automatically", "Backup options") and Your data sections that are hidden without storage.

## Rules

- **Never lose a photo** (AGENTS.md 1). The confirmation rule stays in the engine, not in each provider: an item is backed
  up only when the provider returns a `StoredObject` for every required part and its `size` equals the bytes sent.
  Providers that return a checksum must match it too (Drive does; Telegram returns size only).
- **Format compatibility** (AGENTS.md 2). Telegram objects stay format 1 byte for byte. The provider-neutral object model
  below is format v2 and needs Q2's approved issue before `docs/CLOUD_FORMAT.md` changes (D-002).
- **E2E always** (D-010). The layer only ever hands providers CGFE ciphertext and opaque names. Plain mode exists only
  inside the Telegram provider for old libraries.
- **One provider per library** in this phase. Two copies at once is Phase 4.
- **No main-thread work**: providers are actors (Swift) / use `Dispatchers.IO` (Kotlin).
- **No new dependencies.**

## The interface

Swift, in `Packages/LelvoCore/Sources/LelvoCore/Storage/` (protocol and value types only, so it is unit-tested with a
fake). Kotlin mirrors it in `android/core/.../storage/`. Names are the contract; both platforms use the same ones.

```swift
public protocol StorageProvider: Actor {
    var kind: StorageKind { get }                 // .telegram, .drive (OnboardingCopy's enum)
    var limits: ProviderLimits { get }            // parallel uploads (Telegram 2), max object size, part size

    // Library
    func readHeader() async throws -> LibraryHeaderRecord?   // creating a library is per-provider setup, like sign-in
    func title() async throws -> String

    // Objects: one per resource part (CLOUD_FORMAT §3, §5) or note/snapshot (§7.1–7.3)
    func put(_ object: OutgoingObject, progress: @Sendable (Int64) -> Void) async throws -> StoredObject
    func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage   // restore scan
    func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data
    func download(_ ref: ObjectRef, to url: URL, progress: @Sendable (Int64) -> Void) async throws
    func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef>     // Free Up Space re-check
    func delete(_ refs: [ObjectRef]) async throws                       // idempotent

    // Account
    func account() async throws -> AccountSummary     // name to show, free space if the provider has a quota
    func describe(_ ref: ObjectRef) async throws -> ObjectInfo?        // size/checksum, nil if gone (Free Up Space)
    func serverTime(timeout: TimeInterval) async -> Date?             // Recently Deleted 30-day rule (§7.2)
    func signOut() async throws
}

public struct OutgoingObject { var name: String; var file: URL; var size: Int64; var meta: ObjectMeta }
public struct StoredObject  { var ref: ObjectRef; var size: Int64; var checksum: String?; var date: Date }
public struct ObjectRef: Hashable, Codable { var provider: StorageKind; var id: String }  // Telegram: message id
public enum ObjectMeta { case caption(String) }   // CG1/CG1E/CGT1/CGM1/CGX1 string, already encrypted when E2E
```

Errors map to the canonical set in `CONTRACTS.md` §3 (`authExpired`, `quotaExceeded`, `rateLimited(retryAfter)`, …).
`rateLimited` carries the server's wait; the engine waits exactly that long (Telegram `FLOOD_WAIT_X`, Drive backoff).

### What each piece becomes

| Today (Swift) | After |
|---|---|
| `TDService` (1,339 lines) | Unchanged inside; `TelegramProvider` wraps it. Sign-in screens still call it directly (sign-in is per provider, not part of the interface). |
| `CloudUploader` | Encrypt/split stays shared (`ObjectWriter`); the send is `provider.put`. |
| `MediaReader` | Ranged reads go through `provider.read`; CGFE random reader unchanged. |
| `LibraryService` header/scan/notes | Header and paging through `provider`; `LibraryIndexer`, `TrashLog`, `MetaLog`, snapshots unchanged. |
| `env.td.deleteMessages` (7 callers), `existingMessages` (3), `telegramTime` (3) | `provider.delete`, `exists`, `serverTime` |
| `RemoteFile(messageId, fileId, fileUniqueId, size)` | Adds `provider` + `objectId`; Telegram rows keep their columns. |

Android does the same split over `android/telegram` (`TdClient`) and `android/data`.

### Index migration

`LibraryStore` schema +1: a `provider` column (default `telegram`) and `object_id` (Telegram: message id as text) on
the parts data. Existing rows migrate in place with no rescan. The migration is unit-tested on a copy of a 40k-item
index for speed (target: under 1 s on an iPhone 12-class device, off the main actor).

## Conformance tests (D-003)

`docs/test-vectors/provider-conformance.json`: shared scenarios both platforms run against a fake provider and, in
Debug, the real ones. First set:

1. put → list → read range → delete round trip; delete twice succeeds.
2. Size mismatch on `put` is never counted as backed up.
3. `rateLimited(30)` makes the engine wait 30 s (fake clock), never less; at most `limits.parallelUploads` in flight.
4. Interrupted put resumes (Drive) or restarts cleanly (Telegram) with no duplicate object after list.
5. Duplicate `(id, r, part)` across objects: lowest ref wins (§7 step 3).
6. **No plaintext leaves**: for an E2E library, no byte of the test photo, its file name or its caption JSON appears in
   anything passed to `put` (D-010).

## Store-policy check (D-009)

No user-visible change in this phase, so no new App Store or Play finding. Telegram API terms unchanged.

## Tasks

| Task | Description | Owner | Done when |
|---|---|---|---|
| 2.1 | Owner approves this spec; Q2 issue opened and labelled `approved` | Owner | Issue linked in `PLAN.md` |
| 2.2 | `StorageProvider` + value types + fake provider, Swift and Kotlin | Claude / Gemini | Core unit tests pass |
| 2.3 | `provider-conformance.json` v1 + runners on both platforms | Claude / Gemini | Both run it against the fake |
| 2.4 | `TelegramProvider` (Swift) wrapping `TDService`; engine, reader, library, Free Up Space, trash and meta sync move to it | Claude | Core tests, iOS + Mac builds 0 warnings |
| 2.5 | Same on Android | Gemini | `:core:test`, `assembleDebug` 0 warnings |
| 2.6 | Index migration (both platforms) | Claude / Gemini | Migration test on a 40k index, timing recorded |
| 2.7 | No-change proof: back up, restore on a fresh device, Free Up Space, Recently Deleted, streaming — before/after on iPhone, Mac, Android | Both | `MANUAL_TEST_PLAN.md` run recorded, same results |
| 2.8 | `rules-reviewer` on the diff; cross-review | Both | Clean |

## Done when

All tests pass, a 40k-photo Telegram library backs up and restores exactly as before on all three platforms, and the
change lands on `main` without a flag.

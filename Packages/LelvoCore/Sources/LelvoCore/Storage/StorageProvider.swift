import Foundation

// The storage-provider contract (docs/phase2/phase-2-storage-abstraction.md). Android mirrors these names in
// android/core/.../storage/. Providers only ever see CGFE ciphertext, opaque names and already-encrypted captions
// (D-010); the confirmation rule lives in `StorageConfirmation`, not in each provider, so no provider can relax it.

extension StorageKind: Codable {}

/// What a provider can take at once. The engine never runs more than `parallelUploads` puts (Telegram: 2, AGENTS.md 3).
public struct ProviderLimits: Equatable, Sendable {
    public var parallelUploads: Int
    /// Largest single object; bigger resources are split (CLOUD_FORMAT §5).
    public var maxObjectSize: Int64
    public var partSize: Int64
    /// A part counts as stored only when the provider's SHA-256 matches the bytes sent, not size alone (Drive, format
    /// v2). Telegram reports no checksum, so it stays size-only.
    public var requiresChecksum: Bool

    public init(parallelUploads: Int, maxObjectSize: Int64, partSize: Int64, requiresChecksum: Bool = false) {
        self.parallelUploads = parallelUploads
        self.maxObjectSize = maxObjectSize
        self.partSize = partSize
        self.requiresChecksum = requiresChecksum
    }
}

/// One stored object. Telegram: the message id as text. Drive: the file id.
public struct ObjectRef: Hashable, Codable, Sendable {
    public var provider: StorageKind
    public var id: String

    public init(provider: StorageKind, id: String) {
        self.provider = provider
        self.id = id
    }
}

/// The `CG1`/`CG1E`/`CGT1`/`CGM1`/`CGX1` caption string, already encrypted in E2E libraries.
public enum ObjectMeta: Equatable, Sendable {
    case caption(String)

    public var caption: String {
        switch self { case .caption(let c): c }
    }
}

public struct OutgoingObject: Sendable {
    /// Opaque on every provider except old plain Telegram libraries (CLOUD_FORMAT §3).
    public var name: String
    public var file: URL
    /// Bytes the engine sends; the stored size must equal it.
    public var size: Int64
    public var meta: ObjectMeta
    /// SHA-256 (lowercase hex) of the bytes sent, checked when the provider reports one.
    public var sha256: String?
    /// A preview the provider may show next to the object (old plain Telegram libraries only: never set for encrypted
    /// objects, whose preview would be plaintext). Providers without previews ignore it.
    public var thumbnail: OutgoingThumbnail?

    public init(name: String, file: URL, size: Int64, meta: ObjectMeta, sha256: String? = nil,
                thumbnail: OutgoingThumbnail? = nil) {
        self.name = name
        self.file = file
        self.size = size
        self.meta = meta
        self.sha256 = sha256
        self.thumbnail = thumbnail
    }
}

public struct OutgoingThumbnail: Sendable {
    public var file: URL
    public var width: Int
    public var height: Int

    public init(file: URL, width: Int, height: Int) {
        self.file = file
        self.width = width
        self.height = height
    }
}

public struct StoredObject: Equatable, Sendable {
    public var ref: ObjectRef
    public var size: Int64
    /// SHA-256 (lowercase hex) when the provider reports one. Telegram reports size only.
    public var sha256: String?
    public var date: Date
    public var meta: ObjectMeta
    /// The provider's handle for fast reads, when it has one besides `ref`. Telegram: the remote file id, kept in the
    /// index and in snapshots (CLOUD_FORMAT §7.1). Never logged.
    public var readHandle: String?
    /// The provider's stable id for the stored bytes, when it has one. Telegram: the unique file id. Never logged.
    public var contentId: String?
    /// A handle for the provider's own preview of the object, when it made one (old plain Telegram libraries).
    public var previewHandle: String?

    public init(ref: ObjectRef, size: Int64, sha256: String?, date: Date, meta: ObjectMeta,
                readHandle: String? = nil, contentId: String? = nil, previewHandle: String? = nil) {
        self.ref = ref
        self.size = size
        self.sha256 = sha256
        self.date = date
        self.meta = meta
        self.readHandle = readHandle
        self.contentId = contentId
        self.previewHandle = previewHandle
    }
}

/// Where a restore scan continues. Opaque to the engine: Telegram keeps a message id, Drive a page token.
public struct ListCursor: Hashable, Codable, Sendable {
    public var value: String
    public init(_ value: String) { self.value = value }
}

public struct ObjectPage: Sendable {
    public var objects: [StoredObject]
    /// nil only when the provider says the listing is complete. A page can be empty and still have a next cursor: only
    /// nil lets a scan decide that something is gone.
    public var next: ListCursor?

    public init(objects: [StoredObject], next: ListCursor?) {
        self.objects = objects
        self.next = next
    }
}

/// What a provider says it holds for one object, right now.
public struct ObjectInfo: Equatable, Sendable {
    public var size: Int64
    /// SHA-256 (lowercase hex) when the provider reports one.
    public var sha256: String?

    public init(size: Int64, sha256: String?) {
        self.size = size
        self.sha256 = sha256
    }
}

public struct AccountSummary: Equatable, Sendable {
    public var displayName: String
    /// nil when the provider has no quota to show (Telegram).
    public var freeBytes: Int64?

    public init(displayName: String, freeBytes: Int64?) {
        self.displayName = displayName
        self.freeBytes = freeBytes
    }
}

/// The library header line as stored (CLOUD_FORMAT §1).
public struct LibraryHeaderRecord: Equatable, Sendable {
    public var lines: [String]
    public init(lines: [String]) { self.lines = lines }
}

/// The canonical errors (CONTRACTS.md §3). Retry logic and messages switch on these, never on provider codes.
public enum StorageError: Error, Equatable, Sendable {
    case authExpired
    case authRevoked
    case quotaExceeded
    /// Wait exactly this long: Telegram `FLOOD_WAIT_X`, Drive backoff or `Retry-After`.
    case rateLimited(retryAfterSeconds: Int)
    case networkUnavailable
    case transientServerError
    case integrityMismatch
    case notFound
    case cancelled
    /// The provider won't take this, and trying again won't change it (a frozen or restricted Telegram account).
    case refused
    /// No library is set up on this device. Never means an object is gone.
    case noLibrary
    /// The library can't be written to any more (Telegram: channel deleted, left, no rights). Stops the run.
    case libraryUnavailable

    /// The Telegram classification the backup job machine already uses, in canonical terms.
    public init(telegram kind: TelegramErrorKind) {
        switch kind {
        // Telegram's wait is exact; 0 would mean "back off", so a FLOOD_WAIT always waits at least a second.
        case .floodWait(let seconds): self = .rateLimited(retryAfterSeconds: max(1, seconds))
        case .transient: self = .transientServerError
        case .auth: self = .authExpired
        case .permanent: self = .refused
        }
    }

    /// Waiting and trying again can fix it without the user doing anything.
    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .networkUnavailable, .transientServerError: true
        case .authExpired, .authRevoked, .quotaExceeded, .integrityMismatch, .notFound, .cancelled, .refused, .noLibrary, .libraryUnavailable: false
        }
    }
}

public protocol StorageProvider: Actor {
    nonisolated var kind: StorageKind { get }
    nonisolated var limits: ProviderLimits { get }

    /// Creating a library and writing its header are part of each provider's setup, like sign-in: Telegram pins a
    /// message and sets the description (CLOUD_FORMAT §1), Drive writes `library.cg`. Reading is shared.
    func readHeader() async throws -> LibraryHeaderRecord?
    func title() async throws -> String

    func put(_ object: OutgoingObject, progress: @escaping @Sendable (Int64) -> Void) async throws -> StoredObject
    func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage
    func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data
    func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
    /// The refs still stored (Recently Deleted, Recover).
    func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef>
    /// Size (and checksum) of a fully stored object; nil when it is gone or not complete. Free Up Space checks every
    /// part with this right before deleting a phone copy (CLOUD_FORMAT §8). Throws when the provider can't say.
    func describe(_ ref: ObjectRef) async throws -> ObjectInfo?
    /// `describe` for many refs at once; a ref that is gone or incomplete is left out. Providers that can answer for
    /// many objects in a few calls do (Drive lists the folder: EDGE_CASES F8); the default asks one at a time.
    func describeAll(_ refs: [ObjectRef]) async throws -> [ObjectRef: ObjectInfo]
    /// Idempotent: deleting an object that is already gone succeeds.
    func delete(_ refs: [ObjectRef]) async throws

    func account() async throws -> AccountSummary
    /// The provider's clock, for Recently Deleted's 30 days (CLOUD_FORMAT §7.2). nil when it isn't known within
    /// `timeout` seconds: callers then never trust the device clock for a delete.
    func serverTime(timeout: TimeInterval) async -> Date?
    func signOut() async throws
    /// Removes the whole library, only at the user's request (Settings › Delete library, after they typed its name).
    /// Telegram deletes the channel for everyone; Drive moves the library folder to Drive's trash, which Google empties
    /// after 30 days (QUESTIONS Q14). Idempotent: a library that is already gone succeeds.
    func removeLibrary() async throws
}

extension StorageProvider {
    public func describeAll(_ refs: [ObjectRef]) async throws -> [ObjectRef: ObjectInfo] {
        var out: [ObjectRef: ObjectInfo] = [:]
        for ref in Set(refs) { if let info = try await describe(ref) { out[ref] = info } }
        return out
    }
}

/// The one rule for "this part is stored" (AGENTS.md 1), shared by every provider.
public enum StorageConfirmation {
    /// `requireChecksum`: both sides must have a SHA-256 and they must match (`ProviderLimits.requiresChecksum`).
    public static func confirms(_ stored: StoredObject, sent: OutgoingObject, requireChecksum: Bool = false) -> Bool {
        guard stored.size == sent.size, stored.size >= 0 else { return false }
        // A checksum both sides know must match; one side without it falls back to size (Telegram).
        if let mine = sent.sha256, let theirs = stored.sha256 {
            return mine.lowercased() == theirs.lowercased()
        }
        return !requireChecksum
    }
}

/// How long to wait before trying a storage call again, the same on every platform (provider-conformance.json).
public enum StorageRetry {
    /// The longest backoff Google suggests (`maximum_backoff` 32 or 64 s, Drive "limits" guide).
    public static let maxBackoff: Double = 64

    /// nil: don't retry on its own. A server-given wait is kept exactly, never shortened (AGENTS.md 3); a rate limit
    /// without one (Drive's 403/429 carry none) and other passing errors back off as `min(2^attempt + jitter, 64)` s.
    /// `jitter` is 0...1 s, chosen by the caller so tests stay exact.
    public static func delay(for error: StorageError, attempt: Int, jitter: Double) -> Double? {
        switch error {
        case .rateLimited(let wait) where wait > 0:
            return Double(wait)
        case .rateLimited, .networkUnavailable, .transientServerError:
            let exp = pow(2, Double(min(max(attempt, 0), 16)))
            return min(exp + min(max(jitter, 0), 1), maxBackoff)
        case .authExpired, .authRevoked, .quotaExceeded, .integrityMismatch, .notFound, .cancelled, .refused, .noLibrary, .libraryUnavailable:
            return nil
        }
    }
}

extension ObjectRef {
    /// A Telegram document message in the library channel (CLOUD_FORMAT §3).
    public static func telegram(_ messageId: Int64) -> ObjectRef { ObjectRef(provider: .telegram, id: String(messageId)) }

    /// The message id of a Telegram ref; nil for any other provider.
    public var telegramMessageId: Int64? { provider == .telegram ? Int64(id) : nil }
}

extension StorageError {
    /// The classification the backup job machine already uses, so existing FLOOD_WAIT and retry handling reads
    /// storage errors exactly like Telegram's.
    public var telegramKind: TelegramErrorKind {
        switch self {
        case .rateLimited(let seconds): .floodWait(seconds: seconds)
        case .networkUnavailable, .transientServerError, .integrityMismatch: .transient
        case .authExpired, .authRevoked: .auth
        case .quotaExceeded, .notFound, .cancelled, .refused, .noLibrary, .libraryUnavailable: .permanent
        }
    }
}

extension StorageError {
    /// Errors every file would hit, which stop the whole run (`RunStopCause`), like the Telegram ones do.
    public var runStopCause: RunStopCause? {
        switch self {
        case .authExpired, .authRevoked: .sessionEnded
        case .libraryUnavailable: .channelUnavailable
        // Not `noLibrary`: a provider pinned to a library says that after a switch, and the switch stops the run itself.
        // Stopping with "library unavailable" would show a problem with the new library that isn't there.
        // A full cloud stops every file, not just this one; nothing on the device is touched.
        case .quotaExceeded: .storageFull
        default: nil
        }
    }
}

extension StorageError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .authExpired: "You're signed out of your storage. Sign in again to keep backing up."
        case .authRevoked: "Lelvo no longer has access to your storage. Sign in again to keep backing up."
        case .quotaExceeded: "Your storage is full. Free up space there, and backup continues."
        case .rateLimited(let s) where s > 0: "Your storage asked Lelvo to slow down. It tries again in \(s) s."
        case .rateLimited: "Your storage asked Lelvo to slow down. It tries again shortly."
        case .networkUnavailable: "Not connected. Lelvo tries again when you're online."
        case .transientServerError: "Your storage didn't answer. Lelvo tries again shortly."
        case .integrityMismatch: "A file didn't arrive complete. It will be sent again."
        case .notFound: "That file is no longer in your library."
        case .cancelled: "Cancelled."
        case .refused: "Your storage refused this. Open it to see why."
        case .noLibrary: "No library is set up on this device."
        case .libraryUnavailable: "Lelvo can't add to your library any more. Open library settings to check it."
        }
    }
}

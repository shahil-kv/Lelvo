import Foundation
import SQLite3

public enum StoreError: Error, LocalizedError {
    case sqlite(String)
    public var errorDescription: String? {
        if case .sqlite(let m) = self { return "Database error: \(m)" }
        return nil
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Local database of every item the app knows about. SQLite with indexed lookup columns and the
/// full `MediaItem` stored as JSON, so the schema stays stable while the model evolves.
///
/// Writes go through one connection; reads from outside go through a second, read-only one. In WAL mode a reader sees
/// the last commit without waiting, so the timeline's reads no longer queue behind a backup's writes.
public final class LibraryStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    /// Prepared statements by SQL, per connection (preparing again on every call made `upsert` of 10k items prepare 10k times).
    private var statements: [String: OpaquePointer] = [:]
    private var readDB: OpaquePointer?
    private let readLock = NSLock()
    private var readStatements: [String: OpaquePointer] = [:]
    private let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()

    /// Posted (on an arbitrary thread) whenever items change.
    public static let didChange = Notification.Name("LibraryStoreDidChange")
    private static let changedIdsKey = "ids"

    /// The ids of the items a `didChange` notification is about, or nil when anything may have changed.
    /// Lets the timeline reload just those items instead of decoding the whole store during a backup.
    public static func changedIds(_ note: Notification) -> Set<String>? {
        note.userInfo?[changedIdsKey] as? Set<String>
    }

    /// Pass `nil` for an in-memory database (tests).
    public init(url: URL?) throws {
        let path = url?.path ?? ":memory:"
        if let url { try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw StoreError.sqlite("open failed")
        }
        // Wait for a moment instead of failing with "database is locked" when another connection is busy, e.g. the
        // last one to close still checkpointing the write-ahead log.
        sqlite3_busy_timeout(db, 5000)
        try exec("PRAGMA journal_mode=WAL;")
        // In WAL mode NORMAL skips the fsync on every commit (the backup commits after every part). A crash can lose the
        // last commits but never corrupts the database, and the channel is the source of truth for what was uploaded.
        try exec("PRAGMA synchronous=NORMAL;")
        try exec("""
        CREATE TABLE IF NOT EXISTS items (
            id TEXT PRIMARY KEY,
            local_id TEXT,
            sha256 TEXT NOT NULL,
            status TEXT NOT NULL,
            creation_date REAL,
            json BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_items_local ON items(local_id);
        CREATE INDEX IF NOT EXISTS idx_items_sha ON items(sha256);
        CREATE INDEX IF NOT EXISTS idx_items_status ON items(status);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS aliases (local_id TEXT PRIMARY KEY, item_id TEXT NOT NULL);
        """)
        try migrate()
        try normalizeItemIds()
        _ = try? deduplicateQueuedItems()
        // Keep SQLite's query-planner statistics fresh for `idx_items_date` and lookup indexes; a fast no-op
        // whenever statistics are already current.
        try? exec("PRAGMA optimize;")
        if let url {
            // A second connection to ":memory:" would be a different, empty database: tests read through the writer.
            guard sqlite3_open_v2(url.path, &readDB, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
                sqlite3_close(readDB)
                readDB = nil
                return
            }
            sqlite3_busy_timeout(readDB, 5000)
        }
    }

    /// Schema changes in order: entry `i` takes a database from `PRAGMA user_version` `i` to `i + 1`. Version 0 is a
    /// database from before versions were kept, which already has the tables created above.
    private static let migrations: [String] = [
        "", // 0 → 1: start counting.
        // 1 → 2: words Vision found in each photo, for on-device search (#14). `key` is the timeline entry id; `stamp`
        // says which version of the photo was read, so an edited photo is read again.
        "CREATE TABLE IF NOT EXISTS search (key TEXT PRIMARY KEY, stamp TEXT NOT NULL, words TEXT NOT NULL);",
        // 2 → 3: Vision's labels and quality score for Memories' themes and covers (#12); rows are read again.
        """
        ALTER TABLE search ADD COLUMN things TEXT NOT NULL DEFAULT '';
        ALTER TABLE search ADD COLUMN score REAL;
        ALTER TABLE search ADD COLUMN utility INTEGER NOT NULL DEFAULT 0;
        DELETE FROM search;
        """,
        // 3 → 4: Recently Deleted across devices (#20): notes read from the channel, notes waiting to be sent, and photos
        // that stay on this device but must not be backed up again.
        """
        CREATE TABLE IF NOT EXISTS trash_notes (message_id TEXT PRIMARY KEY, json TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS trash_outbox (item_id TEXT PRIMARY KEY, chat_id TEXT NOT NULL, op TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS no_backup (key TEXT PRIMARY KEY);
        """,
        // 4 → 5: favorites and albums across devices (#97): notes read from the channel, and changes waiting to be sent,
        // one row per item and key (`fav`, or `a:` and an album name) holding the latest value.
        """
        CREATE TABLE IF NOT EXISTS meta_notes (message_id TEXT PRIMARY KEY, json TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS meta_outbox (item_id TEXT NOT NULL, key TEXT NOT NULL, chat_id TEXT NOT NULL, value INTEGER NOT NULL,
                                                PRIMARY KEY (item_id, key));
        """,
        // 5 → 6: the favorite Apple Photos had last time it was checked, per item on this device (#99), to tell a change
        // made in Photos from one made on another device.
        "CREATE TABLE IF NOT EXISTS photos_favorite (item_id TEXT PRIMARY KEY, value INTEGER NOT NULL);",
        // 6 → 7: Google Takeout import progress on this device only. Never uploaded; a later zip must not restart items
        // already sent.
        """
        CREATE TABLE IF NOT EXISTS import_sources (id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL,
                                                   bookmark BLOB NOT NULL, size INTEGER NOT NULL, added_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS import_items (key TEXT PRIMARY KEY, json TEXT NOT NULL, status TEXT NOT NULL,
                                                 item_id TEXT, error TEXT, updated_at REAL NOT NULL);
        """,
        // 7 → 8: photos this device set aside because they can't be read (a file that is damaged, or gone from iCloud). Backing
        // up skips them until the photo changes, so Retry doesn't try the same unreadable file again and again. `modified` is
        // the photo's modification time in whole seconds when it was set aside (empty when unknown). Only adds a table.
        "CREATE TABLE IF NOT EXISTS ignored_assets (local_id TEXT PRIMARY KEY, reason TEXT NOT NULL, modified TEXT NOT NULL, ignored_at TEXT NOT NULL);",
        // 8 → 9: an index on the capture date, which the timeline sorts by and jump-to-date and the scrubber read. Android
        // has had one on `created_at` from the start. Only adds an index; the index rebuilds from the channel like all of it.
        "CREATE INDEX IF NOT EXISTS idx_items_date ON items(creation_date);",
        // 9 → 10: local-only 25-byte ThumbHash placeholders (zero cloud format change) and a composite status+date index
        // so status-filtered timeline reads avoid a temp sort at 50k–100k+ items.
        """
        CREATE TABLE IF NOT EXISTS thumbhashes (item_id TEXT PRIMARY KEY, hash BLOB NOT NULL);
        CREATE INDEX IF NOT EXISTS idx_items_status_date ON items(status, creation_date DESC);
        """,
        // 10 → 11: local-only on-device ML embeddings (Step 6 semantic search & Step 10 people/pets).
        // Keyed by (key, model_id) with dims so newer models can be swapped in without schema migrations
        // or mixing incompatible vector spaces. Never synced to Telegram; Locked Folder items are never stored.
        """
        CREATE TABLE IF NOT EXISTS search_embeddings (
            key TEXT NOT NULL,
            model_id TEXT NOT NULL,
            dims INTEGER NOT NULL,
            stamp TEXT NOT NULL,
            vector BLOB NOT NULL,
            PRIMARY KEY (key, model_id)
        );
        CREATE INDEX IF NOT EXISTS idx_search_embeddings_model ON search_embeddings(model_id);
        """,
    ]

    /// The database's schema version (`PRAGMA user_version`).
    public var schemaVersion: Int {
        (try? withStatement("PRAGMA user_version;") { sqlite3_step($0) == SQLITE_ROW ? Int(sqlite3_column_int64($0, 0)) : 0 }) ?? 0
    }

    private func migrate() throws {
        lock.lock(); defer { lock.unlock() }
        let current = schemaVersion
        guard current < Self.migrations.count else { return }
        try exec("BEGIN IMMEDIATE;")
        do {
            for version in current ..< Self.migrations.count {
                if !Self.migrations[version].isEmpty { try exec(Self.migrations[version]) }
            }
            try exec("PRAGMA user_version = \(Self.migrations.count);")
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    /// Older builds created uppercase item ids while captions store them lowercase, so every scan added an
    /// unlinked cloud copy and a full scan marked the phone's item "not found". Folds each uppercase item
    /// into its scanned twin (keeping the phone link and queue state), or renames it.
    private func normalizeItemIds() throws {
        lock.lock(); defer { lock.unlock() }
        let mixed = try withStatement("SELECT json FROM items WHERE id <> lower(id);", readItems)
        guard !mixed.isEmpty else { return }
        try exec("BEGIN IMMEDIATE;")
        do {
            for old in mixed {
                var item = old
                item.id = old.id.lowercased()
                if var twin = try writerItem(id: item.id) {
                    twin.localIdentifier = twin.localIdentifier ?? old.localIdentifier
                    twin.verifiedAt = twin.verifiedAt ?? old.verifiedAt
                    twin.favorite = twin.favorite ?? old.favorite
                    if twin.status != .backedUp, old.status == .queued || old.status == .uploading {
                        twin.status = old.status
                        twin.lastError = old.lastError
                    }
                    item = twin
                }
                try withStatement("DELETE FROM items WHERE id = ?;", bind: { bindText($0, 1, old.id) }) { _ = sqlite3_step($0) }
                try insert(item)
            }
            try exec("UPDATE aliases SET item_id = lower(item_id);")
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    deinit {
        // A connection with statements left open doesn't close.
        statements.values.forEach { sqlite3_finalize($0) }
        readStatements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(db)
        sqlite3_close(readDB)
    }

    /// Opens the database at `url`; if it is corrupt, moves it aside and starts fresh (the channel is the
    /// source of truth, so a rescan restores everything). Falls back to memory only if the disk is unusable.
    public static func openOrFallback(url: URL) -> LibraryStore {
        if let store = try? LibraryStore(url: url) { return store }
        let fm = FileManager.default
        let aside = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
        try? fm.moveItem(at: url, to: aside)
        for ext in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: url.path + ext)
            if fm.fileExists(atPath: sidecar.path) { try? fm.removeItem(at: sidecar) }
        }
        if let store = try? LibraryStore(url: url) { return store }
        if let store = try? LibraryStore(url: nil) { return store }
        fatalError("SQLite is unavailable")
    }

    /// Held for a batch so other writers can't commit between our `BEGIN` and `COMMIT`. Extensions in other files use this.
    func inWriteTransaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE;")
        do {
            try body()
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw StoreError.sqlite(msg)
        }
    }

    /// Runs `sql` on the writing connection. `cache: false` for SQL that varies (`IN` lists of any length).
    func withStatement<T>(_ sql: String, cache: Bool = true, bind: (OpaquePointer?) -> Void = { _ in },
                          _ body: (OpaquePointer?) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        return try Self.run(sql, on: db, cache: cache ? \.statements : nil, of: self, bind: bind, body)
    }

    /// Runs a read on the read-only connection (the writer when there is none, e.g. in memory). Reads that are part of a
    /// write (`update`, the id fix-up) stay on the writer, which sees its own uncommitted changes.
    func withReadStatement<T>(_ sql: String, cache: Bool = true, bind: (OpaquePointer?) -> Void = { _ in },
                              _ body: (OpaquePointer?) throws -> T) throws -> T {
        guard let readDB else { return try withStatement(sql, cache: cache, bind: bind, body) }
        readLock.lock(); defer { readLock.unlock() }
        return try Self.run(sql, on: readDB, cache: cache ? \.readStatements : nil, of: self, bind: bind, body)
    }

    /// The caller holds the connection's lock. A cached statement is taken out of the cache while it runs, so a nested
    /// use of the same SQL prepares its own instead of resetting this one.
    private static func run<T>(_ sql: String, on db: OpaquePointer?, cache: ReferenceWritableKeyPath<LibraryStore, [String: OpaquePointer]>?,
                               of store: LibraryStore, bind: (OpaquePointer?) -> Void, _ body: (OpaquePointer?) throws -> T) throws -> T {
        var stmt = cache.flatMap { store[keyPath: $0].removeValue(forKey: sql) }
        if stmt == nil {
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
        defer {
            if let cache, store[keyPath: cache][sql] == nil {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                store[keyPath: cache][sql] = stmt
            } else {
                sqlite3_finalize(stmt)
            }
        }
        bind(stmt)
        return try body(stmt)
    }

    func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let value { sqlite3_bind_text(stmt, idx, value, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, idx) }
    }

    private func readItems(_ stmt: OpaquePointer?) throws -> [MediaItem] {
        var result: [MediaItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let blob = sqlite3_column_blob(stmt, 0) else { continue }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0)))
            if let item = try? decoder.decode(MediaItem.self, from: data) { result.append(item) }
        }
        return result
    }

    // MARK: - Items

    public func upsert(_ item: MediaItem) throws {
        try upsert([item])
    }

    public func upsert(_ items: [MediaItem]) throws {
        guard !items.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE;")
        do {
            for item in items { try insert(item) }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
        notifyChanged(ids: Set(items.map(\.id)))
    }

    private func insert(_ item: MediaItem) throws {
        let json = try encoder.encode(item)
        try withStatement("INSERT OR REPLACE INTO items (id, local_id, sha256, status, creation_date, json) VALUES (?,?,?,?,?,?);", bind: { s in
            bindText(s, 1, item.id)
            bindText(s, 2, item.localIdentifier)
            bindText(s, 3, item.sha256)
            bindText(s, 4, item.status.rawValue)
            if let d = item.creationDate { sqlite3_bind_double(s, 5, d.timeIntervalSince1970) } else { sqlite3_bind_null(s, 5) }
            _ = json.withUnsafeBytes { sqlite3_bind_blob(s, 6, $0.baseAddress, Int32(json.count), SQLITE_TRANSIENT) }
        }) { s in
            guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
        }
    }

    /// Posted asynchronously: observers run on the main queue, and a synchronous post from a writer that
    /// still holds `lock` (e.g. inside `update`) deadlocks against any main-thread read.
    private func notifyChanged(ids: Set<String>?) {
        let info = ids.map { [Self.changedIdsKey: $0] }
        DispatchQueue.main.async { [weak self] in NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: info) }
    }

    /// Atomically reads, modifies and writes one item.
    @discardableResult
    public func update(id: String, _ change: (inout MediaItem) -> Void) throws -> MediaItem? {
        lock.lock(); defer { lock.unlock() }
        guard var item = try writerItem(id: id) else { return nil }
        change(&item)
        try upsert(item)
        return item
    }

    public func item(id: String) throws -> MediaItem? {
        try withReadStatement("SELECT json FROM items WHERE id = ? LIMIT 1;", bind: { bindText($0, 1, id) }, readItems).first
    }

    private func writerItem(id: String) throws -> MediaItem? {
        try withStatement("SELECT json FROM items WHERE id = ? LIMIT 1;", bind: { bindText($0, 1, id) }, readItems).first
    }

    /// Looks up by local identifier, including duplicate assets aliased to an item.
    public func item(localIdentifier: String) throws -> MediaItem? {
        if let direct = try withReadStatement("SELECT json FROM items WHERE local_id = ? LIMIT 1;", bind: { bindText($0, 1, localIdentifier) }, readItems).first {
            return direct
        }
        return try withReadStatement("SELECT items.json FROM aliases JOIN items ON items.id = aliases.item_id WHERE aliases.local_id = ? LIMIT 1;",
                                 bind: { bindText($0, 1, localIdentifier) }, readItems).first
    }

    /// Duplicate assets recorded by `addAlias`: (asset local identifier, item id).
    public func aliases() throws -> [(localIdentifier: String, itemId: String)] {
        try withReadStatement("SELECT local_id, item_id FROM aliases;") { s in
            var out: [(String, String)] = []
            while sqlite3_step(s) == SQLITE_ROW {
                if let a = sqlite3_column_text(s, 0), let b = sqlite3_column_text(s, 1) { out.append((String(cString: a), String(cString: b))) }
            }
            return out
        }
    }

    public func removeAlias(localIdentifier: String) throws {
        try withStatement("DELETE FROM aliases WHERE local_id = ?;", bind: { bindText($0, 1, localIdentifier) }) { _ = sqlite3_step($0) }
    }

    /// Records another asset with identical content so it is never hashed or uploaded again.
    public func addAlias(localIdentifier: String, itemId: String) throws {
        try withStatement("INSERT OR REPLACE INTO aliases (local_id, item_id) VALUES (?, ?);",
                          bind: { bindText($0, 1, localIdentifier); bindText($0, 2, itemId) }) { _ = sqlite3_step($0) }
    }

    /// The items with these ids that exist (in no particular order).
    public func items(ids: some Collection<String>) throws -> [MediaItem] {
        var result: [MediaItem] = []
        let all = Array(ids)
        // SQLite allows 999 bound parameters in older builds.
        for start in stride(from: 0, to: all.count, by: 500) {
            let batch = all[start..<min(start + 500, all.count)]
            let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
            result += try withReadStatement("SELECT json FROM items WHERE id IN (\(marks));", cache: false, bind: { s in
                for (i, id) in batch.enumerated() { bindText(s, Int32(i + 1), id) }
            }, readItems)
        }
        return result
    }

    /// Items matching any of `localIdentifiers` with `status`, using the `local_id` index instead of scanning the table.
    public func items(localIdentifiers: some Collection<String>, status: ItemStatus) throws -> [MediaItem] {
        var result: [MediaItem] = []
        let all = Array(localIdentifiers)
        for start in stride(from: 0, to: all.count, by: 500) {
            let batch = all[start..<min(start + 500, all.count)]
            let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
            result += try withReadStatement("SELECT json FROM items WHERE status = ? AND local_id IN (\(marks));", cache: false, bind: { s in
                bindText(s, 1, status.rawValue)
                for (i, id) in batch.enumerated() { bindText(s, Int32(i + 2), id) }
            }, readItems)
        }
        return result
    }

    public func items(sha256: String) throws -> [MediaItem] {
        try withReadStatement("SELECT json FROM items WHERE sha256 = ?;", bind: { bindText($0, 1, sha256) }, readItems)
    }

    public func items(status: ItemStatus) throws -> [MediaItem] {
        let blobs = try readBlobs("SELECT json FROM items WHERE status = ? ORDER BY creation_date DESC;", bind: { bindText($0, 1, status.rawValue) })
        return Self.decodeItems(blobs)
    }

    /// True if at least one item has `status`, without decoding any JSON blobs.
    public func hasItems(status: ItemStatus) throws -> Bool {
        try withReadStatement("SELECT 1 FROM items WHERE status = ? LIMIT 1;", bind: { bindText($0, 1, status.rawValue) }) { stmt in
            sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    public func allItems() throws -> [MediaItem] {
        let blobs = try readBlobs("SELECT json FROM items ORDER BY creation_date DESC;")
        return Self.decodeItems(blobs)
    }

    private func readBlobs(_ sql: String, bind: (OpaquePointer?) -> Void = { _ in }) throws -> [Data] {
        try withReadStatement(sql, bind: bind) { stmt in
            var out: [Data] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let blob = sqlite3_column_blob(stmt, 0) else { continue }
                out.append(Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0))))
            }
            return out
        }
    }

    private static func decodeItems(_ blobs: [Data]) -> [MediaItem] {
        guard blobs.count >= 2_000 else {
            let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
            return blobs.compactMap { try? d.decode(MediaItem.self, from: $0) }
        }
        // Decode large libraries (2k–100k+ items) across CPU cores outside `readLock`, preserving exact order.
        let workers = max(2, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let strideSize = (blobs.count + workers - 1) / workers
        let buckets = UnsafeMutablePointer<[MediaItem]>.allocate(capacity: workers)
        buckets.initialize(repeating: [], count: workers)
        defer { buckets.deinitialize(count: workers); buckets.deallocate() }
        DispatchQueue.concurrentPerform(iterations: workers) { w in
            let start = w * strideSize
            guard start < blobs.count else { return }
            let end = min(start + strideSize, blobs.count)
            let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
            var local: [MediaItem] = []
            local.reserveCapacity(end - start)
            for i in start..<end {
                if let item = try? d.decode(MediaItem.self, from: blobs[i]) { local.append(item) }
            }
            buckets[w] = local
        }
        var result: [MediaItem] = []
        result.reserveCapacity(blobs.count)
        for w in 0..<workers { result.append(contentsOf: buckets[w]) }
        return result
    }

    /// All item IDs without decoding any JSON blobs.
    public func allItemIds() throws -> Set<String> {
        try withReadStatement("SELECT id FROM items;") { stmt in
            var out = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let p = sqlite3_column_text(stmt, 0) { out.insert(String(cString: p)) }
            }
            return out
        }
    }

    /// True if at least one item has `cloudParts` stored, without decoding the library.
    public func hasAnyCloudParts() throws -> Bool {
        try withReadStatement(#"SELECT 1 FROM items WHERE CAST(json AS TEXT) LIKE '%"cloudParts"%' LIMIT 1;"#) { stmt in
            sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    /// True if at least one backed-up item has no local device photo id, without decoding any JSON blobs.
    public func hasCloudOnlyBackedUpItems() throws -> Bool {
        try withReadStatement("SELECT 1 FROM items WHERE local_id IS NULL AND status = ? LIMIT 1;",
                              bind: { bindText($0, 1, ItemStatus.backedUp.rawValue) }) { stmt in
            sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    /// Backed-up cloud-only items (`local_id IS NULL AND status = 'backedUp'`), avoiding a full-library decode.
    public func cloudOnlyBackedUpItems() throws -> [MediaItem] {
        let blobs = try readBlobs("SELECT json FROM items WHERE local_id IS NULL AND status = ? ORDER BY creation_date DESC;",
                                  bind: { bindText($0, 1, ItemStatus.backedUp.rawValue) })
        return Self.decodeItems(blobs)
    }

    // MARK: - Local ThumbHashes

    public func thumbHash(itemId: String) -> Data? {
        (try? withReadStatement("SELECT hash FROM thumbhashes WHERE item_id = ? LIMIT 1;", bind: { bindText($0, 1, itemId) }) { stmt -> Data? in
            guard sqlite3_step(stmt) == SQLITE_ROW, let blob = sqlite3_column_blob(stmt, 0) else { return nil }
            return Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0)))
        }) ?? nil
    }

    public func thumbHashIds() -> Set<String> {
        (try? withReadStatement("SELECT item_id FROM thumbhashes;") { stmt -> Set<String> in
            var out = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let p = sqlite3_column_text(stmt, 0) { out.insert(String(cString: p)) }
            }
            return out
        }) ?? []
    }

    public func allThumbHashes() -> [String: Data] {
        (try? withReadStatement("SELECT item_id, hash FROM thumbhashes;") { stmt -> [String: Data] in
            var out: [String: Data] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idPtr = sqlite3_column_text(stmt, 0), let blob = sqlite3_column_blob(stmt, 1) else { continue }
                out[String(cString: idPtr)] = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 1)))
            }
            return out
        }) ?? [:]
    }

    public func setThumbHash(_ hash: Data, for itemId: String) {
        guard !hash.isEmpty else { return }
        try? withStatement("INSERT OR REPLACE INTO thumbhashes (item_id, hash) VALUES (?, ?);", bind: { s in
            bindText(s, 1, itemId)
            _ = hash.withUnsafeBytes { ptr in
                sqlite3_bind_blob(s, 2, ptr.baseAddress, Int32(hash.count), SQLITE_TRANSIENT)
            }
        }) { _ = sqlite3_step($0) }
    }

    /// Items in the Locked Folder. SQLite skips every row whose JSON has no `"locked"` key, so a large library decodes
    /// a handful of rows instead of all of them. The decoded value decides, whatever the JSON spacing.
    public func lockedItems() throws -> [MediaItem] {
        try withReadStatement(#"SELECT json FROM items WHERE CAST(json AS TEXT) LIKE '%"locked"%';"#, readItems)
            .filter { $0.locked == true }
    }

    /// The device photo ids of the items with this status, nil for an item without one. No JSON is decoded.
    public func localIdentifiers(status: ItemStatus) throws -> [String?] {
        try withReadStatement("SELECT local_id FROM items WHERE status = ?;", bind: { bindText($0, 1, status.rawValue) }) { s in
            var out: [String?] = []
            while sqlite3_step(s) == SQLITE_ROW { out.append(sqlite3_column_text(s, 0).map { String(cString: $0) }) }
            return out
        }
    }

    /// How many items the index holds, without decoding them.
    public func itemCount() throws -> Int {
        try withReadStatement("SELECT COUNT(*) FROM items;") { s in sqlite3_step(s) == SQLITE_ROW ? Int(sqlite3_column_int64(s, 0)) : 0 }
    }

    /// All local identifiers the store knows, for fast scanning.
    public func knownLocalIdentifiers() throws -> Set<String> {
        try withReadStatement("SELECT local_id FROM items WHERE local_id IS NOT NULL UNION SELECT local_id FROM aliases;") { s in
            var set = Set<String>()
            while sqlite3_step(s) == SQLITE_ROW {
                if let c = sqlite3_column_text(s, 0) { set.insert(String(cString: c)) }
            }
            return set
        }
    }

    public func counts() throws -> [ItemStatus: Int] {
        try withReadStatement("SELECT status, COUNT(*) FROM items GROUP BY status;") { s in
            var result: [ItemStatus: Int] = [:]
            while sqlite3_step(s) == SQLITE_ROW {
                if let c = sqlite3_column_text(s, 0), let st = ItemStatus(rawValue: String(cString: c)) {
                    result[st] = Int(sqlite3_column_int64(s, 1))
                }
            }
            return result
        }
    }

    public func delete(id: String) throws {
        try inWriteTransaction {
            try deleteLocked(id: id)
        }
        notifyChanged(ids: [id])
    }

    private func deleteLocked(id: String) throws {
        for sql in ["DELETE FROM items WHERE id = ?;",
                    "DELETE FROM aliases WHERE item_id = ?;",
                    "DELETE FROM thumbhashes WHERE item_id = ?;"] {
            try withStatement(sql, bind: { bindText($0, 1, id) }) { s in
                guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
            }
        }
    }

    /// Deletes the item only if it is still queued. For cleanup that works from an earlier read: an upload may have
    /// started since, and its row must stay. Returns whether a row was deleted.
    @discardableResult
    public func deleteIfQueued(id: String) throws -> Bool {
        var deleted = false
        try inWriteTransaction {
            deleted = try withStatement("DELETE FROM items WHERE id = ? AND status = ?;", bind: {
                bindText($0, 1, id)
                bindText($0, 2, ItemStatus.queued.rawValue)
            }) { s in
                guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
                return sqlite3_changes(db) > 0
            }
            guard deleted else { return }
            for sql in ["DELETE FROM aliases WHERE item_id = ?;",
                        "DELETE FROM thumbhashes WHERE item_id = ?;"] {
                try withStatement(sql, bind: { bindText($0, 1, id) }) { s in
                    guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
                }
            }
        }
        if deleted { notifyChanged(ids: [id]) }
        return deleted
    }

    /// Removes duplicate `queued` rows that share a `local_id` (e.g. from concurrent manual enqueues). Keeps any
    /// row with cloud parts, prefers `chosen == true` or a stored hash, and drops stray unstarted `queued` rows
    /// whose `local_id` is already `backedUp` or `uploading`. Returns how many duplicate rows were removed.
    @discardableResult
    public func deduplicateQueuedItems() throws -> Int {
        let duplicateLocalIds: [String] = try withReadStatement("""
            SELECT DISTINCT q.local_id
            FROM items q
            WHERE q.status = 'queued' AND q.local_id IS NOT NULL
              AND EXISTS (SELECT 1 FROM items o WHERE o.local_id = q.local_id AND o.id != q.id);
            """) { s in
            var out: [String] = []
            while sqlite3_step(s) == SQLITE_ROW {
                if let c = sqlite3_column_text(s, 0) { out.append(String(cString: c)) }
            }
            return out
        }
        guard !duplicateLocalIds.isEmpty else { return 0 }

        var deletedIds = Set<String>()
        try inWriteTransaction {
            for localId in duplicateLocalIds {
                let rows = try withStatement("SELECT json FROM items WHERE local_id = ?;", bind: { bindText($0, 1, localId) }, readItems)
                let queued = rows.filter { $0.status == .queued }
                guard !queued.isEmpty else { continue }
                let hasActiveOrBackedUp = rows.contains { $0.status == .backedUp || $0.status == .uploading }
                let toDelete: [MediaItem]
                if hasActiveOrBackedUp {
                    toDelete = queued.filter { !$0.hasCloudParts && !$0.isImportInFlight }
                } else if queued.count > 1 {
                    let keep = queued.min { a, b in
                        if a.hasCloudParts != b.hasCloudParts { return a.hasCloudParts }
                        if (a.chosen == true) != (b.chosen == true) { return a.chosen == true }
                        if a.sha256.isEmpty != b.sha256.isEmpty { return !a.sha256.isEmpty }
                        return a.id < b.id
                    }
                    toDelete = queued.filter { $0.id != keep?.id && !$0.hasCloudParts && !$0.isImportInFlight }
                } else {
                    toDelete = []
                }
                for item in toDelete {
                    try deleteLocked(id: item.id)
                    deletedIds.insert(item.id)
                }
            }
        }
        if !deletedIds.isEmpty { notifyChanged(ids: deletedIds) }
        return deletedIds.count
    }

    public func deleteAll() throws {
        try inWriteTransaction {
            try exec("DELETE FROM items; DELETE FROM meta; DELETE FROM aliases; DELETE FROM search; DELETE FROM trash_notes; DELETE FROM trash_outbox; DELETE FROM no_backup; DELETE FROM meta_notes; DELETE FROM meta_outbox; DELETE FROM photos_favorite; DELETE FROM import_sources; DELETE FROM import_items; DELETE FROM ignored_assets; DELETE FROM thumbhashes;")
        }
        notifyChanged(ids: nil)
    }

    // MARK: - Recently Deleted across devices (#20)

    public func trashNotes() throws -> [TrashLog.Note] {
        try withReadStatement("SELECT json FROM trash_notes;") { s in
            var notes: [TrashLog.Note] = []
            while sqlite3_step(s) == SQLITE_ROW {
                if let c = sqlite3_column_text(s, 0), let note = try? JSONDecoder().decode(TrashLog.Note.self, from: Data(String(cString: c).utf8)) {
                    notes.append(note)
                }
            }
            return notes
        }
    }

    public func addTrashNote(_ note: TrashLog.Note) throws {
        let json = String(decoding: try JSONEncoder().encode(note), as: UTF8.self)
        try writeAll("INSERT OR REPLACE INTO trash_notes (message_id, json) VALUES (?, ?);", rows: [[note.storageKey, json]])
    }

    /// Changes an item's Recently Deleted state and queues its note in one transaction. Written apart, a scan between the
    /// two sees a change with no note waiting, and follows the channel: that undid the user's delete or recover.
    /// `libraryKey` nil: no note, for when notes aren't being sent. A change that didn't take queues nothing.
    @discardableResult
    public func changeTrashState(id: String, op: TrashLog.Op, libraryKey: String?, _ change: (inout MediaItem) -> Void) throws -> MediaItem? {
        lock.lock(); defer { lock.unlock() }
        guard var item = try writerItem(id: id) else { return nil }
        let wasTrashed = item.status == .trashed
        change(&item)
        let changed = wasTrashed != (item.status == .trashed)
        try exec("BEGIN IMMEDIATE;")
        do {
            try insert(item)
            if changed, let libraryKey {
                try withStatement("INSERT OR REPLACE INTO trash_outbox (item_id, chat_id, op) VALUES (?, ?, ?);", bind: { s in
                    bindText(s, 1, id)
                    bindText(s, 2, libraryKey)
                    bindText(s, 3, op.rawValue)
                }) { s in
                    guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
                }
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
        notifyChanged(ids: [id])
        return item
    }

    @discardableResult
    public func changeTrashState(id: String, op: TrashLog.Op, chatId: Int64?, _ change: (inout MediaItem) -> Void) throws -> MediaItem? {
        try changeTrashState(id: id, op: op, libraryKey: chatId.map(String.init), change)
    }

    /// Drops rows for changes no longer sent. Test builds queued `gone`; nothing would ever clear those, and they'd keep
    /// their items from being deleted and the sender waking up.
    public func dropRetiredTrashChanges() throws {
        try writeAll("DELETE FROM trash_outbox WHERE op = ?;", rows: [[TrashLog.Op.gone.rawValue]])
    }

    /// All or nothing, and a failed write is reported: a lost outbox row would quietly undo the user's delete.
    private func writeAll(_ sql: String, rows: [[String]]) throws {
        guard !rows.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE;")
        do {
            for row in rows {
                try Self.run(sql, on: db, cache: \.statements, of: self, bind: { s in
                    for (i, value) in row.enumerated() { bindText(s, Int32(i + 1), value) }
                }) { s in
                    guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
                }
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func removeTrashNotes(keys: some Collection<String>) throws {
        try writeAll("DELETE FROM trash_notes WHERE message_id = ?;", rows: keys.map { [$0] })
    }

    public func removeTrashNotes(messageIds: some Collection<Int64>) throws {
        try removeTrashNotes(keys: messageIds.map(String.init))
    }

    /// Queues a change to send. One row per item: only its latest change matters.
    public func queueTrashChange(_ op: TrashLog.Op, itemIds: some Collection<String>, libraryKey: String) throws {
        try writeAll("INSERT OR REPLACE INTO trash_outbox (item_id, chat_id, op) VALUES (?, ?, ?);",
                     rows: itemIds.map { [$0, libraryKey, op.rawValue] })
    }

    public func queueTrashChange(_ op: TrashLog.Op, itemIds: some Collection<String>, chatId: Int64) throws {
        try queueTrashChange(op, itemIds: itemIds, libraryKey: String(chatId))
    }

    /// Changes waiting to be sent to this library, by action. Each library has its own, so a switch can't send them to
    /// the wrong library.
    public func queuedTrashChanges(libraryKey: String) throws -> [TrashLog.Op: [String]] {
        try withReadStatement("SELECT item_id, op FROM trash_outbox WHERE chat_id = ? ORDER BY item_id;", bind: { bindText($0, 1, libraryKey) }) { s in
            var result: [TrashLog.Op: [String]] = [:]
            while sqlite3_step(s) == SQLITE_ROW {
                if let a = sqlite3_column_text(s, 0), let b = sqlite3_column_text(s, 1), let op = TrashLog.Op(rawValue: String(cString: b)) {
                    result[op, default: []].append(String(cString: a))
                }
            }
            return result
        }
    }

    public func queuedTrashChanges(chatId: Int64) throws -> [TrashLog.Op: [String]] {
        try queuedTrashChanges(libraryKey: String(chatId))
    }

    /// Clears sent changes. Only rows still holding `op`: the user may have changed their mind during the send.
    public func clearTrashChanges(_ op: TrashLog.Op, itemIds: some Collection<String>) throws {
        try writeAll("DELETE FROM trash_outbox WHERE item_id = ? AND op = ?;", rows: itemIds.map { [$0, op.rawValue] })
    }

    // MARK: - Favorites and albums across devices (#97)

    public func metaNotes() throws -> [MetaLog.Note] {
        try withReadStatement("SELECT json FROM meta_notes;") { s in
            var notes: [MetaLog.Note] = []
            while sqlite3_step(s) == SQLITE_ROW {
                if let c = sqlite3_column_text(s, 0), let note = try? JSONDecoder().decode(MetaLog.Note.self, from: Data(String(cString: c).utf8)) {
                    notes.append(note)
                }
            }
            return notes
        }
    }

    public func addMetaNote(_ note: MetaLog.Note) throws {
        let json = String(decoding: try JSONEncoder().encode(note), as: UTF8.self)
        try writeAll("INSERT OR REPLACE INTO meta_notes (message_id, json) VALUES (?, ?);", rows: [[note.storageKey, json]])
    }

    public func removeMetaNotes(keys: some Collection<String>) throws {
        try writeAll("DELETE FROM meta_notes WHERE message_id = ?;", rows: keys.map { [$0] })
    }

    public func removeMetaNotes(messageIds: some Collection<Int64>) throws {
        try removeMetaNotes(keys: messageIds.map(String.init))
    }

    /// Sets `key` to `value` on the items and queues the change in one transaction, as `changeTrashState` does: written
    /// apart, a scan in between would follow the library and undo the user's change. `libraryKey` nil: this device only.
    /// Returns the items that changed.
    @discardableResult
    public func changeMeta(ids: some Collection<String>, key: MetaLog.Key, value: Bool, libraryKey: String?) throws -> [MediaItem] {
        lock.lock(); defer { lock.unlock() }
        var changed: [MediaItem] = []
        try exec("BEGIN IMMEDIATE;")
        do {
            for id in ids {
                guard var item = try writerItem(id: id) else { continue }
                if MetaLog.apply([key: value], to: &item) {
                    try insert(item)
                    changed.append(item)
                }
                // Queued even when the index already agrees: another device may still have the old value.
                if let libraryKey {
                    try withStatement("INSERT OR REPLACE INTO meta_outbox (item_id, key, chat_id, value) VALUES (?, ?, ?, ?);", bind: { s in
                        bindText(s, 1, id)
                        bindText(s, 2, key.stored)
                        bindText(s, 3, libraryKey)
                        bindText(s, 4, value ? "1" : "0")
                    }) { s in
                        guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
                    }
                }
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
        if !changed.isEmpty || libraryKey != nil { notifyChanged(ids: Set(ids)) }
        return changed
    }

    @discardableResult
    public func changeMeta(ids: some Collection<String>, key: MetaLog.Key, value: Bool, chatId: Int64?) throws -> [MediaItem] {
        try changeMeta(ids: ids, key: key, value: value, libraryKey: chatId.map(String.init))
    }

    /// Puts waiting changes back after a library switch, before the items are back in the index: they're applied once a
    /// scan brings the items, and sent like any other.
    public func queueMetaChanges(_ changes: [String: [MetaLog.Key: Bool]], libraryKey: String) throws {
        let rows = changes.flatMap { id, keys in keys.map { [id, $0.key.stored, libraryKey, $0.value ? "1" : "0"] } }
        try writeAll("INSERT OR REPLACE INTO meta_outbox (item_id, key, chat_id, value) VALUES (?, ?, ?, ?);", rows: rows)
    }

    public func queueMetaChanges(_ changes: [String: [MetaLog.Key: Bool]], chatId: Int64) throws {
        try queueMetaChanges(changes, libraryKey: String(chatId))
    }

    /// Changes waiting to be sent to this library: item → key → value.
    public func queuedMetaChanges(libraryKey: String) throws -> [String: [MetaLog.Key: Bool]] {
        try withReadStatement("SELECT item_id, key, value FROM meta_outbox WHERE chat_id = ?;", bind: { bindText($0, 1, libraryKey) }) { s in
            var result: [String: [MetaLog.Key: Bool]] = [:]
            while sqlite3_step(s) == SQLITE_ROW {
                if let a = sqlite3_column_text(s, 0), let b = sqlite3_column_text(s, 1), let key = MetaLog.Key(stored: String(cString: b)) {
                    result[String(cString: a), default: [:]][key] = sqlite3_column_int64(s, 2) != 0
                }
            }
            return result
        }
    }

    public func queuedMetaChanges(chatId: Int64) throws -> [String: [MetaLog.Key: Bool]] {
        try queuedMetaChanges(libraryKey: String(chatId))
    }

    /// Clears a sent change. Only rows still holding `value`: the user may have changed their mind during the send.
    public func clearMetaChange(itemIds: some Collection<String>, key: MetaLog.Key, value: Bool) throws {
        try writeAll("DELETE FROM meta_outbox WHERE item_id = ? AND key = ? AND value = ?;",
                     rows: itemIds.map { [$0, key.stored, value ? "1" : "0"] })
    }

    // MARK: - Photos set aside as unreadable

    public struct IgnoredAsset: Equatable, Sendable {
        public let localIdentifier: String
        public let reason: String
        /// The photo's modification time (whole seconds since 1970) when it was set aside; nil when it wasn't known.
        public let modifiedAt: Int64?
        public let ignoredAt: Date
    }

    private static func seconds(_ date: Date?) -> String { date.map { String(Int64($0.timeIntervalSince1970)) } ?? "" }

    /// Sets a photo aside. Setting it aside again replaces the reason and the time.
    public func ignoreAsset(localIdentifier: String, reason: String, modifiedAt: Date?, at now: Date = Date()) throws {
        try writeAll("INSERT OR REPLACE INTO ignored_assets (local_id, reason, modified, ignored_at) VALUES (?, ?, ?, ?);",
                     rows: [[localIdentifier, reason, Self.seconds(modifiedAt), String(Int64(now.timeIntervalSince1970))]])
    }

    public func ignoredAssets() throws -> [IgnoredAsset] {
        try withReadStatement("SELECT local_id, reason, modified, ignored_at FROM ignored_assets ORDER BY ignored_at DESC;") { s in
            var result: [IgnoredAsset] = []
            while sqlite3_step(s) == SQLITE_ROW {
                guard let id = sqlite3_column_text(s, 0), let reason = sqlite3_column_text(s, 1) else { continue }
                let modified = sqlite3_column_text(s, 2).flatMap { Int64(String(cString: $0)) }
                let at = sqlite3_column_text(s, 3).flatMap { Int64(String(cString: $0)) } ?? 0
                result.append(IgnoredAsset(localIdentifier: String(cString: id), reason: String(cString: reason), modifiedAt: modified,
                                           ignoredAt: Date(timeIntervalSince1970: TimeInterval(at))))
            }
            return result
        }
    }

    /// How many photos are set aside, without reading them: the Backup tab asks on every refresh.
    public func ignoredAssetCount() throws -> Int {
        try withReadStatement("SELECT count(*) FROM ignored_assets;") { s in
            sqlite3_step(s) == SQLITE_ROW ? Int(sqlite3_column_int64(s, 0)) : 0
        }
    }

    /// Whether this photo is set aside and unchanged since. A photo that changed is not ignored: it is tried again.
    public func isIgnored(localIdentifier: String, modifiedAt: Date?) throws -> Bool {
        let now = Self.seconds(modifiedAt)
        return try withReadStatement("SELECT modified FROM ignored_assets WHERE local_id = ?;", bind: { bindText($0, 1, localIdentifier) }) { s in
            guard sqlite3_step(s) == SQLITE_ROW else { return false }
            let stored = sqlite3_column_text(s, 0).map { String(cString: $0) } ?? ""
            return stored == now
        }
    }

    /// The local ids among `items` whose photo is set aside and hasn't changed since (see `isIgnored`), from one read.
    public func ignoredAmong(_ items: [MediaItem]) throws -> Set<String> {
        let stored = try ignoredAssets()
        guard !stored.isEmpty else { return [] }
        let byId = Dictionary(stored.map { ($0.localIdentifier, $0.modifiedAt) }, uniquingKeysWith: { first, _ in first })
        var result = Set<String>()
        for item in items {
            guard let id = item.localIdentifier, let setAside = byId[id] else { continue }
            if setAside == item.assetModifiedAt.map({ Int64($0.timeIntervalSince1970) }) { result.insert(id) }
        }
        return result
    }

    public func unignoreAsset(localIdentifier: String) throws {
        try writeAll("DELETE FROM ignored_assets WHERE local_id = ?;", rows: [[localIdentifier]])
    }

    public func unignoreAllAssets() throws {
        try withStatement("DELETE FROM ignored_assets;") { _ = sqlite3_step($0) }
    }

    // MARK: - Favorites in Apple Photos (#99)

    /// The favorite Photos had last time it was checked: item id → value.
    public func photosFavorites() throws -> [String: Bool] {
        try withReadStatement("SELECT item_id, value FROM photos_favorite;") { s in
            var result: [String: Bool] = [:]
            while sqlite3_step(s) == SQLITE_ROW {
                if let c = sqlite3_column_text(s, 0) { result[String(cString: c)] = sqlite3_column_int64(s, 1) != 0 }
            }
            return result
        }
    }

    /// Remembers what Photos has now (nil forgets the item).
    public func setPhotosFavorites(_ values: [String: Bool?]) throws {
        guard !values.isEmpty else { return }
        try inWriteTransaction {
            for (id, value) in values {
                if let value {
                    try withStatement("INSERT OR REPLACE INTO photos_favorite (item_id, value) VALUES (?, ?);", bind: { s in
                        bindText(s, 1, id)
                        bindText(s, 2, value ? "1" : "0")
                    }) { s in
                        guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
                    }
                } else {
                    try withStatement("DELETE FROM photos_favorite WHERE item_id = ?;", bind: { bindText($0, 1, id) }) { s in
                        guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
                    }
                }
            }
        }
    }

    private static func offBackupKey(sha256: String, editHash: String?) -> String {
        "h:" + sha256 + (editHash.map { "|" + $0 } ?? "")
    }

    /// Removes an item whose cloud copy is gone. A photo still on this device stays there, shows as on the phone only and
    /// isn't uploaded again by itself (nor is another copy of it). "Back up" on it undoes that.
    public func forgetDeletedItem(_ item: MediaItem) throws {
        try inWriteTransaction {
            var keys = Set<String>()
            if let id = item.localIdentifier { keys.insert("l:" + id) }
            if !item.sha256.isEmpty { keys.insert(Self.offBackupKey(sha256: item.sha256, editHash: item.roleHashes?["e"])) }
            let aliased: [String] = try withStatement("SELECT local_id FROM aliases WHERE item_id = ?;", bind: { bindText($0, 1, item.id) }) { s in
                var ids: [String] = []
                while sqlite3_step(s) == SQLITE_ROW {
                    if let c = sqlite3_column_text(s, 0) { ids.append(String(cString: c)) }
                }
                return ids
            }
            keys.formUnion(aliased.map { "l:" + $0 })
            for key in keys {
                try withStatement("INSERT OR REPLACE INTO no_backup (key) VALUES (?);", bind: { bindText($0, 1, key) }) { s in
                    guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
                }
            }
            try deleteLocked(id: item.id)
        }
        notifyChanged(ids: [item.id])
    }

    public func keepOffBackup(localIdentifier: String) throws {
        try writeAll("INSERT OR REPLACE INTO no_backup (key) VALUES (?);", rows: [["l:" + localIdentifier]])
    }

    public func allowBackup(localIdentifier: String) throws {
        try writeAll("DELETE FROM no_backup WHERE key = ?;", rows: [["l:" + localIdentifier]])
    }

    /// Assets that automatic backup must leave alone.
    public func offBackupLocalIdentifiers() throws -> Set<String> {
        try withReadStatement("SELECT key FROM no_backup WHERE key LIKE 'l:%';") { s in
            var set = Set<String>()
            while sqlite3_step(s) == SQLITE_ROW {
                if let c = sqlite3_column_text(s, 0) { set.insert(String(String(cString: c).dropFirst(2))) }
            }
            return set
        }
    }

    /// Everything `no_backup` holds. `deleteAll` clears it, and only this device knows it, so it's kept with its library.
    public func offBackupKeys() throws -> [String] {
        try withReadStatement("SELECT key FROM no_backup;") { s in
            var keys: [String] = []
            while sqlite3_step(s) == SQLITE_ROW {
                if let c = sqlite3_column_text(s, 0) { keys.append(String(cString: c)) }
            }
            return keys
        }
    }

    public func restoreOffBackupKeys(_ keys: [String]) throws {
        try writeAll("INSERT OR REPLACE INTO no_backup (key) VALUES (?);", rows: keys.map { [$0] })
    }

    /// Whether this content was deleted from the cloud and must not be uploaded again by itself. The same original with
    /// a different edit is a different photo, as in `Deduplicator.isSamePhoto`.
    public func isOffBackup(sha256: String, editHash: String? = nil) throws -> Bool {
        let exact = Self.offBackupKey(sha256: sha256, editHash: editHash)
        if editHash != nil {
            return try withReadStatement("SELECT 1 FROM no_backup WHERE key = ?;", bind: { bindText($0, 1, exact) }) { sqlite3_step($0) == SQLITE_ROW }
        }
        return try withReadStatement("SELECT 1 FROM no_backup WHERE key = ? OR key LIKE ?;", bind: {
            bindText($0, 1, exact)
            bindText($0, 2, exact + "|%")
        }) { sqlite3_step($0) == SQLITE_ROW }
    }

    // MARK: - Search (#14)

    /// Which version of each entry the search index has read.
    public func searchStamps() throws -> [String: String] {
        try withReadStatement("SELECT key, stamp FROM search;") { s in
            var out: [String: String] = [:]
            while sqlite3_step(s) == SQLITE_ROW {
                if let k = sqlite3_column_text(s, 0), let v = sqlite3_column_text(s, 1) { out[String(cString: k)] = String(cString: v) }
            }
            return out
        }
    }

    /// Every entry's indexed words.
    public func searchWords() throws -> [String: String] {
        try withReadStatement("SELECT key, words FROM search WHERE words <> '';") { s in
            var out: [String: String] = [:]
            while sqlite3_step(s) == SQLITE_ROW {
                if let k = sqlite3_column_text(s, 0), let v = sqlite3_column_text(s, 1) { out[String(cString: k)] = String(cString: v) }
            }
            return out
        }
    }

    /// What Vision found per entry for Memories: its labels, aesthetics score and whether it's a screenshot or document.
    public struct PhotoFacts: Equatable, Sendable {
        public let things: [String]
        public let score: Double?
        public let utility: Bool

        public init(things: [String], score: Double?, utility: Bool) {
            self.things = things
            self.score = score
            self.utility = utility
        }
    }

    public func photoFacts() throws -> [String: PhotoFacts] {
        try withReadStatement("SELECT key, things, score, utility FROM search WHERE things <> '' OR score IS NOT NULL OR utility <> 0;") { s in
            var out: [String: PhotoFacts] = [:]
            while sqlite3_step(s) == SQLITE_ROW {
                guard let k = sqlite3_column_text(s, 0) else { continue }
                let things = sqlite3_column_text(s, 1).map { String(cString: $0).split(separator: " ").map(String.init) } ?? []
                let score = sqlite3_column_type(s, 2) == SQLITE_NULL ? nil : sqlite3_column_double(s, 2)
                out[String(cString: k)] = PhotoFacts(things: things, score: score, utility: sqlite3_column_int(s, 3) != 0)
            }
            return out
        }
    }

    public func setSearch(key: String, stamp: String, words: String, things: [String] = [], score: Double? = nil, utility: Bool = false) throws {
        try withStatement("INSERT OR REPLACE INTO search (key, stamp, words, things, score, utility) VALUES (?, ?, ?, ?, ?, ?);", bind: { s in
            bindText(s, 1, key); bindText(s, 2, stamp); bindText(s, 3, words); bindText(s, 4, things.joined(separator: " "))
            if let score { sqlite3_bind_double(s, 5, score) } else { sqlite3_bind_null(s, 5) }
            sqlite3_bind_int(s, 6, utility ? 1 : 0)
        }) { s in
            guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
        }
    }

    public func deleteSearch(keys: some Collection<String>) throws {
        for key in keys {
            try withStatement("DELETE FROM search WHERE key = ?;", bind: { bindText($0, 1, key) }) { _ = sqlite3_step($0) }
            try withStatement("DELETE FROM search_embeddings WHERE key = ?;", bind: { bindText($0, 1, key) }) { _ = sqlite3_step($0) }
        }
    }

    // MARK: - On-device ML Embeddings (Model-Swappable, Local Only)

    public struct StoredEmbedding: Equatable, Sendable {
        public let key: String
        public let modelId: String
        public let dims: Int
        public let stamp: String
        public let vector: Data

        public init(key: String, modelId: String, dims: Int, stamp: String, vector: Data) {
            self.key = key
            self.modelId = modelId
            self.dims = dims
            self.stamp = stamp
            self.vector = vector
        }
    }

    public func embeddingStamps(modelId: String) throws -> [String: String] {
        try withReadStatement("SELECT key, stamp FROM search_embeddings WHERE model_id = ?;", bind: { bindText($0, 1, modelId) }) { s in
            var out: [String: String] = [:]
            while sqlite3_step(s) == SQLITE_ROW {
                if let k = sqlite3_column_text(s, 0), let v = sqlite3_column_text(s, 1) {
                    out[String(cString: k)] = String(cString: v)
                }
            }
            return out
        }
    }

    public func embeddings(modelId: String) throws -> [StoredEmbedding] {
        try withReadStatement("SELECT key, dims, stamp, vector FROM search_embeddings WHERE model_id = ?;", bind: { bindText($0, 1, modelId) }) { s in
            var out: [StoredEmbedding] = []
            while sqlite3_step(s) == SQLITE_ROW {
                guard let k = sqlite3_column_text(s, 0),
                      let st = sqlite3_column_text(s, 2),
                      let blob = sqlite3_column_blob(s, 3) else { continue }
                let dims = Int(sqlite3_column_int(s, 1))
                let byteCount = Int(sqlite3_column_bytes(s, 3))
                let data = Data(bytes: blob, count: byteCount)
                out.append(StoredEmbedding(key: String(cString: k), modelId: modelId, dims: dims, stamp: String(cString: st), vector: data))
            }
            return out
        }
    }

    public func setEmbedding(key: String, modelId: String, dims: Int, stamp: String, vector: Data) throws {
        try withStatement(
            "INSERT OR REPLACE INTO search_embeddings (key, model_id, dims, stamp, vector) VALUES (?, ?, ?, ?, ?);",
            bind: { s in
                bindText(s, 1, key)
                bindText(s, 2, modelId)
                sqlite3_bind_int(s, 3, Int32(dims))
                bindText(s, 4, stamp)
                vector.withUnsafeBytes { raw in
                    _ = sqlite3_bind_blob(s, 5, raw.baseAddress, Int32(vector.count), SQLITE_TRANSIENT)
                }
            }
        ) { s in
            guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
        }
    }

    public func deleteEmbeddings(keys: some Collection<String>) throws {
        for key in keys {
            try withStatement("DELETE FROM search_embeddings WHERE key = ?;", bind: { bindText($0, 1, key) }) { _ = sqlite3_step($0) }
        }
    }

    public func deleteEmbeddings(modelId: String) throws {
        try withStatement("DELETE FROM search_embeddings WHERE model_id = ?;", bind: { bindText($0, 1, modelId) }) { _ = sqlite3_step($0) }
    }

    public func pruneEmbeddings(keepingModelIds active: Set<String>) throws {
        let existing = try withReadStatement("SELECT DISTINCT model_id FROM search_embeddings;") { s -> [String] in
            var ids: [String] = []
            while sqlite3_step(s) == SQLITE_ROW {
                if let m = sqlite3_column_text(s, 0) { ids.append(String(cString: m)) }
            }
            return ids
        }
        for id in existing where !active.contains(id) {
            try deleteEmbeddings(modelId: id)
        }
    }

    // MARK: - Meta

    public func meta(_ key: String) -> String? {
        try? withReadStatement("SELECT value FROM meta WHERE key = ?;", bind: { bindText($0, 1, key) }) { s in
            sqlite3_step(s) == SQLITE_ROW ? sqlite3_column_text(s, 0).map { String(cString: $0) } : nil
        }
    }

    public func setMeta(_ key: String, _ value: String?) {
        if let value {
            _ = try? withStatement("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?);", bind: { bindText($0, 1, key); bindText($0, 2, value) }) { sqlite3_step($0) }
        } else {
            _ = try? withStatement("DELETE FROM meta WHERE key = ?;", bind: { bindText($0, 1, key) }) { sqlite3_step($0) }
        }
    }
}

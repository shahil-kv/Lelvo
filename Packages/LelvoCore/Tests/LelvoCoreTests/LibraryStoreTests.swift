import Foundation
import SQLite3
import Testing
import LelvoCore

@Suite struct LibraryStoreTests {
    func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString).sqlite")
    }

    func remove(_ url: URL) {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    func item(_ n: Int, status: ItemStatus = .backedUp) -> MediaItem {
        MediaItem(localIdentifier: "L\(n)", sha256: "h\(n)", filename: "IMG_\(n).HEIC", kind: .photo,
                  creationDate: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + n)), fileSize: Int64(n), status: status)
    }

    /// A database made before schema versions were kept opens with its items and is marked current.
    @Test func migratesAnUnversionedDatabase() throws {
        let url = tempURL()
        defer { remove(url) }
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE items (id TEXT PRIMARY KEY, local_id TEXT, sha256 TEXT NOT NULL, status TEXT NOT NULL, creation_date REAL, json BLOB NOT NULL);
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE aliases (local_id TEXT PRIMARY KEY, item_id TEXT NOT NULL);
        INSERT INTO meta VALUES ('k', 'v');
        """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let store = try LibraryStore(url: url)
        #expect(store.schemaVersion >= 1)
        #expect(store.meta("k") == "v")
        try store.upsert(item(2))
        #expect(try store.allItems().map(\.filename) == ["IMG_2.HEIC"])
        let version = store.schemaVersion
        let reopened = try LibraryStore(url: url)
        #expect(reopened.schemaVersion == version)
        #expect(reopened.meta("k") == "v")
    }

    /// The light reads the screens use on a large library agree with decoding every item.
    @Test func lightReadsMatchFullReads() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        var items = (0..<300).map { item($0) }
        for n in [3, 50, 299] { items[n].locked = true }
        items[50].status = .trashed
        items[7].locked = false
        items[8].localIdentifier = nil
        try store.upsert(items)
        #expect(Set(try store.lockedItems().map(\.id)) == Set(try store.allItems().filter { $0.locked == true }.map(\.id)))
        #expect(try store.lockedItems().count == 3)
        #expect(try store.itemCount() == 300)
        let ids = try store.localIdentifiers(status: .backedUp)
        #expect(ids.count == 299)
        #expect(ids.filter { $0 == nil }.count == 1)
        #expect(Set(ids.compactMap { $0 }) == Set(try store.items(status: .backedUp).compactMap(\.localIdentifier)))
    }

    /// Reads go through the second connection and must see every committed write at once, through cached statements.
    @Test func readsSeeWritesAtOnce() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        let items = (0..<2000).map { item($0) }
        try store.upsert(items)
        #expect(try store.counts() == [.backedUp: 2000])
        for n in 0..<50 {
            _ = try store.update(id: items[n].id) { $0.status = .failed }
            #expect(try store.item(id: items[n].id)?.status == .failed)
        }
        #expect(try store.items(status: .failed).count == 50)
        #expect(try store.item(localIdentifier: "L7")?.status == .failed)
        #expect(try store.items(ids: items[0..<1200].map(\.id)).count == 1200)
        try store.delete(id: items[0].id)
        #expect(try store.item(id: items[0].id) == nil)
        store.setMeta("token", "abc")
        #expect(store.meta("token") == "abc")
        #expect(try store.knownLocalIdentifiers().count == 1999)
    }

    /// Reading from other threads while a large write runs neither fails nor sees a half-written batch.
    @Test func readsDuringALongWriteSeeWholeCommits() async throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        let batch = (0..<5000).map { item($0) }
        async let write: Void = Task.detached { try store.upsert(batch) }.value
        var seen = Set<Int>()
        for _ in 0..<20 {
            let n = try await Task.detached { try store.counts()[.backedUp] ?? 0 }.value
            seen.insert(n)
        }
        try await write
        #expect(seen.isSubset(of: [0, 5000]))
        #expect(try store.counts()[.backedUp] == 5000)
    }

    /// The real upgrade: a database at schema 7 (before the ignore list) with items, notes and settings in it opens in the
    /// new version, keeps every row, and gains only the new table.
    @Test func aVersion7DatabaseUpgradesToTheIgnoreListWithoutLosingAnything() throws {
        let url = tempURL()
        defer { remove(url) }
        do {
            let store = try LibraryStore(url: url)
            try store.upsert([item(1), item(2, status: .queued), item(3, status: .failed)])
            store.setMeta("k", "v")
            try store.setPhotosFavorites(["x": true])
        }
        // Make it look like the build before: no ignored_assets table, schema marked 7.
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "DROP TABLE ignored_assets; PRAGMA user_version = 7;", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let upgraded = try LibraryStore(url: url)
        #expect(upgraded.schemaVersion == 11)
        #expect(try upgraded.allItems().map(\.filename).sorted() == ["IMG_1.HEIC", "IMG_2.HEIC", "IMG_3.HEIC"])
        #expect(upgraded.meta("k") == "v")
        #expect(try upgraded.photosFavorites() == ["x": true])
        #expect(try upgraded.ignoredAssets().isEmpty)
        try upgraded.ignoreAsset(localIdentifier: "L3", reason: "Can't be read", modifiedAt: Date(timeIntervalSince1970: 1_700_000_000))
        // And it keeps working after another open.
        let reopened = try LibraryStore(url: url)
        #expect(reopened.schemaVersion == 11)
        #expect(try reopened.ignoredAssets().map(\.localIdentifier) == ["L3"])
    }

    @Test func aVersion8DatabaseGainsTheDateIndexAndKeepsItsItems() throws {
        let url = tempURL()
        defer { remove(url) }
        do {
            let store = try LibraryStore(url: url)
            try store.upsert([item(1), item(2)])
        }
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "DROP INDEX idx_items_date; PRAGMA user_version = 8;", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let upgraded = try LibraryStore(url: url)
        #expect(upgraded.schemaVersion == 11)
        #expect(try upgraded.allItems().count == 2)
        var check: OpaquePointer?
        #expect(sqlite3_open(url.path, &check) == SQLITE_OK)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(check, "SELECT count(*) FROM sqlite_master WHERE type='index' AND name='idx_items_date';", -1, &stmt, nil)
        #expect(sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0) == 1)
        sqlite3_finalize(stmt)
        sqlite3_close(check)
    }

    @Test func ignoredAssetCountMatchesTheSetAsidePhotos() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        #expect(try store.ignoredAssetCount() == 0)
        try store.ignoreAsset(localIdentifier: "A", reason: "Can't be read", modifiedAt: nil)
        try store.ignoreAsset(localIdentifier: "B", reason: "Can't be read", modifiedAt: nil)
        #expect(try store.ignoredAssetCount() == 2)
        #expect(try store.ignoredAssets().count == 2)
    }

    @Test func ignoredAmongFindsOnlyUnchangedSetAsidePhotos() throws {
        let store = try LibraryStore(url: nil)
        var a = item(1, status: .failed), b = item(2, status: .failed), c = item(3, status: .failed)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        a.assetModifiedAt = stamp; b.assetModifiedAt = stamp; c.assetModifiedAt = stamp
        try store.ignoreAsset(localIdentifier: "L1", reason: "r", modifiedAt: stamp)
        try store.ignoreAsset(localIdentifier: "L2", reason: "r", modifiedAt: stamp)
        b.assetModifiedAt = stamp.addingTimeInterval(120)   // edited since it was set aside
        #expect(try store.ignoredAmong([a, b, c]) == ["L1"])
        #expect(try store.ignoredAmong([]).isEmpty)
        #expect(try LibraryStore(url: nil).ignoredAmong([a]).isEmpty, "empty list: nothing to find")
    }

    @Test func aPhotoSetAsideStaysIgnoredUntilItChanges() throws {
        let store = try LibraryStore(url: nil)
        let before = Date(timeIntervalSince1970: 1_700_000_000)
        try store.ignoreAsset(localIdentifier: "L1", reason: "File is damaged", modifiedAt: before)
        #expect(try store.isIgnored(localIdentifier: "L1", modifiedAt: before))
        #expect(try !store.isIgnored(localIdentifier: "L1", modifiedAt: before.addingTimeInterval(60)), "edited since: tried again")
        #expect(try !store.isIgnored(localIdentifier: "L2", modifiedAt: before), "never set aside")
        let listed = try #require(try store.ignoredAssets().first)
        #expect(listed.reason == "File is damaged" && listed.modifiedAt == 1_700_000_000)
        // Setting it aside again replaces, never duplicates.
        try store.ignoreAsset(localIdentifier: "L1", reason: "Gone from iCloud", modifiedAt: nil)
        #expect(try store.ignoredAssets().count == 1)
        #expect(try store.isIgnored(localIdentifier: "L1", modifiedAt: nil))
        try store.unignoreAsset(localIdentifier: "L1")
        #expect(try store.ignoredAssets().isEmpty)
        try store.ignoreAsset(localIdentifier: "A", reason: "r", modifiedAt: nil)
        try store.ignoreAsset(localIdentifier: "B", reason: "r", modifiedAt: nil)
        try store.unignoreAllAssets()
        #expect(try store.ignoredAssets().isEmpty)
    }

    @Test func searchWordsAreStoredAndMigrated() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        #expect(store.schemaVersion == 11)
        try store.setSearch(key: "A", stamp: "1", words: "beach sunset", things: ["beach", "sunset_sunrise"], score: 0.4)
        try store.setSearch(key: "C", stamp: "1", words: "receipt", utility: true)
        #expect(try store.photoFacts()["A"] == .init(things: ["beach", "sunset_sunrise"], score: 0.4, utility: false))
        #expect(try store.photoFacts()["C"]?.utility == true)
        try store.deleteSearch(keys: ["C"])
        try store.setSearch(key: "B", stamp: "2", words: "")
        #expect(try store.searchStamps() == ["A": "1", "B": "2"])
        #expect(try store.searchWords() == ["A": "beach sunset"])
        try store.deleteSearch(keys: ["A"])
        #expect(try store.searchWords().isEmpty)
        try store.deleteAll()
        #expect(try store.searchStamps().isEmpty)
    }

    /// Cleanup from an earlier read must not remove an upload that started since.
    @Test func deleteIfQueuedLeavesStartedUploads() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        let queued = item(1, status: .queued), started = item(2, status: .queued)
        try store.upsert([queued, started])
        _ = try store.update(id: started.id) { $0.status = .uploading }
        #expect(try store.deleteIfQueued(id: queued.id))
        #expect(try !store.deleteIfQueued(id: started.id))
        #expect(try store.item(id: queued.id) == nil)
        #expect(try store.item(id: started.id)?.status == .uploading)
    }

    /// A favorite or album change lands on the item and in the outbox together, and only matching rows are cleared.
    @Test func metaChangesAreQueuedWithTheItem() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        let a = item(1), b = item(2)
        try store.upsert([a, b])
        let changed = try store.changeMeta(ids: [a.id, b.id], key: .album("Goa Trip"), value: true, chatId: 7)
        #expect(changed.count == 2)
        #expect(try store.item(id: a.id)?.albums == ["Goa Trip"])
        try store.changeMeta(ids: [a.id], key: .favorite, value: true, chatId: 7)
        var queued = try store.queuedMetaChanges(chatId: 7)
        #expect(queued[a.id] == [.album("Goa Trip"): true, .favorite: true])
        #expect(try store.queuedMetaChanges(chatId: 8).isEmpty, "Each library keeps its own")
        // Changed back during a send: the row now holds false, so clearing the sent true leaves it.
        try store.changeMeta(ids: [a.id], key: .favorite, value: false, chatId: 7)
        try store.clearMetaChange(itemIds: [a.id], key: .favorite, value: true)
        queued = try store.queuedMetaChanges(chatId: 7)
        #expect(queued[a.id]?[.favorite] == false)
        try store.clearMetaChange(itemIds: [a.id, b.id], key: .album("Goa Trip"), value: true)
        #expect(try store.queuedMetaChanges(chatId: 7)[b.id] == nil)
        // Put back after a library switch, before the items are in the index again.
        try store.queueMetaChanges(["later": [.album("Goa Trip"): true, .favorite: false]], chatId: 7)
        #expect(try store.queuedMetaChanges(chatId: 7)["later"] == [.album("Goa Trip"): true, .favorite: false])
        // No library: this device only, nothing queued.
        try store.changeMeta(ids: [b.id], key: .favorite, value: true, chatId: nil)
        #expect(try store.item(id: b.id)?.favorite == true)
        #expect(try store.queuedMetaChanges(chatId: 7)[b.id] == nil)
        // Locked Folder (#129): lock/unlock use the same outbox key path.
        try store.changeMeta(ids: [a.id], key: .locked, value: true, chatId: 7)
        #expect(try store.item(id: a.id)?.locked == true)
        #expect(try store.queuedMetaChanges(chatId: 7)[a.id]?[.locked] == true)
        try store.changeMeta(ids: [a.id], key: .locked, value: false, chatId: 7)
        #expect(try store.item(id: a.id)?.locked == false)
    }

    @Test func metaNotesAreKept() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        let note = MetaLog.Note(messageId: 42, date: Date(timeIntervalSince1970: 1000), op: .albumAdd, ids: ["a"], album: "Goa Trip")
        try store.addMetaNote(note)
        #expect(try store.metaNotes() == [note])
        try store.removeMetaNotes(messageIds: [42])
        #expect(try store.metaNotes().isEmpty)
    }

    @Test func photosFavoritesAreRememberedAndForgotten() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        try store.setPhotosFavorites(["a": true, "b": false])
        #expect(try store.photosFavorites() == ["a": true, "b": false])
        try store.setPhotosFavorites(["a": false, "b": nil])
        #expect(try store.photosFavorites() == ["a": false])
        try store.deleteAll()
        #expect(try store.photosFavorites().isEmpty, "A library switch starts over")
    }

    @Test func hasItemsAndThumbHashIds() throws {
        let url = tempURL()
        defer { remove(url) }
        let store = try LibraryStore(url: url)
        #expect(try !store.hasItems(status: .backedUp))
        let item = MediaItem(id: "i1", localIdentifier: "l1", sha256: "h1", filename: "a.jpg", kind: .photo, creationDate: nil, fileSize: 100, status: .backedUp)
        try store.upsert(item)
        #expect(try store.hasItems(status: .backedUp))
        #expect(try !store.hasItems(status: .queued))
        #expect(store.thumbHashIds().isEmpty)
        store.setThumbHash(Data([1, 2, 3]), for: "i1")
        #expect(store.thumbHashIds() == ["i1"])
        #expect(try !store.hasCloudOnlyBackedUpItems())
        let cloudOnly = MediaItem(id: "i2", localIdentifier: nil, sha256: "h2", filename: "b.jpg", kind: .photo, creationDate: nil, fileSize: 200, status: .backedUp)
        try store.upsert(cloudOnly)
        #expect(try store.hasCloudOnlyBackedUpItems())
        let matched = try store.items(localIdentifiers: ["l1", "missing"], status: .backedUp)
        #expect(matched.map(\.id) == ["i1"])
    }
}

/// Phase 2 task 2.6: parts carry `provider` and `objectId`, and indexes written before Phase 2 read in place.
@Suite struct RemoteFileProviderTests {
    /// `RemoteFile` as it was encoded before Phase 2 (synthesized Codable, four keys).
    struct LegacyRemoteFile: Codable {
        var messageId: Int64
        var fileId: String
        var fileUniqueId: String
        var size: Int64
    }

    func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }

    @Test func legacyRowDecodesAsTelegram() throws {
        let legacy = try encoder().encode(LegacyRemoteFile(messageId: 42, fileId: "f", fileUniqueId: "u", size: 9))
        let file = try JSONDecoder().decode(RemoteFile.self, from: legacy)
        #expect(file.provider == .telegram)
        #expect(file.objectId == "42")
        #expect(file.ref == ObjectRef(provider: .telegram, id: "42"))
        #expect(file == RemoteFile(messageId: 42, fileId: "f", fileUniqueId: "u", size: 9))
    }

    /// A Telegram part encodes exactly as before, so the index doesn't grow and an older build still reads it.
    @Test func telegramPartEncodesByteForByteAsBefore() throws {
        let legacy = try encoder().encode(LegacyRemoteFile(messageId: 42, fileId: "f", fileUniqueId: "u", size: 9))
        let now = try encoder().encode(RemoteFile(messageId: 42, fileId: "f", fileUniqueId: "u", size: 9))
        #expect(now == legacy)
    }

    @Test func otherProviderRoundTrips() throws {
        let drive = RemoteFile(messageId: 0, fileId: "", fileUniqueId: "", size: 1234, provider: .drive, objectId: "1AbC")
        let data = try encoder().encode(drive)
        #expect(String(decoding: data, as: UTF8.self).contains("\"provider\":\"drive\""))
        let back = try JSONDecoder().decode(RemoteFile.self, from: data)
        #expect(back == drive)
        #expect(back.ref == ObjectRef(provider: .drive, id: "1AbC"))
    }

    /// A Telegram part whose object id isn't its message id keeps both keys.
    @Test func telegramWithOtherObjectIdKeepsIt() throws {
        let file = RemoteFile(messageId: 7, fileId: "f", fileUniqueId: "u", size: 1, objectId: "x7")
        let back = try JSONDecoder().decode(RemoteFile.self, from: try encoder().encode(file))
        #expect(back.objectId == "x7")
        #expect(back.provider == .telegram)
    }

    /// An unknown provider is never read as Telegram (a delete would hit the wrong object): decoding fails, and the
    /// store skips the row until the next scan rebuilds it.
    @Test func unknownProviderIsNotReadAsTelegram() throws {
        let json = #"{"messageId":5,"fileId":"f","fileUniqueId":"u","size":1,"provider":"somethingNew","objectId":"z"}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(RemoteFile.self, from: Data(json.utf8)) }
    }

    @Test func storeSkipsRowWithUnknownProvider() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("unknownprov-\(UUID().uuidString).sqlite")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + s) } }
        do {
            let store = try LibraryStore(url: url)
            var good = MediaItem(localIdentifier: "A", sha256: "ha", filename: "A.HEIC", kind: .photo, creationDate: nil,
                                 fileSize: 1, status: .backedUp)
            good.original = RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 1)
            var other = good
            other.id = "other"
            other.localIdentifier = "B"
            other.original = RemoteFile(messageId: 2, fileId: "f", fileUniqueId: "u", size: 1, provider: .drive, objectId: "d2")
            try store.upsert([good, other])
        }
        // A newer build wrote a provider this build doesn't know.
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        let sql = "UPDATE items SET json = CAST(REPLACE(CAST(json AS TEXT), '\"provider\":\"drive\"', '\"provider\":\"somethingNew\"') AS BLOB) WHERE id = 'other';"
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_changes(db) == 1)
        sqlite3_close(db)

        let all = try LibraryStore(url: url).allItems()
        #expect(all.map(\.localIdentifier) == ["A"])
    }

    /// 40,000 rows written before Phase 2 open and read with no rescan. Timing is recorded in PROGRESS.md.
    @Test func legacyIndexOf40kReadsInPlace() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("legacy40k-\(UUID().uuidString).sqlite")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + s) } }
        let count = 40_000
        do {
            let store = try LibraryStore(url: url)
            var items: [MediaItem] = []
            items.reserveCapacity(count)
            for n in 0 ..< count {
                var item = MediaItem(localIdentifier: "L\(n)", sha256: "h\(n)", filename: "IMG_\(n).HEIC", kind: .photo,
                                     creationDate: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + n)),
                                     fileSize: Int64(n), status: .backedUp)
                let m = Int64(n * 3 + 1)
                item.original = RemoteFile(messageId: m, fileId: "f\(n)", fileUniqueId: "u\(n)", size: 1000)
                item.thumbnail = RemoteFile(messageId: m + 1, fileId: "t\(n)", fileUniqueId: "tu\(n)", size: 10)
                item.cloudParts = ["o": [item.original!], "t": [item.thumbnail!]]
                items.append(item)
            }
            try store.upsert(items)
        }
        // Every row is in the pre-Phase 2 shape: no provider or objectId key anywhere.
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM items WHERE CAST(json AS TEXT) LIKE '%objectId%' OR CAST(json AS TEXT) LIKE '%provider%';", -1, &stmt, nil)
        #expect(sqlite3_step(stmt) == SQLITE_ROW)
        #expect(sqlite3_column_int64(stmt, 0) == 0)
        sqlite3_finalize(stmt)
        sqlite3_close(db)

        let start = Date()
        let store = try LibraryStore(url: url)
        let all = try store.allItems()
        let elapsed = Date().timeIntervalSince(start)
        print("legacyIndexOf40kReadsInPlace: opened and decoded \(all.count) rows in \(Int(elapsed * 1000)) ms")
        #expect(all.count == count)
        #expect(all.allSatisfy { $0.original?.ref.provider == .telegram && $0.original?.objectId == String($0.original!.messageId) })
        #expect(all.allSatisfy { $0.cloudParts?["o"]?.first?.ref.id == String($0.original!.messageId) })
        #expect(try store.counts()[.backedUp] == count)
        // Verify parallel decoding preserved exact descending creationDate order.
        #expect(all.first?.localIdentifier == "L\(count - 1)")
        #expect(all.last?.localIdentifier == "L0")
    }

    @Test func thumbHashAndSlimQueriesWork() throws {
        let store = try LibraryStore(url: nil)
        let local = MediaItem(localIdentifier: "L1", sha256: "h1", filename: "a.heic", kind: .photo, creationDate: Date(timeIntervalSince1970: 100), fileSize: 10, status: .backedUp)
        var cloud = MediaItem(localIdentifier: nil, sha256: "h2", filename: "b.heic", kind: .photo, creationDate: Date(timeIntervalSince1970: 200), fileSize: 20, status: .backedUp)
        cloud.cloudParts = ["o": [RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 20)]]
        try store.upsert([local, cloud])

        #expect(try store.allItemIds() == Set([local.id, cloud.id]))
        #expect(try store.hasAnyCloudParts() == true)
        #expect(try store.cloudOnlyBackedUpItems().map(\.id) == [cloud.id])

        let sampleHash = Data([1, 2, 3, 4, 5, 6])
        #expect(store.thumbHash(itemId: cloud.id) == nil)
        store.setThumbHash(sampleHash, for: cloud.id)
        #expect(store.thumbHash(itemId: cloud.id) == sampleHash)
        #expect(store.allThumbHashes() == [cloud.id: sampleHash])

        try store.delete(id: cloud.id)
        #expect(store.thumbHash(itemId: cloud.id) == nil)
        #expect(try store.hasAnyCloudParts() == false)
    }

    @Test func deduplicateQueuedItemsRemovesDuplicateRowsSafely() throws {
        let store = try LibraryStore(url: nil)

        var q1a = MediaItem(localIdentifier: "L1", sha256: "", filename: "IMG_1.HEIC", kind: .photo, creationDate: Date(timeIntervalSince1970: 100), fileSize: 0, status: .queued)
        var q1b = MediaItem(localIdentifier: "L1", sha256: "abc", filename: "IMG_1.HEIC", kind: .photo, creationDate: Date(timeIntervalSince1970: 100), fileSize: 0, status: .queued)
        q1b.chosen = true
        let q1c = MediaItem(localIdentifier: "L1", sha256: "", filename: "IMG_1.HEIC", kind: .photo, creationDate: Date(timeIntervalSince1970: 100), fileSize: 0, status: .queued)
        q1a.chosen = false

        let b2 = MediaItem(localIdentifier: "L2", sha256: "h2", filename: "IMG_2.HEIC", kind: .photo, creationDate: Date(timeIntervalSince1970: 200), fileSize: 10, status: .backedUp)
        let q2Stray = MediaItem(localIdentifier: "L2", sha256: "", filename: "IMG_2.HEIC", kind: .photo, creationDate: Date(timeIntervalSince1970: 200), fileSize: 0, status: .queued)
        var q2Partial = MediaItem(localIdentifier: "L2", sha256: "h2b", filename: "IMG_2.HEIC", kind: .photo, creationDate: Date(timeIntervalSince1970: 200), fileSize: 10, status: .queued)
        q2Partial.cloudParts = ["o": [RemoteFile(messageId: 42, fileId: "f", fileUniqueId: "u", size: 10)]]

        let q3 = MediaItem(localIdentifier: "L3", sha256: "", filename: "IMG_3.HEIC", kind: .photo, creationDate: Date(timeIntervalSince1970: 300), fileSize: 0, status: .queued)

        try store.upsert([q1a, q1b, q1c, b2, q2Stray, q2Partial, q3])

        let removed = try store.deduplicateQueuedItems()
        #expect(removed == 3)
        #expect(try store.deduplicateQueuedItems() == 0)

        let remainingIds = Set(try store.allItems().map(\.id))
        #expect(remainingIds == Set([q1b.id, b2.id, q2Partial.id, q3.id]))
    }

    @Test func reopeningStoreHealsExistingDuplicateQueuedRows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lelvo-dedupe-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try LibraryStore(url: url)
        let a = MediaItem(localIdentifier: "DUP-1", sha256: "", filename: "a.heic", kind: .photo, creationDate: Date(timeIntervalSince1970: 10), fileSize: 0, status: .queued)
        let b = MediaItem(localIdentifier: "DUP-1", sha256: "", filename: "a.heic", kind: .photo, creationDate: Date(timeIntervalSince1970: 10), fileSize: 0, status: .queued)
        try store.upsert([a, b])
        #expect(try store.counts()[.queued] == 2)

        let reopened = try LibraryStore(url: url)
        #expect(try reopened.counts()[.queued] == 1)
    }
}

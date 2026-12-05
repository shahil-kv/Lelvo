import Foundation
import Testing
import LelvoCore

@Suite struct DedupeTests {
    func item(_ local: String?, sha: String, status: ItemStatus = .backedUp) -> MediaItem {
        MediaItem(localIdentifier: local, sha256: sha, filename: "a.jpg", kind: .photo, creationDate: Date(), fileSize: 10, status: status)
    }

    @Test func unknownAssetUploads() throws {
        let store = try LibraryStore(url: nil)
        let d = Deduplicator(store: store)
        #expect(try d.check(localIdentifier: "A") == nil)
        #expect(try d.decide(localIdentifier: "A", sha256: "h1") == .upload)
    }

    @Test func knownLocalIdentifierIsSkipped() throws {
        let store = try LibraryStore(url: nil)
        let existing = item("A", sha: "h1")
        try store.upsert(existing)
        let d = Deduplicator(store: store)
        #expect(try d.check(localIdentifier: "A")?.id == existing.id)
        guard case .known(let known) = try d.decide(localIdentifier: "A", sha256: "anything") else {
            Issue.record("expected known"); return
        }
        #expect(known.id == existing.id)
    }

    @Test func sameBytesAfterReinstallAreLinkedNotUploaded() throws {
        // Restored index knows the hash but the identifier differs (new device).
        let store = try LibraryStore(url: nil)
        let restored = item("OLD-DEVICE-ID", sha: "h1")
        try store.upsert(restored)
        let d = Deduplicator(store: store)
        guard case .duplicateContent(let match) = try d.decide(localIdentifier: "NEW-ID", sha256: "h1") else {
            Issue.record("expected duplicate"); return
        }
        #expect(try d.link(localIdentifier: "NEW-ID", to: match, existingAssetIsMissing: true))
        #expect(try store.item(localIdentifier: "NEW-ID")?.id == restored.id)
        #expect(try store.knownLocalIdentifiers().contains("NEW-ID"))
    }

    @Test func duplicateAssetOnSameDeviceBecomesAlias() throws {
        let store = try LibraryStore(url: nil)
        let original = item("A", sha: "h1")
        try store.upsert(original)
        let d = Deduplicator(store: store)
        guard case .duplicateContent(let match) = try d.decide(localIdentifier: "B", sha256: "h1") else {
            Issue.record("expected duplicate"); return
        }
        #expect(try d.link(localIdentifier: "B", to: match, existingAssetIsMissing: false) == false)
        #expect(try store.item(id: original.id)?.localIdentifier == "A")
        #expect(try d.check(localIdentifier: "B")?.id == original.id)
        #expect(try store.allItems().count == 1)
    }

    @Test func failedItemsDoNotBlockReupload() throws {
        let store = try LibraryStore(url: nil)
        try store.upsert(item(nil, sha: "h1", status: .failed))
        #expect(try Deduplicator(store: store).decide(localIdentifier: "X", sha256: "h1") == .upload)
    }

    @Test func backedUpRequiresAllParts() {
        var live = MediaItem(localIdentifier: "L", sha256: "h", filename: "IMG.HEIC", kind: .livePhoto, creationDate: nil, fileSize: 1)
        let f = RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 1)
        live.setRemote(f, for: .original)
        live.setRemote(f, for: .thumbnail)
        #expect(!live.isFullyUploaded)
        live.setRemote(f, for: .pairedVideo)
        #expect(live.isFullyUploaded)
    }

    @Test func sizeClassesFollowBotAPILimits() {
        #expect(SizePolicy.classify(5 * 1024 * 1024) == .normal)
        #expect(SizePolicy.classify(20 * 1024 * 1024) == .normal)
        #expect(SizePolicy.classify(20 * 1024 * 1024 + 1) == .uploadOnly)
        #expect(SizePolicy.classify(50 * 1024 * 1024 + 1) == .tooLargeToUpload)
    }

    @Test func storePersistsAndCounts() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let store = try LibraryStore(url: url)
            try store.upsert([item("A", sha: "1"), item("B", sha: "2", status: .tooLarge), item(nil, sha: "3", status: .queued)])
            store.setMeta("k", "v")
        }
        let reopened = try LibraryStore(url: url)
        #expect(try reopened.counts() == [.backedUp: 1, .tooLarge: 1, .queued: 1])
        #expect(reopened.meta("k") == "v")
        let updated = try reopened.update(id: try reopened.item(localIdentifier: "A")!.id) { $0.status = .failed }
        #expect(updated?.status == .failed)
    }
}

@Suite struct RateLimitTests {
    final class FakeClock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 0)
    }

    @Test func spacesSendsOnePerInterval() async {
        let clock = FakeClock()
        let limiter = RateLimiter(minInterval: 1.0, now: { clock.now })
        #expect(await limiter.reserve() == 0)
        #expect(await limiter.reserve() == 1)
        #expect(await limiter.reserve() == 2)
        clock.now = clock.now.addingTimeInterval(10)
        #expect(await limiter.reserve() == 0)
        #expect(await limiter.reserve(count: 3) == [1, 2, 3])
    }

    @Test func penaltyBlocksUntilRetryAfter() async {
        let clock = FakeClock()
        let limiter = RateLimiter(minInterval: 1.0, now: { clock.now })
        _ = await limiter.reserve()
        await limiter.penalize(retryAfter: 30)
        #expect(await limiter.reserve() == 30)
        #expect(await limiter.reserve() == 31)
    }

    @Test func retryAfterIsHonoured() {
        let policy = BackoffPolicy()
        #expect(policy.decide(error: TelegramError.rateLimited(retryAfter: 17), attempt: 0) == .retry(after: 18))
        #expect(policy.decide(error: TelegramError.rateLimited(retryAfter: 3), attempt: 5) == .retry(after: 4))
    }

    @Test func exponentialBackoffGrowsAndCaps() {
        let policy = BackoffPolicy(baseDelay: 2, maxDelay: 60, maxAttempts: 10)
        #expect(policy.ceiling(forAttempt: 0) == 2)
        #expect(policy.ceiling(forAttempt: 1) == 4)
        #expect(policy.ceiling(forAttempt: 3) == 16)
        #expect(policy.ceiling(forAttempt: 9) == 60)
        let err = TelegramError.network("offline")
        #expect(policy.decide(error: err, attempt: 3, jitter: { 1 }) == .retry(after: 16))
        #expect(policy.decide(error: err, attempt: 3, jitter: { 0 }) == .retry(after: 8))
    }

    @Test func permanentErrorsAndExhaustionGiveUp() {
        let policy = BackoffPolicy(maxAttempts: 3)
        #expect(policy.decide(error: TelegramError.api(code: 400, description: "bad"), attempt: 0) == .giveUp)
        #expect(policy.decide(error: TelegramError.api(code: 401, description: "Unauthorized"), attempt: 0) == .giveUp)
        #expect(policy.decide(error: TelegramError.http(status: 502), attempt: 3) == .giveUp)
        if case .retry = policy.decide(error: TelegramError.http(status: 502), attempt: 2) {} else { Issue.record("should retry") }
        if case .retry = policy.decide(error: URLError(.timedOut), attempt: 0) {} else { Issue.record("should retry URLError") }
    }
}

@Suite struct CacheEvictionTests {
    final class FakeClock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 0)
        func tick() -> Date { now = now.addingTimeInterval(1); return now }
    }

    func makeCache(capacity: Int64, clock: FakeClock) -> LRUDiskCache {
        LRUDiskCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                     capacity: capacity, now: { clock.tick() })
    }

    @Test func evictsLeastRecentlyUsedFirst() throws {
        let clock = FakeClock()
        let cache = makeCache(capacity: 300, clock: clock)
        defer { cache.clear() }
        try cache.store(data: Data(count: 100), for: "a", ext: "jpg")
        try cache.store(data: Data(count: 100), for: "b", ext: "jpg")
        try cache.store(data: Data(count: 100), for: "c", ext: "jpg")
        #expect(cache.url(for: "a") != nil) // touch a → b is now oldest
        try cache.store(data: Data(count: 100), for: "d", ext: "jpg")
        #expect(cache.contains("a"))
        #expect(!cache.contains("b"))
        #expect(cache.contains("c") && cache.contains("d"))
        #expect(cache.totalSize == 300)
    }

    @Test func newestEntrySurvivesEvenIfLargerThanCap() throws {
        let clock = FakeClock()
        let cache = makeCache(capacity: 100, clock: clock)
        defer { cache.clear() }
        try cache.store(data: Data(count: 50), for: "small")
        try cache.store(data: Data(count: 500), for: "big", ext: "mov")
        #expect(!cache.contains("small"))
        #expect(cache.url(for: "big")?.pathExtension == "mov")
    }

    @Test func shrinkingCapacityEvictsAndClearEmpties() throws {
        let clock = FakeClock()
        let cache = makeCache(capacity: 1000, clock: clock)
        for k in ["1", "2", "3", "4"] { try cache.store(data: Data(count: 200), for: k) }
        #expect(cache.totalSize == 800)
        cache.setCapacity(450)
        #expect(cache.totalSize == 400)
        #expect(cache.contains("3") && cache.contains("4"))
        cache.clear()
        #expect(cache.totalSize == 0 && cache.count == 0)
    }

    @Test func manifestSurvivesReopen() throws {
        let clock = FakeClock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = LRUDiskCache(directory: dir, capacity: 1000, now: { clock.tick() })
        try cache.store(data: Data(count: 10), for: "x")
        let reopened = LRUDiskCache(directory: dir, capacity: 1000)
        #expect(reopened.contains("x"))
        #expect(reopened.totalSize == 10)
        reopened.clear()
    }
}

@Suite struct ItemIdCaseTests {
    func item(id: String, local: String?, status: ItemStatus) -> MediaItem {
        MediaItem(id: id, localIdentifier: local, sha256: "h", filename: "a.jpg", kind: .photo, creationDate: Date(), fileSize: 10, status: status)
    }

    @Test func newIdsMatchCaptionIds() {
        let id = MediaItem(localIdentifier: "A", sha256: "", filename: "a.jpg", kind: .photo, creationDate: nil, fileSize: 0).id
        #expect(id == CaptionMeta(id: id, role: .original, kind: .photo, sha256: "", name: "a.jpg", size: 0).id)
    }

    @Test func uppercaseItemFoldsIntoScannedTwin() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("idcase-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let upper = "BFBC0639-C389-4DAD-91ED-D734484D6B7E"
        do {
            let store = try LibraryStore(url: url)
            try store.upsert(item(id: upper, local: "PHONE/L0/001", status: .failed))
            try store.upsert(item(id: upper.lowercased(), local: nil, status: .backedUp))
            try store.upsert(item(id: "AAAAAAAA-0000-0000-0000-000000000001", local: "PHONE/L0/002", status: .queued))
        }
        let store = try LibraryStore(url: url)
        let all = try store.allItems()
        #expect(all.count == 2)
        let twin = try #require(try store.item(id: upper.lowercased()))
        #expect(twin.status == .backedUp)
        #expect(twin.localIdentifier == "PHONE/L0/001")
        #expect(try store.item(id: "aaaaaaaa-0000-0000-0000-000000000001")?.status == .queued)
        #expect(try store.items(status: .failed).isEmpty)
    }
}

@Suite struct RestoreLinkerTests {
    let date = Date(timeIntervalSince1970: 1_790_000_000)

    func cloud(_ name: String, at t: Date?, _ w: Int = 4032, _ h: Int = 3024, source: String? = nil) -> MediaItem {
        var i = MediaItem(localIdentifier: nil, sha256: "h", filename: name, kind: .photo, creationDate: t,
                          pixelWidth: w, pixelHeight: h, fileSize: 1, status: .backedUp)
        i.sourceLocalIdentifier = source
        return i
    }

    @Test func linksByUploadedAssetIdFirst() {
        let item = cloud("IMG_1.HEIC", at: date, source: "A/L0/001")
        // Renamed/edited on the phone since: only the id still matches.
        let assets = [AssetKey(localIdentifier: "A/L0/001", filename: "IMG_1 (edited).HEIC", creationDate: date, pixelWidth: 100, pixelHeight: 100)]
        #expect(RestoreLinker.match(unlinked: [item], assets: assets) == [item.id: "A/L0/001"])
    }

    @Test func fallsBackToNameSecondAndSize() {
        let item = cloud("IMG_2.HEIC", at: date)
        let assets = [
            AssetKey(localIdentifier: "B", filename: "img_2.heic", creationDate: date.addingTimeInterval(0.4), pixelWidth: 4032, pixelHeight: 3024),
            AssetKey(localIdentifier: "C", filename: "IMG_2.HEIC", creationDate: date.addingTimeInterval(1), pixelWidth: 4032, pixelHeight: 3024)
        ]
        #expect(RestoreLinker.match(unlinked: [item], assets: assets) == [item.id: "B"])
    }

    @Test func differentSizeOrMissingDateDoesNotMatch() {
        let a = cloud("IMG_3.HEIC", at: date)
        let b = cloud("IMG_4.HEIC", at: nil)
        let assets = [
            AssetKey(localIdentifier: "D", filename: "IMG_3.HEIC", creationDate: date, pixelWidth: 3024, pixelHeight: 4032),
            AssetKey(localIdentifier: "E", filename: "IMG_4.HEIC", creationDate: nil, pixelWidth: 4032, pixelHeight: 3024)
        ]
        #expect(RestoreLinker.match(unlinked: [a, b], assets: assets).isEmpty)
    }

    @Test func eachAssetLinksOnce() {
        let a = cloud("IMG_5.HEIC", at: date)
        let b = cloud("IMG_5.HEIC", at: date)
        let assets = [AssetKey(localIdentifier: "F", filename: "IMG_5.HEIC", creationDate: date, pixelWidth: 4032, pixelHeight: 3024)]
        let links = RestoreLinker.match(unlinked: [a, b], assets: assets)
        #expect(links.count == 1)
        #expect(Set(links.values) == ["F"])
    }

    /// Looking up file names only for photos the prefilter passes links exactly the same pairs as knowing every name,
    /// with name collisions, same-second bursts and photos linked by id.
    @Test func prefilterLinksTheSamePairs() {
        let items = [
            cloud("IMG_1.HEIC", at: date, source: "A"),
            cloud("IMG_2.HEIC", at: date),
            cloud("IMG_2.HEIC", at: date.addingTimeInterval(5)),
            cloud("IMG_3.HEIC", at: date, 3024, 4032),
            cloud("IMG_4.HEIC", at: nil),
        ]
        let all = [
            AssetKey(localIdentifier: "A", filename: "renamed.HEIC", creationDate: date, pixelWidth: 1, pixelHeight: 1),
            AssetKey(localIdentifier: "B1", filename: "IMG_2.HEIC", creationDate: date, pixelWidth: 4032, pixelHeight: 3024),
            AssetKey(localIdentifier: "B2", filename: "IMG_9.HEIC", creationDate: date, pixelWidth: 4032, pixelHeight: 3024),
            AssetKey(localIdentifier: "C", filename: "IMG_2.HEIC", creationDate: date.addingTimeInterval(5.7), pixelWidth: 4032, pixelHeight: 3024),
            AssetKey(localIdentifier: "D", filename: "IMG_3.HEIC", creationDate: date, pixelWidth: 4032, pixelHeight: 3024),
            AssetKey(localIdentifier: "E", filename: "IMG_3.HEIC", creationDate: date, pixelWidth: 3024, pixelHeight: 4032),
            AssetKey(localIdentifier: "F", filename: "IMG_4.HEIC", creationDate: nil, pixelWidth: 4032, pixelHeight: 3024),
            AssetKey(localIdentifier: "G", filename: "IMG_7.HEIC", creationDate: date.addingTimeInterval(99), pixelWidth: 10, pixelHeight: 10),
        ]
        let filter = RestoreLinker.Prefilter(unlinked: items)
        var lookedUp: [String] = []
        let filtered: [AssetKey] = all.compactMap { a in
            if filter.linksById(a.localIdentifier) {
                return AssetKey(localIdentifier: a.localIdentifier, filename: "", creationDate: a.creationDate, pixelWidth: a.pixelWidth, pixelHeight: a.pixelHeight)
            }
            guard filter.needsFilename(creationDate: a.creationDate, pixelWidth: a.pixelWidth, pixelHeight: a.pixelHeight) else { return nil }
            lookedUp.append(a.localIdentifier)
            return a
        }
        #expect(RestoreLinker.match(unlinked: items, assets: filtered) == RestoreLinker.match(unlinked: items, assets: all))
        #expect(RestoreLinker.match(unlinked: items, assets: all).count == 4)
        #expect(Set(lookedUp) == ["B1", "B2", "C", "D", "E"])
    }

    @Test func captionCarriesTheAssetId() throws {
        var m = CaptionMeta(id: UUID().uuidString, role: .original, kind: .photo, sha256: String(repeating: "a", count: 64), name: "x.jpg", size: 1)
        m.l = "A/L0/001"
        let decoded = try CaptionCodec.decode(try CaptionCodec.encode(m))
        #expect(decoded.l == "A/L0/001")
    }
}

@Suite struct CloudTrashTests {
    func backedUp() -> MediaItem {
        var item = MediaItem(localIdentifier: "A", sha256: "h", filename: "IMG_1.HEIC", kind: .photo, creationDate: nil, fileSize: 10, status: .backedUp)
        item.setParts([RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 10)], role: "o", expected: 1)
        return item
    }

    @Test func trashKeepsMessagesAndStopsCountingAsBackedUp() {
        var item = backedUp()
        let now = Date(timeIntervalSince1970: 1_000_000)
        CloudTrash.trash(&item, now: now)
        #expect(item.status == .trashed)
        #expect(item.trashedAt == now)
        #expect(item.allMessageIds == [1])
        #expect(!item.isViewableFromCloud)
        #expect(CloudTrash.daysLeft(item, now: now) == 30)
    }

    @Test func onlyBackedUpItemsCanBeTrashed() {
        var item = backedUp()
        item.status = .uploading
        CloudTrash.trash(&item)
        #expect(item.status == .uploading)
        #expect(item.trashedAt == nil)
    }

    @Test func expiresAfterThirtyDays() {
        var item = backedUp()
        let now = Date(timeIntervalSince1970: 1_000_000)
        CloudTrash.trash(&item, now: now)
        #expect(!CloudTrash.isExpired(item, now: now.addingTimeInterval(29 * 86400)))
        #expect(CloudTrash.daysLeft(item, now: now.addingTimeInterval(60)) == 30)
        #expect(CloudTrash.daysLeft(item, now: now.addingTimeInterval(29.5 * 86400)) == 1)
        #expect(CloudTrash.daysLeft(item, now: now.addingTimeInterval(31 * 86400)) == 0)
        // Trashed by Telegram's clock, read on a device clock an hour behind it: still 30, never 31.
        #expect(CloudTrash.daysLeft(item, now: now.addingTimeInterval(-3600)) == 30)
        #expect(CloudTrash.isExpired(item, now: now.addingTimeInterval(30 * 86400)))
    }

    @Test func missingDateNeverExpires() {
        var item = backedUp()
        item.status = .trashed
        #expect(!CloudTrash.isExpired(item, now: .distantFuture))
    }

    @Test func recoverRestoresBackedUp() {
        var item = backedUp()
        CloudTrash.trash(&item)
        CloudTrash.recover(&item)
        #expect(item.status == .backedUp)
        #expect(item.trashedAt == nil)
    }

    @Test func trashedStatusSurvivesEncoding() throws {
        var item = backedUp()
        CloudTrash.trash(&item, now: Date(timeIntervalSince1970: 5))
        let decoded = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(item))
        #expect(decoded.status == .trashed)
        #expect(decoded.trashedAt == Date(timeIntervalSince1970: 5))
    }

    func stranded() -> MediaItem {
        var item = MediaItem(localIdentifier: nil, sha256: "h", filename: "IMG_2.HEIC", kind: .photo, creationDate: nil, fileSize: 10, status: .failed)
        item.setParts([RemoteFile(messageId: 2, fileId: "f", fileUniqueId: "u", size: 10)], role: "o", expected: 1)
        item.encrypted = true
        return item
    }

    @Test func aCompleteItemStaysBackedUpWhenItsPhotoLeavesTheDevice() {
        var item = backedUp()
        item.status = .queued
        item.editCheck = true
        item.chosen = true
        item.photoLeftDevice()
        #expect(item.status == .backedUp)
        #expect(item.localIdentifier == nil)
        #expect(item.editCheck == nil)
        #expect(item.chosen == nil)
    }

    @Test func anIncompleteItemFailsWhenItsPhotoLeavesTheDevice() {
        var item = stranded()
        item.localIdentifier = "A"
        item.status = .queued
        item.photoLeftDevice()
        #expect(item.status == .failed)
        #expect(item.isStrandedInCloud)
    }

    @Test func anIncompleteItemWithNoPhoneCopyIsStranded() {
        #expect(stranded().isStrandedInCloud)
        var queued = stranded()
        queued.status = .queued
        #expect(queued.isStrandedInCloud, "A retry can't help it either")
        #expect(!backedUp().isStrandedInCloud)
        var onPhone = stranded()
        onPhone.localIdentifier = "A"
        #expect(!onPhone.isStrandedInCloud, "It can upload from the phone")
        var nothingSent = stranded()
        nothingSent.cloudParts = nil
        #expect(!nothingSent.isStrandedInCloud)
    }

    @Test func aStrandedItemCanGoToRecentlyDeletedAndBack() {
        var item = stranded()
        CloudTrash.trash(&item, now: Date(timeIntervalSince1970: 5))
        #expect(item.status == .trashed)
        #expect(!item.isStrandedInCloud)
        CloudTrash.recover(&item)
        #expect(item.status == .failed, "Still incomplete")
    }

    @Test func aDeleteNoteMovesAStrandedItemToo() {
        let item = stranded()
        let note = TrashLog.Note(messageId: 9, date: Date(timeIntervalSince1970: 5), op: .delete, ids: [item.id])
        #expect(TrashLog.action(for: item, note: note, messagesSeen: true) == .trash(note.date))
    }

    @Test func losingAPartKeepsItInRecentlyDeleted() {
        var item = stranded()
        item.setParts([RemoteFile(messageId: 3, fileId: "t", fileUniqueId: "ut", size: 1)], role: "t", expected: 1)
        CloudTrash.trash(&item, now: Date(timeIntervalSince1970: 5))
        guard case .update(let after) = LibraryIndexer.afterDeleting([3], from: item) else {
            Issue.record("Losing one part should update the item, not remove it")
            return
        }
        #expect(after.status == .trashed)
        #expect(after.trashedAt == Date(timeIntervalSince1970: 5))
    }

    @Test func aFastDeviceClockDoesNotExpireEarly() {
        var item = backedUp()
        let deleted = Date(timeIntervalSince1970: 1_000_000)
        CloudTrash.trash(&item, now: deleted)
        let telegram = deleted.addingTimeInterval(2 * 86400)
        let fastDevice = deleted.addingTimeInterval(60 * 86400)
        #expect(CloudTrash.isExpired(item, now: fastDevice))
        #expect(!CloudTrash.isExpired(item, now: CloudTrash.expiryClock(device: fastDevice, telegram: telegram)!))
    }

    @Test func aSlowDeviceClockDoesNotExpireEarly() {
        let telegram = Date(timeIntervalSince1970: 100 * 86400)
        let slowDevice = Date(timeIntervalSince1970: 40 * 86400)
        var item = backedUp()
        CloudTrash.trash(&item, now: CloudTrash.deletedAt(device: slowDevice, telegram: telegram))
        #expect(item.trashedAt == telegram)
        #expect(!CloudTrash.isExpired(item, now: CloudTrash.expiryClock(device: telegram.addingTimeInterval(86400), telegram: telegram.addingTimeInterval(86400))!))
    }

    @Test func noTelegramTimeMeansNoExpiry() {
        #expect(CloudTrash.expiryClock(device: Date(), telegram: nil) == nil)
    }

    @Test func deletedAtFallsBackToTheDeviceClockOffline() {
        let device = Date(timeIntervalSince1970: 7)
        #expect(CloudTrash.deletedAt(device: device, telegram: nil) == device)
    }

    func item(messages: Int, firstId: Int64) -> MediaItem {
        var item = MediaItem(localIdentifier: "A\(firstId)", sha256: "h", filename: "IMG.HEIC", kind: .photo, creationDate: nil, fileSize: 10, status: .trashed)
        let parts = (0..<messages).map { RemoteFile(messageId: firstId + Int64($0), fileId: "f", fileUniqueId: "u", size: 10) }
        item.setParts(parts, role: "o", expected: messages)
        return item
    }

    @Test func fiftyItemsGoInOneBatch() {
        let items = (0..<50).map { item(messages: 1, firstId: Int64($0)) }
        #expect(CloudTrash.deleteBatches(items).map(\.count) == [50])
    }

    @Test func batchesStayWithinTheMessageLimitAndKeepItemsWhole() {
        let items = [item(messages: 60, firstId: 0), item(messages: 60, firstId: 100), item(messages: 40, firstId: 200)]
        let batches = CloudTrash.deleteBatches(items)
        #expect(batches.map { $0.map(\.id) } == [[items[0].id], [items[1].id, items[2].id]])
        #expect(batches.allSatisfy { $0.flatMap(\.allMessageIds).count <= CloudTrash.maxMessagesPerDelete })
    }

    @Test func anItemOverTheLimitGoesAlone() {
        let items = [item(messages: 1, firstId: 0), item(messages: 150, firstId: 100), item(messages: 1, firstId: 500)]
        #expect(CloudTrash.deleteBatches(items).map(\.count) == [1, 1, 1])
        #expect(CloudTrash.deleteBatches([]).isEmpty)
    }
}

@Suite struct BackupCountsTests {
    func item(_ status: ItemStatus, local: String? = "A", chosen: Bool? = nil, cloud: Bool = false) -> MediaItem {
        var item = MediaItem(localIdentifier: local, sha256: "h", filename: "IMG.HEIC", kind: .photo, creationDate: nil, fileSize: 10, status: status)
        item.chosen = chosen
        if cloud { item.setParts([RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 10)], role: "o", expected: 2) }
        return item
    }

    func compute(queued: [MediaItem] = [], failed: [MediaItem] = [], candidates: [String] = [], known: Set<String> = [],
                 offBackup: Set<String> = [], auto: Bool = false, ignored: Set<String> = []) -> BackupCounts {
        BackupCounts.compute(queued: queued, failed: failed, candidates: candidates, known: known, offBackup: offBackup, autoBackup: auto, ignored: ignored)
    }

    @Test func aPhotoSetAsideStaysUnderFailedButARetryCantHelpIt() {
        let setAside = item(.failed)
        let other = MediaItem(localIdentifier: "Z", sha256: "z", filename: "z.jpg", kind: .photo, creationDate: Date(), fileSize: 1, status: .failed)
        let c = compute(failed: [setAside, other], ignored: [setAside.localIdentifier!])
        #expect(c.failed == 2, "still shown as failed, with its reason")
        #expect(c.retryable == 1, "only the other one can be helped by Retry")
        #expect(compute(failed: [setAside, other]).retryable == 2, "nothing set aside: both retryable as before")
    }

    @Test func photosGoneFromCloudAreOfferedAgain() {
        var gone = item(.failed); gone.lastError = MediaItem.notInCloudError
        var goneLegacy = item(.failed, local: "B"); goneLegacy.lastError = MediaItem.legacyNotInCloudError
        var other = item(.failed, local: "C"); other.lastError = "timeout"
        let one = compute(failed: [gone])
        #expect(one.failedHeadline == "1 photo is no longer in your library. Back it up again?")
        #expect(one.failedHeadline(storage: StorageWords(kind: .telegram)) == "1 photo is no longer in your Telegram library. Back it up again?")
        #expect(one.failedHeadline(storage: StorageWords(kind: .drive)) == "1 photo is no longer in your Google Drive library. Back it up again?")
        #expect(one.retryLabel == "Back up again")
        #expect(compute(failed: [gone, goneLegacy]).failedHeadline(storage: StorageWords(kind: .drive)) == "2 photos are no longer in your Google Drive library. Back them up again?")
        let mixed = compute(failed: [gone, other])
        #expect(mixed.missingFromCloud == 1)
        #expect(mixed.failedHeadline == "Backup complete, 2 items couldn't be backed up")
        #expect(mixed.retryLabel == "Retry 2 failed")
        #expect(compute(failed: [other]).failedHeadline == "Backup complete, 1 item couldn't be backed up")
    }

    @Test func nothingIsCountedTwiceWithAutomaticBackupOn() {
        let c = compute(queued: [item(.queued)], candidates: ["B", "C"], auto: true)
        #expect(c.activeQueue == 1)
        #expect(c.notQueued == 2)
        #expect(c.left == 3)
        #expect(c.pending(autoBackup: true) == 3)
    }

    @Test func withoutAutomaticBackupOnlyPickedItemsAreActive() {
        let c = compute(queued: [item(.queued, chosen: true), item(.queued)], candidates: ["B"])
        #expect(c.activeQueue == 1)
        #expect(c.notQueued == 2)
        #expect(c.left == 3)
        #expect(c.pending(autoBackup: false) == 1)
    }

    /// A Takeout import is uploading it: it isn't failed and it isn't left for backup to do.
    @Test func anImportInFlightIsNotCountedByBackup() {
        let c = compute(queued: [item(.uploading, local: nil, cloud: true), item(.uploading, local: nil)], auto: true)
        #expect(c.failed == 0)
        #expect(c.left == 0)
        #expect(item(.uploading, local: nil).isImportInFlight)
        #expect(!item(.uploading).isImportInFlight)
        #expect(!item(.queued, local: nil, cloud: true).isImportInFlight)
    }

    @Test func photosDeletedFromTheBackupAreNotLeftToDo() {
        let c = compute(candidates: ["A", "B"], offBackup: ["A"], auto: true)
        #expect(c.left == 1)
    }

    func removed(trashed: [MediaItem] = [], offBackup: Set<String> = [], known: Set<String> = [], present: Set<String>) -> [String] {
        BackupCounts.removedFromBackup(trashed: trashed, offBackup: offBackup, known: known, present: present)
    }

    @Test func photosInRecentlyDeletedAndStillHereAreRemovedFromTheBackup() {
        #expect(removed(trashed: [item(.trashed, local: "A")], known: ["A"], present: ["A"]) == ["A"])
    }

    @Test func photosDeletedForGoodAndStillHereAreRemovedFromTheBackup() {
        #expect(removed(offBackup: ["A"], present: ["A"]) == ["A"])
    }

    @Test func removedPhotosNoLongerOnThisDeviceAreNotListed() {
        #expect(removed(trashed: [item(.trashed, local: "A")], offBackup: ["B"], known: ["A"], present: []).isEmpty)
    }

    /// Recovered on another device: the item is back in the index, and an old "leave it alone" mark mustn't list it.
    @Test func photosBackInTheLibraryAreNotListed() {
        #expect(removed(offBackup: ["A"], known: ["A"], present: ["A"]).isEmpty)
    }

    @Test func aPhotoIsListedOnce() {
        #expect(removed(trashed: [item(.trashed, local: "A")], offBackup: ["A"], known: ["A"], present: ["A"]) == ["A"])
    }

    @Test func trashedItemsWithNoPhotoAreNotListed() {
        #expect(removed(trashed: [item(.trashed, local: nil)], present: ["A"]).isEmpty)
    }

    @Test func photosAlreadyKnownAreNotLeftToDo() {
        #expect(compute(candidates: ["A", "B"], known: ["A", "B"]).left == 0)
    }

    /// What was on screen: "3 not backed up", an empty list, and Failed at 0.
    @Test func incompleteItemsWithNoPhotoHereCountAsFailedNotAsLeftToDo() {
        let stuck = item(.queued, local: nil, chosen: true, cloud: true)
        let c = compute(queued: [stuck, stuck, stuck])
        #expect(c.left == 0)
        #expect(c.failed == 3)
        #expect(c.retryable == 0)
    }

    @Test func onlyFailuresARetryCanHelpAreRetryable() {
        let c = compute(failed: [item(.failed), item(.failed, local: nil, cloud: true)])
        #expect(c.failed == 2)
        #expect(c.retryable == 1)
    }
}

@Suite struct BatchProbeTests {
    final class Requests: @unchecked Sendable { var count = 0 }

    func probe(_ ids: [Int], missing: Set<Int>, _ requests: Requests) async throws -> [Int] {
        try await BatchProbe.present(in: ids, allThere: { batch in
            requests.count += 1
            return missing.isDisjoint(with: batch)
        }, isThere: { id in
            requests.count += 1
            return !missing.contains(id)
        })
    }

    @Test func allThereTakesOneRequest() async throws {
        let requests = Requests()
        #expect(try await probe(Array(1...100), missing: [], requests) == Array(1...100))
        #expect(requests.count == 1)
    }

    @Test func oneMissingTakesAFewRequestsAndFindsTheRest() async throws {
        let requests = Requests()
        let found = try await probe(Array(1...100), missing: [37], requests)
        #expect(found == Array(1...100).filter { $0 != 37 })
        #expect(requests.count <= 15)
    }

    @Test func everyIdCanBeMissing() async throws {
        #expect(try await probe(Array(1...9), missing: Set(1...9), Requests()).isEmpty)
        #expect(try await probe([], missing: [], Requests()).isEmpty)
    }

    @Test func anErrorIsNotTakenAsMissing() async {
        struct Passing: Error {}
        await #expect(throws: Passing.self) {
            _ = try await BatchProbe.present(in: [1, 2], allThere: { _ in false }, isThere: { _ in throw Passing() })
        }
    }
}

@Suite struct SessionWatchTests {
    @Test func aSessionRemovedElsewhereIsNoticed() {
        var watch = SessionWatch()
        watch.ready()
        watch.loggingOut()
        let ended = watch.closed()
        #expect(ended)
    }

    @Test func signingOutHereIsNot() {
        var watch = SessionWatch()
        watch.ready()
        watch.ownSignOut()
        watch.loggingOut()
        let ended = watch.closed()
        #expect(!ended)
    }

    @Test func aRestartIsNot() {
        var watch = SessionWatch()
        watch.ready()
        let ended = watch.closed()
        #expect(!ended)
    }

    @Test func aSignOutThatDidNothingDoesNotHideALaterRemoval() {
        var watch = SessionWatch()
        watch.ownSignOut()
        watch.ready()
        watch.loggingOut()
        let ended = watch.closed()
        #expect(ended)
    }

    @Test func itCountsOnlyOnce() {
        var watch = SessionWatch()
        watch.loggingOut()
        let first = watch.closed()
        let second = watch.closed()
        #expect(first)
        #expect(!second)
    }
}

@Suite struct HashReuseTests {
    let date = Date(timeIntervalSince1970: 1_790_000_000)

    func tried(edited: Bool = false) -> MediaItem {
        var item = MediaItem(localIdentifier: "A", sha256: "h", filename: "IMG_1.MOV", kind: .video, creationDate: date, fileSize: 3_000, status: .queued)
        item.assetModifiedAt = date
        item.roleHashes = ["o": "h"]
        if edited {
            item.editedSize = 2_000
            item.roleHashes?["e"] = "e"
        }
        return item
    }

    @Test func unchangedPhotoReusesItsHashes() {
        #expect(Deduplicator.canReuseHashes(of: tried(), modified: date, sizes: (3_000, nil, nil)))
        #expect(Deduplicator.canReuseHashes(of: tried(edited: true), modified: date, sizes: (3_000, nil, 2_000)))
    }

    @Test func anyChangeHashesAgain() {
        #expect(!Deduplicator.canReuseHashes(of: tried(), modified: date.addingTimeInterval(1), sizes: (3_000, nil, nil)))
        #expect(!Deduplicator.canReuseHashes(of: tried(), modified: nil, sizes: (3_000, nil, nil)))
        #expect(!Deduplicator.canReuseHashes(of: tried(), modified: date, sizes: (3_001, nil, nil)))
        // Edited since the last try: an edit appeared that has no stored hash.
        #expect(!Deduplicator.canReuseHashes(of: tried(), modified: date, sizes: (3_000, nil, 2_000)))
        var never = tried()
        never.sha256 = ""
        #expect(!Deduplicator.canReuseHashes(of: never, modified: date, sizes: (3_000, nil, nil)))
        var noDate = tried()
        noDate.assetModifiedAt = nil
        #expect(!Deduplicator.canReuseHashes(of: noDate, modified: nil, sizes: (3_000, nil, nil)))
    }
}

@Suite struct PhotoChangeScanTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func usesTheHistoryOnlyWhenNothingElseChanged() {
        #expect(PhotoChangeScan.canUseChanges(hasToken: true, savedSelection: "a", selection: "a", lastFullScan: now.addingTimeInterval(-3600), now: now))
    }

    @Test func readsEverythingOtherwise() {
        // First search, or the token was removed.
        #expect(!PhotoChangeScan.canUseChanges(hasToken: false, savedSelection: "a", selection: "a", lastFullScan: now, now: now))
        // Albums, media type or dates changed: photos that didn't change may now belong to the backup.
        #expect(!PhotoChangeScan.canUseChanges(hasToken: true, savedSelection: "a", selection: "b", lastFullScan: now, now: now))
        #expect(!PhotoChangeScan.canUseChanges(hasToken: true, savedSelection: nil, selection: "a", lastFullScan: now, now: now))
        // Too long since the whole library was read, never read, or a clock that went backwards.
        #expect(!PhotoChangeScan.canUseChanges(hasToken: true, savedSelection: "a", selection: "a",
                                               lastFullScan: now.addingTimeInterval(-PhotoChangeScan.fullScanEvery - 1), now: now))
        #expect(!PhotoChangeScan.canUseChanges(hasToken: true, savedSelection: "a", selection: "a", lastFullScan: nil, now: now))
        #expect(!PhotoChangeScan.canUseChanges(hasToken: true, savedSelection: "a", selection: "a", lastFullScan: now.addingTimeInterval(60), now: now))
    }
    private func item(_ local: String?, _ status: ItemStatus = .queued) -> MediaItem {
        MediaItem(localIdentifier: local, sha256: "", filename: "a.jpg", kind: .photo, creationDate: Date(), fileSize: 0, status: status)
    }

    @Test func dropsQueuedPhotosDeletedFromThePhone() {
        let items = [item("kept"), item("deleted"), item("uploading", .uploading), item("backedUp", .backedUp), item(nil)]
        let gone = PhotoChangeScan.queuedButDeleted(items, present: ["kept"], libraryIsEmpty: false)
        #expect(gone.map(\.localIdentifier) == ["deleted"])
    }

    @Test func keepsItemsWithPartsInTheChannel() {
        var editCheck = item("editCheck")
        editCheck.editCheck = true
        editCheck.cloudParts = ["o": [RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 10)]]
        var halfDone = item("halfDone")
        halfDone.cloudParts = ["o": [RemoteFile(messageId: 2, fileId: "f", fileUniqueId: "u", size: 10)]]
        #expect(PhotoChangeScan.queuedButDeleted([editCheck, halfDone], present: ["other"], libraryIsEmpty: false).isEmpty)
    }

    @Test func keepsTheQueueWhenPhotosFindsNothing() {
        let items = [item("a"), item("b")]
        #expect(PhotoChangeScan.queuedButDeleted(items, present: [], libraryIsEmpty: false).isEmpty)
        // Every photo really was deleted.
        #expect(PhotoChangeScan.queuedButDeleted(items, present: [], libraryIsEmpty: true).count == 2)
    }
}

@Suite struct UploadStallTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aSlowUploadThatMovesIsNotStuck() {
        var stall = UploadStall(startedAt: start, timeout: 180)
        for minute in 1...10 {
            stall.record(sent: Int64(minute) << 20, at: start.addingTimeInterval(Double(minute) * 60))
        }
        #expect(!stall.isStalled(at: start.addingTimeInterval(10 * 60 + 179)))
        #expect(stall.isStalled(at: start.addingTimeInterval(10 * 60 + 180)))
    }

    @Test func repeatedReportsOfTheSameBytesDontCountAsMoving() {
        var stall = UploadStall(startedAt: start, timeout: 180)
        stall.record(sent: 25 << 20, at: start.addingTimeInterval(10))
        stall.record(sent: 25 << 20, at: start.addingTimeInterval(150))
        #expect(stall.isStalled(at: start.addingTimeInterval(190)))
        #expect(stall.sent == 25 << 20)
    }

    @Test func timeTheAppWasSuspendedDoesntCount() {
        var stall = UploadStall(startedAt: start, timeout: 180)
        var looks: [Bool] = []
        func look(_ t: TimeInterval) { looks.append(stall.check(at: start.addingTimeInterval(t))) }
        look(10)
        // Backgrounded for 10 minutes: the next look comes long after the last one.
        look(610)
        for t in stride(from: 620.0, through: 780, by: 10) { look(t) }
        #expect(!looks.contains(true))
        look(790)
        #expect(looks.last == true)
    }

    @Test func restartGivesAnotherFullTimeout() {
        var stall = UploadStall(startedAt: start, timeout: 180)
        #expect(stall.isStalled(at: start.addingTimeInterval(200)))
        stall.restart(at: start.addingTimeInterval(200))
        #expect(!stall.isStalled(at: start.addingTimeInterval(379)))
        #expect(stall.isStalled(at: start.addingTimeInterval(380)))
    }

    @Test func anUploadThatNeverStartsIsStuckAfterTheTimeout() {
        let stall = UploadStall(startedAt: start, timeout: 180)
        #expect(!stall.isStalled(at: start.addingTimeInterval(179)))
        #expect(stall.isStalled(at: start.addingTimeInterval(180)))
    }
}

@Suite struct TransferRateTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func estimatesFromTheRecentSpeed() {
        var rate = TransferRate()
        rate.record(0, at: start)
        #expect(rate.secondsLeft(total: 100 << 20) == nil)
        // 1 MB/s for 10 s, then Telegram slows it to 100 KB/s for 20 s: the estimate follows the slow speed.
        for s in 1...10 { rate.record(Int64(s) << 20, at: start.addingTimeInterval(Double(s))) }
        #expect(rate.secondsLeft(total: 100 << 20) == 90)
        for s in 1...20 { rate.record((10 << 20) + Int64(s) * 102_400, at: start.addingTimeInterval(10 + Double(s))) }
        let left = rate.secondsLeft(total: 100 << 20)
        #expect(left.map { $0 > 850 && $0 < 950 } == true)
    }

    @Test func startsOverForANewFile() {
        var rate = TransferRate()
        rate.record(50 << 20, at: start)
        rate.record(60 << 20, at: start.addingTimeInterval(10))
        rate.record(1 << 20, at: start.addingTimeInterval(11))
        #expect(rate.bytesPerSecond == nil)
    }

    @Test func noEstimateWhenNothingMoves() {
        var rate = TransferRate()
        rate.record(25 << 20, at: start)
        rate.record(25 << 20, at: start.addingTimeInterval(10))
        #expect(rate.secondsLeft(total: 80 << 20) == nil)
    }
}

@Suite struct UploadOrderTests {
    private func item(_ name: String, _ kind: MediaKind, day: Double) -> MediaItem {
        MediaItem(localIdentifier: name, sha256: "", filename: name, kind: kind,
                  creationDate: Date(timeIntervalSince1970: day * 86_400), fileSize: 0)
    }

    @Test func halfDoneFirstThenPhotosThenVideosNewestFirst() {
        var halfDone = item("halfDone", .video, day: 1)
        halfDone.cloudParts = ["o": [RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 10)]]
        var editCheck = item("editCheck", .photo, day: 9)
        editCheck.cloudParts = ["o": [RemoteFile(messageId: 2, fileId: "f", fileUniqueId: "u", size: 10)]]
        editCheck.editCheck = true
        let items = [item("oldVideo", .video, day: 2), item("newVideo", .video, day: 8), item("oldPhoto", .photo, day: 3),
                     item("live", .livePhoto, day: 7), halfDone, editCheck]
        #expect(UploadOrder.sorted(items).map(\.filename) == ["halfDone", "editCheck", "live", "oldPhoto", "newVideo", "oldVideo"])
    }

    @Test func manuallyChosenItemsGoBeforeAutomaticOnes() {
        var halfDone = item("halfDone", .video, day: 1)
        halfDone.cloudParts = ["o": [RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 10)]]
        var chosenPhoto = item("chosenPhoto", .photo, day: 2)
        chosenPhoto.chosen = true
        var chosenVideo = item("chosenVideo", .video, day: 3)
        chosenVideo.chosen = true
        let autoPhoto = item("autoPhoto", .photo, day: 10)
        let autoVideo = item("autoVideo", .video, day: 11)
        let items = [autoPhoto, autoVideo, chosenVideo, chosenPhoto, halfDone]
        #expect(UploadOrder.sorted(items).map(\.filename) == ["halfDone", "chosenPhoto", "chosenVideo", "autoPhoto", "autoVideo"])
    }
}

@Suite struct RescanReportTests {
    @Test func nothingChangedSaysSo() {
        let neutral = RescanReport(itemsBefore: 3, itemsAfter: 3, incomplete: 0, duplicates: 0)
        #expect(neutral.upToDate)
        #expect(neutral.title == "Everything is up to date")
        #expect(neutral.detail == "3 items in your library.")

        let drive = RescanReport(itemsBefore: 74, itemsAfter: 74, incomplete: 0, duplicates: 0, storage: StorageWords(kind: .drive))
        #expect(drive.detail == "74 items in your Google Drive library.")

        let telegram = RescanReport(itemsBefore: 1, itemsAfter: 1, incomplete: 0, duplicates: 0, storage: StorageWords(kind: .telegram))
        #expect(telegram.detail == "1 item in your Telegram library.")

        let cloud = RescanReport(itemsBefore: 5, itemsAfter: 5, incomplete: 0, duplicates: 0, storage: StorageWords(kind: .lelvoCloud))
        #expect(cloud.detail == "5 items in your Lelvo Cloud library.")
    }

    @Test func newAndMissingItemsAreCounted() {
        #expect(RescanReport(itemsBefore: 3, itemsAfter: 4, incomplete: 0, duplicates: 0).detail == "1 new item.")
        let fewer = RescanReport(itemsBefore: 3, itemsAfter: 1, incomplete: 0, duplicates: 0)
        #expect(fewer.title == "Library updated")
        #expect(fewer.detail == "2 items gone.")
    }

    @Test func problemsAreNotUpToDateEvenWithTheSameCount() {
        let report = RescanReport(itemsBefore: 3, itemsAfter: 3, incomplete: 1, duplicates: 2)
        #expect(!report.upToDate)
        #expect(report.title == "Library checked")
        #expect(report.detail == "1 incomplete, 2 duplicate uploads.")
    }

    @Test func favoritesBroughtInLineAreCounted() {
        let report = RescanReport(itemsBefore: 3, itemsAfter: 3, incomplete: 0, duplicates: 0, favoritesMatched: 2)
        #expect(!report.upToDate)
        #expect(report.detail == "2 favorites updated.")
    }
}

@Suite struct UploadSlotTests {
    /// Backup and another uploader share one pool of two lane slots.
    @Test func testLanesFromTwoOwnersNeverExceedTwo() {
        var slots = UploadSlots(limit: 2)
        #expect(slots.acquireForLane() == true)
        #expect(slots.acquireForLane() == true)
        #expect(slots.acquireForLane() == false)
        slots.release()
        #expect(slots.acquireForLane() == true)
    }

    @Test func activeLimitCapsLanesDuringWarmupOrBackoff() {
        var slots = UploadSlots(limit: 2)
        #expect(slots.acquireForLane(activeLimit: 1) == true)
        #expect(slots.acquireForLane(activeLimit: 1) == false)
        slots.release()
        #expect(slots.acquireForLane(activeLimit: 2) == true)
        #expect(slots.acquireForLane(activeLimit: 2) == true)
    }

    @Test func adaptivePacingWarmsUpAndRecoversFromFloodWait() {
        var pacing = UploadPacing()
        // Healthy established session stays at full speed (2 lanes, 1.5 s).
        #expect(pacing.spacing(freshSession: false) == 1.5)
        #expect(pacing.maxConcurrent(freshSession: false) == 2)

        // Fresh login session starts gently (1 lane, 2.5 s) for the first 8 sends, then ramps to full speed.
        #expect(pacing.spacing(freshSession: true) == 2.5)
        #expect(pacing.maxConcurrent(freshSession: true) == 1)
        for _ in 0..<UploadPacing.warmupSends { pacing.recordSendSuccess(freshSession: true) }
        #expect(pacing.spacing(freshSession: true) == 1.5)
        #expect(pacing.maxConcurrent(freshSession: true) == 2)

        // FLOOD_WAIT steps spacing up and drops to 1 lane; 10 clean sends step it back down.
        pacing.recordFloodWait()
        #expect(pacing.spacing(freshSession: false) == 3.0)
        #expect(pacing.maxConcurrent(freshSession: false) == 1)
        pacing.recordFloodWait()
        #expect(pacing.spacing(freshSession: false) == 5.0)
        for _ in 0..<UploadPacing.recoverySends { pacing.recordSendSuccess(freshSession: false) }
        #expect(pacing.spacing(freshSession: false) == 3.0)
        for _ in 0..<UploadPacing.recoverySends { pacing.recordSendSuccess(freshSession: false) }
        #expect(pacing.spacing(freshSession: false) == 1.5)
        #expect(pacing.maxConcurrent(freshSession: false) == 2)

        #expect(UploadPacing.formatWait(seconds: 45) == "in 45 s")
        #expect(UploadPacing.formatWait(seconds: 60) == "in 1 min")
        #expect(UploadPacing.formatWait(seconds: 2213) == "in 37 min")
    }
}

@Suite struct RunStopTests {
    @Test func diskFullStopsTheRunOnlyWhenNearlyFull() {
        #expect(RunStopClassifier.diskFullStopsRun(freeBytes: 10 << 20, margin: 200 << 20))
        #expect(!RunStopClassifier.diskFullStopsRun(freeBytes: 5 << 30, margin: 200 << 20), "one big file fails alone")
        #expect(!RunStopClassifier.diskFullStopsRun(freeBytes: nil, margin: 200 << 20))
        #expect(RunStopClassifier.fileDoesNotFitMessage == "Not enough space for this file.")
    }

    @Test func revokedSessionStopsTheRun() {
        #expect(RunStopClassifier.cause(code: 401, message: "SESSION_REVOKED") == .sessionEnded)
        #expect(RunStopClassifier.cause(code: 401, message: "Unauthorized") == .sessionEnded)
        #expect(RunStopClassifier.cause(code: 400, message: "AUTH_KEY_UNREGISTERED") == .sessionEnded)
    }

    @Test func unusableChannelStopsTheRun() {
        #expect(RunStopClassifier.cause(code: 403, message: "CHAT_WRITE_FORBIDDEN") == .channelUnavailable)
        #expect(RunStopClassifier.cause(code: 400, message: "CHANNEL_PRIVATE") == .channelUnavailable)
        #expect(RunStopClassifier.cause(code: 403, message: "USER_BANNED_IN_CHANNEL") == .channelUnavailable)
    }

    @Test func fileLevelAndTemporaryErrorsDoNotStopTheRun() {
        #expect(RunStopClassifier.cause(code: 429, message: "Too Many Requests: retry after 30") == nil)
        #expect(RunStopClassifier.cause(code: 400, message: "FLOOD_WAIT_30") == nil)
        #expect(RunStopClassifier.cause(code: 500, message: "Internal Server Error") == nil)
        #expect(RunStopClassifier.cause(code: 400, message: "FILE_PARTS_INVALID") == nil)
        #expect(RunStopClassifier.cause(code: -1, message: "Connection timeout") == nil)
    }

    @Test func diskFullIsRecognised() {
        #expect(RunStopClassifier.isDiskFull(domain: "NSCocoaErrorDomain", code: 640))
        #expect(RunStopClassifier.isDiskFull(domain: "NSPOSIXErrorDomain", code: 28))
        #expect(!RunStopClassifier.isDiskFull(domain: "NSCocoaErrorDomain", code: 260))
        #expect(!RunStopClassifier.isDiskFull(domain: "NSPOSIXErrorDomain", code: 2))
    }

    @Test func everyCauseHasAPlainMessage() {
        let all = [RunStopCause.sessionEnded, .channelUnavailable, .deviceStorageFull, .storageFull]
        for c in all {
            #expect(c.message(for: .telegram) == c.message)
            #expect(c.actionLabel(for: .telegram) == c.actionLabel)
            // Non-Telegram libraries never read "Telegram".
            for kind: StorageKind? in [.drive, .lelvoCloud, nil] {
                #expect(!c.message(for: kind).contains("Telegram") && !c.message(for: kind).contains("!"))
            }
            #expect(c.actionLabel(for: .drive) != "Sign in again")
        }
        #expect(RunStopCause.sessionEnded.actionLabel(for: .drive) == "Sign in to Google again")
        #expect(RunStopCause.storageFull.actionLabel == nil)
        for c in all {
            #expect(!c.message.isEmpty)
            #expect(!c.message.contains("!"))
            if let action = c.actionLabel {
                #expect(!action.isEmpty)
                #expect(!action.contains("!"))
            }
        }
        #expect(RunStopCause.sessionEnded.actionLabel == "Sign in again")
        #expect(RunStopCause.channelUnavailable.actionLabel == "Open library settings")
        #expect(RunStopCause.deviceStorageFull.actionLabel == nil)
    }
}

@Suite("Hashing cancellation")
struct HashCancellationTests {
    @Test func cancelledTaskStopsHashing() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hash-cancel-\(UUID().uuidString)")
        try Data(count: 3 << 20).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task<String, Error> {
            while !Task.isCancelled { await Task.yield() }
            return try Deduplicator.sha256(of: url)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Deduplicator.sha256(of: url).count == 64)
    }
}

/// Parts kept for a resumed Drive upload must be exactly the bytes the session started with.
@Suite struct KeptPartTests {
    let salt = Data(repeating: 7, count: 16)
    var after: FileCrypto.ResumePoint { .init(cipherOffset: 100, chunkSize: 4, fileSalt: salt, nonce: nil, plaintextHash: "h") }
    func kept(base: Int64 = 0, encrypted: Bool = true) -> KeptPart {
        KeptPart(size: 100, sha256: String(repeating: "a", count: 64), base: base, partCount: 2, plaintextHash: "h",
                 encrypted: encrypted, fileSalt: salt, after: after)
    }

    @Test func firstPartMatchesOnlyAFreshStart() {
        #expect(kept().matches(size: 100, base: 0, partCount: 2, plaintextHash: "h", encrypted: true, continuing: nil))
        #expect(!kept().matches(size: 100, base: 0, partCount: 2, plaintextHash: "other", encrypted: true, continuing: nil))
        #expect(!kept().matches(size: 99, base: 0, partCount: 2, plaintextHash: "h", encrypted: true, continuing: nil))
        #expect(!kept().matches(size: 100, base: 0, partCount: 3, plaintextHash: "h", encrypted: true, continuing: nil))
    }

    @Test func laterPartMustContinueTheSameCiphertext() {
        let k = kept(base: 100)
        #expect(k.matches(size: 100, base: 100, partCount: 2, plaintextHash: "h", encrypted: true, continuing: after))
        let otherSalt = FileCrypto.ResumePoint(cipherOffset: 100, chunkSize: 4, fileSalt: Data(repeating: 9, count: 16),
                                               nonce: nil, plaintextHash: "h")
        #expect(!k.matches(size: 100, base: 100, partCount: 2, plaintextHash: "h", encrypted: true, continuing: otherSalt))
        #expect(!k.matches(size: 100, base: 100, partCount: 2, plaintextHash: "h", encrypted: true, continuing: nil))
    }

    @Test func saveLoadRemoveAndPrune() throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("kept-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let part = staging.appendingPathComponent("p")
        try Data(repeating: 1, count: 100).write(to: part)
        let key = KeptPart.Key(itemId: "1b4e28ba-2fa1-11d2-883f-0016d3cca427", role: "o", index: 0)
        let moved = try KeptPart.save(part, key: key, in: staging, record: kept())
        #expect(moved == KeptPart.url(key, in: staging))
        #expect(KeptPart.load(key, in: staging) == kept())
        // A part file cut short (the disk, a crash) is never offered.
        try Data(repeating: 1, count: 50).write(to: moved)
        #expect(KeptPart.load(key, in: staging) == nil)
        KeptPart.prune(in: staging, now: Date().addingTimeInterval(KeptPart.maxAge + 60))
        #expect(!FileManager.default.fileExists(atPath: moved.path))
    }

    @Test func opaqueNamesSayNothing() {
        let n = KeptPart.opaqueName()
        #expect(n.count == 35 && n.hasSuffix(".cg"))
        #expect(n.dropLast(3).allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }
}

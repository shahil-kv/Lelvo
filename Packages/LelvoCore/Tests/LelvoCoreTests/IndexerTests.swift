import Foundation
import Testing
import LelvoCore

@Suite struct LibraryIndexerTests {
    let id = "0b7c0e3e-6f1e-4c55-9a33-1f3f0c0a9d10"

    func msg(_ mid: Int64, role: CaptionMeta.Role = .original, kind: CaptionMeta.Kind = .photo, part: [Int64]? = nil, size: Int64 = 100, th: String? = nil) -> CloudMessage {
        var m = CaptionMeta(id: id, role: role, kind: kind, sha256: String(repeating: role == .original ? "a" : "b", count: 64),
                            name: role == .pairedVideo ? "IMG_1.MOV" : "IMG_1.HEIC", size: 1000)
        m.t = 1_700_000_000
        m.g = [1.5, 2.5]
        m.p = part
        m.th = th
        return CloudMessage(messageId: mid, meta: m, fileId: "f\(mid)", uniqueId: "u\(mid)", size: size)
    }

    @Test func driveObjectsIndexByRefAndKeepTheFirstInOrder() throws {
        // A Drive listing: messageId is only the place in object order (CLOUD_FORMAT §10.4).
        func drive(_ rank: Int64, _ fileId: String) -> CloudMessage {
            let m = msg(rank)
            return CloudMessage(messageId: rank, meta: m.meta, fileId: "", uniqueId: "", size: 100,
                                objectRef: ObjectRef(provider: .drive, id: fileId))
        }
        let r = LibraryIndexer.build([drive(2, "later-copy"), drive(1, "first-copy")])
        #expect(r.items.count == 1)
        #expect(r.orphanMessageIds == [2])
        let part = try #require(r.items[0].cloudParts?["o"]?.first)
        #expect(part.provider == .drive && part.objectId == "first-copy")
        // A rank is never stored as a message id: it means nothing in the next listing.
        #expect(part.messageId == 0)
        #expect(part.ref == ObjectRef(provider: .drive, id: "first-copy"))
    }

    /// EDGE_CASES F9: files deleted in Drive outside Lelvo, matched by object id (Drive parts have no message id).
    @Test func driveFilesDeletedOutsideLelvoUpdateTheirItemsOnly() throws {
        func drive(_ role: CaptionMeta.Role, _ fileId: String, item: String) -> CloudMessage {
            var m = msg(0, role: role).meta
            m.id = item
            return CloudMessage(messageId: 0, meta: m, fileId: "", uniqueId: "", size: 100, objectRef: ObjectRef(provider: .drive, id: fileId))
        }
        let items = LibraryIndexer.build([drive(.original, "a-o", item: "a"), drive(.thumbnail, "a-t", item: "a"),
                                          drive(.original, "b-o", item: "b"), drive(.thumbnail, "b-t", item: "b")]).items
        var a = try #require(items.first { $0.id == "a" })
        let b = try #require(items.first { $0.id == "b" })
        a.localIdentifier = "asset-a"
        // B's thumbnail went: B keeps its original; A is untouched although every part has message id 0.
        #expect(LibraryIndexer.afterDeleting(objects: ["b-t"], from: a) == .unchanged)
        let bOutcome = LibraryIndexer.afterDeleting(objects: ["b-t"], from: b)
        guard case .update(let bAfter) = bOutcome else { Issue.record("expected update, got \(bOutcome)"); return }
        #expect(bAfter.parts("t").isEmpty && bAfter.parts("o").first?.objectId == "b-o")
        // A's original went; it is still on the phone, so it is backed up again rather than forgotten.
        guard case .update(let aAfter) = LibraryIndexer.afterDeleting(objects: ["a-o"], from: a) else { Issue.record("expected update"); return }
        #expect(aAfter.status == .failed && aAfter.cloudParts == nil && aAfter.localIdentifier == "asset-a")
        // A cloud-only item whose original went is removed from the index.
        #expect(LibraryIndexer.afterDeleting(objects: ["b-o"], from: b) == .remove)
    }

    @Test func libraryLocationsRoundTripAndKeepTelegramKeys() throws {
        let tg = LibraryLocation.telegram(chatId: -1001234567890)
        let dr = LibraryLocation.drive(folderId: "folder-1", libraryId: "0123456789abcdef0123456789abcdef")
        for loc in [tg, dr] {
            #expect(try JSONDecoder().decode(LibraryLocation.self, from: JSONEncoder().encode(loc)) == loc)
        }
        // Telegram keeps the bare chat id existing installs saved their per-library state under.
        #expect(tg.key == "-1001234567890")
        #expect(dr.key == "drive:0123456789abcdef0123456789abcdef")
        #expect(tg.telegramChatId == -1001234567890 && dr.telegramChatId == nil)
        // The folder may move; the tag is the identity.
        #expect(dr.isSameLibrary(as: .drive(folderId: "folder-2", libraryId: "0123456789abcdef0123456789abcdef")))
        // Never guessed: an unknown kind or a bad library id doesn't decode.
        #expect(throws: (any Error).self) { try JSONDecoder().decode(LibraryLocation.self, from: Data(#"{"kind":"s3","chatId":1}"#.utf8)) }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(LibraryLocation.self, from: Data(#"{"kind":"drive","folderId":"f","libraryId":"nope"}"#.utf8))
        }
    }

    @Test func theThumbHashInACaptionReachesTheItemAndSurvivesAMerge() throws {
        let built = LibraryIndexer.build([msg(10, th: "AAECAwQ=")]).items[0]
        #expect(built.thumbHash == "AAECAwQ=")
        // A later scan whose caption has none keeps what this device already had.
        var local = built
        local.thumbHash = "local-hash"
        var scanned = LibraryIndexer.build([msg(10)]).items[0]
        #expect(scanned.thumbHash == nil)
        scanned = scanned.keepingLocalState(from: local)
        #expect(scanned.thumbHash == "local-hash")
        // And a caption that has one wins over the local one.
        #expect(built.keepingLocalState(from: local).thumbHash == "AAECAwQ=")
    }

    @Test func rowsSavedBeforeThumbHashStillReadAndNewRowsKeepOldReadersWorking() throws {
        var item = LibraryIndexer.build([msg(10)]).items[0]
        let without = try JSONEncoder().encode(item)
        #expect(!String(decoding: without, as: UTF8.self).contains("thumbHash"), "absent when nil: old builds see the same row")
        #expect(try JSONDecoder().decode(MediaItem.self, from: without).thumbHash == nil)
        item.thumbHash = "AAECAwQ="
        let store = try LibraryStore(url: nil)
        try store.upsert([item])
        #expect(try store.item(id: item.id)?.thumbHash == "AAECAwQ=")
        // An old build reads a row that has the field: unknown keys are ignored by the decoder.
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        json["somethingFromTheFuture"] = 1
        #expect(try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json)).id == item.id)
    }

    @Test func singlePhotoIsComplete() {
        let r = LibraryIndexer.build([msg(10)])
        #expect(r.items.count == 1)
        let item = r.items[0]
        #expect(item.status == .backedUp)
        #expect(item.parts("o").map(\.messageId) == [10])
        #expect(item.latitude == 1.5)
        #expect(item.creationDate == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(r.orphanMessageIds.isEmpty)
    }

    @Test func duplicatesKeepLowestMessageId() {
        let r = LibraryIndexer.build([msg(30), msg(10), msg(20)])
        #expect(r.items[0].parts("o").map(\.messageId) == [10])
        #expect(r.orphanMessageIds == [20, 30])
    }

    @Test func editedVersionIsRequiredWhenDeclared() {
        var om = msg(1).meta
        om.ed = 1
        let original = CloudMessage(messageId: 1, meta: om, fileId: "f1", uniqueId: "u1", size: 100)
        let missing = LibraryIndexer.build([original])
        #expect(missing.items[0].hasEdit == true)
        #expect(missing.items[0].status == .failed)

        var em = msg(2, role: .edited).meta
        em.n = "FullSizeRender.heic"
        em.s = 900
        let edited = CloudMessage(messageId: 2, meta: em, fileId: "f2", uniqueId: "u2", size: 100)
        let complete = LibraryIndexer.build([original, edited])
        #expect(complete.items[0].status == .backedUp)
        #expect(complete.items[0].editedFilename == "FullSizeRender.heic")
        #expect(complete.items[0].editedSize == 900)
        #expect(complete.items[0].parts("e").map(\.messageId) == [2])
    }

    @Test func uneditedItemNeedsNoEditedVersion() {
        let r = LibraryIndexer.build([msg(1)])
        #expect(r.items[0].hasEdit != true)
        #expect(r.items[0].status == .backedUp)
    }

    @Test func livePhotoNeedsPairedVideo() {
        let incomplete = LibraryIndexer.build([msg(1, kind: .live)])
        #expect(incomplete.items[0].status == .failed)
        let complete = LibraryIndexer.build([msg(1, kind: .live), msg(2, role: .pairedVideo, kind: .live)])
        #expect(complete.items[0].status == .backedUp)
        #expect(complete.items[0].kind == .livePhoto)
        #expect(complete.items[0].pairedVideoFilename == "IMG_1.MOV")
        #expect(complete.items[0].allMessageIds == [1, 2])
    }

    @Test func splitPartsMustAllBePresent() {
        let ps: Int64 = 1999 * 1_048_576
        let missing = LibraryIndexer.build([msg(1, kind: .video, part: [0, 3, ps]), msg(3, kind: .video, part: [2, 3, ps])])
        #expect(missing.items[0].status == .failed)
        let all = LibraryIndexer.build([msg(3, kind: .video, part: [2, 3, ps]), msg(1, kind: .video, part: [0, 3, ps]),
                                        msg(2, kind: .video, part: [1, 3, ps])])
        #expect(all.items[0].status == .backedUp)
        #expect(all.items[0].parts("o").map(\.messageId) == [1, 2, 3])
    }

    @Test func encryptedItemsRequireThumbnail() {
        var o = msg(1)
        var meta = o.meta
        meta.e = 1
        o = CloudMessage(messageId: 1, meta: meta, fileId: "f", uniqueId: "u", size: 1)
        #expect(LibraryIndexer.build([o]).items[0].status == .failed)
        var t = msg(2, role: .thumbnail).meta
        t.e = 1
        let r = LibraryIndexer.build([o, CloudMessage(messageId: 2, meta: t, fileId: "t", uniqueId: "t", size: 1)])
        #expect(r.items[0].status == .backedUp)
    }

    @Test func jobViewMapsStatus() {
        var item = LibraryIndexer.build([msg(1)]).items[0]
        #expect(item.job.state == .verified)
        item.job = JobMachine.reduce(JobStatus(), .start)
        #expect(item.status == .uploading)
    }

    @Test func fastVersionScannedLaterKeepsTheOriginal() {
        // The original is known locally; a recent scan only sees the fast version uploaded afterwards.
        let item = LibraryIndexer.build([msg(10, kind: .video, size: 1000)]).items[0]
        var fast = CaptionMeta(id: id, role: .smoothPreview, kind: .video, sha256: String(repeating: "f", count: 64),
                               name: "IMG_1-fast.mp4", size: 100)
        fast.wh = [1920, 1080]
        let new = CloudMessage(messageId: 20, meta: fast, fileId: "f20", uniqueId: "u20", size: 100)
        let rebuilt = LibraryIndexer.build(LibraryIndexer.knownMessages(of: item, excluding: [20]) + [new]).items[0]
        #expect(rebuilt.filename == item.filename)
        #expect(rebuilt.fileSize == item.fileSize)
        #expect(rebuilt.sha256 == item.sha256)
        #expect(rebuilt.roleHashes?["sp"] == String(repeating: "f", count: 64))
        #expect(rebuilt.hasStreamingCopy)
        #expect(rebuilt.status == .backedUp)
    }

    // MARK: Deletes from another device

    @Test func deletingTheOnlyMessageOfAPhoneLinkedItemAsksForARetry() {
        var item = LibraryIndexer.build([msg(10)]).items[0]
        item.localIdentifier = "asset-1"
        guard case .update(let missing) = LibraryIndexer.afterDeleting([10], from: item) else { Issue.record("expected update"); return }
        #expect(missing.status == .failed)
        #expect(missing.cloudParts == nil)
        #expect(missing.localIdentifier == "asset-1")
    }

    @Test func deletingACloudOnlyOrTrashedItemRemovesIt() {
        let item = LibraryIndexer.build([msg(10)]).items[0]
        #expect(LibraryIndexer.afterDeleting([10], from: item) == .remove)
        var trashed = item
        trashed.status = .trashed
        #expect(LibraryIndexer.afterDeleting([10], from: trashed) == .remove)
    }

    @Test func deletingOnePartLeavesTheItemIncomplete() {
        var item = LibraryIndexer.build([msg(10, part: [0, 2, 100]), msg(11, part: [1, 2, 100])]).items[0]
        item.localIdentifier = "asset-1"
        #expect(item.status == .backedUp)
        guard case .update(let rebuilt) = LibraryIndexer.afterDeleting([11], from: item) else { Issue.record("expected update"); return }
        #expect(rebuilt.status == .failed)
        #expect(rebuilt.parts("o").map(\.messageId) == [10])
        #expect(rebuilt.localIdentifier == "asset-1")
    }

    @Test func deletingAnOptionalRoleKeepsTheItemBackedUpAndInTheTrash() {
        var item = LibraryIndexer.build([msg(10), msg(20, role: .thumbnail)]).items[0]
        item.status = .trashed
        item.trashedAt = Date(timeIntervalSince1970: 1_800_000_000)
        guard case .update(let rebuilt) = LibraryIndexer.afterDeleting([20], from: item) else { Issue.record("expected update"); return }
        #expect(rebuilt.parts("t").isEmpty)
        #expect(rebuilt.status == .trashed)
        #expect(rebuilt.trashedAt == item.trashedAt)
    }

    @Test func otherMessagesAndItemsBeingUploadedAreLeftAlone() {
        var item = LibraryIndexer.build([msg(10)]).items[0]
        #expect(LibraryIndexer.afterDeleting([99], from: item) == .unchanged)
        item.status = .uploading
        #expect(LibraryIndexer.afterDeleting([10], from: item) == .unchanged)
    }
}

@Suite struct ScanPagingTests {
    /// Phase 2: the scan pages through `StorageProvider.list`. Only a nil cursor is the end; an empty page that still
    /// has a cursor goes on, and a cursor that isn't a message id stops the scan early instead of finishing it.
    @Test func providerCursorMapsToTelegramPaging() {
        #expect(ScanPaging.nextFromMessageId(nil, from: 500) == 0)
        #expect(ScanPaging.nextFromMessageId(ListCursor("420"), from: 500) == 420)
        var paging = ScanPaging()
        #expect(paging.step(from: 500, nextFromMessageId: ScanPaging.nextFromMessageId(ListCursor("420"), from: 500), pageWasEmpty: true) == .next(420))
        let bad = ScanPaging.nextFromMessageId(ListCursor("not-a-message"), from: 420)
        #expect(paging.step(from: 420, nextFromMessageId: bad, pageWasEmpty: false) == .gaveUp)
    }

    @Test func zeroNextIdIsTheOnlyRealEnd() {
        var paging = ScanPaging()
        #expect(paging.step(from: 0, nextFromMessageId: 500, pageWasEmpty: false) == .next(500))
        #expect(paging.step(from: 500, nextFromMessageId: 0, pageWasEmpty: false) == .finished)
        var empty = ScanPaging()
        #expect(empty.step(from: 0, nextFromMessageId: 0, pageWasEmpty: true) == .finished)
    }

    @Test func anEmptyPageBeforeTheEndKeepsGoing() {
        var paging = ScanPaging()
        #expect(paging.step(from: 0, nextFromMessageId: 900, pageWasEmpty: true) == .next(900))
        #expect(paging.step(from: 900, nextFromMessageId: 800, pageWasEmpty: false) == .next(800))
        #expect(paging.step(from: 800, nextFromMessageId: 0, pageWasEmpty: false) == .finished)
    }

    @Test func tooManyEmptyPagesOrNoProgressGivesUpNotFinished() {
        var paging = ScanPaging()
        var from: Int64 = 1000
        for _ in 0..<ScanPaging.maxEmptyPagesInARow {
            let next = from - 1
            #expect(paging.step(from: from, nextFromMessageId: next, pageWasEmpty: true) == .next(next))
            from = next
        }
        #expect(paging.step(from: from, nextFromMessageId: from - 1, pageWasEmpty: true) == .gaveUp)
        var stuck = ScanPaging()
        #expect(stuck.step(from: 700, nextFromMessageId: 700, pageWasEmpty: false) == .gaveUp)
    }

    @Test func aPageWithMessagesResetsTheEmptyCount() {
        var paging = ScanPaging()
        _ = paging.step(from: 10, nextFromMessageId: 9, pageWasEmpty: true)
        _ = paging.step(from: 9, nextFromMessageId: 8, pageWasEmpty: true)
        _ = paging.step(from: 8, nextFromMessageId: 7, pageWasEmpty: false)
        #expect(paging.step(from: 7, nextFromMessageId: 6, pageWasEmpty: true) == .next(6))
    }
}

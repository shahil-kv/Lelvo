import Foundation
import Testing
@testable import LelvoCore

@Suite struct FastCopyCleanupTests {
    private func makeVideo(id: String = "v1", status: ItemStatus = .backedUp,
                           origParts: [RemoteFile] = [RemoteFile(messageId: 10, fileId: "o1", fileUniqueId: "uo1", size: 50_000_000)],
                           expectedOrig: Int = 1,
                           spParts: [RemoteFile] = [RemoteFile(messageId: 11, fileId: "sp1", fileUniqueId: "usp1", size: 2_000_000)],
                           hasEdit: Bool = false,
                           editParts: [RemoteFile] = [],
                           expectedEdit: Int = 1,
                           thumbParts: [RemoteFile] = [RemoteFile(messageId: 12, fileId: "t1", fileUniqueId: "ut1", size: 20_000)]) -> MediaItem {
        var item = MediaItem(id: id, localIdentifier: nil, sha256: "abc", filename: "VID.MOV", kind: .video, creationDate: nil, fileSize: 50_000_000, status: status)
        item.duration = 20
        if !origParts.isEmpty { item.setParts(origParts, role: "o", expected: expectedOrig) }
        if !spParts.isEmpty { item.setParts(spParts, role: "sp", expected: spParts.count) }
        if !thumbParts.isEmpty { item.setParts(thumbParts, role: "t", expected: thumbParts.count) }
        if hasEdit {
            item.hasEdit = true
            item.editedSize = 48_000_000
            if !editParts.isEmpty { item.setParts(editParts, role: "e", expected: expectedEdit) }
        }
        return item
    }

    @Test func returnsOnlySpRefsWhenOriginalIsComplete() {
        let video = makeVideo()
        let refs = FastCopyCleanupPlanner.removableRefs(for: video)
        #expect(refs == [ObjectRef(provider: .telegram, id: "11")])
        #expect(FastCopyCleanupPlanner.removableBytes(for: video) == 2_000_000)
    }

    @Test func refusesWhenOriginalIsIncompleteOrMissing() {
        let incomplete = makeVideo(expectedOrig: 2)
        #expect(FastCopyCleanupPlanner.removableRefs(for: incomplete).isEmpty)

        let missingOrig = makeVideo(origParts: [])
        #expect(FastCopyCleanupPlanner.removableRefs(for: missingOrig).isEmpty)
    }

    @Test func refusesWhenEditedVideoEditIsIncomplete() {
        let missingEdit = makeVideo(hasEdit: true, editParts: [])
        #expect(FastCopyCleanupPlanner.removableRefs(for: missingEdit).isEmpty)

        let partialEdit = makeVideo(hasEdit: true,
                                    editParts: [RemoteFile(messageId: 20, fileId: "e1", fileUniqueId: "ue1", size: 48_000_000)],
                                    expectedEdit: 2)
        #expect(FastCopyCleanupPlanner.removableRefs(for: partialEdit).isEmpty)

        let completeEdit = makeVideo(hasEdit: true,
                                     editParts: [RemoteFile(messageId: 20, fileId: "e1", fileUniqueId: "ue1", size: 48_000_000)],
                                     expectedEdit: 1)
        #expect(FastCopyCleanupPlanner.removableRefs(for: completeEdit) == [ObjectRef(provider: .telegram, id: "11")])
    }

    @Test func refusesWhenSpRefCollidesWithAnyProtectedRole() {
        let collidesWithOrig = makeVideo(
            origParts: [RemoteFile(messageId: 0, fileId: "", fileUniqueId: "", size: 50_000_000, provider: .drive, objectId: "drive-orig")],
            spParts: [RemoteFile(messageId: 0, fileId: "", fileUniqueId: "", size: 2_000_000, provider: .drive, objectId: "drive-orig")]
        )
        #expect(FastCopyCleanupPlanner.removableRefs(for: collidesWithOrig).isEmpty)

        let collidesWithThumb = makeVideo(
            spParts: [RemoteFile(messageId: 12, fileId: "t1", fileUniqueId: "ut1", size: 20_000)],
            thumbParts: [RemoteFile(messageId: 12, fileId: "t1", fileUniqueId: "ut1", size: 20_000)]
        )
        #expect(FastCopyCleanupPlanner.removableRefs(for: collidesWithThumb).isEmpty)
    }

    @Test func ignoresPhotosAndUnbackedUpVideos() {
        var photo = MediaItem(id: "p1", localIdentifier: nil, sha256: "def", filename: "IMG.HEIC", kind: .photo, creationDate: nil, fileSize: 3_000_000, status: .backedUp)
        photo.setParts([RemoteFile(messageId: 1, fileId: "o", fileUniqueId: "uo", size: 3_000_000)], role: "o", expected: 1)
        photo.setParts([RemoteFile(messageId: 2, fileId: "sp", fileUniqueId: "usp", size: 500_000)], role: "sp", expected: 1)
        #expect(FastCopyCleanupPlanner.removableRefs(for: photo).isEmpty)

        let queued = makeVideo(status: .queued)
        #expect(FastCopyCleanupPlanner.removableRefs(for: queued).isEmpty)
    }

    @Test func storageBreakdownSeparatesOriginalsPreviewsAndFastCopies() {
        let video = makeVideo()
        var photo = MediaItem(id: "p1", localIdentifier: nil, sha256: "ghi", filename: "IMG.DNG", kind: .photo, creationDate: nil, fileSize: 20_000_000, status: .backedUp)
        photo.setParts([RemoteFile(messageId: 30, fileId: "po", fileUniqueId: "upo", size: 20_000_000)], role: "o", expected: 1)
        photo.setParts([RemoteFile(messageId: 31, fileId: "pt", fileUniqueId: "upt", size: 25_000)], role: "t", expected: 1)
        photo.setParts([RemoteFile(messageId: 32, fileId: "pd", fileUniqueId: "upd", size: 300_000)], role: "d", expected: 1)

        let b = CloudStorageBreakdown.compute(from: [video, photo])
        #expect(b.videoCount == 1 && b.videoBytes == 50_000_000)
        #expect(b.photoCount == 1 && b.photoBytes == 20_000_000)
        #expect(b.previewBytes == 345_000)
        #expect(b.fastVideoCount == 1 && b.fastVideoBytes == 2_000_000)
    }
}

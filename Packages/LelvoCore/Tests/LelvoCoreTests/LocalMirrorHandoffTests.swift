import Foundation
import Testing
@testable import LelvoCore

struct LocalMirrorHandoffTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("handoff-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func stagesAndTakesExactMatchingEncryptedPart() throws {
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }

        let payload = Data(repeating: 0xAB, count: 4096)
        let src = staging.appendingPathComponent("part0.cgfe")
        try payload.write(to: src)

        let staged = LocalMirrorHandoff.stage(
            from: src, itemId: "item-1", role: "o", partIndex: 0,
            expectedSize: Int64(payload.count), in: staging, minFreeSpaceBytes: 0
        )
        #expect(staged == true)
        #expect(!FileManager.default.fileExists(atPath: src.path))
        #expect(LocalMirrorHandoff.currentBytes(in: staging) == Int64(payload.count))

        let dst = staging.appendingPathComponent("consumed.cgfe")
        let taken = LocalMirrorHandoff.take(
            itemId: "item-1", role: "o", partIndex: 0,
            expectedSize: Int64(payload.count), to: dst, in: staging
        )
        #expect(taken == true)
        #expect(try Data(contentsOf: dst) == payload)
        #expect(LocalMirrorHandoff.currentBytes(in: staging) == 0)

        // Second take returns false (already consumed).
        let second = LocalMirrorHandoff.take(
            itemId: "item-1", role: "o", partIndex: 0,
            expectedSize: Int64(payload.count), to: dst, in: staging
        )
        #expect(second == false)
    }

    @Test func rejectsSizeMismatchAndDropsStaleCacheEntry() throws {
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }

        let payload = Data(repeating: 0xCD, count: 2048)
        let src = staging.appendingPathComponent("part0.cgfe")
        try payload.write(to: src)

        #expect(LocalMirrorHandoff.stage(
            from: src, itemId: "item-2", role: "o", partIndex: 0,
            expectedSize: Int64(payload.count), in: staging, minFreeSpaceBytes: 0
        ))

        let dst = staging.appendingPathComponent("wrong-size.cgfe")
        let taken = LocalMirrorHandoff.take(
            itemId: "item-2", role: "o", partIndex: 0,
            expectedSize: 9999, to: dst, in: staging
        )
        #expect(taken == false)
        #expect(!FileManager.default.fileExists(atPath: dst.path))
        // Stale entry is cleaned up automatically on mismatch.
        #expect(LocalMirrorHandoff.currentBytes(in: staging) == 0)
    }

    @Test func evictsOldestPartsWhenCapIsReachedWithoutFailing() throws {
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }

        let chunk = Data(repeating: 0xEF, count: 1000)
        for i in 0..<3 {
            let src = staging.appendingPathComponent("p\(i).cgfe")
            try chunk.write(to: src)
            let ok = LocalMirrorHandoff.stage(
                from: src, itemId: "item-\(i)", role: "o", partIndex: 0,
                expectedSize: 1000, in: staging,
                maxTotalBytes: 2000, maxSinglePartBytes: 2000, minFreeSpaceBytes: 0
            )
            #expect(ok == true)
            // Ensure distinct mtimes so eviction order is deterministic.
            let target = LocalMirrorHandoff.fileURL(itemId: "item-\(i)", role: "o", partIndex: 0, in: staging)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: TimeInterval(1000 + i * 10))],
                ofItemAtPath: target.path
            )
        }

        // Cap is 2000 bytes: oldest (item-0) evicted, item-1 and item-2 remain.
        #expect(LocalMirrorHandoff.currentBytes(in: staging) == 2000)
        let dst = staging.appendingPathComponent("out.cgfe")
        #expect(!LocalMirrorHandoff.take(itemId: "item-0", role: "o", partIndex: 0, expectedSize: 1000, to: dst, in: staging))
        #expect(LocalMirrorHandoff.take(itemId: "item-2", role: "o", partIndex: 0, expectedSize: 1000, to: dst, in: staging))
    }

    @Test func clearAllWipesStagedFiles() throws {
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }

        let src = staging.appendingPathComponent("a.cgfe")
        try Data(repeating: 1, count: 512).write(to: src)
        #expect(LocalMirrorHandoff.stage(
            from: src, itemId: "item-clear", role: "sp", partIndex: 0,
            expectedSize: 512, in: staging, minFreeSpaceBytes: 0
        ))
        #expect(LocalMirrorHandoff.currentBytes(in: staging) == 512)

        LocalMirrorHandoff.clearAll(in: staging)
        #expect(LocalMirrorHandoff.currentBytes(in: staging) == 0)
    }

    @Test func skipsOversizedSinglePartAndLowFreeSpaceWithoutTouchingSource() throws {
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }

        let src = staging.appendingPathComponent("huge.cgfe")
        try Data(repeating: 7, count: 2048).write(to: src)

        // Larger than maxSinglePartBytes: must skip staging cleanly and leave source intact for caller cleanup.
        let oversized = LocalMirrorHandoff.stage(
            from: src, itemId: "huge-video", role: "o", partIndex: 0,
            expectedSize: 2048, in: staging,
            maxTotalBytes: 4096, maxSinglePartBytes: 1024, minFreeSpaceBytes: 0
        )
        #expect(oversized == false)
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(LocalMirrorHandoff.currentBytes(in: staging) == 0)

        // Impossible free-space requirement (Int64.max / 2): must skip staging cleanly so low-storage devices never fill up.
        let lowSpace = LocalMirrorHandoff.stage(
            from: src, itemId: "huge-video", role: "o", partIndex: 0,
            expectedSize: 2048, in: staging,
            maxTotalBytes: 4096, maxSinglePartBytes: 4096, minFreeSpaceBytes: Int64.max / 2
        )
        #expect(lowSpace == false)
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(LocalMirrorHandoff.currentBytes(in: staging) == 0)
    }
}

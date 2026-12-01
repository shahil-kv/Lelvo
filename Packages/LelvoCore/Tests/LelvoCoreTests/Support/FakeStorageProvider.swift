import Foundation
import LelvoCore

/// In-memory provider for the storage contract tests and, later, provider-conformance.json (D-003).
actor FakeStorageProvider: StorageProvider {
    nonisolated let kind: StorageKind
    nonisolated let limits: ProviderLimits

    private var header: LibraryHeaderRecord?
    private var objects: [String: (data: Data, stored: StoredObject)] = [:]
    private var order: [String] = []
    private var nextId = 1
    /// Every `put` as the provider received it: the "no plaintext leaves" check reads this.
    private(set) var received: [(name: String, meta: ObjectMeta, data: Data)] = []
    /// Makes the next put store this many bytes fewer, to test the size check.
    var truncateNextPut: Int64 = 0
    /// Thrown by the next call, then cleared.
    var failNext: StorageError?
    var now = Date(timeIntervalSince1970: 1_790_000_000)

    init(kind: StorageKind = .drive, limits: ProviderLimits = .init(parallelUploads: 2, maxObjectSize: 64 << 20, partSize: 8 << 20)) {
        self.kind = kind
        self.limits = limits
    }

    func setTruncateNextPut(_ n: Int64) { truncateNextPut = n }
    func setFailNext(_ e: StorageError?) { failNext = e }

    private func check() throws {
        if let e = failNext { failNext = nil; throw e }
    }

    func readHeader() async throws -> LibraryHeaderRecord? { try check(); return header }
    func setHeader(_ header: LibraryHeaderRecord?) { self.header = header }
    func title() async throws -> String { try check(); return "Lelvo Library" }

    func put(_ object: OutgoingObject, progress: @escaping @Sendable (Int64) -> Void) async throws -> StoredObject {
        try check()
        var data = try Data(contentsOf: object.file)
        received.append((object.name, object.meta, data))
        if truncateNextPut > 0 { data = data.prefix(max(0, data.count - Int(truncateNextPut))); truncateNextPut = 0 }
        progress(Int64(data.count))
        let id = String(nextId); nextId += 1
        let stored = StoredObject(ref: ObjectRef(provider: kind, id: id), size: Int64(data.count),
                                  sha256: nil, date: now, meta: object.meta)
        objects[id] = (data, stored)
        order.append(id)
        return stored
    }

    func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage {
        try check()
        let live = order.filter { objects[$0] != nil }
        let start = cursor.flatMap { c in live.firstIndex(of: c.value).map { $0 + 1 } } ?? 0
        let page = Array(live.dropFirst(start).prefix(pageSize))
        let next = start + page.count < live.count ? page.last.map(ListCursor.init) : nil
        return ObjectPage(objects: page.compactMap { objects[$0]?.stored }, next: next)
    }

    func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data {
        try check()
        guard let o = objects[ref.id] else { throw StorageError.notFound }
        let lower = Int(min(range.lowerBound, Int64(o.data.count))), upper = Int(min(range.upperBound, Int64(o.data.count)))
        return o.data.subdata(in: lower..<upper)
    }

    func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try check()
        guard let o = objects[ref.id] else { throw StorageError.notFound }
        try o.data.write(to: url)
        progress(Int64(o.data.count))
    }

    func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef> {
        try check()
        return Set(refs.filter { $0.provider == kind && objects[$0.id] != nil })
    }

    func describe(_ ref: ObjectRef) async throws -> ObjectInfo? {
        try check()
        guard ref.provider == kind, let o = objects[ref.id] else { return nil }
        return ObjectInfo(size: o.stored.size, sha256: o.stored.sha256)
    }

    func delete(_ refs: [ObjectRef]) async throws {
        try check()
        for r in refs { objects[r.id] = nil }
    }

    func account() async throws -> AccountSummary { try check(); return AccountSummary(displayName: "Test", freeBytes: 1 << 30) }
    func serverTime(timeout: TimeInterval) async -> Date? { (try? check()).map { now } }
    func signOut() async throws { try check() }
    private(set) var removed = false
    func removeLibrary() async throws {
        try check()
        objects.removeAll(); order.removeAll(); header = nil; removed = true
    }
}

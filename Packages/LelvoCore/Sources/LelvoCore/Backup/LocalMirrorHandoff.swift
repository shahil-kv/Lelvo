import Foundation

/// Bounded, best-effort local staging handoff for encrypted `.cgfe` parts between primary upload (`CloudUploader`)
/// and pipelined second-copy mirroring (`MultiCopyService`).
///
/// Safety invariants (AGENTS.md Rule 1):
/// - Purely a speed cache, NEVER a source of truth: primary backup is already confirmed before anything reads here,
///   and any miss, eviction, or size mismatch silently falls back to downloading from the primary cloud.
/// - Never slows down or fails primary uploads: if disk free space is low or the handoff cap is reached, oldest
///   entries are evicted or the part is skipped and primary proceeds at full speed.
/// - Always consumes (moves) the file on `take(...)`, and `clearAll(in:)` wipes leftovers on app launch and sign-out.
public enum LocalMirrorHandoff {
    public static let directoryName = "mc-handoff"
    /// Generous cap on spacious modern devices (≥ 6 GB RAM and ≥ 25 GB free): 1 GiB (~300–400 photos/ProRAWs).
    public static let highCapacityMaxTotalBytes: Int64 = 1024 << 20
    /// Balanced cap on normal devices (≥ 6 GB RAM and 10–25 GB free): 300 MiB.
    public static let defaultMaxTotalBytes: Int64 = 300 << 20
    /// Tighter cap on 4 GB RAM or lower-free-space devices (150 MiB) so iPhone XS/11 never feel storage pressure.
    public static let lowMemoryMaxTotalBytes: Int64 = 150 << 20
    /// Stage photos (including 48 MP ProRAW DNGs) and short clips locally (≤ 80 MiB on 6+ GB devices);
    /// larger videos always stream directly from the primary cloud.
    public static let defaultMaxSinglePartBytes: Int64 = 80 << 20
    /// Tighter per-part ceiling on ≤ 4 GB RAM / < 10 GB free devices (35 MiB) so large ProRAW/videos stay cloud-only.
    public static let lowMemoryMaxSinglePartBytes: Int64 = 35 << 20
    /// Never write handoff files when device free space is below 2 GiB.
    public static let defaultMinFreeSpaceBytes: Int64 = 2 << 30

    /// Chooses handoff disk caps dynamically based on device RAM and available free storage.
    public static func adaptiveLimits(in staging: URL) -> (maxTotalBytes: Int64, maxSinglePartBytes: Int64) {
        let ram = ProcessInfo.processInfo.physicalMemory
        let free = availableSpace(at: staging) ?? 0
        if ram <= 4_500_000_000 || free < (10 << 30) {
            return (lowMemoryMaxTotalBytes, lowMemoryMaxSinglePartBytes)
        }
        if free >= (25 << 30) {
            return (highCapacityMaxTotalBytes, defaultMaxSinglePartBytes)
        }
        return (defaultMaxTotalBytes, defaultMaxSinglePartBytes)
    }

    public static func adaptiveMaxTotalBytes(in staging: URL) -> Int64 {
        adaptiveLimits(in: staging).maxTotalBytes
    }

    private static let lock = NSLock()

    public static func directory(in staging: URL) -> URL {
        staging.appendingPathComponent(directoryName, isDirectory: true)
    }

    public static func fileURL(itemId: String, role: String, partIndex: Int, in staging: URL) -> URL {
        let safeId = sanitize(itemId)
        let safeRole = sanitize(role)
        return directory(in: staging).appendingPathComponent("\(safeId)__\(safeRole)__\(partIndex).cgfe")
    }

    /// Moves an already-confirmed encrypted `.cgfe` part into the bounded handoff cache so the secondary cloud
    /// can upload the exact same bytes immediately without re-downloading from the primary cloud.
    /// Returns `true` if `sourceURL` was moved into the handoff cache; `false` if skipped (caller deletes `sourceURL`).
    @discardableResult
    public static func stage(
        from sourceURL: URL,
        itemId: String,
        role: String,
        partIndex: Int,
        expectedSize: Int64,
        in staging: URL,
        maxTotalBytes: Int64 = defaultMaxTotalBytes,
        maxSinglePartBytes: Int64 = defaultMaxSinglePartBytes,
        minFreeSpaceBytes: Int64 = defaultMinFreeSpaceBytes
    ) -> Bool {
        guard expectedSize > 0, expectedSize <= maxSinglePartBytes, expectedSize <= maxTotalBytes else {
            return false
        }
        return lock.withLock {
            let fm = FileManager.default
            guard let actualSize = fileSize(at: sourceURL), actualSize == expectedSize else {
                return false
            }
            if minFreeSpaceBytes > 0, let free = availableSpace(at: staging), free < minFreeSpaceBytes + expectedSize {
                return false
            }
            let dir = directory(in: staging)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                var excluded = URLResourceValues()
                excluded.isExcludedFromBackup = true
                var mutableDir = dir
                try? mutableDir.setResourceValues(excluded)
            } catch {
                return false
            }

            let target = fileURL(itemId: itemId, role: role, partIndex: partIndex, in: staging)
            try? fm.removeItem(at: target)

            // Evict oldest cached parts until adding `expectedSize` fits under `maxTotalBytes`.
            evictToFit(incomingBytes: expectedSize, maxTotalBytes: maxTotalBytes, in: dir)

            do {
                try fm.moveItem(at: sourceURL, to: target)
                return true
            } catch {
                return false
            }
        }
    }

    /// Consumes a staged encrypted `.cgfe` part into `destinationURL` if present and matching `expectedSize` exactly.
    /// Returns `false` on any miss or size mismatch so the caller falls back cleanly to downloading from primary.
    @discardableResult
    public static func take(
        itemId: String,
        role: String,
        partIndex: Int,
        expectedSize: Int64,
        to destinationURL: URL,
        in staging: URL
    ) -> Bool {
        guard expectedSize > 0 else { return false }
        return lock.withLock {
            let fm = FileManager.default
            let src = fileURL(itemId: itemId, role: role, partIndex: partIndex, in: staging)
            guard fm.fileExists(atPath: src.path) else { return false }
            guard let actualSize = fileSize(at: src), actualSize == expectedSize else {
                try? fm.removeItem(at: src)
                return false
            }
            try? fm.removeItem(at: destinationURL)
            do {
                try fm.moveItem(at: src, to: destinationURL)
                return true
            } catch {
                try? fm.removeItem(at: src)
                return false
            }
        }
    }

    /// Total bytes currently held in the handoff directory.
    public static func currentBytes(in staging: URL) -> Int64 {
        lock.withLock {
            let dir = directory(in: staging)
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return 0 }
            return entries.reduce(Int64(0)) { sum, url in
                sum + (fileSize(at: url) ?? 0)
            }
        }
    }

    /// Removes all staged handoff files (called on app launch, library switch, sign-out, or reset).
    public static func clearAll(in staging: URL) {
        lock.withLock {
            try? FileManager.default.removeItem(at: directory(in: staging))
        }
    }

    // MARK: - Private

    private static func sanitize(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(cleaned.prefix(96))
    }

    private static func fileSize(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return nil }
        return Int64(size)
    }

    private static func availableSpace(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private static func evictToFit(incomingBytes: Int64, maxTotalBytes: Int64, in dir: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var items: [(url: URL, size: Int64, modified: Date)] = []
        var total: Int64 = 0
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? .distantPast
            items.append((url, size, modified))
            total += size
        }
        guard total + incomingBytes > maxTotalBytes else { return }
        items.sort { $0.modified < $1.modified }
        for entry in items {
            try? fm.removeItem(at: entry.url)
            total -= entry.size
            if total + incomingBytes <= maxTotalBytes { break }
        }
    }
}

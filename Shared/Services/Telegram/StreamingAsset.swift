import Foundation
import AVFoundation
import UniformTypeIdentifiers
import LelvoCore

/// Serves AVPlayer byte-range requests from Telegram through `MediaReader`, so videos start in a
/// second or two and seek instantly (including MOVs whose `moov` atom is at the end).
final class StreamingAsset: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "cgstream"

    let asset: AVURLAsset
    private let item: MediaItem
    private let role: String
    private let reader: MediaReader
    private let queue = DispatchQueue(label: "lelvo.streaming")
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// AVPlayer's requests not answered yet: where each starts and when it came, for the "not playing" log line.
    private var pending: [ObjectIdentifier: (offset: Int64, since: Date)] = [:]
    private var plaintextSize: Int64?
    private let opened = Date()
    private var firstDataLogged = false

    /// AVPlayer gets data in pieces of this size: small, so the first frame can show as soon as the start of the file
    /// arrives (at Telegram's ~1 MB/s a 1 MB piece alone took 1.5 s), and memory stays flat for multi-GB files.
    private static let slice: Int64 = 256 << 10
    private static let startSlice: Int64 = 64 << 10
    private static let startRegion: Int64 = 1 << 20

    init(item: MediaItem, role: String = "o", reader: MediaReader) {
        self.item = item
        self.role = role
        self.reader = reader
        let name = role == "pv" ? (item.pairedVideoFilename ?? "video.mov") : role == "e" ? (item.editedFilename ?? item.filename)
            : role == "sp" ? "copy.mp4" : item.filename
        let ext = (name as NSString).pathExtension.isEmpty ? "mov" : (name as NSString).pathExtension.lowercased()
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "item"
        // Unique per player: AVFoundation reuses state for an identical URL, so reopening a video whose
        // previous loader is gone failed with -11870 and took ~9 s to recover.
        parts.path = "/\(item.id)/\(UUID().uuidString)/\(role).\(ext)"
        let url = parts.url ?? URL(fileURLWithPath: "/\(item.id).\(ext)")
        asset = AVURLAsset(url: url)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
        reader.streamOpened(item, role: role)
        // Find the file while AVPlayer sets up, instead of when it first asks for data; the timing log shows each step
        // of a cold start (Telegram connection, file lookup, first data, first frame in `VideoTrace`).
        let title = item.filename, opened = self.opened
        Task.detached(priority: .userInitiated) { [reader, item, role] in
            try? await AppEnvironment.shared.waitForStorage(timeout: 30)
            let ready = Date().timeIntervalSince(opened)
            let lookup = await reader.warmUp(item, role: role)
            let provider = AppEnvironment.shared.usesTelegram ? "Telegram" : "Drive"
            appLog(String(format: "Video timing: %@ [%@]: %@ ready %.2f s, warmUp +%.2f s", title, role, provider, ready, lookup))
        }
    }

    deinit {
        cancel()
        reader.streamClosed(item, role: role)
    }

    /// "2 requests open, oldest at 1048629 for 12.3 s", or "no requests open" (the player isn't asking for data).
    var pendingSummary: String {
        lock.withLock {
            guard let oldest = pending.values.min(by: { $0.since < $1.since }) else { return "no requests open" }
            return String(format: "%d request%@ open, oldest at %lld for %.1f s", pending.count, pending.count == 1 ? "" : "s",
                          oldest.offset, Date().timeIntervalSince(oldest.since))
        }
    }

    /// Stops every request in flight now (they'd otherwise finish downloading before the asset goes away).
    func cancel() {
        lock.withLock { tasks.values.forEach { $0.cancel() } }
    }

    private var contentType: String {
        let ext = asset.url.pathExtension
        return UTType(filenameExtension: ext)?.identifier ?? UTType.quickTimeMovie.identifier
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let offset = loadingRequest.dataRequest?.requestedOffset ?? -1
        lock.withLock { pending[key] = (offset, Date()) }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.serve(loadingRequest)
                if !Task.isCancelled { loadingRequest.finishLoading() }
            } catch {
                // The player cancels requests when seeking or closing; only real failures are logged.
                if !(error is CancellationError) && !Task.isCancelled {
                    AppLog.shared.error("Streaming \(self.item.filename) failed: \(error.localizedDescription)")
                }
                if !Task.isCancelled { loadingRequest.finishLoading(with: error) }
            }
            self.lock.withLock {
                _ = self.tasks.removeValue(forKey: key)
                _ = self.pending.removeValue(forKey: key)
            }
        }
        lock.withLock { tasks[key] = task }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let task: Task<Void, Never>? = lock.withLock {
            pending[ObjectIdentifier(loadingRequest)] = nil
            return tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))
        }
        task?.cancel()
    }

    private func size() async throws -> Int64 {
        if let s = lock.withLock({ plaintextSize }) { return s }
        let s = try await reader.plaintextSize(item, role: role, streaming: true)
        lock.withLock { plaintextSize = s }
        return s
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) async throws {
        guard NetworkStatus.shared.isOnline else {
            if AppEnvironment.shared.usesTelegram { throw TDServiceError.notReady }
            throw StorageError.networkUnavailable
        }
        try await AppEnvironment.shared.waitForStorage(timeout: 30)
        let total = try await size()
        if let info = request.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = total
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else { return }
        let start = data.currentOffset != 0 ? data.currentOffset : data.requestedOffset
        let end = data.requestsAllDataToEndOfResource ? total : min(total, data.requestedOffset + Int64(data.requestedLength))
        var offset = start
        while offset < end {
            try Task.checkCancellation()
            let started = Date()
            // Small pieces at the start of a Telegram file (TDLib buffers ahead locally); on Google Drive each read is
            // an HTTPS Range call matching one 1 MiB CGFE chunk so AVPlayer gets bytes as soon as each chunk decrypts
            // (a 4 MiB slice stalled first playback for ~7 s on cellular).
            let isTelegram = AppEnvironment.shared.usesTelegram
            let piece: Int64 = isTelegram
                ? (offset < Self.startRegion ? Self.startSlice : Self.slice)
                : (1 << 20)
            let chunk = try await reader.read(item, role: role, range: offset ..< min(end, offset + piece), streaming: true)
            if chunk.isEmpty { break }
            StreamingThroughput.shared.record(bytes: chunk.count, seconds: Date().timeIntervalSince(started))
            data.respond(with: chunk)
            let first: Bool = lock.withLock {
                defer { firstDataLogged = true }
                return !firstDataLogged
            }
            if first {
                appLog(String(format: "Video timing: %@ [%@]: first data (%@ at %lld) after %.2f s",
                              item.filename, role, Format.bytes(Int64(chunk.count)), offset, Date().timeIntervalSince(opened)))
            }
            offset += Int64(chunk.count)
        }
    }
}

/// Download speed seen by playback, kept separately for Wi-Fi and mobile data, to choose a video quality.
final class StreamingThroughput: @unchecked Sendable {
    static let shared = StreamingThroughput()
    private let lock = NSLock()
    private var byNetwork: [Bool: ThroughputEstimator] = [:]

    func record(bytes: Int, seconds: TimeInterval) {
        let expensive = NetworkStatus.shared.isExpensive
        lock.withLock { byNetwork[expensive, default: ThroughputEstimator()].add(bytes: bytes, seconds: seconds) }
    }

    var bytesPerSecond: Double? {
        let expensive = NetworkStatus.shared.isExpensive
        return lock.withLock { byNetwork[expensive]?.bytesPerSecond }
    }
}

/// Which stored file plays for a cloud video.
enum VideoPlayback {
    /// The fast version (`sp`), or what the user sees in Photos: the edit when there is one, else the original.
    static func role(_ quality: VideoQuality, for item: MediaItem) -> String {
        if quality == .streamingCopy, item.hasStreamingCopy { return "sp" }
        return item.hasEdit == true && !item.parts("e").isEmpty ? "e" : "o"
    }

    /// Fast versions found to show the wrong picture (turned or stretched: built by an older encoder). Kept on this
    /// device only, so they open on the original at once instead of flashing the bad picture first.
    private static let brokenKey = "brokenFastVersions"
    static func isBrokenFastVersion(_ item: MediaItem) -> Bool {
        UserDefaults.standard.stringArray(forKey: brokenKey)?.contains(item.id) == true
    }
    static func markFastVersion(_ item: MediaItem, broken: Bool) {
        var ids = Set(UserDefaults.standard.stringArray(forKey: brokenKey) ?? [])
        if broken { ids.insert(item.id) } else { ids.remove(item.id) }
        UserDefaults.standard.set(Array(ids), forKey: brokenKey)
    }

    static func initialQuality(for item: MediaItem) -> VideoQuality {
        if isBrokenFastVersion(item) { return .original }
        return VideoQualityPolicy.initial(preference: Prefs.videoQuality, hasCopy: item.hasStreamingCopy,
                                   isExpensiveNetwork: NetworkStatus.shared.isExpensive,
                                   bytesPerSecond: StreamingThroughput.shared.bytesPerSecond,
                                   originalBitsPerSecond: item.originalBitsPerSecond)
    }
}

import CryptoKit
import Foundation
import LelvoCore

/// Protocol for any on-device semantic search model runner (MobileCLIP2 today; swappable to any future
/// CoreML model without touching the vector store, ranker, or UI).
protocol SemanticEmbeddingRunner: Sendable {
    var modelId: String { get }
    var dimensions: Int { get }
    func encodeImage(_ image: PlatformImage) async throws -> [Float]
    func encodeText(_ query: String) async throws -> [Float]
}

/// Manages on-demand download, SHA-256 verification, storage, and clean deletion of local ML models
/// hosted on GitHub Releases (`models-v1`). Shared by Semantic Search and People & Pets.
@MainActor
final class SemanticModelManager: ObservableObject {
    static let shared = SemanticModelManager()

    enum State: Equatable {
        case notInstalled
        case downloading(progress: Double)
        case verifying
        case ready
        case failed(String)
    }

    @Published private(set) var states: [String: State] = [:]
    private var activeTasks: [String: Task<Void, Never>] = [:]

    /// Root folder excluded from iCloud/Time Machine backups (models can always be re-downloaded).
    nonisolated static var modelsDirectory: URL {
        let dir = AppPaths.support.appendingPathComponent("MLModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = dir
        try? mutable.setResourceValues(values)
        return dir
    }

    nonisolated static func localURL(for spec: SemanticModelSpec) -> URL {
        modelsDirectory
            .appendingPathComponent(spec.id, isDirectory: true)
            .appendingPathComponent(spec.filename)
    }

    nonisolated static func isInstalled(_ spec: SemanticModelSpec) -> Bool {
        let url = localURL(for: spec)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else { return false }
        return size == spec.expectedBytes
    }

    func state(for spec: SemanticModelSpec) -> State {
        if let current = states[spec.id] { return current }
        return Self.isInstalled(spec) ? .ready : .notInstalled
    }

    /// Disk usage of installed models. Safe to call off the main actor.
    nonisolated static func installedBytes() -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: modelsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    /// Downloads `spec` on-demand (Wi-Fi by default), streams live progress, verifies exact byte size + SHA-256 off-main, and installs atomically.
    func download(_ spec: SemanticModelSpec, allowCellular: Bool = false) {
        guard activeTasks[spec.id] == nil else { return }
        guard spec.expectedBytes > 0, spec.sha256Hex.count == 64 else {
            states[spec.id] = .failed("This search model isn't available to download yet.")
            return
        }
        if Self.isInstalled(spec) {
            states[spec.id] = .ready
            return
        }
        states[spec.id] = .downloading(progress: 0)

        let task = Task.detached(priority: .utility) { [weak self] in
            let owner = self
            defer { Task { @MainActor in owner?.activeTasks[spec.id] = nil } }
            do {
                let config = URLSessionConfiguration.ephemeral
                config.allowsExpensiveNetworkAccess = allowCellular
                config.allowsConstrainedNetworkAccess = allowCellular
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }

                let progressDelegate = ModelDownloadProgressDelegate(expectedBytes: spec.expectedBytes) { fraction in
                    Task { @MainActor in
                        if case .downloading = owner?.states[spec.id] {
                            owner?.states[spec.id] = .downloading(progress: fraction)
                        }
                    }
                }
                // Stream straight to disk via URLSession download with live byte progress.
                let (downloadedTempURL, response) = try await session.download(from: spec.downloadURL, delegate: progressDelegate)
                defer { try? FileManager.default.removeItem(at: downloadedTempURL) }

                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw NSError(domain: "SemanticModelManager", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Couldn't download the search model right now. Try again later."
                    ])
                }
                try Task.checkCancellation()

                await MainActor.run { owner?.states[spec.id] = .verifying }
                let (written, shaHex) = try Self.sizeAndSHA256(at: downloadedTempURL)
                guard spec.verifies(size: written, sha256: shaHex) else {
                    throw NSError(domain: "SemanticModelManager", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "Model check failed. Try downloading again on Wi-Fi."
                    ])
                }

                let dest = Self.localURL(for: spec)
                let parent = dest.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: downloadedTempURL, to: dest)
                await MainActor.run { owner?.states[spec.id] = .ready }
                AppLog.shared.log("SemanticModelManager: installed \(spec.id) (\(written) bytes)")
            } catch is CancellationError {
                await MainActor.run { owner?.states[spec.id] = .notInstalled }
            } catch {
                await MainActor.run {
                    owner?.states[spec.id] = .failed(error.localizedDescription)
                }
                AppLog.shared.warn("SemanticModelManager: failed \(spec.id) (\(error.localizedDescription))")
            }
        }
        activeTasks[spec.id] = task
    }

    func cancelDownload(_ spec: SemanticModelSpec) {
        activeTasks[spec.id]?.cancel()
        activeTasks[spec.id] = nil
        states[spec.id] = Self.isInstalled(spec) ? .ready : .notInstalled
    }

    func deleteModel(_ spec: SemanticModelSpec) {
        cancelDownload(spec)
        let folder = Self.localURL(for: spec).deletingLastPathComponent()
        let modelId = spec.id
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: folder)
            try? AppEnvironment.shared.store.deleteEmbeddings(modelId: modelId)
            SemanticSearchService.shared.trimMemory()
        }
        states[spec.id] = .notInstalled
    }

    nonisolated private static func sizeAndSHA256(at url: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            total += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, hex)
    }
}

private final class ModelDownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedBytes: Int64
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var lastReport: CFAbsoluteTime = 0

    init(expectedBytes: Int64, onProgress: @escaping @Sendable (Double) -> Void) {
        self.expectedBytes = max(1, expectedBytes)
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        let shouldReport: Bool = lock.withLock {
            guard now - lastReport >= 0.15 else { return false }
            lastReport = now
            return true
        }
        guard shouldReport else { return }
        let denom = max(expectedBytes, totalBytesExpectedToWrite, 1)
        let fraction = min(0.99, max(0, Double(totalBytesWritten) / Double(denom)))
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Handled by the async `session.download(from:delegate:)` return value.
    }
}

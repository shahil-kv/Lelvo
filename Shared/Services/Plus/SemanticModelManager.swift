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

    /// Official MobileCLIP2-S0 CoreML bundle (FP16 image encoder + INT8 text encoder + CLIP BPE vocab)
    /// hosted on GitHub Releases (`models-v1`) and verified locally against exact size + SHA-256 before loading.
    nonisolated static let mobileCLIP2Apple = SemanticModelSpec(
        id: "mobileclip2-s0-apple",
        filename: "mobileclip2-s0-apple.zip",
        expectedBytes: 79_825_319,
        sha256Hex: "274631d85ab85b1e459f240eb57dd73770487870760679705ee3126f61ccef91",
        downloadURL: URL(string: "https://github.com/shahil-kv/Lelvo/releases/download/models-v1/mobileclip2-s0-apple.zip")!
    )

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

    nonisolated static func bundleRootURL(for spec: SemanticModelSpec) -> URL {
        modelsDirectory
            .appendingPathComponent(spec.id, isDirectory: true)
            .appendingPathComponent("bundle", isDirectory: true)
    }

    nonisolated static func verifiedMarkerURL(for spec: SemanticModelSpec) -> URL {
        modelsDirectory
            .appendingPathComponent(spec.id, isDirectory: true)
            .appendingPathComponent(".verified-sha256")
    }

    nonisolated static func isInstalled(_ spec: SemanticModelSpec) -> Bool {
        let fm = FileManager.default
        if spec.filename.lowercased().hasSuffix(".zip") {
            let marker = (try? String(contentsOf: verifiedMarkerURL(for: spec), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard marker == spec.sha256Hex.lowercased() else { return false }
            return resolveCoreMLBundle(for: spec) != nil
        }
        let url = localURL(for: spec)
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else { return false }
        return size == spec.expectedBytes
    }

    /// Locates `(imageModelURL, textModelURL, vocabURL)` inside an extracted CoreML model bundle.
    nonisolated static func resolveCoreMLBundle(for spec: SemanticModelSpec) -> (image: URL, text: URL, vocab: URL?)? {
        let fm = FileManager.default
        let root = bundleRootURL(for: spec)
        let candidateDirs = [root, root.appendingPathComponent(spec.id, isDirectory: true)]
        for dir in candidateDirs {
            let imageCompiled = dir.appendingPathComponent("image.mlmodelc")
            let imagePkg = dir.appendingPathComponent("image.mlpackage")
            let textCompiled = dir.appendingPathComponent("text.mlmodelc")
            let textPkg = dir.appendingPathComponent("text.mlpackage")
            let img = fm.fileExists(atPath: imageCompiled.path) ? imageCompiled : (fm.fileExists(atPath: imagePkg.path) ? imagePkg : nil)
            let txt = fm.fileExists(atPath: textCompiled.path) ? textCompiled : (fm.fileExists(atPath: textPkg.path) ? textPkg : nil)
            if let img, let txt {
                let vocab = dir.appendingPathComponent("vocab.json")
                return (img, txt, fm.fileExists(atPath: vocab.path) ? vocab : nil)
            }
        }
        return nil
    }

    /// Loads the verified on-device MobileCLIP2 runner off the main thread and starts background local indexing.
    nonisolated static func activateInstalledMobileCLIPIfReady() {
        let spec = Self.mobileCLIP2Apple
        guard PlusStore.isPlusSnapshot, Self.isInstalled(spec) else { return }
        guard !SemanticSearchService.shared.isReady else { return }
        Task.detached(priority: .utility) {
            guard let files = Self.resolveCoreMLBundle(for: spec) else { return }
            do {
                let runner = try CoreMLSemanticRunner(
                    modelId: spec.id,
                    dimensions: SemanticVector.defaultDimensions,
                    imageModelURL: files.image,
                    textModelURL: files.text,
                    vocabularyURL: files.vocab,
                    imageSize: 256,
                    contextLength: 77
                )
                SemanticSearchService.shared.setRunner(runner)
                SemanticSearchService.shared.indexInBackground()
                AppLog.shared.log("SemanticModelManager: activated \(spec.id)")
            } catch {
                AppLog.shared.warn("SemanticModelManager: failed to load \(spec.id) (\(error.localizedDescription))")
            }
        }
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
                let fm = FileManager.default
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)

                if spec.filename.lowercased().hasSuffix(".zip") {
                    let staging = parent.appendingPathComponent("bundle-staging-\(UUID().uuidString)", isDirectory: true)
                    defer { try? fm.removeItem(at: staging) }
                    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                    let archive = try ZipArchive(url: downloadedTempURL)
                    let stagingPrefix = staging.standardizedFileURL.path + "/"
                    for entry in archive.entries {
                        try Task.checkCancellation()
                        guard !entry.path.isEmpty,
                              !entry.path.hasSuffix("/"),
                              !entry.path.hasPrefix("/"),
                              !entry.path.split(separator: "/").contains("..") else { continue }
                        let outURL = staging.appendingPathComponent(entry.path)
                        guard outURL.standardizedFileURL.path.hasPrefix(stagingPrefix) else { continue }
                        try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        _ = try archive.extract(entry, to: outURL)
                    }
                    let bundleDest = Self.bundleRootURL(for: spec)
                    if fm.fileExists(atPath: bundleDest.path) {
                        try fm.removeItem(at: bundleDest)
                    }
                    try fm.moveItem(at: staging, to: bundleDest)
                    try spec.sha256Hex.lowercased().write(to: Self.verifiedMarkerURL(for: spec), atomically: true, encoding: .utf8)
                } else {
                    if fm.fileExists(atPath: dest.path) {
                        try fm.removeItem(at: dest)
                    }
                    try fm.moveItem(at: downloadedTempURL, to: dest)
                }

                await MainActor.run { owner?.states[spec.id] = .ready }
                AppLog.shared.log("SemanticModelManager: installed \(spec.id) (\(written) bytes)")
                if spec.id == Self.mobileCLIP2Apple.id {
                    Self.activateInstalledMobileCLIPIfReady()
                }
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
        if SemanticSearchService.shared.activeModelId == modelId {
            SemanticSearchService.shared.stopIndexing()
            SemanticSearchService.shared.setRunner(nil)
        }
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
        let maxAllowedBytes = expectedBytes + 1_048_576
        if totalBytesWritten > maxAllowedBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxAllowedBytes) {
            downloadTask.cancel()
            return
        }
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

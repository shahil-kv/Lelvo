import CryptoKit
import Foundation
import LelvoCore

/// Protocol for any on-device semantic search model runner (MobileCLIP2 today; swappable to any future
/// 2027+ CoreML model without touching the vector store, ranker, or UI).
protocol SemanticEmbeddingRunner: Sendable {
    var modelId: String { get }
    var dimensions: Int { get }
    func encodeImage(_ image: PlatformImage) async throws -> [Float]
    func encodeText(_ query: String) async throws -> [Float]
}

/// Manages on-demand download, SHA-256 verification, storage, and clean deletion of local ML models
/// hosted on GitHub Releases (`models-v1`). Shared by Step 6 (Semantic Search) and Step 10 (People & Pets).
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

    func installedBytes() -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: Self.modelsDirectory,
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

    /// Downloads `spec` on-demand (Wi-Fi by default), verifies exact byte size + SHA-256, and moves into place atomically.
    func download(_ spec: SemanticModelSpec, allowCellular: Bool = false) {
        guard activeTasks[spec.id] == nil else { return }
        if Self.isInstalled(spec) {
            states[spec.id] = .ready
            return
        }
        states[spec.id] = .downloading(progress: 0)

        let task = Task { [weak self] in
            defer { Task { @MainActor in self?.activeTasks[spec.id] = nil } }
            do {
                let config = URLSessionConfiguration.ephemeral
                config.allowsExpensiveNetworkAccess = allowCellular
                config.allowsConstrainedNetworkAccess = allowCellular
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }

                let (bytes, response) = try await session.bytes(from: spec.downloadURL)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw NSError(domain: "SemanticModelManager", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Couldn't download the AI model right now. Try again later."
                    ])
                }

                let dest = Self.localURL(for: spec)
                let parent = dest.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                let tmp = parent.appendingPathComponent(".\(spec.filename).download")
                FileManager.default.createFile(atPath: tmp.path, contents: nil)
                defer { try? FileManager.default.removeItem(at: tmp) }

                let handle = try FileHandle(forWritingTo: tmp)
                var hasher = SHA256()
                var written: Int64 = 0
                var buffer = Data()
                buffer.reserveCapacity(256 * 1024)
                let expected = max(spec.expectedBytes, http.expectedContentLength, 1)
                var lastReport = Date.distantPast

                for try await byte in bytes {
                    try Task.checkCancellation()
                    buffer.append(byte)
                    if buffer.count >= 256 * 1024 {
                        try handle.write(contentsOf: buffer)
                        hasher.update(data: buffer)
                        written += Int64(buffer.count)
                        buffer.removeAll(keepingCapacity: true)
                        if Date().timeIntervalSince(lastReport) >= 0.15 {
                            lastReport = Date()
                            let p = min(0.99, Double(written) / Double(expected))
                            await MainActor.run { self?.states[spec.id] = .downloading(progress: p) }
                        }
                    }
                }
                if !buffer.isEmpty {
                    try handle.write(contentsOf: buffer)
                    hasher.update(data: buffer)
                    written += Int64(buffer.count)
                }
                try handle.close()

                await MainActor.run { self?.states[spec.id] = .verifying }
                let shaHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                guard spec.verifies(size: written, sha256: shaHex) else {
                    throw NSError(domain: "SemanticModelManager", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "Model verification failed. Try downloading again on Wi-Fi."
                    ])
                }

                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.moveItem(at: tmp, to: dest)
                await MainActor.run { self?.states[spec.id] = .ready }
                AppLog.shared.log("SemanticModelManager: installed \(spec.id) (\(written) bytes)")
            } catch is CancellationError {
                await MainActor.run { self?.states[spec.id] = .notInstalled }
            } catch {
                await MainActor.run {
                    self?.states[spec.id] = .failed(error.localizedDescription)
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
        try? FileManager.default.removeItem(at: folder)
        states[spec.id] = .notInstalled
    }
}

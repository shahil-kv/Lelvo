import Foundation
import os
import Photos
import LelvoCore

/// Coordinates Step 6 on-device AI semantic indexing and vector search on iOS and macOS.
/// - Strictly local device photos only (`PHAsset`): NEVER downloads media from Telegram or Google Drive
///   (Telegram API 1.5 & Google Drive Limited Use compliance).
/// - Excludes Locked Folder items.
/// - Enforces `SemanticIndexingPolicy` (pauses during active uploads, warm thermal states, Low Power Mode).
/// - Model-swappable: any `SemanticEmbeddingRunner` can be plugged in via `setRunner(_:)`.
final class SemanticSearchService: @unchecked Sendable {
    static let shared = SemanticSearchService()
    static let didIndex = Notification.Name("LelvoSemanticSearchDidIndex")

    private let lock = OSAllocatedUnfairLock()
    private var runner: (any SemanticEmbeddingRunner)?
    private var cachedIndex: (modelId: String, index: SemanticVectorIndex)?
    private var indexingTask: Task<Void, Never>?
    private var status = (indexed: 0, total: 0)

    private init() {}

    var activeModelId: String? { lock.withLock { runner?.modelId } }
    var isReady: Bool { lock.withLock { runner != nil } }
    var progress: (indexed: Int, total: Int) { lock.withLock { status } }

    func setRunner(_ newRunner: (any SemanticEmbeddingRunner)?) {
        lock.withLock {
            runner = newRunner
            cachedIndex = nil
        }
        if let id = newRunner?.modelId {
            Task.detached(priority: .utility) { [weak self] in
                try? AppEnvironment.shared.store.pruneEmbeddings(keepingModelIds: [id])
                self?.reloadIndex()
            }
        }
    }

    /// Loads the float16 vector matrix for the active model into memory off the main thread.
    func reloadIndex() {
        guard let active = lock.withLock({ runner }) else { return }
        let rows = (try? AppEnvironment.shared.store.embeddings(modelId: active.modelId)) ?? []
        let entries = rows.compactMap { row -> SemanticVectorIndex.Entry? in
            let vec = SemanticVector.decodeFloat16(row.vector)
            guard vec.count == active.dimensions else { return nil }
            return SemanticVectorIndex.Entry(key: row.key, vector: vec)
        }
        let built = SemanticVectorIndex(dimensions: active.dimensions, entries: entries)
        lock.withLock {
            cachedIndex = (active.modelId, built)
        }
    }

    /// Runs semantic cosine search against the local vector index (returns empty if no model is installed).
    func search(query: String, minScore: Float = 0.22, limit: Int = 200) async -> [SemanticMatch] {
        guard PlusStore.isPlusSnapshot else { return [] }
        guard let active = lock.withLock({ runner }) else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var index = lock.withLock { cachedIndex?.modelId == active.modelId ? cachedIndex?.index : nil }
        if index == nil {
            reloadIndex()
            index = lock.withLock { cachedIndex?.modelId == active.modelId ? cachedIndex?.index : nil }
        }
        guard let index, index.count > 0 else { return [] }
        guard let queryVec = try? await active.encodeText(trimmed) else { return [] }
        return index.search(queryNormalized: queryVec, minScore: minScore, limit: limit)
    }

    /// Indexes local-only `PHAsset` photos in the background while `SemanticIndexingPolicy` permits.
    func indexInBackground(chargingOnly: Bool = false) {
        let shouldStart = lock.withLock { () -> Bool in
            guard runner != nil, indexingTask == nil else { return false }
            return true
        }
        guard shouldStart else { return }

        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { self.lock.withLock { self.indexingTask = nil } }
            await self.runIndexPass(chargingOnly: chargingOnly)
        }
        lock.withLock { indexingTask = task }
    }

    func stopIndexing() {
        let task = lock.withLock { () -> Task<Void, Never>? in
            let t = indexingTask
            indexingTask = nil
            return t
        }
        task?.cancel()
    }

    func trimMemory() {
        lock.withLock { cachedIndex = nil }
    }

    /// Stops indexing and clears in-memory state (called on sign-out / reset).
    func reset() {
        stopIndexing()
        lock.withLock {
            cachedIndex = nil
            status = (0, 0)
        }
    }

    private func runIndexPass(chargingOnly: Bool) async {
        guard let active = lock.withLock({ runner }) else { return }
        guard PhotoLibraryService.hasAccess else { return }
        let env = AppEnvironment.shared
        let store = env.store
        let photos = env.photos

        let lockedLocal = await MainActor.run { LockedFolderStore.shared.pendingLocalIds }
            .union(((try? store.lockedItems()) ?? []).compactMap(\.localIdentifier))

        var work: [(key: String, stamp: String, asset: PHAsset)] = []
        photos.fetchAllAssets().enumerateObjects { asset, _, _ in
            guard !lockedLocal.contains(asset.localIdentifier) else { return }
            let stamp = "p\(Int64(asset.modificationDate?.timeIntervalSince1970 ?? 0))"
            work.append((asset.localIdentifier, stamp, asset))
        }

        let totalCount = work.count
        let existing = (try? store.embeddingStamps(modelId: active.modelId)) ?? [:]
        let todo = work.filter { existing[$0.key] != $0.stamp }
        let initialIndexed = totalCount - todo.count
        lock.withLock { status = (initialIndexed, totalCount) }
        guard !todo.isEmpty else { return }

        var done = 0
        var lastNotice = Date()
        for entry in todo {
            if Task.isCancelled { break }
            let canRun = SemanticIndexingPolicy.shouldRun(
                isPlus: PlusStore.isPlusSnapshot,
                modelReady: true,
                isUploading: env.engine?.hasActiveUploadWork ?? false,
                isThermalThrottled: Self.isThermalThrottled,
                isBatterySaver: ProcessInfo.processInfo.isLowPowerModeEnabled,
                chargingOnly: chargingOnly,
                isCharging: Device.isCharging
            )
            if !canRun { break }

            guard let image = await Self.localThumbnail(for: entry.asset) else { continue }
            guard let vector = try? await active.encodeImage(image), vector.count == active.dimensions else { continue }
            let encoded = SemanticVector.encodeFloat16(vector)
            try? store.setEmbedding(
                key: entry.key,
                modelId: active.modelId,
                dims: active.dimensions,
                stamp: entry.stamp,
                vector: encoded
            )
            done += 1
            let currentIndexed = initialIndexed + done
            lock.withLock { status = (currentIndexed, totalCount) }

            if Date().timeIntervalSince(lastNotice) > 20 {
                lastNotice = Date()
                reloadIndex()
                NotificationCenter.default.post(name: Self.didIndex, object: nil)
            }
            if !Device.isCharging {
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
        }

        if done > 0 {
            reloadIndex()
            NotificationCenter.default.post(name: Self.didIndex, object: nil)
            AppLog.shared.log("SemanticSearch: indexed \(done) local photos with \(active.modelId)")
        }
    }

    private static var isThermalThrottled: Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    private static func localThumbnail(for asset: PHAsset) async -> PlatformImage? {
        let requestBox = PhotoRequestBox<PHImageRequestID> { PHImageManager.default().cancelImageRequest($0) }
        let resumeLock = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = false // Local device photos only (Telegram 1.5 & zero data burn).
                let id = PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: CGSize(width: 256, height: 256),
                    contentMode: .aspectFill,
                    options: options
                ) { img, info in
                    let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    let hasError = info?[PHImageErrorKey] != nil
                    let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                    let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    // Avoid hanging the continuation when an iCloud-only photo returns a single degraded/inCloud callback.
                    if degraded && !cancelled && !hasError && !inCloud { return }
                    let shouldResume = resumeLock.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    guard shouldResume else { return }
                    cont.resume(returning: (cancelled || hasError || inCloud) ? nil : img)
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }
}

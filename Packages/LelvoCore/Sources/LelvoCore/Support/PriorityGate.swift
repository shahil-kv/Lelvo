import Foundation

/// Runs at most `limit` jobs at once and picks the next one the way image grids should: urgent jobs (tiles on screen)
/// before background ones (prefetch), and the newest first within each, because the newest request is what's on
/// screen now. First come, first served made a quick zoom out to the yearly grid queue ~170 thumbnails, and the tiles
/// on screen after zooming back in waited behind all of them.
public actor PriorityGate {
    private let limit: Int
    private let backgroundLimit: Int
    private var activeUrgent = 0
    private var activeBackground = 0
    private var urgent: [(id: UUID, key: String, resume: CheckedContinuation<Bool, Never>)] = []
    private var background: [(id: UUID, key: String, resume: CheckedContinuation<Bool, Never>)] = []

    public init(limit: Int, backgroundLimit: Int? = nil) {
        self.limit = max(1, limit)
        self.backgroundLimit = max(1, min(limit, backgroundLimit ?? limit))
    }

    /// True while any urgent (visible on-screen) job is running or queued.
    public var hasUrgentWork: Bool { activeUrgent > 0 || !urgent.isEmpty }

    public func run<T: Sendable>(key: String, urgent isUrgent: Bool, _ body: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        var acquiredUrgent = isUrgent
        let canStartNow = isUrgent
            ? (activeUrgent + activeBackground < limit)
            : (activeUrgent + activeBackground < limit && activeBackground < backgroundLimit)
        if canStartNow {
            if isUrgent { activeUrgent += 1 } else { activeBackground += 1 }
        } else {
            let waitId = UUID()
            let acquired: Bool = await withTaskCancellationHandler {
                await withCheckedContinuation { c in
                    if Task.isCancelled {
                        c.resume(returning: false)
                    } else if isUrgent {
                        urgent.append((waitId, key, c))
                    } else {
                        background.append((waitId, key, c))
                    }
                }
            } onCancel: {
                Task { await self.cancelWaiter(id: waitId) }
            }
            guard acquired else { throw CancellationError() }
            // A background waiter may have been promoted to urgent before resuming; track its slot accurately.
            acquiredUrgent = isUrgent || promotedIds.remove(waitId) != nil
        }
        defer { release(wasUrgent: acquiredUrgent) }
        try Task.checkCancellation()
        return try await body()
    }

    private var promotedIds: Set<UUID> = []

    /// A background job for `key` became urgent (its tile came on screen while its prefetch waited): run it next.
    public func promote(_ key: String) {
        guard let i = background.lastIndex(where: { $0.key == key }) else { return }
        let job = background.remove(at: i)
        promotedIds.insert(job.id)
        urgent.append(job)
        // If an urgent-only slot is already free, start it right away instead of waiting for a running job to finish.
        if activeUrgent + activeBackground < limit, let nextJob = urgent.popLast() {
            activeUrgent += 1
            nextJob.resume.resume(returning: true)
        }
    }

    private func cancelWaiter(id: UUID) {
        if let i = urgent.firstIndex(where: { $0.id == id }) {
            let job = urgent.remove(at: i)
            promotedIds.remove(id)
            job.resume.resume(returning: false)
        } else if let i = background.firstIndex(where: { $0.id == id }) {
            let job = background.remove(at: i)
            job.resume.resume(returning: false)
        }
    }

    /// Hands the free slot to the next job, or frees it.
    private func release(wasUrgent: Bool) {
        if wasUrgent { activeUrgent = max(0, activeUrgent - 1) } else { activeBackground = max(0, activeBackground - 1) }
        if activeUrgent + activeBackground < limit, let job = urgent.popLast() {
            activeUrgent += 1
            job.resume.resume(returning: true)
        } else if activeUrgent + activeBackground < limit, activeBackground < backgroundLimit, let job = background.popLast() {
            activeBackground += 1
            job.resume.resume(returning: true)
        }
    }
}

import Foundation

/// Cloud videos that were opened in the viewer and don't play yet. A Google Drive backup starts no new chunk or small
/// file while there is one; requests already on the way (8 MiB each, up to four) finish first. Both sides have a limit:
/// a video counts for a few seconds only, and one request never waits longer than `longestWait`, so a video that can't
/// play (or a person swiping through many) slows a backup down but never stops it.
public final class StartingVideos: @unchecked Sendable {
    public static let startLimit: TimeInterval = 4
    public static let longestWait: TimeInterval = 6
    static let checkEvery: TimeInterval = 0.1

    private let lock = NSLock()
    private var opened: [String: TimeInterval] = [:]
    /// Seconds since the device started, not the time of day: setting the clock back must not make an upload wait longer.
    private let now: @Sendable () -> TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.now = now
        self.sleep = sleep
    }

    public func opened(_ id: String) { lock.withLock { opened[id] = now() } }

    /// It plays, or the viewer closed.
    public func settled(_ id: String) { lock.withLock { opened[id] = nil } }

    public var isWaiting: Bool {
        lock.withLock {
            let oldest = now() - Self.startLimit
            opened = opened.filter { $0.value > oldest }
            return !opened.isEmpty
        }
    }

    /// Returns at once when no video is starting. Throws only when the caller is cancelled.
    public func waitUntilSettled() async throws {
        let until = now() + Self.longestWait
        while isWaiting, now() < until { try await sleep(Self.checkEvery) }
    }
}

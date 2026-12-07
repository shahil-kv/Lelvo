import Foundation

/// Keeps every upload within Telegram's limit of two at once, Recently Deleted notes included. A waiting note takes the
/// next free slot, so a long backup can't hold it back for hours.
public struct UploadSlots: Sendable {
    public let limit: Int
    private var used = 0
    private var noteWaiting = false

    public init(limit: Int) {
        self.limit = limit
    }

    public mutating func acquireForLane(activeLimit: Int? = nil) -> Bool {
        let cap = min(limit, max(1, activeLimit ?? limit))
        guard used < cap, !noteWaiting else { return false }
        used += 1
        return true
    }

    /// Call again until it returns true: until then, the note counts as waiting.
    public mutating func acquireForNote(activeLimit: Int? = nil) -> Bool {
        let cap = min(limit, max(1, activeLimit ?? limit))
        guard used < cap else {
            noteWaiting = true
            return false
        }
        noteWaiting = false
        used += 1
        return true
    }

    /// The note gave up (a deadline, or the task was cancelled). Without this the lanes would wait for it for ever.
    public mutating func stopWaitingForNote() {
        noteWaiting = false
    }

    public mutating func release() {
        used = max(0, used - 1)
    }
}

/// Adaptive upload pacing for Telegram (#153): keeps healthy accounts at full speed (2 lanes, 1.5 s per message),
/// warms up a brand-new login session gently for the first 8 sends, and backs off temporarily after a `FLOOD_WAIT`
/// before recovering back to full speed after sustained clean sends.
public struct UploadPacing: Sendable, Equatable {
    public static let baseSpacing: TimeInterval = 1.5
    public static let warmupSpacing: TimeInterval = 2.5
    public static let warmupSends = 8
    public static let recoverySends = 10
    public static let floodSpacings: [TimeInterval] = [1.5, 3.0, 5.0, 8.0]

    public private(set) var floodLevel = 0
    public private(set) var cleanSends = 0
    public private(set) var warmupDone = 0

    public init() {}

    public func isWarmingUp(freshSession: Bool) -> Bool {
        freshSession && warmupDone < Self.warmupSends
    }

    public func spacing(freshSession: Bool) -> TimeInterval {
        let flood = Self.floodSpacings[min(floodLevel, Self.floodSpacings.count - 1)]
        if isWarmingUp(freshSession: freshSession) {
            return max(flood, Self.warmupSpacing)
        }
        return flood
    }

    public func maxConcurrent(freshSession: Bool, normalLimit: Int = 2) -> Int {
        if floodLevel > 0 || isWarmingUp(freshSession: freshSession) { return 1 }
        return max(1, normalLimit)
    }

    public mutating func recordFloodWait() {
        floodLevel = min(floodLevel + 1, Self.floodSpacings.count - 1)
        cleanSends = 0
    }

    public mutating func recordSendSuccess(freshSession: Bool) {
        if freshSession, warmupDone < Self.warmupSends {
            warmupDone += 1
        }
        guard floodLevel > 0 else { return }
        cleanSends += 1
        if cleanSends >= Self.recoverySends {
            floodLevel -= 1
            cleanSends = 0
        }
    }

    /// Plain-language wait duration so long `FLOOD_WAIT` pauses read naturally ("in 37 min" instead of "in 2213 s").
    public static func formatWait(seconds: Int) -> String {
        let clamped = max(1, seconds)
        if clamped < 60 { return "in \(clamped) s" }
        let minutes = (clamped + 59) / 60
        return "in \(minutes) min"
    }
}

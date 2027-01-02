import Foundation
import Testing
@testable import LelvoCore

@Suite struct StartingVideosTests {
    /// Time that only moves when something sleeps.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval = 0
        var onTick: ((TimeInterval) -> Void)?
        var elapsed: TimeInterval { lock.withLock { seconds } }
        func sleep(_ s: TimeInterval) {
            lock.withLock { seconds += s }
            onTick?(elapsed)
        }
    }

    private func make() -> (StartingVideos, Clock) {
        let clock = Clock()
        return (StartingVideos(now: { clock.elapsed }, sleep: { clock.sleep($0) }), clock)
    }

    @Test func noVideoMeansNoWait() async throws {
        let (videos, clock) = make()
        try await videos.waitUntilSettled()
        #expect(clock.elapsed == 0)
    }

    @Test func waitsUntilTheVideoPlays() async throws {
        let (videos, clock) = make()
        videos.opened("a")
        clock.onTick = { if $0 > 1 { videos.settled("a") } }
        try await videos.waitUntilSettled()
        #expect(clock.elapsed > 1 && clock.elapsed < 1.3)
    }

    @Test func aVideoThatNeverPlaysStopsCounting() async throws {
        let (videos, clock) = make()
        videos.opened("a")
        try await videos.waitUntilSettled()
        #expect(abs(clock.elapsed - StartingVideos.startLimit) < 0.2)
        #expect(!videos.isWaiting)
    }

    /// Swiping from video to video: each new one restarts the wait, up to the limit.
    @Test func aStreamOfVideosCannotStopTheBackup() async throws {
        let (videos, clock) = make()
        videos.opened("0")
        clock.onTick = { videos.opened("\($0)") }
        try await videos.waitUntilSettled()
        #expect(abs(clock.elapsed - StartingVideos.longestWait) < 0.2)
        #expect(videos.isWaiting)
    }

    @Test func oneClosedVideoDoesNotHideAnother() {
        let (videos, _) = make()
        videos.opened("a")
        videos.opened("b")
        videos.settled("a")
        #expect(videos.isWaiting)
        videos.settled("b")
        #expect(!videos.isWaiting)
    }
}

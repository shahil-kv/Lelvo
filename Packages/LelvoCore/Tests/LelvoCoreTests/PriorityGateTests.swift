import Foundation
import Testing
import LelvoCore

@Suite struct PriorityGateTests {
    actor Recorder {
        var order: [String] = []
        func add(_ s: String) { order.append(s) }
    }

    /// Holds the only slot until released, so the jobs queued meanwhile run in the gate's order.
    actor Blocker {
        private var waiter: CheckedContinuation<Void, Never>?
        private var open = false
        func wait() async { if open { return }; await withCheckedContinuation { waiter = $0 } }
        func release() { open = true; waiter?.resume(); waiter = nil }
    }

    func run(_ jobs: [(key: String, urgent: Bool)], promote: String? = nil) async -> [String] {
        let gate = PriorityGate(limit: 1)
        let recorder = Recorder(), blocker = Blocker()
        let first = Task { try await gate.run(key: "first", urgent: true) { await blocker.wait() } }
        try? await Task.sleep(nanoseconds: 50_000_000)
        var tasks: [Task<Void, Error>] = []
        for job in jobs {
            tasks.append(Task { try await gate.run(key: job.key, urgent: job.urgent) { await recorder.add(job.key) } })
            try? await Task.sleep(nanoseconds: 20_000_000)  // queue them in this order
        }
        if let promote { await gate.promote(promote) }
        await blocker.release()
        _ = try? await first.value
        for t in tasks { _ = try? await t.value }
        return await recorder.order
    }

    @Test func onScreenBeforePrefetchAndNewestFirst() async {
        let order = await run([("old tile", true), ("prefetch", false), ("new tile", true)])
        #expect(order == ["new tile", "old tile", "prefetch"])
    }

    @Test func aPrefetchThatComesOnScreenRunsNext() async {
        let order = await run([("tile", true), ("prefetch a", false), ("prefetch b", false)], promote: "prefetch a")
        #expect(order == ["prefetch a", "tile", "prefetch b"])
    }

    @Test func neverRunsMoreThanTheLimit() async throws {
        let gate = PriorityGate(limit: 3)
        actor Count { var now = 0, most = 0; func enter() { now += 1; most = max(most, now) }; func leave() { now -= 1 } }
        let count = Count()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    try await gate.run(key: "\(i)", urgent: i % 2 == 0) {
                        await count.enter()
                        try? await Task.sleep(nanoseconds: 5_000_000)
                        await count.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await count.most == 3)
    }

    @Test func backgroundPrefetchesNeverStarveUrgentSlots() async throws {
        let gate = PriorityGate(limit: 3, backgroundLimit: 1)
        let blocker = Blocker()
        let bg1 = Task { try await gate.run(key: "bg1", urgent: false) { await blocker.wait() } }
        try? await Task.sleep(nanoseconds: 30_000_000)
        // Second background job must wait even though 2 urgent slots remain free.
        let bg2Started = Recorder()
        let bg2 = Task { try await gate.run(key: "bg2", urgent: false) { await bg2Started.add("bg2") } }
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(await bg2Started.order.isEmpty)
        // An urgent visible tile runs immediately without waiting for bg1.
        let urgentRan = try await gate.run(key: "visible", urgent: true) { true }
        #expect(urgentRan)
        await blocker.release()
        _ = try? await bg1.value
        _ = try? await bg2.value
        #expect(await bg2Started.order == ["bg2"])
    }

    @Test func cancelledWaiterDoesNotRunBody() async {
        let gate = PriorityGate(limit: 1)
        let blocker = Blocker()
        let recorder = Recorder()
        let holder = Task { try await gate.run(key: "hold", urgent: true) { await blocker.wait() } }
        try? await Task.sleep(nanoseconds: 30_000_000)
        let cancelled = Task { try await gate.run(key: "stale", urgent: false) { await recorder.add("stale") } }
        try? await Task.sleep(nanoseconds: 30_000_000)
        cancelled.cancel()
        try? await Task.sleep(nanoseconds: 30_000_000)
        await blocker.release()
        _ = try? await holder.value
        _ = try? await cancelled.value
        #expect(await recorder.order.isEmpty)
    }
}

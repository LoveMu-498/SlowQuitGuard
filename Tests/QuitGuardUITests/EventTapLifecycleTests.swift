import Foundation
import Testing
@testable import SlowQuitGuard

struct EventTapLifecycleTests {
    @Test func aBlockedAccessProbeLeavesTheWorkerFreeToPause() async throws {
        let gate = DispatchSemaphore(value: 0)
        let (started, probeStarted) = AsyncStream.makeStream(of: Bool.self)
        let (states, stateChanges) = AsyncStream.makeStream(of: ProtectionState.self)
        let policy = RuntimePolicy(enabled: true, globalDuration: 1, sessionActive: true,
                                   qKeyCodes: [12], rules: .init(), applicationDurations: [:])
        // Denied fixture permissions ensure this process can never install a tap.
        let service = EventTapService(policy: policy, readAccess: {
            probeStarted.yield(true)
            _ = gate.wait(timeout: .now() + 4)
            return KeyboardAccess(accessibility: false, posting: false, listening: false, secureInput: false)
        }, onChange: { stateChanges.yield($0.state) })
        defer {
            service.stop()
            gate.signal()
            probeStarted.finish()
            stateChanges.finish()
        }
        service.start()
        let paused = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                var probes = started.makeAsyncIterator()
                guard await probes.next() == true else { return false }
                var pausedPolicy = policy
                pausedPolicy.enabled = false
                service.updatePolicy(pausedPolicy)
                var snapshots = states.makeAsyncIterator()
                return await snapshots.next() == .paused
            }
            group.addTask { try await Task.sleep(for: .seconds(2)); return false }
            defer { group.cancelAll() }
            return try await group.next() ?? false
        }
        #expect(paused)
    }

    @Test func stoppedWorkerReleasesTheServiceAndIgnoresFurtherWork() async throws {
        let (snapshots, continuation) = AsyncStream.makeStream(of: ServiceSnapshot.self)
        let policy = RuntimePolicy(enabled: false, globalDuration: 1, sessionActive: true,
                                   qKeyCodes: [12], rules: .init(), applicationDurations: [:])
        var service: EventTapService? = EventTapService(policy: policy) { continuation.yield($0) }
        weak var stoppedService: EventTapService?
        stoppedService = service
        defer { service?.stop(); continuation.finish() }

        service?.start()
        service?.start()
        let state = try await withThrowingTaskGroup(of: ProtectionState?.self) { group in
            group.addTask {
                var iterator = snapshots.makeAsyncIterator()
                return await iterator.next()?.state
            }
            group.addTask {
                try await Task.sleep(for: .seconds(3))
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
        try #require(state == .paused)

        service?.stop()
        service?.reconnect()
        service?.updatePolicy(policy)
        service = nil
        for _ in 0..<100 where stoppedService != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(stoppedService == nil)
    }
}

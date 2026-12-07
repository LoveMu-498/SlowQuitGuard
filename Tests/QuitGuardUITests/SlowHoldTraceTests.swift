import Foundation
import QuitGuardCore
import Testing
@testable import SlowQuitGuard

struct SlowHoldTraceTests {
    @Test func onlySlowHoldsLogAndTheirLaterMilestonesKeepTheSameID() async throws {
        let target = QuitTarget(identity: .init(processID: 1, bundleID: "private.app"), name: "Private App")
        let hold = HoldSession(target: target, keyCode: 12, startedAt: 10, duration: 1)
        let (messages, output) = AsyncStream.makeStream(of: String.self)
        defer { output.finish() }
        let write: @Sendable (String) -> Void = { output.yield($0) }

        let normal = SlowHoldTrace(session: hold, tapReceivedAt: 10.02, write: write)
        normal.mark(.mainReceived, at: 10.03, expectedBy: 10)
        normal.mark(.overlaySubmitted, at: 10.04, expectedBy: 10)
        normal.mark(.quitRequest, at: 11.02, expectedBy: 11)
        normal.mark(.outcome, at: 11.03, expectedBy: 11, outcome: .requestSent)
        normal.mark(.outcomeSoundCall, at: 11.05, expectedBy: 11.03)

        let slow = SlowHoldTrace(session: hold, tapReceivedAt: 10.02, write: write)
        slow.mark(.mainReceived, at: 10.03, expectedBy: 10)
        slow.mark(.overlaySubmitted, at: 10.15, expectedBy: 10)
        slow.mark(.quitRequest, at: 11.02, expectedBy: 11)
        slow.mark(.outcome, at: 11.03, expectedBy: 11, outcome: .requestSent)
        slow.mark(.outcomeSoundCall, at: 11.05, expectedBy: 11.03)
        slow.mark(.outcomeSoundCall, at: 11.06, expectedBy: 11.03)
        // A terminal test marker is queued after the traces on the same log queue.
        let (drained, drain) = AsyncStream.makeStream(of: Bool.self)
        _ = SlowHoldTrace(session: hold, tapReceivedAt: 10.2, write: { _ in drain.yield(true); drain.finish() })
        var done = drained.makeAsyncIterator()
        let wasDrained = await done.next()
        #expect(wasDrained == true)
        output.finish()
        var rows: [String] = []
        for await line in messages { rows.append(line) }
        try #require(rows.count == 4)
        let ids = rows.compactMap { $0.split(separator: " ").first { $0.hasPrefix("id=") } }
        #expect(Set(ids).count == 1)
        #expect(rows[0].contains("overlaySubmitted_ms=150"))
        #expect(!rows[0].contains("quitRequest_ms="))
        #expect(rows[3].contains("tapReceived_ms=20 mainReceived_ms=30"))
        #expect(rows[3].contains("quitRequest_ms=1020"))
        #expect(rows[3].contains("outcomeSoundCall_ms=1050"))
        #expect(rows[3].contains("result=requestSent"))
        #expect(rows.allSatisfy { !$0.contains("Private App") && !$0.contains("private.app") })
    }
}

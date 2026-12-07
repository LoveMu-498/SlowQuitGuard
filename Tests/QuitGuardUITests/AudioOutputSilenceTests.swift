import Foundation
import Testing
@testable import SlowQuitGuard

struct AudioOutputSilenceTests {
    @Test func aMainControlCanConfirmSilenceOnItsOwn() {
        #expect(AudioOutputSilence.confirmed(mutes: [1], volumes: [0.4]))
        #expect(AudioOutputSilence.confirmed(mutes: [nil], volumes: [0]))
        #expect(!AudioOutputSilence.confirmed(mutes: [0], volumes: [0.01]))
    }

    @Test func channelControlsMustConfirmSilenceForEveryChannel() {
        #expect(AudioOutputSilence.confirmed(mutes: [1, 1], volumes: []))
        #expect(AudioOutputSilence.confirmed(mutes: [], volumes: [0, 0]))
        #expect(!AudioOutputSilence.confirmed(mutes: [1, nil], volumes: [0, 0.1]))
        #expect(!AudioOutputSilence.confirmed(mutes: [1, 0], volumes: [0, nil]))
    }

    @Test func missingOrUnreadableOutputDoesNotConfirmSilence() {
        #expect(!AudioOutputSilence.confirmed(mutes: [], volumes: []))
        #expect(!AudioOutputSilence.confirmed(mutes: [nil], volumes: [nil]))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOWQUITGUARD_VERIFY_MUTED_OUTPUT"] == "1"))
    @MainActor func readsTheRealMutedOutputAndClearsItWhenStopped() async throws {
        let monitor = AudioOutputMonitor()
        defer { monitor.setActive(false) }
        for _ in 0..<2 {
            monitor.setActive(true)
            for _ in 0..<50 {
                if monitor.hasConfirmedSilence { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(monitor.hasConfirmedSilence, "This test requires the current Mac output to be muted")
            monitor.setActive(false)
            #expect(!monitor.hasConfirmedSilence)
            try await Task.sleep(for: .milliseconds(50))
            #expect(!monitor.hasConfirmedSilence)
        }
    }
}

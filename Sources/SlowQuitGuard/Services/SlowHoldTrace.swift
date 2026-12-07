import Foundation
import OSLog
import QuitGuardCore

// One trace follows one accepted hold across the worker and the main actor.
// Only slow holds are written. Later milestones update the same trace ID.
final class SlowHoldTrace: @unchecked Sendable, Equatable {
    enum Stage: String, CaseIterable {
        case input, tapReceived, mainReceived, screenPlacementResolved, overlaySized
        case overlayPanelOrdered, overlayButtonOrdered, overlaySubmitted, openingSoundCall, encouragementSoundCall
        case quitRequest, outcome, outcomeMainReceived, outcomeOverlaySubmitted, outcomeSoundCall, coalesced
    }

    static let threshold = 0.1
    static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "org.slowquitguard.SlowQuitGuard",
                                       category: "HoldLatency")
    private static let output = DispatchQueue(label: "SlowQuitGuard.HoldLatency", qos: .utility)

    let session: HoldSession
    private let id = UUID()
    private let lock = NSLock()
    private let write: @Sendable (String) -> Void
    private var timestamps: [Stage: Double]
    private var outcome: ShortcutReason?
    private var slow = false
    private var revision = 0

    init(session: HoldSession, tapReceivedAt: Double, write: (@Sendable (String) -> Void)? = nil) {
        self.session = session
        self.write = write ?? { line in Self.logger.notice("\(line, privacy: .public)") }
        timestamps = [.input: session.startedAt]
        mark(.tapReceived, at: tapReceivedAt, expectedBy: session.startedAt)
    }

    static func == (lhs: SlowHoldTrace, rhs: SlowHoldTrace) -> Bool { lhs === rhs }

    func mark(_ stage: Stage, at time: Double = SlowHoldTrace.now, expectedBy: Double? = nil,
              outcome: ShortcutReason? = nil) {
        lock.withLock {
            if stage == .coalesced, timestamps[.outcomeMainReceived] != nil { return }
            guard timestamps[stage] == nil else { return }
            timestamps[stage] = time
            if let outcome { self.outcome = outcome }
            let baseline = expectedBy ?? (stage == .coalesced ? timestamps[.outcome] : nil)
            let wasDelayed = baseline.map { time - $0 >= Self.threshold } ?? false
            slow = slow || wasDelayed || outcome == .timingInterrupted
            guard slow else { return }
            revision += 1
            let times = timestamps
            let outcome = self.outcome
            let revision = self.revision
            Self.output.async { [id, session, write] in
                let fields = Stage.allCases.compactMap { stage in
                    times[stage].map { "\(stage.rawValue)_ms=\(Int((($0 - session.startedAt) * 1000).rounded()))" }
                }
                let duration = Int((session.duration * 1000).rounded())
                let result = outcome?.rawValue ?? "pending"
                write("slow_hold id=\(id.uuidString) revision=\(revision) configured_ms=\(duration) result=\(result) " +
                      fields.joined(separator: " "))
            }
        }
    }
}

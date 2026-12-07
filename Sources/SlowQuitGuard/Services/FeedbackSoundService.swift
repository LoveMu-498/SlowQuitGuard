import AppKit
import QuitGuardCore

@MainActor
final class FeedbackSoundService {
    private var lastSequence: UInt64 = 0
    private var nextAllowedTime = -Double.infinity
    private var lastPlayedKind: HoldFeedbackKind?
    private let playSound: (FeedbackTone, Double) -> Void
    private let stopSound: () -> Void
    private let playEncouragement: (Double, Double, Double) -> Void
    private let setEncouragementVolume: (Double) -> Void
    private let stopEncouragement: () -> Void
    private let playDurationCue: (HoldDurationRelation, Double, @escaping () -> Void) -> Bool
    private let stopDurationCue: () -> Void
    private let now: () -> Double
    private var durationCueSession: HoldSession?
    private var encouragementVolume = 0.0
    private var encouragementSession: HoldSession?
    private var latestHoldSession: HoldSession?
    private var finishedSession: HoldSession?
    private var nativePlayer: NativeFeedbackSoundPlayer?
    private var holdTrace: SlowHoldTrace?

    init(playSound: @escaping (FeedbackTone, Double) -> Void, stopSound: @escaping () -> Void = {},
         playEncouragement: @escaping (Double, Double, Double) -> Void = { _, _, _ in },
         setEncouragementVolume: @escaping (Double) -> Void = { _ in },
         stopEncouragement: @escaping () -> Void = {},
         playDurationCue: @escaping (HoldDurationRelation, Double, @escaping () -> Void) -> Bool = { _, _, _ in false },
         stopDurationCue: @escaping () -> Void = {},
         now: @escaping () -> Double = { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }) {
        self.playSound = playSound
        self.stopSound = stopSound
        self.playEncouragement = playEncouragement
        self.setEncouragementVolume = setEncouragementVolume
        self.stopEncouragement = stopEncouragement
        self.playDurationCue = playDurationCue
        self.stopDurationCue = stopDurationCue
        self.now = now
    }

    static func live() -> FeedbackSoundService {
        let player = NativeFeedbackSoundPlayer()
        player.prepareResources()
        let service = FeedbackSoundService(playSound: { player.play($0, volume: $1) }, stopSound: { player.stop() },
            playEncouragement: { player.playEncouragement(duration: $0, elapsed: $1, volume: $2) },
            setEncouragementVolume: { player.setEncouragementVolume($0) },
            stopEncouragement: { player.stopEncouragement() },
            playDurationCue: { player.playDurationCue($0, volume: $1, completion: $2) },
            stopDurationCue: { player.stopDurationCue() })
        service.nativePlayer = player
        return service
    }

    func updateHold(_ presentation: HoldPresentation?, enabled: Bool, volume: Double, now: Double,
                    durationCueVolume: Double = 0, trace: SlowHoldTrace? = nil) {
        let previousHold = latestHoldSession
        if case let .holding(session) = presentation { latestHoldSession = session }
        encouragementVolume = enabled ? volume : 0
        setEncouragementVolume(volume)
        guard case let .holding(session) = presentation,
              session != finishedSession,
              now >= session.startedAt, now < session.startedAt + session.duration else {
            holdTrace = nil
            endDurationCue()
            endEncouragement()
            return
        }
        holdTrace = trace?.session == session ? trace : nil
        if previousHold != session {
            endDurationCue()
            if durationCueVolume > 0, session.durationRelation != .standard {
                endEncouragement()
                stopSound()
                durationCueSession = session
                let started = trackPlayback(.openingSoundCall, trace: holdTrace, expectedBy: session.startedAt) {
                    playDurationCue(session.durationRelation, durationCueVolume) { [weak self] in
                        self?.durationCueFinished(for: session)
                    }
                }
                if started { return }
                durationCueSession = nil
            }
        }
        if durationCueVolume == 0 { endDurationCue() }
        startEncouragement(for: session, now: now)
    }

    private func startEncouragement(for session: HoldSession, now: Double, afterCue: Bool = false) {
        guard encouragementVolume > 0, now >= session.startedAt, now < session.startedAt + session.duration else {
            endEncouragement()
            return
        }
        guard durationCueSession == nil else { return }
        guard encouragementSession != session else { return }
        endEncouragement()
        stopSound()
        encouragementSession = session
        trackPlayback(.encouragementSoundCall, trace: holdTrace, expectedBy: afterCue ? now : session.startedAt) {
            playEncouragement(session.duration, now - session.startedAt, encouragementVolume)
        }
    }

    private func durationCueFinished(for session: HoldSession) {
        guard durationCueSession == session else { return }
        durationCueSession = nil
        startEncouragement(for: session, now: now(), afterCue: true)
    }

    func handle(_ event: HoldFeedback?, preferences: FeedbackPreferences, now: Double, trace: SlowHoldTrace? = nil) {
        guard let event, event.sequence > lastSequence else { return }
        lastSequence = event.sequence
        // Snapshots retain the previous outcome. A newer hold owns the audio now,
        // even when its encouragement is muted or disabled.
        if let latestHoldSession, latestHoldSession != event.session,
           latestHoldSession.startedAt >= event.session.startedAt { return }
        finishedSession = event.session
        endDurationCue()
        endEncouragement()
        let preference = preferences[event.kind]
        let maximumAge = event.kind == .failure ? HoldPresentation.failureDisplayTime : HoldPresentation.completionDisplayTime
        guard preference.enabled, preference.volume > 0,
              now >= event.occurredAt, now - event.occurredAt <= maximumAge,
              now >= nextAllowedTime || (event.kind == .failure && lastPlayedKind != .failure) else { return }
        trackPlayback(.outcomeSoundCall, trace: trace, expectedBy: event.occurredAt) {
            playSound(preference.tone, preference.volume)
        }
        lastPlayedKind = event.kind
        nextAllowedTime = now + (event.kind == .failure ? 0.5 : 0.15)
    }

    private func trackPlayback<Result>(_ stage: SlowHoldTrace.Stage, trace: SlowHoldTrace?, expectedBy: Double,
                                       play: () -> Result) -> Result {
        guard let trace, let nativePlayer else { return play() }
        nativePlayer.willPlay = { trace.mark(stage, expectedBy: expectedBy) }
        defer { nativePlayer.willPlay = nil }
        return play()
    }

    func preview(_ preference: FeedbackSoundPreference) {
        guard encouragementSession == nil, durationCueSession == nil else { return }
        guard preference.volume > 0 else { return }
        stopEncouragement()
        playSound(preference.tone, preference.volume)
    }

    func previewEncouragement(duration: Double, volume: Double) {
        guard encouragementSession == nil, durationCueSession == nil, volume > 0 else { return }
        stopSound()
        stopEncouragement()
        playEncouragement(duration, 0, volume)
    }

    func previewDurationCue(_ relation: HoldDurationRelation, volume: Double) {
        guard encouragementSession == nil, durationCueSession == nil, volume > 0 else { return }
        stopSound()
        stopEncouragement()
        _ = playDurationCue(relation, volume) {}
    }

    func stop() {
        lastSequence = 0
        nextAllowedTime = -.infinity
        lastPlayedKind = nil
        latestHoldSession = nil
        finishedSession = nil
        holdTrace = nil
        encouragementSession = nil
        endDurationCue()
        stopEncouragement()
        stopSound()
    }

    private func endDurationCue() {
        guard durationCueSession != nil else { return }
        durationCueSession = nil
        stopDurationCue()
    }

    private func endEncouragement() {
        guard encouragementSession != nil else { return }
        stopEncouragement()
        encouragementSession = nil
    }
}

@MainActor
private final class NativeFeedbackSoundPlayer: NSObject, NSSoundDelegate {
    var willPlay: (() -> Void)?
    private var recordings: [String: Data] = [:]
    private var currentSound: NSSound?
    private var encouragementSound: NSSound?
    private var durationSound: NSSound?
    private var durationSoundCompletion: (() -> Void)?

    func prepareResources() {
        Task.detached(priority: .utility) { [weak self] in
            var data: [String: Data] = [:]
            for url in Bundle.main.urls(forResourcesWithExtension: "wav", subdirectory: "Sounds") ?? [] {
                data[url.deletingPathExtension().lastPathComponent] = try? Data(contentsOf: url)
            }
            await self?.setRecordings(data)
        }
    }

    private func setRecordings(_ data: [String: Data]) { recordings = data }

    private func loadSound(_ name: String) -> NSSound? {
        if let data = recordings[name] { return NSSound(data: data) }
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "Sounds") else {
            return nil
        }
        return NSSound(contentsOf: url, byReference: false)
    }

    func play(_ tone: FeedbackTone, volume: Double) {
        stopEncouragement()
        stopDurationCue()
        guard let sound = loadSound(tone.resourceName) else { return }
        currentSound?.stop()
        sound.volume = Float(volume)
        currentSound = sound
        willPlay?()
        sound.play()
    }

    func stop() {
        currentSound?.stop()
        currentSound = nil
        stopDurationCue()
    }

    func playDurationCue(_ relation: HoldDurationRelation, volume: Double, completion: @escaping () -> Void) -> Bool {
        stop()
        stopEncouragement()
        guard let name = HoldDurationCue.resourceName(for: relation),
              let sound = loadSound(name) else { return false }
        sound.volume = Float(volume)
        sound.delegate = self
        durationSound = sound
        durationSoundCompletion = completion
        willPlay?()
        guard sound.play() else {
            stopDurationCue()
            return false
        }
        return true
    }

    func stopDurationCue() {
        durationSound?.delegate = nil
        durationSound?.stop()
        durationSound = nil
        durationSoundCompletion = nil
    }

    nonisolated func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        let identity = ObjectIdentifier(sound)
        Task { @MainActor [weak self] in
            guard let self, let current = self.durationSound, ObjectIdentifier(current) == identity else { return }
            let completion = self.durationSoundCompletion
            self.stopDurationCue()
            completion?()
        }
    }

    func playEncouragement(duration: Double, elapsed: Double, volume: Double) {
        stop()
        stopEncouragement()
        let holdStarted = ProcessInfo.processInfo.systemUptime - elapsed
        guard volume > 0, elapsed >= 0, elapsed < duration,
              let name = EncouragementCue.resourceName(for: duration),
              let sound = loadSound(name) else { return }
        let offset = ProcessInfo.processInfo.systemUptime - holdStarted
        guard offset < min(duration, sound.duration) else { return }
        sound.volume = Float(volume)
        sound.currentTime = offset
        willPlay?()
        if sound.play() { encouragementSound = sound }
    }

    func setEncouragementVolume(_ volume: Double) {
        encouragementSound?.volume = Float(volume)
    }

    func stopEncouragement() {
        encouragementSound?.stop()
        encouragementSound = nil
    }
}

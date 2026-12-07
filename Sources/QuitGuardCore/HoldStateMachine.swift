public struct ApplicationIdentity: Equatable, Sendable {
    public let processID: Int32
    public let bundleID: String
    public let launchTime: Double?

    public init(processID: Int32, bundleID: String, launchTime: Double? = nil) {
        self.processID = processID
        self.bundleID = bundleID
        self.launchTime = launchTime
    }
}

public struct QuitTarget: Equatable, Sendable {
    public let identity: ApplicationIdentity
    public let name: String

    public init(identity: ApplicationIdentity, name: String) {
        self.identity = identity
        self.name = name
    }
}

public struct KeyModifiers: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let command = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let shift = Self(rawValue: 1 << 3)
    public static let function = Self(rawValue: 1 << 4)
}

public struct KeyInput: Sendable {
    public enum Kind: Sendable { case down, up, modifiersChanged }
    public let kind: Kind
    public let keyCode: UInt16
    public let modifiers: KeyModifiers
    public let isRepeat: Bool

    public init(_ kind: Kind, keyCode: UInt16, modifiers: KeyModifiers, isRepeat: Bool = false) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.isRepeat = isRepeat
    }
}

public struct HoldSession: Equatable, Sendable {
    public let target: QuitTarget
    public let keyCode: UInt16
    public let startedAt: Double
    public let duration: Double
    public let durationRelation: HoldDurationRelation

    public init(target: QuitTarget, keyCode: UInt16, startedAt: Double, duration: Double,
                globalDuration: Double? = nil) {
        self.target = target
        self.keyCode = keyCode
        self.startedAt = startedAt
        self.duration = duration
        durationRelation = .init(duration: duration, globalDuration: globalDuration)
    }

    public func progress(at now: Double) -> Double {
        min(1, max(0, (now - startedAt) / duration))
    }

    public func remaining(at now: Double) -> Double {
        max(0, duration - max(0, now - startedAt))
    }

    // Half the shortest configurable hold. A long scheduling gap cannot
    // establish that the keys stayed down, even if they are down again now.
    private static let maximumObservationGap = HoldDuration.range.lowerBound / 2

    fileprivate func canVerify(at now: Double, lastObservedAt: Double) -> Bool {
        now >= lastObservedAt && now - lastObservedAt <= Self.maximumObservationGap
    }

    public func remainingTenths(at now: Double) -> Int {
        let seconds = remaining(at: now)
        guard seconds > 0 else { return 0 }
        return max(1, Int((seconds * 10 - 0.0000001).rounded(.up)))
    }
}

public struct HoldStateMachine: Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case holding(HoldSession)
        case waitingForRelease(UInt16)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var appSwitcherActive = false
    private var releaseObserved = false
    private var lastHoldObservation = 0.0
    private var adjustmentKey: UInt16?

    public init() {}

    public var hold: HoldSession? {
        if case let .holding(session) = phase { return session }
        return nil
    }

    public func needsTargetForKeyDown(_ keyCode: UInt16) -> Bool {
        switch phase {
        case .idle: true
        case .holding: false
        case let .waitingForRelease(key): releaseObserved && key == keyCode
        }
    }

    /// Returns true only for a Q event whose delivery this machine owns.
    @discardableResult
    public mutating func handle(
        _ input: KeyInput,
        now: Double,
        target: QuitTarget?,
        qKeyCodes: Set<UInt16>,
        enabled: Bool,
        duration: Double,
        globalDuration: Double? = nil
    ) -> Bool {
        if input.kind == .modifiersChanged && !input.modifiers.contains(.command) {
            appSwitcherActive = false
        }
        if input.kind == .down && input.keyCode == 48 && input.modifiers.contains(.command) {
            appSwitcherActive = true
            cancel()
        }

        // A fresh press needs a matching key-up or an observed physical release.
        // Some input tools emit repeated down events without the repeat flag.
        if case let .waitingForRelease(key) = phase,
           input.keyCode == key, input.kind == .down, releaseObserved {
            phase = .idle
            releaseObserved = false
        }

        if let session = hold,
           !enabled || target?.identity != session.target.identity {
            cancel()
        }

        switch phase {
        case .idle:
            guard enabled, !appSwitcherActive,
                  input.kind == .down, input.modifiers == [.command],
                  qKeyCodes.contains(input.keyCode), let target else { return false }
            // A rule can own the shortcut even when the process lifetime is
            // unavailable. Drain that press without arming a quit request.
            guard !input.isRepeat, target.identity.launchTime != nil else {
                phase = .waitingForRelease(input.keyCode)
                return true
            }
            phase = .holding(HoldSession(
                target: target, keyCode: input.keyCode,
                startedAt: now, duration: min(HoldDuration.range.upperBound, max(HoldDuration.range.lowerBound, duration)),
                globalDuration: globalDuration
            ))
            lastHoldObservation = now
            return true

        case let .holding(session):
            if input.keyCode == session.keyCode && input.kind == .up {
                phase = .idle
                releaseObserved = false
                return true
            }
            if input.modifiers != [.command] ||
                (input.kind == .down && input.keyCode != session.keyCode) {
                cancel()
            }
            return input.keyCode == session.keyCode && input.kind != .modifiersChanged

        case let .waitingForRelease(key):
            guard input.keyCode == key, input.kind != .modifiersChanged else { return false }
            if input.kind == .up { phase = .idle; releaseObserved = false }
            return true
        }
    }

    public mutating func cancel() {
        if case let .holding(session) = phase {
            phase = .waitingForRelease(session.keyCode)
            releaseObserved = false
        }
    }

    /// Only the exact hold that requested adjustment can be taken off the quit path.
    public mutating func cancelForAdjustment(_ session: HoldSession, consuming keyCode: UInt16? = nil) -> Bool {
        guard hold == session else { return false }
        cancel()
        if let keyCode { adjustmentKey = keyCode }
        return true
    }

    public mutating func consumeAdjustmentKey(_ keyCode: UInt16, kind: KeyInput.Kind) -> Bool {
        guard keyCode == adjustmentKey, kind != .modifiersChanged else { return false }
        if kind == .up { adjustmentKey = nil }
        return true
    }

    public mutating func connectionInterrupted() {
        cancel()
        adjustmentKey = nil
        releaseObserved = false
        appSwitcherActive = false
    }

    public mutating func observeKeyAlreadyHeldOnConnection(_ key: UInt16) {
        guard phase == .idle else { return }
        phase = .waitingForRelease(key)
        releaseObserved = false
    }

    public mutating func observeCommandRelease() {
        appSwitcherActive = false
    }

    /// A missed observation invalidates this press, including its remaining repeats.
    public mutating func checkContinuity(at now: Double) -> Bool {
        guard let hold else { return false }
        guard hold.canVerify(at: now, lastObservedAt: lastHoldObservation) else {
            cancel()
            return false
        }
        lastHoldObservation = now
        return true
    }

    public var ownedKey: UInt16? {
        switch phase {
        case .idle: nil
        case let .holding(session): session.keyCode
        case let .waitingForRelease(key): key
        }
    }

    public mutating func observePhysicalRelease(of key: UInt16) {
        guard ownedKey == key else { return }
        cancel()
        releaseObserved = true
    }

    /// A deadline approves at most one request; it never depends on key repeat.
    public mutating func approveIfDue(
        now: Double, target: QuitTarget?, shortcutStillHeld: Bool, enabled: Bool
    ) -> HoldSession? {
        guard let session = hold else { return nil }
        guard enabled, shortcutStillHeld,
              target?.identity == session.target.identity else {
            cancel()
            return nil
        }
        guard now - session.startedAt >= session.duration else { return nil }
        phase = .waitingForRelease(session.keyCode)
        releaseObserved = false
        return session
    }
}

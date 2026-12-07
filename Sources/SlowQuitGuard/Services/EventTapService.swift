import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import OSLog
import QuitGuardCore

struct KeyboardAccess: Sendable {
    let accessibility: Bool
    let posting: Bool
    let listening: Bool
    let secureInput: Bool

    static func read() -> Self {
        let listening = CGPreflightListenEventAccess()
        return Self(accessibility: AXIsProcessTrusted(), posting: CGPreflightPostEventAccess(),
                    listening: listening, secureInput: IsSecureEventInputEnabled())
    }
}

// Control data is lock-protected. All tap, timer and state-machine access is
// confined to the named worker thread, including its C callback.
final class EventTapService: @unchecked Sendable {
    private let lock = NSLock()
    private var policy: RuntimePolicy
    private var workerLoop: CFRunLoop?
    private var started = false
    private var stopping = false
    private let onChange: @Sendable (ServiceSnapshot) -> Void
    private let readAccess: @Sendable () -> KeyboardAccess
    private let accessQueue = DispatchQueue(label: "SlowQuitGuard.KeyboardAccess", qos: .userInitiated)
    private var checkingAccess = false
    private let postingQueue = DispatchQueue(label: "SlowQuitGuard.PostingAccess", qos: .userInitiated)
    private var checkingPostingAccess = false
    private var validatedHold: HoldSession?
    private var checkingKeyboardFocus: HoldSession?
    private static let postingPreflightLead = 0.1
    private let logger = Logger(subsystem: "org.slowquitguard.SlowQuitGuard", category: "Protection")

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var healthTimer: CFRunLoopTimer?
    private var holdTimer: CFRunLoopTimer?
    private var machine = HoldStateMachine()
    private var originalQuitEvent: CGEvent?
    private var frontmostPIDAtHoldStart: pid_t?
    private var recovery = RecoveryBackoff()
    private var feedbackRecorder = HoldFeedbackRecorder()
    private var snapshot = ServiceSnapshot()
    private var lastPublished: ServiceSnapshot?
    private var stableSince: Double?
    private var pendingRecoveryReason: String?

    private static let eventTag: Int64 = 0x5351_4755_4152_4401
    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    init(policy: RuntimePolicy, readAccess: @escaping @Sendable () -> KeyboardAccess = KeyboardAccess.read,
         onChange: @escaping @Sendable (ServiceSnapshot) -> Void) {
        self.policy = policy
        self.readAccess = readAccess
        self.onChange = onChange
    }

    func start() {
        let shouldStart = lock.withLock {
            guard !started, !stopping else { return false }
            started = true
            return true
        }
        guard shouldStart else { return }
        let thread = Thread { [self] in run() }
        thread.name = "SlowQuitGuard.Keyboard"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func updatePolicy(_ value: RuntimePolicy) {
        // Before the worker starts there is no hold to cancel. Keep startup
        // changes instead of dropping them because its run loop is not ready.
        let appliedBeforeStart = lock.withLock {
            guard workerLoop == nil else { return false }
            policy = value
            return true
        }
        guard !appliedBeforeStart else { return }
        perform { service in
            let previous = service.lock.withLock {
                let previous = service.policy
                service.policy = value
                return previous
            }
            let availabilityChanged = previous.enabled != value.enabled || previous.sessionActive != value.sessionActive
            if let hold = service.machine.hold,
               availabilityChanged || previous.qKeyCodes != value.qKeyCodes ||
                previous.quitPolicy(for: hold.target) != value.quitPolicy(for: hold.target) {
                service.cancelHold(reason: service.cancellationReason(policy: value))
                service.publish()
            }
            if availabilityChanged { service.refresh() }
        }
    }

    func frontmostApplicationDidChange(to pid: pid_t?) {
        let observedAt = Self.now
        perform { service in
            guard let hold = service.machine.hold, hold.startedAt <= observedAt,
                  service.frontmostPIDAtHoldStart != pid else { return }
            service.cancelHold(reason: .applicationChanged)
            service.publish()
        }
    }

    func reconnect() {
        perform { service in
            service.cancelHold(reason: .repairRequested)
            service.removeTap()
            service.recovery.reset()
            service.pendingRecoveryReason = "手动修复保护"
            service.snapshot.state = .starting
            service.publish()
            service.refresh()
        }
    }

    func requestQuickAdjustment(for session: HoldSession) {
        perform { _ = $0.beginQuickAdjustment(for: session) }
    }

    func requestQuickAdjustment(for target: QuitTarget, whenIdle: @escaping @Sendable () -> Void) {
        perform { service in
            guard let hold = service.machine.hold else { whenIdle(); return }
            guard hold.target.identity == target.identity else { return }
            _ = service.beginQuickAdjustment(for: hold)
        }
    }

    func stop() {
        lock.withLock {
            guard !stopping else { return }
            stopping = true
            guard let workerLoop else { return }
            CFRunLoopPerformBlock(workerLoop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(workerLoop)
        }
    }

    private func perform(_ action: @escaping @Sendable (EventTapService) -> Void) {
        lock.withLock {
            guard !stopping, let workerLoop else { return }
            CFRunLoopPerformBlock(workerLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                guard let self, !self.isStopping else { return }
                autoreleasepool { action(self) }
            }
            CFRunLoopWakeUp(workerLoop)
        }
    }

    private func run() {
        autoreleasepool {
            let loop = CFRunLoopGetCurrent()
            let shouldRun = lock.withLock {
                guard !stopping else { return false }
                workerLoop = loop
                return true
            }
            guard shouldRun else { return }
            defer {
                lock.withLock { workerLoop = nil }
                cancelHold()
                removeTap()
                if let healthTimer { CFRunLoopTimerInvalidate(healthTimer) }
                healthTimer = nil
            }
            healthTimer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 1, 1, 0, 0) { [weak self] _ in
                autoreleasepool { self?.refresh() }
            }
            CFRunLoopAddTimer(loop, healthTimer, .commonModes)
            refresh()
            if !isStopping { CFRunLoopRun() }
        }
    }

    private var currentPolicy: RuntimePolicy { lock.withLock { policy } }
    private var isStopping: Bool { lock.withLock { stopping } }

    private func refresh() {
        guard !isStopping else {
            CFRunLoopStop(CFRunLoopGetCurrent())
            return
        }
        // Pausing needs no permission lookup. At most one system probe can
        // be outstanding, even if a privacy service stalls indefinitely.
        let policy = currentPolicy
        if !policy.enabled || !policy.sessionActive { applyHealth() }
        guard !checkingAccess else { return }
        checkingAccess = true
        let checkStartedAt = Self.now
        accessQueue.async { [weak self, readAccess] in
            let access = readAccess()
            self?.perform { service in
                service.checkingAccess = false
                service.accept(access)
                // A fresh regular probe can also confirm posting permission if
                // the dedicated probe is delayed. Both paths require the live hold.
                if let hold = service.machine.hold, service.snapshot.state == .ready,
                   access.accessibility, access.posting, !access.secureInput,
                   checkStartedAt >= hold.startedAt + hold.duration - Self.postingPreflightLead {
                    service.validatedHold = hold
                    if hold.remaining(at: Self.now) == 0 { service.finishHold(hold) }
                }
            }
        }
    }

    private func accept(_ access: KeyboardAccess) {
        let oldPermissions = (snapshot.accessibilityGranted, snapshot.postingGranted, snapshot.listeningGranted)
        snapshot.accessibilityGranted = access.accessibility
        snapshot.postingGranted = access.posting
        snapshot.listeningGranted = access.listening
        snapshot.secureInput = access.secureInput
        if oldPermissions != (snapshot.accessibilityGranted, snapshot.postingGranted, snapshot.listeningGranted) {
            recovery.reset()
        }

        applyHealth()
    }

    private func applyHealth() {
        let policy = currentPolicy
        let blocked: ProtectionState?
        if !policy.enabled { blocked = .paused }
        else if !policy.sessionActive { blocked = .sessionInactive }
        else if !snapshot.accessibilityGranted { blocked = .accessibilityRequired }
        else if snapshot.secureInput { blocked = .secureInput }
        else if !snapshot.postingGranted { blocked = .postingPermissionRequired }
        else { blocked = nil }

        if let blocked {
            let reason: ShortcutReason = blocked == .paused ? .protectionPaused :
                (blocked == .sessionInactive ? .sessionPaused : (blocked == .secureInput ? .secureInput : .permissionRequired))
            cancelHold(blocked == .paused || blocked == .sessionInactive ? .cancellation : .failure, reason: reason)
            removeTap()
            recovery.reset()
            snapshot.state = blocked
            publish()
            return
        }

        let now = Self.now
        guard recovery.canAttempt(at: now) else {
            publish()
            return
        }

        if let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) {
            reconcilePhysicalRelease()
            if let stableSince, now - stableSince >= 10 { recovery.reset() }
            snapshot.state = .ready
            snapshot.tapEnabled = true
            publish()
            return
        }

        cancelHold(.failure)
        let wasExistingTap = tap != nil
        if let tap, CFMachPortIsValid(tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            if CGEvent.tapIsEnabled(tap: tap) {
                connected(reason: pendingRecoveryReason ?? "监听自动恢复")
                return
            }
        }
        removeTap()
        if createTap() {
            connected(reason: pendingRecoveryReason ?? (wasExistingTap ? "监听已重建" : nil))
        } else {
            recovery.failed(at: now)
            snapshot.state = .connectionFailed
            pendingRecoveryReason = "键盘保护连接失败后重新连接"
            publish()
        }
    }

    private func createTap() -> Bool {
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: quitGuardCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        guard let runSource = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        tap = port
        source = runSource
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard CGEvent.tapIsEnabled(tap: port) else {
            removeTap()
            return false
        }
        return true
    }

    private func removeTap() {
        machine.connectionInterrupted()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        stableSince = nil
        snapshot.tapEnabled = false
    }

    private func connected(reason: String?) {
        reconcilePhysicalRelease()
        let policy = currentPolicy
        if machine.ownedKey == nil, KeyModifiers(CGEventSource.flagsState(.hidSystemState)) == [.command],
           let downKey = policy.qKeyCodes.first(where: { CGEventSource.keyState(.hidSystemState, key: $0) }),
           policy.quitPolicy(for: CurrentApplication.target(rules: policy.rules)).target != nil {
            machine.observeKeyAlreadyHeldOnConnection(downKey)
        }
        stableSince = Self.now
        snapshot.state = .ready
        snapshot.tapEnabled = true
        if let reason {
            snapshot.recoveryCount += 1
            snapshot.lastRecoveryReason = reason
            snapshot.lastRecoveryDate = Date()
        }
        pendingRecoveryReason = nil
        publish()
    }

    fileprivate func receive(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            cancelHold(.failure)
            machine.connectionInterrupted()
            stableSince = nil
            pendingRecoveryReason = type == .tapDisabledByTimeout ? "监听超时后恢复" : "系统停用监听后恢复"
            let firstTimeout = type == .tapDisabledByTimeout && recovery.failureCount == 0
            recovery.failed(at: Self.now)
            snapshot.state = .recovering
            snapshot.tapEnabled = false
            let policy = currentPolicy
            if firstTimeout, !isStopping, policy.enabled, policy.sessionActive,
               let tap, CFMachPortIsValid(tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) {
                    connected(reason: pendingRecoveryReason)
                    return Unmanaged.passUnretained(event)
                }
            }
            publish()
            return Unmanaged.passUnretained(event)
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.eventTag else {
            return Unmanaged.passUnretained(event)
        }
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            if let hold = machine.hold {
                let recipient = CurrentApplication.recipientPID(of: event)
                // The HUD's separate adjustment button can receive clicks without taking key focus.
                if recipient != hold.target.identity.processID && recipient != getpid() {
                    cancelHold(reason: .applicationChanged)
                    publish()
                }
            }
            return Unmanaged.passUnretained(event)
        }
        let kind: KeyInput.Kind
        switch type {
        case .keyDown: kind = .down
        case .keyUp: kind = .up
        case .flagsChanged: kind = .modifiersChanged
        default: return Unmanaged.passUnretained(event)
        }
        guard let keyCode = UInt16(exactly: event.getIntegerValueField(.keyboardEventKeycode)) else {
            return Unmanaged.passUnretained(event)
        }
        guard let policy = lock.withLock({ stopping ? nil : self.policy }) else {
            return Unmanaged.passUnretained(event)
        }
        let enabled = policy.enabled && policy.sessionActive && snapshot.state == .ready
        let before = machine.hold
        let modifiers = KeyModifiers(event.flags)
        let isQuitShortcut = kind == .down && modifiers == [.command] && policy.qKeyCodes.contains(keyCode)
        if machine.consumeAdjustmentKey(keyCode, kind: kind) { return nil }
        // Idle typing never needs a target, per-app rules or an autorepeat
        // lookup. Command-Tab and modifier changes still drive switcher state.
        if machine.phase == .idle, !isQuitShortcut, kind != .modifiersChanged,
           !(kind == .down && keyCode == 48 && modifiers.contains(.command)) {
            return Unmanaged.passUnretained(event)
        }
        let input = KeyInput(kind, keyCode: keyCode, modifiers: modifiers,
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        let receiverChanged = kind == .down && before.map {
            CurrentApplication.recipientPID(of: event) != $0.target.identity.processID
        } == true
        if let before, !receiverChanged, kind == .down, !input.isRepeat, modifiers == [.command], keyCode != before.keyCode,
           policy.eKeyCodes.contains(keyCode), beginQuickAdjustment(for: before, consuming: keyCode) {
            return nil
        }
        let receivedAt = isQuitShortcut ? Self.now : 0
        let eventTime = isQuitShortcut ? Double(event.timestamp) / 1_000_000_000 : 0
        let pressedAt = eventTime > 0 && eventTime <= receivedAt ? eventTime : receivedAt
        // A nonactivating panel can receive keys while another app owns the menu bar.
        // Resolve the WindowServer's recipient only on a possible new hold.
        let application = before?.target ?? (enabled && !machine.appSwitcherActive && isQuitShortcut && machine.needsTargetForKeyDown(keyCode)
            ? CurrentApplication.target(forKeyboardEvent: event, rules: policy.rules) : nil)
        let quit = policy.quitPolicy(for: application)
        let suppress = machine.handle(input, now: pressedAt, target: receiverChanged ? nil : quit.target,
            qKeyCodes: policy.qKeyCodes, enabled: enabled,
            duration: quit.duration, globalDuration: quit.globalDuration)
        if before != machine.hold {
            if let hold = machine.hold {
                frontmostPIDAtHoldStart = NSWorkspace.shared.frontmostApplication?.processIdentifier
                snapshot.holdTrace = SlowHoldTrace(session: hold, tapReceivedAt: receivedAt)
            }
            if let hold = machine.hold, !machine.checkContinuity(at: Self.now) {
                failHold(hold, reason: .timingInterrupted)
                return nil
            }
            if machine.hold == nil {
                recordFeedback(.cancellation, session: before,
                               reason: receiverChanged ? .applicationChanged : cancellationReason(policy: policy, input: input))
            }
            originalQuitEvent = machine.hold == nil ? nil : event.copy()
            updateHoldPresentation()
        } else if before == nil, isQuitShortcut, !input.isRepeat, !machine.appSwitcherActive, enabled {
            if suppress, let target = quit.target, target.identity.launchTime == nil {
                snapshot.lastShortcut = .init(reason: .unverifiedApplication, occurredAt: Date(), applicationName: target.name)
                publish()
            } else if !suppress, let target = quit.unprotectedTarget {
                snapshot.lastShortcut = .init(reason: .unprotectedApplication, occurredAt: Date(), applicationName: target.name)
                publish()
            }
        }
        return suppress ? nil : Unmanaged.passUnretained(event)
    }

    private func beginQuickAdjustment(for session: HoldSession, consuming keyCode: UInt16? = nil) -> Bool {
        let policy = currentPolicy
        guard machine.hold == session, policy.enabled, policy.sessionActive, snapshot.state == .ready,
              shortcutIsHeld(session.keyCode),
              liveApplication(for: session, rules: policy.rules) != nil,
              machine.cancelForAdjustment(session, consuming: keyCode) else { return false }
        originalQuitEvent = nil
        validatedHold = nil
        if let holdTimer { CFRunLoopTimerInvalidate(holdTimer) }
        holdTimer = nil
        snapshot.holdPresentation = .adjusting(session, frontmostPID: frontmostPIDAtHoldStart)
        snapshot.feedback = nil
        snapshot.lastShortcut = .init(reason: .adjustmentOpened, occurredAt: Date(), applicationName: session.target.name)
        snapshot.holdTrace = nil
        publish()
        return true
    }

    private func updateHoldPresentation(completed: HoldSession? = nil, failed: HoldSession? = nil) {
        if let holdTimer { CFRunLoopTimerInvalidate(holdTimer) }
        holdTimer = nil
        if let hold = machine.hold { snapshot.holdPresentation = .holding(hold) }
        else if let failed { snapshot.holdPresentation = .failed(failed, stoppedAt: Self.now) }
        else { snapshot.holdPresentation = completed.map(HoldPresentation.completed) }
        if let hold = machine.hold {
            // UI animation has its own clock. Align the 20 Hz continuity
            // checks to the actual deadline, including fractional preferences.
            let interval = 0.05
            let remaining = hold.remaining(at: Self.now)
            let firstTick = remaining - max(0, ceil(remaining / interval) - 1) * interval
            holdTimer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + firstTick, interval, 0, 0) { [weak self] _ in
                autoreleasepool { self?.checkHold() }
            }
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), holdTimer, .commonModes)
        }
        publish()
    }

    private func cancelHold(_ outcome: HoldFeedbackKind = .cancellation, reason: ShortcutReason? = nil) {
        let session = machine.hold
        recordFeedback(outcome, session: session, reason: reason)
        machine.cancel()
        originalQuitEvent = nil
        if let holdTimer { CFRunLoopTimerInvalidate(holdTimer) }
        holdTimer = nil
        if outcome == .failure, let session {
            snapshot.holdPresentation = .failed(session, stoppedAt: Self.now)
        } else { snapshot.holdPresentation = nil }
    }

    private func recordFeedback(_ kind: HoldFeedbackKind, session: HoldSession?, reason: ShortcutReason? = nil) {
        if let feedback = feedbackRecorder.record(kind, for: session, at: Self.now) {
            snapshot.feedback = feedback
            let resolved = reason ?? (kind == .success ? .requestSent : (kind == .failure ? .listenerInterrupted : .releasedEarly))
            snapshot.holdTrace?.mark(.outcome, at: feedback.occurredAt,
                expectedBy: kind == .success ? feedback.session.startedAt + feedback.session.duration : nil, outcome: resolved)
            snapshot.lastShortcut = .init(reason: resolved, occurredAt: Date(), applicationName: session?.target.name)
            logger.info("Hold ended: outcome=\(kind.rawValue, privacy: .public) reason=\(resolved.rawValue, privacy: .public)")
        }
    }

    private func cancellationReason(policy: RuntimePolicy, input: KeyInput? = nil) -> ShortcutReason {
        if !policy.enabled { return .protectionPaused }
        if !policy.sessionActive { return .sessionPaused }
        if let input {
            return input.kind == .up || !input.modifiers.contains(.command) ? .releasedEarly : .anotherKey
        }
        return .settingsChanged
    }

    private func reconcilePhysicalRelease() {
        if machine.appSwitcherActive, !CGEventSource.flagsState(.hidSystemState).contains(.maskCommand) {
            machine.observeCommandRelease()
        }
        if case let .waitingForRelease(key) = machine.phase,
           !CGEventSource.keyState(.hidSystemState, key: key) {
            machine.observePhysicalRelease(of: key)
        }
    }

    private func shortcutIsHeld(_ key: UInt16) -> Bool {
        CGEventSource.keyState(.hidSystemState, key: key) &&
            KeyModifiers(CGEventSource.flagsState(.hidSystemState)) == [.command]
    }

    private func checkHold() {
        guard !isStopping, let hold = machine.hold else { return }
        let policy = currentPolicy
        let now = Self.now
        guard machine.checkContinuity(at: now) else {
            failHold(hold, reason: .timingInterrupted)
            return
        }
        let physicallyHeld = shortcutIsHeld(hold.keyCode)
        let operational = policy.enabled && policy.sessionActive && snapshot.state == .ready
        guard operational, physicallyHeld else {
            let interrupted = policy.enabled && policy.sessionActive && snapshot.state != .ready
            let reason = interrupted ? ShortcutReason.listenerInterrupted :
                (physicallyHeld ? cancellationReason(policy: policy) : .releasedEarly)
            cancelHold(interrupted ? .failure : .cancellation, reason: reason)
            if !CGEventSource.keyState(.hidSystemState, key: hold.keyCode) {
                machine.observePhysicalRelease(of: hold.keyCode)
            }
            publish()
            return
        }
        let remaining = hold.remaining(at: now)
        if validatedHold == hold {
            if remaining == 0 { finishHold(hold) }
        } else if remaining <= Self.postingPreflightLead, !checkingPostingAccess {
            // Start the mandatory preflight in the final tenth of a second.
            // The optional listening-permission diagnostic may still be busy.
            checkingPostingAccess = true
            postingQueue.async { [weak self] in
                let accessibility = AXIsProcessTrusted()
                let posting = CGPreflightPostEventAccess()
                self?.perform { service in
                    service.checkingPostingAccess = false
                    guard service.machine.hold == hold else { return }
                    guard accessibility && posting else {
                        service.snapshot.accessibilityGranted = accessibility
                        service.snapshot.postingGranted = posting
                        service.applyHealth()
                        return
                    }
                    service.validatedHold = hold
                    if hold.remaining(at: Self.now) == 0 { service.finishHold(hold) }
                }
            }
        }
    }

    private func liveApplication(for hold: HoldSession, rules: ApplicationProtectionRules) -> NSRunningApplication? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmostPIDAtHoldStart,
              let app = NSRunningApplication(processIdentifier: hold.target.identity.processID),
              CurrentApplication.target(for: app, rules: rules)?.identity == hold.target.identity else { return nil }
        return app
    }

    private func finishHold(_ hold: HoldSession, focusConfirmed: Bool = false) {
        guard let app = liveApplication(for: hold, rules: currentPolicy.rules) else {
            cancelHold(reason: .applicationChanged)
            publish()
            return
        }
        if app.processIdentifier != frontmostPIDAtHoldStart, !focusConfirmed {
            guard checkingKeyboardFocus != hold else { return }
            checkingKeyboardFocus = hold
            let pid = hold.target.identity.processID
            postingQueue.async { [weak self] in
                let focused = Self.hasFocusedWindow(pid: pid)
                self?.perform { service in
                    if service.checkingKeyboardFocus == hold { service.checkingKeyboardFocus = nil }
                    guard service.machine.hold == hold else { return }
                    if focused {
                        service.finishHold(hold, focusConfirmed: true)
                    } else {
                        service.failHold(hold, reason: .unverifiedApplication)
                    }
                }
            }
            return
        }
        let reason = sendQuitRequest(to: app, hold: hold)
        switch reason {
        case .requestSent:
            recordFeedback(.success, session: hold)
            originalQuitEvent = nil
            updateHoldPresentation(completed: hold)
        case .releasedEarly, .applicationChanged, .sessionPaused, .protectionPaused:
            cancelHold(reason: reason)
            publish()
        default:
            failHold(hold, reason: reason)
            if reason == .secureInput || reason == .listenerInterrupted { refresh() }
        }
    }

    private static func hasFocusedWindow(pid: pid_t) -> Bool {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.05)
        var frontmost: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFrontmostAttribute as CFString, &frontmost) == .success,
              frontmost as? Bool == true else { return false }
        var window: CFTypeRef?
        return AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &window) == .success &&
            window != nil
    }

    private func failHold(_ hold: HoldSession, reason: ShortcutReason) {
        recordFeedback(.failure, session: hold, reason: reason)
        machine.cancel()
        originalQuitEvent = nil
        updateHoldPresentation(failed: hold)
    }

    // The target and keys can change while preparing either kind of request.
    // Consume the approval only immediately before posting to the captured PID.
    private func approveForPosting(_ hold: HoldSession) -> ShortcutReason {
        let policy = currentPolicy
        guard !isStopping, policy.enabled, policy.sessionActive else { return cancellationReason(policy: policy) }
        guard let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) else { return .listenerInterrupted }
        guard !IsSecureEventInputEnabled() else { return .secureInput }
        guard liveApplication(for: hold, rules: policy.rules) != nil else { return .applicationChanged }
        guard shortcutIsHeld(hold.keyCode) else { return .releasedEarly }
        let now = Self.now
        guard machine.checkContinuity(at: now) else { return .timingInterrupted }
        return machine.approveIfDue(now: now, target: hold.target, shortcutStillHeld: true,
                                    enabled: snapshot.state == .ready) == hold ? .requestSent : .requestNotSent
    }

    private func sendQuitRequest(to app: NSRunningApplication, hold: HoldSession) -> ShortcutReason {
        // Chrome app shims can ignore a replayed key event sent directly to their PID.
        if let bundleID = app.bundleIdentifier, bundleID.hasPrefix("com.google.Chrome."),
           bundleID.contains(".app."), app.executableURL?.lastPathComponent == "app_mode_loader" {
            let approval = approveForPosting(hold)
            guard approval == .requestSent else { return approval }
            snapshot.holdTrace?.mark(.quitRequest, expectedBy: hold.startedAt + hold.duration)
            let sent = app.terminate()
            if sent { logger.info("A normal quit request was sent to the Chrome web app.") }
            return sent ? .requestSent : .requestNotSent
        }

        guard let originalEvent = originalQuitEvent, let down = originalEvent.copy(), let up = originalEvent.copy(),
              let replaySource = CGEventSource(stateID: .privateState) else { return .requestNotSent }
        down.type = .keyDown
        up.type = .keyUp
        for event in [down, up] {
            event.setSource(replaySource)
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            event.timestamp = DispatchTime.now().uptimeNanoseconds
        }
        let approval = approveForPosting(hold)
        guard approval == .requestSent else { return approval }
        snapshot.holdTrace?.mark(.quitRequest, expectedBy: hold.startedAt + hold.duration)
        down.postToPid(hold.target.identity.processID)
        up.postToPid(hold.target.identity.processID)
        logger.info("A normal quit shortcut was sent to the captured application.")
        return .requestSent
    }

    private func publish() {
        guard snapshot != lastPublished else { return }
        snapshot.revision += 1
        if snapshot.state != lastPublished?.state {
            logger.notice("Protection state: \(self.snapshot.state.title, privacy: .public)")
        }
        lastPublished = snapshot
        onChange(snapshot)
    }
}

private func quitGuardCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return autoreleasepool {
        Unmanaged<EventTapService>.fromOpaque(userInfo).takeUnretainedValue().receive(type: type, event: event)
    }
}

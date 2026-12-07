import AppKit
import CoreGraphics
import Darwin
import QuitGuardCore

struct RuntimePolicy: Equatable, Sendable {
    var enabled: Bool
    var globalDuration: Double
    var sessionActive: Bool
    var qKeyCodes: Set<UInt16>
    var rules: ApplicationProtectionRules
    var applicationDurations: [String: ApplicationHoldDuration]
    var eKeyCodes: Set<UInt16> = []

    func quitPolicy(for application: QuitTarget?) -> ApplicationQuitPolicy {
        let target = application.flatMap { rules.isProtected($0.identity.bundleID) ? $0 : nil }
        return ApplicationQuitPolicy(
            target: target, unprotectedTarget: target == nil ? application : nil,
            duration: target.flatMap { applicationDurations[$0.identity.bundleID]?.duration } ?? globalDuration,
            globalDuration: globalDuration
        )
    }
}

struct ApplicationQuitPolicy: Equatable, Sendable {
    var target: QuitTarget?
    var unprotectedTarget: QuitTarget?
    var duration: Double
    var globalDuration: Double
}

enum ProtectionState: Equatable, Sendable {
    case starting
    case ready
    case paused
    case accessibilityRequired
    case postingPermissionRequired
    case secureInput
    case sessionInactive
    case recovering
    case connectionFailed
    case selectionRequired

    var title: String {
        switch self {
        case .starting: "正在连接保护"
        case .ready: "防误触保护已开启"
        case .paused: "已手动暂停"
        case .accessibilityRequired: "需要\(PermissionSettingsDestination.deviceControl.title)授权"
        case .postingPermissionRequired: "暂时无法发送退出快捷键"
        case .secureInput: "安全输入期间暂停"
        case .sessionInactive: "当前会话已暂停"
        case .recovering: "正在恢复保护"
        case .connectionFailed: "保护尚未连接"
        case .selectionRequired: "请添加已保护应用"
        }
    }

    var detail: String {
        switch self {
        case .starting: "正在检查授权并连接键盘保护。"
        case .ready: "短按 ⌘Q 会被取消；按住至进度完成后，向当前应用发送正常退出请求。"
        case .paused: "⌘Q 按原有方式工作。重新启用后恢复长按保护。"
        case .accessibilityRequired: "请在系统设置的“\(PermissionSettingsDestination.deviceControl.title)”中允许 SlowQuitGuard，以便拦截 ⌘Q。授权后会自动检查。"
        case .postingPermissionRequired: "系统尚未允许发送退出快捷键。请检查“\(PermissionSettingsDestination.deviceControl.title)”授权；若开关已打开，请重新打开 SlowQuitGuard。"
        case .secureInput: "macOS 安全输入正在限制键盘监听。保护暂时不可用；安全输入结束后会自动检查并恢复。"
        case .sessionInactive: "睡眠或会话切换期间暂停保护，返回当前会话后自动检查并恢复。"
        case .recovering: "键盘监听已中断，正在自动重新连接。本次尚未完成的长按已取消，请恢复后重新按键。"
        case .connectionFailed: "暂时无法建立键盘监听。SlowQuitGuard 会自动重试，也可以点按“修复保护”。"
        case .selectionRequired: "当前使用白名单模式。请在“已保护应用”中添加要使用长按退出的应用。"
        }
    }

    var symbol: String {
        switch self {
        case .ready: "checkmark.shield"
        case .paused, .secureInput, .sessionInactive: "shield.slash"
        case .starting, .recovering: "arrow.triangle.2.circlepath"
        default: "exclamationmark.shield"
        }
    }
}

struct ServiceSnapshot: Equatable, Sendable {
    var revision: UInt64 = 0
    var state: ProtectionState = .starting
    var holdPresentation: HoldPresentation?
    var holdTrace: SlowHoldTrace?
    var feedback: HoldFeedback?
    var lastShortcut: ShortcutDiagnostic?
    var accessibilityGranted = false
    var postingGranted = false
    var listeningGranted = false
    var tapEnabled = false
    var secureInput = false
    var recoveryCount = 0
    var lastRecoveryReason: String?
    var lastRecoveryDate: Date?

    func currentPresentation(at now: Double) -> HoldPresentation? {
        switch holdPresentation {
        case let .holding(hold) where now >= hold.startedAt + hold.duration:
            return nil
        case .completed where feedback.map({ now - $0.occurredAt > HoldPresentation.completionDisplayTime }) == true:
            return nil
        case let .failed(_, stoppedAt) where now - stoppedAt > HoldPresentation.failureDisplayTime:
            return nil
        default:
            return holdPresentation
        }
    }
}

enum HoldPresentation: Equatable, Sendable {
    static let completionDisplayTime = 0.24
    static let failureDisplayTime = 1.0

    case holding(HoldSession)
    case adjusting(HoldSession, frontmostPID: pid_t?)
    case completed(HoldSession)
    case failed(HoldSession, stoppedAt: Double)
}

// Only the keyboard worker submits. A blocked main actor needs the current
// hold and most recent outcome, both of which are in the newest snapshot.
final class ServiceSnapshotDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: ServiceSnapshot?
    private let consume: @MainActor @Sendable (ServiceSnapshot) -> Void

    init(consume: @escaping @MainActor @Sendable (ServiceSnapshot) -> Void) {
        self.consume = consume
    }

    func submit(_ value: ServiceSnapshot) {
        let previous = lock.withLock {
            let previous = pending
            pending = value
            return previous
        }
        if let previous {
            if let displaced = previous.holdTrace, displaced != value.holdTrace {
                displaced.mark(.coalesced)
            }
            return
        }
        Task { @MainActor in
            let latest = lock.withLock {
                defer { pending = nil }
                return pending
            }
            if let latest { consume(latest) }
        }
    }
}

enum GuardSettingsTab: Hashable, CaseIterable {
    case general, applications, durations, sounds

    var title: String {
        switch self {
        case .general: "通用"
        case .applications: "应用名单"
        case .durations: "自定义时长"
        case .sounds: "声音"
        }
    }

    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .applications: "list.bullet"
        case .durations: "timer"
        case .sounds: "speaker.wave.2"
        }
    }
}

enum CurrentApplication {
    static func recipientPID(of event: CGEvent) -> pid_t? {
        guard let pid = pid_t(exactly: event.getIntegerValueField(.eventTargetUnixProcessID)), pid > 0 else { return nil }
        return pid
    }

    static func target(forKeyboardEvent event: CGEvent, rules: ApplicationProtectionRules) -> QuitTarget? {
        guard let pid = recipientPID(of: event) else { return nil }
        return target(for: NSRunningApplication(processIdentifier: pid), rules: rules)
    }

    static func target(for app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
                       rules: ApplicationProtectionRules) -> QuitTarget? {
        guard let app, !app.isTerminated, let bundleID = app.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier, bundleID != "com.apple.finder" else { return nil }
        switch app.activationPolicy {
        case .regular: break
        case .accessory where rules.protectedBundleIDs.contains(bundleID) || rules.excludedBundleIDs.contains(bundleID): break
        default: return nil
        }
        let pid = app.processIdentifier
        let launchTime = pid > 0 ? (app.launchDate?.timeIntervalSince1970 ?? processStartTime(for: pid)) : nil
        return QuitTarget(
            identity: .init(processID: pid, bundleID: bundleID, launchTime: launchTime),
            name: app.localizedName ?? bundleID
        )
    }

    // A GUI process started by its launcher can lack a Launch Services date.
    // Its kernel start time still distinguishes separate lifetimes of the same PID.
    private static func processStartTime(for pid: pid_t) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == pid, info.pbi_start_tvsec > 0 else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }
}

extension KeyModifiers {
    init(_ flags: CGEventFlags) {
        self = []
        if flags.contains(.maskCommand) { insert(.command) }
        if flags.contains(.maskControl) { insert(.control) }
        if flags.contains(.maskAlternate) { insert(.option) }
        if flags.contains(.maskShift) { insert(.shift) }
        if flags.contains(.maskSecondaryFn) { insert(.function) }
    }
}

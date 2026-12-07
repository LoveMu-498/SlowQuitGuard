import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import Observation
import QuitGuardCore
import UniformTypeIdentifiers

@MainActor
@Observable
final class ProtectionModel {
    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "protectionEnabled")
            updatePolicy()
        }
    }
    var holdDuration: Double {
        didSet {
            defaults.set(holdDuration, forKey: "holdDuration")
            updatePolicy()
        }
    }
    private(set) var snapshot = ServiceSnapshot()
    private(set) var menuTarget: RunningApplicationItem?
    private(set) var menuTargetIsPrevious = false
    private(set) var runningApplications: [RunningApplicationItem] = []
    private(set) var settingsActivity = ApplicationActivity()
    let permissions = PermissionCoordinator()
    let soundSettings = SoundSettingsStore.live()
    let loginItem = LoginItemController.live()
    @ObservationIgnored private let feedbackSounds = FeedbackSoundService.live()
    @ObservationIgnored private let audioOutput = AudioOutputMonitor()
    @ObservationIgnored let settingsWindow = SettingsWindowPresenter()
    var settingsTab: GuardSettingsTab = .general
    var settingsApplicationRequest: StoredApplication?
    private var rules: ApplicationProtectionRules
    private var storedApplications: [String: StoredApplication]
    private var applicationDurations: [String: ApplicationHoldDuration]
    var applicationSelectionMessage: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var service: EventTapService?
    @ObservationIgnored private var serviceGeneration: UInt64 = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var layoutObserver: NSObjectProtocol?
    @ObservationIgnored private var workspaceObservation: NSKeyValueObservation?
    @ObservationIgnored private var observedApplications: [NSRunningApplication: StoredApplication] = [:]
    @ObservationIgnored private var exitHistory = ApplicationExitHistory()
    @ObservationIgnored private var lastSettingsForeground: NSRunningApplication?
    @ObservationIgnored private var activityExpiry: Task<Void, Never>?
    @ObservationIgnored private var qKeyCodes = KeyboardLayoutResolver.qKeyCodes()
    @ObservationIgnored private var eKeyCodes = KeyboardLayoutResolver.eKeyCodes()
    @ObservationIgnored private var awake = true
    @ObservationIgnored private var sessionActive = true
    @ObservationIgnored private let overlay = HoldOverlayController()
    @ObservationIgnored private let adjustment = QuickAdjustmentPanel()
    @ObservationIgnored private var lastExternalTarget: RunningApplicationItem?
    @ObservationIgnored private var menuObserver: NSObjectProtocol?
    @ObservationIgnored private var menuBeginObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: "protectionEnabled") as? Bool ?? true
        let storedDuration = defaults.double(forKey: "holdDuration")
        holdDuration = HoldDuration.range.contains(storedDuration) ? storedDuration : HoldDuration.defaultValue
        let mode = ApplicationProtectionRules.Mode(rawValue: defaults.string(forKey: "protectionMode") ?? "") ?? .blacklist
        let rules = ApplicationProtectionRules(mode: mode,
            protectedBundleIDs: Set(defaults.stringArray(forKey: "protectedBundleIDs") ?? []),
            excludedBundleIDs: Set(defaults.stringArray(forKey: "excludedBundleIDs") ?? []))
        self.rules = rules
        let records = defaults.data(forKey: "applicationRecords").flatMap { try? JSONDecoder().decode([StoredApplication].self, from: $0) } ?? []
        let ruleIDs = rules.protectedBundleIDs.union(rules.excludedBundleIDs)
        let activeRecords = records.filter { ruleIDs.contains($0.bundleID) }
        storedApplications = Dictionary(activeRecords.map { ($0.bundleID, $0) }, uniquingKeysWith: { _, newer in newer })
        if activeRecords.count != records.count, let data = try? JSONEncoder().encode(activeRecords) {
            defaults.set(data, forKey: "applicationRecords")
        }
        let durations = defaults.data(forKey: "applicationHoldDurations").flatMap {
            try? JSONDecoder().decode([ApplicationHoldDuration].self, from: $0)
        } ?? []
        applicationDurations = Dictionary(durations.filter { HoldDuration.tenthsRange.contains($0.tenths) }
            .map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
    }

    var displayState: ProtectionState {
        if !enabled { return .paused }
        if snapshot.state == .ready && rules.mode == .whitelist && rules.protectedBundleIDs.isEmpty { return .selectionRequired }
        return snapshot.state
    }
    var protectionMode: ApplicationProtectionRules.Mode {
        get { rules.mode }
        set { rules.setMode(newValue); saveRules() }
    }
    var protectedApplications: [StoredApplication] { records(for: rules.protectedBundleIDs) }
    var excludedApplications: [StoredApplication] { records(for: rules.excludedBundleIDs) }
    var excludedBundleIDs: [String] { rules.excludedBundleIDs.sorted() }
    var durationLabel: String { Self.durationLabel(holdDuration) }

    static func durationLabel(_ seconds: Double) -> String {
        seconds.formatted(.number.precision(.fractionLength(1))) + " 秒"
    }

    var customApplicationDurations: [ApplicationHoldDuration] {
        applicationDurations.values.map { duration in
            ApplicationHoldDuration(application: ApplicationCatalog.record(for: duration.id, saved: duration.application),
                                    tenths: duration.tenths)
        }.sorted {
            let order = $0.application.name.localizedStandardCompare($1.application.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func customDuration(for bundleID: String) -> ApplicationHoldDuration? { applicationDurations[bundleID] }

    func durationLabel(for bundleID: String) -> String {
        Self.durationLabel(customDuration(for: bundleID)?.duration ?? holdDuration)
    }

    func saveDuration(_ tenths: Int?, for application: StoredApplication) {
        if let tenths {
            guard HoldDuration.tenthsRange.contains(tenths) else { return }
            let value = ApplicationHoldDuration(application: application, tenths: tenths)
            guard applicationDurations[value.id] != value else { return }
            applicationDurations[value.id] = value
        } else {
            guard applicationDurations.removeValue(forKey: application.bundleID) != nil else { return }
        }
        if let data = try? JSONEncoder().encode(Array(applicationDurations.values)) {
            defaults.set(data, forKey: "applicationHoldDurations")
        }
        updatePolicy()
        synchronizeObservedApplication(application.id)
    }

    func start() {
        guard service == nil else { return }
        overlay.onAdjust = { [weak self] session in self?.service?.requestQuickAdjustment(for: session) }
        overlay.warmUp()
        prepareMenu()
        settingsWindow.onBecomeKey = { [weak self] in self?.refreshSettingsActivity() }
        snapshot = ServiceSnapshot()
        serviceGeneration += 1
        let generation = serviceGeneration
        let delivery = ServiceSnapshotDelivery { [weak self] value in
            guard let self, self.service != nil, self.serviceGeneration == generation else { return }
            let receivedAt = SlowHoldTrace.now
            let presentation = value.currentPresentation(at: receivedAt)
            let previous = self.snapshot.holdPresentation
            let previousState = self.snapshot.state
            let trace = value.holdTrace
            let outcome = value.feedback.flatMap { $0.session == trace?.session ? $0 : nil }
            if let outcome {
                trace?.mark(.outcomeMainReceived, at: receivedAt, expectedBy: outcome.occurredAt)
            } else if case .holding = value.holdPresentation, let trace {
                trace.mark(.mainReceived, at: receivedAt, expectedBy: trace.session.startedAt)
            }
            self.snapshot = value
            self.updateAudioMonitoring()
            if previousState != .ready, self.displayState == .ready, self.awake, self.sessionActive {
                self.overlay.refreshScreenPlacement()
            }
            if previous != value.holdPresentation {
                if case let .adjusting(hold, frontmostPID) = presentation {
                    self.openQuickAdjustment(after: hold, frontmostPID: frontmostPID)
                } else {
                    if case .holding = presentation { self.adjustment.close() }
                    self.overlay.present(presentation, showsPerimeterProgress: self.audioOutput.hasConfirmedSilence, trace: trace)
                }
                if presentation != nil, let trace {
                    trace.mark(outcome == nil ? .overlaySubmitted : .outcomeOverlaySubmitted,
                        expectedBy: outcome?.occurredAt ?? trace.session.startedAt)
                }
            }
            let now = SlowHoldTrace.now
            let preferences = self.soundSettings.preferences
            self.feedbackSounds.updateHold(value.state == .ready ? value.holdPresentation : nil,
                enabled: preferences.encouragementEnabled, volume: preferences.encouragementVolume, now: now,
                durationCueVolume: preferences.durationCueEnabled ? preferences.durationCueVolume : 0, trace: trace)
            self.feedbackSounds.handle(value.feedback, preferences: preferences, now: now,
                trace: outcome == nil ? nil : trace)
            self.permissions.acceptRuntimeState(self.displayState)
        }
        let worker = EventTapService(policy: makePolicy(), onChange: delivery.submit)
        service = worker
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsWindow.menuDidClose() }
        }
        menuBeginObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.settingsWindow.isTrackingMenu { self.updateFrontmostApplication(NSWorkspace.shared.frontmostApplication) }
                self.settingsWindow.menuDidBegin()
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.updateFrontmostApplication(activated) }
        })
        observe(center, NSWorkspace.activeSpaceDidChangeNotification) {
            if $0.displayState == .ready { $0.overlay.refreshScreenPlacement(invalidate: true) }
            else { $0.overlay.clearScreenPlacement() }
        }
        workspaceApplicationsChanged(NSWorkspace.shared.runningApplications, now: .now)
        // Running Applications also covers accessory apps that don't post a workspace quit notification.
        workspaceObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, change in
            let applications = change.kind == .setting ? change.newValue : NSWorkspace.shared.runningApplications
            guard let applications else { return }
            let now = Date.now
            DispatchQueue.main.async { [weak self] in
                self?.workspaceApplicationsChanged(applications, now: now)
            }
        }
        observe(center, NSWorkspace.willSleepNotification) { $0.awake = false; $0.updatePolicy() }
        observe(center, NSWorkspace.didWakeNotification) { $0.awake = true; $0.updatePolicy() }
        observe(center, NSWorkspace.screensDidSleepNotification) { $0.awake = false; $0.updatePolicy() }
        observe(center, NSWorkspace.screensDidWakeNotification) { $0.awake = true; $0.updatePolicy() }
        observe(center, NSWorkspace.sessionDidResignActiveNotification) { $0.sessionActive = false; $0.updatePolicy() }
        observe(center, NSWorkspace.sessionDidBecomeActiveNotification) {
            $0.sessionActive = true
            $0.prepareMenu()
            $0.updatePolicy()
        }
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.qKeyCodes = KeyboardLayoutResolver.qKeyCodes()
                self.eKeyCodes = KeyboardLayoutResolver.eKeyCodes()
                self.updatePolicy()
            }
        }
        worker.start()
    }

    func stop() {
        audioOutput.setActive(false)
        overlay.clearScreenPlacement()
        service?.stop()
        service = nil
        workspaceObservation?.invalidate()
        workspaceObservation = nil
        observedApplications.removeAll()
        activityExpiry?.cancel()
        activityExpiry = nil
        settingsWindow.onBecomeKey = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        if let layoutObserver { DistributedNotificationCenter.default().removeObserver(layoutObserver) }
        layoutObserver = nil
        if let menuObserver { NotificationCenter.default.removeObserver(menuObserver) }
        if let menuBeginObserver { NotificationCenter.default.removeObserver(menuBeginObserver) }
        menuObserver = nil
        menuBeginObserver = nil
        overlay.dismissImmediately()
        adjustment.close()
        feedbackSounds.stop()
    }

    func repairProtection() {
        service?.reconnect()
    }

    func previewSound(_ preference: FeedbackSoundPreference) { feedbackSounds.preview(preference) }

    func previewEncouragement() {
        feedbackSounds.previewEncouragement(duration: holdDuration, volume: soundSettings.preferences.encouragementVolume)
    }

    func previewDurationCue(_ relation: HoldDurationRelation) {
        feedbackSounds.previewDurationCue(relation, volume: soundSettings.preferences.durationCueVolume)
    }

    func updateSoundPreferences(_ preferences: FeedbackPreferences) {
        soundSettings.preferences = preferences
        feedbackSounds.updateHold(snapshot.state == .ready ? snapshot.holdPresentation : nil,
            enabled: preferences.encouragementEnabled,
            volume: preferences.encouragementVolume,
            now: Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000,
            durationCueVolume: preferences.durationCueEnabled ? preferences.durationCueVolume : 0)
    }

    func prepareMenu() {
        runningApplications = ApplicationCatalog.running(rules: rules)
        updateFrontmostApplication(NSWorkspace.shared.frontmostApplication)
    }

    func isProtected(_ bundleID: String) -> Bool { rules.isProtected(bundleID) }

    func explicitProtection(for id: String) -> Bool? {
        if rules.protectedBundleIDs.contains(id) { return true }
        if rules.excludedBundleIDs.contains(id) { return false }
        return nil
    }

    func openSettings(tab: GuardSettingsTab? = nil) {
        adjustment.close()
        if let tab { settingsTab = tab }
        refreshSettingsActivity()
        settingsWindow.show(model: self)
    }

    func openSettings(for application: StoredApplication) {
        settingsApplicationRequest = application
        openSettings(tab: .applications)
    }

    func openQuickAdjustment(for item: RunningApplicationItem) {
        let target = item.target
        guard let service else { showQuickAdjustment(for: target); return }
        let generation = serviceGeneration
        service.requestQuickAdjustment(for: target) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.service != nil, self.serviceGeneration == generation else { return }
                self.showQuickAdjustment(for: target)
            }
        }
    }

    private func openQuickAdjustment(after hold: HoldSession, frontmostPID: pid_t?) {
        let anchor = overlay.frame(for: hold)
        overlay.dismissImmediately()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmostPID else { return }
        showQuickAdjustment(for: hold.target, after: hold, anchor: anchor)
    }

    private func showQuickAdjustment(for target: QuitTarget, after hold: HoldSession? = nil, anchor: NSRect? = nil) {
        let activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard awake, sessionActive,
              hold != nil || activePID == target.identity.processID || activePID == ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: target.identity.processID),
              CurrentApplication.target(for: app, rules: rules)?.identity == target.identity else { return }
        let item = RunningApplicationItem(target: target, application: app)
        adjustment.show(target: item.target, application: item.record, icon: item.icon, model: self,
                        hold: hold, anchor: anchor)
    }

    private func refreshSettingsActivity(now: Date = .now) {
        let running = NSWorkspace.shared.runningApplications.compactMap { activityRecord(for: $0) }
        let activity = ApplicationActivity(running: running, recent: exitHistory.current(at: now),
                                           foregroundID: lastSettingsForeground.flatMap { activityRecord(for: $0)?.id })
        if settingsActivity != activity { settingsActivity = activity }
        scheduleActivityExpiry()
    }

    private func workspaceApplicationsChanged(_ applications: [NSRunningApplication], now: Date) {
        guard service != nil else { return }
        let remaining = Set(applications.filter { !$0.isTerminated })
        if let target = adjustment.target, !remaining.contains(where: { $0.processIdentifier == target.identity.processID }) {
            adjustment.close()
        }
        let runningBundleIDs = Set(remaining.compactMap(\.bundleIdentifier))
        for (app, record) in observedApplications where !remaining.contains(app) && !runningBundleIDs.contains(record.id) {
            exitHistory.record(record, now: now)
        }
        observedApplications = Dictionary(applications.compactMap { app in
            activityRecord(for: app).map { (app, $0) }
        }, uniquingKeysWith: { first, _ in first })
        prepareMenu()
    }

    private func scheduleActivityExpiry() {
        activityExpiry?.cancel()
        activityExpiry = nil
        guard let expiration = settingsActivity.recent.map(\.time).min()?.addingTimeInterval(ApplicationExitHistory.lifetime) else {
            return
        }
        let delay = max(0, expiration.timeIntervalSinceNow)
        activityExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.settingsWindow.visibleWindow != nil else { return }
            // Expiring candidates does not pull newer activity into a list being edited.
            let remaining = self.settingsActivity.recent.filter {
                Date.now.timeIntervalSince($0.time) < ApplicationExitHistory.lifetime
            }
            if remaining != self.settingsActivity.recent { self.settingsActivity.recent = remaining }
            self.scheduleActivityExpiry()
        }
    }

    private func synchronizeObservedApplication(_ id: String) {
        guard service != nil else { return }
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == id && !app.isTerminated {
            observedApplications[app] = activityRecord(for: app)
        }
    }

    private func activityRecord(for app: NSRunningApplication) -> StoredApplication? {
        guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
              id != "com.apple.finder", !app.isTerminated else { return nil }
        let configured = explicitProtection(for: id) != nil || applicationDurations[id] != nil
        guard app.activationPolicy == .regular || (app.activationPolicy == .accessory && configured) else { return nil }
        return StoredApplication(bundleID: id, name: app.localizedName ?? id, path: app.bundleURL?.path)
    }

    func setProtection(_ enabled: Bool, for bundleID: String) {
        setProtection(enabled, for: storedApplications[bundleID] ?? ApplicationCatalog.record(for: bundleID))
    }

    func setProtection(_ enabled: Bool, for application: StoredApplication) {
        let id = application.bundleID
        rules.setProtection(enabled, for: id)
        if storedApplications[id] == nil { storedApplications[id] = application }
        saveRules()
    }

    func removeExclusion(_ id: String) { setProtection(true, for: id) }

    func restoreDefault(for id: String) { rules.restoreDefault(for: id); saveRules() }

    func excludedAppName(_ id: String) -> String {
        runningApplications.first(where: { $0.bundleID == id })?.name ?? ApplicationCatalog.name(for: id)
    }

    func checkPermissionsOnOpen() {
        permissions.showIfNeeded(for: displayState)
    }

    func chooseApplications(protected: Bool) {
        let panel = applicationPicker()
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        panel.message = protected ? "选择要加入“已保护应用”的 App" : "选择要加入“已排除应用”的 App"
        presentApplicationPicker(panel) { [weak self] response in
            Task { @MainActor [weak self] in
                guard let self, response == .OK else { return }
                var added = false
                for url in panel.urls {
                    guard let record = ApplicationCatalog.record(for: url) else { continue }
                    self.storedApplications[record.bundleID] = record
                    self.rules.setProtection(protected, for: record.bundleID)
                    added = true
                }
                self.applicationSelectionMessage = added ? nil : "没有找到可添加的应用。请选择 App 文件。"
                self.saveRules()
            }
        }
    }

    func chooseApplicationForDuration(_ selected: @escaping (StoredApplication?) -> Void) {
        let panel = applicationPicker()
        panel.prompt = "选择"
        presentApplicationPicker(panel) { response in
            Task { @MainActor in
                guard response == .OK else { return }
                selected(panel.url.flatMap { ApplicationCatalog.record(for: $0) })
            }
        }
    }

    private func applicationPicker() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        return panel
    }

    private func presentApplicationPicker(_ panel: NSOpenPanel,
                                          completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        if let window = settingsWindow.visibleWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func records(for ids: Set<String>) -> [StoredApplication] {
        ids.map { id in
            ApplicationCatalog.record(for: id, saved: storedApplications[id])
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func saveRules() {
        defaults.set(rules.mode.rawValue, forKey: "protectionMode")
        defaults.set(rules.protectedBundleIDs.sorted(), forKey: "protectedBundleIDs")
        defaults.set(rules.excludedBundleIDs.sorted(), forKey: "excludedBundleIDs")
        let ruleIDs = rules.protectedBundleIDs.union(rules.excludedBundleIDs)
        storedApplications = storedApplications.filter { ruleIDs.contains($0.key) }
        if let data = try? JSONEncoder().encode(Array(storedApplications.values)) { defaults.set(data, forKey: "applicationRecords") }
        updatePolicy()
        if service != nil {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .accessory && !app.isTerminated {
                observedApplications[app] = activityRecord(for: app)
            }
            prepareMenu()
        }
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        action: @escaping @MainActor (ProtectionModel) -> Void
    ) {
        observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        })
    }

    func updateFrontmostApplication(_ app: NSRunningApplication?) {
        if let app, activityRecord(for: app) != nil { lastSettingsForeground = app }
        let target = CurrentApplication.target(for: app, rules: rules)
        service?.frontmostApplicationDidChange(to: app?.processIdentifier)
        if awake, sessionActive, displayState == .ready { overlay.refreshScreenPlacement() }
        overlay.prepareTarget(target)
        let isOwnApplication = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        if let adjusted = adjustment.target, !isOwnApplication, adjusted.identity.processID != app?.processIdentifier {
            adjustment.foregroundDidChange()
        }
        if !isOwnApplication {
            if let app, let target { lastExternalTarget = RunningApplicationItem(target: target, application: app) }
            else { lastExternalTarget = nil }
        }
        guard !settingsWindow.isTrackingMenu else { return }
        if isOwnApplication, let previous = lastExternalTarget,
           previous.target.identity.launchTime == nil ||
            CurrentApplication.target(for: previous.application, rules: rules)?.identity != previous.target.identity {
            lastExternalTarget = nil
        }
        menuTarget = lastExternalTarget
        menuTargetIsPrevious = isOwnApplication && menuTarget != nil
    }

    func makePolicy() -> RuntimePolicy {
        RuntimePolicy(enabled: enabled, globalDuration: holdDuration, sessionActive: awake && sessionActive,
                      qKeyCodes: qKeyCodes, rules: rules, applicationDurations: applicationDurations, eKeyCodes: eKeyCodes)
    }

    private func updatePolicy() {
        updateAudioMonitoring()
        if !enabled || !awake || !sessionActive { overlay.clearScreenPlacement() }
        if !awake || !sessionActive { adjustment.close() }
        service?.updatePolicy(makePolicy())
    }

    private func updateAudioMonitoring() {
        audioOutput.setActive(service != nil && awake && sessionActive && displayState == .ready)
    }
}

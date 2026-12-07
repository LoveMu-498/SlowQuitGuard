import AppKit
import QuartzCore
import QuitGuardCore
import SwiftUI
import Testing
@testable import SlowQuitGuard

@Suite(.serialized)
@MainActor
struct PresentationTests {
    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
    private static let target = QuitTarget(identity: .init(processID: 123, bundleID: "test.editor"), name: "文本编辑")

    @Test func aBusyMainActorReceivesOnlyTheLatestKeyboardSnapshot() async throws {
        let hold = HoldSession(target: Self.target, keyCode: 12, startedAt: Self.now, duration: 1)
        var received: [ServiceSnapshot] = []
        let delivery = ServiceSnapshotDelivery { received.append($0) }
        // The main actor stays occupied until the producer has processed release.
        DispatchQueue(label: "test.keyboard").sync {
            for revision in 1...1000 {
                var snapshot = ServiceSnapshot()
                snapshot.revision = UInt64(revision)
                snapshot.holdPresentation = revision == 1000 ? nil : .holding(hold)
                delivery.submit(snapshot)
            }
        }
        #expect(received.isEmpty)
        let deadline = Self.now + 2
        while received.isEmpty && Self.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(received.map(\.revision) == [1000])
        #expect(received.first?.holdPresentation == nil)
    }

    @Test func theHUDAndOutcomeAudioSkipExpiredFeedbackAfterAMainThreadStall() {
        let hold = HoldSession(target: Self.target, keyCode: 12, startedAt: 10, duration: 1)
        var snapshot = ServiceSnapshot()
        snapshot.holdPresentation = .holding(hold)
        #expect(snapshot.currentPresentation(at: 10.1) == .holding(hold))
        #expect(snapshot.currentPresentation(at: 11.5) == nil)
        snapshot.feedback = HoldFeedback(sequence: 1, kind: .success, session: hold, occurredAt: 11)
        snapshot.holdPresentation = .completed(hold)
        #expect(snapshot.currentPresentation(at: 11.1) == .completed(hold))
        #expect(snapshot.currentPresentation(at: 11.5) == nil)
        let sounds = FeedbackSoundService(playSound: { _, _ in Issue.record("Stale sound after a stall") })
        sounds.handle(snapshot.feedback, preferences: .init(), now: 11.5)
        snapshot.holdPresentation = .failed(hold, stoppedAt: 11)
        #expect(snapshot.currentPresentation(at: 11.5) == snapshot.holdPresentation)
        #expect(snapshot.currentPresentation(at: 12.5) == nil)
    }

    @Test func continuousProgressUsesPresentationFramesAndDoesNotRestart() async throws {
        _ = NSApplication.shared
        let track = HoldRingTrack(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
        let window = PreviewPanel(contentRect: NSRect(x: -10000, y: -10000, width: 96, height: 96),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = track
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let session = HoldSession(target: Self.target, keyCode: 12, startedAt: Self.now, duration: 2)
        track.configure(session: session, phase: .holding)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(150))
        let first = track.displayedProgress
        track.configure(session: session, phase: .holding)
        try await Task.sleep(for: .milliseconds(200))
        let second = track.displayedProgress
        #expect(first > 0 && first < 0.5)
        #expect(second > first && second < 0.8)
        track.configure(session: session, phase: .completed)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(40))
        #expect(abs(track.displayedProgress - 1) < 0.001)
        try saveJSON(["first": first, "second": second, "completed": track.displayedProgress], name: "ring-progress-samples-0.4.1.json")
    }

    @Test func overlayReusesTheHostAndShowsTheCompletedFrame() async throws {
        _ = NSApplication.shared
        let overlay = HoldOverlayController(screenFrame: NSRect(x: -10000, y: -10000, width: 600, height: 400))
        defer { overlay.dismissImmediately() }
        let first = HoldSession(target: Self.target, keyCode: 12, startedAt: Self.now, duration: 2)
        overlay.present(.holding(first))
        try await Task.sleep(for: .milliseconds(150))
        #expect(overlay.isVisible)
        let initialHost = try #require(overlay.hostingView)
        overlay.present(.holding(first))
        #expect(overlay.hostingView === initialHost)
        overlay.present(.completed(first))
        #expect(overlay.isVisible)
        let deadline = Self.now + 2
        while overlay.isVisible, Self.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!overlay.isVisible)
        let next = HoldSession(target: Self.target, keyCode: 12, startedAt: Self.now, duration: 1)
        overlay.present(.holding(next))
        try await Task.sleep(for: .milliseconds(150))
        #expect(overlay.isVisible)
        #expect(overlay.hostingView === initialHost)
    }

    @Test func aShortPressShowsImmediatelyAndReleaseHidesImmediately() async throws {
        _ = NSApplication.shared
        let overlay = HoldOverlayController(screenFrame: NSRect(x: -10000, y: -10000, width: 600, height: 400))
        defer { overlay.dismissImmediately() }
        let session = HoldSession(target: Self.target, keyCode: 12, startedAt: Self.now, duration: 1)
        overlay.present(.holding(session))
        #expect(overlay.isVisible)
        #expect(overlay.hostingView != nil)
        overlay.present(nil)
        #expect(!overlay.isVisible)
        try await Task.sleep(for: .milliseconds(150))
        #expect(!overlay.isVisible)
        #expect(overlay.hostingView != nil)
    }

    @Test func permissionAndApplicationScreensRenderWithoutStartingProtection() async throws {
        _ = NSApplication.shared
        for (name, state) in [("checking", ProtectionState.starting), ("required", .accessibilityRequired),
                              ("sending", .postingPermissionRequired), ("disconnected", .connectionFailed),
                              ("ready", .ready)] {
            let view = permissionView(state)
            let size = NSHostingView(rootView: view).fittingSize
            try await render(view, size: NSSize(width: PermissionGuideView.width, height: ceil(size.height)),
                name: "permission-" + name)
        }
        let editor = StoredApplication(bundleID: "test.editor", name: "文本编辑", path: nil)
        let chrome = StoredApplication(bundleID: "com.google.Chrome", name: "Google Chrome", path: nil)
        let activity = ApplicationActivity(running: [editor], recent: [.init(application: chrome, time: .now)],
                                           foregroundID: editor.id)
        let domain = "SlowQuitGuard.Presentation.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = ProtectionModel(defaults: defaults)
        model.protectionMode = .whitelist
        try await render(ApplicationManagementView(model: model, page: .applications, activity: .init()),
            size: NSSize(width: 840, height: 540), name: "application-rules-empty")

        model.setProtection(true, for: editor)
        model.setProtection(false, for: chrome)
        for mode in ApplicationProtectionRules.Mode.allCases {
            model.protectionMode = mode
            try await render(ApplicationManagementView(model: model, page: .applications, activity: activity),
                size: NSSize(width: 840, height: 540), name: "application-rules-" + mode.rawValue)
        }
        let duplicateApplications = [
            StoredApplication(bundleID: "example.chat.personal", name: "微信", path: nil),
            StoredApplication(bundleID: "example.chat.work", name: "微信", path: nil),
            StoredApplication(bundleID: "example.editor", name: "文本编辑与一个名称较长的应用", path: nil)]
        for app in duplicateApplications { model.setProtection(true, for: app) }
        try await render(ApplicationManagementView(model: model, page: .applications, activity: activity),
            size: NSSize(width: 680, height: 430), name: "application-rules-compact-dark", dark: true)
        model.saveDuration(17, for: chrome)
        try await render(ApplicationManagementView(model: model, page: .durations, activity: activity),
            size: NSSize(width: 680, height: 430), name: "application-durations-compact-dark", dark: true)
    }

    @Test func permissionWindowFitsEveryStateWithoutAFixedHeight() throws {
        _ = NSApplication.shared
        for state in [ProtectionState.starting, .accessibilityRequired, .postingPermissionRequired,
                      .connectionFailed, .ready] {
            let hosted = NSHostingController(rootView: permissionView(state))
            let window = PreviewPanel(contentViewController: hosted)
            defer { window.close() }
            PermissionGuideController.fitContent(of: window)
            let content = try #require(window.contentView)
            #expect(content.frame.width == PermissionGuideView.width)
            #expect(content.frame.height >= 100 && content.frame.height < 400)
            #expect(abs(content.frame.height - ceil(content.fittingSize.height)) < 1)
        }
    }

    private func permissionView(_ state: ProtectionState) -> PermissionGuideView {
        PermissionGuideView(state: state, appURL: URL(fileURLWithPath: "/Applications/SlowQuitGuard.app"),
            openSettings: { true }, retry: {}, close: {})
    }

    private var output: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build/ui-previews")
    }

    private func saveJSON(_ values: [String: Double], name: String) throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent(name))
    }

    private func render<V: View>(_ view: V, size: NSSize, name: String, dark: Bool = false) async throws {
        let hosted = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light).environment(\.controlActiveState, .key))
        hosted.sizingOptions = []
        hosted.frame = NSRect(origin: .zero, size: size)
        hosted.autoresizingMask = [.width, .height]
        let backdrop = PreviewBackdrop(frame: hosted.frame)
        backdrop.addSubview(hosted)
        let window = PreviewPanel(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = backdrop
        window.setContentSize(size)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(120))
        hosted.layoutSubtreeIfNeeded()
        let bitmap = try #require(backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds))
        backdrop.cacheDisplay(in: backdrop.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: output.appendingPathComponent(name + ".png"))
    }
}

private final class PreviewBackdrop: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

private final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

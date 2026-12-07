import AppKit
import QuitGuardCore
import Testing
@testable import SlowQuitGuard

@Suite(.serialized)
@MainActor
struct ProtectionDiagnosticsTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOWQUITGUARD_POSITION_QA_PID"] != nil))
    func resolverFindsARealWindowFromAFreshBackgroundCapture() async throws {
        let value = try #require(ProcessInfo.processInfo.environment["SLOWQUITGUARD_POSITION_QA_PID"])
        let pid = try #require(pid_t(value))
        let screen = try #require(NSScreen.screens.last)
        if let path = ProcessInfo.processInfo.environment["SLOWQUITGUARD_POSITION_QA_FOCUS_REQUEST"] {
            NSApplication.shared.setActivationPolicy(.accessory)
            let request = URL(fileURLWithPath: path)
            let ready = request.deletingLastPathComponent().appendingPathComponent("ready")
            try Data().write(to: request)
            let deadline = SlowHoldTrace.now + 2
            while !FileManager.default.fileExists(atPath: ready.path) && SlowHoldTrace.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(FileManager.default.fileExists(atPath: ready.path))
            for _ in 0..<5 {
                try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
                print("focus-screen fixture=\(screen.frame) observer=\(String(describing: NSScreen.main?.frame))")
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(NSScreen.main?.frame == screen.frame)
        }
        let resolver = OverlayScreenResolver()
        defer { resolver.stop() }
        await resolver.refresh()?.value
        let target = QuitTarget(identity: .init(processID: pid, bundleID: "org.slowquitguard.window-position-test"),
                                name: "Window Placement Test")
        let hold = HoldSession(target: target, keyCode: 12, startedAt: SlowHoldTrace.now, duration: 2)
        let refined = try #require(await resolver.refinedPlacement(for: hold))
        #expect(refined.visibleFrame == screen.visibleFrame)

        guard let otherScreen = NSScreen.screens.first(where: { $0.frame != screen.frame }) else { return }
        let initial = OverlayScreenPlacement(visibleFrame: otherScreen.visibleFrame)
        var freshPlacement: OverlayScreenPlacement?
        let overlay = HoldOverlayController(placementForTarget: { _ in initial },
                                            refinePlacement: { session in
            let result = await resolver.refinedPlacement(for: session)
            freshPlacement = result
            return result
        },
                                            reduceMotion: { false })
        overlay.warmUp()
        defer { overlay.dismissImmediately() }
        let crossScreenHold = HoldSession(target: target, keyCode: 12, startedAt: SlowHoldTrace.now, duration: 3)
        overlay.present(.holding(crossScreenHold))
        let frameAtOpening = try #require(overlay.displayedFrame)
        #expect(otherScreen.visibleFrame.contains(frameAtOpening))
        #expect(abs(frameAtOpening.midX - otherScreen.visibleFrame.midX) < 1)
        #expect(abs(frameAtOpening.midY - (otherScreen.visibleFrame.minY + otherScreen.visibleFrame.height / 3)) < 1)
        #expect(overlay.hostingView?.rootView.model.showsPerimeterProgress == false)
        let deadline = SlowHoldTrace.now + 1.7
        while SlowHoldTrace.now < deadline &&
            (overlay.displayedFrame.map { !screen.visibleFrame.contains($0) } == true || overlay.displayedOpacity < 1) {
            try await Task.sleep(for: .milliseconds(15))
        }
        let finalFrame = try #require(overlay.displayedFrame)
        let resolved = try #require(freshPlacement)
        let expectedFrame = resolved.frame(for: finalFrame.size)
        #expect(screen.visibleFrame.contains(finalFrame))
        #expect(abs(finalFrame.midX - expectedFrame.midX) < 1)
        #expect(abs(finalFrame.midY - expectedFrame.midY) < 1)
        #expect(overlay.hostingView?.rootView.model.showsPerimeterProgress == true)
        #expect(overlay.displayedOpacity == 1)
    }

    @Test func copiedDiagnosticsExplainTheOutcomeWithoutExposingTheApplicationName() {
        var snapshot = ServiceSnapshot()
        snapshot.lastShortcut = .init(reason: .releasedEarly, occurredAt: Date(timeIntervalSince1970: 100),
                                      applicationName: "用户的私有应用名称")
        snapshot.state = .ready
        snapshot.tapEnabled = true
        let report = ProtectionDiagnosticReport(version: "0.4.1", state: .ready, snapshot: snapshot,
                                                mode: "默认保护（黑名单）")
        #expect(report.text.contains("没有发送退出请求"))
        #expect(report.text.contains("最近一次 ⌘Q"))
        #expect(!report.text.contains("用户的私有应用名称"))
        #expect(!report.text.contains("test.only.private.id"))
        #expect(report.text.contains("已连接"))
    }

    @Test func theTargetWindowTakesPriorityOverThePointerAndSpanningWindowsUseTheLargerArea() {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        #expect(OverlayScreenPlacement.screenIndex(window: CGRect(x: 1550, y: 50, width: 900, height: 700),
                    screens: screens, pointer: CGPoint(x: 50, y: 50)) == 1)
        #expect(OverlayScreenPlacement.screenIndex(window: CGRect(x: 1200, y: 50, width: 900, height: 700),
                    screens: screens, pointer: CGPoint(x: 50, y: 50)) == 1)
        #expect(OverlayScreenPlacement.screenIndex(window: nil, screens: screens, pointer: CGPoint(x: 50, y: 50)) == 0)
        #expect(OverlayScreenPlacement.screenIndex(window: .null, screens: [], pointer: .zero) == nil)
    }

    @Test func quartzCoordinatesConvertAboveAndLeftOfThePrimaryScreen() {
        #expect(OverlayScreenPlacement.appKitRect(fromQuartz: CGRect(x: -1000, y: -800, width: 800, height: 600),
            primaryTop: 900) == CGRect(x: -1000, y: 1100, width: 800, height: 600))
    }

    @Test func keyboardFocusCanChooseBetweenTheTargetsVisibleWindows() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let frontWindow = CGRect(x: 50, y: 70, width: 700, height: 500)
        let focusedWindow = CGRect(x: 1510, y: 100, width: 900, height: 710)
        #expect(OverlayScreenPlacement.referenceWindow([frontWindow, focusedWindow], screens: [primary, secondary],
                                                       focusedScreen: secondary) == focusedWindow)
        #expect(OverlayScreenPlacement.referenceWindow([frontWindow], screens: [primary, secondary],
                                                       focusedScreen: secondary) == frontWindow)
        let spanning = CGRect(x: 700, y: 110, width: 800, height: 600)
        #expect(OverlayScreenPlacement.referenceWindow([frontWindow, spanning], screens: [primary, secondary],
                                                       focusedScreen: secondary) == frontWindow)
    }

    @Test func theIslandCentersAcrossTheScreenAtOneThirdOfItsUsableHeight() {
        let screen = CGRect(x: -1800, y: -120, width: 1280, height: 780)
        let size = CGSize(width: 408, height: 128)
        let position = OverlayScreenPlacement(visibleFrame: screen).frame(for: size)
        #expect(position.midX == screen.midX)
        #expect(position.midY == 140)
        let shortScreen = CGRect(x: 0, y: -100, width: 640, height: 180)
        let clamped = OverlayScreenPlacement(visibleFrame: shortScreen).frame(for: size)
        #expect(shortScreen.contains(clamped))
        #expect(clamped.minY == shortScreen.minY)
    }

    @Test func avoidanceMovesSidewaysWhenThereIsNoCenteredPosition() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let tallWindow = CGRect(x: screen.midX - 70, y: 0, width: 140, height: 720)
        let frame = OverlayScreenPlacement(visibleFrame: screen, higherWindows: [tallWindow])
            .frame(for: CGSize(width: 408, height: 128))
        #expect(frame.midX != screen.midX)
        #expect(frame.midY == 240)
        #expect(screen.contains(frame))
        #expect(!frame.intersects(tallWindow))
    }

    @Test func theHoldPanelAvoidsAnOverlappingFloatingWindowOnTheSameScreen() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -10_000, y: -10_000, width: 1280, height: 720)
        let floating = CGRect(x: screen.midX + 174, y: screen.minY + 240 - 46, width: 60, height: 92)
        let placement = OverlayScreenPlacement(visibleFrame: screen, higherWindows: [floating])
        let overlay = HoldOverlayController(placementForTarget: { _ in placement })
        defer { overlay.dismissImmediately() }
        let hold = HoldSession(target: .init(identity: .init(processID: 123, bundleID: "test.panel"), name: "Test Panel"),
                               keyCode: 12, startedAt: Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000, duration: 1)
        overlay.present(.holding(hold))
        let frame = try #require(overlay.displayedFrame)
        #expect(screen.contains(frame))
        #expect(!frame.intersects(floating))
        #expect(frame.midX == screen.midX)
        overlay.present(.completed(hold))
        #expect(overlay.displayedFrame?.midX == frame.midX)
        #expect(overlay.displayedFrame?.midY == frame.midY)
    }

    @Test func warmUpIsHiddenAndOneHoldKeepsItsScreenThroughCompletion() {
        _ = NSApplication.shared
        var resolutions = 0
        let targetFrame = NSRect(x: -10000, y: -10000, width: 1400, height: 900)
        let overlay = HoldOverlayController(placementForTarget: { _ in
            resolutions += 1
            return OverlayScreenPlacement(visibleFrame: targetFrame)
        })
        defer { overlay.dismissImmediately() }
        overlay.warmUp()
        #expect(!overlay.isVisible)
        let host = overlay.hostingView
        let session = HoldSession(target: .init(identity: .init(processID: 123, bundleID: "test.editor"), name: "编辑器"),
            keyCode: 12, startedAt: Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000, duration: 1)
        overlay.present(.holding(session))
        #expect(overlay.isVisible)
        #expect(overlay.hostingView === host)
        #expect(overlay.displayedFrame?.midX == targetFrame.midX)
        #expect(overlay.displayedFrame?.midY == targetFrame.minY + 300)
        overlay.present(.completed(session))
        #expect(resolutions == 1)
        #expect(overlay.displayedFrame?.midX == targetFrame.midX)
    }
}

import AppKit
import CoreGraphics
import QuartzCore
import QuitGuardCore
import SwiftUI
import Testing
@testable import SlowQuitGuard

@Suite(.serialized)
@MainActor
struct HoldOverlayVisualTests {
    private var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
    private func session(name: String = "Google Chrome", duration: Double = 1, elapsed: Double = 0,
                         globalDuration: Double? = nil) -> HoldSession {
        .init(target: .init(identity: .init(processID: 123, bundleID: "com.google.Chrome"), name: name),
              keyCode: 12, startedAt: now - elapsed, duration: duration, globalDuration: globalDuration)
    }

    @Test func anInterruptedRingFreezesInsteadOfReachingSuccess() async throws {
        _ = NSApplication.shared
        let ring = HoldRingTrack(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
        let window = OverlayPreviewPanel(contentRect: NSRect(x: -10000, y: -10000, width: 96, height: 96),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = ring
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let hold = session(duration: 1)
        ring.configure(session: hold, phase: .failed, stoppedAt: hold.startedAt + 0.35)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(150))
        #expect(abs(ring.displayedProgress - 0.35) < 0.001)
        try await Task.sleep(for: .milliseconds(150))
        #expect(abs(ring.displayedProgress - 0.35) < 0.001)
    }

    @Test func silentHoldOnlyHighlightsTheCompletedPartOfThePerimeter() async throws {
        _ = NSApplication.shared
        let placement = OverlayScreenPlacement(visibleFrame: NSRect(x: -10000, y: -10000, width: 600, height: 400))
        let overlay = HoldOverlayController(placementForTarget: { _ in placement }, refinePlacement: { _ in placement },
                                            reduceMotion: { false })
        overlay.onAdjust = { _ in }
        overlay.warmUp()
        defer { overlay.dismissImmediately() }
        let hold = session(duration: 2)
        overlay.present(.holding(hold), showsPerimeterProgress: true)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(140))
        let host = try #require(overlay.hostingView)
        let ring = try #require(findRing(in: host))
        let frame = try #require(overlay.displayedFrame)
        #expect(ring.progressShape == .perimeter)
        #expect(ring.bounds.width > 350)
        let initialProgress = ring.displayedProgress
        #expect(initialProgress > 0 && initialProgress < 0.25)
        #expect(!hasFullyHighlightedPerimeter(ring))
        try await Task.sleep(for: .milliseconds(250))
        #expect(ring.displayedProgress > initialProgress)
        #expect(ring.displayedProgress < 0.5)
        #expect(!hasFullyHighlightedPerimeter(ring))
        #expect(overlay.displayedFrame == frame)
    }

    @Test func aFreshNearbyPositionSlidesBothWindowsAndKeepsThePerimeter() async throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -10_000, y: -10_000, width: 1280, height: 720)
        let initial = OverlayScreenPlacement(visibleFrame: screen)
        let blocked = CGRect(x: screen.midX - 150, y: screen.minY + 240 - 35, width: 300, height: 70)
        let updated = OverlayScreenPlacement(visibleFrame: screen, higherWindows: [blocked])
        var requests = 0
        let overlay = HoldOverlayController(placementForTarget: { _ in initial }, refinePlacement: { _ in
            requests += 1
            try? await Task.sleep(for: .milliseconds(65))
            return updated
        }, reduceMotion: { false })
        overlay.onAdjust = { _ in }
        overlay.warmUp()
        defer { overlay.dismissImmediately() }

        let hold = session(duration: 2)
        overlay.present(.holding(hold))
        let initialFrame = try #require(overlay.displayedFrame)
        let initialButton = try #require(overlay.adjustmentFrame)
        let host = try #require(overlay.hostingView)
        let destination = updated.frame(for: initialFrame.size)
        #expect(initialFrame == initial.frame(for: initialFrame.size))
        #expect(!host.rootView.model.showsPerimeterProgress)
        #expect(requests == 0)

        var sawIntermediatePosition = false
        let until = now + 0.7
        while now < until, overlay.displayedFrame != destination {
            try await Task.sleep(for: .milliseconds(12))
            let frame = try #require(overlay.displayedFrame)
            if frame != initialFrame && frame != destination {
                let button = try #require(overlay.adjustmentFrame)
                sawIntermediatePosition = true
                #expect(abs((frame.midX - initialFrame.midX) - (button.midX - initialButton.midX)) < 1.1)
                #expect(abs((frame.midY - initialFrame.midY) - (button.midY - initialButton.midY)) < 1.1)
                #expect(host.rootView.model.showsPerimeterProgress)
                #expect(overlay.displayedOpacity == 1)
            }
        }
        #expect(sawIntermediatePosition)
        #expect(overlay.displayedFrame == destination)
        #expect(host.rootView.model.showsPerimeterProgress)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(45))
        let edge = try #require(findRing(in: host))
        #expect(edge.progressShape == .perimeter)
        #expect(abs(edge.displayedProgress - hold.progress(at: now)) < 0.12)
        overlay.present(.holding(hold))
        #expect(requests == 1)
        overlay.present(.completed(hold))
        #expect(!host.rootView.model.showsPerimeterProgress)
    }

    @Test(arguments: [false, true], [false, true])
    func aFarPositionFadesOrMovesDirectlyForReducedMotion(crossesScreens: Bool, reduceMotion: Bool) async throws {
        _ = NSApplication.shared
        let source = OverlayScreenPlacement(visibleFrame: CGRect(x: -10_000, y: -10_000, width: 1400, height: 900))
        let obstruction = CGRect(x: source.visibleFrame.midX - 390, y: source.visibleFrame.minY + 300 - 200,
                                 width: 780, height: 400)
        let destination = crossesScreens ? OverlayScreenPlacement(visibleFrame: source.visibleFrame.offsetBy(dx: 1600, dy: 0))
            : OverlayScreenPlacement(visibleFrame: source.visibleFrame, higherWindows: [obstruction])
        let overlay = HoldOverlayController(placementForTarget: { _ in source }, refinePlacement: { _ in
            try? await Task.sleep(for: .milliseconds(45))
            return destination
        }, reduceMotion: { reduceMotion })
        defer { overlay.dismissImmediately() }

        let hold = session(duration: 2)
        overlay.present(.holding(hold))
        let originalFrame = try #require(overlay.displayedFrame)
        let destinationFrame = destination.frame(for: originalFrame.size)
        let until = now + 0.7
        var sawFade = false
        repeat {
            try await Task.sleep(for: .milliseconds(12))
            sawFade = sawFade || overlay.displayedOpacity < 0.95
            let frame = try #require(overlay.displayedFrame)
            #expect(frame == originalFrame || frame == destinationFrame)
        } while now < until && (overlay.displayedFrame != destinationFrame || overlay.displayedOpacity < 1)
        #expect(sawFade == !reduceMotion)
        #expect(overlay.displayedOpacity == 1)
        #expect(overlay.displayedFrame == destinationFrame)
        #expect(overlay.hostingView?.rootView.model.showsPerimeterProgress == true)
    }

    @Test func deferredPlacementCannotMoveAnEndedOrNearlyFinishedHold() async throws {
        _ = NSApplication.shared
        let source = OverlayScreenPlacement(visibleFrame: CGRect(x: -10_000, y: -10_000, width: 1400, height: 900))
        let target = OverlayScreenPlacement(visibleFrame: source.visibleFrame.offsetBy(dx: 1600, dy: 0))
        let overlay = HoldOverlayController(placementForTarget: { _ in source }, refinePlacement: { _ in
            try? await Task.sleep(for: .milliseconds(65))
            return target
        }, reduceMotion: { false })
        defer { overlay.dismissImmediately() }

        overlay.present(.holding(session(duration: 1)))
        try await Task.sleep(for: .milliseconds(15))
        overlay.present(nil)
        let short = session(duration: 0.5, elapsed: 0.34)
        overlay.present(.holding(short))
        let startedAt = try #require(overlay.displayedFrame)
        try await Task.sleep(for: .milliseconds(110))
        #expect(overlay.displayedFrame == startedAt)
        #expect(overlay.hostingView?.rootView.model.showsPerimeterProgress == false)
        overlay.present(nil)
        #expect(!overlay.isVisible)
        #expect(overlay.displayedOpacity == 1)
    }

    @Test func quickAdjustmentDuringFadeCancelsTheRelocation() async throws {
        _ = NSApplication.shared
        let source = OverlayScreenPlacement(visibleFrame: CGRect(x: -10_000, y: -10_000, width: 1400, height: 900))
        let target = OverlayScreenPlacement(visibleFrame: source.visibleFrame.offsetBy(dx: 1600, dy: 0))
        let overlay = HoldOverlayController(placementForTarget: { _ in source }, refinePlacement: { _ in target },
                                            reduceMotion: { false })
        overlay.onAdjust = { _ in }
        overlay.warmUp()
        defer { overlay.dismissImmediately() }
        let hold = session(duration: 2)
        overlay.present(.holding(hold))
        let until = now + 0.4
        while now < until && overlay.displayedOpacity > 0.95 { try await Task.sleep(for: .milliseconds(8)) }
        #expect(overlay.displayedOpacity < 0.95)
        #expect(overlay.frame(for: hold) == overlay.displayedFrame)
        overlay.present(.adjusting(hold, frontmostPID: nil))
        let next = session(duration: 0.5, elapsed: 0.35)
        overlay.present(.holding(next))
        let nextFrame = overlay.displayedFrame
        try await Task.sleep(for: .milliseconds(200))
        #expect(overlay.displayedFrame == nextFrame)
        #expect(overlay.displayedOpacity == 1)
        #expect(overlay.adjustmentFrame != nil)
    }

    @Test func terminalConfirmationSurvivesTargetClosureAndCannotHideTheNextHold() async throws {
        _ = NSApplication.shared
        let overlay = HoldOverlayController(screenFrame: NSRect(x: -10000, y: -10000, width: 600, height: 400))
        defer { overlay.dismissImmediately() }
        let first = session()
        overlay.present(.holding(first))
        try await Task.sleep(for: .milliseconds(120))
        overlay.present(.completed(first))
        overlay.present(nil)
        try await Task.sleep(for: .milliseconds(120))
        #expect(overlay.isVisible)
        let host = overlay.hostingView
        overlay.present(.holding(session(name: "文本编辑")))
        try await Task.sleep(for: .milliseconds(250))
        #expect(overlay.isVisible)
        #expect(overlay.hostingView === host)
    }

    @Test func fullApplicationNamesGetMoreHeightWithoutChangingTheRingWidth() {
        _ = NSApplication.shared
        let short = model(name: "Google Chrome")
        let long = model(name: "这是用于核对完整应用名称换行的较长应用名称，不应被省略号截断")
        short.showsAdjustment = true
        long.showsAdjustment = true
        let shortSize = NSHostingView(rootView: HoldOverlayView(model: short)).fittingSize
        let longSize = NSHostingView(rootView: HoldOverlayView(model: long)).fittingSize
        #expect(shortSize.width == 408)
        #expect(longSize.width == shortSize.width)
        #expect(longSize.height > shortSize.height)
        #expect(shortSize.height >= HoldOverlayLayout.minimumPanelHeight)
        #expect(shortSize.height < 146)
    }

    @Test func nativeOverlayStatesAndSoundControlsRenderWithoutKeyboardOrPlayback() async throws {
        _ = NSApplication.shared
        for (label, phase) in [("holding", HoldOverlayPhase.holding), ("completed", .completed), ("failed", .failed)] {
            for dark in [false, true] {
                let value = model(name: "Google Chrome", phase: phase)
                try await render(HoldOverlayView(model: value),
                    name: "island-\(label)-\(dark ? "dark" : "light")-0.4.1", dark: dark)
            }
        }
        try await render(HoldOverlayView(model: model(name: "Google Chrome"), reduceTransparencyOverride: true),
            name: "island-reduced-transparency-0.4.1")
        try await render(HoldOverlayView(model: model(name: "这是用于核对完整应用名称换行的较长应用名称，不应被省略号截断")),
            name: "island-long-name-0.4.1")
        try await render(SoundSettingsView(preferences: .constant(.init()), preview: { _ in },
            previewEncouragement: {}, previewDurationCue: { _ in }),
            size: NSSize(width: 840, height: 620), name: "sound-settings-light-0.4.1")
        for reason in [ShortcutReason.unprotectedApplication, .releasedEarly, .listenerInterrupted, .requestSent] {
            var snapshot = ServiceSnapshot()
            snapshot.state = .ready
            snapshot.tapEnabled = true
            snapshot.lastShortcut = .init(reason: reason, occurredAt: Date(), applicationName: "Google Chrome")
            try await render(Form {
                ProtectionDiagnosticsView(report: .init(version: "0.4.1", state: .ready,
                    snapshot: snapshot, mode: "默认保护（黑名单）"), copy: { _ in })
            }.formStyle(.grouped), size: NSSize(width: 840, height: 360), name: "shortcut-" + reason.rawValue + "-0.4.1")
        }
        var quiet = FeedbackPreferences()
        quiet.encouragementEnabled = true
        quiet.encouragementVolume = 0.43
        quiet.cancellation.enabled = false
        quiet.failure.volume = 0
        try await render(SoundSettingsView(preferences: .constant(quiet), preview: { _ in },
            previewEncouragement: {}, previewDurationCue: { _ in }),
            size: NSSize(width: 840, height: 620), name: "sound-settings-dark-0.4.1", dark: true)
        try await render(SoundSettingsView(preferences: .constant(quiet), preview: { _ in },
            previewEncouragement: {}, previewDurationCue: { _ in }),
            size: NSSize(width: 680, height: 500), name: "sound-settings-compact-0.4.4", dark: true)
    }

    @Test func appDurationsRenderInLightAndDark() async throws {
        _ = NSApplication.shared
        for (name, id, label, seconds) in [("计算器", "com.apple.calculator", "shorter", 0.6),
                                           ("文本编辑", "com.apple.TextEdit", "longer", 2.5)] {
            for dark in [false, true] {
                let value = model(name: name)
                value.session = session(name: name, duration: seconds, elapsed: 0.15, globalDuration: 1)
                value.targetIcon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    .map { NSWorkspace.shared.icon(forFile: $0.path) }
                try await render(HoldOverlayView(model: value, reduceTransparencyOverride: true),
                    name: "hold-\(label)-\(dark ? "dark" : "light")", dark: dark)
            }
        }
    }

    @Test func perimeterProgressRendersInLightAndDark() async throws {
        _ = NSApplication.shared
        for dark in [false, true] {
            let value = model(name: "文本编辑")
            value.targetIcon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            value.showsPerimeterProgress = true
            value.showsAdjustment = true
            try await render(HoldOverlayView(model: value),
                             name: "hold-perimeter-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    private func findRing(in view: NSView) -> HoldRingTrack? {
        if let ring = view as? HoldRingTrack { return ring }
        return view.subviews.lazy.compactMap { findRing(in: $0) }.first
    }

    private func hasFullyHighlightedPerimeter(_ ring: HoldRingTrack) -> Bool {
        let strokes = ring.layer?.sublayers?.compactMap { $0 as? CAShapeLayer } ?? []
        return strokes.contains { layer in
            let shown = layer.presentation() ?? layer
            return shown.strokeEnd >= 0.99 && (shown.strokeColor?.alpha ?? 0) * CGFloat(shown.opacity) > 0.6
        }
    }

    private func model(name: String, phase: HoldOverlayPhase = .holding) -> HoldOverlayModel {
        let value = HoldOverlayModel()
        value.session = session(name: name, duration: 3, elapsed: phase == .completed ? 3 : 1.5)
        value.phase = phase
        value.stoppedAt = phase == .failed ? value.session!.startedAt + 1.65 : nil
        value.visible = true
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            value.targetIcon = NSWorkspace.shared.icon(forFile: url.path)
        }
        return value
    }

    private func render<V: View>(_ view: V, size: NSSize? = nil, name: String, dark: Bool = false) async throws {
        let nativeCapture = ProcessInfo.processInfo.environment["SLOWQUITGUARD_CAPTURE_NATIVE"] == "1"
        if nativeCapture { try #require(CGPreflightScreenCaptureAccess(), "Existing capture access is required; this test never requests it") }
        let hosted = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.controlActiveState, .key))
        let chosenSize = size ?? hosted.fittingSize
        hosted.sizingOptions = []
        hosted.frame = NSRect(origin: .zero, size: chosenSize)
        hosted.autoresizingMask = [.width, .height]
        let background = OverlayPreviewBackground(frame: hosted.frame)
        background.addSubview(hosted)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = nativeCapture ? NSPoint(x: screen.maxX - chosenSize.width - 32, y: screen.maxY - chosenSize.height - 48)
                                   : NSPoint(x: -10000, y: -10000)
        let window = OverlayPreviewPanel(contentRect: NSRect(origin: origin, size: chosenSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = nativeCapture ? .screenSaver : .floating
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        var documentWindow: OverlayPreviewPanel?
        if nativeCapture && size == nil {
            // Match the real transparent HUD and supply a known backdrop in a
            // separate passive window, so no user's desktop content is sampled.
            let document = OverlayPreviewPanel(contentRect: NSRect(origin: origin, size: chosenSize).insetBy(dx: -40, dy: -40),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            document.level = window.level
            document.ignoresMouseEvents = true
            document.appearance = window.appearance
            document.contentView = OverlayDocumentBackdrop(frame: NSRect(origin: .zero, size: document.frame.size))
            document.orderFrontRegardless()
            documentWindow = document
            let transparent = NSView(frame: hosted.frame)
            transparent.addSubview(hosted)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.contentView = transparent
        } else { window.contentView = background }
        window.setContentSize(chosenSize)
        window.orderFrontRegardless()
        defer { window.orderOut(nil); documentWindow?.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(120))
        hosted.layoutSubtreeIfNeeded()
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build/ui-previews")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        if nativeCapture {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            if size == nil {
                let info = try #require(CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]])
                let dictionary = try #require(info.first?[kCGWindowBounds as String] as? NSDictionary)
                let bounds = try #require(CGRect(dictionaryRepresentation: dictionary))
                let above = CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, CGWindowID(window.windowNumber)) as? [[String: Any]] ?? []
                let occluded = above.contains { item in
                    guard (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != ProcessInfo.processInfo.processIdentifier,
                          ((item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0) > 0,
                          (item[kCGWindowLayer as String] as? NSNumber)?.intValue != Int(CGWindowLevelForKey(.cursorWindow)),
                          let raw = item[kCGWindowBounds as String] as? NSDictionary,
                          let rect = CGRect(dictionaryRepresentation: raw) else { return false }
                    return rect.intersects(bounds)
                }
                guard !occluded else {
                    Issue.record("Preview is covered by another process; no region screenshot was taken.")
                    return
                }
                let region = "\(Int(bounds.minX)),\(Int(bounds.minY)),\(Int(bounds.width)),\(Int(bounds.height))"
                // This rectangle is completely covered by the known passive
                // document window. Capture both layers for real backdrop glass.
                process.arguments = ["-x", "-R" + region, output.appendingPathComponent("native-context-" + name + ".png").path]
            } else {
                process.arguments = ["-x", "-o", "-l\(window.windowNumber)", output.appendingPathComponent("native-" + name + ".png").path]
            }
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            return
        }
        let bitmap = try #require(background.bitmapImageRepForCachingDisplay(in: background.bounds))
        background.cacheDisplay(in: background.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: output.appendingPathComponent(name + ".png"))
    }
}

private final class OverlayPreviewBackground: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

private final class OverlayDocumentBackdrop: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        for index in 0..<10 {
            NSColor.labelColor.withAlphaComponent(0.10).setFill()
            NSRect(x: 25, y: 24 + index * 24, width: Int(bounds.width) - 50, height: 4).fill()
        }
        NSColor.systemBlue.withAlphaComponent(0.25).setFill()
        NSRect(x: bounds.width * 0.68, y: 0, width: 18, height: bounds.height).fill()
    }
}

private final class OverlayPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

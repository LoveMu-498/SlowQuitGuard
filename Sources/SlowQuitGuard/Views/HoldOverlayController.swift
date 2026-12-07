import AppKit
import Observation
import QuitGuardCore
import SwiftUI

@MainActor
final class HoldOverlayController {
    private var panel: PassivePanel?
    private var adjustmentButton: PassivePanel?
    var onAdjust: ((HoldSession) -> Void)?
    private var presentation: HoldPresentation?
    private var displayTask: Task<Void, Never>?
    private var relocationTask: Task<Void, Never>?
    private var generation = 0
    private let screenFrame: NSRect?
    private let placementForTarget: (@MainActor (QuitTarget) -> OverlayScreenPlacement?)?
    private let refinePlacement: (@MainActor (HoldSession) async -> OverlayScreenPlacement?)?
    private let reduceMotion: @MainActor () -> Bool
    private let screenResolver = OverlayScreenResolver()
    private var placement: OverlayScreenPlacement?
    private var anchoredCenter: NSPoint?
    private var cachedIconTarget: ApplicationIdentity?
    private var cachedIcon: NSImage?
    private var iconTask: Task<Void, Never>?
    private let model = HoldOverlayModel()
    private(set) var hostingView: NSHostingView<HoldOverlayView>?

    init(screenFrame: NSRect? = nil,
         placementForTarget: (@MainActor (QuitTarget) -> OverlayScreenPlacement?)? = nil,
         refinePlacement: (@MainActor (HoldSession) async -> OverlayScreenPlacement?)? = nil,
         reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.screenFrame = screenFrame
        self.placementForTarget = placementForTarget
        self.refinePlacement = refinePlacement
        self.reduceMotion = reduceMotion
    }

    var isVisible: Bool { panel?.isVisible == true }
    var displayedFrame: NSRect? { panel?.frame }
    var displayedOpacity: CGFloat { panel?.alphaValue ?? 0 }
    var adjustmentFrame: NSRect? { adjustmentButton?.isVisible == true ? adjustmentButton?.frame : nil }

    func frame(for session: HoldSession) -> NSRect? {
        model.session == session && isVisible ? displayedFrame : nil
    }

    func warmUp() {
        if panel == nil { _ = makePanel() }
        if onAdjust != nil, adjustmentButton == nil { adjustmentButton = makeAdjustmentButton() }
        hostingView?.layoutSubtreeIfNeeded()
    }

    func refreshScreenPlacement(invalidate: Bool = false) {
        if invalidate { screenResolver.invalidate() }
        else { screenResolver.refresh() }
    }

    func clearScreenPlacement() {
        stopRelocation()
        screenResolver.stop()
    }

    func prepareTarget(_ target: QuitTarget?) {
        guard let target, target.identity.launchTime != nil, target.identity != cachedIconTarget else { return }
        cachedIconTarget = target.identity
        cachedIcon = NSRunningApplication(processIdentifier: target.identity.processID)?.icon
        if cachedIcon == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.identity.bundleID) {
            cachedIcon = NSWorkspace.shared.icon(forFile: url.path)
        }
        if model.session?.target.identity == target.identity { model.targetIcon = cachedIcon }
    }

    func present(_ value: HoldPresentation?, showsPerimeterProgress: Bool = false, trace: SlowHoldTrace? = nil) {
        guard value != presentation else { return }
        // A target may close immediately after posting. Preserve its completed
        // frame instead of letting the following nil erase the confirmation.
        if value == nil, model.phase != .holding, isVisible, displayTask != nil { return }
        presentation = value
        generation += 1
        let token = generation
        displayTask?.cancel()
        switch value {
        case let .holding(session):
            stopRelocation()
            prepare(session, phase: .holding)
            model.showsPerimeterProgress = showsPerimeterProgress
            trace?.mark(.screenPlacementResolved)
            showPanel(trace: trace)
            refinePosition(for: session)
        case let .completed(session):
            stopRelocation()
            prepare(session, phase: .completed)
            showPanel()
            dismiss(after: .seconds(HoldPresentation.completionDisplayTime), token: token)
        case let .failed(session, stoppedAt):
            stopRelocation()
            prepare(session, phase: .failed)
            model.stoppedAt = stoppedAt
            showPanel()
            dismiss(after: .seconds(HoldPresentation.failureDisplayTime), token: token)
        case .adjusting, nil:
            hideNow()
        }
    }

    func dismissImmediately() {
        generation += 1
        displayTask?.cancel()
        hideNow()
    }

    private func prepare(_ session: HoldSession, phase: HoldOverlayPhase) {
        if model.session != session {
            if let screenFrame {
                placement = OverlayScreenPlacement(visibleFrame: screenFrame)
            } else if let placementForTarget {
                placement = placementForTarget(session.target)
            } else {
                placement = screenResolver.placement(for: session.target)
            }
            anchoredCenter = nil
        }
        model.targetIcon = cachedIconTarget == session.target.identity ? cachedIcon : nil
        if cachedIconTarget != session.target.identity, phase == .holding {
            iconTask?.cancel()
            iconTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled, let self, self.model.session?.target.identity == session.target.identity else { return }
                self.prepareTarget(session.target)
            }
        }
        model.session = session
        model.phase = phase
        model.showsPerimeterProgress = false
        model.showsAdjustment = phase == .holding && onAdjust != nil
        model.stoppedAt = nil
        model.animateExit = false
        model.visible = true
    }

    private func dismiss(after delay: Duration, token: Int) {
        displayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.model.animateExit = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            self.model.visible = false
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, self.generation == token else { return }
            self.hideNow()
        }
    }

    private func showPanel(trace: SlowHoldTrace? = nil) {
        let panel = panel ?? makePanel()
        updatePanelGeometry()
        trace?.mark(.overlaySized)
        if !panel.isVisible { panel.orderFrontRegardless() }
        trace?.mark(.overlayPanelOrdered)
        if model.showsAdjustment, let button = adjustmentButton {
            positionAdjustmentButton(relativeTo: panel.frame)
            if !button.isVisible { button.orderFrontRegardless() }
        } else {
            adjustmentButton?.orderOut(nil)
        }
        trace?.mark(.overlayButtonOrdered)
        // AppKit commits the drawing with the rest of the window update.
        panel.displayIfNeeded()
    }

    private func refinePosition(for session: HoldSession) {
        guard refinePlacement != nil || (screenFrame == nil && placementForTarget == nil) else { return }
        relocationTask = Task { [weak self, refinePlacement, screenResolver] in
            let updated: OverlayScreenPlacement?
            if let refinePlacement { updated = await refinePlacement(session) }
            else { updated = await screenResolver.refinedPlacement(for: session) }
            guard let updated, !Task.isCancelled, let self, self.presentation == .holding(session) else { return }
            await self.relocate(to: updated, for: session)
        }
    }

    private func relocate(to updated: OverlayScreenPlacement, for session: HoldSession) async {
        guard let panel, panel.isVisible else { return }
        let start = panel.frame.origin
        let destination = updated.frame(for: panel.frame.size).origin
        let distance = hypot(destination.x - start.x, destination.y - start.y)
        guard distance >= 8 else { return }
        let slides = placement?.visibleFrame == updated.visibleFrame && distance <= 220
        let duration = slides ? min(0.18, max(0.12, distance / 1_200)) : 0.16
        let immediate = reduceMotion()
        let beganAt = SlowHoldTrace.now
        guard session.remaining(at: beganAt) >= (immediate ? 0.10 : duration + 0.10) else { return }

        placement = updated
        model.showsPerimeterProgress = true
        if immediate {
            movePanel(to: destination)
            return
        }

        var hasChangedScreenPosition = false
        while !Task.isCancelled {
            let now = SlowHoldTrace.now
            guard session.remaining(at: now) > 0 else {
                setPanelOpacity(1)
                break
            }
            let elapsed = now - beganAt
            if elapsed >= duration || reduceMotion() {
                movePanel(to: destination)
                setPanelOpacity(1)
                break
            }
            let fraction = elapsed / duration
            if slides {
                let eased = fraction * fraction * (3 - 2 * fraction)
                movePanel(to: NSPoint(x: start.x + (destination.x - start.x) * eased,
                                      y: start.y + (destination.y - start.y) * eased))
            } else if fraction < 0.4 {
                setPanelOpacity(1 - fraction / 0.4)
            } else {
                // Move both windows while transparent, then reveal the same progress at the destination.
                if !hasChangedScreenPosition {
                    setPanelOpacity(0)
                    movePanel(to: destination)
                    hasChangedScreenPosition = true
                }
                setPanelOpacity((fraction - 0.4) / 0.6)
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    private func movePanel(to origin: NSPoint) {
        guard let panel, panel.frame.origin != origin else { return }
        panel.setFrameOrigin(origin)
        let frame = panel.frame
        anchoredCenter = NSPoint(x: frame.midX, y: frame.midY)
        positionAdjustmentButton(relativeTo: frame)
    }

    private func positionAdjustmentButton(relativeTo frame: NSRect) {
        guard model.showsAdjustment, let button = adjustmentButton else { return }
        let inset = HoldOverlayLayout.shadowInset + HoldOverlayLayout.inset
        let trailing = hostingView?.userInterfaceLayoutDirection == .rightToLeft
            ? frame.minX + inset : frame.maxX - inset - button.frame.width
        let origin = NSPoint(x: trailing, y: frame.maxY - inset - button.frame.height)
        if button.frame.origin != origin { button.setFrameOrigin(origin) }
    }

    private func setPanelOpacity(_ opacity: CGFloat) {
        if panel?.alphaValue != opacity { panel?.alphaValue = opacity }
        if adjustmentButton?.alphaValue != opacity { adjustmentButton?.alphaValue = opacity }
        let ignoreClicks = opacity < 0.25
        if adjustmentButton?.ignoresMouseEvents != ignoreClicks { adjustmentButton?.ignoresMouseEvents = ignoreClicks }
    }

    private func stopRelocation() {
        relocationTask?.cancel()
        relocationTask = nil
        setPanelOpacity(1)
    }

    private func updatePanelGeometry() {
        guard let panel, let hostingView else { return }
        let fitting = hostingView.fittingSize
        let size = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))
        if anchoredCenter == nil, let frame = placement?.frame(for: size) {
            anchoredCenter = NSPoint(x: frame.midX, y: frame.midY)
        }
        let origin = anchoredCenter.map { NSPoint(x: $0.x - size.width / 2, y: $0.y - size.height / 2) }
            ?? panel.frame.origin
        let frame = NSRect(origin: origin, size: size)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
    }

    private func hideNow() {
        model.animateExit = false
        model.visible = false
        panel?.orderOut(nil)
        adjustmentButton?.orderOut(nil)
        stopRelocation()
        model.session = nil
        model.showsPerimeterProgress = false
        presentation = nil
        displayTask = nil
        iconTask?.cancel()
        iconTask = nil
        placement = nil
        anchoredCenter = nil
    }

    // A separate window limits the progress HUD's mouse hit area to this control.
    private func makeAdjustmentButton() -> PassivePanel {
        let window = PassivePanel(contentRect: NSRect(x: 0, y: 0, width: HoldOverlayLayout.adjustmentWidth,
                                                     height: HoldOverlayLayout.controlHeight),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .statusBar
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.acceptsMouseMovedEvents = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = FirstClickHostingView(rootView: HoldAdjustmentButton { [weak self] in
            guard let self, self.model.phase == .holding, let session = self.model.session else { return }
            self.onAdjust?(session)
        })
        return window
    }

    private func makePanel() -> PassivePanel {
        let panel = PassivePanel(contentRect: NSRect(x: 0, y: 0, width: HoldOverlayLayout.panelWidth,
            height: HoldOverlayLayout.minimumPanelHeight),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosted = NSHostingView(rootView: HoldOverlayView(model: model))
        panel.contentView = hosted
        hostingView = hosted
        self.panel = panel
        return panel
    }
}

private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct HoldAdjustmentButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = GuardPalette(scheme)
        let shape = HoldOverlayLayout.controlShape
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "gearshape").font(.system(size: 13, weight: .semibold))
                HoldShortcutKey("E")
            }
                .foregroundStyle(palette.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.card, in: shape)
                .overlay { shape.strokeBorder(palette.line, lineWidth: 1).allowsHitTesting(false) }
                .contentShape(Rectangle())
        }
        .buttonStyle(GuardPointerButtonStyle(shape: shape))
        .accessibilityLabel("快捷调整（按 E）")
        .help("快捷调整（E）")
    }
}

private final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

enum HoldOverlayPhase: Equatable {
    case holding, completed, failed
}

@MainActor
@Observable
final class HoldOverlayModel {
    var session: HoldSession?
    var phase: HoldOverlayPhase = .holding
    var stoppedAt: Double?
    var targetIcon: NSImage?
    var visible = false
    var animateExit = false
    var showsAdjustment = false
    var showsPerimeterProgress = false
}

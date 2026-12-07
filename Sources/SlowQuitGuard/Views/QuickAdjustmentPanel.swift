import AppKit
import Carbon.HIToolbox
import CoreGraphics
import QuitGuardCore
import SwiftUI

@MainActor
final class QuickAdjustmentPanel {
    private var panel: NSPanel?
    private var localMonitor: Any?
    private var outsideMonitor: Any?
    private var saveDraft: (() -> Void)?
    private(set) var target: QuitTarget?

    func show(target: QuitTarget, application: StoredApplication, icon: NSImage?, model: ProtectionModel,
              hold: HoldSession? = nil, anchor: NSRect? = nil) {
        close()
        self.target = target
        let draft = QuickAdjustmentDraft(model: model, application: application)
        saveDraft = { [weak model] in
            if let model { draft.save(to: model) }
        }
        let settings = { [weak self, weak model] in
            self?.confirm()
            model?.openSettings(for: application)
        }
        let confirm: () -> Void = { [weak self] in self?.confirm() }
        let cancel: () -> Void = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: QuickAdjustmentView(model: model, draft: draft, application: application,
            icon: icon, cancelledHold: hold != nil, openSettings: settings, confirm: confirm, cancel: cancel))
        let window = AdjustmentWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        window.level = .statusBar
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.acceptsMouseMovedEvents = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.setAccessibilityLabel("\(application.name) 快捷调整")
        window.contentView = host
        let size = host.fittingSize
        window.setContentSize(size)
        if let frame = anchor ?? OverlayScreenResolver.visibleFrame(for: target) ?? NSScreen.main?.visibleFrame {
            let visible = NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }?.visibleFrame ?? frame
            window.setFrameOrigin(NSPoint(
                x: max(visible.minX, min(visible.maxX - size.width, frame.midX - size.width / 2)),
                y: max(visible.minY, min(visible.maxY - size.height, frame.midY - size.height / 2))))
        } else { window.center() }
        panel = window
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self, weak window] event in
            MainActor.assumeIsolated {
                guard let self, let window, self.panel === window,
                      !window.containsClick(event) else { return }
                self.confirm()
            }
        }
        var finishOnKeyUp: (code: UInt16, action: () -> Void)?
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [clicks, .keyDown, .keyUp]) { [weak self, weak model, weak window] event in
            guard let self, let window, self.panel === window else { return event }
            if event.type != .keyDown && event.type != .keyUp {
                if !window.containsClick(event) { self.confirm() }
                return event
            }
            guard window.isKeyWindow, event.window == nil || event.window === window else { return event }
            if let pending = finishOnKeyUp, pending.code == event.keyCode {
                if event.type == .keyUp {
                    finishOnKeyUp = nil
                    pending.action()
                }
                return nil
            }
            guard event.type == .keyDown else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            let code = Int(event.keyCode)
            // Consume repeats until release so the underlying app never receives a held dismissal key.
            func finish(_ action: @escaping () -> Void) {
                guard !event.isARepeat, finishOnKeyUp == nil else { return }
                finishOnKeyUp = (event.keyCode, action)
            }
            if modifiers.isEmpty && code == kVK_Escape {
                finish(cancel)
                return nil
            }
            let quitKeyHeld = hold.map { CGEventSource.keyState(.hidSystemState, key: $0.keyCode) } ?? false
            if modifiers.isEmpty && (code == kVK_Return || code == kVK_ANSI_KeypadEnter) {
                if !quitKeyHeld { finish(confirm) }
                return nil
            }
            if modifiers.isEmpty && (code == kVK_LeftArrow || code == kVK_RightArrow) {
                if let model, !quitKeyHeld, finishOnKeyUp == nil {
                    draft.step(by: code == kVK_LeftArrow ? -1 : 1, globalDuration: model.holdDuration)
                }
                return nil
            }
            if modifiers == .command && event.charactersIgnoringModifiers == "," {
                if !quitKeyHeld { finish(settings) }
                return nil
            }
            // AppKit can route a quit equivalent to the host app while its panel is key.
            if modifiers == .command && event.charactersIgnoringModifiers?.lowercased() == "q" {
                if !event.isARepeat { self.close() }
                return nil
            }
            return event
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func foregroundDidChange() {
        // Deliver the outside click first when that click activates the next app.
        DispatchQueue.main.async { [weak self, weak window = panel] in
            guard let self, let window, self.panel === window else { return }
            self.close()
        }
    }

    private func confirm() {
        let save = saveDraft
        close()
        save?()
    }

    func close() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        localMonitor = nil
        outsideMonitor = nil
        saveDraft = nil
        target = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

private final class AdjustmentWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func containsClick(_ event: NSEvent) -> Bool {
        let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
        return frame.insetBy(dx: HoldOverlayLayout.shadowInset, dy: HoldOverlayLayout.shadowInset).contains(point)
    }
}

@MainActor @Observable
final class QuickAdjustmentDraft {
    private let application: StoredApplication
    private let originalRule: Bool?
    private let originalTenths: Int?
    var rule: Bool?
    var tenths: Int?

    init(model: ProtectionModel, application: StoredApplication) {
        self.application = application
        originalRule = model.explicitProtection(for: application.id)
        originalTenths = model.customDuration(for: application.id)?.tenths
        rule = originalRule
        tenths = originalTenths
    }

    func duration(globalDuration: Double) -> Double {
        tenths.map { Double($0) / 10 } ?? globalDuration
    }

    func step(by direction: Int, globalDuration: Double) {
        let current = duration(globalDuration: globalDuration)
        guard (direction < 0 && current > HoldDuration.range.lowerBound) ||
              (direction > 0 && current < HoldDuration.range.upperBound) else { return }
        let proposed = Int(((current + Double(direction) * HoldDuration.step) * 10).rounded())
        tenths = min(HoldDuration.tenthsRange.upperBound, max(HoldDuration.tenthsRange.lowerBound, proposed))
    }

    func save(to model: ProtectionModel) {
        if tenths != originalTenths { model.saveDuration(tenths, for: application) }
        if rule != originalRule {
            if let rule { model.setProtection(rule, for: application) }
            else { model.restoreDefault(for: application.id) }
        }
    }
}

private struct QuickAdjustmentView: View {
    let model: ProtectionModel
    let draft: QuickAdjustmentDraft
    let application: StoredApplication
    let icon: NSImage?
    let cancelledHold: Bool
    let openSettings: () -> Void
    let confirm: () -> Void
    let cancel: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var palette: GuardPalette { GuardPalette(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            VStack(alignment: .leading, spacing: 6) {
                Text("应用规则").font(.caption.weight(.semibold)).foregroundStyle(palette.secondary)
                HStack(spacing: 6) {
                    rule("跟随默认", symbol: "arrow.uturn.backward", value: nil)
                    rule("明确保护", symbol: "checkmark.shield", value: true)
                    rule("明确排除", symbol: "shield.slash", value: false)
                }
            }
            durationControls
            HStack {
                control(action: openSettings) {
                    HStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: "slider.horizontal.3")
                                .accessibilityHidden(true)
                            Text("打开设置")
                        }
                        HoldShortcutKey("⌘,")
                    }
                    .padding(.leading, 7)
                    .padding(.trailing, 8)
                }
                .help("保存更改并打开此 App 的设置（⌘,）")
                Spacer()
                control(prominent: true, action: confirm) {
                    HStack(spacing: 6) {
                        Text("保存").fontWeight(.semibold)
                        HoldShortcutKey("↵")
                    }
                    .padding(.horizontal, 9)
                }
                .help("保存（Return）")
            }
        }
        .foregroundStyle(palette.ink)
        .modifier(HoldIslandSurface())
    }

    private var header: some View {
        HStack(spacing: 10) {
            Group {
                if let icon { Image(nsImage: icon).resizable().scaledToFit() }
                else { Image(systemName: "app.fill").font(.system(size: 25)) }
            }
            .frame(width: 36, height: 36)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(application.name).font(.system(size: 16, weight: .semibold))
                    .lineLimit(2).accessibilityAddTraits(.isHeader)
                if cancelledHold {
                    Text("本次长按已取消").font(.caption).foregroundStyle(palette.secondary)
                }
            }
            Spacer(minLength: 4)
            let active = model.displayState == .ready && model.isProtected(application.id)
            let status = active ? "保护中" : (model.displayState == .paused ? "保护已暂停" : "未受保护")
            Label(status, systemImage: active ? "checkmark.shield" : "shield.slash")
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondary)
                .fixedSize()
            control(action: cancel) {
                HStack(spacing: 6) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    HoldShortcutKey("Esc")
                }
                .padding(.horizontal, 8)
            }
            .accessibilityLabel("取消")
            .help("取消（Esc）")
        }
    }

    private var durationControls: some View {
        let duration = draft.duration(globalDuration: model.holdDuration)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("按住时长").font(.caption.weight(.semibold)).foregroundStyle(palette.secondary)
                if draft.tenths != nil {
                    control(action: { draft.tenths = nil }) {
                        Text("跟随全局").font(.caption)
                            .padding(.horizontal, 8)
                    }
                } else {
                    Text("跟随全局").font(.caption).foregroundStyle(palette.secondary)
                        .frame(minHeight: HoldOverlayLayout.controlHeight, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                stepButton(-1, enabled: duration > HoldDuration.range.lowerBound)
                Text(ProtectionModel.durationLabel(duration))
                    .font(.system(size: 16, weight: .semibold)).monospacedDigit()
                    .frame(minWidth: 57)
                    .accessibilityLabel("按住时长 \(ProtectionModel.durationLabel(duration))")
                stepButton(1, enabled: duration < HoldDuration.range.upperBound)
            }
        }
    }

    private func stepButton(_ step: Int, enabled: Bool) -> some View {
        control(action: { draft.step(by: step, globalDuration: model.holdDuration) }) {
            HStack(spacing: 5) {
                Image(systemName: step < 0 ? "minus" : "plus")
                    .font(.system(size: 11, weight: .semibold))
                HoldShortcutKey(step < 0 ? "←" : "→")
            }
            .padding(.horizontal, 8)
        }
        .disabled(!enabled)
        .accessibilityLabel(step < 0 ? "减少 0.1 秒" : "增加 0.1 秒")
    }

    private func rule(_ title: String, symbol: String, value: Bool?) -> some View {
        GuardChoiceCard(selected: draft.rule == value, pointerFeedback: true, cornerRadius: HoldOverlayLayout.controlRadius) {
            draft.rule = value
        } content: {
            Label(title, systemImage: symbol).font(.caption).lineLimit(1).fixedSize()
        }
    }

    private func control<Content: View>(prominent: Bool = false, action: @escaping () -> Void,
                                        @ViewBuilder label: () -> Content) -> some View {
        let shape = HoldOverlayLayout.controlShape
        return Button(action: action) {
            label()
                .font(.callout)
                .foregroundStyle(palette.ink)
                .frame(minHeight: HoldOverlayLayout.controlHeight)
                .background(prominent ? palette.selection : palette.card, in: shape)
                .overlay {
                    shape.strokeBorder(prominent ? palette.accent : palette.line, lineWidth: 1)
                        .allowsHitTesting(false)
                }
        }
        .buttonStyle(GuardPointerButtonStyle(shape: shape))
    }
}

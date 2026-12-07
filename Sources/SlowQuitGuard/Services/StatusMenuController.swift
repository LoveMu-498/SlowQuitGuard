import AppKit
import Observation
import SwiftUI

@MainActor
final class StatusMenuController: NSObject, NSPopoverDelegate {
    private let model: ProtectionModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private lazy var hosting = NSHostingController(rootView: GuardMenu(model: model, dismiss: { [weak self] in
        self?.close()
    }))
    private var trackingPopover = false
    var isPresented: Bool { popover.isShown }

    init(model: ProtectionModel) {
        self.model = model
        super.init()
        item.button?.target = self
        item.button?.action = #selector(toggle)
        popover.delegate = self
        popover.behavior = .transient
        hosting.sizingOptions.insert(.preferredContentSize)
        popover.contentViewController = hosting
        refreshIcon()
    }

    private func refreshIcon() {
        let state = withObservationTracking { model.displayState } onChange: { [weak self] in
            Task { @MainActor in self?.refreshIcon() }
        }
        let label = "SlowQuitGuard，" + state.title
        item.button?.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: label)
        item.button?.image?.isTemplate = true
        item.button?.toolTip = label
        item.button?.setAccessibilityLabel(label)
    }

    @objc private func toggle() {
        if isPresented {
            close()
        } else if let button = item.button {
            show(from: button)
        }
    }

    func show(from anchor: NSView) {
        guard !isPresented, let window = anchor.window, window.isVisible, let screen = window.screen else { return }
        let anchorRect = anchor.visibleRect.intersection(anchor.bounds)
        guard !anchorRect.isEmpty, screen.frame.intersects(window.convertToScreen(anchor.convert(anchorRect, to: nil))) else { return }
        model.prepareMenu()
        // Give AppKit the current menu size before it chooses an edge for the popover.
        popover.contentSize = hosting.sizeThatFits(in: NSSize(width: GuardMenu.width, height: screen.visibleFrame.height))
        trackingPopover = true
        model.settingsWindow.menuDidBegin()
        popover.show(relativeTo: anchorRect, of: anchor, preferredEdge: .minY)
        if isPresented {
            hosting.view.window?.makeKey()
        } else {
            endTracking()
        }
    }

    func close() { popover.performClose(nil) }

    func remove() {
        close()
        NSStatusBar.system.removeStatusItem(item)
    }

    func popoverDidClose(_ notification: Notification) { endTracking() }

    private func endTracking() {
        guard trackingPopover else { return }
        trackingPopover = false
        model.settingsWindow.menuDidClose()
    }
}

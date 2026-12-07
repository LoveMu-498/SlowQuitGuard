import AppKit
import SwiftUI

@MainActor
final class SettingsWindowPresenter: NSObject, NSWindowDelegate {
    private weak var window: NSWindow?
    private var controller: NSWindowController?
    private var wantsFront = false
    private var menuDepth = 0
    var isTrackingMenu: Bool { menuDepth > 0 }
    var visibleWindow: NSWindow? { window?.isVisible == true ? window : nil }
    var onBecomeKey: (() -> Void)?
    private let activateApplication: () -> Void

    init(activateApplication: @escaping () -> Void = { NSApp.unhide(nil); NSApp.activate() }) {
        self.activateApplication = activateApplication
    }

    func show(model: ProtectionModel) {
        open {
            guard window == nil else { return }
            let host = NSHostingController(rootView: GuardSettingsView(model: model))
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.title = "SlowQuitGuard 设置"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.contentMinSize = NSSize(width: 700, height: 485)
            window.setContentSize(NSSize(width: 940, height: 630))
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("SlowQuitGuardSettings")
            controller = NSWindowController(window: window)
            register(window)
        }
    }

    func open(using createWindow: () -> Void) {
        wantsFront = true
        createWindow()
        DispatchQueue.main.async { [weak self] in self?.bringForwardIfRequested() }
    }

    func register(_ window: NSWindow) {
        self.window = window
        window.collectionBehavior.remove(.canJoinAllSpaces)
        window.collectionBehavior.insert(.moveToActiveSpace)
        DispatchQueue.main.async { [weak self] in self?.bringForwardIfRequested() }
    }

    func windowDidBecomeKey(_ notification: Notification) { onBecomeKey?() }

    func menuDidClose() {
        menuDepth = max(0, menuDepth - 1)
        DispatchQueue.main.async { [weak self] in self?.bringForwardIfRequested() }
    }

    func menuDidBegin() { menuDepth += 1 }

    func close() {
        wantsFront = false
        controller?.close()
        controller = nil
    }

    private func bringForwardIfRequested() {
        guard wantsFront, menuDepth == 0, let window else { return }
        activateApplication()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        wantsFront = false
    }
}

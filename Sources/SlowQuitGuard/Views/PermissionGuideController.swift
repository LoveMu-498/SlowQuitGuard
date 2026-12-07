import AppKit
import SwiftUI

@MainActor
final class PermissionGuideController: NSObject, NSWindowDelegate {
    private let model: ProtectionModel
    private var window: NSWindow?
    private var showingAlongsideSettings = false

    init(model: ProtectionModel) {
        self.model = model
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(frontmostAppChanged),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func show() {
        if window == nil {
            let hosted = NSHostingController(rootView: LivePermissionGuide(model: model,
                openSettings: { [weak self] in self?.openSettings() ?? false },
                close: { [weak self] in self?.close() },
                resize: { [weak self] in self?.resize() }))
            let window = NSWindow(contentViewController: hosted)
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.title = "SlowQuitGuard"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            Self.fitContent(of: window)
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        resize()
    }

    private func openSettings() -> Bool {
        guard NSWorkspace.shared.open(PermissionSettingsDestination.deviceControl.url) else { return false }
        if !showingAlongsideSettings, let window, let screen = window.screen {
            let visible = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: visible.minX + 16, y: visible.minY + 24))
        }
        showingAlongsideSettings = true
        frontmostAppChanged()
        return true
    }

    @objc private func frontmostAppChanged() {
        guard showingAlongsideSettings, let window, window.isVisible else { return }
        let settingsActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
        window.level = settingsActive ? .floating : .normal
        if settingsActive { window.orderFrontRegardless() }
    }

    private func resize() {
        DispatchQueue.main.async { [weak self] in
            if let window = self?.window { Self.fitContent(of: window) }
        }
    }

    static func fitContent(of window: NSWindow) {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let height = ceil(content.fittingSize.height)
        guard height > 0 else { return }
        let top = window.frame.maxY
        window.setContentSize(NSSize(width: PermissionGuideView.width, height: height))
        window.setFrameOrigin(NSPoint(x: window.frame.minX, y: top - window.frame.height))
    }

    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) {
        showingAlongsideSettings = false
        window?.level = .normal
    }
}

private struct LivePermissionGuide: View {
    let model: ProtectionModel
    let openSettings: () -> Bool
    let close: () -> Void
    let resize: () -> Void

    var body: some View {
        PermissionGuideView(state: model.displayState, appURL: Bundle.main.bundleURL, openSettings: openSettings,
            retry: model.repairProtection, close: close)
            .onChange(of: model.displayState) { _, _ in resize() }
    }
}

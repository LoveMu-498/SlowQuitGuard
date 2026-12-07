import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = ProtectionModel()
    private var permissionGuide: PermissionGuideController?
    private var statusMenu: StatusMenuController?
    private var started = false

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            _ = other.activate(from: .current, options: [])
            NSApp.terminate(nil)
            return
        }
        permissionGuide = PermissionGuideController(model: model)
        model.permissions.onPresentGuide = { [weak self] in self?.permissionGuide?.show() }
        statusMenu = StatusMenuController(model: model)
        installCommands()
        model.start()
        started = true
        model.checkPermissionsOnOpen()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if started { showSettings() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusMenu?.remove()
        model.settingsWindow.close()
        model.permissions.onPresentGuide = nil
        model.stop()
        permissionGuide?.close()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.loginItem.refresh()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc private func showSettings() {
        statusMenu?.close()
        model.openSettings()
    }

    private func installCommands() {
        let menu = NSMenu()
        let application = NSMenuItem()
        let appCommands = NSMenu()
        let settings = appCommands.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        appCommands.addItem(.separator())
        appCommands.addItem(withTitle: "退出 SlowQuitGuard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        application.submenu = appCommands
        menu.addItem(application)

        let edit = NSMenuItem()
        let editCommands = NSMenu(title: "编辑")
        for (label, selector, key) in [("剪切", "cut:", "x"), ("拷贝", "copy:", "c"),
                                       ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editCommands.addItem(withTitle: label, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        edit.submenu = editCommands
        menu.addItem(edit)

        let window = NSMenuItem()
        let windowCommands = NSMenu(title: "窗口")
        windowCommands.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.submenu = windowCommands
        menu.addItem(window)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowCommands
    }
}

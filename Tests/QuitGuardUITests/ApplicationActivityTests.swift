import AppKit
import Foundation
import Testing
@testable import SlowQuitGuard

struct ApplicationActivityTests {
    @Test func configuredAndSuggestedAppsShareOneIdentityAndPriority() {
        let olderExit = app("older", name: "A")
        let latestExit = app("latest", name: "Z", path: "/chosen/Z.app")
        let foreground = app("front", name: "Front")
        let relaunch = app("relaunch", name: "Active")
        let inactive = app("inactive", name: "A")
        let now = Date(timeIntervalSince1970: 10_000)
        let activity = ApplicationActivity(running: [foreground, relaunch, relaunch],
            recent: [.init(application: olderExit, time: now.addingTimeInterval(-3)),
                     .init(application: app(latestExit.id, name: "Z"), time: now),
                     .init(application: relaunch, time: now)], foregroundID: foreground.id)
        let rows = activity.rows(configured: [latestExit, inactive])
        #expect(rows.map(\.id) == [latestExit.id, olderExit.id, foreground.id, relaunch.id, inactive.id])
        #expect(rows.map(\.presence) == [.recentlyExited, .recentlyExited, .previousForeground, .running, .inactive])
        #expect(rows.first?.application.path == latestExit.path)
    }

    @Test func exitHistoryExpiresAndRetainsOnlyTheLatestExitPerApp() {
        var history = ApplicationExitHistory()
        let now = Date(timeIntervalSince1970: 10_000)
        for index in 0..<12 {
            history.record(app("app-\(index)"), now: now.addingTimeInterval(Double(index)))
        }
        history.record(app("app-5"), now: now.addingTimeInterval(12))
        #expect(history.entries.count == 10)
        #expect(history.entries.first?.application.id == "app-5")
        #expect(history.entries.filter { $0.application.id == "app-5" }.count == 1)
        #expect(history.current(at: now.addingTimeInterval(611)).map(\.application.id) == ["app-5"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOWQUITGUARD_ACTIVITY_QA_APP"] != nil))
    @MainActor
    func aRealApplicationExitAndRelaunchUpdateTheSettingsList() async throws {
        _ = NSApplication.shared
        let path = try #require(ProcessInfo.processInfo.environment["SLOWQUITGUARD_ACTIVITY_QA_APP"])
        let url = URL(fileURLWithPath: path)
        let id = try #require(Bundle(url: url)?.bundleIdentifier)
        try #require(id.hasPrefix("org.slowquitguard.activity-test."))
        let domain = "SlowQuitGuard.ActivityTest.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let model = ProtectionModel(defaults: defaults)
        model.enabled = false
        model.start()
        let menu = StatusMenuController(model: model)
        defer {
            menu.remove()
            model.settingsWindow.close()
            model.stop()
            defaults.removePersistentDomain(forName: domain)
            for process in NSRunningApplication.runningApplications(withBundleIdentifier: id) { process.terminate() }
        }

        let capturesAppearance = ProcessInfo.processInfo.environment["SLOWQUITGUARD_ACTIVITY_QA_CAPTURE"] == "1"
        try await checkMenuPosition(menu, model: model, capturesAppearance: capturesAppearance)

        func launch() async throws -> NSRunningApplication {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            return try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }

        func presence() -> ApplicationPresence? {
            model.settingsActivity.rows(configured: model.protectedApplications).first { $0.id == id }?.presence
        }

        let process = try await launch()
        let frontmost = await waitUntil { NSWorkspace.shared.frontmostApplication == process }
        try #require(frontmost)
        model.openSettings(tab: .applications)
        let visible = await waitUntil { model.settingsWindow.visibleWindow != nil }
        try #require(visible)
        let window = try #require(model.settingsWindow.visibleWindow)
        #expect(presence() == .previousForeground)

        let record = try #require(ApplicationCatalog.record(for: url))
        model.setProtection(true, for: record)
        model.saveDuration(13, for: record)
        #expect(process.terminate())
        let terminated = await waitUntil { process.isTerminated }
        try #require(terminated)
        let observedExit = await waitUntil {
            model.openSettings()
            return presence() == .recentlyExited
        }
        #expect(observedExit)
        #expect(model.settingsActivity.rows(configured: model.protectedApplications).filter { $0.id == id }.count == 1)
        #expect(model.customDuration(for: id)?.tenths == 13)
        #expect(model.settingsWindow.visibleWindow === window)

        if capturesAppearance {
            try await captureSettingsAppearance(window, model: model)
        }

        window.close()
        let relaunched = try await launch()
        let frontmostAgain = await waitUntil { NSWorkspace.shared.frontmostApplication == relaunched }
        try #require(frontmostAgain)
        model.openSettings(tab: .durations)
        let reopened = await waitUntil { model.settingsWindow.visibleWindow === window }
        #expect(reopened)
        #expect(presence() == .previousForeground)
    }

    @MainActor
    private func checkMenuPosition(_ menu: StatusMenuController, model: ProtectionModel, capturesAppearance: Bool) async throws {
        let anchorItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(anchorItem) }
        let anchor = try #require(anchorItem.button)
        anchor.title = "Q"
        let visible = await waitUntil { anchor.window?.isVisible == true && !anchor.visibleRect.isEmpty }
        try #require(visible)
        for opening in 0..<2 {
            let anchorWindow = try #require(anchor.window)
            let anchorFrame = anchorWindow.convertToScreen(anchor.convert(anchor.visibleRect, to: nil))
            let existingWindows = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
            menu.show(from: anchor)
            let presented = await waitUntil { menu.isPresented }
            try #require(presented)
            let menuWindow = try #require(NSApp.windows.first {
                $0.isVisible && !existingWindows.contains($0.windowNumber)
            })
            try await Task.sleep(for: .milliseconds(350))
            let menuWidth = try #require(menuWindow.contentView?.bounds.width)
            #expect(menuWidth < 310)
            #expect(abs(menuWindow.frame.maxY - anchorFrame.minY) <= 8)
            #expect((menuWindow.frame.minX...menuWindow.frame.maxX).contains(anchorFrame.midX))
            if capturesAppearance && opening == 0 {
                _ = try captureWindow(menuWindow, as: "status-popover-compact")
            }
            menu.close()
            let menuClosed = await waitUntil { !model.settingsWindow.isTrackingMenu }
            try #require(menuClosed)
        }
    }

    @MainActor
    private func captureWindow(_ window: NSWindow, as name: String) throws -> URL {
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build/ui-previews")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let url = output.appendingPathComponent("\(name).png")
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        try capture.run()
        capture.waitUntilExit()
        try #require(capture.terminationStatus == 0)
        return url
    }

    @MainActor
    private func captureSettingsAppearance(_ window: NSWindow, model: ProtectionModel) async throws {
        let previous = window.appearance
        let previousSize = window.contentRect(forFrameRect: window.frame).size
        let previousTab = model.settingsTab
        defer {
            window.appearance = previous
            window.setContentSize(previousSize)
            model.settingsTab = previousTab
        }

        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.setContentSize(previousSize)
            window.appearance = NSAppearance(named: appearance)
            try await Task.sleep(for: .milliseconds(350))
            let url = try captureWindow(window, as: "settings-refined-\(name)")
            let data = try Data(contentsOf: url)
            let image = try #require(NSBitmapImageRep(data: data))
            var samples = 0
            var nearWhite = 0
            var visibleBackground = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 11) {
                for x in stride(from: 0, to: image.pixelsWide, by: 11) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          color.alphaComponent > 0.9 else { continue }
                    samples += 1
                    let minimum = min(color.redComponent, color.greenComponent, color.blueComponent)
                    if minimum > 0.83 { nearWhite += 1 }
                    if minimum > 0.08 { visibleBackground += 1 }
                }
            }
            try #require(samples > 100)
            let whiteFraction = Double(nearWhite) / Double(samples)
            if name == "dark" {
                #expect(whiteFraction < 0.06)
                #expect(Double(visibleBackground) / Double(samples) > 0.5)
            } else {
                #expect(whiteFraction > 0.35)
            }
            window.setContentSize(window.contentMinSize)
            try await Task.sleep(for: .milliseconds(350))
            _ = try captureWindow(window, as: "settings-refined-compact-\(name)")
        }
        window.appearance = NSAppearance(named: .darkAqua)
        model.settingsTab = .general
        try await Task.sleep(for: .milliseconds(350))
        _ = try captureWindow(window, as: "settings-refined-general")
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        repeat {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(40))
        } while clock.now < deadline
        return false
    }

    private func app(_ id: String, name: String = "", path: String? = nil) -> StoredApplication {
        StoredApplication(bundleID: id, name: name, path: path)
    }
}

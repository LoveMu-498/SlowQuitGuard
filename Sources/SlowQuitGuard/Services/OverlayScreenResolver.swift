import AppKit
import CoreGraphics
import QuitGuardCore

struct OverlayScreenPlacement {
    let visibleFrame: CGRect
    var higherWindows: [CGRect] = []

    func frame(for size: CGSize) -> CGRect {
        let centerY = visibleFrame.minY + max(visibleFrame.height / 3, min(size.height, visibleFrame.height) / 2)
        let preferred = CGRect(x: visibleFrame.midX - size.width / 2, y: centerY - size.height / 2,
                               width: size.width, height: size.height)
        guard higherWindows.contains(where: { $0.intersects(preferred) }) else { return preferred }
        let gap: CGFloat = 12
        let origins = higherWindows.flatMap { window in
            [
                CGPoint(x: preferred.minX, y: window.maxY + gap),
                CGPoint(x: preferred.minX, y: window.minY - size.height - gap),
                CGPoint(x: window.maxX + gap, y: preferred.minY),
                CGPoint(x: window.minX - size.width - gap, y: preferred.minY)
            ]
        }
        return origins.lazy.map { CGRect(origin: $0, size: size) }.filter { candidate in
            visibleFrame.contains(candidate) && !higherWindows.contains(where: { $0.intersects(candidate) })
        }.min { a, b in
            let aCentered = a.minX == preferred.minX
            let bCentered = b.minX == preferred.minX
            if aCentered != bCentered { return aCentered }
            return abs(a.minX - preferred.minX) + abs(a.minY - preferred.minY) <
                abs(b.minX - preferred.minX) + abs(b.minY - preferred.minY)
        } ?? preferred
    }

    static func screenIndex(window: CGRect?, screens: [CGRect], pointer: CGPoint) -> Int? {
        window.flatMap { screenIndex(of: $0, screens: screens) }
            ?? screens.firstIndex { $0.contains(pointer) } ?? screens.indices.first
    }

    static func referenceWindow(_ windows: [CGRect], screens: [CGRect], focusedScreen: CGRect?) -> CGRect? {
        if let focusedScreen, let index = screens.firstIndex(of: focusedScreen),
           let window = windows.first(where: { screenIndex(of: $0, screens: screens) == index }) {
            return window
        }
        return windows.first
    }

    private static func screenIndex(of window: CGRect, screens: [CGRect]) -> Int? {
        guard !window.isEmpty else { return nil }
        let areas = screens.map { rect -> CGFloat in
            let overlap = rect.intersection(window)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        return areas.indices.max(by: { areas[$0] < areas[$1] }).flatMap { areas[$0] > 0 ? $0 : nil }
    }

    static func appKitRect(fromQuartz rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }
}

@MainActor
final class OverlayScreenResolver {
    private struct WindowGeometry: Sendable {
        let pid: pid_t
        let level: Int
        let bounds: CGRect
    }

    private var windows: [WindowGeometry] = []
    private var screenFrames: [CGRect] = []
    private var captureStartedAt = -Double.infinity
    private let captureQueue = DispatchQueue(label: "SlowQuitGuard.WindowPlacement", qos: .userInitiated)
    private var refreshTask: Task<Void, Never>?
    private var needsRefresh = false
    private var nextRefresh = ContinuousClock.now

    @discardableResult
    func refresh(waitIfThrottled: Bool = false) -> Task<Void, Never>? {
        if let refreshTask { return refreshTask }
        let wait = ContinuousClock.now.duration(to: nextRefresh)
        guard wait <= .zero || waitIfThrottled else { return nil }
        refreshTask = Task { [weak self, captureQueue] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled, let self else { return }
            self.nextRefresh = ContinuousClock.now + .milliseconds(250)
            let frames = NSScreen.screens.map(\.frame)
            let snapshot: (windows: [WindowGeometry], startedAt: Double) = await withCheckedContinuation { continuation in
                captureQueue.async {
                    let startedAt = SlowHoldTrace.now
                    continuation.resume(returning: (Self.captureWindows(), startedAt))
                }
            }
            guard !Task.isCancelled else { return }
            self.refreshTask = nil
            if self.needsRefresh {
                self.needsRefresh = false
                self.refresh()
            } else {
                self.windows = snapshot.windows
                self.screenFrames = frames
                self.captureStartedAt = snapshot.startedAt
            }
        }
        return refreshTask
    }

    func invalidate() {
        windows.removeAll()
        screenFrames.removeAll()
        captureStartedAt = -.infinity
        nextRefresh = ContinuousClock.now
        needsRefresh = refreshTask != nil
        refresh()
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        needsRefresh = false
        nextRefresh = ContinuousClock.now
        windows.removeAll()
        screenFrames.removeAll()
        captureStartedAt = -.infinity
    }

    func placement(for target: QuitTarget) -> OverlayScreenPlacement? {
        refresh()
        let screens = NSScreen.screens
        let frames = screens.map(\.frame)
        return Self.placement(for: target, screens: screens, frames: frames, windows: frames == screenFrames ? windows : [],
                              prefersKeyboardFocus: true)
    }

    func refinedPlacement(for session: HoldSession) async -> OverlayScreenPlacement? {
        if let refreshTask { await refreshTask.value }
        guard !Task.isCancelled else { return nil }
        if captureStartedAt < session.startedAt { await refresh(waitIfThrottled: true)?.value }
        let screens = NSScreen.screens
        let frames = screens.map(\.frame)
        guard !Task.isCancelled, captureStartedAt >= session.startedAt, frames == screenFrames else { return nil }
        return Self.placement(for: session.target, screens: screens, frames: frames, windows: windows,
                              requiresTargetWindow: true, prefersKeyboardFocus: true)
    }

    static func visibleFrame(for target: QuitTarget) -> CGRect? {
        let screens = NSScreen.screens
        return placement(for: target, screens: screens, frames: screens.map(\.frame), windows: captureWindows())?.visibleFrame
    }

    private static func placement(for target: QuitTarget, screens: [NSScreen], frames: [CGRect],
                                  windows visibleWindows: [WindowGeometry],
                                  requiresTargetWindow: Bool = false, prefersKeyboardFocus: Bool = false) -> OverlayScreenPlacement? {
        guard let primary = screens.first else { return nil }
        let applicationWindows = visibleWindows.filter { $0.pid == target.identity.processID }
        let normalWindows = applicationWindows.filter { $0.level == NSWindow.Level.normal.rawValue }
        let candidateFrames = (normalWindows.isEmpty ? applicationWindows : normalWindows).map {
            OverlayScreenPlacement.appKitRect(fromQuartz: $0.bounds, primaryTop: primary.frame.maxY)
        }
        let focusedScreen: CGRect?
        if prefersKeyboardFocus, screens.count > 1, normalWindows.count > 1,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == target.identity.processID {
            focusedScreen = NSScreen.main?.frame
        } else {
            focusedScreen = nil
        }
        let targetFrame = OverlayScreenPlacement.referenceWindow(candidateFrames, screens: frames, focusedScreen: focusedScreen)
        if requiresTargetWindow, targetFrame == nil { return nil }
        guard let index = OverlayScreenPlacement.screenIndex(window: targetFrame, screens: frames,
                                                             pointer: NSEvent.mouseLocation) else { return nil }
        let visibleFrame = screens[index].visibleFrame
        let higherWindows = visibleWindows.filter { $0.level > NSWindow.Level.statusBar.rawValue }
            .map { OverlayScreenPlacement.appKitRect(fromQuartz: $0.bounds, primaryTop: primary.frame.maxY) }
            .filter { $0.intersects(visibleFrame) }
        return OverlayScreenPlacement(visibleFrame: visibleFrame, higherWindows: higherWindows)
    }

    private nonisolated static func captureWindows() -> [WindowGeometry] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let level = info[kCGWindowLayer as String] as? Int,
                  ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), !rect.isEmpty else { return nil }
            return WindowGeometry(pid: pid, level: level, bounds: rect)
        }
    }
}

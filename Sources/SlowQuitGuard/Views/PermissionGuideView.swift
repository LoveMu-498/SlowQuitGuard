import AppKit
import SwiftUI

struct PermissionGuideView: View {
    let state: ProtectionState
    let appURL: URL
    let openSettings: () -> Bool
    let retry: () -> Void
    let close: () -> Void
    @State private var settingsFailed = false
    @Environment(\.colorScheme) private var scheme

    static let width: CGFloat = 420
    private let destination = PermissionSettingsDestination.deviceControl

    private var needsSettings: Bool {
        state == .accessibilityRequired || state == .postingPermissionRequired
    }

    var body: some View {
        let palette = GuardPalette(scheme)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(state == .accessibilityRequired ? "设置防误触保护" : state.title)
                    .font(.title2.weight(.semibold))
                Text(state == .accessibilityRequired
                     ? "允许 SlowQuitGuard 拦截 ⌘Q，并在长按后发送退出请求。"
                     : state.detail)
                    .foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if needsSettings {
                VStack(alignment: .leading, spacing: 10) {
                    Label("系统设置 → 隐私与安全 → \(destination.title)", systemImage: "gearshape")
                        .font(.callout.weight(.medium))
                    Text("打开 SlowQuitGuard 的开关。如果列表里没有它，请将下方图标拖入列表，或点按列表底部的「＋」选取 App。")
                        .font(.callout)
                        .foregroundStyle(palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    appCard.padding(.top, 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(palette.panel, in: RoundedRectangle(cornerRadius: 13))

                if settingsFailed {
                    Label("无法打开系统设置。请按上方路径手动打开。", systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                if needsSettings {
                    Button("暂不授权", action: close).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("打开系统设置…") { settingsFailed = !openSettings() }
                        .modifier(GuardGlassAction(prominent: true))
                        .keyboardShortcut(.defaultAction)
                } else {
                    if state == .connectionFailed {
                        Button("修复保护", action: retry)
                    }
                    Spacer()
                    Button("关闭", action: close).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background { GuardBackdrop() }
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
    }

    private var appCard: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .frame(width: 36, height: 36)
            Text("SlowQuitGuard").font(.callout.weight(.semibold))
            Spacer()
            Image(systemName: "arrow.up.forward.app").foregroundStyle(.secondary)
        }
        .padding(10)
        .modifier(GuardGlassSurface(shape: RoundedRectangle(cornerRadius: 12)))
        .overlay {
            RunningAppDragSource(url: appURL).accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SlowQuitGuard 应用")
        .accessibilityHint("可拖到系统设置的授权列表")
    }
}

private struct RunningAppDragSource: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AppDragView { AppDragView(url: url) }
    func updateNSView(_ view: AppDragView, context: Context) { view.url = url }
}

private final class AppDragView: NSView, NSDraggingSource {
    var url: URL
    private var mouseDownPoint: NSPoint?

    init(url: URL) {
        self.url = url
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        NSApp.preventWindowOrdering()
        mouseDownPoint = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4 else { return }
        mouseDownPoint = nil

        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setData(url.dataRepresentation, forType: .fileURL)
        let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let point = convert(event.locationInWindow, from: nil)
        let frame = NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48)
        item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: url.path))
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

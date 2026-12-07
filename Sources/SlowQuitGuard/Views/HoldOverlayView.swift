import AppKit
import QuitGuardCore
import SwiftUI

struct HoldOverlayView: View {
    let model: HoldOverlayModel
    var reduceTransparencyOverride: Bool? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = GuardPalette(scheme)
        HStack(spacing: 14) {
            ZStack {
                if !model.showsPerimeterProgress {
                    HoldProgressRing(session: model.session, phase: model.phase, stoppedAt: model.stoppedAt)
                }
                if model.phase == .completed {
                    Image(systemName: "checkmark").font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.green).accessibilityHidden(true)
                } else if model.phase == .failed {
                    Image(systemName: "exclamationmark").font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.orange).accessibilityHidden(true)
                } else if let icon = model.targetIcon {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 34, height: 34)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "app.fill").font(.system(size: 27))
                        .foregroundStyle(palette.secondary).accessibilityHidden(true)
                }
            }
            .frame(width: HoldOverlayLayout.ringSize, height: HoldOverlayLayout.ringSize)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(model.session?.target.name ?? "")
                        .font(.system(size: 16, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    if model.showsAdjustment {
                        // The matching AppKit window keeps this the only clickable region.
                        Color.clear.frame(width: HoldOverlayLayout.adjustmentWidth,
                                          height: HoldOverlayLayout.controlHeight)
                            .accessibilityHidden(true)
                    }
                }
                if model.phase == .completed {
                    Text("已发送退出请求").font(.callout)
                } else if model.phase == .failed {
                    Text("保护已中断").font(.callout)
                    Text("请松开快捷键后重试").font(.caption).foregroundStyle(palette.secondary)
                } else {
                    if let session = model.session {
                        RemainingHoldTime(session: session)
                        switch session.durationRelation {
                        case .shorter:
                            Text("较短时长 " + ProtectionModel.durationLabel(session.duration))
                                .font(.caption).foregroundStyle(palette.secondary)
                        case .longer:
                            Text("较长时长 " + ProtectionModel.durationLabel(session.duration))
                                .font(.caption).foregroundStyle(palette.secondary)
                        case .standard:
                            EmptyView()
                        }
                    }
                    Text("松开 ⌘ 或 Q 可取消").font(.caption).foregroundStyle(palette.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: HoldOverlayLayout.ringSize, alignment: model.showsAdjustment ? .topLeading : .leading)
        }
        .foregroundStyle(palette.ink)
        .modifier(HoldIslandSurface(reduceTransparencyOverride: reduceTransparencyOverride))
        .overlay {
            if model.showsPerimeterProgress {
                HoldProgressRing(session: model.session, phase: model.phase, stoppedAt: model.stoppedAt, shape: .perimeter)
                    .padding(HoldOverlayLayout.shadowInset)
                    .allowsHitTesting(false)
            }
        }
        .opacity(model.visible ? 1 : 0)
        .offset(y: model.visible ? 0 : 4)
        .animation(model.animateExit ? .easeOut(duration: 0.1) : nil, value: model.visible)
    }
}

enum HoldOverlayLayout {
    static let width: CGFloat = 380
    static let inset: CGFloat = 16
    static let cornerRadius: CGFloat = 26
    static let controlRadius = cornerRadius - inset
    static let controlHeight: CGFloat = 30
    static let adjustmentWidth: CGFloat = 52
    static let ringSize: CGFloat = 68
    static let shadowInset: CGFloat = 14
    static let panelWidth = width + 2 * shadowInset
    static let minimumPanelHeight = ringSize + 2 * (inset + shadowInset)

    static var controlShape: RoundedRectangle { RoundedRectangle(cornerRadius: controlRadius) }
}

struct HoldIslandSurface: ViewModifier {
    var reduceTransparencyOverride: Bool? = nil
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: HoldOverlayLayout.cornerRadius)
        content
            .padding(HoldOverlayLayout.inset)
            .frame(width: HoldOverlayLayout.width)
            .background(GuardPalette(scheme).panel.opacity(0.32), in: outline)
            .modifier(GuardGlassSurface(shape: outline, reduceTransparencyOverride: reduceTransparencyOverride))
            .padding(HoldOverlayLayout.shadowInset)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct HoldShortcutKey: View {
    let key: String
    @Environment(\.colorScheme) private var scheme

    init(_ key: String) { self.key = key }

    var body: some View {
        let palette = GuardPalette(scheme)
        let outline = RoundedRectangle(cornerRadius: 4)
        Text(key)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(palette.ink)
            // The return glyph sits below the visual center of the font's line box.
            .offset(y: key == "↵" ? -1.5 : 0)
            .padding(.horizontal, key == "⌘," ? 3 : 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(palette.panel, in: outline)
            .overlay { outline.strokeBorder(palette.line, lineWidth: 1).allowsHitTesting(false) }
            .accessibilityHidden(true)
    }
}

private struct RemainingHoldTime: View {
    let session: HoldSession

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1)) { _ in
            let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
            let tenths = session.remainingTenths(at: now)
            Group {
                if tenths > 0 {
                    HStack(spacing: 8) {
                        Text("按住 ⌘Q")
                        Text("剩余 " + ProtectionModel.durationLabel(Double(tenths) / 10))
                            .fontWeight(.semibold)
                    }
                } else { Text("正在处理退出请求…") }
            }
            .font(.callout)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

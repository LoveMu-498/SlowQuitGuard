import AppKit
import SwiftUI

struct GuardMenu: View {
    static let width: CGFloat = 282
    private static let switchInset: CGFloat = 9

    @Bindable var model: ProtectionModel
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var showsRunningApplications = false

    private var palette: GuardPalette { GuardPalette(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("防误触保护").font(.headline)
                    if model.displayState != .ready && model.displayState != .paused {
                        Text(model.displayState.title)
                            .font(.caption)
                            .foregroundStyle(palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                protectionSwitch("启用防误触保护", isOn: $model.enabled)
            }
            .padding(.leading, 2)
            .padding(.trailing, Self.switchInset)
            if model.displayState == .accessibilityRequired || model.displayState == .postingPermissionRequired {
                Button("权限引导…") { dismiss(); model.permissions.showGuide() }
                    .buttonStyle(.borderless)
            }
            if let app = model.menuTarget {
                currentApplication(app)
            }
            Divider()
            if model.runningApplications.isEmpty {
                Text("暂无可配置的运行中应用").font(.caption).foregroundStyle(palette.secondary)
            } else {
                DisclosureGroup("正在运行的应用", isExpanded: $showsRunningApplications) {
                    runningApplications
                }
            }
            HStack {
                Button("应用名单…") { showSettings(.applications) }
                Spacer()
                Button("修复保护") { dismiss(); model.repairProtection() }
                    .disabled(!model.enabled)
            }
            .buttonStyle(.borderless)
            Divider()
            HStack {
                Button("退出 SlowQuitGuard") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                Spacer()
                Button("设置…") { showSettings() }
                    .modifier(GuardGlassAction(prominent: true))
            }
        }
        .padding(12)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
        .background(palette.panel.opacity(reduceTransparency ? 1 : 0.30))
    }

    private func currentApplication(_ app: RunningApplicationItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.menuTargetIsPrevious ? "上一个应用" : "当前应用")
                    .font(.caption.weight(.semibold)).foregroundStyle(palette.secondary)
                Spacer()
                Button {
                    dismiss()
                    model.openQuickAdjustment(for: app)
                } label: {
                    Label("快捷调整", systemImage: "gearshape").font(.caption)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                }
                .buttonStyle(GuardPointerButtonStyle(shape: Capsule()))
                .accessibilityLabel("快捷调整 \(app.name)")
            }
            HStack(spacing: 8) {
                applicationIcon(app, size: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).fontWeight(.medium)
                        .lineLimit(1).truncationMode(.middle)
                    if let detail = currentApplicationDetail(app) {
                        Text(detail).font(.caption).foregroundStyle(palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                protectionSwitch("保护" + app.name, isOn: protectionBinding(app))
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, Self.switchInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.card.opacity(reduceTransparency ? 1 : 0.80), in: RoundedRectangle(cornerRadius: 10))
    }

    private func protectionSwitch(_ label: String, isOn: Binding<Bool>) -> some View {
        Toggle(label, isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .fixedSize()
    }

    private var runningApplications: some View {
        let names = Dictionary(grouping: model.runningApplications, by: \.name)
        return ScrollView {
            VStack(spacing: 5) {
                ForEach(model.runningApplications) { app in
                    let isProtected = model.isProtected(app.bundleID)
                    let label = names[app.name]?.count == 1 ? app.name : "\(app.name)（\(app.bundleID)）"
                    GuardChoiceCard(selected: isProtected, action: { model.setProtection(!isProtected, for: app.record) }) {
                        HStack(spacing: 7) {
                            applicationIcon(app, size: 18)
                            Text(label).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(isProtected ? "已保护" : "已排除").font(.caption2)
                        }
                    }
                    .accessibilityHint(isProtected ? "点按可排除" : "点按可保护")
                }
            }
            .padding(.vertical, 5)
        }
        .frame(height: min(155, CGFloat(model.runningApplications.count) * 37 + 5))
    }

    private func applicationIcon(_ app: RunningApplicationItem, size: CGFloat) -> some View {
        Group {
            if let icon = app.icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "app").foregroundStyle(palette.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func currentApplicationDetail(_ app: RunningApplicationItem) -> String? {
        if !model.isProtected(app.bundleID) { return "⌘Q 交给应用原有功能处理" }
        guard model.displayState == .ready else { return nil }
        if app.target.identity.launchTime == nil { return ShortcutReason.unverifiedApplication.detail }
        return "按住 ⌘Q " + model.durationLabel(for: app.bundleID) + "退出"
    }

    private func protectionBinding(_ app: RunningApplicationItem) -> Binding<Bool> {
        Binding(get: { model.isProtected(app.bundleID) }, set: { model.setProtection($0, for: app.record) })
    }

    private func showSettings(_ tab: GuardSettingsTab? = nil) {
        dismiss()
        model.openSettings(tab: tab)
    }
}

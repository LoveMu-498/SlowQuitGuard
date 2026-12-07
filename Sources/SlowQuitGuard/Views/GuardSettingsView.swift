import AppKit
import QuitGuardCore
import SwiftUI

struct GuardSettingsView: View {
    @Bindable var model: ProtectionModel

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = GuardPalette(scheme)
        HStack(alignment: .top, spacing: 12) {
            sidebar
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(8)
                .frame(width: 146)
                .modifier(GuardGlassSurface(shape: RoundedRectangle(cornerRadius: 17)))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("设置分类")
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 17))
                .background(palette.panel, in: RoundedRectangle(cornerRadius: 17))
                .overlay {
                    RoundedRectangle(cornerRadius: 17).strokeBorder(palette.line.opacity(0.7))
                        .allowsHitTesting(false)
                }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, 9)
        .frame(minWidth: 700, minHeight: 485)
        .background { GuardBackdrop() }
        .tint(palette.accent)
        .foregroundStyle(palette.ink)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text("SlowQuitGuard").font(.caption.weight(.semibold)).fixedSize()
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 7)
            ForEach(GuardSettingsTab.allCases, id: \.self) { tab in
                GuardChoiceCard(selected: model.settingsTab == tab, onGlass: true, pointerFeedback: true) {
                    model.settingsTab = tab
                } content: {
                    HStack(spacing: 7) {
                        Image(systemName: tab.symbol).frame(width: 16).accessibilityHidden(true)
                        Text(tab.title).fixedSize()
                    }
                    .font(.callout)
                }
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder private var detail: some View {
        switch model.settingsTab {
        case .general:
            settingsPage(.general) { generalSettings }
        case .applications:
            ApplicationManagementView(model: model, page: .applications, activity: model.settingsActivity)
        case .durations:
            ApplicationManagementView(model: model, page: .durations, activity: model.settingsActivity)
        case .sounds:
            settingsPage(.sounds) {
                SoundSettingsView(preferences: Binding(get: { model.soundSettings.preferences },
                    set: model.updateSoundPreferences), preview: model.previewSound,
                    previewEncouragement: model.previewEncouragement, previewDurationCue: model.previewDurationCue)
            }
        }
    }

    private func settingsPage<Content: View>(_ tab: GuardSettingsTab, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tab.title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 15)
                .padding(.vertical, 12)
            content()
                .scrollContentBackground(.hidden)
        }
    }

    private var generalSettings: some View {
        Form {
            Section("长按退出") {
                Toggle(isOn: $model.enabled) {
                    Label("防误触保护", systemImage: model.displayState.symbol)
                }
                .help("仅保护键盘 ⌘Q。松开按键或切换 App 可取消长按。菜单和 Dock 退出仍可使用。")
                .accessibilityHint("仅保护键盘 Command Q。松开按键可取消长按。")
                switch model.displayState {
                case .ready, .paused:
                    EmptyView()
                case .starting:
                    Text(model.displayState.title).font(.callout).foregroundStyle(.secondary)
                default:
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.displayState.title).font(.callout.weight(.semibold))
                        Text(model.displayState.detail).font(.callout).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    permissionAction
                }
                Slider(value: $model.holdDuration, in: HoldDuration.range, step: HoldDuration.step) {
                    LabeledContent("全局时长", value: model.durationLabel)
                } minimumValueLabel: { Text("0.5 秒") }
                  maximumValueLabel: { Text("3 秒") }
                .accessibilityLabel("全局时长")
                .accessibilityValue(model.durationLabel)
            }

            LoginItemSettingsSection(controller: model.loginItem)

            Section("诊断") {
                Button("修复保护", action: model.repairProtection)
                    .disabled(!model.enabled)
                    .help("重新连接键盘保护")
                DisclosureGroup("连接详情") {
                    LabeledContent("拦截退出快捷键", value: model.snapshot.accessibilityGranted ? "已授权" : "未授权")
                    LabeledContent("发送退出快捷键", value: model.snapshot.postingGranted ? "已允许" : "未允许")
                    LabeledContent("监听连接", value: model.snapshot.tapEnabled ? "已连接" : "未连接")
                    LabeledContent("安全输入", value: model.snapshot.secureInput ? "已开启" : "未开启")
                    LabeledContent("恢复次数", value: "\(model.snapshot.recoveryCount)")
                    if let reason = model.snapshot.lastRecoveryReason {
                        LabeledContent("最近恢复", value: reason)
                    }
                }
                ProtectionDiagnosticsView(report: .init(
                    version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发构建",
                    state: model.displayState, snapshot: model.snapshot,
                    mode: model.protectionMode == .blacklist ? "默认保护（黑名单）" : "仅保护所选（白名单）"))
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var permissionAction: some View {
        switch model.displayState {
        case .accessibilityRequired, .postingPermissionRequired:
            Button("权限引导…", action: model.permissions.showGuide)
                .modifier(GuardGlassAction(prominent: true))
        default:
            EmptyView()
        }
    }
}

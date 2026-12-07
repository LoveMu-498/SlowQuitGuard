import AppKit
import QuitGuardCore
import SwiftUI
import UniformTypeIdentifiers

struct ApplicationManagementView: View {
    @Bindable var model: ProtectionModel
    let page: GuardSettingsTab
    let activity: ApplicationActivity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var selectedID: String?
    @State private var showsInspector = true
    @State private var pickedApplication: StoredApplication?
    @State private var invalidSelection = false
    @State private var highlightedID: String?
    @State private var usesCompactStatuses = false

    private static let controlHeight: CGFloat = 28
    private var isDurationPage: Bool { page == .durations }
    private var palette: GuardPalette { GuardPalette(scheme) }

    var body: some View {
        let configured = isDurationPage ? model.customApplicationDurations.map(\.application) :
            model.protectedApplications + model.excludedApplications
        let configuredIDs = Set(configured.map(\.id))
        let picked = pickedApplication.map { [$0] } ?? []
        let rows = activity.rows(configured: configured + picked).filter {
            configuredIDs.contains($0.id) || $0.id == pickedApplication?.id || $0.presence != .inactive
        }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = rows.filter {
            search.isEmpty || $0.application.name.localizedStandardContains(search) ||
                $0.id.localizedStandardContains(search)
        }
        let existing = filtered.filter { configuredIDs.contains($0.id) }
        let candidates = filtered.filter { !configuredIDs.contains($0.id) }
        let duplicateNames = Set(Dictionary(grouping: rows, by: \.application.name).filter { $0.value.count > 1 }.keys)

        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 0) {
                if filtered.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView("暂无应用", systemImage: "app.badge.plus",
                            description: Text("可通过「选择 App」添加应用。"))
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 15) {
                            if !existing.isEmpty {
                                applicationGroup(isDurationPage ? "已设置自定义时长" : "已配置名单",
                                                 rows: existing, pending: false, duplicateNames: duplicateNames)
                            }
                            ForEach(ApplicationPresence.allCases, id: \.self) { presence in
                                let group = candidates.filter { $0.presence == presence }
                                if !group.isEmpty {
                                    applicationGroup(presence.title, rows: group, pending: true, duplicateNames: duplicateNames)
                                }
                            }
                        }
                        .padding(13)
                    }
                    .onGeometryChange(for: Bool.self, of: { $0.size.width < 310 }) { isCompact in
                        usesCompactStatuses = isCompact
                    }
                    .accessibilityLabel(page.title)
                }
                if showsInspector {
                    inspector(for: filtered.first(where: { $0.id == selectedID }), duplicateNames: duplicateNames)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.panel)
        .onChange(of: filtered.map(\.id), initial: true) { _, ids in
            if selectedID.map(ids.contains) != true { selectedID = ids.first }
        }
        .onChange(of: model.settingsApplicationRequest, initial: true) { _, application in
            guard !isDurationPage, let application else { return }
            pickedApplication = application
            query = ""
            select(application)
            model.settingsApplicationRequest = nil
        }
        .task(id: activity.recent.first) { await highlightLatestExit() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 11) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { title; Spacer(minLength: 0); controls }
                VStack(alignment: .leading, spacing: 8) { title; controls }
            }
            if isDurationPage {
                Text("全局时长 " + model.durationLabel)
                    .font(.caption).foregroundStyle(palette.secondary)
                if invalidSelection {
                    Text("所选应用无法配置长按时长。请选择其他 App。")
                        .font(.callout).foregroundStyle(palette.secondary)
                }
            } else {
                ApplicationModePicker(mode: $model.protectionMode)
                if let message = model.applicationSelectionMessage {
                    Text(message).font(.callout).foregroundStyle(palette.secondary)
                } else if model.protectionMode == .whitelist && model.protectedApplications.isEmpty {
                    Text("向已保护名单添加应用后启用保护。").font(.callout).foregroundStyle(palette.secondary)
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(palette.panel)
    }

    private var title: some View {
        Text(page.title)
            .font(.title2.weight(.semibold))
            .foregroundStyle(palette.ink)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var controls: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 7) { controlItems }
        } else {
            controlItems
        }
    }

    private var controlItems: some View {
        HStack(alignment: .center, spacing: 7) {
            HStack(spacing: 6) {
                toolbarIcon("magnifyingglass")
                    .foregroundStyle(palette.secondary)
                TextField("查找 App", text: $query).textFieldStyle(.plain)
                    .foregroundStyle(palette.ink)
                    .accessibilityLabel("查找 App")
            }
            .padding(.horizontal, 9)
            .frame(width: 130, height: Self.controlHeight)
            .modifier(GuardGlassSurface(shape: Capsule(), interactive: true))
            if isDurationPage {
                Button(action: chooseDurationApplication) { toolbarButton("plus") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选择 App")
                    .help("选择 App")
            } else {
                Menu {
                    Button("加入已保护应用…") { model.chooseApplications(protected: true) }
                    Button("加入已排除应用…") { model.chooseApplications(protected: false) }
                } label: {
                    Label("选择 App", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 44, height: Self.controlHeight)
                .modifier(GuardGlassSurface(shape: Capsule(), interactive: true))
                .accessibilityLabel("选择 App")
                .help("选择 App")
            }
            Button {
                showsInspector.toggle()
            } label: {
                toolbarButton("sidebar.trailing", selected: showsInspector)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsInspector ? "收起检查器" : "显示检查器")
            .accessibilityAddTraits(showsInspector ? .isSelected : [])
            .help(showsInspector ? "收起检查器" : "显示检查器")
        }
        .controlSize(.small)
        .foregroundStyle(palette.ink)
    }

    private func toolbarIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 17, height: 17)
            .accessibilityHidden(true)
    }

    private func toolbarButton(_ symbol: String, selected: Bool = false) -> some View {
        toolbarIcon(symbol)
            .foregroundStyle(palette.ink)
            .frame(width: 36, height: Self.controlHeight)
            .modifier(GuardGlassSurface(shape: Capsule(), interactive: true))
            .overlay {
                Capsule().strokeBorder(selected ? palette.accent.opacity(0.8) : .clear)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .contentShape(Capsule())
    }

    private func applicationGroup(_ title: String, rows: [ApplicationActivity.Row], pending: Bool,
                                  duplicateNames: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 2)
            ForEach(rows) { row in rowView(row, pending: pending, duplicateNames: duplicateNames) }
        }
    }

    private func rowView(_ row: ApplicationActivity.Row, pending: Bool, duplicateNames: Set<String>) -> some View {
        let rule = model.explicitProtection(for: row.id)
        let selected = selectedID == row.id
        let emphasized = selected || highlightedID == row.id
        return HStack(spacing: 5) {
            Button {
                select(row.application)
            } label: {
                HStack(spacing: 6) {
                    ApplicationIdentityView(app: row.application, showsIdentifier: duplicateNames.contains(row.application.name))
                    Spacer(minLength: 3)
                    if !pending {
                        HStack(spacing: 8) {
                            ApplicationPresenceLabel(presence: row.presence, compact: usesCompactStatuses)
                                .frame(minWidth: usesCompactStatuses ? 14 : 72, alignment: .leading)
                            if isDurationPage, let duration = model.customDuration(for: row.id) {
                                Text(ProtectionModel.durationLabel(duration.duration))
                                    .font(.caption).foregroundStyle(palette.secondary).monospacedDigit().fixedSize()
                            } else if let rule {
                                ApplicationRuleBadge(isProtected: rule, compact: usesCompactStatuses)
                            }
                        }
                    }
                }
                .frame(minHeight: 29)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if pending && !isDurationPage {
                Menu("添加") {
                    Button("加入已保护应用") { model.setProtection(true, for: row.application); selectedID = row.id }
                    Button("加入已排除应用") { model.setProtection(false, for: row.application); selectedID = row.id }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("添加" + row.application.name)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(palette.ink)
        .background(emphasized ? palette.selection : (pending ? palette.panel : palette.card.opacity(0.62)),
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(emphasized ? palette.accent.opacity(0.74) : (pending ? palette.line : .clear),
                              style: StrokeStyle(lineWidth: highlightedID == row.id ? 2 : 1, dash: pending ? [4, 3] : []))
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("application-row-" + row.id)
        .contextMenu {
            Button("在检查器中查看") { select(row.application) }
            if !isDurationPage {
                if rule != true { Button("加入已保护应用") { model.setProtection(true, for: row.application) } }
                if rule != false { Button("加入已排除应用") { model.setProtection(false, for: row.application) } }
                if rule != nil { Button("恢复默认规则") { model.restoreDefault(for: row.id) } }
            }
        }
    }

    private func inspector(for row: ApplicationActivity.Row?, duplicateNames: Set<String>) -> some View {
        Group {
            if let row {
                ApplicationInspector(row: row, model: model, showsIdentifier: duplicateNames.contains(row.application.name)) { value in
                    // An inactive app stays selected after its custom duration is cleared.
                    if isDurationPage && value == nil { pickedApplication = row.application }
                    model.saveDuration(value, for: row.application)
                }
            } else {
                ContentUnavailableView("选择一个 App", systemImage: "sidebar.trailing")
            }
        }
        .frame(minWidth: 182, idealWidth: 215, maxWidth: 225, maxHeight: .infinity, alignment: .topLeading)
        .layoutPriority(1)
        .modifier(GuardGlassSurface(shape: RoundedRectangle(cornerRadius: 13)))
        .padding(.vertical, 10)
        .padding(.trailing, 10)
    }

    private func chooseDurationApplication() {
        invalidSelection = false
        model.chooseApplicationForDuration { record in
            guard let record else { invalidSelection = true; return }
            pickedApplication = record
            query = ""
            select(record)
        }
    }

    private func select(_ app: StoredApplication) {
        selectedID = app.id
        showsInspector = true
    }

    private func highlightLatestExit() async {
        highlightedID = nil
        guard !reduceMotion, let exit = activity.recent.first, Date.now.timeIntervalSince(exit.time) < 10,
              !activity.running.contains(where: { $0.id == exit.application.id }) else { return }
        highlightedID = exit.application.id
        do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
        withAnimation(.easeOut(duration: 0.15)) { highlightedID = nil }
    }
}

private struct ApplicationModePicker: View {
    @Binding var mode: ApplicationProtectionRules.Mode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @Namespace private var glass

    private var palette: GuardPalette { GuardPalette(scheme) }

    var body: some View {
        Group {
            if #available(macOS 26, *), !reduceTransparency {
                GlassEffectContainer(spacing: 2) { options }
            } else {
                options
            }
        }
        .padding(3)
        .frame(maxWidth: 260)
        .background(palette.card, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("名单模式")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: mode)
    }

    private var options: some View {
        HStack(spacing: 2) {
            option("默认保护", symbol: "shield.lefthalf.filled", value: .blacklist)
            option("仅保护所选", symbol: "checklist", value: .whitelist)
        }
    }

    private func option(_ title: String, symbol: String, value: ApplicationProtectionRules.Mode) -> some View {
        let selected = mode == value
        return Button {
            if !selected { mode = value }
        } label: {
            let label = Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? palette.ink : palette.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .contentShape(Capsule())
            if selected { selection(label) } else { label }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func selection<Content: View>(_ label: Content) -> some View {
        if #available(macOS 26, *), !reduceTransparency {
            label
                .glassEffect(.regular.tint(palette.accent.opacity(0.24)).interactive(!reduceMotion), in: Capsule())
                .glassEffectID("selected-mode", in: glass)
        } else {
            label.background(palette.selection, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(palette.accent.opacity(0.7))
                        .allowsHitTesting(false)
                }
        }
    }
}

private struct ApplicationInspector: View {
    let row: ApplicationActivity.Row
    let model: ProtectionModel
    let showsIdentifier: Bool
    let saveDuration: (Int?) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = GuardPalette(scheme)
        let rule = model.explicitProtection(for: row.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        identity.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        ApplicationPresenceLabel(presence: row.presence)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        identity
                        ApplicationPresenceLabel(presence: row.presence)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        heading("应用规则")
                        Spacer()
                        if !model.enabled {
                            Text("保护已暂停").font(.caption2).foregroundStyle(palette.secondary)
                        } else if rule == nil {
                            ApplicationRuleBadge(isProtected: model.isProtected(row.id))
                        }
                    }
                    ruleCard("跟随默认", value: nil, selected: rule == nil)
                    ruleCard("已保护", value: true, selected: rule == true)
                    ruleCard("已排除", value: false, selected: rule == false)
                }
                Divider()
                ApplicationHoldDurationEditor(globalDuration: model.holdDuration,
                    customTenths: model.customDuration(for: row.id)?.tenths, save: saveDuration)
                    .id(row.id)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
        }
        .foregroundStyle(palette.ink)
        .accessibilityLabel("应用检查器")
    }

    private var identity: some View {
        ApplicationIdentityView(app: row.application, showsIdentifier: showsIdentifier, iconSize: 28)
            .fontWeight(.semibold)
    }

    private func ruleCard(_ label: String, value: Bool?, selected: Bool) -> some View {
        GuardChoiceCard(selected: selected) {
            if let value { model.setProtection(value, for: row.application) }
            else { model.restoreDefault(for: row.id) }
        } content: {
            Label(label, systemImage: value.map(ApplicationRuleBadge.symbol) ?? "arrow.uturn.backward")
                .font(.caption)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(GuardPalette(scheme).secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ApplicationIdentityView: View {
    let app: StoredApplication
    let showsIdentifier: Bool
    var iconSize: CGFloat = 25
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: app.path.map { NSWorkspace.shared.icon(forFile: $0) } ??
                    NSWorkspace.shared.icon(for: .applicationBundle))
                .resizable().scaledToFit().frame(width: iconSize, height: iconSize).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).lineLimit(1).truncationMode(.middle)
                if showsIdentifier {
                    Text(app.id).font(.caption2).foregroundStyle(GuardPalette(scheme).secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .help(app.path.map { $0 + "\n" + app.id } ?? app.id)
    }
}

private struct ApplicationPresenceLabel: View {
    let presence: ApplicationPresence
    var compact = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let label = Label(presence.title, systemImage: symbol)
        Group {
            if compact { label.labelStyle(.iconOnly).help(presence.title) }
            else { label }
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(color)
        .fixedSize()
    }

    private var symbol: String {
        switch presence {
        case .recentlyExited: "rectangle.portrait.and.arrow.right"
        case .previousForeground: "clock.arrow.circlepath"
        case .running: "circle.fill"
        case .inactive: "circle"
        }
    }

    private var color: Color {
        let palette = GuardPalette(scheme)
        switch presence {
        case .recentlyExited: return palette.recent
        case .previousForeground: return palette.accent
        case .running: return palette.running
        case .inactive: return palette.secondary
        }
    }
}

private struct ApplicationRuleBadge: View {
    let isProtected: Bool
    var compact = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = GuardPalette(scheme)
        let title = isProtected ? "已保护" : "已排除"
        let label = Label(title, systemImage: Self.symbol(isProtected))
        Group {
            if compact { label.labelStyle(.iconOnly).help(title) }
            else { label }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(isProtected ? palette.accent : palette.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(isProtected ? palette.accent.opacity(0.10) : palette.ink.opacity(0.06), in: Capsule())
        .fixedSize()
    }

    static func symbol(_ isProtected: Bool) -> String {
        isProtected ? "checkmark.shield" : "shield.slash"
    }
}

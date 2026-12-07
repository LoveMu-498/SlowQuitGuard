import AppKit
import SwiftUI

struct ProtectionDiagnosticsView: View {
    let report: ProtectionDiagnosticReport
    var copy: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    @State private var copied = false

    var body: some View {
        DisclosureGroup {
            if let last = report.snapshot.lastShortcut {
                LabeledContent("时间", value: last.occurredAt.formatted(date: .omitted, time: .standard))
                if let name = last.applicationName { LabeledContent("应用", value: name) }
                Text(last.reason.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("保护启用后，按一次 ⌘Q 即可查看结果。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("复制诊断信息") { copy(report.text); copied = true }
                    .help("复制保护状态与处理原因，不包含应用名称或键入内容。")
                if copied { Text("已复制").font(.callout).foregroundStyle(.secondary) }
            }
        } label: {
            LabeledContent("最近一次 ⌘Q", value: report.snapshot.lastShortcut?.reason.title ?? "尚无记录")
                .help("仅保留最近一次结果，退出 SlowQuitGuard 后清除。")
        }
        .onChange(of: report.snapshot.lastShortcut) { copied = false }
    }
}

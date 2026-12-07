import QuitGuardCore
import SwiftUI

struct ApplicationHoldDurationEditor: View {
    let globalDuration: Double
    let customTenths: Int?
    let save: (Int?) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var dragTenths: Int?

    private var displayedDuration: Double {
        (dragTenths ?? customTenths).map { Double($0) / 10 } ?? globalDuration
    }

    var body: some View {
        let palette = GuardPalette(scheme)
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Text(ProtectionModel.durationLabel(displayedDuration))
                    .font(.callout.weight(.medium)).monospacedDigit()
            } label: {
                Text("按住时长").font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) { durationChoices }
                VStack(alignment: .leading, spacing: 5) { durationChoices }
            }
            if customTenths != nil {
                durationSlider
                    .accessibilityValue(ProtectionModel.durationLabel(displayedDuration))
            }
        }
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
    }

    @ViewBuilder private var durationSlider: some View {
        let value = Binding(get: { displayedDuration }, set: updateSlider)
        if #available(macOS 26, *) {
            Slider(value: value, in: HoldDuration.range, step: HoldDuration.step,
                   neutralValue: globalDuration, label: { Text("自定义按住时长") },
                   onEditingChanged: finishSlider)
                .labelsHidden()
        } else {
            Slider(value: value, in: HoldDuration.range, step: HoldDuration.step, onEditingChanged: finishSlider)
                .accessibilityLabel("自定义按住时长")
        }
    }

    @ViewBuilder private var durationChoices: some View {
        GuardChoiceCard(selected: customTenths == nil, action: { save(nil) }) {
            Text("跟随全局").font(.caption).fixedSize()
        }
        GuardChoiceCard(selected: customTenths != nil, action: {
            if customTenths == nil { save(Int((globalDuration * 10).rounded())) }
        }) {
            Text("自定义").font(.caption).fixedSize()
        }
    }

    private func updateSlider(_ value: Double) {
        let tenths = Int((value * 10).rounded())
        if dragTenths == nil { save(tenths) }
        else { dragTenths = tenths }
    }

    private func finishSlider(_ editing: Bool) {
        if editing {
            dragTenths = customTenths
        } else if let draft = dragTenths {
            dragTenths = nil
            save(draft)
        }
    }
}

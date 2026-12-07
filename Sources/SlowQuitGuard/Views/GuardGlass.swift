import AppKit
import SwiftUI

struct GuardGlassSurface<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    var interactive = false
    var reduceTransparencyOverride: Bool? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparencyOverride ?? reduceTransparency {
            content.background(GuardPalette(colorScheme).panel, in: shape)
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular.interactive(interactive && !reduceMotion), in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.27 : 0.82), .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

struct GuardPalette {
    let dark: Bool

    init(_ scheme: ColorScheme) { dark = scheme == .dark }

    var backdrop: Color { dark ? Color(red: 0.12, green: 0.125, blue: 0.14) : Color(red: 0.91, green: 0.90, blue: 0.88) }
    var panel: Color { dark ? Color(red: 0.15, green: 0.155, blue: 0.17) : Color(red: 0.976, green: 0.970, blue: 0.958) }
    var card: Color { dark ? Color(red: 0.185, green: 0.19, blue: 0.205) : Color(red: 0.945, green: 0.940, blue: 0.928) }
    var accent: Color { dark ? Color(red: 0.68, green: 0.76, blue: 0.92) : Color(red: 0.23, green: 0.34, blue: 0.55) }
    var ink: Color { dark ? Color(red: 0.94, green: 0.94, blue: 0.95) : Color(red: 0.14, green: 0.145, blue: 0.17) }
    var secondary: Color { dark ? Color(red: 0.71, green: 0.72, blue: 0.76) : Color(red: 0.34, green: 0.35, blue: 0.39) }
    var selection: Color { dark ? Color(red: 0.235, green: 0.27, blue: 0.35) : Color(red: 0.87, green: 0.897, blue: 0.951) }
    var line: Color { dark ? Color(red: 0.28, green: 0.285, blue: 0.32) : Color(red: 0.82, green: 0.81, blue: 0.80) }
    var recent: Color { dark ? Color(red: 0.86, green: 0.75, blue: 0.56) : Color(red: 0.48, green: 0.34, blue: 0.20) }
    var running: Color { dark ? Color(red: 0.63, green: 0.80, blue: 0.71) : Color(red: 0.22, green: 0.38, blue: 0.32) }
}

struct GuardBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let palette = GuardPalette(scheme)
        ZStack {
            palette.backdrop
            if !reduceTransparency {
                LinearGradient(colors: [.white.opacity(palette.dark ? 0.09 : 0.36), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct GuardChoiceCard<Content: View>: View {
    let selected: Bool
    var onGlass = false
    var pointerFeedback = false
    var cornerRadius: CGFloat = 9
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        let palette = GuardPalette(scheme)
        let button = Button(action: action) {
            content()
                .fontWeight(selected ? .semibold : .medium)
                .foregroundStyle(selected ? palette.ink : palette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(selected ? palette.selection : (onGlass ? .clear : palette.card),
                            in: shape)
                .overlay {
                    shape
                        .strokeBorder(selected ? palette.accent.opacity(contrast == .increased ? 1 : 0.68)
                                               : (onGlass ? .clear : palette.line.opacity(0.72)),
                                      lineWidth: selected && contrast == .increased ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .contentShape(shape)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        if pointerFeedback { button.buttonStyle(GuardPointerButtonStyle(shape: shape)) }
        else { button.buttonStyle(.plain) }
    }
}

struct GuardPointerButtonStyle<Outline: InsettableShape>: ButtonStyle {
    let shape: Outline

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, shape: shape)
    }

    private struct Surface: View {
        let configuration: Configuration
        let shape: Outline
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovered = false

        var body: some View {
            let palette = GuardPalette(scheme)
            let pressed = enabled && configuration.isPressed
            let highlighted = enabled && (hovered || pressed)
            return configuration.label
                .contentShape(shape)
                .overlay {
                    shape.fill(palette.accent.opacity(pressed ? 0.22 : (highlighted ? 0.13 : 0)))
                        .allowsHitTesting(false)
                }
                .overlay {
                    shape.strokeBorder(palette.accent.opacity(highlighted ? 0.48 : 0))
                        .allowsHitTesting(false)
                }
                .onHover { hovered = $0 }
                .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.45)
                .animation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.15), value: hovered)
                .animation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 0.15), value: pressed)
        }
    }
}

struct GuardGlassAction: ViewModifier {
    var prominent = false

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            if prominent { content.buttonStyle(.glassProminent) }
            else { content.buttonStyle(.glass) }
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

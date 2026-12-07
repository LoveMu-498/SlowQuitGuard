import AppKit
import QuartzCore
import QuitGuardCore
import SwiftUI

enum HoldProgressShape: Equatable {
    case circle
    case perimeter

    var lineWidth: CGFloat { 6 }

    func path(in bounds: CGRect) -> CGPath {
        let path = CGMutablePath()
        if self == .circle {
            path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY),
                radius: (min(bounds.width, bounds.height) - lineWidth) / 2,
                startAngle: -.pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
        } else {
            let inset = lineWidth / 2 + 1
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let radius = max(0, min(HoldOverlayLayout.cornerRadius - inset,
                                    min(rect.width, rect.height) / 2))
            // The view is flipped, so the path advances clockwise from the top center.
            let topRight = CGPoint(x: rect.maxX, y: rect.minY)
            let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
            let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)
            let topLeft = CGPoint(x: rect.minX, y: rect.minY)
            let start = CGPoint(x: rect.midX, y: rect.minY)
            path.move(to: start)
            path.addArc(tangent1End: topRight, tangent2End: bottomRight, radius: radius)
            path.addArc(tangent1End: bottomRight, tangent2End: bottomLeft, radius: radius)
            path.addArc(tangent1End: bottomLeft, tangent2End: topLeft, radius: radius)
            path.addArc(tangent1End: topLeft, tangent2End: start, radius: radius)
            path.closeSubpath()
        }
        return path
    }
}

struct HoldProgressRing: NSViewRepresentable {
    let session: HoldSession?
    let phase: HoldOverlayPhase
    let stoppedAt: Double?
    var shape: HoldProgressShape = .circle
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> HoldRingTrack { HoldRingTrack(frame: .zero, shape: shape) }
    func updateNSView(_ view: HoldRingTrack, context: Context) {
        view.configure(session: session, phase: phase, stoppedAt: stoppedAt, increasedContrast: contrast == .increased)
    }
}

@MainActor
final class HoldRingTrack: NSView {
    private let track = CAShapeLayer()
    private let fill = CAShapeLayer()
    private var session: HoldSession?
    private var phase: HoldOverlayPhase = .holding
    private var stoppedAt: Double?
    private var lastSize = CGSize.zero
    private var increasedContrast = false
    let progressShape: HoldProgressShape

    override var isFlipped: Bool { true }

    init(frame: NSRect, shape: HoldProgressShape) {
        progressShape = shape
        super.init(frame: frame)
        wantsLayer = true
        for shape in [track, fill] {
            shape.fillColor = NSColor.clear.cgColor
            shape.lineWidth = progressShape.lineWidth
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("长按退出进度")
    }

    required init?(coder: NSCoder) { return nil }

    override convenience init(frame: NSRect) {
        self.init(frame: frame, shape: .circle)
    }

    func configure(session: HoldSession?, phase: HoldOverlayPhase, stoppedAt: Double? = nil, increasedContrast: Bool = false) {
        let progressChanged = session != self.session || phase != self.phase || stoppedAt != self.stoppedAt
        let contrastChanged = self.increasedContrast != increasedContrast
        self.increasedContrast = increasedContrast
        if contrastChanged, !progressChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateColors()
            CATransaction.commit()
        }
        if progressChanged {
            self.session = session
            self.phase = phase
            self.stoppedAt = stoppedAt
            animateFromCurrentTime()
        }
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        animateFromCurrentTime()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateColors()
        CATransaction.commit()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let trackOpacity: CGFloat = progressShape == .perimeter
                ? (increasedContrast ? 0.46 : 0.30)
                : (increasedContrast ? 0.38 : 0.14)
            track.strokeColor = NSColor.labelColor.withAlphaComponent(trackOpacity).cgColor
            let color: NSColor = switch (phase, session?.durationRelation) {
            case (.completed, _): .systemGreen
            case (.failed, _), (.holding, .shorter): .systemOrange
            case (.holding, .longer): .systemTeal
            default:
                NSColor(GuardPalette(effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                                    ? .dark : .light).accent)
            }
            fill.strokeColor = color.cgColor
        }
    }

    override func accessibilityValue() -> Any? {
        NSNumber(value: phase == .completed ? 1 : session?.progress(at: stoppedAt ?? Self.now) ?? 0)
    }
    override func accessibilityMinValue() -> Any? { NSNumber(value: 0) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: 1) }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 1
        track.contentsScale = scale
        fill.contentsScale = scale
    }

    var displayedProgress: Double { Double((fill.presentation() ?? fill).strokeEnd) }
    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    private func animateFromCurrentTime() {
        let lineWidth = progressShape.lineWidth
        guard bounds.width > lineWidth, bounds.height > lineWidth else { return }
        let now = Self.now
        let progress = phase == .completed ? 1 : session?.progress(at: stoppedAt ?? now) ?? 0
        let remaining = phase == .holding ? session?.remaining(at: now) ?? 0 : 0
        let path = progressShape.path(in: bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateColors()
        for shape in [track, fill] { shape.frame = bounds; shape.path = path }
        fill.removeAnimation(forKey: "holdProgress")
        fill.strokeEnd = remaining > 0 ? 1 : progress
        if remaining > 0 {
            let animation = CABasicAnimation(keyPath: "strokeEnd")
            animation.fromValue = progress
            animation.toValue = 1
            animation.duration = remaining
            animation.beginTime = fill.convertTime(CACurrentMediaTime(), from: nil)
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            fill.add(animation, forKey: "holdProgress")
        }
        CATransaction.commit()
    }

}

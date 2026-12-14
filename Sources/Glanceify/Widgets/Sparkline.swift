import SwiftUI
import AppKit
import QuartzCore

/// Line chart that scrolls continuously between samples. Each new sample rebuilds the path once;
/// the movement in between is a Core Animation translation, so it stays smooth at the display's
/// refresh rate without sampling more often and without per-frame work in the app.
final class SparklineView: NSView {
    private let scroller = CALayer()
    private let line = CAShapeLayer()
    private let fill = CAShapeLayer()
    private var values: [Double] = []
    private var fixedMax: Double?
    private var floorValue = 1.0
    private var interval = 1.0
    private var animated = true
    private var scaleMax = 0.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        line.fillColor = nil
        line.lineWidth = 2
        line.lineJoin = .round
        line.lineCap = .round
        fill.strokeColor = nil
        scroller.addSublayer(fill)
        scroller.addSublayer(line)
        layer?.addSublayer(scroller)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Called by the series on every sample, outside SwiftUI.
    func seriesDidChange(_ values: [Double]) {
        self.values = values
        rebuild(restartScroll: true)
    }

    func configure(fixedMax: Double?, floor: Double, interval: Double, color: RGBA, animated: Bool) {
        let scrollChanged = animated != self.animated || interval != self.interval
        self.fixedMax = fixedMax
        self.floorValue = floor
        self.interval = interval
        self.animated = animated
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.strokeColor = color.cgColor
        fill.fillColor = color.opacity(0.16).cgColor
        CATransaction.commit()
        rebuild(restartScroll: scrollChanged)
    }

    override func layout() {
        super.layout()
        rebuild(restartScroll: false)
    }

    private func rebuild(restartScroll: Bool) {
        let size = bounds.size
        guard size.width > 4, size.height > 4 else { return }
        let slots = MetricSeries.capacity - 1
        let step = size.width / CGFloat(slots - 1)
        let peak = values.max() ?? 0
        if let fixedMax {
            scaleMax = fixedMax
        } else {
            // Ease the scale down slowly so a spike does not make the whole chart jump twice.
            scaleMax = max(max(peak, floorValue) * 1.15, scaleMax * 0.985)
        }
        let inset: CGFloat = 2
        let usable = max(1, size.height - inset * 2)
        // The newest sample sits one step beyond the right edge and scrolls into view.
        let offset = animated ? step : 0
        var points: [CGPoint] = []
        points.reserveCapacity(values.count)
        for (index, value) in values.enumerated() {
            let x = size.width + offset - CGFloat(values.count - 1 - index) * step
            let y = inset + CGFloat(min(max(value / max(scaleMax, 0.0001), 0), 1)) * usable
            points.append(CGPoint(x: x, y: y))
        }
        let linePath = CGMutablePath()
        let fillPath = CGMutablePath()
        if let first = points.first, let last = points.last, points.count > 1 {
            linePath.move(to: first)
            for point in points.dropFirst() { linePath.addLine(to: point) }
            fillPath.addPath(linePath)
            fillPath.addLine(to: CGPoint(x: last.x, y: 0))
            fillPath.addLine(to: CGPoint(x: first.x, y: 0))
            fillPath.closeSubpath()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scroller.frame = bounds
        line.frame = bounds
        fill.frame = bounds
        line.path = linePath
        fill.path = fillPath
        CATransaction.commit()

        guard restartScroll else { return }
        scroller.removeAnimation(forKey: "scroll")
        guard animated, values.count >= 2 else { return }
        let scroll = CABasicAnimation(keyPath: "transform.translation.x")
        scroll.fromValue = 0
        scroll.toValue = -step
        scroll.duration = interval
        scroll.timingFunction = CAMediaTimingFunction(name: .linear)
        scroll.fillMode = .forwards
        scroll.isRemovedOnCompletion = false
        // A chart moves a few points per second; a low frame rate looks the same and spares
        // the compositor, which has to re-blur the glass on every frame it draws.
        let cap = Float(min(AppState.shared.motionFPS, AppState.shared.ecoMode ? 8 : 15))
        scroll.preferredFrameRateRange = CAFrameRateRange(minimum: max(5, cap * 0.5), maximum: cap, preferred: cap)
        scroller.add(scroll, forKey: "scroll")
    }
}

struct Sparkline: NSViewRepresentable {
    let series: MetricSeries
    /// Upper bound of the scale; nil scales to the data.
    var fixedMax: Double?
    /// Smallest full-scale value when auto-scaling, so noise does not fill the chart.
    var floor: Double = 1
    var interval: Double
    var color: RGBA
    var animated: Bool

    func makeNSView(context: Context) -> SparklineView {
        let view = SparklineView()
        view.configure(fixedMax: fixedMax, floor: floor, interval: interval, color: color, animated: animated)
        series.attach(view)
        return view
    }

    func updateNSView(_ view: SparklineView, context: Context) {
        view.configure(fixedMax: fixedMax, floor: floor, interval: interval, color: color, animated: animated)
    }
}

import AppKit
import SwiftUI
import QuartzCore

/// Per-slot values the SwiftUI content reads.
@Observable
final class SlotContext {
    var variant: String?
    var insetTop: CGFloat = 0
    var insetLeft: CGFloat = 0
    var insetRight: CGFloat = 0
    var polygon: [CGPoint] = []
}

/// Hosts one widget on a card of system Liquid Glass (`NSGlassEffectView`). Template changes are
/// animated entirely in Core Animation: the view gets its final frame once (a single layout
/// pass) and the layer's position, clip size, outline, glass and content scale spring from what
/// is currently on screen. Nothing is laid out per frame.
final class WidgetHostView: NSView {
    static let clockMorphNotification = Notification.Name("gfy.clockGlassMorph")
    private static weak var currentHoveredHost: WidgetHostView?

    let kind: WidgetKind
    let slot = SlotContext()
    private let hosting: NSHostingView<AnyView>
    private let maskLayer = CAShapeLayer()
    private let outlineLayer = CAShapeLayer()
    /// The card itself: the system's glass, tinted just enough to keep text readable.
    private let glass = TunableGlassView()
    private var appliedTint: RGBA?
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var area: ResolvedArea?
    private var unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    nonisolated(unsafe) private var clickMonitor: Any?
    nonisolated(unsafe) private var morphObserver: NSObjectProtocol?
    private var recentClicks: [(time: TimeInterval, point: CGPoint)] = []
    private var lastTripleClickAt: TimeInterval = 0
    private var pendingSingleClockClick: DispatchWorkItem?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(kind: WidgetKind) {
        self.kind = kind
        hosting = NSHostingView(rootView: AnyView(WidgetContent(kind: kind, slot: slot).ignoresSafeArea()))
        super.init(frame: .zero)
        wantsLayer = true
        hosting.sizingOptions = []
        hosting.autoresizingMask = []
        glass.cornerRadius = 0
        addSubview(glass)
        addSubview(hosting)

        outlineLayer.fillColor = nil
        outlineLayer.lineWidth = 1
        outlineLayer.zPosition = 10
        layer?.addSublayer(outlineLayer)
        maskLayer.fillColor = NSColor.black.cgColor
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        applyStyle()

        if kind == .clock {
            morphObserver = NotificationCenter.default.addObserver(
                forName: Self.clockMorphNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.animateGlassMorph() }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let morphObserver { NotificationCenter.default.removeObserver(morphObserver) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            setHovered(false)
        }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        guard kind == .clock, window != nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  !self.isHiddenOrHasHiddenAncestor, !DetailOverlayStore.shared.isOpen else {
                return event
            }
            let local = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(local) else { return event }
            self.recordClockClick(at: local, timestamp: event.timestamp)
            return event
        }
    }

    private func recordClockClick(at point: CGPoint, timestamp: TimeInterval) {
        if let last = recentClicks.last,
           timestamp - last.time <= 0.85,
           hypot(point.x - last.point.x, point.y - last.point.y) <= 22 {
            recentClicks.append((timestamp, point))
        } else {
            recentClicks = [(timestamp, point)]
        }

        guard recentClicks.count >= 3 else { return }
        recentClicks.removeAll()
        guard timestamp - lastTripleClickAt > 0.45 else { return }
        lastTripleClickAt = timestamp
        AIAgentStore.shared.handleClockTripleClick()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func applyStyle() {
        let state = AppState.shared
        glass.configure(state.config.appearance.glass)
        updateTint()
        outlineLayer.strokeColor = (isHovered ? state.palette.accent.opacity(0.55) : state.palette.line).cgColor
        outlineLayer.lineWidth = 1.0
        if let area { setPaths(for: area) }
    }

    /// Dark tint on the glass; its strength is what guarantees text contrast over bright areas
    /// of the wallpaper (and follows the "card opacity" setting).
    private func updateTint() {
        let state = AppState.shared
        let appearance = state.config.appearance
        let opacity = state.palette.veilOpacity(for: unitRect, minimum: appearance.cardOpacity, glass: appearance.glass)
        let tint = state.palette.surface.opacity(opacity)
        // Setting the tint makes AppKit rebuild the glass; skip it when nothing changed.
        guard tint != appliedTint else { return }
        appliedTint = tint
        glass.tintColor = NSColor(cgColor: tint.cgColor)
    }

    private func path(for area: ResolvedArea) -> CGPath {
        Polygon.roundedPath(area.polygon, radius: CGFloat(AppState.shared.config.appearance.cornerRadius))
    }

    private func setPaths(for area: ResolvedArea) {
        let radius = CGFloat(AppState.shared.config.appearance.cornerRadius)
        let path = path(for: area)
        maskLayer.path = path
        outlineLayer.path = path
        if area.polygon.count == 4 {
            layer?.mask = nil
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
        } else {
            layer?.cornerRadius = 0
            layer?.mask = maskLayer
        }
    }

    /// Moves the widget to `newArea`. `delay` staggers widgets; nil `spring` means no travel.
    func place(_ newArea: ResolvedArea, spring: SpringSpec?, delay: Double) {
        guard let layer else { return }
        let hostingLayer = hosting.layer
        let fromPosition = layer.presentation()?.position ?? layer.position
        let fromBounds = layer.presentation()?.bounds ?? layer.bounds
        let fromPath = maskLayer.presentation()?.path ?? maskLayer.path
        let wasPlaced = area != nil

        if let container = superview?.bounds, container.width > 0, container.height > 0 {
            unitRect = CGRect(
                x: newArea.frame.minX / container.width, y: newArea.frame.minY / container.height,
                width: newArea.frame.width / container.width, height: newArea.frame.height / container.height
            )
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        frame = newArea.frame
        hosting.frame = bounds
        glass.frame = bounds
        for sublayer in [maskLayer, outlineLayer] {
            sublayer.frame = bounds
        }
        setPaths(for: newArea)
        updateTint()
        CATransaction.commit()

        slot.variant = newArea.variant
        slot.insetTop = newArea.insetTop
        slot.insetLeft = newArea.insetLeft
        slot.insetRight = newArea.insetRight
        slot.polygon = newArea.polygon
        area = newArea

        guard wasPlaced, let spring, fromBounds.width > 1, fromBounds.height > 1 else { return }
        let toPath = maskLayer.path
        let toBounds = NSValue(rect: layer.bounds)
        layer.add(Motion.caSpring("position", from: NSValue(point: fromPosition), to: NSValue(point: layer.position), spec: spring, delay: delay), forKey: "travel.position")
        layer.add(Motion.caSpring("bounds", from: NSValue(rect: fromBounds), to: toBounds, spec: spring, delay: delay), forKey: "travel.bounds")
        for shaped in [maskLayer, outlineLayer] {
            shaped.add(Motion.caSpring("path", from: fromPath, to: toPath, spec: spring, delay: delay), forKey: "travel.path")
        }
        // The glass keeps filling the card while the card is in flight.
        if let glassLayer = glass.layer {
            glassLayer.add(Motion.caSpring("bounds", from: NSValue(rect: fromBounds), to: toBounds, spec: spring, delay: delay), forKey: "travel.bounds")
            glassLayer.add(Motion.caSpring("position", from: NSValue(point: CGPoint(x: fromBounds.midX, y: fromBounds.midY)), to: NSValue(point: glassLayer.position), spec: spring, delay: delay), forKey: "travel.position")
        }
        // Content is already laid out for the new size; it scales uniformly from the size that
        // fitted the old frame, so text never stretches.
        let scale = min(fromBounds.width / max(bounds.width, 1), fromBounds.height / max(bounds.height, 1))
        if abs(scale - 1) > 0.01, let hostingLayer {
            let from = min(max(scale, 0.4), 2.5)
            hostingLayer.add(Motion.caSpring("transform.scale", from: from, to: 1, spec: spring, delay: delay), forKey: "travel.scale")
        }
    }

    // MARK: Hover & Clock Liquid Glass Morph

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    private func centered3DTransform(scale: CGFloat, rotateY: CGFloat, rotateX: CGFloat) -> CATransform3D {
        let cx = bounds.width * 0.5
        let cy = bounds.height * 0.5
        var t = CATransform3DMakeTranslation(cx, cy, 0)
        t.m34 = -1.0 / 900.0
        t = CATransform3DRotate(t, rotateY, 0, 1, 0)
        t = CATransform3DRotate(t, rotateX, 1, 0, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    func animateGlassMorph() {
        guard let layer else { return }
        let state = AppState.shared
        guard !state.reducedMotion else { return }

        let restTransform = CATransform3DIdentity
        let kf = CAKeyframeAnimation(keyPath: "transform")
        kf.values = [
            NSValue(caTransform3D: restTransform),
            NSValue(caTransform3D: centered3DTransform(scale: 1.035, rotateY: 0.14, rotateX: -0.04)),
            NSValue(caTransform3D: centered3DTransform(scale: 0.992, rotateY: -0.04, rotateX: 0.015)),
            NSValue(caTransform3D: restTransform),
        ]
        kf.keyTimes = [0, 0.28, 0.64, 1]
        kf.timingFunctions = [
            Motion.timing(Motion.easeOut),
            Motion.timing(Motion.easeInOut),
            Motion.timing(Motion.easeInOut),
        ]
        kf.duration = 0.62
        layer.add(kf, forKey: "clock.glassMorph")

        let pulseWidth = CAKeyframeAnimation(keyPath: "lineWidth")
        pulseWidth.values = [1.0, 2.6, 1.0]
        pulseWidth.keyTimes = [0, 0.32, 1]
        pulseWidth.duration = 0.62
        outlineLayer.add(pulseWidth, forKey: "clock.outlineWidth")

        let pulseColor = CAKeyframeAnimation(keyPath: "strokeColor")
        pulseColor.values = [
            state.palette.line.cgColor,
            state.palette.accent.opacity(0.9).cgColor,
            state.palette.line.cgColor,
        ]
        pulseColor.keyTimes = [0, 0.32, 1]
        pulseColor.duration = 0.62
        outlineLayer.add(pulseColor, forKey: "clock.outlineColor")
    }

    private func setHovered(_ hovered: Bool) {
        if hovered {
            if Self.currentHoveredHost !== self {
                Self.currentHoveredHost?.setHovered(false)
                Self.currentHoveredHost = self
            }
        } else if Self.currentHoveredHost === self {
            Self.currentHoveredHost = nil
        }
        guard isHovered != hovered else { return }
        isHovered = hovered
        let state = AppState.shared
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outlineLayer.strokeColor = (hovered ? state.palette.accent.opacity(0.55) : state.palette.line).cgColor
        CATransaction.commit()
    }

    /// Cross-fade used instead of travel when motion is reduced.
    func fadeIn(duration: Double = Motion.micro, delay: Double = 0) {
        layer?.add(Motion.caBasic("opacity", from: 0, to: 1, duration: duration, curve: BezierSpec(x1: 0, y1: 0, x2: 1, y2: 1), delay: delay), forKey: "fade")
    }

    /// Standard entrance: fade plus 8 pt upwards.
    func enter(delay: Double, distance: CGFloat) {
        guard let layer else { return }
        layer.add(Motion.caBasic("opacity", from: 0, to: 1, duration: Motion.entrance, delay: delay), forKey: "enter.opacity")
        if distance > 0 {
            layer.add(Motion.caBasic("transform.translation.y", from: distance, to: 0, duration: Motion.entrance, delay: delay), forKey: "enter.rise")
        }
    }

    /// Standard exit, then removal.
    func exit(distance: CGFloat) {
        guard let layer else {
            removeFromSuperview()
            return
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        }
        layer.add(Motion.caBasic("opacity", from: layer.presentation()?.opacity ?? 1, to: 0, duration: Motion.short, curve: Motion.easeInOut), forKey: "exit.opacity")
        if distance > 0 {
            layer.add(Motion.caBasic("transform.translation.y", from: 0, to: distance, duration: Motion.short, curve: Motion.easeInOut), forKey: "exit.sink")
        }
        layer.opacity = 0
        CATransaction.commit()
    }
}

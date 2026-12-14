import AppKit
import QuartzCore

/// System Liquid Glass (`NSGlassEffectView`) whose look follows `AppConfig.Appearance.Glass`.
///
/// The glass is drawn by the WindowServer with the same `glassBackground` backdrop filter it
/// uses for the Dock and menus. Its inputs (refraction, blur, saturation, rim reflection,
/// dispersion…) are plain numbers on that filter, so tuning them means writing a handful of
/// values once; nothing runs per frame and nothing is drawn by this process.
///
/// AppKit rebuilds the filter with the material's defaults whenever the glass changes size,
/// tint, shape or appearance. Those are exactly the moments this view hears about (layout,
/// tint, frame, appearance, window), so the values are written again only then, plus one
/// check shortly after in case AppKit rebuilt late. While the dashboard sits still, this
/// class does nothing at all.
final class TunableGlassView: NSGlassEffectView {
    private var settings = AppConfig.Appearance.Glass()
    private var configured = false
    private var retunePending = false
    private var retryCount = 0
    private var verifyWork: DispatchWorkItem?

    /// Applies new settings. Cheap when nothing changed.
    func configure(_ glass: AppConfig.Appearance.Glass) {
        guard !configured || glass != settings else { return }
        let materialChanged = !configured || glass.material != settings.material
        settings = glass
        configured = true
        if materialChanged { GlassTuner.applyMaterial(glass.material, to: self) }
        scheduleRetune()
    }

    override var tintColor: NSColor? {
        didSet { scheduleRetune() }
    }

    override var cornerRadius: CGFloat {
        didSet { scheduleRetune() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { scheduleRetune() }
    }

    override func layout() {
        super.layout()
        scheduleRetune()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { scheduleRetune() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        scheduleRetune()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        scheduleRetune()
    }

    /// Coalesces every trigger of one run-loop turn into a single write, made after AppKit has
    /// rebuilt the glass for that turn.
    func scheduleRetune() {
        guard configured, !retunePending else { return }
        retunePending = true
        DispatchQueue.main.async { [weak self] in
            self?.retuneNow()
        }
    }

    private func retuneNow() {
        retunePending = false
        guard window != nil, let root = layer else { return }
        if GlassTuner.apply(settings, under: root) {
            retryCount = 0
            scheduleVerify()
        } else if retryCount < 5 {
            // The glass builds its layers lazily; try again once it has.
            retryCount += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(retryCount)) { [weak self] in
                self?.scheduleRetune()
            }
        }
    }

    /// One look a moment later: if AppKit rebuilt the filter after our write, write again.
    private func scheduleVerify() {
        verifyWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let root = self.layer, self.window != nil else { return }
            if !GlassTuner.isApplied(self.settings, under: root) {
                _ = GlassTuner.apply(self.settings, under: root)
            }
        }
        verifyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
}

/// Reads and writes the inputs of the system glass filter.
enum GlassTuner {
    private static let filterName = "glassBackground"
    private static let baseKey = "gfy.glass.base"
    private static let writtenKey = "gfy.glass.written"

    /// Numeric inputs scaled from the material's own value.
    private static let scaledInputs: [(input: String, factor: KeyPath<AppConfig.Appearance.Glass, Double>)] = [
        ("inputInnerRefractionAmount", \.refraction),
        ("inputInnerRefractionHeight", \.refractionDepth),
        ("inputBlurRadius", \.blur),
        ("inputFaceColorMatrixSaturation", \.saturation),
        ("inputFaceColorMatrixWhite", \.brightness),
        ("inputKeyFillHighlightAmount", \.reflection),
        ("inputKeyFillHighlightHeight", \.reflectionWidth),
    ]

    /// Private material ids of `NSGlassEffectView` (`_variant`), as the system uses them.
    private static let variantIDs: [String: Int] = [
        "regular": 0, "clear": 1, "dock": 2, "widgets": 4, "controlCenter": 8,
        "notifications": 9, "sidebar": 16, "control": 19,
    ]

    private static let supportsVariant = NSGlassEffectView.instancesRespond(to: NSSelectorFromString("set_variant:"))

    static func applyMaterial(_ material: String, to view: NSGlassEffectView) {
        let style: NSGlassEffectView.Style = material == "clear" ? .clear : .regular
        if view.style != style { view.style = style }
        guard supportsVariant, let id = variantIDs[material] else { return }
        if (view.value(forKey: "_variant") as? Int) != id {
            view.setValue(id, forKey: "_variant")
        }
    }

    /// Writes `glass` into every glass filter below `root`. False while none exists yet.
    @discardableResult
    static func apply(_ glass: AppConfig.Appearance.Glass, under root: CALayer) -> Bool {
        let layers = glassLayers(under: root)
        guard !layers.isEmpty else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layers { write(glass, to: layer) }
        CATransaction.commit()
        return true
    }

    /// Whether every glass filter below `root` still holds what `apply` wrote.
    static func isApplied(_ glass: AppConfig.Appearance.Glass, under root: CALayer) -> Bool {
        let layers = glassLayers(under: root)
        guard !layers.isEmpty else { return false }
        return layers.allSatisfy { layer in
            guard let written = layer.value(forKey: writtenKey) as? [String: Double] else { return false }
            return matches(written, layer)
        }
    }

    private static func write(_ glass: AppConfig.Appearance.Glass, to layer: CALayer) {
        // The base is what the material asked for. It is re-read whenever the filter no longer
        // holds our last write, which is how a rebuild (new size, material, tint) shows up.
        let written = layer.value(forKey: writtenKey) as? [String: Double]
        var base = layer.value(forKey: baseKey) as? [String: Double]
        if base == nil || written == nil || !matches(written ?? [:], layer) {
            var fresh: [String: Double] = [:]
            for entry in scaledInputs {
                if let value = number(entry.input, in: layer) { fresh[entry.input] = value }
            }
            base = fresh
            layer.setValue(fresh, forKey: baseKey)
        }
        guard let base else { return }

        var values: [String: Double] = [:]
        for entry in scaledInputs {
            guard let value = base[entry.input] else { continue }
            values[entry.input] = value * glass[keyPath: entry.factor]
        }
        values["inputKeyFillHighlightAngle"] = glass.lightAngle * .pi / 180
        if glass.dispersion > 0 || number("inputAberrationAmount", in: layer) != nil {
            values["inputAberrationAmount"] = glass.dispersion
            values["inputAberrationHeight"] = values["inputInnerRefractionHeight"] ?? 20
        }
        for (input, value) in values {
            layer.setValue(value, forKeyPath: "filters.\(filterName).\(input)")
        }
        layer.setValue(values, forKey: writtenKey)
    }

    private static func matches(_ written: [String: Double], _ layer: CALayer) -> Bool {
        for (input, value) in written {
            guard let current = number(input, in: layer), abs(current - value) < 1e-4 else { return false }
        }
        return true
    }

    private static func number(_ input: String, in layer: CALayer) -> Double? {
        (layer.value(forKeyPath: "filters.\(filterName).\(input)") as? NSNumber)?.doubleValue
    }

    private static func glassLayers(under root: CALayer) -> [CALayer] {
        var found: [CALayer] = []
        var stack = [root]
        while let layer = stack.popLast() {
            if let filters = layer.filters, filters.contains(where: { ($0 as AnyObject).value(forKey: "name") as? String == filterName }) {
                found.append(layer)
            }
            if let sublayers = layer.sublayers { stack.append(contentsOf: sublayers) }
        }
        return found
    }
}

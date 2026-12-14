import SwiftUI
import AppKit
import QuartzCore

/// Shared responsive sizing helpers so narrow or short cards never overflow horizontally or vertically.
nonisolated enum WidgetLayout {
    static func adaptiveRowFont(
        in size: CGSize,
        scale: CGFloat,
        heightFactor: CGFloat = 0.072,
        widthFactor: CGFloat = 0.064,
        minSize: CGFloat = 10.5,
        maxSize: CGFloat = 16.0
    ) -> CGFloat {
        let base = min(max(min(size.height * heightFactor, size.width * widthFactor), minSize), maxSize)
        return base * scale
    }

    /// Row font sized to what there is to show: few rows get large, comfortable text; many
    /// rows shrink down to `minSize`, after which callers show fewer rows. `lineFactor` is a
    /// row's height in multiples of the font size; `reserved` is the same for header/footer.
    static func fittedRowFont(
        in size: CGSize,
        scale: CGFloat,
        rows: Int,
        lineFactor: CGFloat,
        reserved: CGFloat = 1.4,
        widthFactor: CGFloat = 0.05,
        minSize: CGFloat = 10.5,
        maxSize: CGFloat = 15.5
    ) -> CGFloat {
        let count = CGFloat(max(rows, 1))
        let byHeight = size.height / ((count * lineFactor + reserved) * max(scale, 0.1))
        let byWidth = size.width * widthFactor
        return min(max(min(byHeight, byWidth), minSize), maxSize) * scale
    }

    static func framePadding(for size: CGSize) -> (horizontal: CGFloat, vertical: CGFloat) {
        let h = max(9, min(size.width * 0.055, 16))
        let v = max(9, min(min(size.width, size.height) * 0.06, 16))
        return (h, v)
    }
}

/// Small caps label in Geist Mono, as the CRM uses for section labels.
struct WidgetLabel: View {
    let text: String
    var size: CGFloat = 12
    private var state: AppState { AppState.shared }

    var body: some View {
        let scaled = size * state.textScale
        Text(text.uppercased())
            .font(Fonts.mono(scaled, weight: 500))
            .tracking(scaled * (size < 10.5 ? 0.05 : 0.11))
            .foregroundStyle(state.palette.muted.color)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .truncationMode(.tail)
    }
}

/// One line for states where a widget has nothing true to show.
struct WidgetNotice: View {
    let text: String
    var size: CGFloat = 13.5
    private var state: AppState { AppState.shared }

    var body: some View {
        Text(text)
            .font(Fonts.text(size * state.textScale, weight: 500))
            .foregroundStyle(state.palette.muted.color)
            .multilineTextAlignment(.leading)
            .lineLimit(4)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// App icons by bundle path, rendered once at a small size and kept for the process lifetime.
final class AppIconCache {
    static let shared = AppIconCache()
    private var icons: [String: NSImage] = [:]
    private var missing: Set<String> = []

    /// nil when the bundle declares no icon of its own (a generic placeholder says nothing).
    func icon(forBundle path: String) -> NSImage? {
        if let cached = icons[path] { return cached }
        if missing.contains(path) { return nil }
        let info = Bundle(path: path)?.infoDictionary
        guard info?["CFBundleIconFile"] != nil || info?["CFBundleIconName"] != nil else {
            missing.insert(path)
            return nil
        }
        let source = NSWorkspace.shared.icon(forFile: path)
        let side: CGFloat = 48
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            source.draw(in: rect)
            return true
        }
        // Rasterise now so the full multi-resolution icon is not retained.
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            missing.insert(path)
            return nil
        }
        let small = NSImage(cgImage: bitmap, size: NSSize(width: side, height: side))
        icons[path] = small
        return small
    }
}

/// Icon plus "Chrome · 41 % CPU": the app using the most of a resource. In narrow cells the
/// figure drops to a second line so the name is never squeezed out.
struct TopAppLine: View {
    let app: TopApp?
    let detail: String
    /// Shown instead when there is no app to name.
    let emptyText: String
    var size: CGFloat = 15
    var twoLines = false
    private var state: AppState { AppState.shared }

    var body: some View {
        HStack(alignment: .center, spacing: size * 0.45) {
            if let app {
                icon(for: app)
                    .frame(width: size * 1.35, height: size * 1.35)
                if twoLines {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(app.name)
                            .font(Fonts.text(size, weight: 500))
                            .foregroundStyle(state.palette.foreground.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(detail)
                            .font(Fonts.text(size * 0.88, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("\(Text(app.name).foregroundStyle(state.palette.foreground.color))\(Text(" · \(detail)").foregroundStyle(state.palette.muted.color))")
                        .font(Fonts.text(size, weight: 500))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(emptyText)
                    .font(Fonts.text(size, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentTransition(.opacity)
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: app?.key)
    }

    @ViewBuilder
    private func icon(for app: TopApp) -> some View {
        if let path = app.bundlePath, let image = AppIconCache.shared.icon(forBundle: path) {
            Image(nsImage: image).resizable()
        } else {
            Image(systemName: "gearshape.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(state.palette.muted.color)
                .padding(size * 0.12)
        }
    }
}

/// Text that slides and fades to its new value instead of jumping: the old glyph leaves upwards
/// while the new one rises into place. Each glyph is drawn once and then only its opacity and
/// position animate, so the compositor does the work.
///
/// SwiftUI's built-in rolling-number transition is not used anywhere: it blurs glyphs on the
/// CPU every frame, which cost about half a core with five live figures and close to a second
/// of CPU per minute on the clock alone.
struct RollingGlyph: View {
    let text: String
    let font: Font
    let color: Color
    /// Distance travelled, in points.
    var travel: CGFloat = Motion.enterDistance
    private var state: AppState { AppState.shared }

    var body: some View {
        let distance = travel * CGFloat(state.motionIntensity)
        ZStack {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
                .id(text)
                .transition(
                    state.reducedMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(y: distance)),
                            removal: .opacity.combined(with: .offset(y: -distance))
                        )
                )
        }
        .animation(state.reducedMotion ? Motion.reducedFade : Motion.spring(Motion.springSoft), value: text)
    }
}

/// Short bounce when a value changes state (fx.ts `bump`): scale 0.86 -> 1 on the pop spring.
struct BumpOnChange<Trigger: Equatable>: ViewModifier {
    let trigger: Trigger
    @State private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .onChange(of: trigger) {
                guard !AppState.shared.reducedMotion else { return }
                scale = Motion.bumpScale
                withAnimation(Motion.spring(Motion.springPop)) { scale = 1 }
            }
    }
}

/// Standard widget body: padding, small-caps title, optional trailing text and expand button.
struct WidgetFrame<Content: View>: View {
    let title: String
    var trailing: String? = nil
    var compactTrailing: String? = nil
    var onExpand: (() -> Void)? = nil
    @ViewBuilder var content: (CGSize) -> Content
    private var state: AppState { AppState.shared }

    var body: some View {
        GeometryReader { proxy in
            let pads = WidgetLayout.framePadding(for: proxy.size)
            let isNarrow = proxy.size.width < 235
            let headerSize: CGFloat = proxy.size.width < 210 ? 9.5 : (proxy.size.width < 275 ? 10.5 : 11.5)
            let headerSpacing: CGFloat = proxy.size.width < 220 ? 6 : 8
            let headerHeight = max(18, headerSize * state.textScale * 1.45) + headerSpacing
            let inner = CGSize(
                width: max(1, proxy.size.width - pads.horizontal * 2),
                height: max(1, proxy.size.height - pads.vertical * 2 - headerHeight)
            )
            let displayedTrailing = isNarrow ? (compactTrailing ?? trailing) : trailing
            let expandW: CGFloat = isNarrow ? 17 : 20
            let expandH: CGFloat = isNarrow ? 16 : 18

            VStack(alignment: .leading, spacing: headerSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: isNarrow ? 4 : 6) {
                    if let onExpand {
                        Button(action: onExpand) {
                            WidgetLabel(text: title, size: headerSize)
                        }
                        .buttonStyle(.plain)
                        .layoutPriority(1)
                        .help(loc("Expand \(title.lowercased())", "Ampliar \(title.lowercased())"))
                    } else {
                        WidgetLabel(text: title, size: headerSize)
                            .layoutPriority(1)
                    }
                    Spacer(minLength: 3)
                    if let displayedTrailing {
                        Text(displayedTrailing)
                            .font(Fonts.mono(max(9.5, (headerSize - 0.5)) * state.textScale, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .truncationMode(.tail)
                    }
                    if let onExpand {
                        Button(action: onExpand) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: max(8.5, (headerSize - 1.5)) * state.textScale, weight: .semibold))
                                .foregroundStyle(state.palette.muted.color)
                                .frame(width: expandW, height: expandH)
                                .contentShape(Rectangle().inset(by: -4))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                        .liquidGlassHover(cornerRadius: 6)
                        .help(loc("Expand \(title.lowercased())", "Ampliar \(title.lowercased())"))
                    }
                }
                .frame(width: inner.width, alignment: .leading)

                content(inner)
                    .frame(width: inner.width, height: inner.height, alignment: .topLeading)
                    .clipped()
            }
            .padding(.horizontal, pads.horizontal)
            .padding(.vertical, pads.vertical)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture {
                onExpand?()
            }
        }
    }
}

/// One line plus one button, for states the user can fix (a permission, an account).
struct ActionNotice: View {
    let text: String
    let button: String
    let action: () -> Void
    private var state: AppState { AppState.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetNotice(text: text, size: 12.5)
            Button(action: action) {
                Text(button)
                    .font(Fonts.text(12.5 * state.textScale, weight: 600))
                    .foregroundStyle(state.palette.background.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(state.palette.accent.color))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Press feedback ported from the CRM (`press.ts`): it starts on pointer-down, not on release,
/// and stays visible for at least 120 ms.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = Motion.pressScaleMD

    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration, scale: scale)
    }

    private struct PressBody: View {
        let configuration: Configuration
        let scale: CGFloat
        @State private var shown = false
        @State private var pressedAt = Date.distantPast

        var body: some View {
            configuration.label
                .scaleEffect(shown ? scale : 1)
                .opacity(shown ? 0.86 : 1)
                .animation(AppState.shared.reducedMotion ? Motion.reducedFade : Motion.spring(Motion.springPress), value: shown)
                .onChange(of: configuration.isPressed) { _, pressed in
                    if pressed {
                        pressedAt = Date()
                        shown = true
                    } else {
                        let remaining = Motion.pressMinDuration - Date().timeIntervalSince(pressedAt)
                        if remaining > 0 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { shown = false }
                        } else {
                            shown = false
                        }
                    }
                }
        }
    }
}

/// Hover highlight made of the system's own Liquid Glass (`glassEffect`): it appears under the
/// pointer (or stays on with `alwaysGlass`) and is absent otherwise, so idle controls cost nothing.
struct LiquidGlassHoverModifier: ViewModifier {
    var cornerRadius: CGFloat = 9
    var isCapsule: Bool = false
    var alwaysGlass: Bool = false

    @State private var hovered = false
    private var state: AppState { AppState.shared }

    /// Follows the glass settings; `.identity` (no glass at all) when off or idle.
    private var glass: Glass {
        let settings = state.config.appearance.glass
        guard settings.controlGlass, hovered || alwaysGlass else { return .identity }
        let strength = hovered ? 0.46 * settings.controlTint : 0.14 * settings.controlTint
        let base: Glass = settings.isClear ? .clear : .regular
        let tinted = base.tint(state.palette.accent.color.opacity(strength))
        return settings.interactive ? tinted.interactive() : tinted
    }

    func body(content: Content) -> some View {
        let shape = isCapsule
            ? AnyShape(Capsule(style: .continuous))
            : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        content
            .glassEffect(glass, in: shape)
            .onHover { isHovering in
                guard hovered != isHovering else { return }
                hovered = isHovering
            }
    }
}

extension View {
    func liquidGlassHover(
        cornerRadius: CGFloat = 9,
        isCapsule: Bool = false,
        alwaysGlass: Bool = false
    ) -> some View {
        modifier(LiquidGlassHoverModifier(
            cornerRadius: cornerRadius,
            isCapsule: isCapsule,
            alwaysGlass: alwaysGlass
        ))
    }
}

/// Row entrance from the CRM (`rowIn`): drops 6 pt while fading in.
extension AnyTransition {
    static var rowIn: AnyTransition {
        AppState.shared.reducedMotion
            ? .opacity
            : .asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity)
    }
}

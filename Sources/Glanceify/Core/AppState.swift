import SwiftUI
import AppKit

nonisolated struct RGBA: Equatable, Sendable {
    var r: Double, g: Double, b: Double, a: Double = 1

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            r: Double((hex >> 16) & 0xFF) / 255,
            g: Double((hex >> 8) & 0xFF) / 255,
            b: Double(hex & 0xFF) / 255,
            a: alpha
        )
    }

    func opacity(_ alpha: Double) -> RGBA { RGBA(r: r, g: g, b: b, a: a * alpha) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

/// Colour roles for the whole dashboard, derived from the wallpaper's dominant colour (see
/// `Palette.derived`). Text colours are light and cards are veiled dark enough for WCAG AA.
nonisolated struct Palette: Equatable, Sendable {
    var background: RGBA
    var surface: RGBA
    var foreground: RGBA
    var muted: RGBA
    /// Accent that is safe for text.
    var accent: RGBA
    var line: RGBA
    /// Stronger accent for charts and fills (3:1 against cards).
    var accentFill = RGBA(hex: 0xA196F5)
    var warning = RGBA(hex: 0xFFD27A)
    var danger = RGBA(hex: 0xFFC2CA)
    var success = RGBA(hex: 0x9BE8BD)
    var seed = RGBA(hex: 0xA196F5)
    var map = LuminanceMap.dark

    /// Used until the wallpaper has been read: the CRM violet.
    static let fallback = Palette.derived(from: RGBA(hex: 0xA196F5), map: .dark)
}

/// Shared observable state read by SwiftUI widget content.
@Observable
final class AppState {
    static let shared = AppState()

    var config = AppConfig()
    var palette = Palette.fallback
    var systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    /// On battery or in Low Power Mode: slower background, slower sampling.
    var ecoMode = false
    /// On screen but nobody is using it (app not frontmost, pointer elsewhere): no continuous
    /// motion and slow polling, so a dashboard left on a monitor costs close to nothing.
    var ambient = false
    /// Hide message and mail content (sender and count only), for screen sharing.
    var privacyMode: Bool { config.privacy.hideContent }

    /// True when only fades are allowed (system setting or motion switched off in config).
    var reducedMotion: Bool { systemReduceMotion || !config.motion.enabled }
    var motionIntensity: Double { reducedMotion ? 0 : config.motion.intensity }
    var textScale: CGFloat { CGFloat(config.appearance.textScale) }
    /// Frame rate for continuous motion (charts, background); halved in eco mode.
    var motionFPS: Double { config.appearance.background.fps * (ecoMode ? 0.5 : 1) }

    private var observer: NSObjectProtocol?

    private init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                AppState.shared.systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
    }
}

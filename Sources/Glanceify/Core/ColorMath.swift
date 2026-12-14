import Foundation

/// Colour maths for the wallpaper-derived palette and the WCAG contrast guarantee.
nonisolated enum ColorMath {
    /// WCAG 2 relative luminance of an sRGB colour.
    static func luminance(_ color: RGBA) -> Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
    }

    static func hsl(_ color: RGBA) -> (h: Double, s: Double, l: Double) {
        let high = max(color.r, color.g, color.b), low = min(color.r, color.g, color.b)
        let l = (high + low) / 2
        guard high > low else { return (0, 0, l) }
        let delta = high - low
        let s = l > 0.5 ? delta / (2 - high - low) : delta / (high + low)
        var h: Double
        if high == color.r {
            h = (color.g - color.b) / delta + (color.g < color.b ? 6 : 0)
        } else if high == color.g {
            h = (color.b - color.r) / delta + 2
        } else {
            h = (color.r - color.g) / delta + 4
        }
        h /= 6
        return (h, s, l)
    }

    static func rgb(h: Double, s: Double, l: Double) -> RGBA {
        guard s > 0 else { return RGBA(r: l, g: l, b: l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func channel(_ t: Double) -> Double {
            var t = t
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return RGBA(r: channel(h + 1.0 / 3), g: channel(h), b: channel(h - 1.0 / 3))
    }

    /// The colour of the given hue and saturation whose luminance is `target` (binary search on
    /// HSL lightness, which is monotonic in luminance for a fixed hue and saturation).
    static func color(hue: Double, saturation: Double, luminance target: Double) -> RGBA {
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if luminance(rgb(h: hue, s: saturation, l: mid)) < target { low = mid } else { high = mid }
        }
        return rgb(h: hue, s: saturation, l: high)
    }

    static func parseHex(_ text: String) -> RGBA? {
        let digits = text.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return RGBA(hex: value)
    }

    static func hexString(_ color: RGBA) -> String {
        String(format: "#%02X%02X%02X", Int((color.r * 255).rounded()), Int((color.g * 255).rounded()), Int((color.b * 255).rounded()))
    }
}

/// How bright the wallpaper is behind each part of the screen: a coarse grid of average
/// luminance, coarse enough to stand in for the blur of the glass.
nonisolated struct LuminanceMap: Equatable, Sendable {
    var columns: Int
    var rows: Int
    var values: [Double]

    static let dark = LuminanceMap(columns: 1, rows: 1, values: [0.02])

    /// Brightest cell under a rectangle given in unit coordinates (origin top-left).
    func peak(in rect: CGRect) -> Double {
        guard columns > 0, rows > 0, values.count == columns * rows else { return 0.5 }
        let x0 = min(max(Int((rect.minX * CGFloat(columns)).rounded(.down)), 0), columns - 1)
        let x1 = min(max(Int((rect.maxX * CGFloat(columns)).rounded(.up)) - 1, x0), columns - 1)
        let y0 = min(max(Int((rect.minY * CGFloat(rows)).rounded(.down)), 0), rows - 1)
        let y1 = min(max(Int((rect.maxY * CGFloat(rows)).rounded(.up)) - 1, y0), rows - 1)
        var peak = 0.0
        for y in y0...y1 {
            for x in x0...x1 { peak = max(peak, values[y * columns + x]) }
        }
        return peak
    }
}

nonisolated extension Palette {
    /// Card backgrounds are kept at or below this luminance, which is what makes every text
    /// colour of the palette pass WCAG AA (4.5:1) no matter what the wallpaper looks like.
    static let cardLuminanceCap = 0.115
    static let textLuminance = 0.86
    static let mutedLuminance = 0.70

    /// Builds the whole palette from one seed colour (the wallpaper's dominant colour).
    static func derived(from seed: RGBA, map: LuminanceMap) -> Palette {
        let (hue, saturation, _) = ColorMath.hsl(seed)
        let vivid = min(max(saturation, 0.25) * 1.25, 1)
        func state(_ hex: UInt32) -> RGBA {
            let source = ColorMath.hsl(RGBA(hex: hex))
            return ColorMath.color(hue: source.h, saturation: source.s, luminance: mutedLuminance)
        }
        var palette = Palette(
            background: ColorMath.rgb(h: hue, s: min(saturation, 0.5) * 0.7, l: 0.045),
            surface: ColorMath.rgb(h: hue, s: min(saturation, 0.6) * 0.55, l: 0.075),
            foreground: ColorMath.color(hue: hue, saturation: 0.18, luminance: textLuminance),
            muted: ColorMath.color(hue: hue, saturation: 0.14, luminance: mutedLuminance),
            accent: ColorMath.color(hue: hue, saturation: vivid, luminance: mutedLuminance),
            line: RGBA(hex: 0xFFFFFF, alpha: 0.16)
        )
        palette.accentFill = ColorMath.color(hue: hue, saturation: vivid, luminance: 0.46)
        palette.warning = state(0xF2B93D)
        palette.danger = state(0xFF7D8F)
        palette.success = state(0x4FD08A)
        palette.seed = seed
        palette.map = map
        return palette
    }

    /// Share of the wallpaper's brightness that still shows through a card of system glass,
    /// measured from screenshots on macOS 26.6 (regular about 0.2-0.3, clear about 0.5) plus a
    /// safety margin.
    static func glassTransmission(_ glass: AppConfig.Appearance.Glass) -> Double {
        // Less frost or more lightness lets more of the wallpaper through.
        let base = glass.isClear ? 0.7 : 0.35
        let frost = 1 + max(0, 1 - glass.blur) * 0.5
        return min(base * frost * max(glass.brightness, 0.6), 0.95)
    }

    /// Opacity of the dark veil a card needs so its background stays under the luminance cap,
    /// given the brightest wallpaper area behind it. `minimum` is the user's base opacity.
    func veilOpacity(for unitRect: CGRect, minimum: Double, glass: AppConfig.Appearance.Glass) -> Double {
        let backdrop = map.peak(in: unitRect) * Self.glassTransmission(glass)
        let veil = ColorMath.luminance(surface)
        guard backdrop > Self.cardLuminanceCap, backdrop > veil else { return minimum }
        let needed = (backdrop - Self.cardLuminanceCap) / (backdrop - veil)
        return min(max(minimum, needed), 0.94)
    }
}

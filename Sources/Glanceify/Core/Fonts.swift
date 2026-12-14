import SwiftUI
import CoreText

/// CRM typefaces: TASA Orbiter for text, Geist Mono for figures. Both are variable fonts
/// registered for this process only from the app bundle.
enum Fonts {
    private(set) static var textFamily: String?
    private(set) static var monoFamily: String?
    private static var cache: [String: CTFont] = [:]
    private static let weightAxis = NSNumber(value: 0x7767_6874) // 'wght'

    static func registerBundled() {
        guard let dir = AppPaths.bundledFontsDir,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else {
            Diagnostics.log("fonts: bundle folder missing")
            return
        }
        for url in files where ["woff2", "ttf", "otf"].contains(url.pathExtension.lowercased()) {
            var error: Unmanaged<CFError>?
            let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            guard ok,
                  let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
                  let first = descriptors.first,
                  let family = CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String
            else {
                Diagnostics.log("fonts: could not register \(url.lastPathComponent)")
                continue
            }
            if family.lowercased().contains("mono") {
                monoFamily = family
            } else {
                textFamily = family
            }
        }
        Diagnostics.log("fonts: text=\(textFamily ?? "system") mono=\(monoFamily ?? "system")")
    }

    /// TASA Orbiter spans 400...800.
    /// Nothing on the dashboard is drawn smaller than this: it is read from a distance.
    static let minimumLegibleSize: CGFloat = 9

    static func text(_ size: CGFloat, weight: CGFloat = 500) -> Font {
        Font(ctFont(family: textFamily, size: max(size, minimumLegibleSize), weight: min(max(weight, 400), 800), mono: false))
    }

    /// Geist Mono spans 100...900. Monospaced, so figures are tabular by construction.
    static func mono(_ size: CGFloat, weight: CGFloat = 500) -> Font {
        Font(ctFont(family: monoFamily, size: max(size, minimumLegibleSize), weight: min(max(weight, 100), 900), mono: true))
    }

    /// Widest of `texts` in the text face, in points (for aligned label columns).
    static func measure(_ texts: [String], size: CGFloat, weight: CGFloat) -> CGFloat {
        let font = ctFont(family: textFamily, size: max(size, minimumLegibleSize), weight: weight, mono: false)
        let attributes: [NSAttributedString.Key: Any] = [.font: font as NSFont]
        return texts.reduce(0) { widest, text in
            max(widest, ceil((text as NSString).size(withAttributes: attributes).width))
        }
    }

    static func ctFont(family: String?, size: CGFloat, weight: CGFloat, mono: Bool) -> CTFont {
        let rounded = (size * 2).rounded() / 2
        let key = "\(family ?? (mono ? "sys-mono" : "sys"))|\(rounded)|\(Int(weight))"
        if let cached = cache[key] { return cached }
        let font: CTFont
        if let family {
            let attributes: [CFString: Any] = [
                kCTFontFamilyNameAttribute: family,
                kCTFontVariationAttribute: [weightAxis: NSNumber(value: Double(weight))],
            ]
            font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), rounded, nil)
        } else {
            let systemWeight = NSFont.Weight(rawValue: (weight - 400) / 500)
            let system = mono
                ? NSFont.monospacedSystemFont(ofSize: rounded, weight: systemWeight)
                : NSFont.systemFont(ofSize: rounded, weight: systemWeight)
            font = system as CTFont
        }
        if cache.count > 400 { cache.removeAll(keepingCapacity: true) }
        cache[key] = font
        return font
    }
}

import AppKit
import ImageIO

nonisolated struct WallpaperAnalysis: Sendable {
    /// nil when the image has no colour to speak of (greyscale wallpaper).
    var dominant: RGBA?
    var average: RGBA
    var map: LuminanceMap
}

/// Reads the wallpaper file (never the screen, so no Screen Recording permission) and extracts
/// its dominant colour and a brightness map.
nonisolated enum WallpaperAnalyzer {
    /// `screenAspect` is width / height of the screen; the wallpaper is assumed to fill it.
    static func analyze(url: URL, screenAspect: Double, preferDarkFrame: Bool) -> WallpaperAnalysis? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let frames = CGImageSourceGetCount(source)
        guard frames > 0 else { return nil }
        // Dynamic wallpapers carry a light and a dark frame.
        let index = frames > 1 && preferDarkFrame ? frames - 1 : 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 160,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        let width = image.width, height = image.height
        guard width > 4, height > 4 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Visible part when the image fills the screen (centre crop).
        let imageAspect = Double(width) / Double(height)
        var cropX = 0, cropY = 0, cropW = width, cropH = height
        if imageAspect > screenAspect {
            cropW = max(1, Int(Double(height) * screenAspect))
            cropX = (width - cropW) / 2
        } else {
            cropH = max(1, Int(Double(width) / screenAspect))
            cropY = (height - cropH) / 2
        }

        let columns = 32, rows = 20
        var sums = [Double](repeating: 0, count: columns * rows)
        var counts = [Double](repeating: 0, count: columns * rows)
        var hueWeight = [Double](repeating: 0, count: 36)
        var hueColor = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: 36)
        var total = (r: 0.0, g: 0.0, b: 0.0), samples = 0.0

        for y in cropY..<(cropY + cropH) {
            for x in cropX..<(cropX + cropW) {
                let offset = (y * width + x) * 4
                let color = RGBA(r: Double(pixels[offset]) / 255, g: Double(pixels[offset + 1]) / 255, b: Double(pixels[offset + 2]) / 255)
                let cell = min(rows - 1, (y - cropY) * rows / cropH) * columns + min(columns - 1, (x - cropX) * columns / cropW)
                sums[cell] += ColorMath.luminance(color)
                counts[cell] += 1
                total.r += color.r; total.g += color.g; total.b += color.b
                samples += 1
                let high = max(color.r, color.g, color.b), low = min(color.r, color.g, color.b)
                let delta = high - low
                let saturation = high > 0 ? delta / high : 0
                guard saturation > 0.18, high > 0.14, delta > 0 else { continue }
                let hue: Double
                if high == color.r {
                    hue = ((color.g - color.b) / delta + (color.g < color.b ? 6 : 0)) / 6
                } else if high == color.g {
                    hue = ((color.b - color.r) / delta + 2) / 6
                } else {
                    hue = ((color.r - color.g) / delta + 4) / 6
                }
                let bin = min(35, max(0, Int(hue * 36)))
                let weight = saturation * high
                hueWeight[bin] += weight
                hueColor[bin].r += color.r * weight
                hueColor[bin].g += color.g * weight
                hueColor[bin].b += color.b * weight
            }
        }
        guard samples > 0 else { return nil }
        let map = LuminanceMap(columns: columns, rows: rows, values: zip(sums, counts).map { $1 > 0 ? $0 / $1 : 0 })
        let average = RGBA(r: total.r / samples, g: total.g / samples, b: total.b / samples)

        // Dominant hue: the heaviest bin together with its two neighbours.
        var dominant: RGBA?
        if let best = hueWeight.indices.max(by: { hueWeight[$0] < hueWeight[$1] }), hueWeight.reduce(0, +) > samples * 0.01 {
            var weight = 0.0, sum = (r: 0.0, g: 0.0, b: 0.0)
            for delta in -1...1 {
                let bin = (best + delta + 36) % 36
                weight += hueWeight[bin]
                sum.r += hueColor[bin].r; sum.g += hueColor[bin].g; sum.b += hueColor[bin].b
            }
            if weight > 0 { dominant = RGBA(r: sum.r / weight, g: sum.g / weight, b: sum.b / weight) }
        }
        return WallpaperAnalysis(dominant: dominant, average: average, map: map)
    }
}

/// Keeps `AppState.palette` in step with the wallpaper of the dashboard's screen.
/// macOS posts no notification when the wallpaper changes, so this re-checks on Space changes,
/// wake, changes in the wallpaper store folder and a slow timer; it only re-reads the image
/// when the file or its modification date actually changed.
final class ThemeController {
    var onChange: (() -> Void)?
    private weak var screen: NSScreen?
    private var lastSignature = ""
    private var lastSeed: RGBA?
    private var lastMap = LuminanceMap.dark
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var storeWatcher: FolderWatcher?
    private var generation = 0
    private var isActive = true
    private var pending: ((WallpaperAnalysis?) -> Void)?
    private static let cacheKey = "lastWallpaperSeed"

    func start() {
        if let hex = UserDefaults.standard.string(forKey: Self.cacheKey) { lastSeed = ColorMath.parseHex(hex) }
        let workspace = NSWorkspace.shared.notificationCenter
        let refresh: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: refresh))
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: refresh))
        scheduleTimer()
        let store = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.apple.wallpaper/Store", isDirectory: true)
        if FileManager.default.fileExists(atPath: store.path) {
            storeWatcher = FolderWatcher(url: store, fileExtension: "plist", debounce: 1.0) { [weak self] in
                self?.refresh()
            }
            storeWatcher?.start()
        }
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if active {
            scheduleTimer()
            refresh()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        guard isActive else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setScreen(_ screen: NSScreen?) {
        self.screen = screen
        refresh()
    }

    /// Re-evaluates the palette; cheap when nothing changed.
    func refresh(force: Bool = false) {
        let appearance = AppState.shared.config.appearance
        if appearance.colorMode == "manual", let manual = ColorMath.parseHex(appearance.manualColor) {
            // The brightness map still comes from the wallpaper, so the contrast guarantee holds.
            analyzeIfNeeded(force: force) { [weak self] analysis in
                self?.apply(seed: manual, map: analysis?.map, force: true)
            }
            apply(seed: manual, map: nil)
            return
        }
        analyzeIfNeeded(force: force) { [weak self] analysis in
            guard let self else { return }
            if let analysis {
                let seed = analysis.dominant ?? analysis.average
                UserDefaults.standard.set(ColorMath.hexString(seed), forKey: Self.cacheKey)
                self.apply(seed: seed, map: analysis.map, force: true)
            } else {
                // Unreadable (video or aerial wallpaper): last valid colour, else the manual one.
                let fallback = self.lastSeed ?? ColorMath.parseHex(appearance.manualColor) ?? RGBA(hex: 0xA196F5)
                self.apply(seed: fallback, map: nil, force: true)
            }
        }
    }

    private func analyzeIfNeeded(force: Bool, completion: @escaping (WallpaperAnalysis?) -> Void) {
        guard let screen, let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            if lastSignature != "none" || force {
                lastSignature = "none"
                completion(nil)
            }
            return
        }
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let signature = "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)|\(dark)|\(screen.frame.size)"
        guard signature != lastSignature || force else { return }
        lastSignature = signature
        generation += 1
        let current = generation
        pending = completion
        let aspect = Double(screen.frame.width / max(screen.frame.height, 1))
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let analysis = WallpaperAnalyzer.analyze(url: url, screenAspect: aspect, preferDarkFrame: dark)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finish(current, analysis) }
            }
        }
    }

    private func finish(_ current: Int, _ analysis: WallpaperAnalysis?) {
        guard current == generation, let completion = pending else { return }
        pending = nil
        completion(analysis)
    }

    private func apply(seed: RGBA, map: LuminanceMap?, force: Bool = false) {
        if let map { lastMap = map }
        lastSeed = seed
        let palette = Palette.derived(from: seed, map: lastMap)
        guard palette != AppState.shared.palette || force else { return }
        AppState.shared.palette = palette
        onChange?()
    }
}

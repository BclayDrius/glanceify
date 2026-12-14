import Foundation

/// Everything the user can configure. Persisted as
/// `~/Library/Application Support/Glanceify/config.json` and hot-reloaded.
/// Missing keys fall back to these defaults (see `ConfigStore.decode`).
nonisolated struct AppConfig: Codable, Equatable, Sendable {
    var version: Int = 2
    var display = Display()
    var layout = Layout()
    var appearance = Appearance()
    var motion = MotionPrefs()
    var widgets = Widgets()

    var hotkeys = Hotkeys()
    var general = General()
    var privacy = Privacy()

    nonisolated struct Hotkeys: Codable, Equatable, Sendable {
        /// Modifiers (ctrl, alt, cmd, shift) plus one key, e.g. "ctrl+alt+space". Empty disables.
        var addTodo: String = "ctrl+alt+space"
        var togglePrivacy: String = "ctrl+alt+p"
    }

    nonisolated struct General: Codable, Equatable, Sendable {
        var launchAtLogin: Bool = true
        /// Optional IANA timezone identifier (e.g. "America/Lima"); empty uses system TimeZone.current.
        var timeZone: String = ""
        /// While Jarvis speaks, listen for "thank you" / "shut up" (on-device, mic on only then).
        var jarvisListens: Bool = true
        /// Interface language: "en" (default) or "es".
        var language: String = "en"
    }

    nonisolated struct Privacy: Codable, Equatable, Sendable {
        /// Show only sender and count for messages and mail (for screen sharing).
        var hideContent: Bool = false
        /// Allow external Gemini cloud fallback when local CLI/Qwen are unavailable and privacy mode is off.
        var allowCloudFallback: Bool = false
    }

    nonisolated struct Widgets: Codable, Equatable, Sendable {
        /// Widgets shown; remove an id to hide that widget.
        var enabled: [String] = ["clock", "agents", "messages", "mail", "calendar", "todos", "resources", "temps", "media"]
        var metrics = Metrics()
        var temps = Temps()
        var calendar = Calendar()
        var todos = Todos()
        var messages = Messages()
        var mail = Mail()
        var clock = Clock()

        nonisolated struct Clock: Codable, Equatable, Sendable {
            /// Face shown when `rotate` is off (see `ClockFaceID`).
            var face: String = ClockFaceID.burbujas.rawValue
            /// Cycle through `rotation`, one face every `rotateMinutes`.
            var rotate: Bool = true
            var rotateMinutes: Double = 5
            var rotation: [String] = ClockFaceID.allCases.map(\.rawValue)
        }

        nonisolated struct Calendar: Codable, Equatable, Sendable {
            /// Calendar names to show; empty shows all.
            var calendars: [String] = []
            var maxItems: Int = 8
        }

        nonisolated struct Todos: Codable, Equatable, Sendable {
            /// Reminders list; empty uses the default list.
            var list: String = ""
            var maxItems: Int = 8
        }

        nonisolated struct Messages: Codable, Equatable, Sendable {
            var imessage: Bool = true
            var whatsapp: Bool = true
            /// Muted WhatsApp chats are counted apart instead of listed.
            var includeMuted: Bool = false
            var maxItems: Int = 6
        }

        nonisolated struct Mail: Codable, Equatable, Sendable {
            /// "checkerplus": read what the Checker Plus for Gmail extension (Firefox) already has.
            /// "gmail": sign in to Google directly with your own OAuth client.
            var source: String = "checkerplus"
            /// OAuth client of type "Desktop app" from your own Google Cloud project.
            var clientID: String = ""
            var clientSecret: String = ""
            /// Connected addresses; tokens live in the Keychain.
            var accounts: [String] = []
            var maxItems: Int = 6
            var pollSeconds: Double = 120
        }

        nonisolated struct Metrics: Codable, Equatable, Sendable {
            /// Seconds between samples of CPU, GPU, memory, disk and network.
            var sampleSeconds: Double = 1.5
        }

        nonisolated struct Temps: Codable, Equatable, Sendable {
            /// °C from which a reading is shown as warm / hot.
            var warmC: Double = 80
            var hotC: Double = 95
        }
    }

    nonisolated struct Display: Codable, Equatable, Sendable {
        /// "builtin" or a display UUID (see the menu-bar item for the list).
        var target: String = "builtin"
        /// When the target is the only connected display, keep the dashboard hidden
        /// so it does not cover the screen you are working on.
        var showWhenOnlyDisplay: Bool = false
    }

    nonisolated struct Layout: Codable, Equatable, Sendable {
        var rotate: Bool = true
        var intervalSeconds: Double = 300
        /// Template id that stops rotation while set.
        var pinnedTemplate: String? = nil
        var excludedTemplates: [String] = []
        /// widget id -> [x, y, width, height] as fractions of the screen (0...1).
        var pinnedWidgets: [String: [Double]] = [:]
    }

    nonisolated struct Appearance: Codable, Equatable, Sendable {
        /// "auto" takes the colour from the wallpaper; "manual" uses `manualColor`.
        var colorMode: String = "auto"
        var manualColor: String = "#A196F5"
        /// System Liquid Glass: "sistema" (regular) or "sistema-claro" (clear). It only re-blurs
        /// while something behind it moves, which in ambient mode is nothing.
        var glassStyle: String = "sistema"
        /// Base opacity of the dark veil over each glass card (0...1). It rises on its own
        /// where the wallpaper behind a card is bright, to keep text at AA contrast.
        var cardOpacity: Double = 0.08
        /// How much the wallpaper is dimmed between cards (0...1).
        var tintIntensity: Double = 0.12
        var textScale: Double = 1.0
        var cornerRadius: Double = 26
        var background = Background()
        var glass = Glass()

        /// Fine control of the system Liquid Glass. Every value is handed to the glass filter
        /// that the WindowServer already runs for the Dock and menus (no shader of our own), so
        /// changing it costs nothing per frame. Multipliers are relative to the chosen material.
        nonisolated struct Glass: Codable, Equatable, Sendable {
            /// Native material: "regular", "clear", "dock", "widgets", "controlCenter",
            /// "notifications", "sidebar" or "control".
            var material: String = "regular"
            /// Bend of the backdrop at the edges (lens), × the material's own.
            var refraction: Double = 1
            /// Width of the refracting edge band, ×.
            var refractionDepth: Double = 1
            /// Frost (blur radius), ×.
            var blur: Double = 1
            /// Colour saturation of what shows through, ×.
            var saturation: Double = 1
            /// Lightness of what shows through, ×.
            var brightness: Double = 1
            /// Specular reflection along the rim, ×.
            var reflection: Double = 1
            /// Width of that reflection, ×.
            var reflectionWidth: Double = 1
            /// Direction the light comes from, in degrees (90 = from above).
            var lightAngle: Double = 90
            /// Chromatic dispersion at the edges (0 = none).
            var dispersion: Double = 0
            /// Glass behind buttons and sliders inside the cards.
            var controlGlass: Bool = true
            /// Accent tint of that glass, 0...1.
            var controlTint: Double = 0.35
            /// Controls swell and shine under the pointer.
            var interactive: Bool = true
        }

        nonisolated struct Background: Codable, Equatable, Sendable {
            /// "lines", "dots", "both" or "off".
            var style: String = "both"
            var speed: Double = 1.0
            /// Frames per second while on power; halved in eco mode.
            var fps: Double = 20
        }
    }

    nonisolated struct MotionPrefs: Codable, Equatable, Sendable {
        var enabled: Bool = true
        /// 0...1.5, scales travel distances and overshoot.
        var intensity: Double = 1.0
    }
}

nonisolated enum ConfigCodec {
    static func encode(_ config: AppConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(config)
    }

    /// Decodes user JSON layered over the defaults, so a partial or older file still loads.
    static func decode(_ data: Data) throws -> AppConfig {
        let defaults = try JSONSerialization.jsonObject(with: encode(AppConfig()))
        let user = try JSONSerialization.jsonObject(with: data)
        guard let userDict = user as? [String: Any], let defaultDict = defaults as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        let merged = merge(defaultDict, userDict)
        let mergedData = try JSONSerialization.data(withJSONObject: merged)
        var config = try JSONDecoder().decode(AppConfig.self, from: mergedData)
        if config.version < 2 {
            if !config.widgets.enabled.contains("media") {
                config.widgets.enabled.append("media")
            }
            config.version = 2
        }
        config.sanitize()
        return config
    }

    private static func merge(_ base: [String: Any], _ override: [String: Any]) -> [String: Any] {
        var result = base
        for (key, value) in override {
            if value is NSNull {
                result.removeValue(forKey: key)
            } else if let baseChild = base[key] as? [String: Any], let overrideChild = value as? [String: Any],
                      key != "pinnedWidgets" {
                result[key] = merge(baseChild, overrideChild)
            } else {
                result[key] = value
            }
        }
        return result
    }
}

nonisolated extension AppConfig {
    mutating func sanitize() {
        layout.intervalSeconds = min(max(layout.intervalSeconds, 10), 86_400)
        appearance.textScale = min(max(appearance.textScale, 0.6), 2.0)
        appearance.cornerRadius = min(max(appearance.cornerRadius, 0), 60)
        appearance.cardOpacity = min(max(appearance.cardOpacity, 0), 0.95)
        // The old hand-made frosted glass ("eficiente") is gone: the system glass replaces it.
        // "sistema-claro" now lives on as the "clear" material.
        if appearance.glassStyle == "sistema-claro", appearance.glass.material == "regular" {
            appearance.glass.material = "clear"
        }
        appearance.glassStyle = "sistema"
        appearance.glass.sanitize()
        appearance.tintIntensity = min(max(appearance.tintIntensity, 0), 0.9)
        appearance.background.speed = min(max(appearance.background.speed, 0.1), 3)
        appearance.background.fps = min(max(appearance.background.fps, 5), 120)
        motion.intensity = min(max(motion.intensity, 0), 1.5)
        widgets.metrics.sampleSeconds = min(max(widgets.metrics.sampleSeconds, 0.5), 10)
        widgets.calendar.maxItems = min(max(widgets.calendar.maxItems, 1), 30)
        widgets.todos.maxItems = min(max(widgets.todos.maxItems, 1), 30)
        widgets.messages.maxItems = min(max(widgets.messages.maxItems, 1), 30)
        widgets.mail.maxItems = min(max(widgets.mail.maxItems, 1), 30)
        widgets.mail.pollSeconds = min(max(widgets.mail.pollSeconds, 30), 3600)
        widgets.temps.warmC = min(max(widgets.temps.warmC, 30), 120)
        widgets.temps.hotC = min(max(widgets.temps.hotC, widgets.temps.warmC), 130)
        if general.language != "es" { general.language = "en" }
        widgets.clock.rotateMinutes = min(max(widgets.clock.rotateMinutes.isFinite ? widgets.clock.rotateMinutes : 5, 1), 240)
        if ClockFaceID(rawValue: widgets.clock.face) == nil { widgets.clock.face = ClockFaceID.digital.rawValue }
        widgets.clock.rotation = ClockFaceID.allCases.map(\.rawValue).filter(widgets.clock.rotation.contains)
        layout.pinnedWidgets = layout.pinnedWidgets.filter { $0.value.count == 4 && $0.value.allSatisfy { $0.isFinite } }
    }
}

nonisolated extension AppConfig.Appearance.Glass {
    static let materials: [(id: String, title: String)] = [
        ("regular", "Regular"),
        ("clear", "Claro"),
        ("dock", "Dock"),
        ("widgets", "Widgets"),
        ("controlCenter", "Centro de control"),
        ("notifications", "Notificaciones"),
        ("sidebar", "Barra lateral"),
        ("control", "Control"),
    ]

    var isClear: Bool { material == "clear" }

    mutating func sanitize() {
        if !Self.materials.contains(where: { $0.id == material }) { material = "regular" }
        func clamp(_ value: inout Double, _ range: ClosedRange<Double>) {
            value = value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : 1
        }
        clamp(&refraction, 0...3)
        clamp(&refractionDepth, 0.2...3)
        clamp(&blur, 0...4)
        clamp(&saturation, 0...2.5)
        clamp(&brightness, 0.4...1.6)
        clamp(&reflection, 0...4)
        clamp(&reflectionWidth, 0.2...4)
        clamp(&dispersion, 0...1)
        clamp(&controlTint, 0...1)
        lightAngle = lightAngle.isFinite ? min(max(lightAngle, 0), 360) : 90
    }
}

/// The clock widget's faces. Raw values are what `config.json` stores.
nonisolated enum ClockFaceID: String, CaseIterable, Sendable {
    case digital, burbujas, analogico, palabras, flip, anillos

    func title(spanish: Bool) -> String {
        switch self {
        case .digital: "Digital"
        case .burbujas: spanish ? "Burbujas (reloj de relojes)" : "Bubbles (clock of clocks)"
        case .analogico: spanish ? "Analógico de vidrio" : "Glass Analog"
        case .palabras: spanish ? "Palabras" : "Words"
        case .flip: spanish ? "Tarjetas abatibles" : "Flip Cards"
        case .anillos: spanish ? "Anillos" : "Rings"
        }
    }
}

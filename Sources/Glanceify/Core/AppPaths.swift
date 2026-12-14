import Foundation

/// Filesystem locations used by the app.
enum AppPaths {
    static let supportDir: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Demo.isOn ? "Glanceify-demo" : "Glanceify", isDirectory: true)

    static var configFile: URL { supportDir.appendingPathComponent("config.json") }
    static var layoutsDir: URL { supportDir.appendingPathComponent("layouts", isDirectory: true) }
    static var factoryManifest: URL { layoutsDir.appendingPathComponent(".factory.json") }
    nonisolated static var diagnosticsLog: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Demo.isOn ? "Glanceify-demo" : "Glanceify", isDirectory: true)
            .appendingPathComponent("diagnostics.log")
    }
    nonisolated static var voiceLog: URL {
        diagnosticsLog.deletingLastPathComponent().appendingPathComponent("jarvis-voice.log")
    }

    static var bundledLayoutsDir: URL? { Bundle.main.resourceURL?.appendingPathComponent("Layouts", isDirectory: true) }
    static var bundledFontsDir: URL? { Bundle.main.resourceURL?.appendingPathComponent("Fonts", isDirectory: true) }

    static func ensureDirectories() {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: layoutsDir, withIntermediateDirectories: true)
    }
}

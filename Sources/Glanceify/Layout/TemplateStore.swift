import Foundation
import CryptoKit

/// Loads layout templates from `~/Library/Application Support/Glanceify/layouts/*.json`
/// and hot-reloads them. The folder is seeded from the app bundle; a factory file is refreshed
/// on update only while the user has not edited it.
final class TemplateStore {
    private(set) var templates: [LayoutTemplate] = []
    /// File name -> problems found (in the UI language). Invalid templates are skipped, never half-applied.
    private(set) var problems: [String: [String]] = [:]
    var onChange: (() -> Void)?
    private var watcher: FolderWatcher?

    func start() {
        AppPaths.ensureDirectories()
        seedFactoryTemplates()
        load()
        watcher = FolderWatcher(url: AppPaths.layoutsDir, fileExtension: "json") { [weak self] in
            guard let self else { return }
            let before = self.templates
            let beforeProblems = self.problems
            self.load()
            if self.templates != before || self.problems != beforeProblems { self.onChange?() }
        }
        watcher?.start()
    }

    func template(id: String?) -> LayoutTemplate? {
        guard let id else { return nil }
        return templates.first { $0.id == id }
    }

    private func load() {
        var loaded: [LayoutTemplate] = []
        var found: [String: [String]] = [:]
        let files = ((try? FileManager.default.contentsOfDirectory(at: AppPaths.layoutsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            do {
                let template = try JSONDecoder().decode(LayoutTemplate.self, from: Data(contentsOf: file))
                let issues = template.validate()
                if !issues.isEmpty {
                    found[file.lastPathComponent] = issues
                } else if loaded.contains(where: { $0.id == template.id }) {
                    found[file.lastPathComponent] = [loc("The id \"\(template.id)\" is already used by another template.", "El id \"\(template.id)\" ya lo usa otra plantilla.")]
                } else {
                    loaded.append(template)
                }
            } catch {
                found[file.lastPathComponent] = [loc("Invalid JSON: \(error.localizedDescription)", "JSON inválido: \(error.localizedDescription)")]
            }
        }
        loaded.sort { ($0.order ?? Int.max, $0.name) < ($1.order ?? Int.max, $1.name) }
        templates = loaded
        if found != problems {
            for (file, issues) in found { Diagnostics.log("template \(file): \(issues.count) problem(s)") }
        }
        problems = found
    }

    private func seedFactoryTemplates() {
        guard let bundled = AppPaths.bundledLayoutsDir,
              let files = try? FileManager.default.contentsOfDirectory(at: bundled, includingPropertiesForKeys: nil)
        else { return }
        var manifest = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: AppPaths.factoryManifest))) ?? [:]
        var changed = false
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file) else { continue }
            let name = file.lastPathComponent
            let target = AppPaths.layoutsDir.appendingPathComponent(name)
            let factoryHash = Self.hash(data)
            let existing = try? Data(contentsOf: target)
            let untouched = existing == nil || existing.map(Self.hash) == manifest[name]
            if untouched && existing.map(Self.hash) != factoryHash {
                try? data.write(to: target, options: .atomic)
            }
            if untouched && manifest[name] != factoryHash {
                manifest[name] = factoryHash
                changed = true
            }
        }
        if changed, let data = try? JSONEncoder().encode(manifest) {
            try? data.write(to: AppPaths.factoryManifest, options: .atomic)
        }
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

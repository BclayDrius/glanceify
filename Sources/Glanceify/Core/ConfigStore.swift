import Foundation

/// Loads, saves and hot-reloads config.json. Keeps the last good config when the file is invalid.
final class ConfigStore {
    private(set) var config = AppConfig()
    private(set) var lastError: String?
    var onChange: ((AppConfig) -> Void)?
    private var watcher: FolderWatcher?

    func start() {
        AppPaths.ensureDirectories()
        if !FileManager.default.fileExists(atPath: AppPaths.configFile.path) {
            write(AppConfig())
        }
        _ = reload(notify: false)
        watcher = FolderWatcher(url: AppPaths.supportDir, fileExtension: "json") { [weak self] in
            _ = self?.reload(notify: true)
        }
        watcher?.start()
    }

    @discardableResult
    func reload(notify: Bool) -> Bool {
        // Our own change is newer than the file until it has been written.
        guard pendingWrite == nil else { return false }
        do {
            let data = try Data(contentsOf: AppPaths.configFile)
            let loaded = try ConfigCodec.decode(data)
            lastError = nil
            guard loaded != config else { return false }
            config = loaded
            if notify { onChange?(loaded) }
            return true
        } catch {
            let message = loc("config.json couldn't be read: \(error.localizedDescription)", "config.json no se pudo leer: \(error.localizedDescription)")
            if message != lastError {
                lastError = message
                Diagnostics.log("config invalid: \((error as NSError).domain) \((error as NSError).code)")
                if notify { onChange?(config) }
            }
            return false
        }
    }

    /// Applies a change made from the app itself (menu, settings) and persists it.
    func update(_ mutate: (inout AppConfig) -> Void) {
        var next = config
        mutate(&next)
        next.sanitize()
        guard next != config else { return }
        config = next
        lastError = nil
        scheduleWrite()
        onChange?(next)
    }

    private var pendingWrite: DispatchWorkItem?

    /// Writes a pending change right away (on quit).
    func flush() {
        guard let work = pendingWrite else { return }
        work.cancel()
        pendingWrite = nil
        write(config)
    }

    /// A slider drag produces dozens of updates; the file is written once it settles.
    private func scheduleWrite() {
        pendingWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWrite = nil
            self.write(self.config)
        }
        pendingWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func write(_ config: AppConfig) {
        do {
            try ConfigCodec.encode(config).write(to: AppPaths.configFile, options: .atomic)
        } catch {
            Diagnostics.log("config write failed: \((error as NSError).code)")
        }
    }
}

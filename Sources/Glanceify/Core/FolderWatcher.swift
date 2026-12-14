import Foundation

/// Watches a directory and the matching files inside it. Editors save either in place
/// (file event) or atomically via rename (directory event), so both are observed.
final class FolderWatcher {
    private let url: URL
    private let fileExtension: String
    private let debounce: TimeInterval
    private let onChange: () -> Void
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?

    init(url: URL, fileExtension: String, debounce: TimeInterval = 0.2, onChange: @escaping () -> Void) {
        self.url = url
        self.fileExtension = fileExtension
        self.debounce = debounce
        self.onChange = onChange
    }

    func start() { arm() }

    func stop() {
        pending?.cancel()
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }

    private func arm() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
        watch(path: url.path)
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == fileExtension {
            watch(path: file.path)
        }
    }

    private func watch(path: String) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.schedule() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        sources.append(source)
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.fire() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func fire() {
        arm()
        onChange()
    }
}

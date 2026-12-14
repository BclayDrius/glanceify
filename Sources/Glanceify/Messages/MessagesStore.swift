import AppKit
import Contacts

nonisolated private struct MessagesReadState: Codable, Sendable {
    var readMessageIDs: [String] = []
    var chatClearedAt: [String: Date] = [:]
    var serviceClearedAt: [String: Date] = [:]
}

/// Unread messages from the local iMessage and WhatsApp stores. Reads happen on a background
/// queue, triggered by file-system events on the databases (debounced), never by polling loops.
@Observable
final class MessagesStore {
    static let shared = MessagesStore()

    private(set) var results: [SourceResult] = []
    private(set) var hasLoaded = false
    /// A source has not answered for a while: macOS is probably showing a permission prompt.
    private(set) var waitingOnSystem = false
    private(set) var contactsAccess = AccessState.unknown
    private(set) var readMessageIDs: Set<String> = []
    private(set) var chatClearedAt: [String: Date] = [:]
    private(set) var serviceClearedAt: [String: Date] = [:]

    var messages: [UnreadMessage] {
        results.flatMap(\.messages)
            .filter { isUnreadLocally($0) }
            .sorted { $0.date > $1.date }
    }

    func unreadCount(for service: MessageService? = nil) -> Int {
        Self.computeUnreadCount(allMessages: results.flatMap(\.messages), service: service) {
            isUnreadLocally($0)
        }
    }

    func chatKey(for message: UnreadMessage) -> String {
        Self.chatKey(for: message)
    }

    nonisolated static func chatKey(for message: UnreadMessage) -> String {
        let trimmedHandle = message.handle.trimmingCharacters(in: .whitespacesAndNewlines)
        let peer = trimmedHandle.isEmpty ? (message.group ?? message.sender) : trimmedHandle
        return "\(message.service.rawValue)|\(peer)"
    }

    nonisolated static func computeUnreadCount(
        allMessages: [UnreadMessage],
        service: MessageService? = nil,
        isUnread: (UnreadMessage) -> Bool
    ) -> Int {
        let filteredAll = service == nil ? allMessages : allMessages.filter { $0.service == service }
        let grouped = Dictionary(grouping: filteredAll, by: { chatKey(for: $0) })
        var total = 0
        for chatMessages in grouped.values {
            let visible = chatMessages.filter(isUnread)
            guard !visible.isEmpty else { continue }
            let rawUnread = chatMessages.map(\.unreadInChat).max() ?? visible.count
            let locallyRead = chatMessages.count - visible.count
            total += max(visible.count, max(0, rawUnread - locallyRead))
        }
        return total
    }

    private func isUnreadLocally(_ message: UnreadMessage) -> Bool {
        if readMessageIDs.contains(message.id) { return false }
        if let serviceCutoff = serviceClearedAt[message.service.rawValue], message.date <= serviceCutoff {
            return false
        }
        if let chatCutoff = chatClearedAt[chatKey(for: message)], message.date <= chatCutoff {
            return false
        }
        return true
    }

    func markAsRead(_ message: UnreadMessage) {
        readMessageIDs.insert(message.id)
        let key = chatKey(for: message)
        let existing = chatClearedAt[key] ?? .distantPast
        chatClearedAt[key] = max(existing, message.date.addingTimeInterval(0.5))
        if readMessageIDs.count > 1500 {
            readMessageIDs = Set(readMessageIDs.suffix(1000))
        }
        saveReadState()
    }

    func markAllAsRead(service: MessageService? = nil) {
        let now = Date()
        if let service {
            let latestMsg = results.first(where: { $0.service == service })?.messages.map(\.date).max() ?? now
            serviceClearedAt[service.rawValue] = max(now, latestMsg.addingTimeInterval(0.5))
        } else {
            let latestAny = results.flatMap(\.messages).map(\.date).max() ?? now
            let cutoff = max(now, latestAny.addingTimeInterval(0.5))
            serviceClearedAt[MessageService.imessage.rawValue] = cutoff
            serviceClearedAt[MessageService.whatsapp.rawValue] = cutoff
        }
        saveReadState()
    }

    func reply(to message: UnreadMessage) {
        let handle = message.handle.trimmingCharacters(in: .whitespacesAndNewlines)
        switch message.service {
        case .imessage:
            if !handle.isEmpty {
                let encoded = handle.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? handle
                if let url = URL(string: "sms://open?addresses=\(encoded)"), NSWorkspace.shared.open(url) {
                    return
                }
                if let url = URL(string: "imessage://\(encoded)"), NSWorkspace.shared.open(url) {
                    return
                }
            }
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Messages.app"))
        case .whatsapp:
            if !handle.isEmpty, !handle.hasSuffix("@g.us") {
                let userPart = handle.split(separator: "@", maxSplits: 1).first.map(String.init) ?? handle
                let digits = userPart.filter(\.isNumber)
                if !digits.isEmpty, let url = URL(string: "whatsapp://send?phone=\(digits)"), NSWorkspace.shared.open(url) {
                    return
                }
            }
            if let url = URL(string: "whatsapp://chat"), NSWorkspace.shared.open(url) {
                return
            }
            let waApp = URL(fileURLWithPath: "/Applications/WhatsApp.app")
            if FileManager.default.fileExists(atPath: waApp.path) {
                NSWorkspace.shared.open(waApp)
            }
        }
    }

    private static var readStateURL: URL {
        AppPaths.supportDir.appendingPathComponent("messages-read-state.json")
    }

    private func loadReadState() {
        guard let data = try? Data(contentsOf: Self.readStateURL),
              let decoded = try? JSONDecoder().decode(MessagesReadState.self, from: data) else { return }
        readMessageIDs = Set(decoded.readMessageIDs)
        chatClearedAt = decoded.chatClearedAt
        serviceClearedAt = decoded.serviceClearedAt
    }

    private func saveReadState() {
        let state = MessagesReadState(
            readMessageIDs: Array(readMessageIDs),
            chatClearedAt: chatClearedAt,
            serviceClearedAt: serviceClearedAt
        )
        let url = Self.readStateURL
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    @ObservationIgnored private let queue = DispatchQueue(label: "app.glanceify.Glanceify.messages", qos: .utility)
    @ObservationIgnored private var watchers: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var pending: DispatchWorkItem?
    @ObservationIgnored private var lastFetch = Date.distantPast
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var armed: Set<MessageService> = []
    /// Sources still being read (a read can block on a macOS permission prompt).
    @ObservationIgnored private var inFlight: Set<MessageService> = []
    @ObservationIgnored private var contactsObserver: NSObjectProtocol?

    private init() {
        loadReadState()
    }

    func start() {
        guard !started else { return }
        started = true
        if Demo.isOn {
            results = DemoData.messageResults
            contactsAccess = .granted
            hasLoaded = true
            return
        }
        loadContacts()
        contactsObserver = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MessagesStore.shared.loadContacts() }
        }
        refresh()
        scheduleTimer()
    }

    func setActive(_ active: Bool) {
        if Demo.isOn { isActive = active; return }
        guard isActive != active else { return }
        isActive = active
        if active {
            if started {
                scheduleTimer()
                refresh()
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        guard isActive else { return }
        // Safety net: also notices when Full Disk Access is granted while the app runs.
        let timer = Timer(timeInterval: 90, repeats: true) { _ in
            MainActor.assumeIsolated { MessagesStore.shared.refresh() }
        }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sources() -> [any MessageSource] {
        let settings = AppState.shared.config.widgets.messages
        var list: [any MessageSource] = []
        if settings.imessage { list.append(IMessageSource(names: names)) }
        if settings.whatsapp { list.append(WhatsAppSource()) }
        return list
    }

    func refresh() {
        if Demo.isOn { return }
        pending?.cancel()
        lastFetch = Date()
        let list = sources()
        let services = list.map(\.service)
        results = results.filter { services.contains($0.service) }
        let includeMuted = AppState.shared.config.widgets.messages.includeMuted
        // Each source reports on its own: one that is stuck (macOS may be asking for permission
        // to read another app's data) does not hold the other back.
        for source in list where !inFlight.contains(source.service) {
            inFlight.insert(source.service)
            queue.async {
                let fetched = source.fetch(includeMuted: includeMuted)
                let paths = source.watchedPaths
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { MessagesStore.shared.apply(fetched, paths: paths) }
                }
            }
        }
        if list.isEmpty && !hasLoaded { hasLoaded = true }
        if !hasLoaded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    let store = MessagesStore.shared
                    if store.results.count < store.sources().count && !store.waitingOnSystem { store.waitingOnSystem = true }
                }
            }
        }
    }

    private func apply(_ fetched: SourceResult, paths: [String]) {
        inFlight.remove(fetched.service)
        var next = results.filter { $0.service != fetched.service }
        next.append(fetched)
        next.sort { $0.service.rawValue < $1.service.rawValue }
        if next != results {
            results = next
            let health = fetched.health == .ok ? "ok:\(fetched.messages.count) muted:\(fetched.mutedChats)" : String("\(fetched.health)".prefix(28))
            Diagnostics.log("messages \(fetched.service.rawValue)=\(health)")
        }
        if !hasLoaded { hasLoaded = true }
        if waitingOnSystem && results.count >= sources().count { waitingOnSystem = false }
        if !armed.contains(fetched.service), fetched.health == .ok {
            armed.insert(fetched.service)
            arm(paths)
        }
    }

    private func arm(_ paths: [String]) {
        for path in paths {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { MessagesStore.shared.changed(source.data) }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers.append(source)
        }
    }

    private func changed(_ event: DispatchSource.FileSystemEvent) {
        if !event.intersection([.delete, .rename]).isEmpty {
            // The file was replaced: watch the new one after the next read.
            watchers.forEach { $0.cancel() }
            watchers = []
            armed = []
        }
        pending?.cancel()
        // Trailing debounce, and never more than one read every two seconds.
        let wait = max(0.75, 2 - Date().timeIntervalSince(lastFetch))
        let work = DispatchWorkItem { MainActor.assumeIsolated { MessagesStore.shared.refresh() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    // MARK: Contact names (optional)

    func requestContacts() {
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            Self.requestContactsAccessOffMain {
                MainActor.assumeIsolated { MessagesStore.shared.loadContacts() }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
            NSWorkspace.shared.open(url)
        }
    }

    nonisolated private static func requestContactsAccessOffMain(completion: @escaping @Sendable () -> Void) {
        CNContactStore().requestAccess(for: .contacts) { _, _ in
            DispatchQueue.main.async { completion() }
        }
    }

    private func loadContacts() {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: contactsAccess = .granted
        case .notDetermined: contactsAccess = .notDetermined
        default: contactsAccess = .denied
        }
        guard contactsAccess == .granted else { return }
        queue.async {
            let map = Self.fetchContactMap()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    MessagesStore.shared.names = map
                    MessagesStore.shared.refresh()
                }
            }
        }
    }

    nonisolated private static func fetchContactMap() -> [String: String] {
        var map: [String: String] = [:]
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        try? CNContactStore().enumerateContacts(with: request) { contact, _ in
            guard let name = CNContactFormatter.string(from: contact, style: .fullName), !name.isEmpty else { return }
            for phone in contact.phoneNumbers { map[IMessageSource.normalize(phone.value.stringValue)] = name }
            for mail in contact.emailAddresses { map[IMessageSource.normalize(mail.value as String)] = name }
        }
        return map
    }
}

/// Restarts the app; Full Disk Access only takes effect in a new process.
enum AppRelauncher {
    static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

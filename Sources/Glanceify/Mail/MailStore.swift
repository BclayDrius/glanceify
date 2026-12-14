import AppKit

nonisolated private struct MailLocalState: Codable, Sendable {
    var readIDs: [String] = []
    var starredIDs: [String] = []
    var accountReadWatermarks: [String: Date] = [:]
}

/// Unread Gmail across the connected accounts. Polls only while the dashboard is visible.
@Observable
final class MailStore {
    static let shared = MailStore()

    private(set) var items: [MailItem] = []
    private(set) var unreadTotal = 0
    /// Per account: nil when fine, otherwise a line to show (es-PE).
    private(set) var accountProblems: [String: String] = [:]
    private(set) var hasLoaded = false
    /// Unread mail per account, in the order the accounts are configured.
    private(set) var groups: [CheckerPlusAccount] = []
    /// Set when the Checker Plus source cannot be read (es-PE line to show).
    private(set) var sourceProblem: String?
    private(set) var connecting = false
    private(set) var connectError: String?
    private(set) var readIDs: Set<String> = []
    private(set) var starredIDs: Set<String> = []
    private(set) var accountReadWatermarks: [String: Date] = [:]

    @ObservationIgnored private var rawGroups: [CheckerPlusAccount] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var accessTokens: [String: (token: String, expires: Date)] = [:]
    @ObservationIgnored private var cache: [String: MailItem] = [:]
    @ObservationIgnored private var unreadByAccount: [String: Int] = [:]
    @ObservationIgnored private var itemsByAccount: [String: [MailItem]] = [:]
    @ObservationIgnored private let authorizer = GmailAuthorizer()
    @ObservationIgnored private var active = false
    /// Set by the controller: persists the account list in config.json.
    @ObservationIgnored var saveAccounts: (([String]) -> Void)?

    private static var stateFileURL: URL {
        AppPaths.supportDir.appendingPathComponent("mail-state.json")
    }

    private init() {
        loadLocalState()
    }

    private var settings: AppConfig.Widgets.Mail { AppState.shared.config.widgets.mail }
    var usesCheckerPlus: Bool { Demo.isOn || settings.source != "gmail" }
    var isConfigured: Bool { usesCheckerPlus || !settings.clientID.isEmpty }
    @ObservationIgnored private let readQueue = DispatchQueue(label: "app.glanceify.Glanceify.checkerplus", qos: .utility)
    @ObservationIgnored private var reading = false

    private func readCheckerPlus() {
        guard !reading else { return }
        reading = true
        let limit = settings.maxItems
        readQueue.async {
            let state = CheckerPlusReader.read(limit: limit)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { MailStore.shared.apply(state) }
            }
        }
    }

    private func apply(_ state: CheckerPlusState) {
        reading = false
        hasLoaded = true
        guard usesCheckerPlus else { return }
        var next: [CheckerPlusAccount] = []
        var problem: String?
        switch state {
        case .ok(let accounts): next = accounts
        case .notInstalled: problem = loc("Can't find Checker Plus for Gmail in Firefox.", "No encuentro Checker Plus for Gmail en Firefox.")
        case .formatChanged(let why): problem = loc("Checker Plus changed its format (\(why)); Glanceify needs an update.", "Checker Plus cambió su formato (\(why)); hay que actualizar Glanceify.")
        }
        if problem != sourceProblem {
            sourceProblem = problem
            Diagnostics.log("checkerplus \(problem == nil ? "ok accounts=\(next.count)" : "problem")")
        }
        // Names of fields only, to adjust the mapping if the extension's mail records change.
        let incomplete = next.flatMap(\.items).filter { CheckerPlusReader.isPlaceholder($0.sender) || $0.date == .distantPast }.count
        if incomplete > 0 { Diagnostics.log("checkerplus items without sender or date: \(incomplete)") }
        rawGroups = next
        recomputeFilteredGroups()
    }

    // MARK: Interactive Actions & Local Read/Star State

    func isStarred(_ item: MailItem) -> Bool {
        starredIDs.contains(item.id)
    }

    func toggleStar(_ item: MailItem) {
        if starredIDs.contains(item.id) {
            starredIDs.remove(item.id)
        } else {
            starredIDs.insert(item.id)
        }
        saveLocalState()
    }

    func openInBrowser(_ item: MailItem) {
        let rawID = item.id.split(separator: "|", maxSplits: 1).last.map(String.init) ?? ""
        let encodedAccount = item.account.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? item.account
        let urlString: String
        if !rawID.isEmpty {
            let encodedID = rawID.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? rawID
            urlString = "https://mail.google.com/mail/u/?authuser=\(encodedAccount)#inbox/\(encodedID)"
        } else {
            let encodedSubject = item.subject.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""
            urlString = "https://mail.google.com/mail/u/?authuser=\(encodedAccount)#search/\(encodedSubject)"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    func openAccountInBrowser(_ email: String) {
        let encodedAccount = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? email
        if let url = URL(string: "https://mail.google.com/mail/u/?authuser=\(encodedAccount)#inbox") {
            NSWorkspace.shared.open(url)
        }
    }

    func markAsRead(_ item: MailItem) {
        readIDs.insert(item.id)
        if readIDs.count > 1000 {
            readIDs = Set(readIDs.suffix(800))
        }
        saveLocalState()
        recomputeFilteredGroups()
    }

    func markAccountAsRead(_ email: String) {
        let now = Date()
        accountReadWatermarks[email] = now
        for item in rawGroups.first(where: { $0.email == email })?.items ?? [] {
            readIDs.insert(item.id)
        }
        saveLocalState()
        recomputeFilteredGroups()
    }

    func markAllAsRead() {
        let now = Date()
        for group in rawGroups {
            accountReadWatermarks[group.email] = now
            for item in group.items {
                readIDs.insert(item.id)
            }
        }
        for item in itemsByAccount.values.flatMap({ $0 }) {
            readIDs.insert(item.id)
            accountReadWatermarks[item.account] = now
        }
        saveLocalState()
        recomputeFilteredGroups()
    }

    private func isVisibleUnread(_ item: MailItem) -> Bool {
        if readIDs.contains(item.id) { return false }
        if let watermark = accountReadWatermarks[item.account], item.date > .distantPast, item.date <= watermark {
            return false
        }
        return true
    }

    private func recomputeFilteredGroups() {
        let sourceGroups: [CheckerPlusAccount] = usesCheckerPlus
            ? rawGroups
            : settings.accounts.map { account in
                CheckerPlusAccount(
                    email: account,
                    unread: unreadByAccount[account] ?? 0,
                    items: itemsByAccount[account] ?? [],
                    updated: nil,
                    hasError: accountProblems[account] != nil
                )
            }

        let filteredGroups: [CheckerPlusAccount] = sourceGroups.map { account in
            let visibleItems = account.items.filter { isVisibleUnread($0) }
            let hiddenCount = max(0, account.items.count - visibleItems.count)
            var adjustedUnread = max(0, account.unread - hiddenCount)
            if let watermark = accountReadWatermarks[account.email] {
                if let latest = account.items.map(\.date).max(), latest <= watermark {
                    adjustedUnread = visibleItems.count
                } else if account.items.isEmpty, let updated = account.updated, updated <= watermark {
                    adjustedUnread = 0
                }
            }
            return CheckerPlusAccount(
                email: account.email,
                unread: adjustedUnread,
                items: visibleItems,
                updated: account.updated,
                hasError: account.hasError
            )
        }

        if filteredGroups != groups { groups = filteredGroups }
        let merged = filteredGroups.flatMap(\.items).sorted { $0.date > $1.date }
        if merged != items { items = merged }
        let total = filteredGroups.reduce(0) { $0 + $1.unread }
        if total != unreadTotal { unreadTotal = total }
    }

    private func loadLocalState() {
        guard let data = try? Data(contentsOf: Self.stateFileURL),
              let decoded = try? JSONDecoder().decode(MailLocalState.self, from: data) else { return }
        readIDs = Set(decoded.readIDs)
        starredIDs = Set(decoded.starredIDs)
        accountReadWatermarks = decoded.accountReadWatermarks
    }

    private func saveLocalState() {
        let state = MailLocalState(
            readIDs: Array(readIDs),
            starredIDs: Array(starredIDs),
            accountReadWatermarks: accountReadWatermarks
        )
        let url = Self.stateFileURL
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        timer?.invalidate()
        timer = nil
        guard active else { return }
        refresh()
        // The extension's file is local and tiny, so it is read more often than Google is asked.
        let period = usesCheckerPlus ? min(settings.pollSeconds, 45) : settings.pollSeconds
        let timer = Timer(timeInterval: period * (AppState.shared.ecoMode ? 2.5 : 1), repeats: true) { _ in
            MainActor.assumeIsolated { MailStore.shared.refresh() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func settingsChanged() {
        let accounts = Set(settings.accounts)
        itemsByAccount = itemsByAccount.filter { accounts.contains($0.key) }
        unreadByAccount = unreadByAccount.filter { accounts.contains($0.key) }
        accountProblems = accountProblems.filter { accounts.contains($0.key) }
        publish()
        if active {
            active = false
            setActive(true)
        }
    }

    // MARK: Accounts

    func connect() {
        guard isConfigured, !connecting else { return }
        connecting = true
        connectError = nil
        authorizer.connect(clientID: settings.clientID, clientSecret: settings.clientSecret) { result in
            let store = MailStore.shared
            store.connecting = false
            switch result {
            case .success(let address):
                var accounts = store.settings.accounts
                if !accounts.contains(address) { accounts.append(address) }
                store.accountProblems[address] = nil
                store.saveAccounts?(accounts)
                store.refresh()
            case .failure(let error):
                store.connectError = error == .network
                    ? loc("No connection to Google.", "Sin conexión con Google.")
                    : loc("Google didn't finish connecting.", "Google no completó la conexión.")
            }
        }
    }

    func cancelConnect() {
        authorizer.cancel()
        connecting = false
    }

    func disconnect(_ account: String) {
        Keychain.delete(account: account)
        accessTokens[account] = nil
        saveAccounts?(settings.accounts.filter { $0 != account })
    }

    // MARK: Fetching

    private func accessToken(for account: String) async throws -> String {
        if let cached = accessTokens[account], cached.expires > Date().addingTimeInterval(60) { return cached.token }
        guard let refresh = Keychain.get(account: account) else { throw GmailError.needsReconnect }
        var fields = ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": settings.clientID]
        if !settings.clientSecret.isEmpty { fields["client_secret"] = settings.clientSecret }
        let tokens = try await GmailAPI.token(fields)
        guard let token = tokens["access_token"] as? String else { throw GmailError.badResponse }
        let lifetime = (tokens["expires_in"] as? Double) ?? 3000
        accessTokens[account] = (token, Date().addingTimeInterval(lifetime))
        return token
    }

    func refresh() {
        if Demo.isOn {
            hasLoaded = true
            rawGroups = DemoData.mailAccounts
            recomputeFilteredGroups()
            return
        }
        if usesCheckerPlus {
            readCheckerPlus()
            return
        }
        let accounts = settings.accounts
        guard isConfigured, !accounts.isEmpty else {
            hasLoaded = true
            publish()
            return
        }
        let limit = settings.maxItems
        for account in accounts {
            Task { await self.load(account, limit: limit) }
        }
    }

    private func load(_ account: String, limit: Int) async {
        do {
            let token = try await accessToken(for: account)
            let inbox = try await GmailAPI.get("/labels/INBOX", accessToken: token)
            let unread = (inbox["messagesUnread"] as? Int) ?? 0
            var loaded: [MailItem] = []
            if unread > 0 {
                let list = try await GmailAPI.get("/messages?labelIds=INBOX&labelIds=UNREAD&maxResults=\(limit)", accessToken: token)
                let ids = ((list["messages"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
                for id in ids {
                    if let known = cache["\(account)|\(id)"] {
                        loaded.append(known)
                        continue
                    }
                    let message = try await GmailAPI.get("/messages/\(id)?format=metadata&metadataHeaders=From&metadataHeaders=Subject", accessToken: token)
                    let headers = ((message["payload"] as? [String: Any])?["headers"] as? [[String: Any]]) ?? []
                    func header(_ name: String) -> String {
                        (headers.first { ($0["name"] as? String)?.caseInsensitiveCompare(name) == .orderedSame }?["value"] as? String) ?? ""
                    }
                    let milliseconds = Double((message["internalDate"] as? String) ?? "") ?? 0
                    let item = MailItem(
                        id: "\(account)|\(id)", account: account,
                        sender: GmailAPI.senderName(header("From")),
                        subject: header("Subject").isEmpty ? CheckerPlusReader.noSubject : header("Subject"),
                        date: Date(timeIntervalSince1970: milliseconds / 1000)
                    )
                    cache[item.id] = item
                    loaded.append(item)
                }
            }
            if cache.count > 500 { cache = cache.filter { entry in loaded.contains { $0.id == entry.key } } }
            itemsByAccount[account] = loaded
            unreadByAccount[account] = unread
            accountProblems[account] = nil
        } catch GmailError.needsReconnect {
            accountProblems[account] = loc("\(account): needs reconnecting.", "\(account): hay que volver a conectarla.")
            itemsByAccount[account] = []
            unreadByAccount[account] = 0
        } catch GmailError.network {
            accountProblems[account] = loc("\(account): offline.", "\(account): sin conexión.")
        } catch GmailError.http(let status) {
            accountProblems[account] = loc("\(account): Gmail replied \(status).", "\(account): Gmail respondió \(status).")
            Diagnostics.log("gmail http \(status)")
        } catch {
            accountProblems[account] = loc("\(account): unexpected reply from Gmail.", "\(account): respuesta inesperada de Gmail.")
        }
        hasLoaded = true
        publish()
    }

    private func publish() {
        recomputeFilteredGroups()
        if sourceProblem != nil { sourceProblem = nil }
    }
}

import Foundation
import CryptoKit

/// A JavaScript value as Firefox stores it (SpiderMonkey structured clone).
nonisolated indirect enum JSValue {
    case null, bool(Bool), number(Double), string(String), date(Double)
    case array([JSValue]), object([String: JSValue]), buffer(Data)

    private static let isoLock = NSLock()
    private nonisolated(unsafe) static let isoBasic = ISO8601DateFormatter()
    private nonisolated(unsafe) static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    subscript(key: String) -> JSValue? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }
    var string: String? { if case .string(let v) = self { return v }; return nil }
    var number: Double? { if case .number(let v) = self { return v }; return nil }
    var items: [JSValue]? { if case .array(let v) = self { return v }; return nil }
    var data: Data? { if case .buffer(let v) = self { return v }; return nil }
    var time: Date? {
        switch self {
        case .date(let ms), .number(let ms): return ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil
        case .string(let text):
            Self.isoLock.lock()
            defer { Self.isoLock.unlock() }
            return Self.isoBasic.date(from: text) ?? Self.isoFractional.date(from: text)
        default: return nil
        }
    }
}

/// Decoders for the on-disk formats of Firefox's IndexedDB: Snappy-compressed structured clones.
nonisolated enum FirefoxStorage {
    struct Malformed: Error {}

    /// Raw Snappy block decompression.
    static func unsnappy(_ input: Data) throws -> Data {
        let bytes = [UInt8](input)
        var index = 0
        while index < bytes.count, bytes[index] >= 128 { index += 1 }
        index += 1
        var output = [UInt8]()
        output.reserveCapacity(bytes.count * 3)
        func need(_ count: Int) throws { if index + count > bytes.count { throw Malformed() } }
        while index < bytes.count {
            let tag = bytes[index]
            index += 1
            var length: Int, offset = 0
            switch tag & 3 {
            case 0:
                length = Int(tag >> 2)
                if length >= 60 {
                    let extra = length - 59
                    try need(extra)
                    length = 0
                    for byte in 0..<extra { length |= Int(bytes[index + byte]) << (8 * byte) }
                    index += extra
                }
                length += 1
                try need(length)
                output.append(contentsOf: bytes[index..<(index + length)])
                index += length
                continue
            case 1:
                try need(1)
                length = Int((tag >> 2) & 7) + 4
                offset = Int(tag >> 5) << 8 | Int(bytes[index])
                index += 1
            case 2:
                try need(2)
                length = Int(tag >> 2) + 1
                offset = Int(bytes[index]) | Int(bytes[index + 1]) << 8
                index += 2
            default:
                try need(4)
                length = Int(tag >> 2) + 1
                offset = Int(bytes[index]) | Int(bytes[index + 1]) << 8 | Int(bytes[index + 2]) << 16 | Int(bytes[index + 3]) << 24
                index += 4
            }
            guard offset > 0, offset <= output.count else { throw Malformed() }
            for _ in 0..<length { output.append(output[output.count - offset]) }
        }
        return Data(output)
    }

    /// Reads one structured-clone value.
    static func decode(_ data: Data) throws -> JSValue {
        var reader = Reader(bytes: [UInt8](data))
        return try reader.value(depth: 0)
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        mutating func word() throws -> UInt64 {
            guard index + 8 <= bytes.count else { throw Malformed() }
            var value: UInt64 = 0
            for byte in 0..<8 { value |= UInt64(bytes[index + byte]) << (8 * UInt64(byte)) }
            index += 8
            return value
        }

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, index + count <= bytes.count else { throw Malformed() }
            let slice = bytes[index..<(index + count)]
            index += (count + 7) / 8 * 8
            return slice
        }

        mutating func string(_ info: UInt32) throws -> String {
            let count = Int(info & 0x7FFF_FFFF)
            if info >> 31 == 1 {
                return String(decoding: try take(count).map { UInt16($0) }, as: UTF16.self)
            }
            let raw = try take(count * 2)
            var units = [UInt16]()
            units.reserveCapacity(count)
            var cursor = raw.startIndex
            while cursor + 1 < raw.endIndex {
                units.append(UInt16(raw[cursor]) | UInt16(raw[cursor + 1]) << 8)
                cursor += 2
            }
            return String(decoding: units, as: UTF16.self)
        }

        mutating func value(depth: Int) throws -> JSValue {
            guard depth < 64 else { throw Malformed() }
            let raw = try word()
            let tag = UInt32(raw >> 32), info = UInt32(raw & 0xFFFF_FFFF)
            if tag == 0xFFF1_0000 { return try value(depth: depth) } // header
            if tag < 0xFFF0_0000 { return .number(Double(bitPattern: raw)) }
            switch tag {
            case 0xFFFF_0000, 0xFFFF_0001: return .null
            case 0xFFFF_0002: return .bool(info != 0)
            case 0xFFFF_0003: return .number(Double(Int32(bitPattern: info)))
            case 0xFFFF_0004: return .string(try string(info))
            case 0xFFFF_0005: return .date(Double(bitPattern: try word()))
            case 0xFFFF_0007, 0xFFFF_0008:
                var fields: [String: JSValue] = [:]
                var list: [(Int, JSValue)] = []
                while true {
                    let keyWord = try word()
                    let keyTag = UInt32(keyWord >> 32), keyInfo = UInt32(keyWord & 0xFFFF_FFFF)
                    if keyTag == 0xFFFF_0013 { break }
                    if keyTag == 0xFFFF_0003 {
                        list.append((Int(keyInfo), try value(depth: depth + 1)))
                    } else if keyTag == 0xFFFF_0004 {
                        fields[try string(keyInfo)] = try value(depth: depth + 1)
                    } else {
                        throw Malformed()
                    }
                }
                return tag == 0xFFFF_0007 ? .array(list.sorted { $0.0 < $1.0 }.map(\.1)) : .object(fields)
            case 0xFFFF_001F: // ArrayBuffer
                let count = Int(try word())
                return .buffer(Data(try take(count)))
            case 0xFFFF_0020: // typed array: element count, buffer, byte offset
                _ = try word()
                let inner = try value(depth: depth + 1)
                _ = try word()
                return inner
            default:
                throw Malformed()
            }
        }
    }
}

nonisolated struct CheckerPlusAccount: Sendable, Equatable {
    var email: String
    var unread: Int
    var items: [MailItem]
    var updated: Date?
    var hasError: Bool
}

nonisolated enum CheckerPlusState: Sendable, Equatable {
    case ok([CheckerPlusAccount])
    case notInstalled
    /// The extension changed how it stores its data.
    case formatChanged(String)
}

/// Reads the unread mail that the "Checker Plus for Gmail" Firefox extension already keeps on
/// this Mac, so the dashboard needs no Google sign-in of its own. Strictly read-only, on a
/// private copy of the extension's database. The extension encrypts its cached mail with a key
/// stored next to it; only that mail cache is decrypted, never its Google tokens.
nonisolated enum CheckerPlusReader {
    static let extensionID = "checkerplusforgmail@jasonsavard.com"

    /// The extension's IndexedDB file in each Firefox profile that has it.
    static func databases() -> [URL] {
        let manager = FileManager.default
        let profiles = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Firefox/Profiles")
        var found: [URL] = []
        for profile in (try? manager.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil)) ?? [] {
            guard let prefs = try? String(contentsOf: profile.appendingPathComponent("prefs.js"), encoding: .utf8),
                  let line = prefs.split(separator: "\n").first(where: { $0.contains("extensions.webextensions.uuids") }),
                  let range = line.range(of: "\(extensionID)\\\":\\\"") else { continue }
            let uuid = String(line[range.upperBound...].prefix(36))
            let storage = profile.appendingPathComponent("storage/default")
            for folder in (try? manager.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil)) ?? []
            where folder.lastPathComponent.hasPrefix("moz-extension+++\(uuid)") {
                let idb = folder.appendingPathComponent("idb")
                for file in (try? manager.contentsOfDirectory(at: idb, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "sqlite" {
                    found.append(file)
                }
            }
        }
        return found
    }

    private static func hasValue(_ value: JSValue?) -> Bool {
        guard let value else { return false }
        if case .null = value { return false }
        return true
    }

    private static func idbKey(_ name: String) -> Data {
        Data([0x30] + name.utf8.map { $0 &+ 1 })
    }

    static func read(limit: Int) -> CheckerPlusState {
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent("Glanceify-checkerplus", isDirectory: true)
        try? manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        var combinedByEmail: [String: CheckerPlusAccount] = [:]
        var emailOrder: [String] = []
        var lastIssue: CheckerPlusState?

        for (index, source) in databases().enumerated() {
            // Firefox holds an exclusive lock, so work on a copy (database plus its WAL).
            let copy = scratch.appendingPathComponent("settings-\(index).sqlite")
            for suffix in ["", "-wal", "-shm"] { try? manager.removeItem(atPath: copy.path + suffix) }
            guard (try? manager.copyItem(at: source, to: copy)) != nil else { continue }
            try? manager.copyItem(atPath: source.path + "-wal", toPath: copy.path + "-wal")
            defer { for suffix in ["", "-wal", "-shm"] { try? manager.removeItem(atPath: copy.path + suffix) } }
            guard let reader = try? SQLiteReader(path: copy.path),
                  let stores = reader.rows("SELECT id FROM object_store WHERE name = 'settings'"), let store = stores.first?["id"]?.int else { continue }
            func load(_ name: String) -> JSValue? {
                let hex = idbKey(name).map { String(format: "%02x", $0) }.joined()
                guard let blob = reader.rows("SELECT data FROM object_data WHERE object_store_id = \(store) AND key = x'\(hex)'")?.first?["data"]?.data,
                      let raw = try? FirefoxStorage.unsnappy(blob), let value = try? FirefoxStorage.decode(raw) else { return nil }
                return value["value"] ?? value
            }
            guard let accounts = load("accounts")?.items else {
                lastIssue = .formatChanged(locOffMain("account list not found", "no se encontró la lista de cuentas"))
                continue
            }
            let key = load("_aesGcmExportedKey")?.data
            let nonce = load("_aesGcmIv")?.data
            var profileHadError = false
            var profileAccounts: [CheckerPlusAccount] = []
            for account in accounts {
                guard let email = account["email"]?.string else { continue }
                var items: [MailItem] = []
                if let sealed = account["mails"]?.data, sealed.count > 16 {
                    guard let key, let nonce, let mails = decrypt(sealed, key: key, nonce: nonce) else {
                        lastIssue = .formatChanged(locOffMain("couldn't open the mail list", "no se pudo abrir la lista de correos"))
                        profileHadError = true
                        break
                    }
                    items = mails.prefix(limit).compactMap { mail in item(mail, account: email) }
                }
                profileAccounts.append(CheckerPlusAccount(
                    email: email, unread: Int(account["unreadCount"]?.number ?? 0), items: items,
                    updated: account["lastSuccessfulMailUpdate"]?.time, hasError: hasValue(account["error"])
                ))
            }
            guard !profileHadError else { continue }
            for parsed in profileAccounts {
                if let existing = combinedByEmail[parsed.email] {
                    let existingDate = existing.updated ?? .distantPast
                    let incomingDate = parsed.updated ?? .distantPast
                    if incomingDate > existingDate {
                        combinedByEmail[parsed.email] = parsed
                    }
                } else {
                    emailOrder.append(parsed.email)
                    combinedByEmail[parsed.email] = parsed
                }
            }
        }
        if !emailOrder.isEmpty {
            return .ok(emailOrder.compactMap { combinedByEmail[$0] })
        }
        return lastIssue ?? .notInstalled
    }

    /// WebCrypto AES-GCM output is ciphertext followed by a 16-byte tag. The plain text is
    /// either JSON or another structured clone.
    private static func decrypt(_ sealed: Data, key: Data, nonce: Data) -> [JSValue]? {
        guard let gcmNonce = try? AES.GCM.Nonce(data: nonce),
              let box = try? AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)) else { return nil }
        if let json = try? JSONSerialization.jsonObject(with: plain) {
            return (json as? [Any])?.map(convert)
        }
        return (try? FirefoxStorage.decode(plain))?.items
    }

    private static func convert(_ json: Any) -> JSValue {
        switch json {
        case let text as String: return .string(text)
        case let number as NSNumber: return .number(number.doubleValue)
        case let list as [Any]: return .array(list.map(convert))
        case let fields as [String: Any]: return .object(fields.mapValues(convert))
        default: return .null
        }
    }

    /// Placeholders shown when a mail lacks a sender or subject (both languages are recognised as missing).
    static var noSender: String { locOffMain("(no sender)", "(sin remitente)") }
    static var noSubject: String { locOffMain("(no subject)", "(sin asunto)") }
    static func isPlaceholder(_ text: String) -> Bool {
        ["(no sender)", "(sin remitente)", "(no subject)", "(sin asunto)"].contains(text)
    }

    private static func item(_ mail: JSValue, account: String) -> MailItem? {
        guard let id = mail["id"]?.string ?? mail["threadId"]?.string else { return nil }
        let message = mail["messages"]?.items?.last
        let from = message?["from"] ?? mail["from"]
        let sender = mail["authorName"]?.string ?? from?["name"]?.string ?? from?["email"]?.string ?? mail["authorMail"]?.string ?? noSender
        let date = mail["issued"]?.time ?? mail["date"]?.time ?? message?["date"]?.time ?? .distantPast
        let rawSnippet = (mail["summary"]?.string ?? mail["content"]?.string ?? message?["snippet"]?.string ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return MailItem(
            id: "\(account)|\(id)", account: account, sender: sender.isEmpty ? (mail["authorMail"]?.string ?? noSender) : sender,
            subject: (mail["title"]?.string).flatMap { $0.isEmpty ? nil : $0 } ?? noSubject, date: date,
            snippet: String(rawSnippet.prefix(320))
        )
    }

    /// Prints the shape of what was read (names and counts only): `--checkerplus-selftest`.
    static func selfTest() {
        print("bases encontradas:", databases().count)
        switch read(limit: 5) {
        case .notInstalled: print("extensión no encontrada")
        case .formatChanged(let why): print("formato cambiado:", why)
        case .ok(let accounts):
            for (index, account) in accounts.enumerated() {
                let dated = account.items.filter { $0.date > .distantPast }.count
                let named = account.items.filter { !isPlaceholder($0.sender) }.count
                let titled = account.items.filter { !isPlaceholder($0.subject) }.count
                print("cuenta \(index): sin leer=\(account.unread) leídos=\(account.items.count) con fecha=\(dated) con remitente=\(named) con asunto=\(titled) error=\(account.hasError) actualizada=\(account.updated != nil)")
            }
        }
    }
}

import Foundation

nonisolated enum MessageService: String, Sendable {
    case imessage, whatsapp

    var title: String { self == .imessage ? "iMessage" : "WhatsApp" }
}

nonisolated struct UnreadMessage: Identifiable, Equatable, Sendable {
    var id: String
    var service: MessageService
    var sender: String
    /// Group name when the message came through a group chat.
    var group: String?
    var text: String
    var fullText: String = ""
    var handle: String = ""
    var date: Date
    var unreadInChat: Int
}

nonisolated enum SourceHealth: Equatable, Sendable {
    case ok
    case notInstalled
    case needsFullDiskAccess
    /// The app changed its database; these columns are missing.
    case schemaChanged([String])
    case busy
}

nonisolated struct SourceResult: Equatable, Sendable {
    var service: MessageService
    var health: SourceHealth
    var messages: [UnreadMessage] = []
    /// Muted chats with unread messages, counted apart.
    var mutedChats = 0
}

/// One local message store, read-only. Each source reports its own health, so a broken one
/// never takes the widget down. Sources never send anything and never mark anything as read.
nonisolated protocol MessageSource: Sendable {
    var service: MessageService { get }
    /// Files to watch for changes.
    var watchedPaths: [String] { get }
    func fetch(includeMuted: Bool) -> SourceResult
}

nonisolated private func firstLine(_ text: String?) -> String {
    guard let text else { return "" }
    let cleaned = text.replacingOccurrences(of: "\u{FFFC}", with: "")
    let line = cleaned.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    return String(line.trimmingCharacters(in: .whitespaces).prefix(200))
}

nonisolated private func cleanFullBody(_ text: String?) -> String {
    guard let text else { return "" }
    return text.replacingOccurrences(of: "\u{FFFC}", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

nonisolated struct WhatsAppSource: MessageSource {
    let service = MessageService.whatsapp
    private var path: String { NSHomeDirectory() + "/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite" }
    var watchedPaths: [String] { [path, path + "-wal"] }

    private static let required: [String: [String]] = [
        "ZWACHATSESSION": ["Z_PK", "ZCONTACTJID", "ZPARTNERNAME", "ZSESSIONTYPE", "ZUNREADCOUNT", "ZARCHIVED", "ZHIDDEN", "ZREMOVED"],
        "ZWAMESSAGE": ["Z_PK", "ZCHATSESSION", "ZISFROMME", "ZMESSAGETYPE", "ZMESSAGEDATE", "ZTEXT", "ZGROUPMEMBER", "ZSORT"],
        "ZWAGROUPMEMBER": ["Z_PK", "ZFIRSTNAME", "ZCONTACTNAME", "ZMEMBERJID"],
        "ZWAPROFILEPUSHNAME": ["ZJID", "ZPUSHNAME"],
        "ZWACHATPUSHCONFIG": ["ZJID", "ZMUTEDUNTIL"],
    ]

    private static let mutedClause = "(pc.ZMUTEDUNTIL IS NOT NULL AND pc.ZMUTEDUNTIL >= (strftime('%s','now') - 978307200))"
    private static let chatFilter = """
        s.ZUNREADCOUNT <> 0 AND s.ZSESSIONTYPE IN (0, 1) AND s.ZARCHIVED = 0 AND s.ZHIDDEN = 0 AND s.ZREMOVED = 0
        """

    func fetch(includeMuted: Bool) -> SourceResult {
        var result = SourceResult(service: service, health: .ok)
        let reader: SQLiteReader
        do {
            reader = try SQLiteReader(path: path)
        } catch SQLiteReader.OpenFailure.missing {
            result.health = .notInstalled
            return result
        } catch SQLiteReader.OpenFailure.permission {
            result.health = .needsFullDiskAccess
            return result
        } catch {
            result.health = .busy
            return result
        }
        var missing: [String] = []
        for (table, columns) in Self.required {
            let present = reader.columns(of: table)
            missing += columns.filter { !present.contains($0) }.map { "\(table).\($0)" }
        }
        guard missing.isEmpty else {
            result.health = .schemaChanged(missing.sorted())
            return result
        }
        // Cheap gate first: most of the time nothing is unread.
        guard let counts = reader.rows("""
            SELECT SUM(CASE WHEN \(Self.mutedClause) THEN 1 ELSE 0 END) AS muted, COUNT(*) AS total
            FROM ZWACHATSESSION s LEFT JOIN ZWACHATPUSHCONFIG pc ON pc.ZJID = s.ZCONTACTJID
            WHERE \(Self.chatFilter)
            """)?.first else {
            result.health = .busy
            return result
        }
        let muted = Int(counts["muted"]?.int ?? 0), total = Int(counts["total"]?.int ?? 0)
        result.mutedChats = includeMuted ? 0 : muted
        guard total - (includeMuted ? 0 : muted) > 0 else { return result }

        let sql = """
            WITH chats AS (
              SELECT s.Z_PK AS chat_pk, s.ZCONTACTJID AS contact_jid, s.ZPARTNERNAME AS chat_name, s.ZSESSIONTYPE AS session_type, s.ZUNREADCOUNT AS unread
              FROM ZWACHATSESSION s LEFT JOIN ZWACHATPUSHCONFIG pc ON pc.ZJID = s.ZCONTACTJID
              WHERE \(Self.chatFilter) \(includeMuted ? "" : "AND NOT \(Self.mutedClause)")
            ), ranked AS (
              SELECT c.*, m.Z_PK AS msg_pk, m.ZMESSAGETYPE AS msg_type, m.ZMESSAGEDATE AS msg_date, m.ZTEXT AS body, m.ZGROUPMEMBER AS gm_pk,
                     ROW_NUMBER() OVER (PARTITION BY c.chat_pk ORDER BY m.ZSORT DESC) AS rn
              FROM chats c JOIN ZWAMESSAGE m ON m.ZCHATSESSION = c.chat_pk
              WHERE m.ZISFROMME = 0 AND m.ZMESSAGETYPE IN (0,1,2,3,4,5,7,8,11,15)
                AND m.ZMESSAGEDATE > (strftime('%s','now') - 978307200) - 30*86400
            )
            SELECT r.chat_pk, r.contact_jid, r.chat_name, r.session_type, r.unread, r.msg_pk, r.msg_type, r.msg_date + 978307200 AS unix_ts,
                   CASE WHEN r.session_type = 1
                        THEN COALESCE(NULLIF(gm.ZFIRSTNAME,''), NULLIF(gm.ZCONTACTNAME,''), pn.ZPUSHNAME, gm.ZMEMBERJID)
                        ELSE r.chat_name END AS sender_name,
                   substr(r.body, 1, 1200) AS body
            FROM ranked r
            LEFT JOIN ZWAGROUPMEMBER gm ON gm.Z_PK = r.gm_pk
            LEFT JOIN ZWAPROFILEPUSHNAME pn ON pn.ZJID = gm.ZMEMBERJID
            WHERE r.rn <= MIN(MAX(r.unread, 1), 3)
            ORDER BY r.msg_date DESC LIMIT 40
            """
        guard let rows = reader.rows(sql) else {
            result.health = .busy
            return result
        }
        let placeholders: [Int64: String] = [
            1: locOffMain("Photo", "Foto"), 2: "Video", 3: "Audio", 5: locOffMain("Location", "Ubicación"),
            8: locOffMain("Document", "Documento"), 11: "GIF", 15: "Sticker",
        ]
        result.messages = rows.compactMap { row in
            guard let key = row["msg_pk"]?.int, let stamp = row["unix_ts"]?.double else { return nil }
            let isGroup = row["session_type"]?.int == 1
            let chat = row["chat_name"]?.string ?? "WhatsApp"
            let rawBody = row["body"]?.string
            var text = firstLine(rawBody)
            var full = cleanFullBody(rawBody)
            if text.isEmpty {
                let fallback = placeholders[row["msg_type"]?.int ?? 0] ?? locOffMain("Message", "Mensaje")
                text = fallback
                if full.isEmpty { full = fallback }
            }
            return UnreadMessage(
                id: "wa-\(key)", service: .whatsapp,
                sender: isGroup ? (row["sender_name"]?.string ?? chat) : chat,
                group: isGroup ? chat : nil, text: text,
                fullText: full,
                handle: row["contact_jid"]?.string ?? "",
                date: Date(timeIntervalSince1970: stamp),
                unreadInChat: max(1, Int(abs(row["unread"]?.int ?? 1)))
            )
        }
        return result
    }
}

nonisolated struct IMessageSource: MessageSource {
    let service = MessageService.imessage
    private var path: String { NSHomeDirectory() + "/Library/Messages/chat.db" }
    var watchedPaths: [String] { [path, path + "-wal"] }
    /// handle (phone or mail) -> contact name, when Contacts access was granted.
    let names: [String: String]

    private static let required: [String: [String]] = [
        "message": ["ROWID", "text", "attributedBody", "handle_id", "date", "is_from_me", "is_read", "is_finished", "item_type", "is_system_message", "associated_message_type"],
        "chat": ["ROWID", "chat_identifier", "display_name", "is_archived"],
        "handle": ["ROWID", "id"],
        "chat_message_join": ["chat_id", "message_id"],
    ]

    static func normalize(_ handle: String) -> String {
        if handle.contains("@") { return handle.lowercased() }
        return String(handle.filter(\.isNumber).suffix(9))
    }

    func fetch(includeMuted: Bool) -> SourceResult {
        var result = SourceResult(service: service, health: .ok)
        let reader: SQLiteReader
        do {
            reader = try SQLiteReader(path: path)
        } catch SQLiteReader.OpenFailure.missing {
            result.health = .notInstalled
            return result
        } catch SQLiteReader.OpenFailure.permission {
            result.health = .needsFullDiskAccess
            return result
        } catch {
            result.health = .busy
            return result
        }
        var missing: [String] = []
        var present: [String: Set<String>] = [:]
        for (table, columns) in Self.required {
            present[table] = reader.columns(of: table)
            missing += columns.filter { !(present[table]?.contains($0) ?? false) }.map { "\(table).\($0)" }
        }
        guard missing.isEmpty else {
            result.health = .schemaChanged(missing.sorted())
            return result
        }
        // Optional columns are only used when this macOS has them.
        let chatColumns = present["chat"] ?? []
        let messageColumns = present["message"] ?? []
        var chatFilter = "c.is_archived = 0"
        if chatColumns.contains("is_filtered") { chatFilter += " AND COALESCE(c.is_filtered, 0) != 2" }
        if chatColumns.contains("is_blackholed") { chatFilter += " AND COALESCE(c.is_blackholed, 0) = 0" }
        let attachments = messageColumns.contains("cache_has_attachments") ? "m.cache_has_attachments" : "0"

        // Dates are nanoseconds since 2001 on current systems, seconds on very old rows.
        let cutoff = Int64((Date().timeIntervalSinceReferenceDate - 30 * 86_400) * 1_000_000_000)
        let sql = """
            WITH unread AS (
              SELECT m.ROWID AS msg_id, cmj.chat_id, m.handle_id, m.date, m.text, m.attributedBody, \(attachments) AS has_attachments,
                     ROW_NUMBER() OVER (PARTITION BY cmj.chat_id ORDER BY m.date DESC, m.ROWID DESC) AS rn,
                     COUNT(*) OVER (PARTITION BY cmj.chat_id) AS unread_in_chat
              FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
              WHERE m.is_read = 0 AND m.is_from_me = 0 AND m.is_finished = 1 AND m.item_type = 0
                AND m.is_system_message = 0 AND m.associated_message_type = 0 AND m.date > ?1
            )
            SELECT u.msg_id, c.chat_identifier, c.display_name, u.unread_in_chat, h.id AS sender_handle,
                   CASE WHEN u.date > 100000000000 THEN u.date / 1000000000 ELSE u.date END + 978307200 AS unix_ts,
                   u.text, u.attributedBody, u.has_attachments
            FROM unread u JOIN chat c ON c.ROWID = u.chat_id LEFT JOIN handle h ON h.ROWID = u.handle_id
            WHERE u.rn <= 3 AND \(chatFilter)
            ORDER BY u.date DESC LIMIT 40
            """
        guard let rows = reader.rows(sql, [cutoff]) else {
            result.health = .busy
            return result
        }
        result.messages = rows.compactMap { row in
            guard let key = row["msg_id"]?.int, let stamp = row["unix_ts"]?.double else { return nil }
            let rawText = row["text"]?.string
            var text = firstLine(rawText)
            var full = cleanFullBody(rawText)
            if let blob = row["attributedBody"]?.data {
                let decoded = TypedStream.firstString(in: blob)
                if text.isEmpty { text = firstLine(decoded) }
                if full.isEmpty { full = cleanFullBody(decoded) }
            }
            if text.isEmpty {
                let fallback = row["has_attachments"]?.int == 1 ? locOffMain("Attachment", "Adjunto") : locOffMain("Message", "Mensaje")
                text = fallback
                if full.isEmpty { full = fallback }
            }
            let handle = row["sender_handle"]?.string ?? row["chat_identifier"]?.string ?? "iMessage"
            let group = row["display_name"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            let chatHandle = group != nil ? (row["chat_identifier"]?.string ?? handle) : handle
            return UnreadMessage(
                id: "im-\(key)", service: .imessage,
                sender: names[Self.normalize(handle)] ?? handle, group: group, text: text,
                fullText: full,
                handle: chatHandle,
                date: Date(timeIntervalSince1970: stamp),
                unreadInChat: Int(row["unread_in_chat"]?.int ?? 1)
            )
        }
        return result
    }
}

import Foundation
import SQLite3

/// Read-only access to another app's live SQLite database. Never writes, never checkpoints,
/// and never leaves a statement open (that would block the owner from trimming its WAL).
nonisolated final class SQLiteReader {
    nonisolated enum Value {
        case null, integer(Int64), real(Double), text(String), blob(Data)

        var int: Int64? { if case .integer(let v) = self { return v }; if case .real(let v) = self { return Int64(v) }; return nil }
        var double: Double? { if case .real(let v) = self { return v }; if case .integer(let v) = self { return Double(v) }; return nil }
        var string: String? { if case .text(let v) = self { return v }; return nil }
        var data: Data? { if case .blob(let v) = self { return v }; return nil }
    }

    nonisolated enum OpenFailure: Error { case missing, permission, other(Int32) }

    private var handle: OpaquePointer?

    init(path: String) throws {
        // Tell "not there" from "not allowed" before SQLite blurs the two.
        let fd = open(path, O_RDONLY)
        if fd < 0 {
            throw errno == ENOENT ? OpenFailure.missing : OpenFailure.permission
        }
        close(fd)
        let result = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard result == SQLITE_OK, handle != nil else {
            sqlite3_close(handle)
            handle = nil
            throw result == SQLITE_AUTH || result == SQLITE_PERM ? OpenFailure.permission : OpenFailure.other(result)
        }
        sqlite3_busy_timeout(handle, 250)
        sqlite3_exec(handle, "PRAGMA query_only=ON; PRAGMA cache_size=-1024; PRAGMA mmap_size=0;", nil, nil, nil)
    }

    deinit { sqlite3_close(handle) }

    /// Runs a SELECT to completion. Returns nil on any SQLite error.
    func rows(_ sql: String, _ bindings: [Int64] = []) -> [[String: Value]]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_stmt_readonly(statement) != 0 else { return nil }
        for (index, value) in bindings.enumerated() { sqlite3_bind_int64(statement, Int32(index + 1), value) }
        var result: [[String: Value]] = []
        let columns = sqlite3_column_count(statement)
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { return nil }
            var row: [String: Value] = [:]
            for column in 0..<columns {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row[name] = .integer(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(statement, column))
                case SQLITE_TEXT: row[name] = sqlite3_column_text(statement, column).map { .text(String(cString: $0)) } ?? .null
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, column))
                    row[name] = sqlite3_column_blob(statement, column).map { .blob(Data(bytes: $0, count: count)) } ?? .null
                default: row[name] = .null
                }
            }
            result.append(row)
        }
        return result
    }

    /// Column names of a table (empty when the table does not exist).
    func columns(of table: String) -> Set<String> {
        Set((rows("SELECT name FROM pragma_table_info('\(table)')") ?? []).compactMap { $0["name"]?.string })
    }
}

/// Extracts the text of a Messages `attributedBody` blob (a typedstream archive of an
/// NSAttributedString) without unarchiving it: the first string payload is the message text.
nonisolated enum TypedStream {
    static func firstString(in data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.count > 16, bytes[0] == 0x04, bytes[1] == 0x0B,
              String(bytes: bytes[2..<13], encoding: .ascii) == "streamtyped" else { return nil }
        for marker in ["NSMutableString", "NSString"] {
            let pattern = Array(marker.utf8)
            var index = 13
            while index + pattern.count < bytes.count {
                if bytes[index] == pattern[0], Array(bytes[index..<(index + pattern.count)]) == pattern {
                    var cursor = index + pattern.count
                    let limit = min(bytes.count, cursor + 64)
                    while cursor < limit, bytes[cursor] != 0x2B { cursor += 1 }
                    guard cursor < limit else { break }
                    cursor += 1
                    guard let (length, start) = readLength(bytes, cursor), start + length <= bytes.count else { break }
                    return String(bytes: bytes[start..<(start + length)], encoding: .utf8)
                }
                index += 1
            }
        }
        return nil
    }

    private static func readLength(_ bytes: [UInt8], _ index: Int) -> (Int, Int)? {
        guard index < bytes.count else { return nil }
        switch bytes[index] {
        case 0x81:
            guard index + 2 < bytes.count else { return nil }
            return (Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8, index + 3)
        case 0x82:
            guard index + 4 < bytes.count else { return nil }
            return (Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]) << 16 | Int(bytes[index + 4]) << 24, index + 5)
        case 0x83...0xFF:
            return nil
        default:
            return (Int(bytes[index]), index + 1)
        }
    }
}

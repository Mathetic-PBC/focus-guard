import Foundation
import SQLite3

/// A text this Mac received, as Messages stored it.
public struct IncomingMessage: Equatable, Sendable {
    /// As stored, e.g. "+14155550132" or an email address; not normalised.
    public let handle: String
    public let text: String
    public let date: Date

    public init(handle: String, text: String, date: Date) {
        self.handle = handle
        self.text = text
        self.date = date
    }
}

public enum ChatDBError: Error, Equatable, Sendable {
    /// The file is missing, macOS refused it (Messages' folder needs Full Disk
    /// Access), or it is not a database. Carries SQLite's own words.
    case cannotOpen(String)
    /// The file opened but did not answer as a Messages database would.
    case queryFailed(String)
}

/// Reading the Messages database (`~/Library/Messages/chat.db`) to see whether a
/// friend has answered. Only ever read: the file is opened read-only, which
/// SQLite allows alongside Messages writing to it in WAL mode, and replies that
/// are still in the write-ahead log are seen too.
public enum ChatDB {
    /// Messages received (is_from_me = 0) after `since`, oldest first. Opens the file read-only and never writes.
    ///
    /// A message whose text cannot be read (a photo alone, a sticker, an
    /// unsent message) is left out, since it cannot be a YES.
    public static func incoming(at url: URL, since: Date) throws -> [IncomingMessage] {
        let sql = """
            SELECT handle.id, message.text, message.attributedBody, message.date
            FROM message JOIN handle ON message.handle_id = handle.ROWID
            WHERE message.is_from_me = 0 AND message.date > ?
            ORDER BY message.date, message.ROWID
            """
        var messages: [IncomingMessage] = []
        try withDatabase(at: url) { database in
            try forEachRow(database, sql, binding: [appleTime(from: since)]) { row in
                guard let handle = columnText(row, 0) else { return }
                let date = Self.date(fromAppleTime: sqlite3_column_int64(row, 3))
                // Rows from before 2017 store seconds rather than nanoseconds, so
                // the SQL comparison alone can let an old row through.
                guard date > since else { return }
                var text = columnText(row, 1)
                if text?.isEmpty ?? true, let body = columnData(row, 2) {
                    text = Self.text(fromAttributedBody: body)
                }
                guard let text, !text.isEmpty else { return }
                messages.append(IncomingMessage(handle: handle, text: text, date: date))
            }
        }
        return messages
    }

    /// Handles that belong to this Mac's own Messages account(s).
    ///
    /// The numbers and addresses messages were sent to or from on this Mac,
    /// with the "E:" or "P:" Messages puts in front of account names removed.
    /// Given as stored; `FriendBook.isOwn` compares them in any formatting.
    public static func ownHandles(at url: URL) throws -> Set<String> {
        let queries = [
            "SELECT DISTINCT destination_caller_id FROM message WHERE destination_caller_id IS NOT NULL",
            "SELECT DISTINCT account FROM message WHERE account IS NOT NULL",
            "SELECT DISTINCT account_login FROM chat WHERE account_login IS NOT NULL",
        ]
        var handles = Set<String>()
        try withDatabase(at: url) { database in
            for sql in queries {
                try forEachRow(database, sql, binding: []) { row in
                    guard let value = columnText(row, 0) else { return }
                    let handle = FriendBook.bare(value)
                    if !handle.isEmpty { handles.insert(handle) }
                }
            }
        }
        return handles
    }

    /// The text of a message whose `text` column is NULL, taken from `attributedBody`.
    ///
    /// The blob is an NSAttributedString written by the old NSArchiver
    /// ("typedstream"). NSUnarchiver would read it, but raises an Objective-C
    /// exception on damaged bytes, which Swift cannot catch; so the string is
    /// picked out by hand. In the stream the class name "NSString" is followed
    /// by a few bytes of class bookkeeping, a "+" (the type code for a counted
    /// UTF-8 string), then the byte count: one byte below 0x80, or 0x81 and a
    /// little-endian UInt16, or 0x82 and a little-endian UInt32. Anything that
    /// does not fit that shape, or is not valid UTF-8, gives nil, as does an
    /// empty string.
    public static func text(fromAttributedBody data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard let markerStart = firstIndex(of: marker, in: bytes) else { return nil }

        // The "+" comes within a few bytes; in every blob seen it is 5 bytes on.
        let searchStart = markerStart + marker.count
        let searchEnd = min(bytes.count, searchStart + 16)
        guard searchStart < searchEnd,
              let plus = bytes[searchStart..<searchEnd].firstIndex(of: 0x2B) else { return nil }

        var cursor = plus + 1
        guard cursor < bytes.count else { return nil }
        let length: Int
        switch bytes[cursor] {
        case 0x81:
            guard cursor + 2 < bytes.count else { return nil }
            length = Int(bytes[cursor + 1]) | Int(bytes[cursor + 2]) << 8
            cursor += 3
        case 0x82:
            guard cursor + 4 < bytes.count else { return nil }
            length = Int(bytes[cursor + 1]) | Int(bytes[cursor + 2]) << 8
                | Int(bytes[cursor + 3]) << 16 | Int(bytes[cursor + 4]) << 24
            cursor += 5
        case let single where single < 0x80:
            length = Int(single)
            cursor += 1
        default:
            return nil
        }
        guard length > 0, length <= bytes.count - cursor else { return nil }
        return String(bytes: bytes[cursor..<(cursor + length)], encoding: .utf8)
    }

    /// chat.db stores dates as nanoseconds since 2001-01-01 (older rows: seconds).
    ///
    /// The two are told apart by size: 10^12 seconds is tens of thousands of
    /// years away, while 10^12 nanoseconds is the first 17 minutes of 2001.
    public static func date(fromAppleTime value: Int64) -> Date {
        let seconds = value.magnitude >= 1_000_000_000_000 ? Double(value) / 1_000_000_000 : Double(value)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// Nanoseconds form, for queries and fixtures. Dates too far off to fit
    /// (such as `Date.distantPast`) are pinned to the ends of Int64.
    public static func appleTime(from date: Date) -> Int64 {
        let nanoseconds = (date.timeIntervalSinceReferenceDate * 1_000_000_000).rounded()
        if nanoseconds.isNaN { return 0 }
        if nanoseconds >= Double(Int64.max) { return .max }
        if nanoseconds <= Double(Int64.min) { return .min }
        return Int64(nanoseconds)
    }

    /// True when `messages` holds a YES from the request's friend, received after it was sent.
    ///
    /// A YES that arrives once the request has expired does not count either,
    /// so a late reply found on a later check cannot unlock anything.
    public static func accepts(_ request: FriendRequest, messages: [IncomingMessage]) -> Bool {
        let friend = PhoneNumber.normalize(request.friendNumber) ?? request.friendNumber
        let deadline = request.sentAt.addingTimeInterval(FriendRequest.lifetime)
        return messages.contains { message in
            PhoneNumber.normalize(message.handle) == friend
                && message.date > request.sentAt
                && message.date < deadline
                && Reply.isYes(message.text)
        }
    }

    // MARK: - SQLite

    /// Opens the file read-only, hands the connection over, and closes it on every path.
    private static func withDatabase(at url: URL, _ body: (OpaquePointer) throws -> Void) throws {
        var handle: OpaquePointer?
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return SQLITE_CANTOPEN }
            return sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        }
        // sqlite3_open_v2 can hand back a connection even when it fails; it must be closed either way.
        defer { sqlite3_close(handle) }
        guard status == SQLITE_OK, let database = handle else {
            throw ChatDBError.cannotOpen(handle.map(errorMessage) ?? String(cString: sqlite3_errstr(status)))
        }
        // Messages may be mid-write; wait briefly instead of failing at once.
        sqlite3_busy_timeout(database, 1000)

        // SQLite opens lazily: a directory, a file that is not a database, or a
        // file macOS will not let us read only shows up on the first read. That
        // is a failure to open, not a failed query.
        var probe: OpaquePointer?
        let probeStatus = sqlite3_prepare_v2(database, "SELECT count(*) FROM sqlite_master", -1, &probe, nil)
        let stepStatus = probeStatus == SQLITE_OK ? sqlite3_step(probe) : probeStatus
        sqlite3_finalize(probe)
        guard stepStatus == SQLITE_ROW else { throw ChatDBError.cannotOpen(errorMessage(database)) }

        try body(database)
    }

    /// Runs `sql` with `binding` bound in order, calling `row` once per result row.
    private static func forEachRow(
        _ database: OpaquePointer, _ sql: String, binding: [Int64], _ row: (OpaquePointer) throws -> Void
    ) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            throw ChatDBError.queryFailed(errorMessage(database))
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in binding.enumerated() {
            guard sqlite3_bind_int64(statement, Int32(offset + 1), value) == SQLITE_OK else {
                throw ChatDBError.queryFailed(errorMessage(database))
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(statement)
            case SQLITE_DONE: return
            default: throw ChatDBError.queryFailed(errorMessage(database))
            }
        }
    }

    private static func errorMessage(_ database: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(database))
    }

    /// A text column as a String, or nil when it is NULL. Read by byte count, so
    /// a stray NUL inside the text does not cut it short.
    private static func columnText(_ row: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(row, column) else { return nil }
        let count = Int(sqlite3_column_bytes(row, column))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
    }

    private static func columnData(_ row: OpaquePointer, _ column: Int32) -> Data? {
        guard let pointer = sqlite3_column_blob(row, column) else { return nil }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(row, column)))
    }

    private static func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for start in 0...(haystack.count - needle.count) where haystack[start] == needle[0] {
            if haystack[start..<(start + needle.count)].elementsEqual(needle) { return start }
        }
        return nil
    }
}

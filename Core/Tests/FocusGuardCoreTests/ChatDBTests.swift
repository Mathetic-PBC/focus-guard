import AppKit
import SQLite3
import XCTest
@testable import FocusGuardCore

/// Reads a chat.db made here, in a temporary folder, with the columns the real
/// one has. Nothing touches ~/Library/Messages. Numbers are in the fictional
/// 555-01xx range.
final class ChatDBTests: XCTestCase {
    private let friend = Friend(id: "ada", name: "Ada", number: "+14155550177")
    private let sentAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("fg-chatdb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    private var request: FriendRequest {
        FriendRequest(id: "r1", friend: friend, category: "entertainment", minutes: 120, sentAt: sentAt)
    }

    // MARK: - Accepting a reply

    func testAYesFromTheFriendAfterTheRequestUnlocks() throws {
        XCTAssertTrue(try accepts([Row(handle: "+14155550177", text: "Yes!", after: 60)]))
    }

    func testAYesFromBeforeTheRequestDoesNot() throws {
        XCTAssertFalse(try accepts([Row(handle: "+14155550177", text: "YES", after: -60)]))
    }

    func testAYesFromSomeoneElseDoesNot() throws {
        XCTAssertFalse(try accepts([Row(handle: "+14155550199", text: "yes", after: 60)]))
        XCTAssertFalse(try accepts([Row(handle: "ada@example.com", text: "yes", after: 60)]))
    }

    func testAYesSentFromThisMacDoesNot() throws {
        XCTAssertFalse(try accepts([Row(handle: "+14155550177", text: "Yes", after: 60, fromMe: true)]))
    }

    func testANoDoesNot() throws {
        XCTAssertFalse(try accepts([Row(handle: "+14155550177", text: "no", after: 90)]))
        XCTAssertFalse(try accepts([Row(handle: "+14155550177", text: "yes please wait", after: 90)]))
    }

    func testAYesKeptOnlyInAttributedBodyUnlocks() throws {
        let row = Row(handle: "+14155550177", text: nil, body: archived("Yes 👍"), after: 120)
        XCTAssertTrue(try accepts([row]))
        // An empty text column is treated the same as NULL.
        XCTAssertTrue(try accepts([Row(handle: "+14155550177", text: "", body: archived("YES"), after: 120)]))
    }

    func testTheFriendStoredInAnotherFormattingStillCounts() throws {
        XCTAssertTrue(try accepts([Row(handle: "4155550177", text: "yes", after: 30)]))
        XCTAssertTrue(try accepts([Row(handle: "(415) 555-0177", text: "yes", after: 30)]))
    }

    func testAYesAfterTheRequestExpiredDoesNot() {
        let late = IncomingMessage(handle: friend.number, text: "yes", date: sentAt.addingTimeInterval(FriendRequest.lifetime))
        XCTAssertFalse(ChatDB.accepts(request, messages: [late]))
        let justInTime = IncomingMessage(handle: friend.number, text: "yes", date: sentAt.addingTimeInterval(FriendRequest.lifetime - 1))
        XCTAssertTrue(ChatDB.accepts(request, messages: [justInTime]))
        // At the very moment it was sent is not after it.
        XCTAssertFalse(ChatDB.accepts(request, messages: [IncomingMessage(handle: friend.number, text: "yes", date: sentAt)]))
    }

    func testOneYesAmongTheNoiseIsFound() throws {
        let rows = [
            Row(handle: "+14155550177", text: "YES", after: -60),
            Row(handle: "+14155550199", text: "yes", after: 10),
            Row(handle: "+14155550177", text: "Yes", after: 20, fromMe: true),
            Row(handle: "+14155550177", text: "no", after: 30),
            Row(handle: "+14155550177", text: nil, body: archived("Yes!"), after: 40),
        ]
        XCTAssertTrue(try accepts(rows))
        XCTAssertFalse(try accepts(Array(rows.dropLast())))
    }

    // MARK: - Reading incoming messages

    func testIncomingIsReceivedOnlyAfterSinceAndOldestFirst() throws {
        let url = try makeDatabase([
            Row(handle: "+14155550177", text: "third", after: 300),
            Row(handle: "+14155550177", text: "before", after: -10),
            Row(handle: "4155550177", text: "first", after: 10),
            Row(handle: "+14155550177", text: "mine", after: 20, fromMe: true),
            Row(handle: "+14155550199", text: nil, body: archived("second"), after: 200),
            Row(handle: "+14155550199", text: nil, body: nil, after: 250),  // a photo alone: no text
        ])
        let messages = try ChatDB.incoming(at: url, since: sentAt)
        XCTAssertEqual(messages.map(\.text), ["first", "second", "third"])
        XCTAssertEqual(messages.map(\.handle), ["4155550177", "+14155550199", "+14155550177"])
        XCTAssertEqual(messages[0].date.timeIntervalSince(sentAt), 10, accuracy: 0.001)
    }

    func testOldRowsStoredInSecondsAreReadAsDates() throws {
        // Before High Sierra, chat.db stored whole seconds since 2001.
        let url = try makeDatabase([])
        try execute(url, "INSERT INTO handle (ROWID, id, service) VALUES (1, '+14155550177', 'SMS')")
        try execute(url, "INSERT INTO message (guid, text, handle_id, is_from_me, date) VALUES ('old', 'old yes', 1, 0, 500000000)")
        let all = try ChatDB.incoming(at: url, since: .distantPast)
        XCTAssertEqual(all.map(\.text), ["old yes"])
        XCTAssertEqual(all[0].date, Date(timeIntervalSinceReferenceDate: 500_000_000))
        XCTAssertEqual(try ChatDB.incoming(at: url, since: sentAt), [])
    }

    func testRepliesStillInTheWriteAheadLogAreSeenAndTheFileIsNotWritten() throws {
        // Messages keeps chat.db open in WAL mode, so a fresh reply is often only in chat.db-wal.
        let url = folder.appendingPathComponent("chat.db")
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        try run(writer, "PRAGMA journal_mode=WAL")
        try run(writer, "PRAGMA wal_autocheckpoint=0")
        try createSchema(writer)
        try insert(writer, [Row(handle: "+14155550177", text: "hello", after: 5)])
        let mainFileBefore = try Data(contentsOf: url)

        XCTAssertEqual(try ChatDB.incoming(at: url, since: sentAt).map(\.text), ["hello"])
        try insert(writer, [Row(handle: "+14155550177", text: "YES", after: 60)])
        let messages = try ChatDB.incoming(at: url, since: sentAt)
        XCTAssertEqual(messages.map(\.text), ["hello", "YES"])
        XCTAssertTrue(ChatDB.accepts(request, messages: messages))

        XCTAssertEqual(try Data(contentsOf: url), mainFileBefore)
    }

    func testAMissingFileCannotBeOpened() {
        let missing = folder.appendingPathComponent("nowhere/chat.db")
        XCTAssertThrowsError(try ChatDB.incoming(at: missing, since: sentAt)) { error in
            guard case ChatDBError.cannotOpen = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try ChatDB.ownHandles(at: missing)) { error in
            guard case ChatDBError.cannotOpen = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path), "opening read-only must not create the file")
    }

    func testAFileThatIsNotADatabaseCannotBeOpened() throws {
        let junk = folder.appendingPathComponent("chat.db")
        try Data("this is not sqlite, just some text that is long enough to have a header".utf8).write(to: junk)
        XCTAssertThrowsError(try ChatDB.incoming(at: junk, since: sentAt)) { error in
            guard case ChatDBError.cannotOpen = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try ChatDB.incoming(at: folder, since: sentAt)) { error in
            guard case ChatDBError.cannotOpen = error else { return XCTFail("\(error)") }
        }
    }

    func testADatabaseWithoutMessagesTablesFailsAsAQuery() throws {
        let url = folder.appendingPathComponent("other.db")
        try execute(url, "CREATE TABLE notes (body TEXT)")
        XCTAssertThrowsError(try ChatDB.incoming(at: url, since: sentAt)) { error in
            guard case ChatDBError.queryFailed = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Own handles

    func testOwnHandlesComeFromCallerIDsAndAccounts() throws {
        let url = try makeDatabase([])
        try execute(url, "INSERT INTO handle (ROWID, id, service) VALUES (1, '+14155550177', 'iMessage')")
        try execute(url, """
            INSERT INTO message (guid, text, handle_id, is_from_me, date, account, destination_caller_id) VALUES
              ('a', 'hi', 1, 0, 1, 'E:me@example.com', '+14155550132'),
              ('b', 'hi', 1, 1, 2, 'p:+14155550132', '+14155550132'),
              ('c', 'hi', 1, 0, 3, 'e:', ''),
              ('d', 'hi', 1, 0, 4, NULL, NULL),
              ('e', 'hi', 1, 0, 5, 'E:Me@Example.com', 'me@example.com')
            """)
        try execute(url, "INSERT INTO chat (account_login) VALUES ('P:+1 (415) 555-0132'), ('E:other.me@example.com'), (''), (NULL)")

        let handles = try ChatDB.ownHandles(at: url)
        XCTAssertEqual(handles, ["+14155550132", "me@example.com", "Me@Example.com", "+1 (415) 555-0132", "other.me@example.com"])
        XCTAssertTrue(FriendBook.isOwn("(415) 555-0132", own: handles))
        XCTAssertTrue(FriendBook.isOwn("OTHER.ME@example.com", own: handles))
        XCTAssertFalse(FriendBook.isOwn("+14155550177", own: handles))
        XCTAssertEqual(
            FriendBook.validate(name: "Me", number: "001 415 555 0132", existing: [], own: handles),
            .failure(.ownNumber))
    }

    // MARK: - attributedBody

    func testAttributedBodyFromTheRealArchiver() {
        XCTAssertEqual(ChatDB.text(fromAttributedBody: archived("Yes!")), "Yes!")
        XCTAssertEqual(ChatDB.text(fromAttributedBody: archived("yes")), "yes")
    }

    func testAttributedBodyWithTheAttributesMessagesAddsAndAMutableString() {
        // Messages archives the text with attributes such as the message part number.
        let styled = NSMutableAttributedString(string: "Yes, I'm with him", attributes: [
            NSAttributedString.Key("__kIMMessagePartAttributeName"): 0,
            .font: NSFont.systemFont(ofSize: 12),
        ])
        XCTAssertEqual(ChatDB.text(fromAttributedBody: archived(styled)), "Yes, I'm with him")
    }

    func testLongTextUsesTheWideLengthForms() {
        let medium = String(repeating: "We are at the library until six. ", count: 6)  // 198 bytes: 0x81 and two bytes
        XCTAssertGreaterThan(medium.utf8.count, 127)
        XCTAssertEqual(ChatDB.text(fromAttributedBody: archived(medium)), medium)
        let long = String(repeating: "x", count: 70_000)  // 0x82 and four bytes
        XCTAssertEqual(ChatDB.text(fromAttributedBody: archived(long)), long)
        let edge = String(repeating: "y", count: 128)
        XCTAssertEqual(ChatDB.text(fromAttributedBody: archived(edge)), edge)
    }

    func testNonASCIITextSurvives() {
        for text in ["Ja, gerne. Café ✓ 👍", "是的", "Да 👍🏽", String(repeating: "é", count: 100)] {
            XCTAssertEqual(ChatDB.text(fromAttributedBody: archived(text)), text)
        }
    }

    func testDamagedOrEmptyBlobsGiveNil() {
        XCTAssertNil(ChatDB.text(fromAttributedBody: Data()))
        XCTAssertNil(ChatDB.text(fromAttributedBody: Data([0x00, 0xFF, 0x84, 0x2B, 0x05])))
        XCTAssertNil(ChatDB.text(fromAttributedBody: Data("NSString".utf8)))
        XCTAssertNil(ChatDB.text(fromAttributedBody: Data("NSString\u{01}+".utf8)))
        XCTAssertNil(ChatDB.text(fromAttributedBody: archived("")))

        // A real blob cut short in the middle of the text, or of a long length.
        let real = archived("Yes, see you at the library")
        XCTAssertNil(ChatDB.text(fromAttributedBody: real.prefix(real.count - 40)))
        let long = archived(String(repeating: "z", count: 300))
        let lengthAt = long.range(of: Data("NSString".utf8))!.upperBound + 5
        XCTAssertNil(ChatDB.text(fromAttributedBody: long.prefix(lengthAt + 2)))

        // A length that claims more than is there, and bytes that are not UTF-8.
        var lying = [UInt8]("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B, 0x82, 0xFF, 0xFF, 0xFF, 0x7F, 0x41]
        XCTAssertNil(ChatDB.text(fromAttributedBody: Data(lying)))
        lying = [UInt8]("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B, 0x02, 0xC3, 0x28]
        XCTAssertNil(ChatDB.text(fromAttributedBody: Data(lying)))
        // A one-byte length can only be below 0x80.
        lying = [UInt8]("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B, 0x90] + [UInt8](repeating: 0x41, count: 0x90)
        XCTAssertNil(ChatDB.text(fromAttributedBody: Data(lying)))

        // Random bytes, many times over, must never crash.
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            var bytes = (0..<Int.random(in: 0..<64, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            if Bool.random(using: &generator) { bytes.insert(contentsOf: "NSString".utf8, at: bytes.count / 2) }
            _ = ChatDB.text(fromAttributedBody: Data(bytes))
        }
    }

    // MARK: - Dates

    func testAppleTimeRoundTripsInNanoseconds() {
        XCTAssertEqual(ChatDB.appleTime(from: Date(timeIntervalSinceReferenceDate: 1)), 1_000_000_000)
        XCTAssertEqual(ChatDB.date(fromAppleTime: 800_000_000_000_000_000), Date(timeIntervalSinceReferenceDate: 800_000_000))
        let now = Date()
        XCTAssertEqual(ChatDB.date(fromAppleTime: ChatDB.appleTime(from: now)).timeIntervalSince(now), 0, accuracy: 0.000_001)
    }

    func testOldSecondsAndFarDatesAreHandled() {
        XCTAssertEqual(ChatDB.date(fromAppleTime: 500_000_000), Date(timeIntervalSinceReferenceDate: 500_000_000))
        XCTAssertEqual(ChatDB.date(fromAppleTime: 0), Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(ChatDB.appleTime(from: .distantPast), .min)
        XCTAssertEqual(ChatDB.appleTime(from: .distantFuture), .max)
        _ = ChatDB.date(fromAppleTime: .min)  // must not trap
    }

    // MARK: - Fixture

    /// One row of the fixture: who, what, and how many seconds after the request it arrived.
    private struct Row {
        var handle: String
        var text: String?
        var body: Data? = nil
        var after: TimeInterval
        var fromMe = false
    }

    private func accepts(_ rows: [Row]) throws -> Bool {
        let url = try makeDatabase(rows)
        // Read from well before the request, so it is `accepts` that has to turn the early rows away.
        let messages = try ChatDB.incoming(at: url, since: sentAt.addingTimeInterval(-3600))
        return ChatDB.accepts(request, messages: messages)
    }

    private func makeDatabase(_ rows: [Row]) throws -> URL {
        let url = folder.appendingPathComponent("chat-\(UUID().uuidString).db")
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK else { throw Failure("open \(url.path)") }
        defer { sqlite3_close(database) }
        try createSchema(database)
        try insert(database, rows)
        return url
    }

    /// The part of chat.db's schema that FocusGuard reads, with the real column names.
    private func createSchema(_ database: OpaquePointer?) throws {
        try run(database, """
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT, service TEXT);
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB,
                handle_id INTEGER, is_from_me INTEGER, date INTEGER, account TEXT, destination_caller_id TEXT);
            CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, account_login TEXT);
            """)
    }

    /// Adds the rows, one handle row per distinct handle as Messages does.
    private func insert(_ database: OpaquePointer?, _ rows: [Row]) throws {
        for row in rows {
            let handleID = try handleRow(database, row.handle)
            var statement: OpaquePointer?
            let sql = "INSERT INTO message (guid, text, attributedBody, handle_id, is_from_me, date) VALUES (?, ?, ?, ?, ?, ?)"
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw Failure(message(database)) }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, UUID().uuidString, -1, transient)
            if let text = row.text { sqlite3_bind_text(statement, 2, text, -1, transient) } else { sqlite3_bind_null(statement, 2) }
            if let body = row.body {
                body.withUnsafeBytes { _ = sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32($0.count), transient) }
            } else {
                sqlite3_bind_null(statement, 3)
            }
            sqlite3_bind_int64(statement, 4, handleID)
            sqlite3_bind_int64(statement, 5, row.fromMe ? 1 : 0)
            sqlite3_bind_int64(statement, 6, ChatDB.appleTime(from: sentAt.addingTimeInterval(row.after)))
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure(message(database)) }
        }
    }

    private func handleRow(_ database: OpaquePointer?, _ handle: String) throws -> Int64 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT ROWID FROM handle WHERE id = ?", -1, &statement, nil) == SQLITE_OK else {
            throw Failure(message(database))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, handle, -1, transient)
        if sqlite3_step(statement) == SQLITE_ROW { return sqlite3_column_int64(statement, 0) }

        var add: OpaquePointer?
        guard sqlite3_prepare_v2(database, "INSERT INTO handle (id, service) VALUES (?, 'iMessage')", -1, &add, nil) == SQLITE_OK else {
            throw Failure(message(database))
        }
        defer { sqlite3_finalize(add) }
        sqlite3_bind_text(add, 1, handle, -1, transient)
        guard sqlite3_step(add) == SQLITE_DONE else { throw Failure(message(database)) }
        return sqlite3_last_insert_rowid(database)
    }

    private func execute(_ url: URL, _ sql: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK else { throw Failure("open \(url.path)") }
        defer { sqlite3_close(database) }
        try run(database, sql)
    }

    private func run(_ database: OpaquePointer?, _ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw Failure(message(database)) }
    }

    private func message(_ database: OpaquePointer?) -> String { String(cString: sqlite3_errmsg(database)) }

    /// SQLite's SQLITE_TRANSIENT: copy the bound value now.
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    /// What Messages writes into attributedBody: an NSArchiver typedstream of
    /// an attributed string. NSArchiver is deprecated, so it is reached by name
    /// to keep the build free of warnings; it is still present in macOS.
    private func archived(_ text: String) -> Data {
        archived(NSAttributedString(string: text))
    }

    private func archived(_ object: NSAttributedString) -> Data {
        let archiver: AnyObject = NSClassFromString("NSArchiver")!
        let result = archiver.perform(NSSelectorFromString("archivedDataWithRootObject:"), with: object)
        return result!.takeUnretainedValue() as! Data
    }
}

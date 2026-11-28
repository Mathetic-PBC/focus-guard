import XCTest
@testable import FocusGuardCore

final class PeopleImportTests: XCTestCase {
    func testRefusedBrowsersAreNamedNotReportedAsEmptyHistory() {
        // What macOS 27 did: Chrome, Brave and Edge refused, Opera read and empty.
        let outcome = PeopleImportOutcome(filesRead: 1, found: 0, added: 0, refused: ["Chrome", "Brave", "Edge"])
        XCTAssertTrue(outcome.needsFullDiskAccess)
        XCTAssertEqual(
            outcome.message,
            "macOS kept Focus Guard out of Chrome, Brave and Edge, so no one was found. Give Focus Guard Full Disk Access, then import again.")
    }

    func testSomeFoundWhileOthersRefused() {
        let outcome = PeopleImportOutcome(filesRead: 2, found: 40, added: 12, refused: ["Chrome"])
        XCTAssertTrue(outcome.needsFullDiskAccess)
        XCTAssertEqual(
            outcome.message,
            "Found 40 people, 12 of them new. macOS kept Focus Guard out of Chrome; Full Disk Access would let it in.")
    }

    func testTwoRefusedAreJoinedWithAnd() {
        let outcome = PeopleImportOutcome(filesRead: 0, found: 0, added: 0, refused: ["Chrome", "Brave"])
        XCTAssertEqual(
            outcome.message,
            "macOS kept Focus Guard out of Chrome and Brave, so no one was found. Give Focus Guard Full Disk Access, then import again.")
    }

    func testNothingRefusedKeepsTheOldMessages() {
        XCTAssertEqual(
            PeopleImportOutcome(filesRead: 0, found: 0, added: 0, refused: []).message,
            "No Chrome-family browser history was found.")
        XCTAssertEqual(
            PeopleImportOutcome(filesRead: 3, found: 0, added: 0, refused: []).message,
            "No X profile pages were found in your browser history.")
        let found = PeopleImportOutcome(filesRead: 3, found: 5, added: 2, refused: [])
        XCTAssertEqual(found.message, "Found 5 people, 2 of them new.")
        XCTAssertFalse(found.needsFullDiskAccess)
    }

    func testOnePersonIsSingular() {
        XCTAssertEqual(PeopleImportOutcome(filesRead: 1, found: 1, added: 1, refused: []).message, "Found 1 person, 1 of them new.")
    }

    func testLogLineNamesTheRefused() {
        XCTAssertEqual(
            PeopleImportOutcome(filesRead: 1, found: 0, added: 0, refused: ["Chrome", "Edge"]).logLine,
            "read 1 history file(s), found 0, added 0, refused by macOS: Chrome, Edge")
        XCTAssertEqual(
            PeopleImportOutcome(filesRead: 14, found: 300, added: 298, refused: []).logLine,
            "read 14 history file(s), found 300, added 298")
    }
}

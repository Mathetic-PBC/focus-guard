import XCTest
@testable import FocusGuardCore

final class MailTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    // MARK: Recipients

    func testRecipientsAreSplitAtCommasSemicolonsAndLines() {
        XCTAssertEqual(
            MailText.entries(in: "a@example.com, b@example.org;c@example.net\n d@example.com ,"),
            ["a@example.com", "b@example.org", "c@example.net", "d@example.com"])
    }

    func testACommaInsideAQuotedNameDoesNotSplit() {
        XCTAssertEqual(
            MailText.entries(in: "\"Lovelace, Ada\" <ada@example.com>, Alan Turing <alan@example.org>"),
            ["\"Lovelace, Ada\" <ada@example.com>", "Alan Turing <alan@example.org>"])
    }

    func testBareAddressesWithOnlySpacesBetweenAreSeveral() {
        XCTAssertEqual(MailText.entries(in: "a@example.com b@example.com"), ["a@example.com", "b@example.com"])
        // A name is not several recipients.
        XCTAssertEqual(MailText.entries(in: "Ada Lovelace"), ["Ada Lovelace"])
    }

    func testTheSameAddressTwiceIsOneRecipient() {
        XCTAssertEqual(
            MailText.entries(in: "ada@example.com, Ada <ADA@example.com>, alan@example.com"),
            ["ada@example.com", "alan@example.com"])
    }

    func testAddressAndNameAreReadFromAnEntry() {
        XCTAssertEqual(MailText.address(of: "Ada Lovelace <ada@example.com>"), "ada@example.com")
        XCTAssertEqual(MailText.name(of: "\"Lovelace, Ada\" <ada@example.com>"), "Lovelace, Ada")
        XCTAssertEqual(MailText.address(of: " ada+notes@mail.example.co.uk "), "ada+notes@mail.example.co.uk")
        XCTAssertNil(MailText.name(of: "ada@example.com"))
    }

    func testWhatIsNotAnAddressIsNotReadAsOne() {
        for entry in ["ada", "ada@", "@example.com", "ada@example", "ada@@example.com", "ada @example.com",
                      "ada@example..com", "ada@.com", "Ada <ada>", ""] {
            XCTAssertNil(MailText.address(of: entry), entry)
        }
        XCTAssertEqual(MailText.unreadable(in: "ada@example.com, alan, bob@example"), ["alan", "bob@example"])
    }

    func testTheRecipientBeingTypedIsWhatFollowsTheLastSeparator() {
        XCTAssertEqual(MailText.entryBeingTyped(in: "ada@example.com, al"), "al")
        XCTAssertEqual(MailText.entryBeingTyped(in: "al"), "al")
        XCTAssertEqual(MailText.entryBeingTyped(in: "ada@example.com, "), "")
        XCTAssertEqual(MailText.entryBeingTyped(in: "\"Lovelace, A"), "\"Lovelace, A")
    }

    func testCompletingARecipientKeepsTheOnesBeforeIt() {
        XCTAssertEqual(MailText.completing("al", with: "alan@example.org"), "alan@example.org, ")
        XCTAssertEqual(
            MailText.completing("ada@example.com, al", with: "Alan Turing <alan@example.org>"),
            "ada@example.com, Alan Turing <alan@example.org>, ")
    }

    // MARK: Handing over to Gmail

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testTheAddressOpensGmailsComposePageWithEveryFieldFilledIn() throws {
        let message = MailDraft(
            to: ["Ada Lovelace <ada@example.com>", "alan@example.org"], cc: ["c@example.com"], bcc: ["b@example.com"],
            subject: "Notes & a question?", body: "Line one\n\nLine two: 100% + more #1 = ok",
            createdAt: t0)
        let handover = try XCTUnwrap(MailText.handover(for: message))
        XCTAssertFalse(handover.bodyLeftOut)
        XCTAssertTrue(handover.url.absoluteString.hasPrefix("https://mail.google.com/mail/?view=cm&fs=1&to="))
        let fields = query(handover.url)
        XCTAssertEqual(fields["to"], "Ada Lovelace <ada@example.com>,alan@example.org")
        XCTAssertEqual(fields["cc"], "c@example.com")
        XCTAssertEqual(fields["bcc"], "b@example.com")
        XCTAssertEqual(fields["su"], "Notes & a question?")
        XCTAssertEqual(fields["body"], "Line one\n\nLine two: 100% + more #1 = ok")
        XCTAssertNil(fields["authuser"])
        // Nothing that would end a field early survives unencoded.
        let text = handover.url.absoluteString
        XCTAssertFalse(text.dropFirst("https://mail.google.com/mail/?".count).contains(where: { " #+<>\n".contains($0) }))
    }

    func testEmptyFieldsAreLeftOutAndAnAccountIsNamed() throws {
        let message = MailDraft(subject: "Only a subject", account: "me@example.com", createdAt: t0)
        let handover = try XCTUnwrap(MailText.handover(for: message))
        XCTAssertEqual(
            handover.url.absoluteString,
            "https://mail.google.com/mail/?view=cm&fs=1&authuser=me%40example.com&su=Only%20a%20subject")
    }

    func testAMessageTooLongForTheAddressIsLeftOutOfIt() throws {
        let long = String(repeating: "word and another ", count: 400)
        let message = MailDraft(to: ["ada@example.com"], subject: "Long", body: long, createdAt: t0)
        let handover = try XCTUnwrap(MailText.handover(for: message))
        XCTAssertTrue(handover.bodyLeftOut)
        XCTAssertNil(query(handover.url)["body"])
        XCTAssertEqual(query(handover.url)["to"], "ada@example.com")

        // One that fits stays under what Google's servers take.
        let short = MailDraft(to: ["ada@example.com"], body: String(repeating: "a", count: 7000), createdAt: t0)
        let fits = try XCTUnwrap(MailText.handover(for: short))
        XCTAssertFalse(fits.bodyLeftOut)
        XCTAssertLessThanOrEqual(fits.url.absoluteString.count, MailText.addressLimit)
        // A message with no text has nothing left out.
        XCTAssertFalse(try XCTUnwrap(MailText.handover(for: MailDraft(subject: "x", createdAt: t0))).bodyLeftOut)
    }

    // MARK: The book

    func testAnEmptyMessageIsNotSaved() {
        var book = DraftBook()
        XCTAssertNil(book.saveMail(MailDraft(to: [" "], subject: "  ", body: "\n", createdAt: t0), now: t0))
        XCTAssertTrue(book.mail.isEmpty)
    }

    func testSavingKeepsNewestFirstAndEditingKeepsThePlaceAndDate() throws {
        var book = DraftBook()
        let first = try XCTUnwrap(book.saveMail(MailDraft(subject: "First", createdAt: t0), now: t0))
        book.saveMail(MailDraft(subject: "Second", createdAt: t0), now: t0.addingTimeInterval(60))
        XCTAssertEqual(book.mail.map(\.subject), ["Second", "First"])

        book.markMailOpened(first.id, now: t0.addingTimeInterval(90))
        var edited = first
        edited.subject = " First, edited "
        book.saveMail(edited, now: t0.addingTimeInterval(120))
        XCTAssertEqual(book.mail.map(\.subject), ["Second", "First, edited"])
        XCTAssertEqual(book.mail[1].createdAt, t0)
        // Changing a message that was opened in Gmail makes it a draft again.
        XCTAssertNil(book.mail[1].openedAt)
    }

    func testARemovedMessageGoesBackWhereItWas() throws {
        var book = DraftBook()
        book.saveMail(MailDraft(subject: "A", createdAt: t0), now: t0)
        let middle = try XCTUnwrap(book.saveMail(MailDraft(subject: "B", createdAt: t0), now: t0.addingTimeInterval(10)))
        book.saveMail(MailDraft(subject: "C", createdAt: t0), now: t0.addingTimeInterval(20))
        let removed = try XCTUnwrap(book.removeMail(middle.id))
        XCTAssertEqual(book.mail.map(\.subject), ["C", "A"])
        book.restoreMail(removed)
        XCTAssertEqual(book.mail.map(\.subject), ["C", "B", "A"])
    }

    func testAddressesWrittenToAreOfferedAgainMostRecentFirst() {
        var book = DraftBook()
        book.saveMail(MailDraft(to: ["Ada Lovelace <ada@example.com>", "not an address"], subject: "1", createdAt: t0), now: t0)
        book.saveMail(MailDraft(to: ["alan@bletchley.example"], cc: ["adam@example.org"], subject: "2", createdAt: t0),
                      now: t0.addingTimeInterval(60))
        XCTAssertEqual(book.correspondents.count, 3)
        XCTAssertEqual(book.correspondents(matching: "a").map(\.address),
                       ["adam@example.org", "alan@bletchley.example", "ada@example.com"])
        // By a word of the name, by the domain, and not by the middle of anything.
        XCTAssertEqual(book.correspondents(matching: "love").map(\.address), ["ada@example.com"])
        XCTAssertEqual(book.correspondents(matching: "bletch").map(\.address), ["alan@bletchley.example"])
        XCTAssertEqual(book.correspondents(matching: "xample").map(\.address), [])
        XCTAssertEqual(book.correspondents(matching: "").map(\.address), [])
        // Someone already on the message isn't offered twice.
        XCTAssertEqual(book.correspondents(matching: "ad", excluding: ["ADA@example.com"]).map(\.address), ["adam@example.org"])
    }

    func testANameLearnedLaterIsKeptAndABareAddressDoesNotLoseIt() {
        var book = DraftBook()
        book.saveMail(MailDraft(to: ["ada@example.com"], subject: "1", createdAt: t0), now: t0)
        book.saveMail(MailDraft(to: ["Ada Lovelace <ada@example.com>"], subject: "2", createdAt: t0), now: t0)
        book.saveMail(MailDraft(to: ["ADA@example.com"], subject: "3", createdAt: t0), now: t0)
        XCTAssertEqual(book.correspondents.map(\.entry), ["Ada Lovelace <ada@example.com>"])
        XCTAssertEqual(book.correspondents[0].uses, 3)
    }

    func testTheAccountLastWrittenFromIsRemembered() {
        var book = DraftBook()
        book.saveMail(MailDraft(subject: "1", account: " work@example.com ", createdAt: t0), now: t0)
        XCTAssertEqual(book.mailAccount, "work@example.com")
        XCTAssertEqual(book.mail[0].account, "work@example.com")
    }

    func testAFileWrittenBeforeEmailExistedStillLoads() throws {
        let old = #"{"drafts":[{"id":"1","text":"hello","createdAt":0}],"people":[{"handle":"a","visits":0}]}"#
        let book = try JSONDecoder().decode(DraftBook.self, from: Data(old.utf8))
        XCTAssertEqual(book.drafts.map(\.text), ["hello"])
        XCTAssertTrue(book.mail.isEmpty)
        XCTAssertTrue(book.correspondents.isEmpty)
    }

    func testEmailSurvivesBeingWrittenAndReadBack() throws {
        var book = DraftBook()
        book.save(text: "a post", now: t0)
        book.saveMail(MailDraft(to: ["ada@example.com"], subject: "S", body: "B", attachments: ["x/notes.pdf"],
                                account: "me@example.com", createdAt: t0), now: t0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fg-mail-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try DraftStore.save(book, to: url)
        XCTAssertEqual(DraftStore.load(from: url), book)
        XCTAssertEqual(book.attachmentsInUse, ["x/notes.pdf"])
    }

    // MARK: Pasting into Gmail

    func testGmailIsLookedForByItsOwnAddressAndBox() {
        let address = "https://mail.google.com/mail/?view=cm&fs=1&su=Hi"
        let locate = ComposeAttach.locateScript(bundleID: "com.google.Chrome", address: address, site: .gmail)
        XCTAssertTrue(locate.contains("whose URL is \"\(address)\""))
        XCTAssertTrue(locate.contains("u starts with \"https://mail.google.com/mail/\""))
        XCTAssertFalse(locate.contains("x.com"))
        XCTAssertTrue(locate.contains("g_editable"))

        let target = ComposeAttach.Target(window: 3, tab: 4, canLook: true, boxFound: true, alreadyAttached: 1)
        let paste = ComposeAttach.pasteScript(bundleID: "com.google.Chrome", target: target, expecting: 2, site: .gmail)
        XCTAssertTrue(paste.contains("paste selection t"))
        XCTAssertTrue(paste.contains(">= 3 then exit repeat"))
        XCTAssertTrue(paste.contains("input[name=attach]"))
        // What the page is asked sits inside AppleScript strings.
        for site in [ComposeAttach.Site.x, .gmail, .gmailText] {
            XCTAssertFalse(site.box.contains("\""), site.name)
            XCTAssertFalse(site.count.contains("\""), site.name)
        }
    }

    func testXIsStillAskedTheWayItWas() {
        let address = "https://x.com/intent/post?text=hi"
        XCTAssertEqual(
            ComposeAttach.locateScript(bundleID: "com.google.Chrome", address: address),
            ComposeAttach.locateScript(bundleID: "com.google.Chrome", address: address, site: .x))
        let locate = ComposeAttach.locateScript(bundleID: "com.google.Chrome", address: address)
        XCTAssertTrue(locate.contains("i > 12"))
        XCTAssertTrue(locate.contains("repeat 40 times"))
        XCTAssertTrue(locate.contains("tweetTextarea_0"))
        XCTAssertFalse(locate.contains("mail.google.com"))
    }
}

import XCTest
@testable import FocusGuardCore

/// All numbers here are in the fictional 555-01xx range.
final class FriendsTests: XCTestCase {
    private let mine = "+14155550132"
    private let theirs = "+14155550177"

    // MARK: - Phone numbers

    func testNumbersTypedAnyWayBecomeOneForm() {
        let table: [(String, String)] = [
            ("+1 415-555-0132", mine),
            ("(415) 555-0132", mine),
            ("415.555.0132", mine),
            ("4155550132", mine),
            ("1 415 555 0132", mine),
            ("14155550132", mine),
            ("001 415 555 0132", mine),
            ("+14155550132", mine),
            ("  +1 (415) 555-0132  ", mine),
            ("+44 20 7946 0123", "+442079460123"),
            ("0044 20 7946 0123", "+442079460123"),
            ("+33 1 99 00 01 23", "+33199000123"),
        ]
        for (typed, expected) in table {
            XCTAssertEqual(PhoneNumber.normalize(typed), expected, typed)
        }
    }

    func testWhatContactsAndWebPagesPasteStillReads() {
        // Direction marks that Contacts copies around a number, a no-break
        // space, and the non-breaking hyphen and en dash of web pages.
        XCTAssertEqual(PhoneNumber.normalize("\u{202A}+1 (415) 555\u{2011}0132\u{202C}"), mine)
        XCTAssertEqual(PhoneNumber.normalize("415\u{00A0}555\u{2013}0132"), mine)
    }

    func testWhatIsNotANumberIsRefused() {
        let rejects = [
            "",
            "   ",
            "me@example.com",
            "415-555-CALL",
            "tel:4155550132",
            "555-0132",               // 7 digits: no area code
            "+1234567",               // 7 digits after +
            "+1234567890123456",      // 16 digits, longer than E.164 allows
            "07946 012345",           // 11 digits, not North American, no country code
            "123456789",              // 9 digits, no country code
            "415+555+0132",           // "+" in the middle
            "++14155550132",
            "+0 415 555 0132",        // no country code starts with 0
            "4155550132 ext 12",
            "415/555/0132",
            "４１５５５５０１３２",      // full-width digits
        ]
        for text in rejects {
            XCTAssertNil(PhoneNumber.normalize(text), text)
        }
    }

    func testEightAndFifteenDigitsAreTheBounds() {
        XCTAssertEqual(PhoneNumber.normalize("+12345678"), "+12345678")
        XCTAssertEqual(PhoneNumber.normalize("+123456789012345"), "+123456789012345")
    }

    // MARK: - Adding friends

    private let own: Set<String> = ["+14155550132", "Me@Example.com"]

    func testAFriendIsAddedWithTheNumberInOneForm() {
        let result = FriendBook.validate(name: "  Ada  ", number: "(415) 555-0177", existing: [], own: own)
        guard case .success(let friend) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(friend.name, "Ada")
        XCTAssertEqual(friend.number, theirs)
        XCTAssertFalse(friend.id.isEmpty)
    }

    func testAFriendNeedsAName() {
        XCTAssertEqual(validate(name: "", number: theirs), .failure(.emptyName))
        XCTAssertEqual(validate(name: " \n ", number: theirs), .failure(.emptyName))
    }

    func testAFriendNeedsANumber() {
        XCTAssertEqual(validate(name: "Ada", number: "ada@example.com"), .failure(.notANumber))
        XCTAssertEqual(validate(name: "Ada", number: "555-0177"), .failure(.notANumber))
        XCTAssertEqual(validate(name: "Ada", number: ""), .failure(.notANumber))
    }

    func testYourOwnNumberIsRefusedHoweverItIsTyped() {
        for typed in ["+1 415-555-0132", "(415) 555-0132", "4155550132", "1 415 555 0132", "001 415 555 0132", "+14155550132"] {
            XCTAssertEqual(validate(name: "Me", number: typed), .failure(.ownNumber), typed)
        }
    }

    func testOwnNumbersStoredInAnyFormStillCount() {
        // Own handles as Messages or Contacts may give them: formatted, or with an account prefix.
        let formatted: Set<String> = ["P:+1 (415) 555-0132"]
        XCTAssertEqual(
            FriendBook.validate(name: "Me", number: "4155550132", existing: [], own: formatted),
            .failure(.ownNumber))
        XCTAssertTrue(FriendBook.isOwn("001 415 555 0132", own: ["(415) 555-0132"]))
    }

    func testYourOwnEmailHandleIsRefusedIgnoringCase() {
        XCTAssertEqual(validate(name: "Me", number: "me@example.com"), .failure(.ownNumber))
        XCTAssertEqual(validate(name: "Me", number: "  ME@EXAMPLE.COM "), .failure(.ownNumber))
        XCTAssertTrue(FriendBook.isOwn("me@example.com", own: ["E:me@example.com"]))
        XCTAssertFalse(FriendBook.isOwn("someone@example.com", own: own))
    }

    func testIsOwnLeavesOtherPeopleAlone() {
        XCTAssertFalse(FriendBook.isOwn(theirs, own: own))
        XCTAssertFalse(FriendBook.isOwn("", own: own))
        XCTAssertFalse(FriendBook.isOwn(mine, own: []))
        // An email handle that is not a number never matches a number by accident.
        XCTAssertFalse(FriendBook.isOwn("4155550132@example.com", own: [mine]))
    }

    func testTheSameFriendTypedDifferentlyIsADuplicate() {
        let ada = Friend(name: "Ada", number: theirs)
        XCTAssertEqual(
            FriendBook.validate(name: "Ada again", number: "(415) 555-0177", existing: [ada], own: own),
            .failure(.duplicate))
        XCTAssertEqual(
            FriendBook.validate(name: "Ada again", number: "1 415 555 0177", existing: [ada], own: own),
            .failure(.duplicate))
        let other = FriendBook.validate(name: "Grace", number: "415 555 0188", existing: [ada], own: own)
        XCTAssertEqual(try other.get().number, "+14155550188")
    }

    func testEveryErrorHasOnePlainSentence() {
        for error in [FriendError.emptyName, .notANumber, .ownNumber, .duplicate] {
            XCTAssertFalse(error.message.isEmpty)
            XCTAssertTrue(error.message.hasSuffix("."), error.message)
        }
    }

    func testFriendsSurviveBeingSaved() throws {
        let friend = Friend(name: "Ada", number: theirs)
        let decoded = try JSONDecoder().decode(Friend.self, from: JSONEncoder().encode(friend))
        XCTAssertEqual(decoded, friend)
    }

    // MARK: - Requests

    func testARequestExpiresAtExactlyFifteenMinutes() {
        let sent = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let request = FriendRequest(friend: Friend(name: "Ada", number: theirs), category: "entertainment", minutes: 120, sentAt: sent)
        XCTAssertFalse(request.isExpired(now: sent))
        XCTAssertFalse(request.isExpired(now: sent.addingTimeInterval(14 * 60 + 59)))
        XCTAssertTrue(request.isExpired(now: sent.addingTimeInterval(15 * 60)))
        XCTAssertTrue(request.isExpired(now: sent.addingTimeInterval(60 * 60)))
    }

    func testARequestCarriesTheFriend() throws {
        let ada = Friend(id: "ada", name: "Ada", number: theirs)
        let request = FriendRequest(id: "r1", friend: ada, category: "entertainment", minutes: 30, sentAt: Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(request.friendID, "ada")
        XCTAssertEqual(request.friendName, "Ada")
        XCTAssertEqual(request.friendNumber, theirs)
        XCTAssertEqual(try JSONDecoder().decode(FriendRequest.self, from: JSONEncoder().encode(request)), request)
    }

    func testTheTextSaysWhatIsAskedAndForHowLong() {
        func text(_ minutes: Int) -> String {
            FriendRequest.messageText(person: "Hudson", categoryTitle: "Entertainment", minutes: minutes)
        }
        XCTAssertEqual(text(120), "Hudson wants Entertainment unlocked for 2 hours and says he's with you. Reply YES if that's true.")
        XCTAssertEqual(text(15), "Hudson wants Entertainment unlocked for 15 minutes and says he's with you. Reply YES if that's true.")
        XCTAssertEqual(text(60), "Hudson wants Entertainment unlocked for 1 hour and says he's with you. Reply YES if that's true.")
        XCTAssertEqual(text(180), "Hudson wants Entertainment unlocked for 3 hours and says he's with you. Reply YES if that's true.")
        XCTAssertEqual(text(90), "Hudson wants Entertainment unlocked for 1 hour 30 minutes and says he's with you. Reply YES if that's true.")
    }

    func testDurationsReadAsSpoken() {
        let table: [(Int, String)] = [
            (1, "1 minute"), (15, "15 minutes"), (60, "1 hour"), (61, "1 hour 1 minute"),
            (90, "1 hour 30 minutes"), (120, "2 hours"), (180, "3 hours"), (0, "0 minutes"), (-5, "0 minutes"),
        ]
        for (minutes, expected) in table {
            XCTAssertEqual(DurationText.spoken(minutes: minutes), expected, "\(minutes)")
        }
    }

    // MARK: - Replies

    func testOnlyABareYesIsAYes() {
        for text in ["yes", "Yes", "YES", " YES! ", "yes.", "Yes 👍", "Yes!!!", "\nyes\n", "“Yes”", "yes 🙂👍🏽"] {
            XCTAssertTrue(Reply.isYes(text), text)
        }
        for text in ["", "yes please", "yesterday", "y", "no", "yes no", "No.", "yeah", "yep", "👍", "yes2", "not yes", "Liked “Reply YES if that's true.”"] {
            XCTAssertFalse(Reply.isYes(text), text)
        }
    }

    // MARK: -

    private func validate(name: String, number: String) -> Result<Friend, FriendError> {
        FriendBook.validate(name: name, number: number, existing: [], own: own)
    }
}

import XCTest
@testable import FocusGuardCore

final class PassTests: XCTestCase {
    var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // A region whose week starts on Sunday must not move the count.
        calendar.firstWeekday = 1
        return calendar
    }()

    /// November 2026: the 23rd is a Monday, the 27th a Friday, the 29th a Sunday.
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    var config: ViceConfig {
        ViceConfig(
            entertainment: CategoryRules(limitMinutes: 0, passesPerWeek: 2),
            games: CategoryRules(limitMinutes: 0, passesPerWeek: 1),
            adult: CategoryRules(passesPerWeek: 4),
            adultOn: true)
    }

    func book(_ category: ViceCategory, _ start: Date, _ minutes: Int = 60, now: Date, _ state: inout ViceState)
        -> Result<Pass, PassError> {
        PassBook.book(category, start: start, minutes: minutes, now: now, config: config, state: &state, calendar: calendar)
    }

    // MARK: Weeks

    func testWeekRunsMondayToSunday() {
        let week = PassBook.week(of: at(27, 15), calendar: calendar)
        XCTAssertEqual(week.start, at(23, 0))
        XCTAssertEqual(week.end, at(30, 0))
        XCTAssertEqual(PassBook.week(of: at(29, 23, 59), calendar: calendar).start, at(23, 0))
        XCTAssertEqual(PassBook.week(of: at(30, 0), calendar: calendar).start, at(30, 0))
    }

    // MARK: Booking

    func testBookingNeedsEightHoursNotice() {
        var state = ViceState()
        let now = at(27, 9)
        XCTAssertEqual(book(.adult, at(27, 16, 59), now: now, &state), .failure(.tooSoon(earliest: at(27, 17))))
        guard case .success(let pass) = book(.adult, at(27, 17), now: now, &state) else { return XCTFail() }
        XCTAssertEqual(pass.end, at(27, 18))
        XCTAssertEqual(pass.source, .booked)
        XCTAssertEqual(state.passes, [pass])
    }

    func testBookingReachesNoFurtherThanTheEndOfTomorrow() {
        var state = ViceState()
        let now = at(26, 9)
        if case .failure = book(.adult, at(27, 23, 30), 30, now: now, &state) { XCTFail("tomorrow night is allowed") }
        XCTAssertEqual(book(.entertainment, at(28, 0), now: now, &state), .failure(.tooFar(latest: at(28, 0))))
    }

    func testBookedPassIsAtMostAnHour() {
        var state = ViceState()
        let now = at(26, 9)
        XCTAssertEqual(book(.adult, at(27, 20), 61, now: now, &state), .failure(.badLength(max: 60)))
        XCTAssertEqual(book(.adult, at(27, 20), 0, now: now, &state), .failure(.badLength(max: 60)))
        if case .failure = book(.adult, at(27, 20), 60, now: now, &state) { XCTFail() }
    }

    func testOneBookedPassADayInACategory() {
        var state = ViceState()
        let now = at(24, 9)
        if case .failure = book(.adult, at(25, 20), now: now, &state) { XCTFail() }
        XCTAssertEqual(book(.adult, at(25, 22), now: now, &state), .failure(.oneADay))
        // Another category has its own day.
        if case .failure = book(.entertainment, at(25, 22), now: now, &state) { XCTFail() }
        // And the next day is another day.
        if case .failure = book(.adult, at(26, 20), now: at(25, 9), &state) { XCTFail() }
    }

    func testPassesAreCountedByTheWeekTheyStartIn() {
        var state = ViceState()
        // Games has one a week.
        if case .failure = book(.games, at(25, 20), now: at(24, 9), &state) { XCTFail() }
        XCTAssertEqual(PassBook.remaining(.games, inWeekOf: at(27, 9), config: config, state: state, calendar: calendar), 0)
        XCTAssertEqual(book(.games, at(27, 20), now: at(26, 9), &state), .failure(.noneLeft))
        // Booked on Sunday for Monday: it comes out of the new week.
        XCTAssertEqual(PassBook.remaining(.games, inWeekOf: at(30, 9), config: config, state: state, calendar: calendar), 1)
        if case .failure = book(.games, at(30, 9), now: at(29, 20), &state) { XCTFail() }
        XCTAssertEqual(PassBook.remaining(.games, inWeekOf: at(30, 9), config: config, state: state, calendar: calendar), 0)
    }

    func testCancellingBeforeTheStartGivesThePassBack() {
        var state = ViceState()
        guard case .success(let pass) = book(.games, at(25, 20), now: at(24, 9), &state) else { return XCTFail() }
        XCTAssertEqual(PassBook.cancel(pass.id, now: at(25, 20), state: &state), .failure(.alreadyStarted))
        XCTAssertEqual(PassBook.cancel(pass.id, now: at(25, 19, 59), state: &state), .success(pass))
        XCTAssertEqual(PassBook.remaining(.games, inWeekOf: at(25, 9), config: config, state: state, calendar: calendar), 1)
        XCTAssertEqual(PassBook.cancel(pass.id, now: at(25, 9), state: &state), .failure(.unknownPass))
    }

    func testACategoryThatIsOffHasNoPasses() {
        var config = config
        config.adultOn = false
        var state = ViceState()
        XCTAssertEqual(
            PassBook.book(.adult, start: at(27, 20), minutes: 30, now: at(26, 9), config: config, state: &state, calendar: calendar),
            .failure(.categoryOff))
    }

    // MARK: Friends

    func request(_ category: ViceCategory, _ minutes: Int, sentAt: Date) -> FriendRequest {
        FriendRequest(friend: Friend(name: "Sam", number: "+14155550132"), category: category.rawValue, minutes: minutes, sentAt: sentAt)
    }

    func testAFriendsYesUnlocksNowAndUsesAPass() {
        var state = ViceState()
        let now = at(27, 21)
        guard case .success(let pass) = PassBook.grant(
            request(.entertainment, 180, sentAt: at(27, 20, 55)), now: now, config: config, state: &state, calendar: calendar)
        else { return XCTFail() }
        XCTAssertEqual(pass.start, now)
        XCTAssertEqual(pass.end, at(28, 0))
        XCTAssertEqual(pass.source, .friend)
        XCTAssertEqual(pass.friendName, "Sam")
        XCTAssertEqual(PassBook.remaining(.entertainment, inWeekOf: now, config: config, state: state, calendar: calendar), 1)
    }

    func testFriendUnlockIsNotHeldToOneADay() {
        var state = ViceState()
        if case .failure = book(.entertainment, at(27, 20), now: at(26, 9), &state) { XCTFail() }
        // A booked pass earlier the same day doesn't stop a friend's yes.
        if case .failure = PassBook.grant(
            request(.entertainment, 15, sentAt: at(27, 22)), now: at(27, 22, 5), config: config, state: &state, calendar: calendar) {
            XCTFail()
        }
        XCTAssertEqual(PassBook.remaining(.entertainment, inWeekOf: at(27, 23), config: config, state: state, calendar: calendar), 0)
    }

    func testAskingAFriendNeedsAPassLeftAndNothingWaiting() {
        var state = ViceState()
        let now = at(27, 21)
        XCTAssertNil(PassBook.canRequest(.games, minutes: 60, now: now, config: config, state: state, calendar: calendar))
        XCTAssertEqual(
            PassBook.canRequest(.games, minutes: 181, now: now, config: config, state: state, calendar: calendar),
            .badLength(max: 180))

        state.request = request(.games, 60, sentAt: at(27, 20, 50))
        XCTAssertEqual(
            PassBook.canRequest(.entertainment, minutes: 60, now: now, config: config, state: state, calendar: calendar),
            .requestPending)
        // An expired request no longer blocks a new one.
        XCTAssertNil(PassBook.canRequest(
            .entertainment, minutes: 60, now: at(27, 21, 6), config: config, state: state, calendar: calendar))

        state.request = nil
        if case .failure = PassBook.grant(request(.games, 60, sentAt: now), now: now, config: config, state: &state, calendar: calendar) {
            XCTFail()
        }
        XCTAssertEqual(
            PassBook.canRequest(.games, minutes: 15, now: now, config: config, state: state, calendar: calendar), .noneLeft)

        var off = config
        off.entertainment.friendUnlock = false
        XCTAssertEqual(
            PassBook.canRequest(.entertainment, minutes: 15, now: now, config: off, state: state, calendar: calendar),
            .friendUnlockOff)
    }

    func testOldPassesArePrunedOnceNoWeekNeedsThem() {
        var state = ViceState(passes: [
            Pass(category: .games, start: at(16, 20), end: at(16, 21), source: .booked, createdAt: at(15, 9)),
            Pass(category: .games, start: at(24, 20), end: at(24, 21), source: .booked, createdAt: at(23, 9)),
        ])
        PassBook.prune(&state, now: at(27, 9), calendar: calendar)
        XCTAssertEqual(state.passes.map(\.start), [at(24, 20)])
    }
}

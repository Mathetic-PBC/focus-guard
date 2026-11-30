import XCTest
@testable import FocusGuardCore

final class ViceTests: XCTestCase {
    var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    /// 2026-11-27 is a Friday.
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    func at(_ hour: Int) -> Date { at(27, hour) }

    func ledger(at now: Date, usage: [String: Int] = [:], passes: [Pass] = []) -> ViceState {
        ViceState(day: ViceEngine.dayKey(now, calendar: calendar), usage: usage, passes: passes)
    }

    let netflix = ViceItem(id: "netflix", name: "Netflix", category: .entertainment, sites: ["netflix.com"])
    let hulu = ViceItem(id: "hulu", name: "Hulu", category: .entertainment, sites: ["hulu.com"], limitMinutes: 20)
    let feed = ViceItem(id: "feed", name: "X feed", sites: ["x.com/home", "x.com/explore"], limitMinutes: 15)
    let snake = ViceItem(
        id: "snake", name: "Snake", category: .games, apps: [AppRef(bundleID: "com.example.snake", name: "Snake")])

    func settings(_ items: [ViceItem], entertainment: CategoryRules = CategoryRules(limitMinutes: 60)) -> ViceConfig {
        ViceConfig(entertainment: entertainment, items: items)
    }

    // MARK: Day windows

    func testWindowInsideOneDay() {
        let window = DayWindow(start: 8 * 60, end: 13 * 60)
        XCTAssertTrue(window.contains(minute: 8 * 60))
        XCTAssertTrue(window.contains(minute: 12 * 60 + 59))
        XCTAssertFalse(window.contains(minute: 13 * 60))
        XCTAssertFalse(window.contains(minute: 7 * 60 + 59))
        XCTAssertEqual(window.minutes, 300)
        XCTAssertEqual(window.text, "8 am–1 pm")
    }

    func testWindowAcrossMidnight() {
        let window = DayWindow(start: 22 * 60, end: 8 * 60)
        XCTAssertTrue(window.contains(minute: 23 * 60))
        XCTAssertTrue(window.contains(minute: 0))
        XCTAssertTrue(window.contains(minute: 7 * 60 + 59))
        XCTAssertFalse(window.contains(minute: 8 * 60))
        XCTAssertFalse(window.contains(minute: 21 * 60 + 59))
        XCTAssertEqual(window.minutes, 600)
        XCTAssertEqual(window.text, "10 pm–8 am")
    }

    func testWindowWithNoLengthIsNeverOpen() {
        let window = DayWindow(start: 600, end: 600)
        XCTAssertFalse(window.isValid)
        XCTAssertFalse(window.contains(minute: 600))
    }

    func testClockText() {
        XCTAssertEqual(DayWindow.clock(0), "12 am")
        XCTAssertEqual(DayWindow.clock(12 * 60), "12 pm")
        XCTAssertEqual(DayWindow.clock(8 * 60 + 5), "8:05 am")
        XCTAssertEqual(DayWindow.clock(20 * 60 + 30), "8:30 pm")
    }

    // MARK: Limits

    func testItemUnderItsLimitIsOpen() {
        let config = settings([feed])
        let now = at(10)
        XCTAssertNil(ViceEngine.block(
            for: feed, config: config, state: ledger(at: now, usage: ["feed": 14 * 60 + 59]), now: now, calendar: calendar))
    }

    func testItemAtItsLimitIsBlockedWithTheNumbers() {
        let config = settings([feed])
        let now = at(10)
        let block = ViceEngine.block(
            for: feed, config: config, state: ledger(at: now, usage: ["feed": 15 * 60]), now: now, calendar: calendar)
        XCTAssertEqual(block?.cause, .itemLimit)
        XCTAssertEqual(block?.reason, "X feed: 15 of 15 min used today")
    }

    func testCategoryTimeIsTheSumOverItsItems() {
        let config = settings([netflix, hulu])
        let now = at(10)
        let state = ledger(at: now, usage: ["netflix": 45 * 60, "hulu": 15 * 60])
        XCTAssertEqual(ViceEngine.used(.entertainment, config: config, state: state), 3600)
        let block = ViceEngine.block(for: netflix, config: config, state: state, now: now, calendar: calendar)
        XCTAssertEqual(block?.cause, .categoryLimit)
        XCTAssertEqual(block?.reason, "Entertainment: 60 of 60 min used today")
    }

    func testItemLimitInsideACategoryBlocksOnlyThatItem() {
        let config = settings([netflix, hulu])
        let now = at(10)
        let state = ledger(at: now, usage: ["hulu": 20 * 60])
        XCTAssertEqual(
            ViceEngine.block(for: hulu, config: config, state: state, now: now, calendar: calendar)?.cause, .itemLimit)
        XCTAssertNil(ViceEngine.block(for: netflix, config: config, state: state, now: now, calendar: calendar))
    }

    func testLimitOfZeroNeedsAPass() {
        let rules = CategoryRules(limitMinutes: 0, passesPerWeek: 2)
        let config = settings([netflix], entertainment: rules)
        let now = at(21)
        let block = ViceEngine.block(for: netflix, config: config, state: ledger(at: now), now: now, calendar: calendar)
        XCTAssertEqual(block?.cause, .needsPass)
        XCTAssertEqual(block?.reason, "Entertainment: needs a pass booked 8 h ahead, or a friend's YES")
    }

    func testNeedsPassSaysOnlyWhatIsPossible() {
        var rules = CategoryRules(limitMinutes: 0, passesPerWeek: 4, leadMinutes: 120, friendUnlock: false)
        XCTAssertEqual(ViceEngine.needsPassReason(.adult, rules: rules), "Adult: needs a pass booked 2 h ahead")
        rules.passesPerWeek = 0
        XCTAssertEqual(ViceEngine.needsPassReason(.adult, rules: rules), "Adult: blocked")
    }

    func testCountStartsAgainAtMidnight() {
        var state = ledger(at: at(27, 23, 59), usage: ["feed": 900])
        ViceEngine.rollDay(&state, now: at(27, 23, 59), calendar: calendar)
        XCTAssertEqual(state.usage["feed"], 900)
        ViceEngine.rollDay(&state, now: at(28, 0, 0), calendar: calendar)
        XCTAssertEqual(state.usage, [:])
        XCTAssertEqual(state.day, "2026-11-28")
    }

    func testRemainingIsTheSmallerOfItemAndCategory() {
        let config = settings([netflix, hulu])
        let state = ledger(at: at(10), usage: ["netflix": 50 * 60, "hulu": 5 * 60])
        XCTAssertEqual(ViceEngine.remaining(hulu, config: config, state: state), 5 * 60)
        XCTAssertEqual(ViceEngine.remaining(netflix, config: config, state: state), 5 * 60)
        XCTAssertNil(ViceEngine.remaining(snake, config: ViceConfig(items: [snake]), state: state))
    }

    // MARK: Cliffs

    func testCategoryCliffBlocksInsideAndNotOutside() {
        let rules = CategoryRules(cliffs: [DayWindow(start: 8 * 60, end: 13 * 60)])
        let config = settings([netflix], entertainment: rules)
        let inside = at(9)
        let block = ViceEngine.block(for: netflix, config: config, state: ledger(at: inside), now: inside, calendar: calendar)
        XCTAssertEqual(block?.cause, .cliff)
        XCTAssertEqual(block?.reason, "Entertainment: blocked 8 am–1 pm")
        let outside = at(13)
        XCTAssertNil(ViceEngine.block(for: netflix, config: config, state: ledger(at: outside), now: outside, calendar: calendar))
    }

    func testCliffAcrossMidnightHoldsOnBothSides() {
        var item = feed
        item.cliffs = [DayWindow(start: 22 * 60, end: 8 * 60)]
        let config = settings([item])
        for now in [at(27, 23), at(28, 0, 30), at(28, 7, 59)] {
            XCTAssertEqual(
                ViceEngine.block(for: item, config: config, state: ledger(at: now), now: now, calendar: calendar)?.reason,
                "X feed: blocked 10 pm–8 am")
        }
        let morning = at(28, 8)
        XCTAssertNil(ViceEngine.block(for: item, config: config, state: ledger(at: morning), now: morning, calendar: calendar))
    }

    // MARK: Snapshot

    func testSnapshotAnswersForPagesAndApps() {
        var rules = CategoryRules(limitMinutes: 0)
        rules.passesPerWeek = 1
        let config = ViceConfig(entertainment: rules, games: CategoryRules(limitMinutes: 0), items: [netflix, feed, snake])
        let now = at(10)
        let snapshot = ViceEngine.snapshot(config: config, state: ledger(at: now), now: now, calendar: calendar)
        XCTAssertEqual(snapshot.block(forAddress: "https://www.netflix.com/browse")?.cause, .needsPass)
        XCTAssertNil(snapshot.block(forAddress: "https://x.com/home"))
        XCTAssertNil(snapshot.block(forAddress: "https://example.com/"))
        XCTAssertEqual(snapshot.block(forApp: "com.example.snake")?.title, "Games")
        XCTAssertEqual(snapshot.blockedApps, ["com.example.snake"])
        XCTAssertEqual(snapshot.networkHosts, ["netflix.com"])
        XCTAssertTrue(snapshot.watchesSites)
        XCTAssertFalse(snapshot.adultLocked)
    }

    func testPathRulesAreNotRefusedBelowTheBrowser() {
        let config = settings([feed])
        let now = at(10)
        let snapshot = ViceEngine.snapshot(
            config: config, state: ledger(at: now, usage: ["feed": 900]), now: now, calendar: calendar)
        XCTAssertNotNil(snapshot.block(forAddress: "https://x.com/home"))
        XCTAssertNil(snapshot.block(forAddress: "https://x.com/messages"))
        XCTAssertEqual(snapshot.networkHosts, [String]())
    }

    func testTimeCountsForWhatIsInFrontAndOnlyWhileOpen() {
        let config = settings([netflix, feed, snake])
        let now = at(10)
        var state = ledger(at: now)
        var snapshot = ViceEngine.snapshot(config: config, state: state, now: now, calendar: calendar)
        ViceEngine.record(seconds: 1, address: "https://www.netflix.com/watch/1", app: "com.google.Chrome", snapshot: snapshot, state: &state)
        ViceEngine.record(seconds: 1, address: nil, app: "com.example.snake", snapshot: snapshot, state: &state)
        ViceEngine.record(seconds: 1, address: "https://example.com", app: "com.google.Chrome", snapshot: snapshot, state: &state)
        XCTAssertEqual(state.usage, ["netflix": 1, "snake": 1])

        state.usage["feed"] = 900
        snapshot = ViceEngine.snapshot(config: config, state: state, now: now, calendar: calendar)
        ViceEngine.record(seconds: 1, address: "https://x.com/home", app: nil, snapshot: snapshot, state: &state)
        XCTAssertEqual(state.usage["feed"], 900, "a blocked item's time doesn't run")
    }

    func testAPassOpensTheCategoryAndItsTimeIsNotCounted() {
        let rules = CategoryRules(limitMinutes: 0, cliffs: [DayWindow(start: 8 * 60, end: 13 * 60)], passesPerWeek: 2)
        let config = settings([netflix], entertainment: rules)
        let now = at(9)
        let pass = Pass(category: .entertainment, start: at(9), end: at(10), source: .booked, createdAt: at(26, 20))
        var state = ledger(at: now, passes: [pass])
        let snapshot = ViceEngine.snapshot(config: config, state: state, now: now, calendar: calendar)
        XCTAssertNil(snapshot.block(forAddress: "https://netflix.com/"))
        XCTAssertEqual(snapshot.unlocked, [.entertainment])
        ViceEngine.record(seconds: 30, address: "https://netflix.com/", app: nil, snapshot: snapshot, state: &state)
        XCTAssertNil(state.usage["netflix"])

        let after = at(10)
        XCTAssertNotNil(ViceEngine.snapshot(config: config, state: state, now: after, calendar: calendar)
            .block(forAddress: "https://netflix.com/"))
    }

    func testAPassDoesNotOpenAnotherCategoryOrAStandaloneItem() {
        var ownLimit = feed
        ownLimit.limitMinutes = 0
        let config = ViceConfig(
            entertainment: CategoryRules(limitMinutes: 0), games: CategoryRules(limitMinutes: 0),
            items: [netflix, snake, ownLimit])
        let now = at(9)
        let pass = Pass(category: .entertainment, start: at(9), end: at(10), source: .friend, createdAt: at(9))
        let snapshot = ViceEngine.snapshot(config: config, state: ledger(at: now, passes: [pass]), now: now, calendar: calendar)
        XCTAssertNil(snapshot.block(forAddress: "https://netflix.com/"))
        XCTAssertNotNil(snapshot.block(forApp: "com.example.snake"))
        XCTAssertNotNil(snapshot.block(forAddress: "https://x.com/home"))
    }

    func testAdultIsLockedOnceOnAndOnlyAPassOpensIt() {
        var config = ViceConfig()
        let now = at(21)
        XCTAssertFalse(ViceEngine.snapshot(config: config, state: ledger(at: now), now: now, calendar: calendar).adultLocked)
        XCTAssertFalse(config.watchesSites)

        config.adultOn = true
        config.adult.passesPerWeek = 4
        let locked = ViceEngine.snapshot(config: config, state: ledger(at: now), now: now, calendar: calendar)
        XCTAssertTrue(locked.adultLocked)
        XCTAssertTrue(locked.watchesSites)
        XCTAssertEqual(locked.adultBlock?.reason, "Adult: needs a pass booked 8 h ahead, or a friend's YES")

        let pass = Pass(category: .adult, start: at(20), end: at(22), source: .booked, createdAt: at(8))
        let open = ViceEngine.snapshot(config: config, state: ledger(at: now, passes: [pass]), now: now, calendar: calendar)
        XCTAssertFalse(open.adultLocked)
        XCTAssertNil(open.adultBlock)
    }

    func testAdultLimitStaysZero() {
        var config = ViceConfig(adult: CategoryRules(limitMinutes: 90))
        XCTAssertEqual(config[.adult].limitMinutes, 0)
        config[.adult].limitMinutes = 30
        XCTAssertEqual(config[.adult].limitMinutes, 0)
    }

    func testOlderFilesStillLoad() throws {
        let old = #"{"items":[{"id":"a","name":"A","sites":["a.com"],"apps":[],"cliffs":[]}]}"#
        let config = try JSONDecoder().decode(ViceConfig.self, from: Data(old.utf8))
        XCTAssertEqual(config.items.first?.name, "A")
        XCTAssertFalse(config.adultOn)
        XCTAssertEqual(config[.games].leadMinutes, 480)
        let state = try JSONDecoder().decode(ViceState.self, from: Data("{}".utf8))
        XCTAssertEqual(state.passes, [])
    }

    func testConfigSurvivesARoundTrip() throws {
        var config = settings([netflix, feed, snake])
        config.adultOn = true
        config.friends = [Friend(name: "Sam", number: "+14155550132")]
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(ViceConfig.self, from: data), config)

        var state = ledger(at: at(10), usage: ["feed": 3])
        state.pending = [PendingEdit(
            edit: .setCategoryLimit(.games, 30), submittedAt: at(10), effectiveAt: at(28, 10), summary: "x")]
        let encoded = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(ViceState.self, from: encoded), state)
    }

    // MARK: Searches the model puts in a category

    func testACategoryIsClosedByItsOwnRulesWhateverIsOnItsList() {
        // Nothing on the Games list at all.
        var config = ViceConfig(games: CategoryRules(limitMinutes: 0, passesPerWeek: 1))
        let state = ledger(at: at(10))
        var snapshot = ViceEngine.snapshot(config: config, state: state, now: at(10), calendar: calendar)
        XCTAssertEqual(Set(snapshot.leisureClosed.keys), [.games])
        XCTAssertEqual(snapshot.leisureClosed[.games]?.cause, .needsPass)
        XCTAssertEqual(snapshot.judgedTopics, [.leisure])
        XCTAssertTrue(snapshot.watchesSites, "search pages have to be read even with an empty list")
        XCTAssertTrue(snapshot.blocksAnything)

        // A blocked time closes it for those hours only.
        config = ViceConfig(social: CategoryRules(cliffs: [DayWindow(start: 9 * 60, end: 21 * 60)]))
        snapshot = ViceEngine.snapshot(config: config, state: state, now: at(10), calendar: calendar)
        XCTAssertEqual(snapshot.leisureClosed[.social]?.cause, .cliff)
        snapshot = ViceEngine.snapshot(config: config, state: ledger(at: at(22)), now: at(22), calendar: calendar)
        XCTAssertTrue(snapshot.leisureClosed.isEmpty)
        XCTAssertTrue(snapshot.judgedTopics.isEmpty)

        // A limit closes it once used up, and not before.
        config = settings([netflix], entertainment: CategoryRules(limitMinutes: 30))
        snapshot = ViceEngine.snapshot(config: config, state: ledger(at: at(10), usage: ["netflix": 29 * 60]), now: at(10), calendar: calendar)
        XCTAssertTrue(snapshot.leisureClosed.isEmpty)
        snapshot = ViceEngine.snapshot(config: config, state: ledger(at: at(10), usage: ["netflix": 30 * 60]), now: at(10), calendar: calendar)
        XCTAssertEqual(snapshot.leisureClosed[.entertainment]?.cause, .categoryLimit)

        // No rules, nothing closed, nothing to read.
        snapshot = ViceEngine.snapshot(config: ViceConfig(), state: state, now: at(10), calendar: calendar)
        XCTAssertTrue(snapshot.leisureClosed.isEmpty)
        XCTAssertFalse(snapshot.watchesSites)
    }

    func testAPassOpensACategorysSearchesToo() {
        let config = ViceConfig(games: CategoryRules(limitMinutes: 0, passesPerWeek: 1))
        let pass = Pass(category: .games, start: at(10), end: at(11), source: .booked, createdAt: at(1))
        let during = ViceEngine.snapshot(config: config, state: ledger(at: at(10), passes: [pass]), now: at(27, 10, 30), calendar: calendar)
        XCTAssertTrue(during.leisureClosed.isEmpty)
        let after = ViceEngine.snapshot(config: config, state: ledger(at: at(11), passes: [pass]), now: at(27, 11, 1), calendar: calendar)
        XCTAssertEqual(Set(after.leisureClosed.keys), [.games])
    }

    func testSwitchedOffNoSearchIsJudgedForTheThree() {
        var config = ViceConfig(games: CategoryRules(limitMinutes: 0), adultOn: true)
        config.classifier.judgesLeisure = false
        let snapshot = ViceEngine.snapshot(config: config, state: ledger(at: at(10)), now: at(10), calendar: calendar)
        XCTAssertTrue(snapshot.leisureClosed.isEmpty)
        XCTAssertEqual(snapshot.judgedTopics, [.adult], "Adult is judged whatever the switch says")
        var bare = ViceConfig(games: CategoryRules(limitMinutes: 0))
        bare.classifier.judgesLeisure = false
        XCTAssertFalse(bare.watchesSites)
    }

    func testAVerdictBlocksOnlyForACategoryThatIsClosedNow() {
        let config = ViceConfig(
            entertainment: CategoryRules(limitMinutes: 60), games: CategoryRules(limitMinutes: 0, passesPerWeek: 1), adultOn: true)
        let snapshot = ViceEngine.snapshot(config: config, state: ledger(at: at(10)), now: at(10), calendar: calendar)
        XCTAssertEqual(snapshot.judgedTopics, [.adult, .leisure])

        let game = Verdict(reason: "A playable game.", verdict: "block", confidence: 100, kind: "games")
        let block = snapshot.block(for: game, threshold: 80)
        XCTAssertEqual(block?.cause, .classifier)
        XCTAssertEqual(block?.category, .games)
        XCTAssertEqual(block?.reason, "Games: needs a pass booked 8 h ahead, or a friend's YES. The model's reading: A playable game. (100% sure)")

        // Under the bar: left alone.
        XCTAssertNil(snapshot.block(for: Verdict(reason: "r", verdict: "block", confidence: 79, kind: "games"), threshold: 80))
        // Entertainment has minutes left, so a search the model calls entertainment stays open.
        XCTAssertNil(snapshot.block(for: Verdict(reason: "r", verdict: "block", confidence: 100, kind: "entertainment"), threshold: 80))
        // "none" and anything unreadable block nothing.
        XCTAssertNil(snapshot.block(for: Verdict(reason: "r", verdict: "allow", confidence: 100), threshold: 80))
        XCTAssertNil(snapshot.block(for: Verdict(reason: "r", verdict: "block", confidence: 100, kind: "nonsense"), threshold: 80))
        // Adult blocks while it is locked.
        let adult = snapshot.block(for: Verdict(reason: "Seeks porn.", verdict: "block", confidence: 100, kind: "adult"), threshold: 80)
        XCTAssertEqual(adult?.category, .adult)
        XCTAssertTrue(adult?.reason.hasPrefix("Adult: blocked. The model's reading: Seeks porn.") ?? false)
    }
}

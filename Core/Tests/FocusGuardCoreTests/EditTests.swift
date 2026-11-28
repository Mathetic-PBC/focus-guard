import XCTest
@testable import FocusGuardCore

final class EditTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func after(hours: Double) -> Date { t0.addingTimeInterval(hours * 3600) }

    let netflix = ViceItem(id: "netflix", name: "Netflix", category: .entertainment, sites: ["netflix.com"], limitMinutes: 30)
    let feed = ViceItem(id: "feed", name: "X feed", sites: ["x.com/home"], limitMinutes: 15)
    let loose = ViceItem(id: "loose", name: "Reading list", sites: ["example.com"])
    let morning = DayWindow(start: 8 * 60, end: 13 * 60)

    var config = ViceConfig()
    var profiles: [Profile] = []
    var state = ViceState()

    override func setUp() {
        config = ViceConfig(
            entertainment: CategoryRules(limitMinutes: 60, cliffs: [morning], passesPerWeek: 2),
            adult: CategoryRules(passesPerWeek: 4),
            adultOn: true,
            items: [netflix, feed, loose],
            ownHandles: ["+14155550100"])
        profiles = [Profile(id: "deep", name: "Deep Focus")]
        state = ViceState()
    }

    func direction(_ edit: ViceEdit) -> EditDirection {
        ViceEdits.direction(of: edit, config: config, profiles: profiles)
    }

    @discardableResult
    func submit(_ edit: ViceEdit, at now: Date? = nil) -> Result<EditOutcome, EditError> {
        ViceEdits.submit(edit, now: now ?? t0, config: &config, profiles: &profiles, state: &state)
    }

    // MARK: Which way a change leans

    func testLimits() {
        XCTAssertEqual(direction(.setCategoryLimit(.entertainment, 30)), .tighter)
        XCTAssertEqual(direction(.setCategoryLimit(.entertainment, 90)), .looser)
        XCTAssertEqual(direction(.setCategoryLimit(.entertainment, nil)), .looser)
        XCTAssertEqual(direction(.setCategoryLimit(.entertainment, 60)), .neutral)
        XCTAssertEqual(direction(.setCategoryLimit(.games, 45)), .tighter, "any limit is tighter than none")
        XCTAssertEqual(direction(.setItemLimit("feed", 10)), .tighter)
        XCTAssertEqual(direction(.setItemLimit("feed", 20)), .looser)
        XCTAssertEqual(direction(.setItemLimit("feed", nil)), .looser)
        XCTAssertEqual(direction(.setItemLimit("loose", 5)), .tighter)
    }

    func testCliffs() {
        XCTAssertEqual(direction(.addCategoryCliff(.games, morning)), .tighter)
        XCTAssertEqual(direction(.removeCategoryCliff(.entertainment, morning)), .looser)
        XCTAssertEqual(direction(.removeCategoryCliff(.games, morning)), .neutral)
        XCTAssertEqual(direction(.addItemCliff("feed", morning)), .tighter)
        XCTAssertEqual(direction(.removeItemCliff("feed", morning)), .neutral)
    }

    func testPassesAndTheirRules() {
        XCTAssertEqual(direction(.setPassesPerWeek(.entertainment, 1)), .tighter)
        XCTAssertEqual(direction(.setPassesPerWeek(.entertainment, 3)), .looser)
        XCTAssertEqual(direction(.setLeadMinutes(.adult, 600)), .tighter)
        XCTAssertEqual(direction(.setLeadMinutes(.adult, 120)), .looser)
        XCTAssertEqual(direction(.setMaxBookedMinutes(.adult, 30)), .tighter)
        XCTAssertEqual(direction(.setMaxBookedMinutes(.adult, 120)), .looser)
        XCTAssertEqual(direction(.setMaxFriendMinutes(.adult, 240)), .looser)
        XCTAssertEqual(direction(.setFriendUnlock(.adult, false)), .tighter)
        XCTAssertEqual(direction(.setFriendUnlock(.adult, true)), .neutral)
        XCTAssertEqual(direction(.setAdultOn(false)), .looser)
    }

    func testItemsSitesAndApps() {
        XCTAssertEqual(direction(.addItem(ViceItem(name: "Hulu", category: .entertainment, sites: ["hulu.com"]))), .tighter)
        XCTAssertEqual(direction(.addItem(ViceItem(name: "Notes"))), .neutral)
        XCTAssertEqual(direction(.removeItem("netflix")), .looser)
        XCTAssertEqual(direction(.removeItem("loose")), .neutral)
        XCTAssertEqual(direction(.addItemSite("netflix", "netflix.net")), .tighter)
        XCTAssertEqual(direction(.removeItemSite("netflix", "netflix.com")), .looser)
        XCTAssertEqual(direction(.removeItemSite("loose", "example.com")), .neutral)
        XCTAssertEqual(direction(.addItemApp("netflix", AppRef(bundleID: "com.netflix.app", name: "Netflix"))), .tighter)
        XCTAssertEqual(direction(.renameItem("netflix", "Films")), .neutral)
    }

    func testFriendsClassifierAndLocks() {
        let sam = Friend(id: "sam", name: "Sam", number: "+14155550132")
        XCTAssertEqual(direction(.addFriend(sam)), .looser)
        config.friends = [sam]
        XCTAssertEqual(direction(.removeFriend("sam")), .tighter)
        XCTAssertEqual(direction(.setThreshold(70)), .tighter)
        XCTAssertEqual(direction(.setThreshold(95)), .looser)
        XCTAssertEqual(direction(.setPolicy(notAllowed: "a", allowed: "b")), .looser)
        XCTAssertEqual(direction(.setModel("other:latest")), .looser)

        let window = LockWindow(id: "w", start: 8 * 60, end: 10 * 60, lockMinutes: 240)
        XCTAssertEqual(direction(.addLockWindow(profileID: "deep", window)), .tighter)
        profiles[0].lockWindows = [window]
        XCTAssertEqual(direction(.removeLockWindow(profileID: "deep", windowID: "w")), .looser)
    }

    func testOnlyALooserChangeWaitsAndAPassRaiseWaitsAWeek() {
        XCTAssertEqual(ViceEdits.delay(for: .setCategoryLimit(.games, 5), direction: .tighter), 0)
        XCTAssertEqual(ViceEdits.delay(for: .setCategoryLimit(.games, nil), direction: .looser), 24 * 3600)
        XCTAssertEqual(ViceEdits.delay(for: .setPassesPerWeek(.games, 9), direction: .looser), 7 * 24 * 3600)
        XCTAssertEqual(ViceEdits.delay(for: .setPassesPerWeek(.games, 0), direction: .tighter), 0)
        XCTAssertEqual(ViceEdits.delay(for: .renameItem("a", "b"), direction: .neutral), 0)
    }

    // MARK: Making changes

    func testAStricterChangeAppliesAtOnce() {
        XCTAssertEqual(submit(.setCategoryLimit(.entertainment, 40)), .success(.applied))
        XCTAssertEqual(config[.entertainment].limitMinutes, 40)
        XCTAssertEqual(state.pending, [])
    }

    func testALooserChangeWaitsADay() {
        guard case .success(.waiting(let pending)) = submit(.setCategoryLimit(.entertainment, 90)) else { return XCTFail() }
        XCTAssertEqual(pending.effectiveAt, after(hours: 24))
        XCTAssertEqual(pending.summary, "Entertainment limit: 60 min → 90 min")
        XCTAssertEqual(config[.entertainment].limitMinutes, 60, "nothing changes yet")

        XCTAssertEqual(ViceEdits.settle(now: after(hours: 23.99), config: &config, profiles: &profiles, state: &state), [])
        XCTAssertEqual(config[.entertainment].limitMinutes, 60)
        XCTAssertEqual(ViceEdits.settle(now: after(hours: 24), config: &config, profiles: &profiles, state: &state), [pending])
        XCTAssertEqual(config[.entertainment].limitMinutes, 90)
        XCTAssertEqual(state.pending, [])
    }

    func testRaisingPassesWaitsSevenDaysAndLoweringIsImmediate() {
        guard case .success(.waiting(let pending)) = submit(.setPassesPerWeek(.adult, 6)) else { return XCTFail() }
        XCTAssertEqual(pending.effectiveAt, after(hours: 7 * 24))
        XCTAssertEqual(config[.adult].passesPerWeek, 4)
        ViceEdits.settle(now: after(hours: 6 * 24 + 23), config: &config, profiles: &profiles, state: &state)
        XCTAssertEqual(config[.adult].passesPerWeek, 4)
        ViceEdits.settle(now: after(hours: 7 * 24), config: &config, profiles: &profiles, state: &state)
        XCTAssertEqual(config[.adult].passesPerWeek, 6)

        XCTAssertEqual(submit(.setPassesPerWeek(.adult, 2)), .success(.applied))
        XCTAssertEqual(config[.adult].passesPerWeek, 2)
    }

    func testAWaitingChangeCanBeCalledOff() {
        guard case .success(.waiting(let pending)) = submit(.removeCategoryCliff(.entertainment, morning)) else {
            return XCTFail()
        }
        XCTAssertTrue(ViceEdits.cancel(pending.id, state: &state))
        ViceEdits.settle(now: after(hours: 48), config: &config, profiles: &profiles, state: &state)
        XCTAssertEqual(config[.entertainment].cliffs, [morning])
        XCTAssertFalse(ViceEdits.cancel(pending.id, state: &state))
    }

    func testANewChangeToTheSameSettingReplacesTheOneWaiting() {
        submit(.setCategoryLimit(.entertainment, 120))
        // A change of mind, later: the earlier wish does not arrive.
        guard case .success(.waiting(let second)) = submit(.setCategoryLimit(.entertainment, 90), at: after(hours: 2)) else {
            return XCTFail()
        }
        XCTAssertEqual(state.pending, [second])
        XCTAssertEqual(second.effectiveAt, after(hours: 26))

        // Tightening instead: applies now and the looser wish is dropped.
        XCTAssertEqual(submit(.setCategoryLimit(.entertainment, 45), at: after(hours: 3)), .success(.applied))
        XCTAssertEqual(state.pending, [])
        ViceEdits.settle(now: after(hours: 100), config: &config, profiles: &profiles, state: &state)
        XCTAssertEqual(config[.entertainment].limitMinutes, 45)
    }

    func testSettingItBackCallsOffTheWaitingChange() {
        submit(.setCategoryLimit(.entertainment, 120))
        XCTAssertEqual(submit(.setCategoryLimit(.entertainment, 60)), .success(.applied))
        XCTAssertEqual(state.pending, [])
        XCTAssertEqual(submit(.setCategoryLimit(.entertainment, 60)), .success(.unchanged))
    }

    func testChangingACliffIsAStricterAddAndALooserRemove() {
        let shorter = DayWindow(start: 8 * 60, end: 11 * 60)
        XCTAssertEqual(submit(.addCategoryCliff(.entertainment, shorter)), .success(.applied))
        guard case .success(.waiting) = submit(.removeCategoryCliff(.entertainment, morning)) else { return XCTFail() }
        XCTAssertEqual(config[.entertainment].cliffs, [morning, shorter], "the longer one holds for a day yet")
        ViceEdits.settle(now: after(hours: 24), config: &config, profiles: &profiles, state: &state)
        XCTAssertEqual(config[.entertainment].cliffs, [shorter])
    }

    func testNeutralChangesAreMadeAtOnce() {
        XCTAssertEqual(submit(.renameItem("netflix", "Films")), .success(.applied))
        XCTAssertEqual(config.item("netflix")?.name, "Films")
        XCTAssertEqual(submit(.removeItem("loose")), .success(.applied))
        XCTAssertNil(config.item("loose"))
        XCTAssertEqual(submit(.removeItem("loose")), .success(.unchanged))
    }

    func testRemovingARestrictedItemWaits() {
        guard case .success(.waiting) = submit(.removeItem("netflix")) else { return XCTFail() }
        XCTAssertNotNil(config.item("netflix"))
        guard case .success(.waiting) = submit(.removeItemSite("feed", "x.com/home")) else { return XCTFail() }
        XCTAssertEqual(config.item("feed")?.sites, ["x.com/home"])
    }

    func testAddingASiteStoresItsRuleForm() {
        XCTAssertEqual(submit(.addItemSite("netflix", "https://www.Netflix.net/")), .success(.applied))
        XCTAssertEqual(config.item("netflix")?.sites, ["netflix.com", "netflix.net"])
        guard case .failure(let error) = submit(.addItemSite("netflix", "not a site")) else { return XCTFail() }
        XCTAssertTrue(error.message.contains("isn't a site"))
    }

    // MARK: A category's limit is at least its items'

    func testAnItemLimitAboveItsCategoryIsRefused() {
        guard case .failure(let error) = submit(.setItemLimit("netflix", 61)) else { return XCTFail() }
        XCTAssertTrue(error.message.contains("Entertainment allows 60 min"))
        XCTAssertEqual(config.item("netflix")?.limitMinutes, 30)
        if case .failure = submit(.setItemLimit("netflix", 60)) { XCTFail("equal is allowed") }
    }

    func testACategoryLimitBelowAnItemIsRefused() {
        guard case .failure(let error) = submit(.setCategoryLimit(.entertainment, 29)) else { return XCTFail() }
        XCTAssertTrue(error.message.contains("Netflix has a limit of 30 min"))
        XCTAssertEqual(submit(.setCategoryLimit(.entertainment, 30)), .success(.applied))
    }

    func testANewItemCannotExceedItsCategory() {
        let big = ViceItem(name: "Hulu", category: .entertainment, sites: ["hulu.com"], limitMinutes: 90)
        if case .success = submit(.addItem(big)) { XCTFail() }
        let standalone = ViceItem(name: "Chess", sites: ["chess.com"], limitMinutes: 90)
        XCTAssertEqual(submit(.addItem(standalone)), .success(.applied))
    }

    func testAWaitingChangeThatNoLongerFitsIsDropped() {
        // Raise Netflix to 60 (waits), then cut the category to 40 (now).
        guard case .success(.waiting) = submit(.setItemLimit("netflix", 60)) else { return XCTFail() }
        XCTAssertEqual(submit(.setCategoryLimit(.entertainment, 40)), .success(.applied))
        XCTAssertEqual(ViceEdits.settle(now: after(hours: 24), config: &config, profiles: &profiles, state: &state), [])
        XCTAssertEqual(config.item("netflix")?.limitMinutes, 30)
        XCTAssertEqual(state.pending, [])
    }

    func testAdultLimitCannotBeChanged() {
        if case .success = submit(.setCategoryLimit(.adult, 30)) { XCTFail() }
        if case .success = submit(.setCategoryLimit(.adult, nil)) { XCTFail() }
    }

    // MARK: Friends and locks

    func testAddingAFriendWaitsAndRemovingDoesNot() {
        let sam = Friend(id: "sam", name: "Sam", number: "+14155550132")
        guard case .success(.waiting(let pending)) = submit(.addFriend(sam)) else { return XCTFail() }
        XCTAssertEqual(config.friends, [])
        ViceEdits.settle(now: pending.effectiveAt, config: &config, profiles: &profiles, state: &state)
        XCTAssertEqual(config.friends, [sam])
        XCTAssertEqual(submit(.removeFriend("sam")), .success(.applied))
        XCTAssertEqual(config.friends, [])
    }

    func testOwnNumberIsRefusedAsAFriend() {
        if case .success = submit(.addFriend(Friend(name: "Me", number: "+14155550100"))) { XCTFail() }
        XCTAssertEqual(state.pending, [])
    }

    func testLockWindowsTightenNowAndLoosenLater() {
        let window = LockWindow(id: "w", start: 8 * 60, end: 10 * 60, lockMinutes: 240)
        XCTAssertEqual(submit(.addLockWindow(profileID: "deep", window)), .success(.applied))
        XCTAssertEqual(profiles[0].lockWindows, [window])

        guard case .success(.waiting(let pending)) = submit(.removeLockWindow(profileID: "deep", windowID: "w")) else {
            return XCTFail()
        }
        XCTAssertEqual(pending.summary, "Deep Focus: remove the 8 am–10 am lock")
        XCTAssertEqual(profiles[0].lockWindows, [window])
        ViceEdits.settle(now: after(hours: 24), config: &config, profiles: &profiles, state: &state)
        XCTAssertEqual(profiles[0].lockWindows, [])

        if case .success = submit(.addLockWindow(profileID: "gone", window)) { XCTFail() }
        if case .success = submit(.addLockWindow(
            profileID: "deep", LockWindow(start: 600, end: 600, lockMinutes: 60))) { XCTFail() }
    }

    func testEditsSurviveARoundTrip() throws {
        let edits: [ViceEdit] = [
            .setCategoryLimit(.games, nil), .setCategoryLimit(.games, 5), .addCategoryCliff(.adult, morning),
            .addItem(netflix), .removeItemApp("a", "b"), .setPolicy(notAllowed: "x", allowed: "y"),
            .addLockWindow(profileID: "p", LockWindow(id: "w", start: 1, end: 2, lockMinutes: 3)),
            .addFriend(Friend(id: "f", name: "Sam", number: "+14155550132")),
        ]
        for edit in edits {
            let data = try JSONEncoder().encode(edit)
            XCTAssertEqual(try JSONDecoder().decode(ViceEdit.self, from: data), edit)
        }
    }
}

import XCTest
@testable import FocusGuardCore

final class LockWindowTests: XCTestCase {
    func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    /// 15 January 2026 at a time of day, in UTC.
    func on15January(_ hour: Int, _ minute: Int) -> Date {
        calendar().date(from: DateComponents(year: 2026, month: 1, day: 15, hour: hour, minute: minute))!
    }

    func testWindowIsOpenFromItsStartUntilItsEnd() {
        let window = LockWindow(start: 8 * 60, end: 10 * 60, lockMinutes: 240)
        XCTAssertTrue(window.isOpen(atMinute: 8 * 60))
        XCTAssertTrue(window.isOpen(atMinute: 10 * 60 - 1))
        XCTAssertFalse(window.isOpen(atMinute: 8 * 60 - 1))
        XCTAssertFalse(window.isOpen(atMinute: 10 * 60))
        XCTAssertFalse(window.isOpen(atMinute: 0))
    }

    func testWindowCanRunPastMidnight() {
        let window = LockWindow(start: 22 * 60, end: 2 * 60, lockMinutes: 60)
        for minute in [22 * 60, 23 * 60 + 59, 0, 2 * 60 - 1] {
            XCTAssertTrue(window.isOpen(atMinute: minute), "\(minute)")
        }
        for minute in [2 * 60, 12 * 60, 22 * 60 - 1] {
            XCTAssertFalse(window.isOpen(atMinute: minute), "\(minute)")
        }
    }

    func testWindowThatEndsWhereItStartsIsNeverOpen() {
        let window = LockWindow(start: 9 * 60, end: 9 * 60, lockMinutes: 60)
        for minute in 0..<1440 {
            XCTAssertFalse(window.isOpen(atMinute: minute), "\(minute)")
        }
    }

    func testNoWindowsMeansNoLock() {
        XCTAssertNil(Profile(name: "Deep").lockEnd(startingAt: on15January(9, 0), calendar: calendar()))
    }

    func testLockEndIsTheLongestOfTheOpenWindows() {
        let profile = Profile(name: "Deep", lockWindows: [
            LockWindow(start: 8 * 60, end: 10 * 60, lockMinutes: 60),
            LockWindow(start: 9 * 60, end: 11 * 60, lockMinutes: 240),
            LockWindow(start: 12 * 60, end: 13 * 60, lockMinutes: 600),
        ])
        func end(_ hour: Int, _ minute: Int) -> Date? {
            profile.lockEnd(startingAt: on15January(hour, minute), calendar: calendar())
        }
        XCTAssertEqual(end(8, 30), on15January(8, 30).addingTimeInterval(60 * 60))
        // 9:30 is inside both of the first two windows. The four-hour lock wins.
        XCTAssertEqual(end(9, 30), on15January(9, 30).addingTimeInterval(240 * 60))
        XCTAssertEqual(end(10, 0), on15January(10, 0).addingTimeInterval(240 * 60))
        XCTAssertNil(end(11, 30))
        // The windows that aren't open don't count, however long their lock.
        XCTAssertEqual(end(12, 15), on15January(12, 15).addingTimeInterval(600 * 60))
    }

    func testLockEndAcrossMidnight() {
        let profile = Profile(name: "Night", lockWindows: [LockWindow(start: 22 * 60, end: 2 * 60, lockMinutes: 120)])
        let late = on15January(23, 30)
        let early = on15January(1, 0)
        XCTAssertEqual(profile.lockEnd(startingAt: late, calendar: calendar()), late.addingTimeInterval(7200))
        XCTAssertEqual(profile.lockEnd(startingAt: early, calendar: calendar()), early.addingTimeInterval(7200))
        XCTAssertNil(profile.lockEnd(startingAt: on15January(2, 0), calendar: calendar()))
    }

    func testWindowsAreReadOnTheLocalClock() {
        let profile = Profile(name: "Deep", lockWindows: [LockWindow(start: 8 * 60, end: 10 * 60, lockMinutes: 60)])
        // 17:00 in UTC is 9:00 in California in January.
        let instant = on15January(17, 0)
        XCTAssertNil(profile.lockEnd(startingAt: instant, calendar: calendar()))
        XCTAssertEqual(
            profile.lockEnd(startingAt: instant, calendar: calendar("America/Los_Angeles")),
            instant.addingTimeInterval(3600))
    }

    func testProfileSavedBeforeLockWindowsStillLoads() throws {
        let old = """
        {
          "apps" : [ { "bundleID" : "com.tinyspeck.slackmacgap", "name" : "Slack" } ],
          "appMode" : "block",
          "cooldownSeconds" : 300,
          "id" : "deep",
          "name" : "Deep",
          "siteMode" : "block",
          "sites" : [ "x.com" ]
        }
        """
        let profile = try JSONDecoder().decode(Profile.self, from: Data(old.utf8))
        XCTAssertEqual(profile.lockWindows, [])
        XCTAssertEqual(profile, Profile(
            id: "deep", name: "Deep", sites: ["x.com"],
            apps: [AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")], cooldownSeconds: 300))
    }

    func testConfigFileSavedBeforeLockWindowsKeepsItsProfiles() throws {
        let old = """
        { "profiles" : [
          { "apps" : [], "appMode" : "block", "cooldownSeconds" : 120, "id" : "deep",
            "name" : "Deep", "siteMode" : "allow", "sites" : [ "arxiv.org" ] }
        ] }
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("focusguard-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(old.utf8).write(to: url)
        let config = ConfigStore.load(from: url)
        XCTAssertEqual(config.profiles.map(\.id), ["deep"])
        XCTAssertEqual(config.profiles.first?.siteMode, .allow)
        XCTAssertEqual(config.profiles.first?.lockWindows, [])
    }

    func testLockWindowsSurviveSaveAndLoad() throws {
        let profile = Profile(name: "Deep", lockWindows: [
            LockWindow(start: 8 * 60, end: 10 * 60, lockMinutes: 240),
            LockWindow(start: 22 * 60, end: 60, lockMinutes: 30),
        ])
        let data = try JSONEncoder().encode(profile)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"lockWindows\""))
        XCTAssertEqual(try JSONDecoder().decode(Profile.self, from: data), profile)

        // A profile with none still writes the key, so the file always says what it holds.
        let plain = try JSONEncoder().encode(Profile(name: "Plain"))
        XCTAssertTrue(String(decoding: plain, as: UTF8.self).contains("\"lockWindows\":[]"))
    }
}

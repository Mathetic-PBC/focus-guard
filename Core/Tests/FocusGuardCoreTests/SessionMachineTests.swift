import XCTest
@testable import FocusGuardCore

final class SessionMachineTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let deep = "deep"
    let writing = "writing"

    func env(hold: Bool = false, known: Set<String> = ["deep", "writing"]) -> SessionEnvironment {
        SessionEnvironment(
            cooldown: { known.contains($0) ? 120 : nil },
            canHold: { _ in hold })
    }

    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testFocusOnStartsBlocking() {
        var m = SessionMachine()
        XCTAssertEqual(m.handle(.observed(deep), now: t0, env: env()), [.startBlocking(deep)])
        XCTAssertEqual(m.state, .active(profileID: deep))
    }

    func testUnknownProfileIsIgnored() {
        var m = SessionMachine()
        XCTAssertEqual(m.handle(.observed("gone"), now: t0, env: env()), [])
        XCTAssertEqual(m.state, .idle)
    }

    func testFocusOffStartsCooldownAndKeepsBlocking() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: env())
        let effects = m.handle(.observed(nil), now: at(10), env: env())
        XCTAssertEqual(effects, [.showCooldown(profileID: deep, until: at(130))])
        XCTAssertEqual(m.state, .coolingDown(profileID: deep, until: at(130)))
        XCTAssertFalse(effects.contains(.stopBlocking))
    }

    func testBlockingEndsOnlyWhenCooldownRunsOut() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: env())
        _ = m.handle(.observed(nil), now: at(10), env: env())
        XCTAssertEqual(m.handle(.tick, now: at(129), env: env()), [])
        XCTAssertEqual(m.handle(.tick, now: at(130), env: env()), [.hideCooldown, .stopBlocking])
        XCTAssertEqual(m.state, .idle)
    }

    func testStayFocusedCancelsCooldown() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: env())
        _ = m.handle(.observed(nil), now: at(10), env: env())
        XCTAssertEqual(m.handle(.cancelCooldown, now: at(60), env: env()), [.hideCooldown])
        XCTAssertEqual(m.state, .active(profileID: deep))
        XCTAssertEqual(m.handle(.tick, now: at(500), env: env()), [])
        XCTAssertEqual(m.state, .active(profileID: deep))
    }

    func testSwitchingFocusBackOnByHandCancelsCooldown() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: env())
        _ = m.handle(.observed(nil), now: at(10), env: env())
        XCTAssertEqual(m.handle(.observed(deep), now: at(12), env: env()), [.hideCooldown])
        XCTAssertEqual(m.state, .active(profileID: deep))
    }

    func testHoldSwitchesFocusBackOnWithoutCancelling() {
        var m = SessionMachine()
        let e = env(hold: true)
        _ = m.handle(.observed(deep), now: t0, env: e)
        XCTAssertEqual(
            m.handle(.observed(nil), now: at(10), env: e),
            [.showCooldown(profileID: deep, until: at(130)), .holdFocus(deep)])
        // The Focus returns because we asked for it. The countdown must go on.
        XCTAssertEqual(m.handle(.observed(deep), now: at(12), env: e), [])
        XCTAssertEqual(m.state, .coolingDown(profileID: deep, until: at(130)))
    }

    func testHeldFocusIsReleasedWhenCooldownEnds() {
        var m = SessionMachine()
        let e = env(hold: true)
        _ = m.handle(.observed(deep), now: t0, env: e)
        _ = m.handle(.observed(nil), now: at(10), env: e)
        _ = m.handle(.observed(deep), now: at(12), env: e)
        XCTAssertEqual(
            m.handle(.tick, now: at(130), env: e),
            [.hideCooldown, .stopBlocking, .releaseFocus(deep)])
        XCTAssertEqual(m.state, .idle)
        // The Focus is still reported on for a moment. It must not restart the session.
        XCTAssertEqual(m.handle(.observed(deep), now: at(131), env: e), [])
        XCTAssertEqual(m.state, .idle)
        // Once seen off, the next switch-on is a new session.
        XCTAssertEqual(m.handle(.observed(nil), now: at(132), env: e), [])
        XCTAssertEqual(m.handle(.observed(deep), now: at(200), env: e), [.startBlocking(deep)])
    }

    func testSwitchingOffAgainDuringHeldCooldownHoldsAgain() {
        var m = SessionMachine()
        let e = env(hold: true)
        _ = m.handle(.observed(deep), now: t0, env: e)
        _ = m.handle(.observed(nil), now: at(10), env: e)
        _ = m.handle(.observed(deep), now: at(12), env: e)
        XCTAssertEqual(m.handle(.observed(nil), now: at(40), env: e), [.holdFocus(deep)])
        XCTAssertEqual(m.handle(.observed(deep), now: at(42), env: e), [])
        XCTAssertEqual(m.state, .coolingDown(profileID: deep, until: at(130)))
    }

    func testReturnOutsideHoldWindowCountsAsChangeOfMind() {
        var m = SessionMachine()
        let e = env(hold: true)
        _ = m.handle(.observed(deep), now: t0, env: e)
        _ = m.handle(.observed(nil), now: at(10), env: e)
        _ = m.handle(.tick, now: at(10 + SessionMachine.holdWindow + 1), env: e)
        XCTAssertEqual(m.handle(.observed(deep), now: at(60), env: e), [.hideCooldown])
        XCTAssertEqual(m.state, .active(profileID: deep))
    }

    func testStayFocusedAsksForFocusBackWhenItIsOff() {
        var m = SessionMachine()
        let e = env(hold: true)
        _ = m.handle(.observed(deep), now: t0, env: e)
        _ = m.handle(.observed(nil), now: at(10), env: e)
        _ = m.handle(.tick, now: at(40), env: e)
        XCTAssertEqual(m.handle(.cancelCooldown, now: at(50), env: e), [.hideCooldown, .holdFocus(deep)])
        XCTAssertEqual(m.handle(.observed(deep), now: at(52), env: e), [])
        XCTAssertEqual(m.state, .active(profileID: deep))
    }

    func testEndSessionFromMenuAlsoWaits() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: env())
        XCTAssertEqual(
            m.handle(.requestEnd, now: at(5), env: env()),
            [.showCooldown(profileID: deep, until: at(125))])
        XCTAssertEqual(
            m.handle(.tick, now: at(125), env: env()),
            [.hideCooldown, .stopBlocking, .releaseFocus(deep)])
        // The Focus is still on in macOS. It stays ignored until it goes off.
        XCTAssertEqual(m.suppressed, deep)
    }

    func testSwitchingToAnotherConnectedFocusWaitsThenChangesRules() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: env())
        _ = m.handle(.observed(writing), now: at(10), env: env())
        XCTAssertEqual(m.state, .coolingDown(profileID: deep, until: at(130)))
        XCTAssertEqual(m.handle(.tick, now: at(130), env: env()), [.hideCooldown, .startBlocking(writing)])
        XCTAssertEqual(m.state, .active(profileID: writing))
    }

    func testRestartDuringCooldownDoesNotShortenIt() {
        var m = SessionMachine(restoring: .coolingDown(profileID: deep, until: at(20)), suppressed: nil)
        XCTAssertEqual(m.state, .active(profileID: deep))
        // The cool-down that was about to finish is gone. A full one starts.
        XCTAssertEqual(
            m.handle(.observed(nil), now: at(19), env: env()),
            [.showCooldown(profileID: deep, until: at(139))])
    }

    func testRestartWhileFocusStillOnStaysActive() {
        var m = SessionMachine(restoring: .active(profileID: deep), suppressed: nil)
        XCTAssertEqual(m.handle(.observed(deep), now: t0, env: env()), [])
        XCTAssertEqual(m.state, .active(profileID: deep))
    }

    func testDeletedProfileEndsSessionWithoutCooldown() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: env())
        XCTAssertEqual(m.handle(.observed(nil), now: at(10), env: env(known: [])), [.stopBlocking])
        XCTAssertEqual(m.state, .idle)
    }

    // MARK: Lock windows

    /// t0 is 13:46:40 UTC. A deep session that starts between 13:00 and 15:00
    /// is locked for an hour, so one started at t0 is locked until at(3600).
    /// Writing has no lock windows.
    func lockedEnv(hold: Bool = false, known: Set<String> = ["deep", "writing"]) -> SessionEnvironment {
        let utc: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            return calendar
        }()
        let profile = Profile(
            id: deep, name: "Deep",
            lockWindows: [LockWindow(start: 13 * 60, end: 15 * 60, lockMinutes: 60)])
        return SessionEnvironment(
            cooldown: { known.contains($0) ? 120 : nil },
            canHold: { _ in hold },
            lock: { id, start in id == profile.id ? profile.lockEnd(startingAt: start, calendar: utc) : nil })
    }

    func testSessionStartedInsideWindowIsLockedForItsLength() {
        var m = SessionMachine()
        XCTAssertEqual(m.handle(.observed(deep), now: t0, env: lockedEnv()), [.startBlocking(deep)])
        XCTAssertEqual(m.lockedUntil, at(3600))
        XCTAssertTrue(m.isLocked(now: at(3599)))
        XCTAssertFalse(m.isLocked(now: at(3600)))
    }

    func testLockRunsItsFullLengthPastTheWindowsEnd() {
        var m = SessionMachine()
        // 14:50, ten minutes before the window closes.
        _ = m.handle(.observed(deep), now: at(3800), env: lockedEnv())
        XCTAssertEqual(m.lockedUntil, at(3800 + 3600))
    }

    func testSessionStartedOutsideWindowIsNotLocked() {
        var m = SessionMachine()
        // 15:46, after the window has closed.
        _ = m.handle(.observed(deep), now: at(7200), env: lockedEnv())
        XCTAssertNil(m.lockedUntil)
        XCTAssertFalse(m.isLocked(now: at(7201)))
        XCTAssertEqual(
            m.handle(.observed(nil), now: at(7210), env: lockedEnv()),
            [.showCooldown(profileID: deep, until: at(7330))])

        // A profile with no windows is never locked.
        var w = SessionMachine()
        _ = w.handle(.observed(writing), now: t0, env: lockedEnv())
        XCTAssertNil(w.lockedUntil)
    }

    func testLockThatEndsBeforeItStartsIsNoLock() {
        let e = SessionEnvironment(cooldown: { _ in 120 }, canHold: { _ in false }, lock: { _, start in start })
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: e)
        XCTAssertNil(m.lockedUntil)
    }

    func testFocusOffDuringLockAsksForItBackAndStartsNoCooldown() {
        var m = SessionMachine()
        let e = lockedEnv(hold: true)
        _ = m.handle(.observed(deep), now: t0, env: e)
        XCTAssertEqual(m.handle(.observed(nil), now: at(10), env: e), [.holdFocus(deep)])
        XCTAssertEqual(m.state, .active(profileID: deep))
        XCTAssertEqual(m.handle(.observed(deep), now: at(12), env: e), [])
        XCTAssertEqual(m.state, .active(profileID: deep))
    }

    func testFocusOffDuringLockWithoutShortcutsChangesNothing() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: lockedEnv())
        XCTAssertEqual(m.handle(.observed(nil), now: at(10), env: lockedEnv()), [])
        XCTAssertEqual(m.state, .active(profileID: deep))
        XCTAssertEqual(m.handle(.tick, now: at(500), env: lockedEnv()), [])
    }

    func testLockedFocusIsAskedForAgainNoMoreThanOncePerHoldWindow() {
        var m = SessionMachine()
        let e = lockedEnv(hold: true)
        _ = m.handle(.observed(deep), now: t0, env: e)
        XCTAssertEqual(m.handle(.observed(nil), now: at(10), env: e), [.holdFocus(deep)])
        // More reports of the Focus being off don't ask again straight away.
        XCTAssertEqual(m.handle(.observed(writing), now: at(11), env: e), [])
        XCTAssertEqual(m.handle(.observed(nil), now: at(12), env: e), [])

        var asked: [TimeInterval] = [10]
        for second in stride(from: 13.0, through: 400, by: 1) {
            let effects = m.handle(.tick, now: at(second), env: e)
            if effects == [.holdFocus(deep)] {
                asked.append(second)
            } else {
                XCTAssertEqual(effects, [])
            }
        }
        // It keeps asking while the Focus stays off, but never sooner than the window.
        XCTAssertEqual(asked[1], 10 + SessionMachine.holdWindow + 1)
        XCTAssertGreaterThan(asked.count, 10)
        for (earlier, later) in zip(asked, asked.dropFirst()) {
            XCTAssertGreaterThan(later - earlier, SessionMachine.holdWindow)
        }
        XCTAssertEqual(m.state, .active(profileID: deep))

        // Once the Focus is back, asking stops.
        _ = m.handle(.observed(deep), now: at(401), env: e)
        for second in stride(from: 402.0, through: 500, by: 1) {
            XCTAssertEqual(m.handle(.tick, now: at(second), env: e), [])
        }
    }

    func testNothingIsAskedBeforeMacOSHasReportedAfterARestart() {
        var m = SessionMachine(restoring: .active(profileID: deep), suppressed: nil, lockedUntil: at(3600))
        XCTAssertEqual(m.handle(.tick, now: at(1), env: lockedEnv(hold: true)), [])
        XCTAssertEqual(m.handle(.observed(nil), now: at(2), env: lockedEnv(hold: true)), [.holdFocus(deep)])
    }

    func testEndSessionIsIgnoredWhileLocked() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: lockedEnv())
        XCTAssertEqual(m.handle(.requestEnd, now: at(5), env: lockedEnv()), [])
        XCTAssertEqual(m.state, .active(profileID: deep))
        XCTAssertEqual(m.lockedUntil, at(3600))
        // Nor with the Focus already off.
        _ = m.handle(.observed(nil), now: at(6), env: lockedEnv())
        XCTAssertEqual(m.handle(.requestEnd, now: at(7), env: lockedEnv()), [])
        XCTAssertEqual(m.state, .active(profileID: deep))
    }

    func testAnotherFocusDoesNotReplaceALockedSession() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: lockedEnv(hold: true))
        XCTAssertEqual(m.handle(.observed(writing), now: at(10), env: lockedEnv(hold: true)), [.holdFocus(deep)])
        XCTAssertEqual(m.state, .active(profileID: deep))
        for second in stride(from: 11.0, to: 3600, by: 1) {
            XCTAssertFalse(m.handle(.tick, now: at(second), env: lockedEnv()).contains(.startBlocking(writing)))
        }
        XCTAssertEqual(m.state, .active(profileID: deep))

        // When the lock runs out, the other Focus takes over the ordinary way.
        XCTAssertEqual(
            m.handle(.tick, now: at(3600), env: lockedEnv()),
            [.showCooldown(profileID: deep, until: at(3720))])
        XCTAssertEqual(m.handle(.tick, now: at(3720), env: lockedEnv()), [.hideCooldown, .startBlocking(writing)])
        XCTAssertEqual(m.state, .active(profileID: writing))
        XCTAssertNil(m.lockedUntil)
    }

    func testNoEventsBeforeTheLockEndsReachIdle() {
        let sequences: [[(TimeInterval, SessionEvent)]] = [
            [(10, .observed(nil)), (11, .requestEnd), (130, .tick), (131, .cancelCooldown), (3599, .tick)],
            [(10, .requestEnd), (11, .observed(nil)), (200, .tick), (201, .requestEnd), (3599, .tick)],
            [(10, .observed(writing)), (130, .tick), (131, .observed(nil)), (260, .tick), (3599, .requestEnd)],
            [(10, .observed(nil)), (12, .observed(deep)), (13, .observed(nil)), (14, .requestEnd), (3599.9, .tick)],
            [(10, .observed("gone")), (11, .cancelCooldown), (12, .requestEnd), (3000, .tick), (3599, .observed(nil))],
        ]
        let envs = [lockedEnv(), lockedEnv(hold: true), lockedEnv(known: []), lockedEnv(hold: true, known: [])]
        for e in envs {
            for sequence in sequences {
                var m = SessionMachine()
                _ = m.handle(.observed(deep), now: t0, env: lockedEnv())
                for (second, event) in sequence {
                    let effects = m.handle(event, now: at(second), env: e)
                    XCTAssertEqual(m.state, .active(profileID: deep), "\(event) at \(second)")
                    XCTAssertTrue(effects.allSatisfy { $0 == .holdFocus(deep) }, "\(event) at \(second): \(effects)")
                }
            }
        }

        // And a long run of events picked from a fixed seed, so it fails the same way twice.
        let events: [SessionEvent] = [
            .observed(nil), .observed(deep), .observed(writing), .observed("gone"),
            .tick, .cancelCooldown, .requestEnd,
        ]
        var seed: UInt64 = 7
        func pick(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        for _ in 0..<200 {
            var m = SessionMachine()
            _ = m.handle(.observed(deep), now: t0, env: lockedEnv())
            var second: TimeInterval = 0
            while true {
                second += TimeInterval(pick(60))
                guard second < 3600 else { break }
                let event = events[pick(events.count)]
                let effects = m.handle(event, now: at(second), env: envs[pick(envs.count)])
                XCTAssertEqual(m.state, .active(profileID: deep), "\(event) at \(second)")
                XCTAssertTrue(effects.allSatisfy { $0 == .holdFocus(deep) }, "\(event) at \(second): \(effects)")
            }
        }
    }

    func testLockRunningOutWithFocusOffStartsTheUsualCooldown() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: lockedEnv())
        _ = m.handle(.observed(nil), now: at(10), env: lockedEnv())
        XCTAssertEqual(m.handle(.tick, now: at(3599), env: lockedEnv()), [])
        XCTAssertEqual(
            m.handle(.tick, now: at(3600), env: lockedEnv()),
            [.showCooldown(profileID: deep, until: at(3720))])
        XCTAssertEqual(m.state, .coolingDown(profileID: deep, until: at(3720)))
        XCTAssertNil(m.lockedUntil)
        XCTAssertEqual(m.handle(.tick, now: at(3719), env: lockedEnv()), [])
        XCTAssertEqual(m.handle(.tick, now: at(3720), env: lockedEnv()), [.hideCooldown, .stopBlocking])
        XCTAssertEqual(m.state, .idle)
    }

    func testLockRunningOutWithFocusOffHoldsItThroughTheCooldown() {
        var m = SessionMachine()
        let e = lockedEnv(hold: true)
        _ = m.handle(.observed(deep), now: t0, env: e)
        _ = m.handle(.observed(nil), now: at(10), env: e)
        XCTAssertEqual(
            m.handle(.tick, now: at(3600), env: e),
            [.showCooldown(profileID: deep, until: at(3720)), .holdFocus(deep)])
        // The Focus returns because we asked. The countdown goes on.
        XCTAssertEqual(m.handle(.observed(deep), now: at(3602), env: e), [])
        XCTAssertEqual(
            m.handle(.tick, now: at(3720), env: e),
            [.hideCooldown, .stopBlocking, .releaseFocus(deep)])
        XCTAssertEqual(m.state, .idle)
        XCTAssertEqual(m.suppressed, deep)
    }

    func testLockRunningOutWithFocusOnChangesNothing() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: lockedEnv())
        XCTAssertEqual(m.handle(.tick, now: at(3600), env: lockedEnv()), [])
        XCTAssertEqual(m.state, .active(profileID: deep))
        XCTAssertNil(m.lockedUntil)
        XCTAssertFalse(m.isLocked(now: at(3600)))
        // From here it is an ordinary session.
        XCTAssertEqual(
            m.handle(.requestEnd, now: at(3601), env: lockedEnv()),
            [.showCooldown(profileID: deep, until: at(3721))])
    }

    func testEventsAfterTheLockEndsAreOrdinaryEvenBeforeATick() {
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: lockedEnv())
        XCTAssertEqual(
            m.handle(.requestEnd, now: at(3600), env: lockedEnv()),
            [.showCooldown(profileID: deep, until: at(3720))])
        XCTAssertNil(m.lockedUntil)

        var n = SessionMachine()
        _ = n.handle(.observed(deep), now: t0, env: lockedEnv(hold: true))
        XCTAssertEqual(
            n.handle(.observed(nil), now: at(3600), env: lockedEnv(hold: true)),
            [.showCooldown(profileID: deep, until: at(3720)), .holdFocus(deep)])
        XCTAssertNil(n.lockedUntil)
        XCTAssertEqual(n.handle(.tick, now: at(3601), env: lockedEnv(hold: true)), [])
    }

    func testSessionHandedOverToIsLockedByItsOwnWindows() {
        let e = SessionEnvironment(
            cooldown: { _ in 120 }, canHold: { _ in false },
            lock: { [writing] id, start in id == writing ? start.addingTimeInterval(600) : nil })
        var m = SessionMachine()
        _ = m.handle(.observed(deep), now: t0, env: e)
        XCTAssertNil(m.lockedUntil)
        _ = m.handle(.observed(writing), now: at(10), env: e)
        XCTAssertEqual(m.handle(.tick, now: at(130), env: e), [.hideCooldown, .startBlocking(writing)])
        XCTAssertEqual(m.lockedUntil, at(730))
        XCTAssertEqual(m.handle(.requestEnd, now: at(131), env: e), [])
    }

    func testRestartKeepsTheLock() {
        var m = SessionMachine(restoring: .active(profileID: deep), suppressed: nil, lockedUntil: at(3600))
        XCTAssertEqual(m.lockedUntil, at(3600))
        XCTAssertTrue(m.isLocked(now: at(100)))
        XCTAssertEqual(m.handle(.requestEnd, now: at(100), env: lockedEnv()), [])
        XCTAssertEqual(m.handle(.observed(nil), now: at(101), env: lockedEnv()), [])
        XCTAssertEqual(m.state, .active(profileID: deep))

        let cooling = SessionMachine(
            restoring: .coolingDown(profileID: deep, until: at(20)), suppressed: nil, lockedUntil: at(3600))
        XCTAssertEqual(cooling.state, .active(profileID: deep))
        XCTAssertEqual(cooling.lockedUntil, at(3600))
    }

    func testRestoringIdleDropsTheLock() {
        let m = SessionMachine(restoring: .idle, suppressed: nil, lockedUntil: at(3600))
        XCTAssertNil(m.lockedUntil)
        XCTAssertFalse(m.isLocked(now: at(100)))
    }

    func testRestoringWithoutALockIsUnlocked() {
        var m = SessionMachine(restoring: .active(profileID: deep), suppressed: nil)
        XCTAssertNil(m.lockedUntil)
        XCTAssertEqual(
            m.handle(.requestEnd, now: at(5), env: lockedEnv()),
            [.showCooldown(profileID: deep, until: at(125))])
    }
}

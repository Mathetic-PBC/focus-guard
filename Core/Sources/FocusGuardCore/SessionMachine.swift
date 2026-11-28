import Foundation

public enum SessionState: Codable, Equatable, Sendable {
    /// Nothing is blocked.
    case idle
    /// A profile's rules are in force.
    case active(profileID: String)
    /// The Focus was switched off. Rules stay in force until `until`, unless cancelled.
    case coolingDown(profileID: String, until: Date)

    public var profileID: String? {
        switch self {
        case .idle: return nil
        case .active(let id), .coolingDown(let id, _): return id
        }
    }
}

public enum SessionEvent: Equatable, Sendable {
    /// What macOS says right now: the profile whose Focus is on, or nil for none.
    case observed(String?)
    case tick
    /// "Stay focused", pressed during a cool-down.
    case cancelCooldown
    /// "End session", chosen from the menu while the Focus is still on.
    case requestEnd
}

public enum SessionEffect: Equatable, Sendable {
    case startBlocking(String)
    case stopBlocking
    case showCooldown(profileID: String, until: Date)
    case hideCooldown
    /// Switch the system Focus back on, so it stays on through the cool-down.
    case holdFocus(String)
    /// Switch the system Focus off, now that the cool-down has run out.
    case releaseFocus(String)
}

public struct SessionEnvironment {
    /// The cool-down for a profile, or nil when the profile no longer exists.
    public var cooldown: (String) -> TimeInterval?
    /// Whether the system Focus for a profile can be switched on from here.
    public var canHold: (String) -> Bool
    /// When a session of a profile that starts at the given time stops being
    /// locked, or nil when it isn't locked at all.
    public var lock: (String, Date) -> Date?

    public init(
        cooldown: @escaping (String) -> TimeInterval?,
        canHold: @escaping (String) -> Bool,
        lock: @escaping (String, Date) -> Date? = { _, _ in nil }
    ) {
        self.cooldown = cooldown
        self.canHold = canHold
        self.lock = lock
    }
}

/// Decides when rules are in force. Holds no timers and touches nothing outside
/// itself: it takes events and a clock reading, and returns what should happen.
///
/// The rule it exists for: switching a Focus off never ends blocking at once.
/// It starts a cool-down, and blocking ends only when that runs out.
///
/// A session that starts inside one of its profile's lock windows goes further.
/// Until the lock runs out, switching the Focus off starts no cool-down at all,
/// the Focus is asked back on, and "End session" does nothing.
public struct SessionMachine: Equatable, Sendable {
    /// How long after asking for the Focus to be switched back on its return is
    /// taken to be our doing and not the person's.
    public static let holdWindow: TimeInterval = 15

    public private(set) var state: SessionState
    /// The last thing macOS reported, once it has reported anything.
    public private(set) var observed: String?
    public private(set) var hasObserved = false
    /// A profile whose session ended while its Focus was still on. It is ignored
    /// until the Focus is seen off, so ending a session cannot restart it.
    public private(set) var suppressed: String?
    /// Until when the running session can't be ended. Set as a session starts,
    /// from its profile's lock windows, and cleared when the session ends or
    /// the lock runs out. Always nil while idle or cooling down.
    public private(set) var lockedUntil: Date?
    private var holdRequestedAt: Date?

    public init() {
        state = .idle
    }

    /// Picks up after a restart. A cool-down that was running is not resumed:
    /// the session returns to active, and a fresh cool-down starts if the Focus
    /// turns out to be off. Quitting the app therefore cannot shorten the wait.
    /// For the same reason a lock carries over as it was.
    public init(restoring saved: SessionState, suppressed: String?, lockedUntil: Date? = nil) {
        switch saved {
        case .idle: state = .idle
        case .active(let id), .coolingDown(let id, _): state = .active(profileID: id)
        }
        self.suppressed = suppressed
        self.lockedUntil = state == .idle ? nil : lockedUntil
    }

    /// Whether the session can't be ended at this moment.
    public func isLocked(now: Date) -> Bool {
        guard let lockedUntil else { return false }
        return now < lockedUntil
    }

    public mutating func handle(_ event: SessionEvent, now: Date, env: SessionEnvironment) -> [SessionEffect] {
        switch event {
        case .observed(let profile): return observe(profile, now: now, env: env)
        case .tick: return tick(now: now, env: env)
        case .cancelCooldown: return cancel(now: now, env: env)
        case .requestEnd: return requestEnd(now: now, env: env)
        }
    }

    private func eligible(_ profile: String?, env: SessionEnvironment) -> String? {
        guard let profile, profile != suppressed, env.cooldown(profile) != nil else { return nil }
        return profile
    }

    /// Whether macOS has said that the running session's Focus is off.
    private func isFocusOff(_ current: String) -> Bool {
        hasObserved && observed != current
    }

    private mutating func observe(_ profile: String?, now: Date, env: SessionEnvironment) -> [SessionEffect] {
        hasObserved = true
        observed = profile
        if suppressed != nil, suppressed != profile { suppressed = nil }

        switch state {
        case .idle:
            guard let next = eligible(profile, env: env) else { return [] }
            return begin(next, now: now, env: env)

        case .active(let current):
            if profile == current {
                holdRequestedAt = nil
                return []
            }
            if isLocked(now: now) {
                // The session goes on as if nothing happened, and the Focus is
                // asked back. A different Focus coming on is treated the same.
                return askForFocus(current, now: now, env: env)
            }
            return startCooldown(current, now: now, env: env)

        case .coolingDown(let current, _):
            if profile == current {
                if holdRequestedAt != nil {
                    // The Focus came back because we asked. The cool-down runs on.
                    holdRequestedAt = nil
                    return []
                }
                // The person switched it back on. That is a change of mind.
                state = .active(profileID: current)
                return [.hideCooldown]
            }
            if holdRequestedAt == nil, env.canHold(current) {
                holdRequestedAt = now
                return [.holdFocus(current)]
            }
            return []
        }
    }

    private mutating func tick(now: Date, env: SessionEnvironment) -> [SessionEffect] {
        if let asked = holdRequestedAt, now.timeIntervalSince(asked) > Self.holdWindow {
            holdRequestedAt = nil
        }
        if lockedUntil != nil, case .active(let current) = state {
            if isLocked(now: now) {
                // macOS reports a change only once, so a Focus that stays off
                // is asked for again from here, each time the last request lapses.
                return isFocusOff(current) ? askForFocus(current, now: now, env: env) : []
            }
            // The lock has run out. A Focus that is off now counts as switched
            // off now, and the session ends the ordinary way.
            lockedUntil = nil
            return isFocusOff(current) ? startCooldown(current, now: now, env: env) : []
        }
        guard case .coolingDown(let current, let until) = state, now >= until else { return [] }
        holdRequestedAt = nil

        if observed == current {
            suppressed = current
            state = .idle
            lockedUntil = nil
            return [.hideCooldown, .stopBlocking, .releaseFocus(current)]
        }
        return [.hideCooldown] + endSession(now: now, env: env)
    }

    /// Starts a session, locked if it starts inside one of its lock windows.
    private mutating func begin(_ profile: String, now: Date, env: SessionEnvironment) -> [SessionEffect] {
        state = .active(profileID: profile)
        // A request made during an earlier session says nothing about this one.
        holdRequestedAt = nil
        lockedUntil = env.lock(profile, now).flatMap { $0 > now ? $0 : nil }
        return [.startBlocking(profile)]
    }

    /// Asks for the session's Focus to be switched back on, unless that was
    /// asked less than `holdWindow` ago or can't be done from here.
    private mutating func askForFocus(_ current: String, now: Date, env: SessionEnvironment) -> [SessionEffect] {
        guard holdRequestedAt == nil, env.canHold(current) else { return [] }
        holdRequestedAt = now
        return [.holdFocus(current)]
    }

    /// What follows the Focus of an unlocked session going off.
    private mutating func startCooldown(_ current: String, now: Date, env: SessionEnvironment) -> [SessionEffect] {
        guard let cooldown = env.cooldown(current) else {
            return endSession(now: now, env: env)
        }
        let until = now.addingTimeInterval(cooldown)
        state = .coolingDown(profileID: current, until: until)
        lockedUntil = nil
        var effects: [SessionEffect] = [.showCooldown(profileID: current, until: until)]
        if env.canHold(current) {
            holdRequestedAt = now
            effects.append(.holdFocus(current))
        }
        return effects
    }

    /// Ends the current session and, if another connected Focus is on, starts its.
    private mutating func endSession(now: Date, env: SessionEnvironment) -> [SessionEffect] {
        if let next = eligible(observed, env: env), next != state.profileID {
            return begin(next, now: now, env: env)
        }
        state = .idle
        lockedUntil = nil
        return [.stopBlocking]
    }

    private mutating func cancel(now: Date, env: SessionEnvironment) -> [SessionEffect] {
        guard case .coolingDown(let current, _) = state else { return [] }
        state = .active(profileID: current)
        var effects: [SessionEffect] = [.hideCooldown]
        if observed != current, env.canHold(current) {
            holdRequestedAt = now
            effects.append(.holdFocus(current))
        } else {
            holdRequestedAt = nil
        }
        return effects
    }

    private mutating func requestEnd(now: Date, env: SessionEnvironment) -> [SessionEffect] {
        guard case .active(let current) = state, !isLocked(now: now) else { return [] }
        guard let cooldown = env.cooldown(current) else { return endSession(now: now, env: env) }
        let until = now.addingTimeInterval(cooldown)
        state = .coolingDown(profileID: current, until: until)
        lockedUntil = nil
        return [.showCooldown(profileID: current, until: until)]
    }
}

import Foundation

public enum PassError: Error, Equatable, Sendable {
    case categoryOff
    case badLength(max: Int)
    /// Booked with less notice than the category asks for.
    case tooSoon(earliest: Date)
    /// Booked further ahead than the end of tomorrow.
    case tooFar(latest: Date)
    case noneLeft
    /// One booked pass a day in each category.
    case oneADay
    case overlaps
    case friendUnlockOff
    case requestPending
    case alreadyStarted
    case unknownPass

    public var message: String {
        switch self {
        case .categoryOff: return "This category isn't switched on."
        case .badLength(let max): return "A pass can be at most \(DurationText.spoken(minutes: max))."
        case .tooSoon(let earliest):
            return "That is too soon. The earliest start is \(Self.when(earliest))."
        case .tooFar(let latest):
            return "A pass can be booked for today or tomorrow only, up to \(Self.when(latest))."
        case .noneLeft: return "No passes are left for that week."
        case .oneADay: return "One booked pass a day in each category, and that day already has one."
        case .overlaps: return "That overlaps a pass you already have."
        case .friendUnlockOff: return "Friend unlock is off for this category."
        case .requestPending: return "A request is already waiting for an answer."
        case .alreadyStarted: return "A pass that has started can't be cancelled."
        case .unknownPass: return "That pass no longer exists."
        }
    }

    private static func when(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE h:mm a"
        return formatter.string(from: date)
    }
}

/// The rules for getting a pass. There are two ways: book one ahead, or have
/// a friend say YES. Neither can be decided on the spot by the person the
/// pass is for, which is the point of both.
public enum PassBook {
    /// Weeks run Monday to Sunday, in local time, whatever the Mac's region
    /// says, so that the count turns over at the same moment everywhere.
    public static func week(of date: Date, calendar: Calendar) -> DateInterval {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        return iso.dateInterval(of: .weekOfYear, for: date)
            ?? DateInterval(start: calendar.startOfDay(for: date), duration: 7 * 86400)
    }

    /// Passes that count against a week: those that start in it. One booked
    /// on Sunday for Monday comes out of the new week.
    public static func used(_ category: ViceCategory, inWeekOf date: Date, state: ViceState, calendar: Calendar) -> Int {
        let week = week(of: date, calendar: calendar)
        return state.passes.filter { $0.category == category && week.start <= $0.start && $0.start < week.end }.count
    }

    public static func remaining(
        _ category: ViceCategory, inWeekOf date: Date, config: ViceConfig, state: ViceState, calendar: Calendar
    ) -> Int {
        max(0, config[category].passesPerWeek - used(category, inWeekOf: date, state: state, calendar: calendar))
    }

    /// The first moment a pass booked now could start.
    public static func earliestStart(_ category: ViceCategory, config: ViceConfig, now: Date) -> Date {
        now.addingTimeInterval(TimeInterval(config[category].leadMinutes * 60))
    }

    /// The last moment one could start: the end of tomorrow. Booking is for
    /// the day ahead, not for a date picked weeks out.
    public static func latestStart(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 2, to: today) ?? today.addingTimeInterval(2 * 86400)
    }

    /// Books a pass ahead. Booking is what uses the pass.
    public static func book(
        _ category: ViceCategory, start: Date, minutes: Int, now: Date,
        config: ViceConfig, state: inout ViceState, calendar: Calendar
    ) -> Result<Pass, PassError> {
        guard config.isOn(category) else { return .failure(.categoryOff) }
        let rules = config[category]
        guard minutes >= 1, minutes <= rules.maxBookedMinutes else {
            return .failure(.badLength(max: rules.maxBookedMinutes))
        }
        let earliest = earliestStart(category, config: config, now: now)
        guard start >= earliest else { return .failure(.tooSoon(earliest: earliest)) }
        let latest = latestStart(now: now, calendar: calendar)
        guard start < latest else { return .failure(.tooFar(latest: latest)) }
        guard remaining(category, inWeekOf: start, config: config, state: state, calendar: calendar) > 0 else {
            return .failure(.noneLeft)
        }
        let end = start.addingTimeInterval(TimeInterval(minutes * 60))
        let sameCategory = state.passes.filter { $0.category == category }
        if sameCategory.contains(where: { $0.source == .booked && calendar.isDate($0.start, inSameDayAs: start) }) {
            return .failure(.oneADay)
        }
        if sameCategory.contains(where: { $0.start < end && start < $0.end }) {
            return .failure(.overlaps)
        }
        let pass = Pass(category: category, start: start, end: end, source: .booked, createdAt: now)
        state.passes.append(pass)
        state.passes.sort { $0.start < $1.start }
        return .success(pass)
    }

    /// Cancelling before the start gives the pass back.
    public static func cancel(_ id: String, now: Date, state: inout ViceState) -> Result<Pass, PassError> {
        guard let index = state.passes.firstIndex(where: { $0.id == id }) else { return .failure(.unknownPass) }
        let pass = state.passes[index]
        guard pass.isUpcoming(at: now) else { return .failure(.alreadyStarted) }
        state.passes.remove(at: index)
        return .success(pass)
    }

    /// Whether a friend can be asked now. Asking uses nothing: the pass is
    /// used only when the friend says yes.
    public static func canRequest(
        _ category: ViceCategory, minutes: Int, now: Date,
        config: ViceConfig, state: ViceState, calendar: Calendar
    ) -> PassError? {
        guard config.isOn(category) else { return .categoryOff }
        let rules = config[category]
        guard rules.friendUnlock else { return .friendUnlockOff }
        guard minutes >= 1, minutes <= rules.maxFriendMinutes else { return .badLength(max: rules.maxFriendMinutes) }
        if let waiting = state.request, !waiting.isExpired(now: now) { return .requestPending }
        guard remaining(category, inWeekOf: now, config: config, state: state, calendar: calendar) > 0 else {
            return .noneLeft
        }
        return nil
    }

    /// The friend said yes. The unlock starts now and uses a pass. It is not
    /// held to one a day: the friend is the check.
    public static func grant(
        _ request: FriendRequest, now: Date, config: ViceConfig, state: inout ViceState, calendar: Calendar
    ) -> Result<Pass, PassError> {
        guard let category = ViceCategory(rawValue: request.category), config.isOn(category) else {
            return .failure(.categoryOff)
        }
        let rules = config[category]
        guard rules.friendUnlock else { return .failure(.friendUnlockOff) }
        guard request.minutes >= 1, request.minutes <= rules.maxFriendMinutes else {
            return .failure(.badLength(max: rules.maxFriendMinutes))
        }
        guard remaining(category, inWeekOf: now, config: config, state: state, calendar: calendar) > 0 else {
            return .failure(.noneLeft)
        }
        let pass = Pass(
            category: category, start: now, end: now.addingTimeInterval(TimeInterval(request.minutes * 60)),
            source: .friend, friendName: request.friendName, createdAt: now)
        state.passes.append(pass)
        state.passes.sort { $0.start < $1.start }
        return .success(pass)
    }

    /// Passes old enough that no week's count needs them any more.
    public static func prune(_ state: inout ViceState, now: Date, calendar: Calendar) {
        let cutoff = week(of: now, calendar: calendar).start
        state.passes.removeAll { $0.end < cutoff && $0.start < cutoff }
    }
}

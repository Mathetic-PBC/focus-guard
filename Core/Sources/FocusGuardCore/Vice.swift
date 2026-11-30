import Foundation

/// The kinds of thing that limits apply to. There are four and no others:
/// these are rules for what pulls a person away, not for everything they do.
public enum ViceCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case social
    case entertainment
    case games
    case adult

    public var id: String { rawValue }

    /// The three that are leisure. A search or Reddit page can be put in one
    /// of them by the model; Adult has a question of its own.
    public static let leisure: [ViceCategory] = [.social, .entertainment, .games]

    public var title: String {
        switch self {
        case .social: return "Social"
        case .entertainment: return "Entertainment"
        case .games: return "Games"
        case .adult: return "Adult"
        }
    }
}

/// A stretch of every day, in minutes after local midnight. One whose end is
/// at or before its start runs past midnight: 22:00 to 8:00 is ten hours.
public struct DayWindow: Codable, Hashable, Sendable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    /// A window with no length is not a window. "All day" is a limit of zero.
    public var isValid: Bool {
        (0..<1440).contains(start) && (0..<1440).contains(end) && start != end
    }

    public var minutes: Int {
        guard isValid else { return 0 }
        return end > start ? end - start : 1440 - start + end
    }

    /// The start is inside, the end is not.
    public func contains(minute: Int) -> Bool {
        guard isValid else { return false }
        return end > start ? (start..<end).contains(minute) : (minute >= start || minute < end)
    }

    /// "10 pm–8 am"
    public var text: String { "\(Self.clock(start))–\(Self.clock(end))" }

    public static func clock(_ minute: Int) -> String {
        let hour = (minute / 60) % 24
        let rest = minute % 60
        let suffix = hour < 12 ? "am" : "pm"
        let shown = hour % 12 == 0 ? 12 : hour % 12
        return rest == 0 ? "\(shown) \(suffix)" : "\(shown):\(rest < 10 ? "0" : "")\(rest) \(suffix)"
    }

    public static func minute(of date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}

/// A named set of sites and apps that is limited as one thing: "Netflix",
/// "X feed". It belongs to a category, or stands alone with rules of its own.
public struct ViceItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var category: ViceCategory?
    /// Same form as a profile's site list: a host, or a host and a path.
    public var sites: [String]
    public var apps: [AppRef]
    /// Minutes a day. Nil is no limit of its own. Zero is always blocked.
    public var limitMinutes: Int?
    /// Times of day it can't be opened at all.
    public var cliffs: [DayWindow]

    public init(
        id: String = UUID().uuidString,
        name: String,
        category: ViceCategory? = nil,
        sites: [String] = [],
        apps: [AppRef] = [],
        limitMinutes: Int? = nil,
        cliffs: [DayWindow] = []
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.sites = sites
        self.apps = apps
        self.limitMinutes = limitMinutes
        self.cliffs = cliffs
    }

    public var sitePolicy: SitePolicy { SitePolicy(mode: .block, entries: sites) }

    /// True when the item restricts anything by itself, outside a category.
    public var hasOwnRules: Bool { limitMinutes != nil || !cliffs.isEmpty }
}

public struct CategoryRules: Codable, Equatable, Sendable {
    /// Minutes a day across everything in the category. Nil is no limit.
    /// Zero is blocked unless a pass is active.
    public var limitMinutes: Int?
    public var cliffs: [DayWindow]
    public var passesPerWeek: Int
    /// How far ahead a pass has to be booked.
    public var leadMinutes: Int
    /// The longest pass that can be booked ahead.
    public var maxBookedMinutes: Int
    /// The longest unlock a friend can be asked for.
    public var maxFriendMinutes: Int
    public var friendUnlock: Bool

    public init(
        limitMinutes: Int? = nil,
        cliffs: [DayWindow] = [],
        passesPerWeek: Int = 0,
        leadMinutes: Int = CategoryRules.defaultLead,
        maxBookedMinutes: Int = CategoryRules.defaultBooked,
        maxFriendMinutes: Int = CategoryRules.defaultFriend,
        friendUnlock: Bool = true
    ) {
        self.limitMinutes = limitMinutes
        self.cliffs = cliffs
        self.passesPerWeek = passesPerWeek
        self.leadMinutes = leadMinutes
        self.maxBookedMinutes = maxBookedMinutes
        self.maxFriendMinutes = maxFriendMinutes
        self.friendUnlock = friendUnlock
    }

    public static let defaultLead = 8 * 60
    public static let defaultBooked = 60
    public static let defaultFriend = 3 * 60
    /// The lengths offered when a friend is asked, before any other is typed.
    public static let friendChoices = [15, 60, 180]
}

/// Everything that is set about limits, passes and friends. Nothing in a
/// fresh one restricts anything: the repository ships no rules.
public struct ViceConfig: Codable, Equatable, Sendable {
    public var social: CategoryRules
    public var entertainment: CategoryRules
    public var games: CategoryRules
    public var adult: CategoryRules
    /// The Adult category does nothing until it is switched on. Once on, its
    /// limit is zero and stays zero: only a pass opens it.
    public var adultOn: Bool
    public var items: [ViceItem]
    public var friends: [Friend]
    /// The person's own numbers and addresses. None of them can be a friend,
    /// or a request could be approved by the one who sent it.
    public var ownHandles: [String]
    /// The name a friend sees in a request: "Hudson wants…".
    public var personName: String
    public var classifier: ClassifierSettings

    public init(
        social: CategoryRules = CategoryRules(),
        entertainment: CategoryRules = CategoryRules(),
        games: CategoryRules = CategoryRules(),
        adult: CategoryRules = CategoryRules(limitMinutes: 0),
        adultOn: Bool = false,
        items: [ViceItem] = [],
        friends: [Friend] = [],
        ownHandles: [String] = [],
        personName: String = "",
        classifier: ClassifierSettings = ClassifierSettings()
    ) {
        self.social = social
        self.entertainment = entertainment
        self.games = games
        self.adult = adult
        self.adultOn = adultOn
        self.items = items
        self.friends = friends
        self.ownHandles = ownHandles
        self.personName = personName
        self.classifier = classifier
        self.adult.limitMinutes = 0
    }

    public subscript(category: ViceCategory) -> CategoryRules {
        get {
            switch category {
            case .social: return social
            case .entertainment: return entertainment
            case .games: return games
            case .adult:
                var rules = adult
                rules.limitMinutes = 0
                return rules
            }
        }
        set {
            switch category {
            case .social: social = newValue
            case .entertainment: entertainment = newValue
            case .games: games = newValue
            case .adult:
                adult = newValue
                adult.limitMinutes = 0
            }
        }
    }

    public func item(_ id: String) -> ViceItem? { items.first { $0.id == id } }

    public func items(in category: ViceCategory) -> [ViceItem] { items.filter { $0.category == category } }

    /// A category is in play once something could be blocked by it.
    public func isOn(_ category: ViceCategory) -> Bool {
        category == .adult ? adultOn : true
    }

    /// True when any tab has to be read: to count time, to block, or to
    /// judge. A leisure category with a limit or a blocked time needs
    /// searches judged even when nothing is on its list.
    public var watchesSites: Bool {
        if adultOn || items.contains(where: { !$0.sites.isEmpty }) { return true }
        guard classifier.judgesLeisure else { return false }
        return ViceCategory.leisure.contains { self[$0].limitMinutes != nil || !self[$0].cliffs.isEmpty }
    }

    // Written by hand so that a file saved by an older build, with a field
    // missing, still loads instead of resetting every rule to nothing.
    private enum CodingKeys: String, CodingKey {
        case social, entertainment, games, adult, adultOn, items, friends, ownHandles, personName, classifier
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            social: try box.decodeIfPresent(CategoryRules.self, forKey: .social) ?? CategoryRules(),
            entertainment: try box.decodeIfPresent(CategoryRules.self, forKey: .entertainment) ?? CategoryRules(),
            games: try box.decodeIfPresent(CategoryRules.self, forKey: .games) ?? CategoryRules(),
            adult: try box.decodeIfPresent(CategoryRules.self, forKey: .adult) ?? CategoryRules(limitMinutes: 0),
            adultOn: try box.decodeIfPresent(Bool.self, forKey: .adultOn) ?? false,
            items: try box.decodeIfPresent([ViceItem].self, forKey: .items) ?? [],
            friends: try box.decodeIfPresent([Friend].self, forKey: .friends) ?? [],
            ownHandles: try box.decodeIfPresent([String].self, forKey: .ownHandles) ?? [],
            personName: try box.decodeIfPresent(String.self, forKey: .personName) ?? "",
            classifier: try box.decodeIfPresent(ClassifierSettings.self, forKey: .classifier) ?? ClassifierSettings())
    }
}

/// An unlock of one category for a stretch of time. A pass lifts the
/// category's limits and cliffs, and for Adult the classifier. It never lifts
/// the rules of a Focus session.
public struct Pass: Codable, Equatable, Identifiable, Sendable {
    public enum Source: String, Codable, Sendable {
        case booked
        case friend
    }

    public var id: String
    public var category: ViceCategory
    public var start: Date
    public var end: Date
    public var source: Source
    public var friendName: String?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        category: ViceCategory,
        start: Date,
        end: Date,
        source: Source,
        friendName: String? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.category = category
        self.start = start
        self.end = end
        self.source = source
        self.friendName = friendName
        self.createdAt = createdAt
    }

    public func isActive(at now: Date) -> Bool { start <= now && now < end }
    public func isUpcoming(at now: Date) -> Bool { now < start }
}

/// What changes from minute to minute: time used today, passes, changes that
/// are waiting, and a request a friend has yet to answer.
public struct ViceState: Codable, Equatable, Sendable {
    /// The local day `usage` belongs to, as "2026-11-28".
    public var day: String
    /// Seconds used today, by item.
    public var usage: [String: Int]
    public var passes: [Pass]
    public var pending: [PendingEdit]
    public var request: FriendRequest?

    public init(
        day: String = "",
        usage: [String: Int] = [:],
        passes: [Pass] = [],
        pending: [PendingEdit] = [],
        request: FriendRequest? = nil
    ) {
        self.day = day
        self.usage = usage
        self.passes = passes
        self.pending = pending
        self.request = request
    }

    private enum CodingKeys: String, CodingKey {
        case day, usage, passes, pending, request
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            day: try box.decodeIfPresent(String.self, forKey: .day) ?? "",
            usage: try box.decodeIfPresent([String: Int].self, forKey: .usage) ?? [:],
            passes: try box.decodeIfPresent([Pass].self, forKey: .passes) ?? [],
            pending: try box.decodeIfPresent([PendingEdit].self, forKey: .pending) ?? [],
            request: try box.decodeIfPresent(FriendRequest.self, forKey: .request))
    }
}

extension Verdict {
    /// The category a "block" was for.
    public var category: ViceCategory? { kind.flatMap(ViceCategory.init(rawValue:)) }
}

public enum ViceStore {
    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    public static func save<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}

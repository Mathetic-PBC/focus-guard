import Foundation

/// Why something is blocked, in the words the block page shows.
public struct ViceBlock: Equatable, Sendable {
    public enum Cause: String, Sendable {
        /// A time of day it can't be opened.
        case cliff
        case itemLimit
        case categoryLimit
        /// A limit of zero: only a pass opens it.
        case needsPass
        /// A host on the bundled list of adult sites.
        case adultList
        /// The local model judged the page.
        case classifier
        /// The local model is not answering, so what it would judge is closed.
        case modelDown
    }

    public var cause: Cause
    /// The item or category the rule belongs to: "X feed", "Entertainment".
    public var title: String
    /// One line: "X feed: 15 of 15 min used today".
    public var reason: String
    public var category: ViceCategory?

    public init(cause: Cause, title: String, reason: String, category: ViceCategory?) {
        self.cause = cause
        self.title = title
        self.reason = reason
        self.category = category
    }
}

/// What the limits come to at one moment. Built from the settings, the time
/// used today and the clock, and asked about one page or one app at a time.
public struct ViceSnapshot: Equatable, Sendable {
    public struct Tracked: Equatable, Sendable {
        public let itemID: String
        public let category: ViceCategory?
        public let policy: SitePolicy
        public let apps: Set<String>
        /// Nil while the item can be opened.
        public let block: ViceBlock?
    }

    public let tracked: [Tracked]
    /// Categories a pass has open right now.
    public let unlocked: Set<ViceCategory>
    /// True while the Adult category is on and no pass has it open. The
    /// bundled list and the classifier apply for exactly this long.
    public let adultLocked: Bool
    /// What a page blocked by the bundled list is told.
    public let adultBlock: ViceBlock?
    /// True when tabs have to be read at all.
    public let watchesSites: Bool
    /// Social, Entertainment and Games, each with why it is closed right
    /// now: a blocked time, a limit of zero with no pass, a limit used up.
    /// A search or Reddit page that the model puts in one of these is
    /// blocked for that reason. A category that is open is not in here, and
    /// nothing is while the owner has that judging switched off.
    public let leisureClosed: [ViceCategory: ViceBlock]

    public var blocksAnything: Bool {
        adultLocked || !leisureClosed.isEmpty || tracked.contains { $0.block != nil }
    }

    /// Which questions the model has to be put about a search or Reddit page.
    public var judgedTopics: Set<JudgeTopic> {
        var topics = Set<JudgeTopic>()
        if adultLocked { topics.insert(.adult) }
        if !leisureClosed.isEmpty { topics.insert(.leisure) }
        return topics
    }

    /// The block a verdict from the model comes to, if any: it has to be a
    /// "block" at the bar, and for a category that is closed at this moment.
    /// The line is the category's own reason, then the model's.
    public func block(for verdict: Verdict, threshold: Int) -> ViceBlock? {
        guard verdict.blocks(threshold: threshold), let category = verdict.category else { return nil }
        let base: ViceBlock?
        if category == .adult { base = adultLocked ? adultBlock : nil } else { base = leisureClosed[category] }
        guard let base else { return nil }
        return ViceBlock(
            cause: .classifier, title: category.title,
            reason: "\(base.reason). The model's reading: \(verdict.reason) (\(verdict.confidence)% sure)",
            category: category)
    }

    /// The rule that blocks a page, if one does. The bundled adult list and
    /// the classifier are asked separately: they are not in here.
    public func block(forAddress address: String) -> ViceBlock? {
        for entry in tracked {
            if let block = entry.block, entry.policy.blocks(address) { return block }
        }
        return nil
    }

    public func block(forApp bundleID: String) -> ViceBlock? {
        for entry in tracked {
            if let block = entry.block, entry.apps.contains(bundleID) { return block }
        }
        return nil
    }

    public var blockedApps: Set<String> {
        var result = Set<String>()
        for entry in tracked where entry.block != nil { result.formUnion(entry.apps) }
        return result
    }

    /// Whole hosts that are blocked right now, which is what can be refused
    /// below the browser. Only hosts the person entered: the bundled list is
    /// far too long to run against every request on the Mac.
    public var networkHosts: [String] {
        var seen = Set<String>()
        var hosts: [String] = []
        for entry in tracked where entry.block != nil {
            for host in entry.policy.networkHosts where seen.insert(host).inserted { hosts.append(host) }
        }
        return hosts
    }

    /// Items whose time is running: the page or app in front belongs to them
    /// and nothing blocks them. Time under a pass is not counted.
    public func counting(address: String?, app: String?) -> [String] {
        tracked.compactMap { entry in
            guard entry.block == nil else { return nil }
            if let category = entry.category, unlocked.contains(category) { return nil }
            if let address, entry.policy.blocks(address) { return entry.itemID }
            if let app, entry.apps.contains(app) { return entry.itemID }
            return nil
        }
    }
}

public enum ViceEngine {
    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let month = parts.month ?? 0
        let day = parts.day ?? 0
        return "\(parts.year ?? 0)-\(month < 10 ? "0" : "")\(month)-\(day < 10 ? "0" : "")\(day)"
    }

    /// The count starts again at local midnight.
    public static func rollDay(_ state: inout ViceState, now: Date, calendar: Calendar) {
        let today = dayKey(now, calendar: calendar)
        guard state.day != today else { return }
        state.day = today
        state.usage = [:]
    }

    public static func used(_ item: ViceItem, state: ViceState) -> Int { state.usage[item.id] ?? 0 }

    /// A category's time is the sum over what is in it.
    public static func used(_ category: ViceCategory, config: ViceConfig, state: ViceState) -> Int {
        config.items(in: category).reduce(0) { $0 + (state.usage[$1.id] ?? 0) }
    }

    public static func unlocked(state: ViceState, now: Date) -> Set<ViceCategory> {
        Set(state.passes.filter { $0.isActive(at: now) }.map(\.category))
    }

    /// The line for a category whose limit is zero.
    public static func needsPassReason(_ category: ViceCategory, rules: CategoryRules) -> String {
        guard rules.passesPerWeek > 0 else { return "\(category.title): blocked" }
        let lead = leadText(rules.leadMinutes)
        return rules.friendUnlock
            ? "\(category.title): needs a pass booked \(lead) ahead, or a friend's YES"
            : "\(category.title): needs a pass booked \(lead) ahead"
    }

    /// "8 h", "30 min", "2 h 30 min"
    public static func leadText(_ minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// Whether a category as a whole is closed right now, and why. What is
    /// on its list plays no part: this is the category's own blocked times
    /// and limit, lifted by a pass. Nil while it is open or switched off.
    public static func categoryBlock(
        _ category: ViceCategory, config: ViceConfig, state: ViceState, now: Date, calendar: Calendar
    ) -> ViceBlock? {
        guard config.isOn(category) else { return nil }
        // A stand-in with no rules of its own gets exactly the category's.
        let probe = ViceItem(id: "", name: category.title, category: category)
        return block(for: probe, config: config, state: state, now: now, calendar: calendar)
    }

    /// Whether one item can be opened now, and if not, why. A pass for the
    /// item's category opens it whatever else applies. An item that stands
    /// alone has no passes.
    public static func block(
        for item: ViceItem, config: ViceConfig, state: ViceState, now: Date, calendar: Calendar
    ) -> ViceBlock? {
        let open = unlocked(state: state, now: now)
        if let category = item.category {
            guard config.isOn(category) else { return ownBlock(for: item, state: state, now: now, calendar: calendar) }
            if open.contains(category) { return nil }
        }
        if let own = ownBlock(for: item, state: state, now: now, calendar: calendar) { return own }
        guard let category = item.category else { return nil }

        let rules = config[category]
        let minute = DayWindow.minute(of: now, calendar: calendar)
        if let cliff = rules.cliffs.first(where: { $0.contains(minute: minute) }) {
            return ViceBlock(
                cause: .cliff, title: category.title,
                reason: "\(category.title): blocked \(cliff.text)", category: category)
        }
        if let limit = rules.limitMinutes {
            if limit == 0 {
                return ViceBlock(
                    cause: .needsPass, title: category.title,
                    reason: needsPassReason(category, rules: rules), category: category)
            }
            if used(category, config: config, state: state) >= limit * 60 {
                return ViceBlock(
                    cause: .categoryLimit, title: category.title,
                    reason: "\(category.title): \(limit) of \(limit) min used today", category: category)
            }
        }
        return nil
    }

    /// The item's own cliffs and limit, before its category is looked at.
    private static func ownBlock(for item: ViceItem, state: ViceState, now: Date, calendar: Calendar) -> ViceBlock? {
        let minute = DayWindow.minute(of: now, calendar: calendar)
        if let cliff = item.cliffs.first(where: { $0.contains(minute: minute) }) {
            return ViceBlock(
                cause: .cliff, title: item.name,
                reason: "\(item.name): blocked \(cliff.text)", category: item.category)
        }
        if let limit = item.limitMinutes {
            if limit == 0 {
                return ViceBlock(
                    cause: .itemLimit, title: item.name, reason: "\(item.name): blocked", category: item.category)
            }
            if used(item, state: state) >= limit * 60 {
                return ViceBlock(
                    cause: .itemLimit, title: item.name,
                    reason: "\(item.name): \(limit) of \(limit) min used today", category: item.category)
            }
        }
        return nil
    }

    public static func snapshot(config: ViceConfig, state: ViceState, now: Date, calendar: Calendar) -> ViceSnapshot {
        let open = unlocked(state: state, now: now)
        let tracked = config.items.map { item in
            ViceSnapshot.Tracked(
                itemID: item.id,
                category: item.category,
                policy: item.sitePolicy,
                apps: Set(item.apps.map(\.bundleID)),
                block: block(for: item, config: config, state: state, now: now, calendar: calendar))
        }
        let adultLocked = config.adultOn && !open.contains(.adult)
        let adultBlock = adultLocked
            ? ViceBlock(
                cause: .adultList, title: ViceCategory.adult.title,
                reason: needsPassReason(.adult, rules: config[.adult]), category: .adult)
            : nil
        var leisureClosed: [ViceCategory: ViceBlock] = [:]
        if config.classifier.judgesLeisure {
            for category in ViceCategory.leisure {
                leisureClosed[category] = categoryBlock(category, config: config, state: state, now: now, calendar: calendar)
            }
        }
        return ViceSnapshot(
            tracked: tracked, unlocked: open, adultLocked: adultLocked, adultBlock: adultBlock,
            watchesSites: config.watchesSites, leisureClosed: leisureClosed)
    }

    /// Adds time to whatever is in front. Called once a second while the
    /// screen is awake and unlocked. Watching has no input, so a lack of
    /// input does not pause it.
    public static func record(
        seconds: Int, address: String?, app: String?, snapshot: ViceSnapshot, state: inout ViceState
    ) {
        for id in snapshot.counting(address: address, app: app) {
            state.usage[id, default: 0] += seconds
        }
    }

    /// Seconds left today before the item is blocked by a limit, its own or
    /// its category's. Nil when no limit applies.
    public static func remaining(_ item: ViceItem, config: ViceConfig, state: ViceState) -> Int? {
        var left: Int?
        if let limit = item.limitMinutes {
            left = max(0, limit * 60 - used(item, state: state))
        }
        if let category = item.category, let limit = config[category].limitMinutes {
            let room = max(0, limit * 60 - used(category, config: config, state: state))
            left = min(left ?? room, room)
        }
        return left
    }
}

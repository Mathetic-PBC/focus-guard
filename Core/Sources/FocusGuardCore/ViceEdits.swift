import Foundation

/// One change to the limits, the passes, the friends list or a profile's lock
/// windows. Every change goes through here so that it can be judged: a change
/// that makes blocking stricter applies at once, one that loosens it waits.
///
/// The waiting is the point. Without it every rule is one settings screen
/// away from the tired person the rules are for.
public enum ViceEdit: Codable, Equatable, Sendable {
    case setCategoryLimit(ViceCategory, Int?)
    case addCategoryCliff(ViceCategory, DayWindow)
    case removeCategoryCliff(ViceCategory, DayWindow)
    case setPassesPerWeek(ViceCategory, Int)
    case setLeadMinutes(ViceCategory, Int)
    case setMaxBookedMinutes(ViceCategory, Int)
    case setMaxFriendMinutes(ViceCategory, Int)
    case setFriendUnlock(ViceCategory, Bool)
    case setAdultOn(Bool)

    case addItem(ViceItem)
    case removeItem(String)
    case renameItem(String, String)
    case setItemLimit(String, Int?)
    case addItemSite(String, String)
    case removeItemSite(String, String)
    case addItemApp(String, AppRef)
    case removeItemApp(String, String)
    case addItemCliff(String, DayWindow)
    case removeItemCliff(String, DayWindow)

    case addFriend(Friend)
    case removeFriend(String)

    case setThreshold(Int)
    case setPolicy(notAllowed: String, allowed: String)
    case setModel(String)
    /// Whether the model also judges searches and Reddit pages for Social,
    /// Entertainment and Games.
    case setJudgesLeisure(Bool)

    case addLockWindow(profileID: String, LockWindow)
    case removeLockWindow(profileID: String, windowID: String)
}

public enum EditDirection: String, Codable, Sendable {
    case tighter
    case looser
    /// Changes nothing about what is blocked: a new name.
    case neutral
}

public struct PendingEdit: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var edit: ViceEdit
    public var submittedAt: Date
    public var effectiveAt: Date
    /// What the change is, in a line: "Entertainment limit: 30 → 60 min".
    public var summary: String

    public init(id: String = UUID().uuidString, edit: ViceEdit, submittedAt: Date, effectiveAt: Date, summary: String) {
        self.id = id
        self.edit = edit
        self.submittedAt = submittedAt
        self.effectiveAt = effectiveAt
        self.summary = summary
    }
}

public struct EditError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

public enum EditOutcome: Equatable, Sendable {
    case applied
    case waiting(PendingEdit)
    /// It was already so.
    case unchanged
}

public enum ViceEdits {
    /// A change that loosens waits this long.
    public static let looseningDelay: TimeInterval = 24 * 3600
    /// A raise in passes a week waits this long, so that it can't be made on
    /// the day the passes ran out.
    public static let passRaiseDelay: TimeInterval = 7 * 24 * 3600

    // MARK: Judging

    /// Nil means no limit, which is the loosest there is.
    private static func compare(limit new: Int?, to old: Int?) -> EditDirection {
        switch (old, new) {
        case (nil, nil): return .neutral
        case (nil, .some): return .tighter
        case (.some, nil): return .looser
        case (.some(let was), .some(let now)): return now < was ? .tighter : now > was ? .looser : .neutral
        }
    }

    private static func compare(_ new: Int, to old: Int, moreIsTighter: Bool) -> EditDirection {
        if new == old { return .neutral }
        return (new > old) == moreIsTighter ? .tighter : .looser
    }

    public static func direction(of edit: ViceEdit, config: ViceConfig, profiles: [Profile]) -> EditDirection {
        switch edit {
        case .setCategoryLimit(let category, let limit):
            return compare(limit: limit, to: config[category].limitMinutes)
        case .addCategoryCliff(let category, let window):
            return config[category].cliffs.contains(window) ? .neutral : .tighter
        case .removeCategoryCliff(let category, let window):
            return config[category].cliffs.contains(window) ? .looser : .neutral
        case .setPassesPerWeek(let category, let count):
            return compare(count, to: config[category].passesPerWeek, moreIsTighter: false)
        case .setLeadMinutes(let category, let minutes):
            return compare(minutes, to: config[category].leadMinutes, moreIsTighter: true)
        case .setMaxBookedMinutes(let category, let minutes):
            return compare(minutes, to: config[category].maxBookedMinutes, moreIsTighter: false)
        case .setMaxFriendMinutes(let category, let minutes):
            return compare(minutes, to: config[category].maxFriendMinutes, moreIsTighter: false)
        case .setFriendUnlock(let category, let on):
            if on == config[category].friendUnlock { return .neutral }
            return on ? .looser : .tighter
        case .setAdultOn(let on):
            if on == config.adultOn { return .neutral }
            return on ? .tighter : .looser

        case .addItem(let item):
            return item.category != nil || item.hasOwnRules ? .tighter : .neutral
        case .removeItem(let id):
            guard let item = config.item(id) else { return .neutral }
            return item.category != nil || item.hasOwnRules ? .looser : .neutral
        case .renameItem:
            return .neutral
        case .setItemLimit(let id, let limit):
            return compare(limit: limit, to: config.item(id)?.limitMinutes)
        case .addItemSite(let id, let site):
            guard let item = config.item(id), !item.sites.contains(site) else { return .neutral }
            return .tighter
        case .removeItemSite(let id, let site):
            guard let item = config.item(id), item.sites.contains(site) else { return .neutral }
            return item.category != nil || item.hasOwnRules ? .looser : .neutral
        case .addItemApp(let id, let app):
            guard let item = config.item(id), !item.apps.contains(app) else { return .neutral }
            return .tighter
        case .removeItemApp(let id, let bundleID):
            guard let item = config.item(id), item.apps.contains(where: { $0.bundleID == bundleID }) else { return .neutral }
            return item.category != nil || item.hasOwnRules ? .looser : .neutral
        case .addItemCliff(let id, let window):
            guard let item = config.item(id), !item.cliffs.contains(window) else { return .neutral }
            return .tighter
        case .removeItemCliff(let id, let window):
            guard let item = config.item(id), item.cliffs.contains(window) else { return .neutral }
            return .looser

        case .addFriend(let friend):
            let number = PhoneNumber.normalize(friend.number) ?? friend.number
            return config.friends.contains(where: { $0.number == number }) ? .neutral : .looser
        case .removeFriend(let id):
            return config.friends.contains(where: { $0.id == id }) ? .tighter : .neutral

        case .setThreshold(let value):
            // A lower bar blocks more.
            return compare(value, to: config.classifier.threshold, moreIsTighter: false)
        case .setPolicy(let notAllowed, let allowed):
            // There is no telling which way new wording leans, so it waits.
            return notAllowed == config.classifier.notAllowed && allowed == config.classifier.allowed ? .neutral : .looser
        case .setModel(let model):
            return model == config.classifier.model ? .neutral : .looser
        case .setJudgesLeisure(let on):
            if on == config.classifier.judgesLeisure { return .neutral }
            return on ? .tighter : .looser

        case .addLockWindow(let profileID, let window):
            guard let profile = profiles.first(where: { $0.id == profileID }),
                  !profile.lockWindows.contains(where: { $0.id == window.id })
            else { return .neutral }
            return .tighter
        case .removeLockWindow(let profileID, let windowID):
            guard let profile = profiles.first(where: { $0.id == profileID }),
                  profile.lockWindows.contains(where: { $0.id == windowID })
            else { return .neutral }
            return .looser
        }
    }

    /// How long a change waits before it applies.
    public static func delay(for edit: ViceEdit, direction: EditDirection) -> TimeInterval {
        guard direction == .looser else { return 0 }
        if case .setPassesPerWeek = edit { return passRaiseDelay }
        return looseningDelay
    }

    // MARK: Refusing

    /// A reason the change can't be made at all, whichever way it leans.
    public static func problem(with edit: ViceEdit, config: ViceConfig, profiles: [Profile]) -> EditError? {
        switch edit {
        case .setCategoryLimit(let category, let limit):
            if category == .adult { return EditError("Adult is always blocked without a pass. Its limit can't be changed.") }
            if let limit, limit < 0 || limit > 1440 { return EditError("A limit is between 0 and 1440 minutes a day.") }
            if let limit,
               let over = config.items(in: category).first(where: { ($0.limitMinutes ?? 0) > limit }) {
                return EditError(
                    "\(over.name) has a limit of \(over.limitMinutes ?? 0) min, which is more than \(limit). Lower it first: a category's limit can't be below the limit of something in it.")
            }
        case .addCategoryCliff(_, let window), .addItemCliff(_, let window):
            if !window.isValid { return EditError("A blocked time needs a start and a different end.") }
        case .setPassesPerWeek(_, let count):
            if count < 0 || count > 50 { return EditError("Passes a week is between 0 and 50.") }
        case .setLeadMinutes(_, let minutes):
            if minutes < 0 || minutes > 7 * 1440 { return EditError("Notice is between 0 minutes and 7 days.") }
        case .setMaxBookedMinutes(_, let minutes), .setMaxFriendMinutes(_, let minutes):
            if minutes < 1 || minutes > 1440 { return EditError("A pass is between 1 minute and 24 hours.") }
        case .addItem(let item):
            if item.name.trimmingCharacters(in: .whitespaces).isEmpty { return EditError("Give it a name.") }
            if config.item(item.id) != nil { return EditError("That item already exists.") }
            if let problem = limitProblem(item.limitMinutes, category: item.category, name: item.name, config: config) {
                return problem
            }
            if item.cliffs.contains(where: { !$0.isValid }) {
                return EditError("A blocked time needs a start and a different end.")
            }
        case .setItemLimit(let id, let limit):
            guard let item = config.item(id) else { return EditError("That item no longer exists.") }
            if let limit, limit < 0 || limit > 1440 { return EditError("A limit is between 0 and 1440 minutes a day.") }
            if let problem = limitProblem(limit, category: item.category, name: item.name, config: config) {
                return problem
            }
        case .renameItem(let id, let name):
            if config.item(id) == nil { return EditError("That item no longer exists.") }
            if name.trimmingCharacters(in: .whitespaces).isEmpty { return EditError("Give it a name.") }
        case .addItemSite(let id, let site):
            if config.item(id) == nil { return EditError("That item no longer exists.") }
            if SiteRule(site) == nil { return EditError("\"\(site)\" isn't a site. Write a host, such as netflix.com, or a host and a path.") }
        case .addFriend(let friend):
            switch FriendBook.validate(
                name: friend.name, number: friend.number, existing: config.friends, own: Set(config.ownHandles)) {
            case .success: break
            case .failure(let error): return EditError(error.message)
            }
        case .setThreshold(let value):
            if value < 50 || value > 100 { return EditError("The bar is between 50 and 100.") }
        case .setPolicy(let notAllowed, let allowed):
            if notAllowed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || allowed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return EditError("Both descriptions need some text.")
            }
        case .setModel(let model):
            if model.trimmingCharacters(in: .whitespaces).isEmpty { return EditError("Name a model.") }
        case .addLockWindow(let profileID, let window):
            if !profiles.contains(where: { $0.id == profileID }) { return EditError("That profile no longer exists.") }
            if window.start == window.end || !(0..<1440).contains(window.start) || !(0..<1440).contains(window.end) {
                return EditError("A lock window needs a start and a different end.")
            }
            if window.lockMinutes < 1 || window.lockMinutes > 1440 {
                return EditError("A lock lasts between 1 minute and 24 hours.")
            }
        default:
            break
        }
        return nil
    }

    /// A category's limit has to be at least the limit of everything in it.
    private static func limitProblem(_ limit: Int?, category: ViceCategory?, name: String, config: ViceConfig) -> EditError? {
        guard let limit, let category, let ceiling = config[category].limitMinutes, limit > ceiling else { return nil }
        return EditError(
            "\(category.title) allows \(ceiling) min a day, so \(name) can't have \(limit). An item's limit can't be more than its category's.")
    }

    // MARK: Applying

    public static func apply(_ edit: ViceEdit, config: inout ViceConfig, profiles: inout [Profile]) {
        func change(_ id: String, _ body: (inout ViceItem) -> Void) {
            guard let index = config.items.firstIndex(where: { $0.id == id }) else { return }
            body(&config.items[index])
        }
        switch edit {
        case .setCategoryLimit(let category, let limit):
            config[category].limitMinutes = limit
        case .addCategoryCliff(let category, let window):
            if !config[category].cliffs.contains(window) { config[category].cliffs.append(window) }
        case .removeCategoryCliff(let category, let window):
            config[category].cliffs.removeAll { $0 == window }
        case .setPassesPerWeek(let category, let count):
            config[category].passesPerWeek = count
        case .setLeadMinutes(let category, let minutes):
            config[category].leadMinutes = minutes
        case .setMaxBookedMinutes(let category, let minutes):
            config[category].maxBookedMinutes = minutes
        case .setMaxFriendMinutes(let category, let minutes):
            config[category].maxFriendMinutes = minutes
        case .setFriendUnlock(let category, let on):
            config[category].friendUnlock = on
        case .setAdultOn(let on):
            config.adultOn = on

        case .addItem(let item):
            if config.item(item.id) == nil { config.items.append(item) }
        case .removeItem(let id):
            config.items.removeAll { $0.id == id }
        case .renameItem(let id, let name):
            change(id) { $0.name = name }
        case .setItemLimit(let id, let limit):
            change(id) { $0.limitMinutes = limit }
        case .addItemSite(let id, let site):
            guard let text = SiteRule(site)?.text else { return }
            change(id) { if !$0.sites.contains(text) { $0.sites.append(text) } }
        case .removeItemSite(let id, let site):
            change(id) { $0.sites.removeAll { $0 == site } }
        case .addItemApp(let id, let app):
            change(id) { if !$0.apps.contains(app) { $0.apps.append(app) } }
        case .removeItemApp(let id, let bundleID):
            change(id) { $0.apps.removeAll { $0.bundleID == bundleID } }
        case .addItemCliff(let id, let window):
            change(id) { if !$0.cliffs.contains(window) { $0.cliffs.append(window) } }
        case .removeItemCliff(let id, let window):
            change(id) { $0.cliffs.removeAll { $0 == window } }

        case .addFriend(let friend):
            // Stored in one form, so the same number typed two ways is one friend.
            var friend = friend
            friend.number = PhoneNumber.normalize(friend.number) ?? friend.number
            if !config.friends.contains(where: { $0.number == friend.number }) { config.friends.append(friend) }
        case .removeFriend(let id):
            config.friends.removeAll { $0.id == id }

        case .setThreshold(let value):
            config.classifier.threshold = value
        case .setPolicy(let notAllowed, let allowed):
            config.classifier.notAllowed = notAllowed
            config.classifier.allowed = allowed
        case .setModel(let model):
            config.classifier.model = model
        case .setJudgesLeisure(let on):
            config.classifier.judgesLeisure = on

        case .addLockWindow(let profileID, let window):
            guard let index = profiles.firstIndex(where: { $0.id == profileID }),
                  !profiles[index].lockWindows.contains(where: { $0.id == window.id })
            else { return }
            profiles[index].lockWindows.append(window)
        case .removeLockWindow(let profileID, let windowID):
            guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
            profiles[index].lockWindows.removeAll { $0.id == windowID }
        }
    }

    // MARK: Slots

    /// Two changes to the same setting share a slot. A new one replaces any
    /// that is waiting there, so a change of mind doesn't leave the earlier
    /// wish to arrive later.
    public static func slot(of edit: ViceEdit) -> String {
        switch edit {
        case .setCategoryLimit(let category, _): return "limit:\(category.rawValue)"
        case .addCategoryCliff(let category, let window), .removeCategoryCliff(let category, let window):
            return "cliff:\(category.rawValue):\(window.start)-\(window.end)"
        case .setPassesPerWeek(let category, _): return "passes:\(category.rawValue)"
        case .setLeadMinutes(let category, _): return "lead:\(category.rawValue)"
        case .setMaxBookedMinutes(let category, _): return "booked:\(category.rawValue)"
        case .setMaxFriendMinutes(let category, _): return "friendmax:\(category.rawValue)"
        case .setFriendUnlock(let category, _): return "friendunlock:\(category.rawValue)"
        case .setAdultOn: return "adult"
        case .addItem(let item): return "item:\(item.id)"
        case .removeItem(let id): return "item:\(id)"
        case .renameItem(let id, _): return "name:\(id)"
        case .setItemLimit(let id, _): return "itemlimit:\(id)"
        case .addItemSite(let id, let site), .removeItemSite(let id, let site): return "site:\(id):\(site)"
        case .addItemApp(let id, let app): return "app:\(id):\(app.bundleID)"
        case .removeItemApp(let id, let bundleID): return "app:\(id):\(bundleID)"
        case .addItemCliff(let id, let window), .removeItemCliff(let id, let window):
            return "itemcliff:\(id):\(window.start)-\(window.end)"
        case .addFriend(let friend): return "friend:\(friend.id)"
        case .removeFriend(let id): return "friend:\(id)"
        case .setThreshold: return "threshold"
        case .setPolicy: return "policy"
        case .setModel: return "model"
        case .setJudgesLeisure: return "judgesleisure"
        case .addLockWindow(let profileID, let window): return "lock:\(profileID):\(window.id)"
        case .removeLockWindow(let profileID, let windowID): return "lock:\(profileID):\(windowID)"
        }
    }

    // MARK: Describing

    private static func limitText(_ limit: Int?) -> String {
        guard let limit else { return "no limit" }
        return limit == 0 ? "blocked" : "\(limit) min"
    }

    public static func summary(of edit: ViceEdit, config: ViceConfig, profiles: [Profile]) -> String {
        func name(_ id: String) -> String { config.item(id)?.name ?? "Item" }
        func profile(_ id: String) -> String { profiles.first { $0.id == id }?.name ?? "Profile" }
        switch edit {
        case .setCategoryLimit(let category, let limit):
            return "\(category.title) limit: \(limitText(config[category].limitMinutes)) → \(limitText(limit))"
        case .addCategoryCliff(let category, let window):
            return "\(category.title): block \(window.text)"
        case .removeCategoryCliff(let category, let window):
            return "\(category.title): stop blocking \(window.text)"
        case .setPassesPerWeek(let category, let count):
            return "\(category.title) passes a week: \(config[category].passesPerWeek) → \(count)"
        case .setLeadMinutes(let category, let minutes):
            return "\(category.title) notice: \(ViceEngine.leadText(config[category].leadMinutes)) → \(ViceEngine.leadText(minutes))"
        case .setMaxBookedMinutes(let category, let minutes):
            return "\(category.title) longest booked pass: \(config[category].maxBookedMinutes) → \(minutes) min"
        case .setMaxFriendMinutes(let category, let minutes):
            return "\(category.title) longest friend unlock: \(config[category].maxFriendMinutes) → \(minutes) min"
        case .setFriendUnlock(let category, let on):
            return "\(category.title): friend unlock \(on ? "on" : "off")"
        case .setAdultOn(let on):
            return "Adult category \(on ? "on" : "off")"
        case .addItem(let item):
            return "Add \(item.name)"
        case .removeItem(let id):
            return "Remove \(name(id))"
        case .renameItem(let id, let new):
            return "Rename \(name(id)) to \(new)"
        case .setItemLimit(let id, let limit):
            return "\(name(id)) limit: \(limitText(config.item(id)?.limitMinutes)) → \(limitText(limit))"
        case .addItemSite(let id, let site):
            return "\(name(id)): add \(site)"
        case .removeItemSite(let id, let site):
            return "\(name(id)): remove \(site)"
        case .addItemApp(let id, let app):
            return "\(name(id)): add \(app.name)"
        case .removeItemApp(let id, let bundleID):
            let app = config.item(id)?.apps.first { $0.bundleID == bundleID }?.name ?? bundleID
            return "\(name(id)): remove \(app)"
        case .addItemCliff(let id, let window):
            return "\(name(id)): block \(window.text)"
        case .removeItemCliff(let id, let window):
            return "\(name(id)): stop blocking \(window.text)"
        case .addFriend(let friend):
            return "Add \(friend.name) as a friend who can unlock"
        case .removeFriend(let id):
            return "Remove \(config.friends.first { $0.id == id }?.name ?? "friend")"
        case .setThreshold(let value):
            return "Classifier bar: \(config.classifier.threshold) → \(value)"
        case .setPolicy:
            return "New wording for what the classifier allows"
        case .setModel(let model):
            return "Classifier model: \(config.classifier.model) → \(model)"
        case .setJudgesLeisure(let on):
            return "Judging searches for Social, Entertainment and Games: \(on ? "on" : "off")"
        case .addLockWindow(let profileID, let window):
            return "\(profile(profileID)): lock \(DayWindow(start: window.start, end: window.end).text) for \(DurationText.spoken(minutes: window.lockMinutes))"
        case .removeLockWindow(let profileID, let windowID):
            let window = profiles.first { $0.id == profileID }?.lockWindows.first { $0.id == windowID }
            let text = window.map { DayWindow(start: $0.start, end: $0.end).text } ?? "window"
            return "\(profile(profileID)): remove the \(text) lock"
        }
    }

    // MARK: The ledger

    /// Takes a change. A stricter one is made now. A looser one is written
    /// down with the time it will apply, and nothing else happens yet.
    public static func submit(
        _ edit: ViceEdit, now: Date,
        config: inout ViceConfig, profiles: inout [Profile], state: inout ViceState
    ) -> Result<EditOutcome, EditError> {
        if let problem = problem(with: edit, config: config, profiles: profiles) { return .failure(problem) }
        let direction = direction(of: edit, config: config, profiles: profiles)
        let slot = slot(of: edit)

        // Setting something to what it already is changes nothing, except
        // that it calls off a change that was waiting to alter it.
        var trialConfig = config
        var trialProfiles = profiles
        apply(edit, config: &trialConfig, profiles: &trialProfiles)
        if trialConfig == config, trialProfiles == profiles {
            let waiting = state.pending.contains { self.slot(of: $0.edit) == slot }
            state.pending.removeAll { self.slot(of: $0.edit) == slot }
            return .success(waiting ? .applied : .unchanged)
        }

        state.pending.removeAll { self.slot(of: $0.edit) == slot }
        let wait = delay(for: edit, direction: direction)
        if wait == 0 {
            apply(edit, config: &config, profiles: &profiles)
            return .success(.applied)
        }
        let pending = PendingEdit(
            edit: edit, submittedAt: now, effectiveAt: now.addingTimeInterval(wait),
            summary: summary(of: edit, config: config, profiles: profiles))
        state.pending.append(pending)
        state.pending.sort { $0.effectiveAt < $1.effectiveAt }
        return .success(.waiting(pending))
    }

    /// Makes the changes whose wait is over, oldest first. One that no longer
    /// makes sense by then, such as a limit above its category's, is dropped.
    @discardableResult
    public static func settle(
        now: Date, config: inout ViceConfig, profiles: inout [Profile], state: inout ViceState
    ) -> [PendingEdit] {
        let due = state.pending.filter { $0.effectiveAt <= now }
        guard !due.isEmpty else { return [] }
        state.pending.removeAll { $0.effectiveAt <= now }
        var made: [PendingEdit] = []
        for pending in due.sorted(by: { $0.effectiveAt < $1.effectiveAt }) {
            guard problem(with: pending.edit, config: config, profiles: profiles) == nil else { continue }
            apply(pending.edit, config: &config, profiles: &profiles)
            made.append(pending)
        }
        return made
    }

    /// A change that is waiting can be called off at any time: that only
    /// ever leaves things stricter.
    @discardableResult
    public static func cancel(_ id: String, state: inout ViceState) -> Bool {
        let before = state.pending.count
        state.pending.removeAll { $0.id == id }
        return state.pending.count != before
    }
}

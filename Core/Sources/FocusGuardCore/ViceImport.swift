import Foundation

/// A list of sites and apps proposed from outside the app, by the setup page
/// or by any other link, read but not yet acted on.
///
/// The form, sent base64url-encoded as `focusguard://import?d=…`:
///
///     {"v":1,
///      "categories":{"social":{"sites":["instagram.com"],
///                              "apps":[{"bundleID":"com.hnc.Discord","name":"Discord"}],
///                              "limitMinutes":30},
///                    "entertainment":{…},"games":{…},"adult":{…}},
///      "other":[{"name":"X feed","sites":["x.com/home"],"limitMinutes":15}]}
///
/// Every field may be left out. A missing `v` is read as 1. A limit of null
/// is read as no change, so a list can't take a limit away.
public struct ViceProposal: Equatable, Sendable {
    public struct Group: Equatable, Sendable {
        public var sites: [String]
        public var apps: [AppRef]
        public var limitMinutes: Int?

        public init(sites: [String] = [], apps: [AppRef] = [], limitMinutes: Int? = nil) {
            self.sites = sites
            self.apps = apps
            self.limitMinutes = limitMinutes
        }
    }

    /// An item of its own under Other, with its own limit.
    public struct Standalone: Equatable, Sendable {
        public var name: String
        public var sites: [String]
        public var apps: [AppRef]
        public var limitMinutes: Int?

        public init(name: String, sites: [String] = [], apps: [AppRef] = [], limitMinutes: Int? = nil) {
            self.name = name
            self.sites = sites
            self.apps = apps
            self.limitMinutes = limitMinutes
        }
    }

    public var groups: [ViceCategory: Group]
    public var other: [Standalone]
    /// Keys under "categories" that name no category, as sent.
    public var unknownCategories: [String]

    public init(groups: [ViceCategory: Group] = [:], other: [Standalone] = [], unknownCategories: [String] = []) {
        self.groups = groups
        self.other = other
        self.unknownCategories = unknownCategories
    }

    /// Sites, apps and standalone items, counted against the cap.
    public var entryCount: Int {
        groups.values.reduce(0) { $0 + $1.sites.count + $1.apps.count + ($1.limitMinutes == nil ? 0 : 1) }
            + other.reduce(0) { $0 + 1 + $1.sites.count + $1.apps.count }
            + unknownCategories.count
    }
}

public enum ImportError: Error, Equatable, Sendable {
    case empty
    case tooLarge
    case notEncoded
    case malformed
    case version(Int)
    case tooMany(Int)

    public var message: String {
        switch self {
        case .empty:
            return "The link carries no list."
        case .tooLarge:
            return "The list is larger than \(ViceImport.maxBytes / 1024) KB, which is more than a setup page sends."
        case .notEncoded:
            return "The list in the link isn't encoded the way the setup page encodes it."
        case .malformed:
            return "The list in the link couldn't be read."
        case .version(let version):
            return "The list is in format \(version), which this version of Focus Guard doesn't read."
        case .tooMany(let count):
            return "The list has \(count) entries. At most \(ViceImport.maxEntries) are taken at once."
        }
    }
}

/// What adding a proposal would change, worked out against the settings in
/// force. Each change in `edits` is one the person could have made in the
/// settings window, and is judged the same way when it is made.
public struct ImportPlan: Equatable, Sendable {
    /// Something in the proposal that won't be added, and why.
    public struct Rejected: Equatable, Hashable, Sendable {
        public let text: String
        public let reason: String

        public init(_ text: String, _ reason: String) {
            self.text = text
            self.reason = reason
        }
    }

    public struct LimitChange: Equatable, Sendable {
        public let from: Int?
        public let to: Int
        public let direction: EditDirection
    }

    /// One category's share of the proposal.
    public struct Part: Equatable, Sendable, Identifiable {
        public let category: ViceCategory
        public var newSites: [String] = []
        public var newApps: [AppRef] = []
        /// Already in an item in this category.
        public var presentSites: [String] = []
        public var presentApps: [AppRef] = []
        public var rejected: [Rejected] = []
        public var limit: LimitChange?

        public var id: String { category.rawValue }

        public init(category: ViceCategory) { self.category = category }
    }

    /// One change to make, with which way it leans and so whether it waits.
    public struct Planned: Equatable, Sendable {
        public let edit: ViceEdit
        public let direction: EditDirection
        /// Zero for a change that applies at once.
        public let delay: TimeInterval
        public let summary: String

        public var waits: Bool { delay > 0 }
    }

    public var parts: [Part] = []
    /// Items for Other that will be made.
    public var newOther: [ViceItem] = []
    /// Names of Other items that already exist.
    public var presentOther: [String] = []
    public var rejectedOther: [Rejected] = []
    /// Keys under "categories" that are not categories.
    public var unknownCategories: [String] = []
    /// In the order they are to be made: additions first, then limits.
    public var edits: [Planned] = []

    public init() {}

    public var hasChanges: Bool { !edits.isEmpty }
    public var waitingCount: Int { edits.filter(\.waits).count }
    public var newSiteCount: Int { parts.reduce(0) { $0 + $1.newSites.count } }
    public var newAppCount: Int { parts.reduce(0) { $0 + $1.newApps.count } }
    public var rejectedCount: Int {
        parts.reduce(0) { $0 + $1.rejected.count } + rejectedOther.count + unknownCategories.count
    }
}

public enum ViceImport {
    /// The most a proposal may hold, as JSON. The setup page sends a few KB.
    public static let maxBytes = 64 * 1024
    /// Sites, apps, limits and standalone items together.
    public static let maxEntries = 500
    static let maxNameLength = 100
    static let maxSiteLength = 300

    /// Apps a list can't put under a limit: Focus Guard itself, and the two
    /// needed to see files and to change the settings it depends on. A limit
    /// on one of them would quit it, and taking it off again waits a day.
    static let protectedApps: Set<String> = ["com.apple.finder", "com.apple.systempreferences"]

    // MARK: Reading

    /// Reads `focusguard://import?d=<base64url>`. The scheme is the caller's
    /// to check: a debug build answers to a different one.
    public static func decode(link: URL) -> Result<ViceProposal, ImportError> {
        guard let parts = URLComponents(url: link, resolvingAgainstBaseURL: false),
              let encoded = parts.queryItems?.first(where: { $0.name == "d" })?.value
        else { return .failure(.empty) }
        return decode(encoded: encoded)
    }

    public static func decode(encoded: String) -> Result<ViceProposal, ImportError> {
        let text = encoded.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .failure(.empty) }
        // Four characters carry three bytes.
        if text.count > (maxBytes + 2) / 3 * 4 + 4 { return .failure(.tooLarge) }
        guard let data = data(fromBase64URL: text) else { return .failure(.notEncoded) }
        return decode(json: data)
    }

    public static func decode(json data: Data) -> Result<ViceProposal, ImportError> {
        if data.isEmpty { return .failure(.empty) }
        if data.count > maxBytes { return .failure(.tooLarge) }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return .failure(.malformed) }
        let version = wire.v ?? 1
        if version != 1 { return .failure(.version(version)) }

        var proposal = ViceProposal()
        for (key, group) in (wire.categories ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let category = ViceCategory(rawValue: key) else {
                proposal.unknownCategories.append(key)
                continue
            }
            proposal.groups[category] = ViceProposal.Group(
                sites: group.sites ?? [], apps: (group.apps ?? []).map(\.ref), limitMinutes: group.limitMinutes)
        }
        proposal.other = (wire.other ?? []).map {
            ViceProposal.Standalone(
                name: $0.name ?? "", sites: $0.sites ?? [], apps: ($0.apps ?? []).map(\.ref), limitMinutes: $0.limitMinutes)
        }
        let count = proposal.entryCount
        if count > maxEntries { return .failure(.tooMany(count)) }
        return .success(proposal)
    }

    /// Base64url with or without padding. Plain base64 is taken too.
    public static func data(fromBase64URL text: String) -> Data? {
        var body = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while body.hasSuffix("=") { body.removeLast() }
        let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        guard !body.isEmpty, body.allSatisfy(alphabet.contains), body.count % 4 != 1 else { return nil }
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        return Data(base64Encoded: body)
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Letters, digits, dots, hyphens and underscores, in at least two parts:
    /// "com.hnc.Discord". Underscores are not in Apple's rule, but apps that
    /// ship with macOS use them.
    public static func isBundleID(_ text: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        return !text.isEmpty && text.count <= 255
            && text.unicodeScalars.allSatisfy(allowed.contains)
            && text.contains(".") && !text.hasPrefix(".") && !text.hasSuffix(".") && !text.contains("..")
    }

    // MARK: Planning

    /// The changes that adding `proposal` would make to `config`, and what
    /// it leaves out. Nothing is changed here.
    public static func plan(_ proposal: ViceProposal, config: ViceConfig) -> ImportPlan {
        var plan = ImportPlan()
        var additions: [ImportPlan.Planned] = []
        var limits: [ImportPlan.Planned] = []

        /// The change as it would be judged now, or why it would be refused.
        func planned(_ edit: ViceEdit) -> Result<ImportPlan.Planned, EditError> {
            if let problem = ViceEdits.problem(with: edit, config: config, profiles: []) { return .failure(problem) }
            let direction = ViceEdits.direction(of: edit, config: config, profiles: [])
            return .success(ImportPlan.Planned(
                edit: edit, direction: direction, delay: ViceEdits.delay(for: edit, direction: direction),
                summary: ViceEdits.summary(of: edit, config: config, profiles: [])))
        }

        /// Where something already in Focus Guard is, in words.
        func place(_ item: ViceItem) -> String {
            item.category.map { "under \($0.title)" } ?? "in \(item.name), under Other"
        }

        // What the proposal has claimed so far, so a site listed under two
        // categories is added once, under the first.
        var claimedSites: [String: ViceCategory] = [:]
        var claimedApps: [String: ViceCategory] = [:]

        for category in ViceCategory.allCases {
            guard let group = proposal.groups[category] else { continue }
            var part = ImportPlan.Part(category: category)

            for raw in group.sites {
                let shown = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard shown.count <= maxSiteLength, let text = SiteRule(shown)?.text else {
                    part.rejected.append(.init(
                        shown.isEmpty ? "(blank)" : String(shown.prefix(80)),
                        "Not a site. A site is a host, such as netflix.com, or a host and a path."))
                    continue
                }
                if let first = claimedSites[text] {
                    if first != category {
                        part.rejected.append(.init(text, "Also listed under \(first.title), where it is added."))
                    }
                    continue
                }
                claimedSites[text] = category
                if let owner = config.items.first(where: { $0.sites.contains { SiteRule($0)?.text == text } }) {
                    if owner.category == category {
                        part.presentSites.append(text)
                    } else {
                        part.rejected.append(.init(text, "Already in Focus Guard \(place(owner)). A site is counted in one place."))
                    }
                    continue
                }
                switch planned(.addItem(ViceItem(name: text, category: category, sites: [text]))) {
                case .success(let step):
                    part.newSites.append(text)
                    additions.append(step)
                case .failure(let error):
                    part.rejected.append(.init(text, error.message))
                }
            }

            for app in group.apps {
                let bundleID = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let shown = name.isEmpty ? bundleID : name
                if let reason = appProblem(bundleID: bundleID, name: name) {
                    part.rejected.append(.init(shown.isEmpty ? "(blank)" : String(shown.prefix(80)), reason))
                    continue
                }
                let key = bundleID.lowercased()
                if let first = claimedApps[key] {
                    if first != category {
                        part.rejected.append(.init(shown, "Also listed under \(first.title), where it is added."))
                    }
                    continue
                }
                claimedApps[key] = category
                let ref = AppRef(bundleID: bundleID, name: shown)
                if let owner = config.items.first(where: { $0.apps.contains { $0.bundleID.lowercased() == key } }) {
                    if owner.category == category {
                        part.presentApps.append(ref)
                    } else {
                        part.rejected.append(.init(shown, "Already in Focus Guard \(place(owner)). An app is counted in one place."))
                    }
                    continue
                }
                switch planned(.addItem(ViceItem(name: shown, category: category, apps: [ref]))) {
                case .success(let step):
                    part.newApps.append(ref)
                    additions.append(step)
                case .failure(let error):
                    part.rejected.append(.init(shown, error.message))
                }
            }

            // Adult's limit is fixed at zero. A list that asks for anything
            // else is told so; one that asks for zero asks for what is.
            if let minutes = group.limitMinutes, category == .adult {
                if minutes != 0 {
                    part.rejected.append(.init(
                        "\(minutes) min a day", "Adult has no daily allowance: it is blocked unless a pass is active."))
                }
            } else if let minutes = group.limitMinutes, minutes != config[category].limitMinutes {
                switch planned(.setCategoryLimit(category, minutes)) {
                case .success(let step):
                    part.limit = .init(from: config[category].limitMinutes, to: minutes, direction: step.direction)
                    limits.append(step)
                case .failure(let error):
                    part.rejected.append(.init("\(minutes) min a day", error.message))
                }
            }

            plan.parts.append(part)
        }

        var claimedNames = Set<String>()
        for entry in proposal.other {
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                plan.rejectedOther.append(.init("(no name)", "An item under Other needs a name."))
                continue
            }
            if name.count > maxNameLength {
                plan.rejectedOther.append(.init(String(name.prefix(40)) + "…", "The name is longer than \(maxNameLength) characters."))
                continue
            }
            let key = name.lowercased()
            if !claimedNames.insert(key).inserted { continue }
            if config.items.contains(where: { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == key }) {
                plan.presentOther.append(name)
                continue
            }
            if let minutes = entry.limitMinutes, !(0...1440).contains(minutes) {
                plan.rejectedOther.append(.init(name, "A limit is between 0 and 1440 minutes a day."))
                continue
            }

            var sites: [String] = []
            for raw in entry.sites {
                let shown = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard shown.count <= maxSiteLength, let text = SiteRule(shown)?.text else {
                    plan.rejectedOther.append(.init(
                        "\(name): \(shown.isEmpty ? "(blank)" : String(shown.prefix(80)))",
                        "Not a site. A site is a host, such as netflix.com, or a host and a path."))
                    continue
                }
                if !sites.contains(text) { sites.append(text) }
            }
            var apps: [AppRef] = []
            for app in entry.apps {
                let bundleID = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                let appName = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if let reason = appProblem(bundleID: bundleID, name: appName) {
                    plan.rejectedOther.append(.init("\(name): \(appName.isEmpty ? bundleID : appName)", reason))
                    continue
                }
                if !apps.contains(where: { $0.bundleID.lowercased() == bundleID.lowercased() }) {
                    apps.append(AppRef(bundleID: bundleID, name: appName.isEmpty ? bundleID : appName))
                }
            }
            if sites.isEmpty, apps.isEmpty {
                plan.rejectedOther.append(.init(name, "It has no site or app in it."))
                continue
            }
            let item = ViceItem(name: name, category: nil, sites: sites, apps: apps, limitMinutes: entry.limitMinutes)
            switch planned(.addItem(item)) {
            case .success(let step):
                plan.newOther.append(item)
                additions.append(step)
            case .failure(let error):
                plan.rejectedOther.append(.init(name, error.message))
            }
        }

        plan.unknownCategories = proposal.unknownCategories
        plan.edits = additions + limits
        return plan
    }

    /// Why an app can't be added from a list, or nil.
    static func appProblem(bundleID: String, name: String) -> String? {
        if bundleID.isEmpty { return "It has no bundle identifier." }
        if !isBundleID(bundleID) { return "\"\(String(bundleID.prefix(80)))\" isn't a bundle identifier." }
        if name.count > maxNameLength { return "The name is longer than \(maxNameLength) characters." }
        let lowered = bundleID.lowercased()
        if lowered.hasPrefix("com.mathetic.focusguard") { return "Focus Guard can't limit itself." }
        if protectedApps.contains(lowered) { return "Finder and System Settings can't be limited." }
        return nil
    }

    // MARK: The wire form

    private struct Wire: Decodable {
        var v: Int?
        var categories: [String: WireGroup]?
        var other: [WireItem]?
    }

    private struct WireGroup: Decodable {
        var sites: [String]?
        var apps: [WireApp]?
        var limitMinutes: Int?
    }

    private struct WireItem: Decodable {
        var name: String?
        var sites: [String]?
        var apps: [WireApp]?
        var limitMinutes: Int?
    }

    private struct WireApp: Decodable {
        var bundleID: String?
        var name: String?

        var ref: AppRef { AppRef(bundleID: bundleID ?? "", name: name ?? "") }
    }
}

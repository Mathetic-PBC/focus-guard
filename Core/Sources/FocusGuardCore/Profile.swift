import Foundation

/// How a list is read: everything on it is blocked, or everything off it is.
public enum ListMode: String, Codable, CaseIterable, Sendable {
    case block
    case allow
}

public struct AppRef: Codable, Hashable, Identifiable, Sendable {
    public var bundleID: String
    public var name: String
    public var id: String { bundleID }

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// A stretch of the day in which a session that starts is locked: for
/// `lockMinutes` from its start it can't be ended, by switching the Focus off
/// or from the menu. Only the start of the session has to fall inside the
/// window. The lock then runs its full length, even past the window's end.
///
/// Times are minutes after local midnight, 0..<1440. A window whose end is
/// before its start runs past midnight. One whose end equals its start is
/// never open.
public struct LockWindow: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var start: Int
    public var end: Int
    public var lockMinutes: Int

    public init(id: String = UUID().uuidString, start: Int, end: Int, lockMinutes: Int) {
        self.id = id
        self.start = start
        self.end = end
        self.lockMinutes = lockMinutes
    }

    /// Whether the window is open at a minute of the day. The start minute is
    /// inside the window and the end minute is not, so 8:00 to 10:00 is open
    /// at 9:59 and closed at 10:00.
    public func isOpen(atMinute minute: Int) -> Bool {
        if start < end { return start <= minute && minute < end }
        if start > end { return minute >= start || minute < end }
        return false
    }
}

/// One set of rules. A profile does nothing until a Focus is connected to it.
public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public static let defaultCooldown = 120
    public static let cooldownRange = 15...3600

    public var id: String
    public var name: String
    public var siteMode: ListMode
    public var sites: [String]
    public var appMode: ListMode
    public var apps: [AppRef]
    public var cooldownSeconds: Int
    /// When a session of this profile can't be ended early. See `LockWindow`.
    public var lockWindows: [LockWindow]

    public init(
        id: String = UUID().uuidString,
        name: String,
        siteMode: ListMode = .block,
        sites: [String] = [],
        appMode: ListMode = .block,
        apps: [AppRef] = [],
        cooldownSeconds: Int = Profile.defaultCooldown,
        lockWindows: [LockWindow] = []
    ) {
        self.id = id
        self.name = name
        self.siteMode = siteMode
        self.sites = sites
        self.appMode = appMode
        self.apps = apps
        self.cooldownSeconds = cooldownSeconds
        self.lockWindows = lockWindows
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, siteMode, sites, appMode, apps, cooldownSeconds, lockWindows
    }

    /// Written out so that a config saved before lock windows existed still
    /// loads. A missing key would otherwise fail the whole file, and every
    /// profile in it would be lost. Encoding is left to the compiler, which
    /// writes every key above, lock windows included.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        siteMode = try container.decode(ListMode.self, forKey: .siteMode)
        sites = try container.decode([String].self, forKey: .sites)
        appMode = try container.decode(ListMode.self, forKey: .appMode)
        apps = try container.decode([AppRef].self, forKey: .apps)
        cooldownSeconds = try container.decode(Int.self, forKey: .cooldownSeconds)
        lockWindows = try container.decodeIfPresent([LockWindow].self, forKey: .lockWindows) ?? []
    }

    public var sitePolicy: SitePolicy { SitePolicy(mode: siteMode, entries: sites) }

    public func appPolicy(exempt: Set<String>) -> AppPolicy {
        AppPolicy(mode: appMode, bundleIDs: Set(apps.map(\.bundleID)), exempt: exempt)
    }

    /// When a session starting at `now` stops being locked, or nil if no lock
    /// window is open then. Where open windows overlap, the longest lock wins.
    /// The window is read on the local clock, and the lock is counted in real
    /// time from `now`.
    public func lockEnd(startingAt now: Date, calendar: Calendar = .current) -> Date? {
        let time = calendar.dateComponents([.hour, .minute], from: now)
        let minute = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        let longest = lockWindows.filter { $0.isOpen(atMinute: minute) }.map(\.lockMinutes).max()
        return longest.map { now.addingTimeInterval(TimeInterval($0) * 60) }
    }
}

public struct Config: Codable, Equatable, Sendable {
    public var profiles: [Profile]

    public init(profiles: [Profile] = []) {
        self.profiles = profiles
    }

    public func profile(_ id: String) -> Profile? {
        profiles.first { $0.id == id }
    }
}

public enum ConfigStore {
    public static func load(from url: URL) -> Config {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(Config.self, from: data)
        else { return Config() }
        return config
    }

    public static func save(_ config: Config, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(config).write(to: url, options: .atomic)
    }
}

public struct AppPolicy: Equatable, Sendable {
    public let mode: ListMode
    public let bundleIDs: Set<String>
    public let exempt: Set<String>

    public init(mode: ListMode, bundleIDs: Set<String>, exempt: Set<String> = []) {
        self.mode = mode
        self.bundleIDs = bundleIDs
        self.exempt = exempt
    }

    /// True when the rules do something, so there is a reason to watch apps.
    public var isActive: Bool { mode == .allow || !bundleIDs.isEmpty }

    public func blocks(_ bundleID: String) -> Bool {
        switch mode {
        case .block: return bundleIDs.contains(bundleID)
        case .allow: return !bundleIDs.contains(bundleID) && !exempt.contains(bundleID)
        }
    }
}

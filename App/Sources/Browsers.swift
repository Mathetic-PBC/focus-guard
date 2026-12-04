import AppKit

/// What is known about the browsers on this Mac. A browser is "readable"
/// when it will tell another app which pages it has open and accept a new
/// address for a tab. `BrowserBridge` does the telling.
enum Browsers {
    enum Family {
        case chromium
        case safari
    }

    static let readable: [String: Family] = [
        "com.google.Chrome": .chromium,
        "com.google.Chrome.beta": .chromium,
        "com.google.Chrome.dev": .chromium,
        "com.google.Chrome.canary": .chromium,
        "org.chromium.Chromium": .chromium,
        "com.brave.Browser": .chromium,
        "com.brave.Browser.beta": .chromium,
        "com.microsoft.edgemac": .chromium,
        "com.vivaldi.Vivaldi": .chromium,
        "com.operasoftware.Opera": .chromium,
        "com.apple.Safari": .safari,
        "com.apple.SafariTechnologyPreview": .safari,
    ]

    /// Browsers that will not report their pages. While site rules are in
    /// force these are closed, because nothing else can be done about them.
    static let unreadable: Set<String> = [
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "app.zen-browser.zen",
        "io.gitlab.librewolf-community",
        "org.torproject.torbrowser",
        "com.duckduckgo.macos.browser",
        "com.kagi.kagimacOS",
        "company.thebrowser.Browser",
        "com.openai.atlas",
        "company.thebrowser.dia",
        "ai.perplexity.comet",
    ]

    struct Installed: Identifiable {
        let bundleID: String
        let name: String
        let url: URL
        var id: String { bundleID }
    }

    static func installedReadable() -> [Installed] {
        readable.keys.sorted().compactMap { bundleID in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            return Installed(bundleID: bundleID, name: FileManager.default.displayName(atPath: url.path), url: url)
        }
    }

    static func installedUnreadable() -> [Installed] {
        unreadable.sorted().compactMap { bundleID in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            return Installed(bundleID: bundleID, name: FileManager.default.displayName(atPath: url.path), url: url)
        }
    }

    static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// One running copy of a browser that can be read.
    struct Process: Hashable {
        let bundleID: String
        let pid: pid_t
    }

    /// Every running copy of every browser that can be read. A browser can
    /// run more than once at a time, a second copy hidden or not, and each
    /// copy has pages of its own, so each is read by itself.
    static func readableProcesses() -> [Process] {
        readable.keys.sorted().flatMap { bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { !$0.isTerminated }
                .map { Process(bundleID: bundleID, pid: $0.processIdentifier) }
        }
    }

    /// How much of a browser one reading covers.
    enum Scope: Equatable {
        /// The tab showing in the front window: where a search is typed.
        case frontTab
        /// The tab showing in each window.
        case shownTabs
        /// Every tab of every window.
        case allTabs
    }

    /// Asks macOS whether this app may send events to a browser. With `ask`,
    /// macOS shows its permission prompt if the question has never been put.
    static func permission(for bundleID: String, ask: Bool) -> Permission {
        guard isRunning(bundleID) else { return .notRunning }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let descriptor = target.aeDesc else { return .unknown(0) }
        let status = AEDeterminePermissionToAutomateTarget(descriptor, typeWildCard, typeWildCard, ask)
        switch Int(status) {
        case 0: return .granted
        case ScriptError.notPermitted: return .denied
        case ScriptError.needsConsent: return .notAsked
        case -600: return .notRunning
        default: return .unknown(Int(status))
        }
    }

    enum Permission: Equatable {
        case granted
        case denied
        case notAsked
        case notRunning
        case unknown(Int)
    }
}

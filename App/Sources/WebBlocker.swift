import AppKit
import FocusGuardCore

/// What a blocked tab is told.
struct PageBlock {
    let host: String
    /// One line saying which rule it was: "X feed: 15 of 15 min used today".
    /// Nil for a page blocked by the Focus session, whose page says its own.
    let reason: String?
}

/// Enforces site rules by asking each running browser which pages it is
/// showing and sending any blocked one to a local page that says so.
///
/// It doesn't hold the rules. Each address is put to `judge`, which answers
/// from whatever is in force at that moment: a Focus session's profile, a
/// limit that has run out, a time of day, the adult list. So nothing here
/// restarts when a rule changes.
///
/// A page can be on screen for up to one check interval before it is replaced.
@MainActor
final class WebBlocker {
    static let interval: TimeInterval = 0.75

    /// Browsers that refused to be read. The owner closes them, since their
    /// pages cannot be checked.
    var onDeniedChange: ((Set<String>) -> Void)?
    private(set) var denied = Set<String>() {
        didSet { if denied != oldValue { onDeniedChange?(denied) } }
    }

    /// Asked about every address that is read. Nil leaves the page alone.
    var judge: ((String) -> PageBlock?)?
    /// Told what the front window of a browser is showing, each time it is
    /// read. Time spent on a limited site is counted from this.
    var onFrontTab: ((_ bundleID: String, _ address: String) -> Void)?

    private let runner = ScriptRunner()
    private var timer: Timer?
    private var ticks = 0
    private var inFlight = Set<String>()

    var isRunning: Bool { timer != nil }

    /// Starts reading browsers. Does nothing if it already is.
    func start() {
        guard timer == nil else { return }
        BlockPage.install()
        ticks = 0
        for bundleID in Browsers.readable.keys where Browsers.isRunning(bundleID) {
            check(bundleID, allTabs: true)
        }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        denied = []
    }

    /// Looks at every tab of every browser now, instead of at the next
    /// sweep. Called when a rule starts to block, so a page already open in
    /// the background doesn't wait half a minute.
    func sweep() {
        guard isRunning else { return }
        for bundleID in Browsers.readable.keys where Browsers.isRunning(bundleID) {
            check(bundleID, allTabs: true)
        }
    }

    private func tick() {
        ticks += 1
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        // The browser in front is checked every time. The others, which may be
        // showing on another display, every fourth. Background tabs are swept
        // about twice a minute.
        let everyBrowser = ticks % 4 == 0
        let allTabs = ticks % 40 == 0
        for bundleID in Browsers.readable.keys {
            guard bundleID == front || everyBrowser, Browsers.isRunning(bundleID) else { continue }
            check(bundleID, allTabs: allTabs)
        }
    }

    private func check(_ bundleID: String, allTabs: Bool) {
        guard !DryRun.on, let family = Browsers.readable[bundleID], !inFlight.contains(bundleID) else { return }
        inFlight.insert(bundleID)
        let source = Browsers.listScript(bundleID: bundleID, family: family, allTabs: allTabs)
        runner.run(source, cacheKey: "\(bundleID)|\(allTabs)") { [weak self] result in
            guard let self else { return }
            self.inFlight.remove(bundleID)
            guard self.isRunning else { return }
            switch result {
            case .success(let output):
                self.denied.remove(bundleID)
                self.read(output, bundleID: bundleID, family: family, allTabs: allTabs)
            case .failure(let error):
                if error.code == ScriptError.notPermitted {
                    if self.denied.insert(bundleID).inserted {
                        Log.write("web: not allowed to read \(bundleID); it will be closed while site rules are on")
                    }
                } else if error.code != -600, error.code != -609 {
                    Log.write("web: \(bundleID) error \(error.code): \(error.message)")
                }
            }
        }
    }

    private func read(_ output: String, bundleID: String, family: Browsers.Family, allTabs: Bool) {
        var first = true
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, let window = Int(fields[0]), let tab = Int(fields[1]) else { continue }
            let address = String(fields[2])
            // A browser lists its windows front to back, so the first line of
            // a one-tab-per-window reading is the tab the person is looking at.
            if first, !allTabs { onFrontTab?(bundleID, address) }
            first = false
            guard let block = judge?(address) else { continue }
            Log.write("web: blocked \(block.host) in \(bundleID)\(block.reason.map { " (\($0))" } ?? "")")
            let redirect = Browsers.redirectScript(
                bundleID: bundleID, family: family, window: window, tab: tab,
                to: BlockPage.address(for: block.host, reason: block.reason))
            runner.run(redirect) { result in
                if case .failure(let error) = result {
                    Log.write("web: could not replace tab in \(bundleID): \(error.code) \(error.message)")
                }
            }
        }
    }

    #if DEBUG
    /// Puts an address through the same judgement a tab gets, with no browser.
    func debugRead(bundleID: String, address: String) {
        onFrontTab?(bundleID, address)
        if let block = judge?(address) {
            Log.write("web: would block \(block.host)\(block.reason.map { " (\($0))" } ?? "")")
        } else {
            Log.write("web: would allow \(URLComponents(string: address)?.host ?? address)")
        }
    }
    #endif
}

/// The page a blocked tab is sent to. It is a file on disk, so it loads with
/// no network and is never itself judged by the rules.
enum BlockPage {
    /// The fragment carries the host and, on a second line, the rule that
    /// blocked it. A page blocked by a Focus session has no second line.
    static func address(for host: String, reason: String? = nil) -> String {
        var components = URLComponents(url: Paths.blockPage, resolvingAgainstBaseURL: false)!
        components.fragment = reason.map { "\(host)\n\($0)" } ?? host
        return components.string ?? Paths.blockPage.absoluteString
    }

    static func install() {
        try? FileManager.default.createDirectory(at: Paths.home, withIntermediateDirectories: true)
        try? Data(html.utf8).write(to: Paths.blockPage, options: .atomic)
    }

    private static let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Blocked</title>
        <style>
          :root { color-scheme: light dark; --ink: #1d1d1f; --soft: #6e6e73; --paper: #f5f5f7; }
          @media (prefers-color-scheme: dark) { :root { --ink: #f5f5f7; --soft: #a1a1a6; --paper: #161617; } }
          html, body { height: 100%; margin: 0; }
          body { display: grid; place-items: center; background: var(--paper); color: var(--ink);
                 font: 17px/1.5 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
          main { max-width: 30rem; padding: 2rem; text-align: center; }
          h1 { font-size: 1.75rem; font-weight: 600; letter-spacing: -0.01em; margin: 0 0 .5rem; text-wrap: balance; }
          p { color: var(--soft); margin: 0; text-wrap: pretty; }
          code { font: inherit; color: var(--ink); overflow-wrap: anywhere; }
          #draft, #mail, #limits { margin-top: 1.25rem; }
          a { color: #0a66d8; text-decoration: none; font-weight: 500; }
          a:hover { text-decoration: underline; }
          @media (prefers-color-scheme: dark) { a { color: #4aa3ff; } }
        </style>
        </head>
        <body>
        <main>
          <h1 id="title">This site is blocked</h1>
          <p id="why">Your Focus is on. To open it, switch the Focus off and wait out the cool-down.</p>
          <p id="limits" hidden><a href="focusguard://limits">Limits and passes</a></p>
          <p id="draft" hidden><a href="focusguard://drafts">Write a draft to post later</a></p>
          <p id="mail" hidden><a href="focusguard://drafts/mail">Write an email to send later</a></p>
        </main>
        <script>
          const parts = decodeURIComponent(location.hash.slice(1)).split("\\n");
          const host = parts[0];
          const reason = parts.slice(1).join(" ");
          if (reason) {
            // Blocked by a limit, a time of day or the adult rules, not by a Focus.
            document.getElementById("why").textContent = reason;
            document.getElementById("limits").hidden = false;
          }
          if (host) {
            const title = document.getElementById("title");
            const name = document.createElement("code");
            name.textContent = host;
            title.textContent = "";
            title.append(name, " is blocked");
            if (/(^|\\.)(x|twitter)\\.com$/.test(host)) document.getElementById("draft").hidden = false;
            if (/(^|\\.)(gmail\\.com|googlemail\\.com|mail\\.google\\.com)$/.test(host)) document.getElementById("mail").hidden = false;
          }
        </script>
        </body>
        </html>
        """
}

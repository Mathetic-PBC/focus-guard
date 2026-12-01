import AppKit
import FocusGuardCore

/// What a blocked tab is told.
struct PageBlock {
    let host: String
    /// One line saying which rule it was: "X feed: 15 of 15 min used today".
    /// Nil for a page blocked by the Focus session, whose page says its own.
    let reason: String?
}

/// What is to be done about one page.
enum PageDecision {
    case leave
    case block(PageBlock)
    /// A search or Reddit page the model has not read yet. It is kept off
    /// the screen until it has.
    case hold
}

/// Enforces site rules by asking each running browser which pages it is
/// showing and sending any blocked one to a local page that says so.
///
/// It doesn't hold the rules. Each address is put to `judge`, which answers
/// from whatever is in force at that moment: a Focus session's profile, a
/// limit that has run out, a time of day, the adult list. So nothing here
/// restarts when a rule changes.
///
/// A page can be on screen for up to one check interval before it is replaced:
/// a quarter of a second in the front window of the browser in front.
@MainActor
final class WebBlocker {
    static let interval: TimeInterval = 0.25

    /// Browsers that refused to be read. The owner closes them, since their
    /// pages cannot be checked.
    var onDeniedChange: ((Set<String>) -> Void)?
    private(set) var denied = Set<String>() {
        didSet { if denied != oldValue { onDeniedChange?(denied) } }
    }

    /// Asked about every address that is read.
    var judge: ((String) -> PageDecision)?
    /// Told what the front window of a browser is showing, each time it is
    /// read. Time spent on a limited site is counted from this.
    var onFrontTab: ((_ bundleID: String, _ address: String) -> Void)?

    private let runner = ScriptRunner()
    private var timer: Timer?
    private var ticks = 0
    private var inFlight = Set<String>()
    /// Browsers to read in full once the reading in progress is done: a
    /// sweep asked for while one was under way.
    private var sweepAgain = Set<String>()
    /// Tabs being sent on from the holding page by `settle`, by place.
    private var settling = Set<String>()
    /// When each tab now on the holding page was first held, by place.
    private var heldAt: [String: Date] = [:]
    /// How long readings of the front tab take, in seconds, for the log.
    private var readTimes: [Double] = []
    private var readsLogged = 0
    /// Tabs already logged as held, so the log has one line for each.
    private var holding = Set<String>()
    /// Where each tab now on the holding page came from, by browser, window
    /// and tab. The holding page's own address says this too; this is the
    /// second record of it.
    private var parked: [String: String] = [:]

    var isRunning: Bool { timer != nil }

    /// Starts reading browsers. Does nothing if it already is.
    func start() {
        guard timer == nil else { return }
        BlockPage.install()
        HoldPage.install()
        ticks = 0
        for bundleID in Browsers.readable.keys where Browsers.isRunning(bundleID) {
            check(bundleID, scope: .allTabs)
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
    /// the background doesn't wait half a minute, and when the model has
    /// answered, after `settle` has sent on the tabs it knows of.
    func sweep() {
        guard isRunning else { return }
        settle()
        for bundleID in Browsers.readable.keys where Browsers.isRunning(bundleID) {
            check(bundleID, scope: .allTabs)
        }
    }

    /// Sends on each tab waiting on the holding page whose page now has a
    /// verdict: back to it, or to the block page. Each is moved by one
    /// script that first makes sure the tab still shows the holding page for
    /// that same page. Going by the full reading of every tab instead cost
    /// about half a second more, and when a reading was already under way
    /// the tab waited for the next look as well.
    func settle() {
        guard isRunning, !DryRun.on else { return }
        for (place, original) in parked where !settling.contains(place) {
            let parts = place.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 3, let window = Int(parts[1]), let tab = Int(parts[2]),
                  let family = Browsers.readable[String(parts[0])] else { continue }
            let bundleID = String(parts[0])
            let host = URLComponents(string: original)?.host ?? original
            let destination: String
            let line: String
            switch judge?(original) ?? .leave {
            case .hold:
                continue
            case .block(let block):
                destination = BlockPage.address(for: block.host, reason: block.reason)
                line = "web: blocked \(block.host) in \(bundleID)\(held(place))\(block.reason.map { " (\($0))" } ?? "")"
            case .leave:
                destination = original
                line = "web: released \(host) in \(bundleID)\(held(place)): the model has read it"
            }
            let address = HoldPage.address(for: original)
            let marker = Paths.holdPage.lastPathComponent + String(address[address.firstIndex(of: "#")!...])
            settling.insert(place)
            let script = Browsers.moveScript(bundleID: bundleID, family: family, window: window, tab: tab,
                                             ifShowing: marker, to: destination)
            runner.run(script) { [weak self] result in
                guard let self else { return }
                self.settling.remove(place)
                if case .failure(let error) = result {
                    // The full reading that follows sends the tab on instead.
                    Log.write("web: could not send on a held tab in \(bundleID): \(error.code) \(error.message)")
                    return
                }
                guard case .success(let output) = result, output == "moved" else { return }
                Log.write(line)
                if self.parked[place] == original {
                    self.parked[place] = nil
                    self.heldAt[place] = nil
                }
            }
        }
    }

    /// " after 0.6 s" for a tab that was held, for the log.
    private func held(_ place: String) -> String {
        guard let since = heldAt[place] else { return "" }
        return String(format: " after %.1f s", Date().timeIntervalSince(since))
    }

    private func tick() {
        ticks += 1
        // The browser in front: its front window's tab every quarter second,
        // the tab showing in each of its windows every three quarters. The
        // others, which may be showing on another display, every three
        // seconds. Every tab of every browser about twice a minute.
        let scope: Browsers.Scope = ticks % 120 == 0 ? .allTabs : ticks % 3 == 0 ? .shownTabs : .frontTab
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let front, Browsers.readable[front] != nil {
            check(front, scope: scope)
        }
        guard ticks % 12 == 0 else { return }
        for bundleID in Browsers.readable.keys where bundleID != front && Browsers.isRunning(bundleID) {
            check(bundleID, scope: scope == .allTabs ? .allTabs : .shownTabs)
        }
    }

    private func check(_ bundleID: String, scope: Browsers.Scope) {
        guard !DryRun.on, let family = Browsers.readable[bundleID] else { return }
        guard !inFlight.contains(bundleID) else {
            if scope == .allTabs { sweepAgain.insert(bundleID) }
            return
        }
        inFlight.insert(bundleID)
        let source = Browsers.listScript(bundleID: bundleID, family: family, scope: scope)
        let started = Date()
        runner.run(source, cacheKey: "\(bundleID)|\(scope)") { [weak self] result in
            guard let self else { return }
            self.inFlight.remove(bundleID)
            guard self.isRunning else { return }
            if scope == .frontTab { self.noteReadTime(Date().timeIntervalSince(started), bundleID: bundleID) }
            defer {
                if self.sweepAgain.remove(bundleID) != nil { self.check(bundleID, scope: .allTabs) }
            }
            switch result {
            case .success(let output):
                self.denied.remove(bundleID)
                self.read(output, bundleID: bundleID, family: family, allTabs: scope == .allTabs)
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

    /// Logs how long a reading of the front tab takes, from the queue to
    /// the answer: after the first 400, then about once an hour of use.
    private func noteReadTime(_ seconds: Double, bundleID: String) {
        readTimes.append(seconds)
        let due = readsLogged == 0 ? 400 : 14_400
        guard readTimes.count >= due else { return }
        let sorted = readTimes.sorted()
        Log.write(String(format: "web: reading the front tab of %@ takes %.0f ms (median), %.0f ms (slowest tenth), over %d readings",
                         bundleID, sorted[sorted.count / 2] * 1000, sorted[sorted.count * 9 / 10] * 1000, sorted.count))
        readsLogged += 1
        readTimes = []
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
            let destination: String
            let place = "\(bundleID)|\(window)|\(tab)"
            // Being sent on by `settle` this moment.
            if settling.contains(place) { continue }
            // Should a browser ever report the holding page without what
            // follows its address, the tab is still known by where it sits.
            var shown = address
            if HoldPage.isHoldPage(address), HoldPage.original(from: address) == nil, let came = parked[place] {
                shown = HoldPage.address(for: came)
            }
            if !HoldPage.isHoldPage(address) {
                parked[place] = nil
                heldAt[place] = nil
            }
            switch action(for: shown) {
            case .none:
                continue
            case .block(let block):
                Log.write("web: blocked \(block.host) in \(bundleID)\(held(place))\(block.reason.map { " (\($0))" } ?? "")")
                destination = BlockPage.address(for: block.host, reason: block.reason)
                heldAt[place] = nil
            case .hold:
                // Logged once a tab, not at every look while it waits.
                if holding.insert("\(bundleID)|\(window)|\(tab)|\(address)").inserted {
                    Log.write("web: holding \(URLComponents(string: address)?.host ?? address) in \(bundleID) until the model has read it")
                    if holding.count > 500 { holding = [] }
                }
                parked[place] = address
                if heldAt[place] == nil { heldAt[place] = Date() }
                if parked.count > 500 {
                    parked = [place: address]
                    heldAt = [place: heldAt[place] ?? Date()]
                }
                destination = HoldPage.address(for: address)
            case .release(let original):
                Log.write("web: released \(URLComponents(string: original)?.host ?? original) in \(bundleID)\(held(place)): the model has read it")
                destination = original
                heldAt[place] = nil
            }
            let redirect = Browsers.redirectScript(
                bundleID: bundleID, family: family, window: window, tab: tab, to: destination)
            runner.run(redirect) { result in
                if case .failure(let error) = result {
                    Log.write("web: could not replace tab in \(bundleID): \(error.code) \(error.message)")
                }
            }
        }
    }

    /// What to do with a tab showing `address`.
    private enum TabAction {
        case none
        case block(PageBlock)
        /// Send it to the holding page until the model has read it.
        case hold
        /// It was waiting on the holding page and nothing closes it: send it
        /// back where it came from.
        case release(String)
    }

    /// A tab on the holding page is judged by the page it came from: it
    /// stays while the model is still reading, and otherwise goes to the
    /// block page or back. Any other tab is judged by what it shows.
    private func action(for address: String) -> TabAction {
        if let original = HoldPage.original(from: address) {
            switch judge?(original) ?? .leave {
            case .hold: return .none
            case .block(let block): return .block(block)
            case .leave: return .release(original)
            }
        }
        switch judge?(address) ?? .leave {
        case .leave: return .none
        case .block(let block): return .block(block)
        case .hold: return .hold
        }
    }

    #if DEBUG
    /// Puts an address through the same judgement a tab gets, with no browser.
    func debugRead(bundleID: String, address: String) {
        onFrontTab?(bundleID, address)
        let host = URLComponents(string: address)?.host ?? address
        switch action(for: address) {
        case .block(let block):
            Log.write("web: would block \(block.host)\(block.reason.map { " (\($0))" } ?? "")")
        case .hold:
            Log.write("web: would hold \(host) at \(HoldPage.address(for: address))")
        case .release(let original):
            Log.write("web: would release the held tab to \(original)")
        case .none:
            Log.write(HoldPage.original(from: address) == nil ? "web: would allow \(host)" : "web: would keep holding")
        }
    }
    #endif
}

/// The page a search or Reddit tab waits on while the model reads it. Like
/// the block page it is a file on disk. Its fragment carries the address the
/// tab came from, which is how the tab is found again and sent on.
enum HoldPage {
    static func address(for original: String) -> String {
        HeldPage.address(holdPage: Paths.holdPage, original: original)
    }

    static func original(from address: String) -> String? {
        HeldPage.original(from: address, holdPage: Paths.holdPage)
    }

    static func isHoldPage(_ address: String) -> Bool {
        HeldPage.isHoldPage(address, holdPage: Paths.holdPage)
    }

    static func install() {
        try? FileManager.default.createDirectory(at: Paths.home, withIntermediateDirectories: true)
        try? Data(html.utf8).write(to: Paths.holdPage, options: .atomic)
    }

    /// The page offers no way on: Focus Guard moves the tab when there is a
    /// verdict. Reached by Back or Forward it steps back once more, since it
    /// is a stop on the way and never somewhere to return to. Left alone for
    /// half a minute it returns the tab to the page it came from, where the
    /// rules meet it again within a second.
    private static let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Checking…</title>
        <style>
          :root { color-scheme: light dark; --ink: #1d1d1f; --soft: #6e6e73; --paper: #f5f5f7; }
          @media (prefers-color-scheme: dark) { :root { --ink: #f5f5f7; --soft: #a1a1a6; --paper: #161617; } }
          html, body { height: 100%; margin: 0; }
          body { display: grid; place-items: center; background: var(--paper); color: var(--ink);
                 font: 17px/1.5 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
          main { max-width: 30rem; padding: 2rem; text-align: center; }
          h1 { font-size: 1.75rem; font-weight: 600; letter-spacing: -0.01em; margin: 0 0 .5rem; text-wrap: balance; }
          p { color: var(--soft); margin: 0; text-wrap: pretty; }
          #what { color: var(--ink); overflow-wrap: anywhere; margin-bottom: .75rem; }
        </style>
        </head>
        <body>
        <main>
          <h1>Checking this page</h1>
          <p id="what"></p>
          <p id="why">Focus Guard reads the words of a search or Reddit page before it opens. It opens by itself in a moment.</p>
        </main>
        <script>
          const entry = performance.getEntriesByType("navigation")[0];
          if (entry && entry.type === "back_forward") history.back();
          addEventListener("pageshow", (event) => { if (event.persisted) history.back(); });
          let from = null;
          try {
            from = new URL(decodeURIComponent(location.hash.slice(1)));
            const query = from.searchParams.get("q");
            document.getElementById("what").textContent = query ? "“" + query + "”" : from.host + from.pathname;
          } catch (error) {}
          // Focus Guard moves this tab within seconds. If half a minute goes
          // by and it has not, the tab goes back to where it came from, to be
          // looked at afresh: there it is blocked, held again or left, as
          // the verdict by then says. So a tab is never stranded here.
          if (from && (from.protocol === "https:" || from.protocol === "http:")) {
            setTimeout(() => { location.replace(from.href); }, 30000);
          }
          const why = document.getElementById("why");
          setTimeout(() => { why.textContent = "The model is loading. That takes a few seconds after a quiet stretch."; }, 4000);
          setTimeout(() => { why.textContent = "Still waiting for the model. If it is not answering, this page will say so shortly."; }, 20000);
        </script>
        </body>
        </html>
        """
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

import AppKit
import FocusGuardCore
import SwiftUI

@main
struct FocusGuardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra(isInserted: .constant(!Headless.on)) {
            MenuContent()
        } label: {
            MenuLabel()
        }
    }
}

/// A scripted test run that must not be seen: no menu bar item, and windows
/// that are drawn for snapshots without being put on any screen. Only a debug
/// build can be run this way.
enum Headless {
    #if DEBUG
    static let on = ProcessInfo.processInfo.environment["FOCUSGUARD_HEADLESS"] == "1"
    #else
    static let on = false
    #endif
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static var settingsWindow: NSWindow?
    private static var draftsWindow: NSWindow?
    private var poweringOff = false
    private var terminateSource: DispatchSourceSignal?
    private var lastLinkOpened: Date?
    private var isPrimary = false
    private var pendingLinks: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURL(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // A debug build takes scripted commands that start and end sessions.
        // It only ever runs against a folder of its own, never the real rules.
        guard Paths.isOverridden else {
            NSLog("Focus Guard debug builds need FOCUSGUARD_HOME set. Exiting.")
            exit(0)
        }
        #endif
        // A run pointed at its own folder is a test. It stays out of the way
        // of the installed copy, and the installed copy out of its.
        if !Paths.isOverridden {
            guard SingleInstance.claim() else {
                // Another copy is already doing the work. Give a link time to
                // arrive, pass on what this copy was started for, and leave.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                    SingleInstance.handOver(links: pendingLinks)
                    exit(0)
                }
                return
            }
            SingleInstance.listen(
                onShowSettings: { AppDelegate.showSettings() },
                onLink: { [weak self] url in self?.open(url) })
        }
        isPrimary = true
        pendingLinks.forEach(open)
        pendingLinks = []

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.poweringOff = true }
        }

        let session = SessionController.shared
        // When a session that kept X or Gmail out of reach ends, anything
        // drafted in the meantime is put in front of the person to send on
        // or delete. With drafts for both, the kind written last leads.
        session.onUnblocked = { x, gmail in
            let book = DraftsModel.shared.book
            let post = x ? book.drafts.first?.createdAt : nil
            let mail = gmail ? book.mail.first?.createdAt : nil
            guard post != nil || mail != nil else { return }
            let kind: DraftKind = (mail ?? .distantPast) > (post ?? .distantPast) ? .mail : .x
            AppDelegate.showDrafts(reviewing: true, kind: kind)
        }
        session.start()

        // The page a blocked X or Gmail tab is sent to links here, as
        // focusguard://drafts and focusguard://drafts/mail.
        // SwiftUI installs its own handler for links while the app starts and
        // has no window to give this one to, so ours goes in after it.
        DispatchQueue.main.async {
            NSAppleEventManager.shared().setEventHandler(
                self, andSelector: #selector(self.handleURL(_:reply:)),
                forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        }

        // A kill request ends the process without the usual goodbye. The
        // system proxy setting must not outlive the listener it points at, so
        // it is taken down first. macOS then restarts the app, which puts the
        // setting back if a session is running.
        signal(SIGTERM, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminate.setEventHandler {
            Log.write("stop requested; releasing the proxy setting")
            SessionController.shared.prepareToExit()
            exit(0)
        }
        terminate.resume()
        terminateSource = terminate

        // First run from an installed copy: ask macOS to keep the app alive.
        // If that works, macOS starts its own copy and this one steps aside.
        if Background.isInstalledCopy, !Paths.isOverridden, !Background.isAgentProcess, !Background.isEnabled,
           !UserDefaults.standard.bool(forKey: "backgroundOffered") {
            UserDefaults.standard.set(true, forKey: "backgroundOffered")
            do {
                try Background.enable()
            } catch {
                Log.write("background: could not register: \(error)")
            }
        }

        // When the background item is on, the copy macOS keeps alive takes over
        // from this one within a second or two of either starting. If this
        // copy is still here after ten, macOS isn't running one.
        if Background.isInstalledCopy, !Paths.isOverridden, !Background.isAgentProcess, !Background.isTakeover,
           Background.isEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                if Background.isEnabled { Background.repair() }
            }
        }

        if Background.isTakeover {
            AppDelegate.showSettings()
        } else if session.config.profiles.isEmpty {
            // Give a freshly registered background copy a moment to take over
            // before a window is opened in this one.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { AppDelegate.showSettings() }
        }
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text)
        else { return }
        open(url)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(open)
    }

    private func open(_ url: URL) {
        guard url.scheme == "focusguard" else { return }
        guard isPrimary else {
            pendingLinks.append(url)
            return
        }
        lastLinkOpened = Date()
        if url.host == "drafts" {
            AppDelegate.showDrafts(reviewing: false, kind: url.path == "/mail" ? .mail : .x)
        } else if url.host == "limits" {
            // The page a limit blocks links here, to book a pass or ask a friend.
            AppDelegate.showSettings(pane: .passes)
        } else if url.host == "import" {
            // focusguard://import?d=<base64url> carries a list of sites and
            // apps from the setup page. Any web page can make such a link, so
            // this only reads the list and puts it in front of the person.
            // The pane it opens is the safeguard: nothing is ever applied
            // until Add These is pressed there, and what is applied then goes
            // through the same rules and waits as a change made by hand.
            ImportModel.shared.stage(link: url)
            AppDelegate.showSettings(pane: .review)
        }
    }

    /// Opening the app again from Finder shows its settings. macOS sends the
    /// same "reopen" when a link is what brought the app forward, so this
    /// waits a moment to see whether a link follows.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            if let opened = self?.lastLinkOpened, Date().timeIntervalSince(opened) < 2 { return }
            AppDelegate.showSettings()
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if SessionController.shared.isLocked, !poweringOff {
            Log.write("quit refused: a session is running")
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        SessionController.shared.prepareToExit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// `kind` chooses between the drafts for X and for Gmail. Nil leaves the
    /// window on whichever it last showed.
    static func showDrafts(reviewing: Bool, kind: DraftKind? = nil) {
        DraftsModel.shared.reviewing = reviewing
        if let kind { DraftsModel.shared.kind = kind }
        if draftsWindow == nil {
            let root = DraftsView().environmentObject(SessionController.shared)
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.title = "Drafts"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 580, height: 620))
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("FocusGuardDrafts")
            draftsWindow = window
        }
        if Headless.on {
            // Far outside every screen and fully transparent. It is ordered
            // in only so that its views lay themselves out and draw.
            draftsWindow?.alphaValue = 0
            draftsWindow?.ignoresMouseEvents = true
            draftsWindow?.setFrame(NSRect(x: -30000, y: -30000, width: 600, height: 900), display: true)
            draftsWindow?.orderBack(nil)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        draftsWindow?.makeKeyAndOrderFront(nil)
    }

    /// `pane` chooses what the window shows. Nil leaves it on the last one.
    static func showSettings(pane: SettingsView.Selection? = nil) {
        if let pane { SettingsRouter.shared.show(pane) }
        if settingsWindow == nil {
            let root = SettingsView().environmentObject(SessionController.shared)
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.title = "Focus Guard"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.setContentSize(NSSize(width: 900, height: 660))
            window.contentMinSize = NSSize(width: 760, height: 520)
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("FocusGuardSettings")
            settingsWindow = window
        }
        if Headless.on {
            settingsWindow?.alphaValue = 0
            settingsWindow?.ignoresMouseEvents = true
            settingsWindow?.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            settingsWindow?.orderBack(nil)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        SessionController.shared.refreshShortcuts()
    }
}

#if DEBUG
extension AppDelegate {
    /// Draws the settings window into a PNG, so a build can be looked at
    /// without permission to record the screen.
    static func snapshotSettings(to path: String) {
        showSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let view = settingsWindow?.contentView?.superview ?? settingsWindow?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            Log.write("debug: snapshot written")
        }
    }

    /// "settings-pane:<name>" chooses a pane: today, setup, social,
    /// entertainment, games, adult, other, passes, friends, model, review, or
    /// profile:<id or name>.
    /// "settings-expand:<name>" opens or closes an item's row, by its id, or a
    /// group: pass-rules:<category>, adult-what, model-wording, friend-request,
    /// setup-builtin, connect:<profile id>, hold:<profile id>.
    /// "settings-size:<width>x<height>" resizes the window, to see a long pane whole.
    /// "settings-scroll:<y>" scrolls the pane. "settings-shot:<path>" writes a
    /// PNG of the window, as "snapshot:" does.
    static func debugSettings(_ command: String) {
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        let router = SettingsRouter.shared
        switch parts[0] {
        case "settings-pane":
            let pane: SettingsView.Selection?
            switch argument {
            case "today": pane = .today
            case "setup": pane = .setup
            case "other": pane = .other
            case "passes": pane = .passes
            case "model": pane = .model
            case "review": pane = .review
            case "friends":
                // The friends list is the last part of the Passes pane.
                router.showFriends()
                showSettings()
                return
            default:
                if let category = ViceCategory(rawValue: argument) {
                    pane = .category(category)
                } else if argument.hasPrefix("profile:") {
                    let wanted = String(argument.dropFirst(8))
                    let profiles = SessionController.shared.config.profiles
                    pane = (profiles.first { $0.id == wanted } ?? profiles.first { $0.name == wanted }).map { .profile($0.id) }
                } else {
                    pane = nil
                }
            }
            guard let pane else {
                Log.write("debug: no settings pane \(argument)")
                return
            }
            router.show(pane)
            showSettings()
        case "settings-expand":
            if router.expanded.contains(argument) { router.expanded.remove(argument) } else { router.expanded.insert(argument) }
        case "settings-size":
            let size = argument.split(separator: "x").compactMap { Double($0) }
            guard size.count == 2 else { return }
            showSettings()
            settingsWindow?.setContentSize(NSSize(width: size[0], height: size[1]))
        case "settings-scroll":
            // Scrolls the pane, to see the bottom of one taller than any screen.
            guard let y = Double(argument), let root = settingsWindow?.contentView,
                  let scroll = firstScrollView(in: root)
            else { return }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        case "settings-submit":
            // "settings-submit:<control key>|<change as JSON>" submits through
            // the pane on show, so its line under that control can be seen.
            guard let bar = argument.firstIndex(of: "|"),
                  let edit = try? JSONDecoder().decode(ViceEdit.self, from: Data(argument[argument.index(after: bar)...].utf8))
            else {
                Log.write("debug: settings-submit could not be read")
                return
            }
            EditFeedback.latest?.submit(edit, key: String(argument[..<bar]))
        case "settings-shot":
            // As "snapshot:". Every debug build hears every command, and only
            // one that knows this one answers it, so another copy running
            // at the same time doesn't write its own window to the file.
            snapshotSettings(to: argument)
        default:
            Log.write("debug: unknown command \(parts[0])")
        }
    }

    /// The pane's scroll view comes before the sidebar's in the window.
    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let found = firstScrollView(in: child) { return found }
        }
        return nil
    }

    static func snapshotDrafts(to path: String) {
        if draftsWindow == nil || draftsWindow?.isVisible == false {
            showDrafts(reviewing: DraftsModel.shared.reviewing)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let view = draftsWindow?.contentView?.superview ?? draftsWindow?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            Log.write("debug: drafts snapshot written")
        }
    }
}
#endif

struct MenuLabel: View {
    @ObservedObject private var session = SessionController.shared
    /// The classifier not answering is shown in the icon: what it would
    /// judge is blocked until it answers again.
    @ObservedObject private var judge = ViceController.shared.judge

    var body: some View {
        let warn = judge.problem != nil
        let note = warn ? ", the classifier isn't answering" : ""
        switch session.state {
        case .idle:
            Image(systemName: warn ? "exclamationmark.shield" : "shield")
                .accessibilityLabel("Focus Guard, no session\(note)")
        case .active:
            Image(systemName: warn ? "exclamationmark.shield.fill" : "shield.fill")
                .accessibilityLabel("Focus Guard, blocking\(note)")
        case .coolingDown:
            HStack(spacing: 4) {
                Image(systemName: warn ? "exclamationmark.triangle" : "hourglass")
                Text(formatCountdown(session.remaining ?? 0)).monospacedDigit()
            }
            .accessibilityLabel("Focus Guard, cooling down\(note)")
        }
    }
}

struct MenuContent: View {
    @ObservedObject private var session = SessionController.shared
    @ObservedObject private var drafts = DraftsModel.shared
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var judge = ViceController.shared.judge

    var body: some View {
        switch session.state {
        case .idle:
            Text(vice.snapshot.blocksAnything ? "No Focus session" : "Nothing is blocked")
        case .active:
            let profile = session.activeProfile
            Text("Blocking: \(profile?.name ?? "profile")")
            if let lockEnd = session.lockEnd {
                Text("Locked until \(When.moment(lockEnd))")
            } else {
                Button("End Session… (\(formatDuration(profile?.cooldownSeconds ?? Profile.defaultCooldown)) wait)") {
                    session.requestEnd()
                }
            }
        case .coolingDown:
            Text("\(session.activeProfile?.name ?? "Session") ends in \(formatCountdown(session.remaining ?? 0))")
            Button("Stay Focused") { session.cancelCooldown() }
        }
        limitLines
        Divider()
        Button(drafts.total == 0 ? "Drafts…" : "Drafts… (\(drafts.total))") {
            AppDelegate.showDrafts(reviewing: false)
        }
        Button("Limits & Passes…") { AppDelegate.showSettings(pane: .today) }
        Button("Settings…") { AppDelegate.showSettings() }
        if !Background.isEnabled {
            Divider()
            Button("Quit Focus Guard") { NSApp.terminate(nil) }
                .disabled(session.isLocked)
        }
    }

    /// Passes and requests, only when there is something to say.
    @ViewBuilder
    private var limitLines: some View {
        let now = Date()
        let open = vice.state.passes.filter { $0.isActive(at: now) }
        let booked = vice.state.passes.filter { $0.isUpcoming(at: now) }.prefix(2)
        let left = vice.categoriesWithPasses
            .filter { vice.config[$0].passesPerWeek > 0 }
            .map { "\($0.title) \(vice.remaining($0))" }
        let request = vice.state.request
        if !open.isEmpty || !booked.isEmpty || !left.isEmpty || request != nil || judge.problem != nil {
            Divider()
            ForEach(open) { pass in
                Text("\(pass.category.title) open until \(When.moment(pass.end, now: now))"
                    + (pass.friendName.map { ", \($0) said yes" } ?? ""))
            }
            ForEach(Array(booked)) { pass in
                Text("Booked: \(pass.category.title) \(When.range(pass.start, pass.end, now: now))")
            }
            if !left.isEmpty {
                Text("Passes left this week: \(left.joined(separator: " · "))")
            }
            if let request {
                let remaining = FriendRequest.lifetime - now.timeIntervalSince(request.sentAt)
                Text("Waiting for \(request.friendName)'s YES, \(When.span(remaining)) left")
            }
            if let problem = judge.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
            }
        }
    }
}

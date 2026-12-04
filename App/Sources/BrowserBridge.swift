import AppKit
import ScriptingBridge

/// Reads a browser's tabs and gives a tab a new address, talking to one
/// process at a time by its process id.
///
/// AppleScript names a browser by its bundle id, and macOS then delivers to
/// just one of its processes. With a second copy of the browser running,
/// such as a hidden one another program started, every reading went to that
/// copy, and the browser on screen went unread for the best part of a day.
/// Scripting Bridge addresses the process itself, so each copy is read and
/// changed as itself.
///
/// Not thread-safe: use it from one thread, the one `ScriptRunner` keeps.
final class BrowserBridge: NSObject, SBApplicationDelegate {
    private var apps: [pid_t: SBApplication] = [:]
    /// The first error any event met during the call under way.
    private var failure: ScriptError?

    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: Error) -> Any? {
        let error = error as NSError
        if failure == nil { failure = ScriptError(code: error.code, message: error.localizedDescription) }
        return nil
    }

    private func app(_ pid: pid_t) -> SBApplication? {
        if let app = apps[pid] { return app }
        guard let app = SBApplication(processIdentifier: pid) else { return nil }
        app.delegate = self
        // In ticks, a sixtieth of a second each: four seconds, after which a
        // browser that doesn't answer is given up on until the next look.
        app.timeout = 240
        if apps.count >= 32 {
            let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
            apps = apps.filter { running.contains($0.key) }
        }
        apps[pid] = app
        return app
    }

    /// A property of a browser's object, by its Scripting Bridge name. Asking
    /// for a name the browser's dictionary doesn't have would throw and end
    /// the app, so the name is checked first.
    private func value(_ object: SBObject, _ key: String) -> Any? {
        object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
    }

    /// Chrome gives ids as text and Safari as numbers.
    private func number(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    /// Picks out the window or tab whose id is `id`, in the type the
    /// browser keeps its ids in.
    private func whose(id: Int, in elements: SBElementArray, family: Browsers.Family) -> SBObject? {
        let predicate = family == .chromium
            ? NSPredicate(format: "id == %@", String(id))
            : NSPredicate(format: "id == %@", NSNumber(value: id))
        return (elements.filtered(using: predicate) as? SBElementArray)?.object(at: 0) as? SBObject
    }

    private func begin(_ pid: pid_t) -> Result<SBApplication, ScriptError> {
        failure = nil
        guard NSRunningApplication(processIdentifier: pid) != nil, let app = app(pid) else {
            apps[pid] = nil
            return .failure(ScriptError(code: -600, message: "process \(pid) is not running"))
        }
        return .success(app)
    }

    /// No such window or tab, any more: it closed between being read and
    /// being moved.
    private static let gone: Set<Int> = [-1719, -1728]

    /// One line per tab: window id, tab reference, address, tab-separated. A
    /// browser lists its windows front to back, so the first line of a
    /// reading of shown tabs is the tab the person is looking at. The tab
    /// reference is the tab's id in a Chromium browser and its position in
    /// its window in Safari.
    func list(_ process: Browsers.Process, family: Browsers.Family, scope: Browsers.Scope) -> Result<String, ScriptError> {
        let app: SBApplication
        switch begin(process.pid) {
        case .success(let found): app = found
        case .failure(let error): return .failure(error)
        }
        guard let windows = value(app, "windows") as? SBElementArray else {
            return .failure(failure ?? ScriptError(code: 0, message: "its scripting dictionary has no windows"))
        }
        let count = windows.count
        if let failure { return .failure(failure) }
        var out = ""
        for index in 0..<(scope == .frontTab ? min(count, 1) : count) {
            guard let window = windows.object(at: index) as? SBObject,
                  let windowID = number(value(window, "id")) else { continue }
            var tabs: [SBObject] = []
            switch scope {
            case .frontTab, .shownTabs:
                if let tab = value(window, family == .chromium ? "activeTab" : "currentTab") as? SBObject {
                    tabs = [tab]
                }
            case .allTabs:
                if let all = value(window, "tabs") as? SBElementArray {
                    tabs = (0..<all.count).compactMap { all.object(at: $0) as? SBObject }
                }
            }
            for tab in tabs {
                let reference = number(value(tab, family == .chromium ? "id" : "index"))
                guard let reference, let address = value(tab, "URL") as? String, !address.isEmpty else { continue }
                out += "\(windowID)\t\(reference)\t\(address)\n"
            }
        }
        // A window or tab that closed while it was being read is simply
        // left out. A browser that won't answer at all is an error.
        if out.isEmpty, let failure { return .failure(failure) }
        return .success(out)
    }

    /// Gives one tab `address`, but only if what it shows now passes
    /// `showing`: a person who has gone elsewhere in the tab since it was
    /// read is left alone. Answers "moved" when it did.
    func move(_ process: Browsers.Process, family: Browsers.Family, window: Int, tab: Int,
              if showing: (String) -> Bool, to address: String) -> Result<String, ScriptError> {
        let app: SBApplication
        switch begin(process.pid) {
        case .success(let found): app = found
        case .failure(let error): return .failure(error)
        }
        guard let windows = value(app, "windows") as? SBElementArray,
              let found = whose(id: window, in: windows, family: family),
              let tabs = value(found, "tabs") as? SBElementArray else {
            return .failure(failure ?? ScriptError(code: 0, message: "window \(window) not found"))
        }
        let target: SBObject?
        switch family {
        case .chromium:
            target = whose(id: tab, in: tabs, family: family)
        case .safari:
            target = tab >= 1 ? tabs.object(at: tab - 1) as? SBObject : nil
        }
        guard let target, let current = value(target, "URL") as? String else {
            if let failure, !Self.gone.contains(failure.code) { return .failure(failure) }
            return .success("")
        }
        guard showing(current), target.responds(to: NSSelectorFromString("setURL:")) else { return .success("") }
        target.setValue(address, forKey: "URL")
        if let failure { return .failure(failure) }
        return .success("moved")
    }
}

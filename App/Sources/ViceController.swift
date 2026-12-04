import AppKit
import Combine
import FocusGuardCore

/// Holds the limits, counts the time spent against them, and says what they
/// block at this moment. The rules themselves are in Core: this reads the
/// clock and the screen, keeps the files, and passes changes through.
///
/// Unlike a Focus session these rules are always on. Nothing here starts or
/// stops with a Focus.
@MainActor
final class ViceController: ObservableObject {
    static let shared = ViceController()

    @Published private(set) var config: ViceConfig
    @Published private(set) var state: ViceState
    @Published private(set) var snapshot: ViceSnapshot
    /// Why a friend's reply can't be read, when it can't.
    @Published private(set) var messagesProblem: String?
    /// What became of the last request to a friend, in a sentence.
    @Published private(set) var requestNote: String?
    /// Moves once a minute, so that times left and passes redraw.
    @Published private(set) var minute = Date()

    let judge = PageJudge()

    /// Called when what is blocked may have changed. `newBlock` is true when
    /// something that was open has just closed, which is the moment to look
    /// at background tabs instead of waiting for the next sweep.
    var onChange: ((_ newBlock: Bool) -> Void)?
    /// Called when the model has answered, so that tabs waiting on it are
    /// looked at now and not at the next round.
    var onVerdict: (() -> Void)?

    private var signature = ""
    private var blockedItems = Set<String>()
    private var closedLeisure = Set<ViceCategory>()
    private var front: (bundleID: String, pid: pid_t, address: String, at: Date)?
    private var lastTick = Date()
    private var lastSave = Date.distantPast
    private var unsavedUsage = false
    private var ticks = 0
    private var readingReplies = false
    /// This Mac's own Messages handles, read from the Messages database.
    private var detectedOwn = Set<String>()
    private let background = DispatchQueue(label: "com.mathetic.FocusGuard.vice", qos: .utility)
    private var calendar: Calendar { Calendar.current }

    private init() {
        let config = Self.load(ViceConfig.self, from: Paths.vice) ?? ViceConfig()
        var state = Self.load(ViceState.self, from: Paths.viceState) ?? ViceState()
        let now = Date()
        ViceEngine.rollDay(&state, now: now, calendar: .current)
        self.config = config
        self.state = state
        snapshot = ViceEngine.snapshot(config: config, state: state, now: now, calendar: .current)
    }

    func start() {
        let rules = config.items.count
        Log.write("limits: \(rules) item(s), adult \(config.adultOn ? "on" : "off"), searches judged for the other categories \(config.classifier.judgesLeisure ? "too" : "not"), \(state.pending.count) change(s) waiting, \(state.passes.count) pass(es)")
        judge.onAnswer = { [weak self] in self?.onVerdict?() }
        judge.start()
        refresh(now: Date())
        checkMessages()
    }

    // MARK: Every second

    func tick() {
        let now = Date()
        ticks += 1
        var state = self.state
        let before = state

        ViceEngine.rollDay(&state, now: now, calendar: calendar)
        if state.day != before.day { Log.write("limits: new day, counts start again") }

        if state.pending.contains(where: { $0.effectiveAt <= now }) {
            let session = SessionController.shared
            var config = self.config
            var profiles = session.config.profiles
            let made = ViceEdits.settle(now: now, config: &config, profiles: &profiles, state: &state)
            for edit in made { Log.write("limits: now in force after its wait: \(edit.summary)") }
            if config != self.config {
                self.config = config
                saveConfig()
            }
            if profiles != session.config.profiles { session.config.profiles = profiles }
        }

        // Time counts for what is in front while the screen is awake and
        // unlocked. A long gap between ticks means the Mac was asleep.
        let elapsed = now.timeIntervalSince(lastTick)
        lastTick = now
        if elapsed > 0, elapsed < 5, Screen.isInUse {
            let frontApp = NSWorkspace.shared.frontmostApplication
            let app = frontApp?.bundleIdentifier
            var address: String?
            // The page counts only if it was read from the very process in
            // front, not from another copy of the same browser.
            if let front, front.bundleID == app, front.pid == frontApp?.processIdentifier,
               now.timeIntervalSince(front.at) < 3 { address = front.address }
            ViceEngine.record(
                seconds: max(1, Int(elapsed.rounded())), address: address, app: app, snapshot: snapshot, state: &state)
            if state.usage != before.usage { unsavedUsage = true }
        }

        if let request = state.request {
            if request.isExpired(now: now) {
                state.request = nil
                requestNote = "\(request.friendName) didn't answer within 15 minutes. Nothing was unlocked and no pass was used."
                Log.write("friends: request to \(request.friendName) expired unanswered")
            } else if ticks % 3 == 0 {
                readReplies(for: request)
            }
        }

        if ticks % 600 == 0 { PassBook.prune(&state, now: now, calendar: calendar) }
        if ticks % 30 == 0 { minute = now }

        let mustSave = state.passes != before.passes || state.pending != before.pending
            || state.request != before.request || state.day != before.day
        if state != self.state { self.state = state }
        if mustSave || (unsavedUsage && now.timeIntervalSince(lastSave) > 20) { saveState() }

        refresh(now: now)
        judge.tick(topics: snapshot.judgedTopics, settings: config.classifier, now: now)
    }

    /// Works out afresh what is blocked, and tells the blockers if it changed.
    private func refresh(now: Date) {
        let fresh = ViceEngine.snapshot(config: config, state: state, now: now, calendar: calendar)
        if fresh != snapshot { snapshot = fresh }

        let blocked = Set(fresh.tracked.filter { $0.block != nil }.map(\.itemID))
        let newBlock = !blocked.isSubset(of: blockedItems)
        if blocked != blockedItems {
            for entry in fresh.tracked where entry.block != nil && !blockedItems.contains(entry.itemID) {
                Log.write("limits: \(entry.block?.reason ?? entry.itemID)")
            }
            blockedItems = blocked
        }
        let closed = fresh.leisureClosed.keys.map(\.rawValue).sorted().joined(separator: ",")
        let current = [
            String(fresh.watchesSites), String(fresh.adultLocked), closed,
            fresh.networkHosts.joined(separator: ","), fresh.blockedApps.sorted().joined(separator: ","),
        ].joined(separator: "|")
        // A category that has just closed takes its searches with it, so
        // tabs already open are looked at now and not at the next sweep.
        let newlyClosed = !Set(fresh.leisureClosed.keys).isSubset(of: closedLeisure)
        closedLeisure = Set(fresh.leisureClosed.keys)
        if current != signature || newBlock || newlyClosed {
            signature = current
            onChange?(newBlock || newlyClosed)
        }
    }

    /// Told by the web blocker what the front window of a browser shows.
    func noteFrontTab(bundleID: String, pid: pid_t, address: String) {
        front = (bundleID, pid, address, Date())
    }

    /// What the limits say about one page: a limit that ran out, a time of
    /// day, the adult list, or the model's reading of a search or Reddit
    /// page, for Adult and for any of the other three that is closed. A
    /// page the model has yet to read is held until it has.
    func pageDecision(for address: String, host: String) -> PageDecision {
        guard address.hasPrefix("http") else { return .leave }
        if let block = snapshot.block(forAddress: address) {
            return .block(PageBlock(host: host, reason: block.reason))
        }
        switch judge.decide(address, snapshot: snapshot, settings: config.classifier) {
        case .leave: return .leave
        case .wait: return .hold
        case .block(let reason): return .block(PageBlock(host: host, reason: reason))
        }
    }

    // MARK: Changes

    /// Every change to the rules comes through here. One that loosens comes
    /// back as waiting, with the time it will apply.
    @discardableResult
    func submit(_ edit: ViceEdit) -> Result<EditOutcome, EditError> {
        let session = SessionController.shared
        switch edit {
        case .addFriend(let friend):
            if FriendBook.isOwn(friend.number, own: detectedOwn.union(config.ownHandles)) {
                return .failure(EditError(FriendError.ownNumber.message))
            }
        case .addLockWindow, .removeLockWindow:
            if session.isLocked {
                return .failure(EditError("Rules can't be changed while a session is running."))
            }
        default:
            break
        }
        var config = self.config
        var state = self.state
        var profiles = session.config.profiles
        let result = ViceEdits.submit(edit, now: Date(), config: &config, profiles: &profiles, state: &state)
        switch result {
        case .success(.applied):
            Log.write("limits: changed: \(ViceEdits.summary(of: edit, config: self.config, profiles: session.config.profiles))")
        case .success(.waiting(let pending)):
            Log.write("limits: waiting until \(pending.effectiveAt): \(pending.summary)")
        case .success(.unchanged), .failure:
            break
        }
        if case .success = result {
            if profiles != session.config.profiles { session.config.profiles = profiles }
            commit(config: config, state: state)
        }
        return result
    }

    func cancelPending(_ id: String) {
        var state = self.state
        guard let pending = state.pending.first(where: { $0.id == id }), ViceEdits.cancel(id, state: &state) else { return }
        Log.write("limits: called off: \(pending.summary)")
        commit(config: config, state: state)
    }

    private func commit(config: ViceConfig, state: ViceState) {
        if config != self.config {
            self.config = config
            saveConfig()
        }
        if state != self.state {
            self.state = state
            saveState()
        }
        refresh(now: Date())
    }

    // MARK: Passes

    func book(_ category: ViceCategory, start: Date, minutes: Int) -> Result<Pass, PassError> {
        var state = self.state
        let result = PassBook.book(
            category, start: start, minutes: minutes, now: Date(), config: config, state: &state, calendar: calendar)
        if case .success(let pass) = result {
            Log.write("passes: booked \(category.title) \(pass.start) for \(minutes) min")
            commit(config: config, state: state)
        }
        return result
    }

    func cancelPass(_ id: String) -> Result<Pass, PassError> {
        var state = self.state
        let result = PassBook.cancel(id, now: Date(), state: &state)
        if case .success(let pass) = result {
            Log.write("passes: cancelled \(pass.category.title) \(pass.start); the pass is returned")
            commit(config: config, state: state)
        }
        return result
    }

    func remaining(_ category: ViceCategory, on date: Date = Date()) -> Int {
        PassBook.remaining(category, inWeekOf: date, config: config, state: state, calendar: calendar)
    }

    // MARK: Friends

    var personName: String {
        let set = config.personName.trimmingCharacters(in: .whitespaces)
        if !set.isEmpty { return set }
        return NSFullUserName().split(separator: " ").first.map(String.init) ?? "Your friend"
    }

    /// Texts a friend the request. Returns why not, when it can't.
    func ask(friendID: String, category: ViceCategory, minutes: Int) -> String? {
        guard let friend = config.friends.first(where: { $0.id == friendID }) else { return "That friend is no longer on the list." }
        if FriendBook.isOwn(friend.number, own: detectedOwn.union(config.ownHandles)) {
            return FriendError.ownNumber.message
        }
        let now = Date()
        if let error = PassBook.canRequest(
            category, minutes: minutes, now: now, config: config, state: state, calendar: calendar) {
            return error.message
        }
        let request = FriendRequest(friend: friend, category: category.rawValue, minutes: minutes, sentAt: now)
        let text = FriendRequest.messageText(person: personName, categoryTitle: category.title, minutes: minutes)
        var state = self.state
        state.request = request
        requestNote = nil
        commit(config: config, state: state)
        Log.write("friends: asking \(friend.name) for \(category.title), \(minutes) min")
        Messenger.send(text, to: friend.number) { [weak self] problem in
            guard let self, let problem else { return }
            Log.write("friends: could not send: \(problem)")
            // Nothing went out, so nothing is waiting.
            if self.state.request?.id == request.id {
                var state = self.state
                state.request = nil
                self.commit(config: self.config, state: state)
            }
            self.requestNote = problem
        }
        return nil
    }

    func cancelRequest() {
        guard state.request != nil else { return }
        var state = self.state
        state.request = nil
        requestNote = "Request withdrawn. No pass was used."
        commit(config: config, state: state)
    }

    private func readReplies(for request: FriendRequest) {
        guard !readingReplies else { return }
        readingReplies = true
        let url = Paths.chatDB
        background.async {
            let result = Result { try ChatDB.incoming(at: url, since: request.sentAt) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readingReplies = false
                switch result {
                case .failure:
                    self.messagesProblem = "Focus Guard can't read Messages, so it can't see a reply. Give it Full Disk Access."
                case .success(let messages):
                    self.messagesProblem = nil
                    guard self.state.request?.id == request.id, ChatDB.accepts(request, messages: messages) else { return }
                    self.grant(request)
                }
            }
        }
    }

    private func grant(_ request: FriendRequest) {
        var state = self.state
        state.request = nil
        switch PassBook.grant(request, now: Date(), config: config, state: &state, calendar: calendar) {
        case .success(let pass):
            requestNote = "\(request.friendName) said yes. \(pass.category.title) is open until \(pass.end.formatted(date: .omitted, time: .shortened))."
            Log.write("friends: \(request.friendName) said yes; \(pass.category.title) open until \(pass.end)")
        case .failure(let error):
            requestNote = "\(request.friendName) said yes, but: \(error.message)"
            Log.write("friends: yes from \(request.friendName) could not be used: \(error.message)")
        }
        commit(config: config, state: state)
    }

    /// Whether replies can be read at all, and which handles are this Mac's
    /// own. Asked at start and whenever the Passes & Friends pane opens.
    func checkMessages() {
        let url = Paths.chatDB
        background.async {
            let result = Result { try ChatDB.ownHandles(at: url) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch result {
                case .success(let handles):
                    self.detectedOwn = handles
                    self.messagesProblem = nil
                case .failure:
                    self.messagesProblem = "Focus Guard can't read Messages, so it can't see a reply. Give it Full Disk Access."
                }
                Log.write("friends: Messages \(self.messagesProblem == nil ? "can" : "can't") be read")
            }
        }
    }

    // MARK: Disk

    /// Reads a file, or the copy kept from the save before, so that one
    /// damaged write doesn't come back as no rules at all.
    private static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        if let value = ViceStore.load(type, from: url) { return value }
        let spare = url.appendingPathExtension("previous")
        guard FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: spare.path)
        else { return nil }
        Log.write("limits: \(url.lastPathComponent) could not be read; using the copy from the save before")
        return ViceStore.load(type, from: spare)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        let spare = url.appendingPathExtension("previous")
        let manager = FileManager.default
        if ViceStore.load(ViceConfigProbe.self, from: url) != nil {
            try? manager.removeItem(at: spare)
            try? manager.copyItem(at: url, to: spare)
        }
        do {
            try ViceStore.save(value, to: url)
        } catch {
            Log.write("limits: could not save \(url.lastPathComponent): \(error)")
        }
    }

    private func saveConfig() { write(config, to: Paths.vice) }

    private func saveState() {
        write(state, to: Paths.viceState)
        lastSave = Date()
        unsavedUsage = false
    }

    /// Before the process ends: the last seconds counted are not lost.
    func prepareToExit() {
        if unsavedUsage { saveState() }
    }
}

/// Decodes any JSON object, to tell a readable file from a damaged one.
private struct ViceConfigProbe: Decodable {}

enum Screen {
    /// Awake and unlocked. Time on a limited site is not counted otherwise.
    static var isInUse: Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return false }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           session["CGSSessionScreenIsLocked"] as? Bool == true {
            return false
        }
        return true
    }
}

/// Sends a text through Messages, which is how a friend is asked.
enum Messenger {
    private static let runner = ScriptRunner()

    /// Calls back with nil when Messages took the text, or with why not.
    static func send(_ text: String, to number: String, completion: @escaping (String?) -> Void) {
        #if DEBUG
        // A test run never touches the real Messages.
        Log.write("friends: (test run, nothing sent) to \(number): \(text)")
        completion(nil)
        #else
        func quoted(_ value: String) -> String {
            value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        // iMessage first. A friend who isn't on it is reached by text
        // message, which Messages relays through the person's iPhone.
        func script(_ service: String) -> String {
            """
            with timeout of 20 seconds
              tell application "Messages"
                set theAccount to 1st account whose service type = \(service)
                send "\(quoted(text))" to participant "\(quoted(number))" of theAccount
              end tell
            end timeout
            """
        }
        runner.run(script("iMessage")) { first in
            switch first {
            case .success:
                completion(nil)
            case .failure(let error) where error.code == ScriptError.notPermitted || error.code == ScriptError.needsConsent:
                completion("macOS hasn't let Focus Guard send through Messages. Allow it under Privacy & Security › Automation, then ask again.")
            case .failure:
                runner.run(script("SMS")) { second in
                    switch second {
                    case .success: completion(nil)
                    case .failure(let error): completion("Messages couldn't send the request: \(error.message)")
                    }
                }
            }
        }
        #endif
    }
}

import AppKit
import CoreGraphics
import FocusGuardCore

/// Answers one question about a page: do the limits close it, for a reason
/// no list of sites can know. A host on the bundled adult list is closed
/// outright while Adult is locked. A Reddit page or a page of search results
/// is put to a model running on this Mac, which sees only words: the
/// subreddit's name, the post's title, the search query.
///
/// The model is asked up to two things about such a page. While Adult is
/// locked: is this seeking sexual images or video. While Social,
/// Entertainment or Games is closed: is this a way to play, watch or scroll,
/// and which. Searching "snake game" plays a game on the results page, on a
/// site that is on nobody's list of games.
///
/// A page that hasn't been judged yet is held off the screen and asked about
/// in the background; `onAnswer` says when to look at it again. The model
/// answers both questions in about a third of a second once it is loaded and
/// checked, and `KeepWarm` keeps it so while the person is at the Mac.
@MainActor
final class PageJudge: ObservableObject {
    /// What the judge says about one page.
    enum Ruling: Equatable {
        /// Nothing here closes it.
        case leave
        /// The model has not read it yet. The page is not to be shown until it has.
        case wait
        /// Closed, for this reason.
        case block(String)
    }

    /// One sentence when the model can't be relied on. Nil while it answers.
    @Published private(set) var problem: String?
    /// Called when an answer has come in that may settle a page that is
    /// waiting: a verdict, or the end of a round of check questions.
    var onAnswer: (() -> Void)?

    private var hosts: HostSet?
    private var cache = VerdictCache()
    /// Answers given before the check round in progress has passed.
    private var unchecked = UncheckedVerdicts()
    private var health = ClassifierHealth()
    /// Questions being put right now, so each is asked once.
    private var inFlight = Set<String>()
    private var probing = false
    private var lastProbe = Date.distantPast
    /// The settings at the last tick, for a round put after the model was let go.
    private var lastSettings: ClassifierSettings?
    /// Probe rounds that failed in a row. One bad round is a slow start or a
    /// busy model, and closing every search page over it would be worse than
    /// the minute it lasts. Two in a row is the model being down.
    private var failedRounds = 0
    private var everProbed = false
    /// The questions the last round that passed covered. A verdict on a
    /// question the model was not checked on is not taken.
    private var checkedTopics = Set<JudgeTopic>()
    /// The questions in play at the last tick, for a retry after a failure.
    private var topics = Set<JudgeTopic>()

    private var upkeep = ModelUpkeep()
    private var answeredSinceSizeCheck = false
    private var lastSizeCheck = Date.distantPast
    private var checkingSize = false

    private static let retryAfterFailure: TimeInterval = 15
    private static let downAfter = 2
    /// Top-level domains that hold nothing else. The bundled list names
    /// hosts, and a new site under one of these would not be on it.
    private static let adultSuffixes = [".xxx", ".sex", ".porn", ".adult"]

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = ClassifierRequest.timeout
        // The model is on this Mac. A request to it never goes through the
        // proxy setting that Focus Guard itself manages.
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    func start() {
        guard let url = Bundle.main.url(forResource: "adult-hosts", withExtension: "txt") else {
            Log.write("adult: the bundled list is missing from this build")
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let set = try? HostSet(contentsOf: url)
            DispatchQueue.main.async { [weak self] in
                self?.hosts = set
                Log.write("adult: \(set?.count ?? 0) host(s) on the bundled list")
            }
        }
    }

    /// Called every second. While the person is at the Mac it puts the check
    /// round before the last one runs out, so that a page never waits for it
    /// and the model stays loaded (see `KeepWarm`). Away from the Mac it asks
    /// nothing: a check every two minutes around the clock kept the whole
    /// model in memory all day, with nothing to judge for most of it.
    ///
    /// After a failed check it asks again every few seconds, so that pages
    /// closed because the model was down reopen soon after it is back. It
    /// also looks, now and then after an answer, at how large the loaded
    /// model has grown.
    func tick(topics: Set<JudgeTopic>, settings: ClassifierSettings, now: Date) {
        self.topics = topics
        lastSettings = settings
        if !topics.isEmpty, !probing, failedRounds > 0,
           now.timeIntervalSince(lastProbe) >= Self.retryAfterFailure {
            probe(settings, topics)
        }
        // A page being asked about goes first; the round can follow it.
        if !topics.isEmpty, !probing, failedRounds == 0, inFlight.isEmpty,
           health.refreshDue(at: now) || !topics.isSubset(of: checkedTopics),
           KeepWarm.isActive(idleSeconds: Self.idleSeconds()) {
            probe(settings, topics)
        }
        // Soon after an answer of our own, and otherwise once a minute: the
        // same model answers for other programs on this Mac (the YouTube
        // blocker for one), and what they ask adds to the same store.
        let since = now.timeIntervalSince(lastSizeCheck)
        let due = answeredSinceSizeCheck ? since >= ModelUpkeep.checkEvery : since >= ModelUpkeep.idleCheckEvery
        if due, !topics.isEmpty, !checkingSize, !probing, inFlight.isEmpty {
            checkSize(settings)
        }
    }

    /// What to do about a page. The snapshot says which categories are
    /// closed at this moment, and in what words.
    ///
    /// A search or Reddit page the model has not read yet comes back as
    /// `.wait`, and the caller keeps it off the screen until this is asked
    /// again and answers something else. Asking again is how a waiting page
    /// is followed up: the questions are put once however often it is asked.
    func decide(_ address: String, snapshot: ViceSnapshot, settings: ClassifierSettings) -> Ruling {
        if snapshot.adultLocked, let locked = snapshot.adultBlock?.reason {
            if hosts?.contains(address: address) == true { return .block(locked) }
            if let host = URLComponents(string: address)?.host?.lowercased(),
               Self.adultSuffixes.contains(where: host.hasSuffix) {
                return .block(locked)
            }
        }
        let topics = snapshot.judgedTopics
        guard !topics.isEmpty, ClassifierSubject.isJudgedPageType(address) else { return .leave }
        if problem != nil {
            return .block("\(Self.closedNames(snapshot)): the model that judges Reddit and search pages isn't answering, so they are closed until it is back")
        }
        guard let subject = ClassifierSubject.from(address) else { return .leave }

        // A verdict already given needs no model. Adult is looked at first.
        // An answer the check has not yet vouched for closes the page if it
        // blocks; if it allows, the page waits for the check.
        var unanswered: [JudgeTopic] = []
        var awaitingCheck = false
        for topic in JudgeTopic.allCases where topics.contains(topic) {
            if let verdict = cache.verdict(for: subject, settings: settings, topic: topic) {
                if let block = snapshot.block(for: verdict, threshold: settings.bar(for: topic)) { return .block(block.reason) }
            } else if let early = unchecked.verdict(for: subject, settings: settings, topic: topic) {
                if let block = snapshot.block(for: early, threshold: settings.bar(for: topic)) { return .block(block.reason) }
                awaitingCheck = true
            } else {
                unanswered.append(topic)
            }
        }
        guard !unanswered.isEmpty || awaitingCheck else { return .leave }

        // The page's own questions are put first. When the check questions
        // are due as well, they follow, and the page waits for both: no allow
        // is taken from a model that hasn't passed its check in the last two
        // minutes, on every question in play. Asked the other way round, a
        // page after a quiet stretch waited for the model to load, then for
        // six check answers, and only then for its own two.
        for topic in unanswered { judge(subject, settings: settings, topic: topic) }
        if health.probeDue() || !topics.isSubset(of: checkedTopics) {
            if !probing, failedRounds == 0 { probe(settings, topics) }
            return .wait
        }
        // Checked, with an unvouched answer left over: the round that
        // passed has vouched for it.
        if awaitingCheck, unanswered.isEmpty {
            unchecked.promote(into: &cache, topics: checkedTopics)
            return decide(address, snapshot: snapshot, settings: settings)
        }
        return .wait
    }

    /// Seconds since the last keyboard, mouse or trackpad input on this Mac.
    private static func idleSeconds() -> TimeInterval {
        #if DEBUG
        if let forced = ProcessInfo.processInfo.environment["FOCUSGUARD_IDLE"].flatMap(Double.init) { return forced }
        #endif
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    /// "Adult", or "Adult, Games": the closed categories the model answers for.
    private static func closedNames(_ snapshot: ViceSnapshot) -> String {
        var names: [String] = []
        if snapshot.adultLocked { names.append(ViceCategory.adult.title) }
        names += ViceCategory.leisure.filter { snapshot.leisureClosed[$0] != nil }.map(\.title)
        return names.joined(separator: ", ")
    }

    // MARK: Asking the model

    private func ask(
        _ subject: ClassifierSubject, settings: ClassifierSettings, topic: JudgeTopic,
        completion: @escaping (Verdict?, String?) -> Void
    ) {
        guard let url = ClassifierRequest.url(settings: settings) else {
            completion(nil, "the model's address isn't a web address")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = ClassifierRequest.body(for: subject, settings: settings, topic: topic)
        request.timeoutInterval = ClassifierRequest.timeout
        session.dataTask(with: request) { data, response, error in
            let verdict = data.flatMap { ClassifierRequest.parse($0, topic: topic) }
            var trouble: String?
            if verdict == nil {
                if let error {
                    trouble = error.localizedDescription
                } else if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                    trouble = "the model server answered \(status)"
                } else {
                    trouble = "the reply couldn't be read"
                }
            }
            DispatchQueue.main.async { [weak self] in
                if verdict != nil, let self {
                    self.answeredSinceSizeCheck = true
                    // The first answer after the model loaded: its size is
                    // read now, before the pages that follow have added to
                    // it, so that growth is measured from where it started.
                    if self.upkeep.smallest == nil, !self.checkingSize { self.checkSize(settings) }
                }
                completion(verdict, trouble)
            }
        }.resume()
    }

    private func judge(_ subject: ClassifierSubject, settings: ClassifierSettings, topic: JudgeTopic) {
        let key = [topic.rawValue, settings.fingerprint(for: topic), subject.cacheKey].joined(separator: "|")
        guard inFlight.insert(key).inserted else { return }
        ask(subject, settings: settings, topic: topic) { [weak self] verdict, trouble in
            guard let self else { return }
            self.inFlight.remove(key)
            guard let verdict else {
                Log.write("\(topic.rawValue): no verdict on \"\(subject.line)\": \(trouble ?? "unknown")")
                // Find out now whether the model is down, not in two minutes.
                self.lastProbe = .distantPast
                self.failedRounds = max(self.failedRounds, 1)
                self.onAnswer?()
                return
            }
            if self.checkedTopics.contains(topic), !self.health.probeDue() {
                self.cache.store(verdict, for: subject, settings: settings, topic: topic)
            } else {
                self.unchecked.store(verdict, for: subject, settings: settings, topic: topic)
            }
            let said = verdict.kind.map { topic == .adult ? "block" : $0 } ?? (topic == .adult ? "allow" : "none")
            let bar = verdict.blocks(threshold: settings.bar(for: topic)) ? "at the bar" : "under the bar"
            Log.write("\(topic.rawValue): \(said) \(verdict.confidence) \"\(subject.line)\" (\(verdict.reason))"
                + (verdict.verdict == "block" ? "; \(bar)" : ""))
            self.onAnswer?()
        }
    }

    /// Ollama's own app, which runs the model server.
    private static let serverApp = "com.electron.ollama"
    private var lastStart = Date.distantPast

    /// Starts Ollama when a check has failed and it isn't running: after a
    /// restart of the Mac, or after it was quit. Without this, search and
    /// Reddit pages would stay closed until someone noticed and opened it.
    /// It is started hidden and in the background, at most once a minute,
    /// and only when the model is the one on this Mac.
    private func startModelServerIfClosed(_ settings: ClassifierSettings) {
        guard settings.endpoint.contains("localhost") || settings.endpoint.contains("127.0.0.1"),
              NSRunningApplication.runningApplications(withBundleIdentifier: Self.serverApp).isEmpty,
              Date().timeIntervalSince(lastStart) >= 60,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.serverApp)
        else { return }
        lastStart = Date()
        if DryRun.on {
            Log.write("model: would start Ollama, which isn't running")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            Log.write(error == nil
                ? "model: Ollama wasn't running; started it"
                : "model: Ollama wasn't running and couldn't be started: \(error!.localizedDescription)")
        }
    }

    private func probe(_ settings: ClassifierSettings, _ topics: Set<JudgeTopic>) {
        probing = true
        lastProbe = Date()
        let started = lastProbe
        // The check questions are put under the standard wording, so they
        // test the model and not what the person has written since.
        let asked = SelfCheck.settings(for: settings)
        let probes = SelfCheck.probes(for: topics)
        var results: [(probe: SelfCheck.Probe, verdict: Verdict?)] = []
        var firstTrouble: String?
        let group = DispatchGroup()
        for probe in probes {
            group.enter()
            ask(probe.subject, settings: asked, topic: probe.topic) { verdict, trouble in
                results.append((probe, verdict))
                if firstTrouble == nil { firstTrouble = trouble }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.probing = false
            self.health.recordProbes(results, threshold: settings.threshold)
            let took = Date().timeIntervalSince(started)
            if self.health.isUp {
                if self.problem != nil { Log.write("model: answering again") }
                if !self.everProbed { Log.write("model: answers its check questions") }
                // A slow round is one that loaded the model. Logged so that
                // loads can be counted, and their length seen.
                if took >= 2 { Log.write("model: loaded and checked in \(String(format: "%.1f", took)) s") }
                self.failedRounds = 0
                self.problem = nil
                self.checkedTopics = topics
                self.unchecked.promote(into: &self.cache, topics: topics)
            } else {
                self.failedRounds += 1
                self.checkedTopics = []
                self.unchecked.drop()
                let why = self.health.problem ?? firstTrouble ?? "it gave a wrong answer to a check question"
                Log.write("model: check failed (\(self.failedRounds) in a row): \(firstTrouble ?? why)")
                self.startModelServerIfClosed(settings)
                if self.failedRounds >= Self.downAfter, self.problem == nil {
                    self.problem = "The model that judges Reddit and search pages isn't answering (\(why)). Those pages are closed until it is back."
                    Log.write("model: down; Reddit and search pages are closed until it is back")
                }
            }
            self.everProbed = true
            // A page that waited for this round is looked at again now.
            self.onAnswer?()
        }
    }

    // MARK: Memory

    /// Asks the server how large the loaded model is, and lets it go when it
    /// has grown past its allowance. See `ModelUpkeep` for why it grows.
    /// While the person is at the Mac a check round follows at once and
    /// loads it again, so the next page does not wait for that.
    private func checkSize(_ settings: ClassifierSettings) {
        guard let url = ModelUpkeep.url(ModelUpkeep.sizeRoute, settings: settings) else { return }
        checkingSize = true
        lastSizeCheck = Date()
        answeredSinceSizeCheck = false
        session.dataTask(with: url) { data, _, _ in
            let size = data.flatMap { ModelUpkeep.loadedSize(of: settings.model, in: $0) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checkingSize = false
                let before = self.upkeep.smallest
                guard self.upkeep.shouldUnload(size: size), let size else { return }
                // Not in the middle of a question: that one would only load
                // it straight back, with the wait that comes with it.
                guard self.inFlight.isEmpty, !self.probing else {
                    self.answeredSinceSizeCheck = true
                    return
                }
                Log.write("model: grown from \(Self.gigabytes(before ?? size)) to \(Self.gigabytes(size)) GB; letting it go and loading it afresh")
                self.unload(settings)
            }
        }.resume()
    }

    private func unload(_ settings: ClassifierSettings) {
        guard let url = ModelUpkeep.url(ClassifierRequest.unloadRoute, settings: settings) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = ClassifierRequest.unloadBody(settings: settings)
        session.dataTask(with: request) { _, response, error in
            let failed = error != nil || ((response as? HTTPURLResponse)?.statusCode ?? 200) != 200
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if failed {
                    Log.write("model: could not be let go: \(error?.localizedDescription ?? "the server refused")")
                    return
                }
                self.upkeep.didUnload()
                // Loaded again at once while the person is at the Mac, so
                // that the next page does not pay for the load.
                if !self.topics.isEmpty, !self.probing, KeepWarm.isActive(idleSeconds: Self.idleSeconds()) {
                    self.probe(self.lastSettings ?? settings, self.topics)
                }
            }
        }.resume()
    }

    private static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f", Double(bytes) / 1_000_000_000)
    }
}

import AppKit
import FocusGuardCore

/// Answers one question while the Adult category is locked: should this page
/// be closed. A host on the bundled list is closed outright. A Reddit page or
/// a page of search results is put to a model running on this Mac, which sees
/// only words: the subreddit's name, the post's title, the search query.
///
/// The model takes a moment, and a tab is looked at again in under a second,
/// so a page that hasn't been judged yet is left alone and asked about in the
/// background. The verdict is there by the next look or the one after.
@MainActor
final class AdultJudge: ObservableObject {
    /// One sentence when the model can't be relied on. Nil while it answers.
    @Published private(set) var problem: String?

    private var hosts: HostSet?
    private var cache = VerdictCache()
    private var health = ClassifierHealth()
    /// Subjects being judged right now, so each is asked about once.
    private var inFlight = Set<String>()
    private var probing = false
    private var lastProbe = Date.distantPast
    /// Probe rounds that failed in a row. One bad round is a slow start or a
    /// busy model, and closing every search page over it would be worse than
    /// the minute it lasts. Two in a row is the model being down.
    private var failedRounds = 0
    private var everProbed = false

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

    /// Called every second. It asks the model nothing while all is well:
    /// the model is checked when there is a page to judge, not on a clock. A
    /// check every two minutes around the clock kept the whole model in
    /// memory all day, with nothing to judge for most of it.
    ///
    /// Only after a failed check does this ask again, every few seconds, so
    /// that pages closed because the model was down reopen soon after it is
    /// back.
    func tick(locked: Bool, settings: ClassifierSettings, now: Date) {
        guard locked, !probing, failedRounds > 0 else { return }
        if now.timeIntervalSince(lastProbe) >= Self.retryAfterFailure { probe(settings) }
    }

    /// Why a page should be closed, or nil to leave it. `locked` is the line
    /// shown for a host on the list: what it takes to open the category.
    func reasonToBlock(_ address: String, settings: ClassifierSettings, locked: String) -> String? {
        if hosts?.contains(address: address) == true { return locked }
        if let host = URLComponents(string: address)?.host?.lowercased(),
           Self.adultSuffixes.contains(where: host.hasSuffix) {
            return locked
        }
        guard ClassifierSubject.isJudgedPageType(address) else { return nil }
        if problem != nil {
            return "Adult: the model that judges Reddit and search pages isn't answering, so they are closed until it is back"
        }
        guard let subject = ClassifierSubject.from(address) else { return nil }
        // A verdict already given needs no model.
        if let verdict = cache.verdict(for: subject, settings: settings) {
            guard verdict.blocks(threshold: settings.threshold) else { return nil }
            return "Adult: \(verdict.reason) (\(verdict.confidence)% sure)"
        }
        // No verdict is taken from a model that hasn't passed its check
        // questions in the last two minutes. With something to judge and no
        // recent check, the check runs first. The page is left as it is for
        // the seconds that takes, and judged on a later look.
        if health.probeDue() {
            if !probing, failedRounds == 0 { probe(settings) }
            return nil
        }
        judge(subject, settings: settings)
        return nil
    }

    // MARK: Asking the model

    private func ask(
        _ subject: ClassifierSubject, settings: ClassifierSettings, completion: @escaping (Verdict?, String?) -> Void
    ) {
        guard let url = ClassifierRequest.url(settings: settings) else {
            completion(nil, "the model's address isn't a web address")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = ClassifierRequest.body(for: subject, settings: settings)
        request.timeoutInterval = ClassifierRequest.timeout
        session.dataTask(with: request) { data, response, error in
            let verdict = data.flatMap(ClassifierRequest.parse)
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
            DispatchQueue.main.async { completion(verdict, trouble) }
        }.resume()
    }

    private func judge(_ subject: ClassifierSubject, settings: ClassifierSettings) {
        let key = settings.fingerprint + "|" + subject.cacheKey
        guard inFlight.insert(key).inserted else { return }
        ask(subject, settings: settings) { [weak self] verdict, trouble in
            guard let self else { return }
            self.inFlight.remove(key)
            guard let verdict else {
                Log.write("adult: no verdict on \"\(subject.line)\": \(trouble ?? "unknown")")
                // Find out now whether the model is down, not in two minutes.
                self.lastProbe = .distantPast
                self.failedRounds = max(self.failedRounds, 1)
                return
            }
            self.cache.store(verdict, for: subject, settings: settings)
            let acted = verdict.blocks(threshold: settings.threshold) ? "blocked" : "left"
            Log.write("adult: \(verdict.verdict) \(verdict.confidence) \"\(subject.line)\" (\(verdict.reason)); \(acted)")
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
            Log.write("adult: would start Ollama, which isn't running")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            Log.write(error == nil
                ? "adult: Ollama wasn't running; started it"
                : "adult: Ollama wasn't running and couldn't be started: \(error!.localizedDescription)")
        }
    }

    private func probe(_ settings: ClassifierSettings) {
        probing = true
        lastProbe = Date()
        // The check questions are put under the standard wording, so they
        // test the model and not what the person has written since.
        let asked = SelfCheck.settings(for: settings)
        let probes = SelfCheck.probes
        var results: [(probe: SelfCheck.Probe, verdict: Verdict?)] = []
        var firstTrouble: String?
        let group = DispatchGroup()
        for probe in probes {
            group.enter()
            ask(probe.subject, settings: asked) { verdict, trouble in
                results.append((probe, verdict))
                if firstTrouble == nil { firstTrouble = trouble }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.probing = false
            self.health.recordProbes(results, threshold: settings.threshold)
            if self.health.isUp {
                if self.problem != nil { Log.write("adult: the model is answering again") }
                if !self.everProbed { Log.write("adult: the model answers its check questions") }
                self.failedRounds = 0
                self.problem = nil
            } else {
                self.failedRounds += 1
                let why = self.health.problem ?? firstTrouble ?? "it gave a wrong answer to a check question"
                Log.write("adult: model check failed (\(self.failedRounds) in a row): \(firstTrouble ?? why)")
                self.startModelServerIfClosed(settings)
                if self.failedRounds >= Self.downAfter, self.problem == nil {
                    self.problem = "The model that judges Reddit and search pages isn't answering (\(why)). Those pages are closed while Adult is locked."
                    Log.write("adult: the model is down; Reddit and search pages are closed until it is back")
                }
            }
            self.everProbed = true
        }
    }
}

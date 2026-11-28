import Foundation

/// What the local model is asked about for one page: a Reddit community, a
/// Reddit post's title, or a search. Only text that is in the page's address
/// is used. The page itself, its pictures and its video are never looked at.
public struct ClassifierSubject: Equatable, Hashable, Sendable {
    public enum Source: String, Sendable {
        case redditSubreddit, redditPost, redditSearch, google, bing, duckduckgo
    }

    public enum Kind: String, Sendable {
        case web, images, videos
    }

    public let source: Source
    /// The kind of search. Nil for a Reddit community or post.
    public let kind: Kind?
    /// The subreddit name ("r/aww"), the post's title words, or the query, as
    /// a person would read it.
    public let text: String
    /// The community a Reddit post or search is in ("r/aww"), which the model
    /// is told alongside the title or query. Nil otherwise.
    public let community: String?

    /// Longest text handed to the model. Real titles and queries are shorter;
    /// the cap keeps a pasted essay from filling the model's context.
    public static let maxTextLength = 300

    public init(source: Source, kind: Kind? = nil, text: String, community: String? = nil) {
        self.source = source
        self.kind = kind
        self.text = text
        self.community = community
    }

    /// One line handed to the model, such as "Reddit community: r/AskHistorians"
    /// or "Google image search: red pandas".
    public var line: String {
        switch source {
        case .redditSubreddit:
            return "Reddit community: \(text)"
        case .redditPost:
            if let community { return "Reddit post in \(community) titled: \(text)" }
            return "Reddit post titled: \(text)"
        case .redditSearch:
            let name = kind == .images || kind == .videos ? "Reddit image and video search" : "Reddit search"
            if let community { return "\(name) in \(community): \(text)" }
            return "\(name): \(text)"
        case .google:
            return "Google \(kindWord) search: \(text)"
        case .bing:
            return "Bing \(kindWord) search: \(text)"
        case .duckduckgo:
            return "DuckDuckGo \(kindWord) search: \(text)"
        }
    }

    /// Two subjects with the same key get the same verdict. Case is ignored:
    /// Reddit names and search engines ignore it, so it changes nothing about
    /// what the page shows.
    public var cacheKey: String {
        [source.rawValue, kind?.rawValue ?? "", community?.lowercased() ?? "", text.lowercased()]
            .joined(separator: "\u{1F}")
    }

    private var kindWord: String {
        switch kind ?? .web {
        case .web: return "web"
        case .images: return "image"
        case .videos: return "video"
        }
    }
}

extension ClassifierSubject {
    /// The subject of a page, or nil for every page that is not a Reddit
    /// community, post or search, or a search-results page.
    public static func from(_ address: String) -> ClassifierSubject? {
        guard let page = WebAddress(address) else { return nil }
        if page.isOn("reddit.com") { return reddit(page) }
        if let images = googleSearchHost(page.host) { return google(page, imagesHost: images) }
        if page.isOn("bing.com") { return bing(page) }
        if page.isOn("duckduckgo.com") { return duckDuckGo(page) }
        return nil
    }

    /// True for any Reddit page and any search-results page, whether or not a
    /// subject can be read from it. While the model is down these pages are
    /// blocked outright, since nothing can judge them.
    public static func isJudgedPageType(_ address: String) -> Bool {
        guard let page = WebAddress(address) else { return false }
        if page.isOn("reddit.com") || page.isOn("redd.it") { return true }
        if googleSearchHost(page.host) != nil { return ["/search", "/imgres"].contains(page.path.lowercased()) }
        if page.isOn("bing.com") { return bingKinds[page.path.lowercased()] != nil }
        if page.isOn("duckduckgo.com") {
            return duckDuckGoPaths.contains(page.path.lowercased()) && page.value("q") != nil
        }
        return false
    }

    // MARK: Reddit

    private static func reddit(_ page: WebAddress) -> ClassifierSubject? {
        let parts = page.segments
        guard let first = parts.first?.lowercased() else { return nil }
        if first == "search" { return redditSearch(page, community: nil) }
        guard first == "r", parts.count >= 2, let name = subredditName(parts[1]) else { return nil }
        let community = "r/" + name
        let wholeCommunity = ClassifierSubject(source: .redditSubreddit, text: community)
        guard parts.count >= 3 else { return wholeCommunity }

        switch parts[2].lowercased() {
        case "search":
            // A search inside a community names it, unless the search was
            // widened to all of Reddit. With no query there is nothing to
            // judge but the community the page belongs to.
            let widened = ["0", "off", "false"].contains(page.value("restrict_sr")?.lowercased() ?? "")
            return redditSearch(page, community: widened ? nil : community) ?? wholeCommunity
        case "comments":
            // /r/<sub>/comments/<id>/<slug>. The newer comment permalink,
            // /r/<sub>/comments/<id>/comment/<comment id>, carries no title.
            guard parts.count >= 5,
                  !(parts.count >= 6 && parts[4].lowercased() == "comment"),
                  let title = cleaned(parts[4].replacingOccurrences(of: "_", with: " ")
                                              .replacingOccurrences(of: "-", with: " "))
            else { return wholeCommunity }
            return ClassifierSubject(source: .redditPost, text: title, community: community)
        default:
            return wholeCommunity
        }
    }

    private static func redditSearch(_ page: WebAddress, community: String?) -> ClassifierSubject? {
        guard let query = page.value("q").flatMap(cleaned) else { return nil }
        let kind: Kind = page.value("type")?.lowercased() == "media" ? .images : .web
        return ClassifierSubject(source: .redditSearch, kind: kind, text: query, community: community)
    }

    /// Subreddit names are letters, digits and underscores; "a+b" combines
    /// several into one page.
    private static func subredditName(_ raw: String) -> String? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_+")
        guard !raw.isEmpty, raw.count <= 200, raw.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return raw
    }

    // MARK: Search engines

    /// For google.<tld>, google.co.<tld> and google.com.<tld>, and their
    /// images. subdomain: whether it is the images host. Nil for any other
    /// host, including Google's other products (mail., docs., maps., news.).
    private static func googleSearchHost(_ host: String) -> Bool? {
        var labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let images = labels.first == "images"
        if images { labels.removeFirst() }
        guard labels.first == "google", let tld = labels.last,
              tld.count >= 2, tld.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return nil }
        switch labels.count {
        case 2: return images
        case 3 where labels[1] == "co" || labels[1] == "com": return images
        default: return nil
        }
    }

    private static func google(_ page: WebAddress, imagesHost: Bool) -> ClassifierSubject? {
        let path = page.path.lowercased()
        guard path == "/search" || path == "/imgres",
              let query = page.value("q").flatMap(cleaned)
        else { return nil }
        var kind = Kind.web
        if imagesHost || path == "/imgres" {
            kind = .images
        } else {
            switch (page.value("tbm"), page.value("udm")) {
            case ("isch", _), (_, "2"): kind = .images
            case ("vid", _), (_, "7"): kind = .videos
            default: kind = .web
            }
        }
        return ClassifierSubject(source: .google, kind: kind, text: query)
    }

    private static let bingKinds: [String: Kind] = [
        "/search": .web, "/images/search": .images, "/videos/search": .videos,
    ]

    private static func bing(_ page: WebAddress) -> ClassifierSubject? {
        guard let kind = bingKinds[page.path.lowercased()],
              let query = page.value("q").flatMap(cleaned)
        else { return nil }
        return ClassifierSubject(source: .bing, kind: kind, text: query)
    }

    /// The results page lives at the root, and at /html and /lite for the
    /// versions without scripts.
    private static let duckDuckGoPaths: Set<String> = ["", "/html", "/lite"]

    private static func duckDuckGo(_ page: WebAddress) -> ClassifierSubject? {
        guard duckDuckGoPaths.contains(page.path.lowercased()),
              let query = page.value("q").flatMap(cleaned)
        else { return nil }
        let tabs = [page.value("ia"), page.value("iax")].compactMap { $0?.lowercased() }
        let kind: Kind = tabs.contains("images") ? .images : tabs.contains("videos") ? .videos : .web
        return ClassifierSubject(source: .duckduckgo, kind: kind, text: query)
    }

    // MARK: Text

    /// Collapses whitespace, drops control characters, trims, and caps the
    /// length. Nil when nothing readable is left.
    static func cleaned(_ raw: String) -> String? {
        let visible = String(String.UnicodeScalarView(raw.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) ? " " : $0
        }))
        let words = visible.split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return nil }
        var text = words.joined(separator: " ")
        if text.count > maxTextLength {
            text = String(text.prefix(maxTextLength)).trimmingCharacters(in: .whitespaces)
        }
        return text
    }
}

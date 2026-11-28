import XCTest
@testable import FocusGuardCore

final class ClassifierSubjectTests: XCTestCase {
    /// Each address and the line the model would be handed, or nil for a page
    /// that has no subject.
    let table: [(address: String, line: String?)] = [
        // Reddit communities, under any Reddit host.
        ("https://www.reddit.com/r/AskHistorians/", "Reddit community: r/AskHistorians"),
        ("https://reddit.com/r/aww", "Reddit community: r/aww"),
        ("https://old.reddit.com/r/aww/top/?t=week", "Reddit community: r/aww"),
        ("https://new.reddit.com/r/aww/wiki/index", "Reddit community: r/aww"),
        ("https://np.reddit.com/r/aww/about/", "Reddit community: r/aww"),
        ("https://de.reddit.com/r/aww", "Reddit community: r/aww"),
        ("https://www.reddit.com/r/aww/s/AbC123", "Reddit community: r/aww"),
        ("https://www.reddit.com/r/pics+aww/", "Reddit community: r/pics+aww"),
        ("http://www.reddit.com/R/aww", "Reddit community: r/aww"),
        // Posts: the title words, and the community they are in.
        ("https://www.reddit.com/r/aww/comments/abc123/my_cat_learned_to_open_doors/",
         "Reddit post in r/aww titled: my cat learned to open doors"),
        ("https://old.reddit.com/r/aww/comments/abc123/my-cat_learned--to_open_doors/def456/",
         "Reddit post in r/aww titled: my cat learned to open doors"),
        ("https://www.reddit.com/r/aww/comments/abc123/", "Reddit community: r/aww"),
        ("https://www.reddit.com/r/aww/comments/abc123/comment/def456/", "Reddit community: r/aww"),
        ("https://www.reddit.com/r/aww/comments/abc123/___/", "Reddit community: r/aww"),
        // Reddit searches, across Reddit or inside one community.
        ("https://www.reddit.com/search/?q=cute+cats", "Reddit search: cute cats"),
        ("https://www.reddit.com/search?q=cute%20cats&type=link", "Reddit search: cute cats"),
        ("https://www.reddit.com/search/?q=cute+cats&type=media", "Reddit image and video search: cute cats"),
        ("https://www.reddit.com/r/aww/search/?q=kittens&restrict_sr=1", "Reddit search in r/aww: kittens"),
        ("https://old.reddit.com/r/aww/search?q=kittens&restrict_sr=on", "Reddit search in r/aww: kittens"),
        ("https://www.reddit.com/r/aww/search?q=kittens", "Reddit search in r/aww: kittens"),
        ("https://www.reddit.com/r/aww/search?q=kittens&restrict_sr=0", "Reddit search: kittens"),
        ("https://www.reddit.com/r/aww/search?q=", "Reddit community: r/aww"),
        // Reddit pages with nothing to judge.
        ("https://www.reddit.com/", nil),
        ("https://www.reddit.com/?feed=home", nil),
        ("https://www.reddit.com/user/someone/", nil),
        ("https://www.reddit.com/u/someone", nil),
        ("https://www.reddit.com/settings", nil),
        ("https://www.reddit.com/search/?q=", nil),
        ("https://www.reddit.com/search/?q=+++", nil),
        ("https://redd.it/abc123", nil),
        ("https://i.redd.it/abc123.jpg", nil),
        ("https://www.reddit.com/r/", nil),
        ("https://www.reddit.com/r/bad-name!/", nil),
        // Google web, image and video searches, on any country's host.
        ("https://www.google.com/search?q=red+pandas", "Google web search: red pandas"),
        ("https://google.com/search?q=red%20pandas&hl=en", "Google web search: red pandas"),
        ("https://www.google.co.uk/search?q=red+pandas", "Google web search: red pandas"),
        ("https://www.google.com.au/search?q=red+pandas", "Google web search: red pandas"),
        ("https://www.google.de/search?q=rote+pandas", "Google web search: rote pandas"),
        ("https://www.google.com/search?q=red+pandas&tbm=isch", "Google image search: red pandas"),
        ("https://www.google.com/search?q=red+pandas&udm=2", "Google image search: red pandas"),
        ("https://www.google.com/search?q=red+pandas&tbm=vid", "Google video search: red pandas"),
        ("https://www.google.com/search?q=red+pandas&udm=7", "Google video search: red pandas"),
        ("https://www.google.com/search?q=red+pandas&tbm=nws", "Google web search: red pandas"),
        ("https://www.google.com/search?q=red+pandas&udm=14", "Google web search: red pandas"),
        ("https://images.google.com/search?q=red+pandas", "Google image search: red pandas"),
        ("https://images.google.co.jp/search?q=red+pandas", "Google image search: red pandas"),
        ("https://www.google.com/imgres?q=red+pandas&imgurl=x", "Google image search: red pandas"),
        ("https://www.google.com/search/?q=red+pandas", "Google web search: red pandas"),
        // Google pages that are not searches, and Google's other products.
        ("https://www.google.com/", nil),
        ("https://www.google.com/search?q=", nil),
        ("https://www.google.com/search?hl=en", nil),
        ("https://www.google.com/imgres?imgurl=x", nil),
        ("https://www.google.com/maps/search/red+pandas", nil),
        ("https://www.google.com/maps?q=red+pandas", nil),
        ("https://www.google.com/url?q=https://example.com", nil),
        ("https://mail.google.com/mail/u/0/#search/red+pandas", nil),
        ("https://mail.google.com/search?q=red+pandas", nil),
        ("https://docs.google.com/search?q=red+pandas", nil),
        ("https://maps.google.com/search?q=red+pandas", nil),
        ("https://accounts.google.com/search?q=red+pandas", nil),
        ("https://news.google.com/search?q=red+pandas", nil),
        ("https://google.com.evil.test/search?q=red+pandas", nil),
        ("https://notgoogle.com/search?q=red+pandas", nil),
        // Bing.
        ("https://www.bing.com/search?q=red+pandas&form=QBLH", "Bing web search: red pandas"),
        ("https://www.bing.com/images/search?q=red+pandas", "Bing image search: red pandas"),
        ("https://www.bing.com/videos/search?q=red+pandas", "Bing video search: red pandas"),
        ("https://www.bing.com/search?q=", nil),
        ("https://www.bing.com/maps?q=red+pandas", nil),
        ("https://www.bing.com/", nil),
        // DuckDuckGo.
        ("https://duckduckgo.com/?q=red+pandas", "DuckDuckGo web search: red pandas"),
        ("https://duckduckgo.com/?q=red+pandas&ia=web", "DuckDuckGo web search: red pandas"),
        ("https://duckduckgo.com/?q=red+pandas&iax=images&ia=images", "DuckDuckGo image search: red pandas"),
        ("https://duckduckgo.com/?q=red+pandas&iax=videos&ia=videos", "DuckDuckGo video search: red pandas"),
        ("https://html.duckduckgo.com/html/?q=red+pandas", "DuckDuckGo web search: red pandas"),
        ("https://duckduckgo.com/html?q=red+pandas", "DuckDuckGo web search: red pandas"),
        ("https://duckduckgo.com/", nil),
        ("https://duckduckgo.com/?q=", nil),
        ("https://duckduckgo.com/settings?q=red+pandas", nil),
        // Query text: "+" and escapes decoded, whitespace collapsed.
        ("https://www.google.com/search?q=caf%C3%A9+%26+cr%C3%AApes", "Google web search: café & crêpes"),
        ("https://www.google.com/search?q=++red%0A%09pandas++", "Google web search: red pandas"),
        ("https://www.google.com/search?q=1%2B1", "Google web search: 1+1"),
        ("https://www.google.com/search?q=100%+sure", "Google web search: 100% sure"),
        ("https://www.google.com/search?q=first&q=second", "Google web search: first"),
        // Not web pages, and other sites.
        ("ftp://www.google.com/search?q=red+pandas", nil),
        ("file:///Users/me/search?q=red+pandas", nil),
        ("about:blank", nil),
        ("chrome://newtab/", nil),
        ("", nil),
        ("www.google.com/search?q=red+pandas", nil),
        ("https://example.com/search?q=red+pandas", nil),
        ("https://www.youtube.com/results?search_query=red+pandas", nil),
    ]

    func testTable() {
        for (address, line) in table {
            XCTAssertEqual(ClassifierSubject.from(address)?.line, line, address)
        }
    }

    func testFields() throws {
        let post = try XCTUnwrap(ClassifierSubject.from("https://www.reddit.com/r/aww/comments/abc/my_cat/"))
        XCTAssertEqual(post.source, .redditPost)
        XCTAssertNil(post.kind)
        XCTAssertEqual(post.text, "my cat")
        XCTAssertEqual(post.community, "r/aww")

        let community = try XCTUnwrap(ClassifierSubject.from("https://www.reddit.com/r/aww"))
        XCTAssertEqual(community.source, .redditSubreddit)
        XCTAssertNil(community.kind)
        XCTAssertEqual(community.text, "r/aww")
        XCTAssertNil(community.community)

        let search = try XCTUnwrap(ClassifierSubject.from("https://www.bing.com/images/search?q=Red+Pandas"))
        XCTAssertEqual(search.source, .bing)
        XCTAssertEqual(search.kind, .images)
        XCTAssertEqual(search.text, "Red Pandas", "the query is kept as typed")

        let redditSearch = try XCTUnwrap(ClassifierSubject.from("https://www.reddit.com/search?q=x"))
        XCTAssertEqual(redditSearch.kind, .web)
    }

    func testLongQueriesAreCapped() throws {
        let long = String(repeating: "word ", count: 200)
        let subject = try XCTUnwrap(ClassifierSubject.from("https://www.google.com/search?q=" + long.replacingOccurrences(of: " ", with: "+")))
        XCTAssertLessThanOrEqual(subject.text.count, ClassifierSubject.maxTextLength)
        XCTAssertFalse(subject.text.hasSuffix(" "))
        XCTAssertTrue(subject.text.hasPrefix("word word"))
    }

    func testCacheKeyIgnoresCaseButNotSourceKindOrCommunity() throws {
        let a = try XCTUnwrap(ClassifierSubject.from("https://www.reddit.com/r/AskHistorians"))
        let b = try XCTUnwrap(ClassifierSubject.from("https://old.reddit.com/r/askhistorians/"))
        XCTAssertEqual(a.cacheKey, b.cacheKey)

        let web = try XCTUnwrap(ClassifierSubject.from("https://www.google.com/search?q=pandas"))
        let images = try XCTUnwrap(ClassifierSubject.from("https://www.google.com/search?q=pandas&udm=2"))
        let bing = try XCTUnwrap(ClassifierSubject.from("https://www.bing.com/search?q=pandas"))
        XCTAssertNotEqual(web.cacheKey, images.cacheKey)
        XCTAssertNotEqual(web.cacheKey, bing.cacheKey)

        let inAww = try XCTUnwrap(ClassifierSubject.from("https://www.reddit.com/r/aww/search?q=cats"))
        let inPics = try XCTUnwrap(ClassifierSubject.from("https://www.reddit.com/r/pics/search?q=cats"))
        XCTAssertNotEqual(inAww.cacheKey, inPics.cacheKey)
    }

    func testJudgedPageTypes() {
        let judged = [
            "https://www.reddit.com/",
            "https://www.reddit.com/user/someone",
            "https://www.reddit.com/settings",
            "https://old.reddit.com/r/aww",
            "https://redd.it/abc123",
            "https://i.redd.it/abc123.jpg",
            "https://www.google.com/search?q=",
            "https://www.google.com/search?q=red+pandas",
            "https://www.google.co.uk/search",
            "https://images.google.com/search?q=x",
            "https://www.google.com/imgres?imgurl=x",
            "https://www.bing.com/search?q=",
            "https://www.bing.com/images/search?q=x",
            "https://www.bing.com/videos/search",
            "https://duckduckgo.com/?q=",
            "https://html.duckduckgo.com/html/?q=x",
        ]
        for address in judged {
            XCTAssertTrue(ClassifierSubject.isJudgedPageType(address), address)
        }
        let notJudged = [
            "https://www.google.com/",
            "https://www.google.com/maps/search/x",
            "https://mail.google.com/mail/u/0/",
            "https://docs.google.com/search?q=x",
            "https://www.bing.com/",
            "https://www.bing.com/maps?q=x",
            "https://duckduckgo.com/",
            "https://example.com/search?q=x",
            "https://notreddit.com/r/aww",
            "https://reddit.com.evil.test/r/aww",
            "ftp://www.reddit.com/r/aww",
            "about:blank",
            "",
        ]
        for address in notJudged {
            XCTAssertFalse(ClassifierSubject.isJudgedPageType(address), address)
        }
    }

    /// Every page with a subject is a judged page type, so a page is never
    /// judged while the model is up but waved through while it is down.
    func testEverySubjectIsAJudgedPageType() {
        for (address, line) in table where line != nil {
            XCTAssertTrue(ClassifierSubject.isJudgedPageType(address), address)
        }
    }
}

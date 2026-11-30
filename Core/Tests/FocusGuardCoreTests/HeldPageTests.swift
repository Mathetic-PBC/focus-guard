import XCTest
@testable import FocusGuardCore

final class HeldPageTests: XCTestCase {
    let page = URL(fileURLWithPath: "/Users/someone/Library/Application Support/FocusGuard/checking.html")

    func testAHeldAddressGivesBackThePageItCameFrom() {
        let searches = [
            "https://www.google.com/search?q=snake+game&oq=snake&sourceid=chrome&ie=UTF-8",
            "https://www.google.com/search?q=100%25+cotton+%23hashtag&udm=2",
            "https://www.reddit.com/r/gaming/comments/abc123/a_title_with_ünïcode/",
            "https://duckduckgo.com/?q=a b\"c#frag&ia=images",
            "http://www.bing.com/search?q=caf%C3%A9",
        ]
        for original in searches {
            let held = HeldPage.address(holdPage: page, original: original)
            XCTAssertTrue(held.hasPrefix("file:///Users/someone/Library/Application%20Support/FocusGuard/checking.html#"), held)
            let fragment = held.split(separator: "#", maxSplits: 1)[1]
            XCTAssertFalse(fragment.contains("#"), "nothing in the held address can end the fragment early")
            XCTAssertFalse(fragment.contains("\t") || fragment.contains("\n"))
            XCTAssertEqual(HeldPage.original(from: held, holdPage: page), original)
        }
    }

    func testOnlyTheHoldingPageWithAWebAddressCounts() {
        let held = HeldPage.address(holdPage: page, original: "https://www.google.com/search?q=x")
        // Another file, or the block page, is not a held tab.
        XCTAssertNil(HeldPage.original(from: held.replacingOccurrences(of: "checking.html", with: "blocked.html"), holdPage: page))
        XCTAssertNil(HeldPage.original(from: "https://example.com/checking.html#https%3A%2F%2Fx.com", holdPage: page))
        // No fragment, an empty one, or one that is not a web address: nothing to go back to.
        XCTAssertNil(HeldPage.original(from: page.absoluteString, holdPage: page))
        XCTAssertNil(HeldPage.original(from: page.absoluteString + "#", holdPage: page))
        XCTAssertNil(HeldPage.original(from: page.absoluteString + "#file%3A%2F%2F%2Fetc%2Fpasswd", holdPage: page))
        XCTAssertNil(HeldPage.original(from: page.absoluteString + "#javascript%3Aalert(1)", holdPage: page))
        XCTAssertNil(HeldPage.original(from: page.absoluteString + "#not%20an%20address", holdPage: page))
        // An ordinary page is not one either.
        XCTAssertNil(HeldPage.original(from: "https://www.google.com/search?q=x#top", holdPage: page))
    }

    func testTheHoldingPageIsRecognisedHoweverItsPathIsWritten() {
        let original = "https://www.google.com/search?q=x"
        let escaped = HeldPage.address(holdPage: page, original: original).split(separator: "#", maxSplits: 1)[1]
        // A browser may report the space in the folder's name either way.
        let spaced = "file:///Users/someone/Library/Application Support/FocusGuard/checking.html#\(escaped)"
        XCTAssertEqual(HeldPage.original(from: spaced, holdPage: page), original)
        XCTAssertTrue(HeldPage.isHoldPage(page.absoluteString, holdPage: page))
        XCTAssertTrue(HeldPage.isHoldPage(page.absoluteString + "#anything", holdPage: page))
        XCTAssertFalse(HeldPage.isHoldPage("file:///Users/someone/Library/Application%20Support/FocusGuard/blocked.html", holdPage: page))
        XCTAssertFalse(HeldPage.isHoldPage("https://example.com/", holdPage: page))
    }
}

import XCTest
@testable import FocusGuardCore

final class ViceImportTests: XCTestCase {
    let discord = AppRef(bundleID: "com.hnc.Discord", name: "Discord")
    let netflix = ViceItem(id: "netflix", name: "netflix.com", category: .entertainment, sites: ["netflix.com"])
    let tv = ViceItem(id: "tv", name: "TV", category: .entertainment, apps: [AppRef(bundleID: "com.apple.TV", name: "TV")])
    let feed = ViceItem(id: "feed", name: "X feed", sites: ["x.com/home"], limitMinutes: 15)

    var config = ViceConfig()

    override func setUp() {
        config = ViceConfig(
            social: CategoryRules(limitMinutes: 30),
            entertainment: CategoryRules(limitMinutes: 0),
            games: CategoryRules(limitMinutes: 0),
            adultOn: true,
            items: [netflix, tv, feed])
    }

    func decode(_ json: String) -> Result<ViceProposal, ImportError> {
        ViceImport.decode(encoded: ViceImport.base64URL(Data(json.utf8)))
    }

    func proposal(_ json: String, file: StaticString = #filePath, line: UInt = #line) -> ViceProposal {
        switch decode(json) {
        case .success(let proposal): return proposal
        case .failure(let error):
            XCTFail("could not decode: \(error.message)", file: file, line: line)
            return ViceProposal()
        }
    }

    func plan(_ json: String) -> ImportPlan { ViceImport.plan(proposal(json), config: config) }

    func part(_ plan: ImportPlan, _ category: ViceCategory) -> ImportPlan.Part? {
        plan.parts.first { $0.category == category }
    }

    // MARK: Reading

    func testDecodesTheFullForm() {
        let json = """
            {"v":1,"categories":{"social":{"sites":["instagram.com"],"apps":[{"bundleID":"com.hnc.Discord","name":"Discord"}],"limitMinutes":30},
             "games":{"sites":["poki.com"]}},
             "other":[{"name":"X feed","sites":["x.com/home","x.com/explore","x.com/search"],"limitMinutes":15}]}
            """
        let result = proposal(json)
        XCTAssertEqual(result.groups[.social], ViceProposal.Group(sites: ["instagram.com"], apps: [discord], limitMinutes: 30))
        XCTAssertEqual(result.groups[.games]?.sites, ["poki.com"])
        XCTAssertNil(result.groups[.entertainment])
        XCTAssertEqual(result.other, [ViceProposal.Standalone(
            name: "X feed", sites: ["x.com/home", "x.com/explore", "x.com/search"], limitMinutes: 15)])
    }

    func testEveryFieldIsOptional() {
        XCTAssertEqual(proposal("{}"), ViceProposal())
        XCTAssertEqual(proposal(#"{"v":1,"categories":{"social":{}}}"#).groups[.social], ViceProposal.Group())
        XCTAssertEqual(proposal(#"{"other":[{}]}"#).other, [ViceProposal.Standalone(name: "")])
        XCTAssertNil(proposal(#"{"categories":{"social":{"limitMinutes":null}}}"#).groups[.social]?.limitMinutes)
    }

    func testReadsTheLink() throws {
        let encoded = ViceImport.base64URL(Data(#"{"v":1,"categories":{"games":{"sites":["poki.com"]}}}"#.utf8))
        let url = try XCTUnwrap(URL(string: "focusguard://import?d=\(encoded)"))
        guard case .success(let result) = ViceImport.decode(link: url) else { return XCTFail("link not read") }
        XCTAssertEqual(result.groups[.games]?.sites, ["poki.com"])
        XCTAssertEqual(ViceImport.decode(link: URL(string: "focusguard://import")!), .failure(.empty))
        XCTAssertEqual(ViceImport.decode(link: URL(string: "focusguard://import?d=")!), .failure(.empty))
    }

    func testBase64URLWithAndWithoutPadding() {
        // "{}" is "e30" unpadded, "e30=" padded.
        XCTAssertEqual(ViceImport.data(fromBase64URL: "e30"), Data("{}".utf8))
        XCTAssertEqual(ViceImport.data(fromBase64URL: "e30="), Data("{}".utf8))
        // "-" and "_" stand for "+" and "/".
        let bytes = Data([0xfb, 0xff, 0xbf])
        XCTAssertEqual(ViceImport.base64URL(bytes), "-_-_")
        XCTAssertEqual(ViceImport.data(fromBase64URL: "-_-_"), bytes)
        XCTAssertNil(ViceImport.data(fromBase64URL: "e30!"))
        XCTAssertNil(ViceImport.data(fromBase64URL: "e"))
    }

    func testRefusesMalformed() {
        XCTAssertEqual(ViceImport.decode(encoded: ""), .failure(.empty))
        XCTAssertEqual(ViceImport.decode(encoded: "not base64!"), .failure(.notEncoded))
        XCTAssertEqual(decode("not json"), .failure(.malformed))
        XCTAssertEqual(decode("[1,2]"), .failure(.malformed))
        XCTAssertEqual(decode(#"{"categories":{"social":{"sites":"instagram.com"}}}"#), .failure(.malformed))
        XCTAssertEqual(decode(#"{"categories":{"social":{"limitMinutes":"30"}}}"#), .failure(.malformed))
        XCTAssertEqual(decode(#"{"categories":{"social":{"apps":["Discord"]}}}"#), .failure(.malformed))
        XCTAssertEqual(decode(#"{"v":"1"}"#), .failure(.malformed))
    }

    func testRefusesAnotherVersion() {
        XCTAssertEqual(decode(#"{"v":2,"categories":{}}"#), .failure(.version(2)))
        XCTAssertEqual(decode(#"{"v":0}"#), .failure(.version(0)))
        XCTAssertTrue(ImportError.version(2).message.contains("format 2"))
    }

    func testRefusesOversize() {
        let many = (0..<501).map { "\"site\($0).com\"" }.joined(separator: ",")
        XCTAssertEqual(decode(#"{"categories":{"games":{"sites":[\#(many)]}}}"#), .failure(.tooMany(501)))
        let enough = (0..<500).map { "\"site\($0).com\"" }.joined(separator: ",")
        guard case .success = decode(#"{"categories":{"games":{"sites":[\#(enough)]}}}"#) else {
            return XCTFail("500 entries are allowed")
        }

        let long = String(repeating: "a", count: ViceImport.maxBytes)
        XCTAssertEqual(decode(#"{"other":[{"name":"\#(long)"}]}"#), .failure(.tooLarge))
        XCTAssertEqual(ViceImport.decode(json: Data(repeating: 0x20, count: ViceImport.maxBytes + 1)), .failure(.tooLarge))
        // Text too long to be 64 KB of JSON is refused before it is decoded.
        XCTAssertEqual(ViceImport.decode(encoded: String(repeating: "A", count: 100_000)), .failure(.tooLarge))
    }

    // MARK: Planning

    func testAddsOneItemPerSiteAndApp() {
        let result = plan(#"{"categories":{"social":{"sites":["Instagram.com","https://www.reddit.com/"],"apps":[{"bundleID":"com.hnc.Discord","name":"Discord"}]}}}"#)
        let social = part(result, .social)
        XCTAssertEqual(social?.newSites, ["instagram.com", "reddit.com"])
        XCTAssertEqual(social?.newApps, [discord])
        XCTAssertEqual(result.edits.count, 3)
        let items = result.edits.compactMap { planned -> ViceItem? in
            if case .addItem(let item) = planned.edit { return item }
            return nil
        }
        XCTAssertEqual(items.map(\.name), ["instagram.com", "reddit.com", "Discord"])
        XCTAssertEqual(items.map(\.sites), [["instagram.com"], ["reddit.com"], []])
        XCTAssertEqual(items.map(\.apps), [[], [], [discord]])
        XCTAssertTrue(items.allSatisfy { $0.category == .social && $0.limitMinutes == nil && $0.cliffs.isEmpty })
        XCTAssertTrue(result.edits.allSatisfy { $0.direction == .tighter && !$0.waits })
    }

    func testSkipsWhatIsAlreadyThere() {
        let result = plan(#"{"categories":{"entertainment":{"sites":["netflix.com","www.netflix.com/","hulu.com"],"apps":[{"bundleID":"com.apple.TV","name":"TV"}]}}}"#)
        let part = part(result, .entertainment)
        XCTAssertEqual(part?.presentSites, ["netflix.com"])
        XCTAssertEqual(part?.presentApps.map(\.bundleID), ["com.apple.TV"])
        XCTAssertEqual(part?.newSites, ["hulu.com"])
        XCTAssertEqual(part?.newApps, [])
        XCTAssertEqual(part?.rejected, [])
        XCTAssertEqual(result.edits.count, 1)
    }

    func testSomethingInAnotherCategoryIsNotAddedTwice() {
        let result = plan(#"{"categories":{"social":{"sites":["netflix.com","x.com/home"],"apps":[{"bundleID":"com.apple.tv","name":"TV"}]}}}"#)
        let social = part(result, .social)
        XCTAssertEqual(social?.newSites, [])
        XCTAssertEqual(social?.newApps, [])
        XCTAssertEqual(social?.rejected.map(\.text), ["netflix.com", "x.com/home", "TV"])
        XCTAssertTrue(social?.rejected[0].reason.contains("under Entertainment") ?? false)
        XCTAssertTrue(social?.rejected[1].reason.contains("in X feed, under Other") ?? false)
        XCTAssertFalse(result.hasChanges)
    }

    func testDeduplicatesWithinTheProposal() {
        let result = plan(#"""
            {"categories":{
              "social":{"sites":["reddit.com","REDDIT.com","reddit.com/"],"apps":[{"bundleID":"com.hnc.Discord","name":"Discord"},{"bundleID":"com.hnc.discord","name":"Discord"}]},
              "games":{"sites":["reddit.com","poki.com"],"apps":[{"bundleID":"com.hnc.Discord","name":"Discord"}]}},
             "other":[{"name":"Shop","sites":["amazon.com","amazon.com"]},{"name":"shop","sites":["ebay.com"]}]}
            """#)
        XCTAssertEqual(part(result, .social)?.newSites, ["reddit.com"])
        XCTAssertEqual(part(result, .social)?.newApps.count, 1)
        XCTAssertEqual(part(result, .social)?.rejected, [])
        XCTAssertEqual(part(result, .games)?.newSites, ["poki.com"])
        XCTAssertEqual(part(result, .games)?.rejected.map(\.text), ["reddit.com", "Discord"])
        XCTAssertTrue(part(result, .games)?.rejected.allSatisfy { $0.reason.contains("under Social") } ?? false)
        XCTAssertEqual(result.newOther.map(\.name), ["Shop"])
        XCTAssertEqual(result.newOther.first?.sites, ["amazon.com"])
        XCTAssertEqual(result.edits.count, 4)
    }

    func testReportsInvalidSites() {
        let result = plan(#"{"categories":{"games":{"sites":["poki.com","not a site","localhost:8080","","nodot",".com"]}}}"#)
        let games = part(result, .games)
        XCTAssertEqual(games?.newSites, ["poki.com", "localhost"])
        XCTAssertEqual(games?.rejected.map(\.text), ["not a site", "(blank)", "nodot", ".com"])
        XCTAssertTrue(games?.rejected.allSatisfy { $0.reason.hasPrefix("Not a site") } ?? false)
    }

    func testValidatesBundleIDs() {
        XCTAssertTrue(ViceImport.isBundleID("com.hnc.Discord"))
        XCTAssertTrue(ViceImport.isBundleID("org.whispersystems.signal-desktop"))
        XCTAssertTrue(ViceImport.isBundleID("com.apple.Image_Capture"))
        XCTAssertFalse(ViceImport.isBundleID("Discord"))
        XCTAssertFalse(ViceImport.isBundleID("com.hnc.Discord; rm"))
        XCTAssertFalse(ViceImport.isBundleID("com..hnc"))
        XCTAssertFalse(ViceImport.isBundleID(".com.hnc"))
        XCTAssertFalse(ViceImport.isBundleID("com.hnc."))
        XCTAssertFalse(ViceImport.isBundleID("com/hnc/Discord"))
        XCTAssertFalse(ViceImport.isBundleID("cöm.hnc.Discord"))
        XCTAssertFalse(ViceImport.isBundleID(""))

        let result = plan(#"""
            {"categories":{"games":{"apps":[
              {"bundleID":"com.valvesoftware.steam","name":"Steam"},
              {"bundleID":"Steam","name":"Steam 2"},
              {"name":"No ID"},
              {"bundleID":"com.mathetic.FocusGuard","name":"Focus Guard"},
              {"bundleID":"com.apple.finder","name":"Finder"},
              {"bundleID":"com.apple.systempreferences","name":"System Settings"},
              {"bundleID":"com.apple.Chess"}]}}}
            """#)
        let games = part(result, .games)
        XCTAssertEqual(games?.newApps, [
            AppRef(bundleID: "com.valvesoftware.steam", name: "Steam"),
            AppRef(bundleID: "com.apple.Chess", name: "com.apple.Chess"),
        ])
        XCTAssertEqual(games?.rejected.map(\.text), ["Steam 2", "No ID", "Focus Guard", "Finder", "System Settings"])
    }

    func testAdultLimitIsIgnored() {
        let result = plan(#"{"categories":{"adult":{"sites":["example-adult.com"],"limitMinutes":60}}}"#)
        let adult = part(result, .adult)
        XCTAssertNil(adult?.limit)
        XCTAssertEqual(adult?.newSites, ["example-adult.com"])
        XCTAssertEqual(adult?.rejected.map(\.text), ["60 min a day"])
        XCTAssertFalse(result.edits.contains { if case .setCategoryLimit = $0.edit { return true } else { return false } })

        let zero = plan(#"{"categories":{"adult":{"limitMinutes":0}}}"#)
        XCTAssertEqual(part(zero, .adult)?.rejected, [])
        XCTAssertFalse(zero.hasChanges)
    }

    func testLimitDirection() {
        // Social is at 30.
        let lower = plan(#"{"categories":{"social":{"limitMinutes":20}}}"#)
        XCTAssertEqual(part(lower, .social)?.limit, ImportPlan.LimitChange(from: 30, to: 20, direction: .tighter))
        XCTAssertEqual(lower.edits.map(\.edit), [.setCategoryLimit(.social, 20)])
        XCTAssertEqual(lower.waitingCount, 0)

        let higher = plan(#"{"categories":{"social":{"limitMinutes":45}}}"#)
        XCTAssertEqual(part(higher, .social)?.limit?.direction, .looser)
        XCTAssertEqual(higher.edits.first?.delay, ViceEdits.looseningDelay)
        XCTAssertEqual(higher.waitingCount, 1)

        let same = plan(#"{"categories":{"social":{"limitMinutes":30}}}"#)
        XCTAssertNil(part(same, .social)?.limit)
        XCTAssertFalse(same.hasChanges)

        // A first limit where there was none is tighter.
        config.social.limitMinutes = nil
        let first = plan(#"{"categories":{"social":{"limitMinutes":30}}}"#)
        XCTAssertEqual(part(first, .social)?.limit, ImportPlan.LimitChange(from: nil, to: 30, direction: .tighter))

        // Out of range, or below an item's own limit, is refused with the reason.
        let wild = plan(#"{"categories":{"social":{"limitMinutes":5000}},"other":[]}"#)
        XCTAssertNil(part(wild, .social)?.limit)
        XCTAssertEqual(part(wild, .social)?.rejected.first?.reason, "A limit is between 0 and 1440 minutes a day.")
        config.items.append(ViceItem(id: "ig", name: "Instagram", category: .social, sites: ["instagram.com"], limitMinutes: 20))
        config.social.limitMinutes = 60
        let below = plan(#"{"categories":{"social":{"limitMinutes":10}}}"#)
        XCTAssertNil(part(below, .social)?.limit)
        XCTAssertTrue(part(below, .social)?.rejected.first?.reason.contains("Instagram") ?? false)
    }

    func testAdditionsComeBeforeLimits() {
        config.social.limitMinutes = nil
        let result = plan(#"{"categories":{"social":{"limitMinutes":30,"sites":["instagram.com"]}}}"#)
        XCTAssertEqual(result.edits.count, 2)
        if case .addItem = result.edits[0].edit {} else { XCTFail("the site comes first") }
        XCTAssertEqual(result.edits[1].edit, .setCategoryLimit(.social, 30))
    }

    func testOtherItems() {
        let result = plan(#"""
            {"other":[
              {"name":"X feed","sites":["x.com/home"],"limitMinutes":15},
              {"name":"Shopping","sites":["amazon.com","bad site"],"apps":[{"bundleID":"com.amazon.app","name":"Amazon"}],"limitMinutes":20},
              {"name":"  ","sites":["ebay.com"]},
              {"name":"Empty","sites":["bad site"]},
              {"name":"Too long","sites":["etsy.com"],"limitMinutes":2000},
              {"name":"Count only","sites":["news.ycombinator.com"]}]}
            """#)
        XCTAssertEqual(result.presentOther, ["X feed"])
        XCTAssertEqual(result.newOther.map(\.name), ["Shopping", "Count only"])
        let shopping = result.newOther[0]
        XCTAssertNil(shopping.category)
        XCTAssertEqual(shopping.sites, ["amazon.com"])
        XCTAssertEqual(shopping.apps, [AppRef(bundleID: "com.amazon.app", name: "Amazon")])
        XCTAssertEqual(shopping.limitMinutes, 20)
        XCTAssertEqual(result.rejectedOther.map(\.text), ["Shopping: bad site", "(no name)", "Empty: bad site", "Empty", "Too long"])
        // One with a limit is tighter. One without only counts time, which
        // changes nothing about what is blocked, and applies at once either way.
        XCTAssertEqual(result.edits.map(\.direction), [.tighter, .neutral])
        XCTAssertEqual(result.waitingCount, 0)
    }

    func testUnknownCategoriesAreReported() {
        let result = plan(#"{"categories":{"news":{"sites":["cnn.com"]},"games":{"sites":["poki.com"]}}}"#)
        XCTAssertEqual(result.unknownCategories, ["news"])
        XCTAssertEqual(result.rejectedCount, 1)
        XCTAssertEqual(result.newSiteCount, 1)
    }

    func testNothingNew() {
        let result = plan(#"{"categories":{"entertainment":{"sites":["netflix.com"],"limitMinutes":0}},"other":[{"name":"X feed","sites":["x.com/home"]}]}"#)
        XCTAssertFalse(result.hasChanges)
        XCTAssertEqual(result.rejectedCount, 0)
    }

    /// Applying the plan through the ledger does what it said, and a second
    /// look afterwards finds nothing left to add.
    func testPlanAppliesThroughTheLedger() {
        let result = plan(#"""
            {"categories":{"social":{"sites":["instagram.com"],"limitMinutes":45},"games":{"apps":[{"bundleID":"com.apple.Chess","name":"Chess"}]}},
             "other":[{"name":"Shopping","sites":["amazon.com"],"limitMinutes":20}]}
            """#)
        var profiles: [Profile] = []
        var state = ViceState()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var waited: [PendingEdit] = []
        for planned in result.edits {
            switch ViceEdits.submit(planned.edit, now: now, config: &config, profiles: &profiles, state: &state) {
            case .success(.applied): XCTAssertFalse(planned.waits)
            case .success(.waiting(let pending)):
                XCTAssertTrue(planned.waits)
                waited.append(pending)
            default: XCTFail("unexpected outcome for \(planned.summary)")
            }
        }
        XCTAssertEqual(waited.map(\.summary), ["Social limit: 30 min → 45 min"])
        XCTAssertEqual(config.social.limitMinutes, 30)
        XCTAssertEqual(config.items(in: .social).map(\.sites), [["instagram.com"]])
        XCTAssertEqual(config.items(in: .games).map(\.name), ["Chess"])
        XCTAssertEqual(config.items.filter { $0.category == nil }.map(\.name), ["X feed", "Shopping"])

        let again = ViceImport.plan(proposal(#"""
            {"categories":{"social":{"sites":["instagram.com"]},"games":{"apps":[{"bundleID":"com.apple.Chess","name":"Chess"}]}},
             "other":[{"name":"Shopping","sites":["amazon.com"],"limitMinutes":20}]}
            """#), config: config)
        XCTAssertFalse(again.hasChanges)
    }

    /// A payload built by Tools/config-page's page, by the same code the page
    /// runs (see test_config_page.py, which checks it builds exactly this).
    func testDecodesWhatTheSetupPageBuilds() {
        let fromPage = "eyJ2IjoxLCJjYXRlZ29yaWVzIjp7InNvY2lhbCI6eyJzaXRlcyI6WyJpbnN0YWdyYW0uY29tIiwibGlua2VkaW4uY29tL2ZlZWQiLCJleGFtcGxlLm9yZyJdLCJhcHBzIjpbeyJidW5kbGVJRCI6ImNvbS5obmMuRGlzY29yZCIsIm5hbWUiOiJEaXNjb3JkIn1dLCJsaW1pdE1pbnV0ZXMiOjMwfSwiZ2FtZXMiOnsic2l0ZXMiOlsiZ29vZ2xlLmNvbS9sb2dvcyIsInBva2kuY29tIl0sImFwcHMiOlt7ImJ1bmRsZUlEIjoiY29tLmFwcGxlLkNoZXNzIiwibmFtZSI6IkNoZXNzIn1dfSwiYWR1bHQiOnsic2l0ZXMiOlsiZXhhbXBsZS1hZHVsdC5jb20iXX19LCJvdGhlciI6W3sibmFtZSI6IlggZmVlZCIsInNpdGVzIjpbInguY29tL2hvbWUiLCJ4LmNvbS9leHBsb3JlIiwieC5jb20vc2VhcmNoIl0sImxpbWl0TWludXRlcyI6MTV9XX0"
        guard case .success(let proposal) = ViceImport.decode(link: URL(string: "focusguard://import?d=\(fromPage)")!) else {
            return XCTFail("the page's payload did not decode")
        }
        XCTAssertEqual(proposal.groups[.social], ViceProposal.Group(
            sites: ["instagram.com", "linkedin.com/feed", "example.org"], apps: [discord], limitMinutes: 30))
        XCTAssertEqual(proposal.groups[.games], ViceProposal.Group(
            sites: ["google.com/logos", "poki.com"], apps: [AppRef(bundleID: "com.apple.Chess", name: "Chess")]))
        XCTAssertEqual(proposal.groups[.adult]?.sites, ["example-adult.com"])
        XCTAssertNil(proposal.groups[.entertainment])
        XCTAssertEqual(proposal.other.first?.name, "X feed")
        XCTAssertEqual(proposal.other.first?.limitMinutes, 15)

        config.social.limitMinutes = nil
        let result = ViceImport.plan(proposal, config: config)
        XCTAssertEqual(result.newSiteCount, 6)
        XCTAssertEqual(result.newAppCount, 2)
        XCTAssertEqual(result.presentOther, ["X feed"])
        XCTAssertEqual(result.rejectedCount, 0)
    }
}

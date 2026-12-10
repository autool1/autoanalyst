@testable import AutoAnalystCore
import XCTest

final class ArchiveTests: XCTestCase {
    func testRoundTripAndMerge() throws {
        let profile = ThesisProfile(name: "Value")
        let archive = ResearchArchive(profiles: [profile], notes: ["AAA": "Watch margins"], watchlist: ["AAA", "BBB"],
                                      portfolio: PaperPortfolio(positions: [PaperPosition(ticker: "AAA", shares: 5)]))
        let decoded = try ResearchArchive.decode(archive.encoded())
        var profiles: [ThesisProfile] = [profile], hyps: [SavedHypothesis] = [], notes = ["AAA": "Old note"], watch = ["BBB"]
        var portfolio = PaperPortfolio(), rules: [AlertRule] = []
        let s = decoded.merge(profiles: &profiles, hypotheses: &hyps, notes: &notes, watchlist: &watch, portfolio: &portfolio, alertRules: &rules)
        XCTAssertEqual(s.profiles, 0)                                  // same id already present
        XCTAssertEqual(watch, ["BBB", "AAA"])
        XCTAssertTrue(notes["AAA"]!.contains("Old note") && notes["AAA"]!.contains("Watch margins"))
        XCTAssertTrue(s.portfolioReplaced)
        XCTAssertEqual(portfolio.positions.first?.ticker, "AAA")
        // A single exported profile is accepted too.
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let single = try ResearchArchive.decode(e.encode(ThesisProfile(name: "Solo")))
        XCTAssertEqual(single.profiles?.first?.name, "Solo")
        XCTAssertThrowsError(try ResearchArchive.decode(Data("{\"hello\": 1}".utf8)))
    }

    func testCSVEscaping() {
        let csv = CSV.make(header: ["A", "B"], rows: [["x,y", "say \"hi\""]])
        XCTAssertEqual(csv, "A,B\r\n\"x,y\",\"say \"\"hi\"\"\"\r\n")
    }
}

final class AppLinkTests: XCTestCase {
    func testParsesEveryKindAndRoundTrips() throws {
        let id = UUID()
        let links: [AppLink] = [.company("AAPL"), .company("BRK-B"), .ask("Which banks look cheap? 50% & up"), .addToWatchlist("MSFT"),
                                .hypothesis(id), .notes("NVDA"), .brief, .search("apple inc")]
        for l in links {
            XCTAssertEqual(AppLink(url: l.url), l, l.url.absoluteString)
        }
        XCTAssertEqual(AppLink.company("AAPL").url.absoluteString, "autoanalyst://company/AAPL")
        XCTAssertEqual(AppLink(url: URL(string: "AUTOANALYST://Company/aapl")!), .company("AAPL"))
        XCTAssertEqual(AppLink(url: URL(string: "autoanalyst://watchlist/add/tsla")!), .addToWatchlist("TSLA"))
        XCTAssertEqual(AppLink(url: URL(string: "autoanalyst://ask?q=%20hello%20")!), .ask("hello"))
    }

    func testRejectsMalformedLinks() {
        for s in ["https://company/AAPL", "autoanalyst://company", "autoanalyst://company/%3Cscript%3E", "autoanalyst://ask",
                  "autoanalyst://ask?q=%20", "autoanalyst://watchlist/remove/AAPL", "autoanalyst://hypothesis/not-a-uuid",
                  "autoanalyst://unknown", "autoanalyst://company/ABCDEFGHIJKLMNOPQ"] {
            XCTAssertNil(AppLink(url: URL(string: s)!), s)
        }
    }
}

final class MarkdownPreviewTests: XCTestCase {
    func testStripsMarkdownIntoOneLine() {
        let md = """
        ## Why I'm watching

        - **Margins** expanded three years running.
        * Check [the 10-Q](https://sec.gov/x) for `pricing`.
        1. Next: _guidance_
        > Quote
        """
        XCTAssertEqual(MarkdownPreview.plain(md),
                       "Why I'm watching · Margins expanded three years running. · Check the 10-Q for pricing. · Next: guidance · Quote")
        XCTAssertEqual(MarkdownPreview.plain("snake_case_name stays"), "snake_case_name stays")
        XCTAssertEqual(MarkdownPreview.plain("abcdefghij", limit: 5), "abcde…")
        XCTAssertEqual(MarkdownPreview.plain(""), "")
    }
}

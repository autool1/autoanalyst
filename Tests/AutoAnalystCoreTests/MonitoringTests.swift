@testable import AutoAnalystCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest

final class AlertEngineTests: XCTestCase {
    func filing(_ id: String, _ form: String = "8-K") -> Filing {
        Filing(accessionNumber: id, form: form, filedAt: Date(), reportDate: nil, description: "Results", items: "2.02",
               documentURL: nil, indexURL: nil)
    }

    func testPriceRuleArmsThenFiresOnceAndRearms() {
        let rule = AlertRule(kind: .priceAbove, ticker: "AAA", level: 100)
        var state = AlertState()
        func run(_ price: Double) -> Int {
            let r = AlertEngine.evaluate(rules: [rule], snapshot: MonitorSnapshot(quotes: ["AAA": Quote(price: price)]), state: state)
            state = r.state
            return r.events.count
        }
        XCTAssertEqual(run(105), 0)     // already above on first look: arm only
        XCTAssertEqual(run(95), 0)      // re-armed
        XCTAssertEqual(run(101), 1)     // crossed
        XCTAssertEqual(run(110), 0)     // still above: no repeat
    }

    func testNewFilingsAndInsiderBuysFireOnlyForNewItems() {
        let rules = [AlertRule(kind: .newFiling), AlertRule(kind: .insiderBuying)]
        var snap = MonitorSnapshot(watchlist: ["AAA"])
        snap.filings["AAA"] = [filing("1"), filing("2", "4")]
        snap.insiders["AAA"] = [InsiderTransaction(name: "CEO", sharesAfter: nil, change: 1_000, transactionDate: "2026-12-01", price: 10, code: "P")]
        var r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: AlertState())
        XCTAssertTrue(r.events.isEmpty)                                    // first run seeds memory
        snap.filings["AAA"]!.append(filing("3", "10-Q"))
        snap.filings["AAA"]!.append(filing("4", "4"))                       // form 4 not watched by default
        snap.insiders["AAA"]!.append(InsiderTransaction(name: "CFO", sharesAfter: nil, change: 500, transactionDate: "2026-12-03", price: 11, code: "P"))
        r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: r.state)
        XCTAssertEqual(r.events.count, 2)
        XCTAssertTrue(r.events.contains { $0.title.contains("10-Q") })
        XCTAssertTrue(r.events.contains { $0.body.contains("CFO") })
        r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: r.state)
        XCTAssertTrue(r.events.isEmpty)
    }

    func testDailyMoveOncePerDayAndScreenerChanges() {
        let pid = UUID()
        let rules = [AlertRule(kind: .dailyMove, level: 4), AlertRule(kind: .screenerChange, profileID: pid, topN: 3)]
        var snap = MonitorSnapshot(quotes: ["AAA": Quote(price: 10, percentChange: -6.5), "BBB": Quote(price: 5, percentChange: 1)],
                                   topByProfile: [pid: ["A", "B", "C", "D"]], profileNames: [pid: "Value"], watchlist: ["AAA", "BBB"])
        var r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: AlertState())
        XCTAssertEqual(r.events.count, 1)
        XCTAssertTrue(r.events[0].title.contains("down 6.5%"))
        snap.topByProfile[pid] = ["A", "C", "E"]
        r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: r.state)
        XCTAssertEqual(r.events.count, 1)
        XCTAssertTrue(r.events[0].body.contains("Entered: E"))
        XCTAssertTrue(r.events[0].body.contains("Left: B"))
    }

    func testBriefPromptIncludesFilingsAndBuys() {
        let day = DailyBriefBuilder.CompanyDay(ticker: "AAA", name: "Alpha", quote: Quote(price: 10, percentChange: 3), headlines: ["Alpha wins contract"],
                                               filings: [filing("9")], insiderBuys: [])
        let p = DailyBriefBuilder.prompt(date: Date(), companies: [day], macro: ["vix: 15"], alerts: [])
        XCTAssertTrue(p.contains("Alpha wins contract"))
        XCTAssertTrue(p.contains("8-K"))
        XCTAssertTrue(p.contains("+3.00%"))
    }
}

final class CalendarTests: XCTestCase {
    func testMacroReleaseLabels() {
        XCTAssertEqual(MacroReleases.label(for: "Consumer Price Index"), "CPI inflation")
        XCTAssertEqual(MacroReleases.label(for: "Employment Situation"), "Jobs report (payrolls, unemployment)")
        XCTAssertNil(MacroReleases.label(for: "Z.1 Financial Accounts of the United States"))
    }

    func testDemoCalendarAndBriefPrompt() async throws {
        let demo = DemoProvider()
        let from = Date(), to = from.addingTimeInterval(30 * 86_400)
        let earnings = try await demo.earningsCalendar(from: from, to: to, ticker: nil)
        XCTAssertFalse(earnings.isEmpty)
        XCTAssertTrue(earnings.allSatisfy { ($0.day ?? .distantPast) <= to.addingTimeInterval(86_400) })
        let macro = try await demo.releaseCalendar(from: from, to: to)
        XCTAssertTrue(macro.contains { $0.title.contains("CPI") })
        let ticker = try XCTUnwrap(earnings.first?.ticker)
        let ctx = try await CompanyContext.fetch(market: demo, filings: demo, ticker: ticker, includeAnalyst: false)
        let prompt = EarningsBrief.prompt(context: ctx, event: earnings[0], surprises: [EarningsSurprise(period: "2026-09-30", actual: 1.1, estimate: 1.0, surprisePercent: 10)], hypothesis: nil)
        XCTAssertTrue(prompt.contains("+10.0%"))
        XCTAssertTrue(prompt.contains(ticker))
    }
}

final class MacroTests: XCTestCase {
    func obs(_ values: [Double], id: String = "X") -> [MacroObservation] {
        values.enumerated().map { i, v in
            MacroObservation(seriesID: id, date: DateFormats.ymd.string(from: Date(timeIntervalSince1970: Double(i) * 31 * 86_400)), value: v)
        }
    }

    func testSahmRule() {
        let flat = obs(Array(repeating: 4.0, count: 15))
        XCTAssertEqual(MacroAnalyzer.sahm(flat) ?? -1, 0, accuracy: 1e-9)
        let rising = obs(Array(repeating: 3.5, count: 12) + [4.0, 4.2, 4.4])
        XCTAssertEqual(MacroAnalyzer.sahm(rising) ?? 0, 4.2 - 3.5, accuracy: 1e-9)
    }

    func testRegimeClassification() {
        let calm: [String: [MacroObservation]] = [
            "T10Y2Y": obs(Array(repeating: 0.8, count: 300)), "UNRATE": obs(Array(repeating: 4.0, count: 20)),
            "BAMLH0A0HYM2": obs(Array(repeating: 3.0, count: 300)), "A191RL1Q225SBEA": obs([2.5, 2.4]),
            "CPI_YOY": obs([2.2, 2.1, 2.1, 2.0, 2.1, 2.0, 2.0]),
        ]
        let r = MacroAnalyzer.analyze(history: calm)
        XCTAssertEqual(r.growth, "Expansion")
        XCTAssertEqual(r.inflation, "Near target")
        let stress: [String: [MacroObservation]] = [
            "T10Y2Y": obs(Array(repeating: -0.4, count: 300)), "UNRATE": obs(Array(repeating: 3.5, count: 12) + [4.0, 4.2, 4.4]),
            "BAMLH0A0HYM2": obs(Array(repeating: 3.0, count: 260) + Array(repeating: 6.5, count: 40)), "A191RL1Q225SBEA": obs([1.0, -0.5]),
            "CPI_YOY": obs([3.0, 3.2, 3.4, 3.6, 3.8, 4.0, 4.3]),
        ]
        let s = MacroAnalyzer.analyze(history: stress)
        XCTAssertEqual(s.growth, "Contraction risk")
        XCTAssertEqual(s.inflation, "Re-accelerating")
    }

    func testHistoryTransformsYoY() async throws {
        let demo = DemoProvider()
        let from = Date().addingTimeInterval(-3 * 365 * 86_400)
        let cpi = try await demo.history(.cpiInflation, from: from)
        XCTAssertFalse(cpi.isEmpty)
        XCTAssertEqual(cpi.last?.value ?? 0, 2.8, accuracy: 0.2)
        let payrolls = try await demo.history(.payrolls, from: from)
        XCTAssertEqual(payrolls.last?.value ?? 0, 140, accuracy: 1)
    }
}

final class AlertDeliveryTests: XCTestCase {
    let m = AlertMessage(title: "AAPL up 6.2% today", body: "Price 201.50.")
    func json(_ r: URLRequest) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data())) as? [String: Any] ?? [:] }

    func testNtfyRequest() throws {
        let r = try AlertDelivery.request(m, channel: .ntfy, secret: " my-secret topic ", server: "https://ntfy.example.com/")
        XCTAssertEqual(r.url?.absoluteString, "https://ntfy.example.com/my-secret%20topic")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Title"), "AAPL up 6.2% today")
        XCTAssertEqual(String(decoding: r.httpBody ?? Data(), as: UTF8.self), "Price 201.50.")
        let accented = try AlertDelivery.request(AlertMessage(title: "Zażółć: brief", body: "x"), channel: .ntfy, secret: "t")
        XCTAssertEqual(accented.value(forHTTPHeaderField: "Title"), "=?UTF-8?B?" + Data("Zażółć: brief".utf8).base64EncodedString() + "?=")
    }

    func testTelegramDiscordSlackRequests() throws {
        let t = try AlertDelivery.request(m, channel: .telegram, secret: "123:ABC", chatID: "42")
        XCTAssertEqual(t.url?.absoluteString, "https://api.telegram.org/bot123:ABC/sendMessage")
        XCTAssertEqual(json(t)["chat_id"] as? String, "42")
        XCTAssertEqual(json(t)["text"] as? String, "AAPL up 6.2% today\n\nPrice 201.50.")
        XCTAssertThrowsError(try AlertDelivery.request(m, channel: .telegram, secret: "123:ABC", chatID: " "))

        let d = try AlertDelivery.request(m, channel: .discord, secret: "https://discord.com/api/webhooks/1/x")
        XCTAssertEqual(json(d)["content"] as? String, "**AAPL up 6.2% today**\nPrice 201.50.")
        let s = try AlertDelivery.request(m, channel: .slack, secret: "https://hooks.slack.com/services/T/B/X")
        XCTAssertEqual(json(s)["text"] as? String, "*AAPL up 6.2% today*\nPrice 201.50.")
        XCTAssertThrowsError(try AlertDelivery.request(m, channel: .slack, secret: "http://insecure.example.com/hook"))
        XCTAssertThrowsError(try AlertDelivery.request(m, channel: .discord, secret: "   "))
    }

    func testLongMessagesAreTrimmedToEachServicesLimit() throws {
        let long = AlertMessage(title: "Brief", body: String(repeating: "x", count: 10_000))
        let d = try AlertDelivery.request(long, channel: .discord, secret: "https://discord.com/api/webhooks/1/x")
        XCTAssertLessThanOrEqual((json(d)["content"] as? String ?? "").count, 2_000)
        let n = try AlertDelivery.request(long, channel: .ntfy, secret: "t")
        XCTAssertLessThanOrEqual(n.httpBody?.count ?? 0, 4_096)
        XCTAssertTrue(String(decoding: n.httpBody ?? Data(), as: UTF8.self).hasSuffix("…"))
    }

    func testSendPostsAndReportsServerErrors() async throws {
        MockURLProtocol.reset()
        defer { MockURLProtocol.reset() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        MockURLProtocol.route("ntfy.test/ok", [NetworkTests.json("{}")])
        MockURLProtocol.route("ntfy.test/bad", [NetworkTests.json("{\"error\":\"limit\"}", status: 429)])
        try await AlertDelivery(session: session).send(m, channel: .ntfy, secret: "ok", server: "https://ntfy.test")
        XCTAssertEqual(MockURLProtocol.recordedBodies("ntfy.test/ok").first.map { String(decoding: $0, as: UTF8.self) }, "Price 201.50.")
        do {
            try await AlertDelivery(session: session).send(m, channel: .ntfy, secret: "bad", server: "https://ntfy.test")
            XCTFail("expected an error")
        } catch let e as ProviderError {
            if case .http(let status, _) = e { XCTAssertEqual(status, 429) } else { XCTFail("\(e)") }
        }
    }
}

@testable import AutoAnalystCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest

/// Serves canned responses for URLs containing a registered substring, in order, and records request bodies.
final class MockURLProtocol: URLProtocol {
    struct Canned { let status: Int; let body: Data; let contentType: String }
    private static let lock = NSLock()
    private static var routes: [(match: String, responses: [Canned])] = []
    private static var bodies: [String: [Data]] = [:]
    private static var hits: [String: Int] = [:]

    static func reset() {
        lock.lock(); routes = []; bodies = [:]; hits = [:]; lock.unlock()
    }

    static func route(_ match: String, _ responses: [Canned]) {
        lock.lock(); routes.append((match, responses)); lock.unlock()
    }

    static func recordedBodies(_ match: String) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        return bodies[match] ?? []
    }

    /// How many requests reached the route registered as `match`.
    static func requestCount(_ match: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return hits[match] ?? 0
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url?.absoluteString else { return false }
        lock.lock(); defer { lock.unlock() }
        return routes.contains { url.contains($0.match) }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url?.absoluteString ?? ""
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            body = data
        }
        Self.lock.lock()
        var canned: Canned?
        var matched = ""
        if let i = Self.routes.firstIndex(where: { url.contains($0.match) }) {
            matched = Self.routes[i].match
            Self.hits[matched, default: 0] += 1
            if Self.routes[i].responses.count > 1 { canned = Self.routes[i].responses.removeFirst() } else { canned = Self.routes[i].responses.first }
            if let body { Self.bodies[matched, default: []].append(body) }
        }
        Self.lock.unlock()
        let c = canned ?? Canned(status: 404, body: Data(), contentType: "text/plain")
        let response = HTTPURLResponse(url: request.url!, statusCode: c.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": c.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: c.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class NetworkTests: XCTestCase {
    var session: URLSession!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
        URLProtocol.registerClass(MockURLProtocol.self)   // for providers that use URLSession.shared
    }

    override func tearDown() {
        URLProtocol.unregisterClass(MockURLProtocol.self)
        MockURLProtocol.reset()
        super.tearDown()
    }

    static func json(_ s: String, status: Int = 200) -> MockURLProtocol.Canned {
        .init(status: status, body: Data(s.utf8), contentType: "application/json")
    }

    func testRetriesThenSucceeds() async throws {
        MockURLProtocol.route("example.test/retry", [Self.json("{}", status: 503), Self.json("{\"ok\":true}")])
        let data = try await HTTPClient(session: session).get(URL(string: "https://example.test/retry")!, retries: 1)
        XCTAssertEqual(String(data: data, encoding: .utf8), "{\"ok\":true}")
    }

    func testPremiumEndpointMapsToNotOnPlan() async {
        MockURLProtocol.route("example.test/premium", [Self.json("{\"error\":\"You don't have access to this resource.\"}", status: 403)])
        do {
            _ = try await HTTPClient(session: session).get(URL(string: "https://example.test/premium")!)
            XCTFail("expected an error")
        } catch let e as ProviderError {
            if case .notOnPlan = e {} else { XCTFail("got \(e)") }
        } catch {
            XCTFail("got \(error)")
        }
    }

    func testFinnhubQuoteParsing() async throws {
        MockURLProtocol.route("finnhub.io/api/v1/quote", [Self.json("{\"c\":189.5,\"d\":1.2,\"dp\":0.64,\"h\":190,\"l\":188,\"o\":189,\"pc\":188.3,\"t\":1700000000}")])
        let q = try await FinnhubProvider(apiKey: "test").quote("AAPL")
        XCTAssertEqual(q.price, 189.5)
        XCTAssertEqual(q.percentChange ?? 0, 0.64, accuracy: 1e-9)
    }

    func testFREDYearOverYearTransform() async throws {
        // 14 monthly CPI readings, newest first: today's index is 3% above the one 12 months back.
        var obs: [String] = []
        for i in 0..<14 {
            let value = i == 0 ? 103.0 : (i == 12 ? 100.0 : 101.0)
            obs.append("{\"date\":\"2026-\(String(format: "%02d", 12 - min(i, 11)))-01\",\"value\":\"\(value)\"}")
        }
        MockURLProtocol.route("api.stlouisfed.org/fred/series/observations", [Self.json("{\"observations\":[\(obs.joined(separator: ","))]}")])
        let o = try await FREDProvider(apiKey: "test").latest(.cpiInflation)
        XCTAssertEqual(o.value, 3, accuracy: 1e-9)
    }

    func testMatchingFilingsSearchOlderPagesOnlyWhenNeeded() async throws {
        // A bank: the recent block is one year of note supplements and a single 10-K; the prior 10-K is two pages back.
        func columns(_ forms: [String], from n: Int, date: String) -> [String: Any] {
            ["accessionNumber": forms.indices.map { "0000019617-25-\(n + $0)" }, "form": forms,
             "filingDate": Array(repeating: date, count: forms.count), "primaryDocument": Array(repeating: "doc.htm", count: forms.count)]
        }
        func body(_ obj: Any) -> MockURLProtocol.Canned {
            .init(status: 200, body: try! JSONSerialization.data(withJSONObject: obj), contentType: "application/json")
        }
        let recent = columns(Array(repeating: "424B2", count: 400) + ["10-K"] + Array(repeating: "424B2", count: 50), from: 0, date: "2026-02-13")
        MockURLProtocol.route("sec.gov/files/company_tickers_exchange.json",
                              [body(["fields": ["cik", "name", "ticker", "exchange"], "data": [[19617, "JPMorgan Chase & Co", "JPM", "NYSE"]]])])
        MockURLProtocol.route("submissions/CIK0000019617.json", [body(["filings": ["recent": recent, "files": [
            ["name": "CIK0000019617-submissions-001.json"], ["name": "CIK0000019617-submissions-002.json"],
            ["name": "CIK0000019617-submissions-003.json"]]]])])
        MockURLProtocol.route("submissions-001.json", [body(columns(Array(repeating: "FWP", count: 30), from: 1_000, date: "2025-11-01"))])
        MockURLProtocol.route("submissions-002.json", [body(columns(["424B2", "10-K", "8-K"], from: 2_000, date: "2025-02-14"))])
        MockURLProtocol.route("submissions-003.json", [body(columns(["10-K"], from: 3_000, date: "2024-02-15"))])
        let edgar = EdgarProvider(userAgent: "Test test@example.com", cache: CIKCache())

        let one = try await edgar.filings("JPM", limit: 1) { $0.form == "10-K" }
        XCTAssertEqual(one.map(\.accessionNumber), ["0000019617-25-400"])
        XCTAssertEqual(MockURLProtocol.requestCount("submissions-001.json"), 0)   // found in the recent block
        let two = try await edgar.filings("JPM", limit: 2) { $0.form == "10-K" }
        XCTAssertEqual(two.map(\.accessionNumber), ["0000019617-25-400", "0000019617-25-2001"])
        XCTAssertEqual(two[1].documentURL?.absoluteString, "https://www.sec.gov/Archives/edgar/data/19617/0000019617252001/doc.htm")
        XCTAssertEqual(MockURLProtocol.requestCount("submissions-002.json"), 1)
        XCTAssertEqual(MockURLProtocol.requestCount("submissions-003.json"), 0)   // stopped once two were found
        // The plain list caps the note supplements, so the 10-K is in it.
        let list = try await edgar.filings("JPM", limit: 20)
        XCTAssertEqual(list.filter { $0.form == "424B2" }.count, 10)
        XCTAssertTrue(list.contains { $0.form == "10-K" })
    }

    static func sse(_ events: [[String: Any]]) -> MockURLProtocol.Canned {
        let text = events.map { e in
            let data = try! JSONSerialization.data(withJSONObject: e)
            return "event: \(e["type"] as! String)\ndata: \(String(data: data, encoding: .utf8)!)\n\n"
        }.joined()
        return .init(status: 200, body: Data(text.utf8), contentType: "text/event-stream")
    }

    func testResearchAgentRunsToolLoop() async throws {
        let first = Self.sse([
            ["type": "message_start", "message": ["model": "claude-opus-5-5", "usage": ["input_tokens": 50]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "tool_use", "id": "toolu_1", "name": "list_sectors", "input": [:]]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": "{}"]],
            ["type": "content_block_stop", "index": 0],
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 12]],
            ["type": "message_stop"],
        ])
        let second = Self.sse([
            ["type": "message_start", "message": ["model": "claude-opus-5-5", "usage": ["input_tokens": 80]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Two sectors are covered."]],
            ["type": "content_block_stop", "index": 0],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 8]],
            ["type": "message_stop"],
        ])
        MockURLProtocol.route("api.anthropic.com/v1/messages", [first, second])

        let demo = DemoProvider()
        let env = AgentEnvironment(market: demo, filings: demo, prices: demo, macro: demo, universe: DemoProvider.universe(),
                                   watchlist: [], hypotheses: [], profiles: [])
        let agent = ResearchAgent(client: AnthropicClient(apiKey: "test", session: session), env: env)
        var toolCalls: [String] = []
        var answer = ""
        let saved = Locked<[AnthropicClient.Message]>([])
        for try await e in agent.run(history: [], question: "Which sectors?", onMessages: { saved.set($0) }) {
            switch e {
            case .toolCall(_, let name, _): toolCalls.append(name)
            case .finished(let a): answer = a
            default: break
            }
        }
        XCTAssertEqual(toolCalls, ["list_sectors"])
        XCTAssertTrue(answer.contains("Two sectors are covered."))
        let bodies = MockURLProtocol.recordedBodies("api.anthropic.com/v1/messages")
        XCTAssertEqual(bodies.count, 2)
        let secondBody = String(data: bodies[1], encoding: .utf8) ?? ""
        XCTAssertTrue(secondBody.contains("tool_result"))
        XCTAssertTrue(secondBody.contains("toolu_1"))
        XCTAssertEqual(saved.get().count, 4)          // user, assistant(tool_use), user(tool_result), assistant(text)
    }
}

/// Tiny thread-safe box for test callbacks.
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
}

extension NetworkTests {
    func testDependencyExtractionUsesStructuredOutputAndDecodes() async throws {
        let json = """
        {"fiscalYear":"FY2025","summary":"One customer is 14% of revenue.","customers":[{"name":"Walmart Inc.","revenueSharePercent":14,"detail":"Largest retailer","quote":"Walmart accounted for 14% of net sales"}],
        "suppliers":[],"debtMaturities":[{"year":2026,"amountMillions":500,"detail":"notes"},{"year":0,"amountMillions":1500,"detail":"thereafter"}],
        "lawsuits":[],"otherConcentrations":["Most production in one plant"]}
        """
        MockURLProtocol.route("api.anthropic.com/v1/messages", [Self.sse([
            ["type": "message_start", "message": ["model": "claude-opus-5-5", "usage": ["input_tokens": 10]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": json]],
            ["type": "content_block_stop", "index": 0],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 50]],
            ["type": "message_stop"],
        ])])
        let doc = FilingDocument(sections: [FilingSection(key: "1", title: "Item 1. Business", text: "We sell soap.")], sourceURLs: [])
        let filing = Filing(accessionNumber: "a", form: "10-K", filedAt: Date(), reportDate: "2025-12-31", description: nil, items: nil,
                            documentURL: nil, indexURL: nil)
        let r = try await FilingAnalyst(client: AnthropicClient(apiKey: "test", session: session))
            .dependencies(company: "Soap Co", filing: filing, document: doc)
        XCTAssertEqual(r.customers.first?.share, 14)
        XCTAssertEqual(r.totalScheduledDebtMillions, 2_000)
        let body = try XCTUnwrap(MockURLProtocol.recordedBodies("api.anthropic.com/v1/messages").first)
        let sent = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(sent.contains("json_schema"))
        XCTAssertTrue(sent.contains("We sell soap."))
    }
}

extension NetworkTests {
    func testGuidanceExtractionSendsThePressReleaseAndDecodes() async throws {
        let json = #"{"periodReported":"FY2026-Q3","summary":"Beat and raise.","results":[{"metric":"revenue","label":"Revenue","period":"FY2026-Q3","value":112,"unit":"usd_millions"}],"guidance":[{"metric":"revenue","label":"Revenue","period":"FY2026","low":420,"high":430,"unit":"usd_millions","statedChange":"raised","quote":"raising full-year revenue outlook"}]}"#
        MockURLProtocol.route("api.anthropic.com/v1/messages", [Self.sse([
            ["type": "message_start", "message": ["model": "claude-opus-5-5", "usage": ["input_tokens": 10]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": json]],
            ["type": "content_block_stop", "index": 0],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 40]],
            ["type": "message_stop"],
        ])])
        let doc = FilingDocument(sections: [FilingSection(key: "8-K", title: "8-K", text: "Cover page."),
                                            FilingSection(key: "EX-99.1", title: "Press release", text: "Revenue was $112 million.")], sourceURLs: [])
        let filing = Filing(accessionNumber: "a", form: "8-K", filedAt: Date(), reportDate: nil, description: nil, items: "2.02,9.01",
                            documentURL: nil, indexURL: nil)
        let r = try await FilingAnalyst(client: AnthropicClient(apiKey: "test", session: session)).guidance(company: "X Co", filing: filing, document: doc)
        XCTAssertEqual(r.guidance.first?.midpoint, 425)
        let sent = String(decoding: try XCTUnwrap(MockURLProtocol.recordedBodies("api.anthropic.com/v1/messages").first), as: UTF8.self)
        XCTAssertTrue(sent.contains("Revenue was $112 million."))
        XCTAssertFalse(sent.contains("Cover page."))            // only the press release when there is one
    }
}

extension NetworkTests {
    func testProxyExtractionSendsTheExcerptAndDecodes() async throws {
        let json = #"{"fiscalYear":"FY2025","summary":"s","ceo":{"name":"Dana","totalPay":18.4,"priorTotalPay":12.9,"salary":1.2,"bonus":0,"stockAwards":13.1,"optionAwards":1.8,"nonEquityIncentive":2.1,"other":0.2},"payRatio":212,"payVersusPerformance":[{"year":2025,"ceoCompensationActuallyPaid":21.5,"tsrValueOf100":144,"netIncome":790}],"board":{"directors":11,"independent":9,"ceoIsChair":true,"leadIndependentDirector":false},"ownership":{"directorsAndOfficersPercent":6.4,"asOf":"March 2, 2026","majorHolders":[{"name":"Vanguard","percent":8.9}]},"relatedParties":[],"sayOnPaySupport":68,"shareholderProposals":[]}"#
        MockURLProtocol.route("api.anthropic.com/v1/messages", [Self.sse([
            ["type": "message_start", "message": ["model": "claude-opus-5-5", "usage": ["input_tokens": 10]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": json]],
            ["type": "content_block_stop", "index": 0],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 40]],
            ["type": "message_stop"],
        ])])
        let doc = FilingDocument(sections: [FilingSection(key: "DEF 14A", title: "Proxy", text: "Lunch menu.\nSummary Compensation Table\nDana 18,400,000")], sourceURLs: [])
        let filing = Filing(accessionNumber: "p", form: "DEF 14A", filedAt: Date(), reportDate: nil, description: nil, items: nil, documentURL: nil, indexURL: nil)
        let r = try await FilingAnalyst(client: AnthropicClient(apiKey: "test", session: session)).proxy(company: "X", filing: filing, document: doc)
        XCTAssertEqual(r.ownership.directorsAndOfficersPercent, 6.4)
        XCTAssertEqual(r.board.ceoIsChair, true)
        let sent = String(decoding: try XCTUnwrap(MockURLProtocol.recordedBodies("api.anthropic.com/v1/messages").first), as: UTF8.self)
        XCTAssertTrue(sent.contains("Dana 18,400,000"))
        XCTAssertFalse(sent.contains("Lunch menu."))
    }
}

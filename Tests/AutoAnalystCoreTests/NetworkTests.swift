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

    static func reset() {
        lock.lock(); routes = []; bodies = [:]; lock.unlock()
    }

    static func route(_ match: String, _ responses: [Canned]) {
        lock.lock(); routes.append((match, responses)); lock.unlock()
    }

    static func recordedBodies(_ match: String) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        return bodies[match] ?? []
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

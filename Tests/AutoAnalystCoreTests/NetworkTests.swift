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

/// Fails every request as if the Mac were offline.
final class OfflineURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

final class ResponseCacheTests: XCTestCase {
    var dir: URL!
    var session: URLSession!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rc-\(UUID().uuidString)")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        MockURLProtocol.reset()
        super.tearDown()
    }

    func client(_ cache: ResponseCache?, ttl: TimeInterval = 60, session: URLSession? = nil) -> HTTPClient {
        HTTPClient(session: session ?? self.session, cache: cache, cacheTTL: { _ in ttl })
    }

    func testFreshHitSkipsNetworkAndNoCacheAlwaysFetches() async throws {
        let url = URL(string: "https://example.test/q?symbol=AAA")!
        MockURLProtocol.route("example.test/q", [NetworkTests.json("1"), NetworkTests.json("2"), NetworkTests.json("3")])
        let cache = ResponseCache(directory: dir)
        let a = try await client(cache).get(url)
        let b = try await client(cache).get(url)
        XCTAssertEqual(String(decoding: a, as: UTF8.self), "1")
        XCTAssertEqual(String(decoding: b, as: UTF8.self), "1")          // served from disk
        let c = try await client(nil).get(url)
        XCTAssertEqual(String(decoding: c, as: UTF8.self), "2")          // no cache → network
    }

    func testExpiredEntryIsRefetched() async throws {
        let url = URL(string: "https://example.test/q?symbol=AAA")!
        MockURLProtocol.route("example.test/q", [NetworkTests.json("new")])
        let cache = ResponseCache(directory: dir)
        await cache.store(Data("old".utf8), for: ResponseCache.key(for: url), at: Date().addingTimeInterval(-120))
        let d = try await client(cache, ttl: 60).get(url)
        XCTAssertEqual(String(decoding: d, as: UTF8.self), "new")
        let again = await cache.data(for: ResponseCache.key(for: url), maxAge: 60)
        XCTAssertEqual(again.map { String(decoding: $0, as: UTF8.self) }, "new")
    }

    func testOfflineServesStaleCopyAndFlagsIt() async throws {
        let url = URL(string: "https://example.test/q?symbol=AAA")!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineURLProtocol.self]
        let offline = URLSession(configuration: config)
        let cache = ResponseCache(directory: dir)
        await cache.store(Data("saved".utf8), for: ResponseCache.key(for: url), at: Date().addingTimeInterval(-86_400))

        let d = try await client(cache, ttl: 60, session: offline).get(url)
        XCTAssertEqual(String(decoding: d, as: UTF8.self), "saved")
        let flagged = await cache.offlineSince
        XCTAssertNotNil(flagged)

        // Nothing cached → the offline error comes through.
        do {
            _ = try await client(cache, ttl: 60, session: offline).get(URL(string: "https://example.test/other")!)
            XCTFail("expected an error")
        } catch let e as URLError {
            XCTAssertEqual(e.code, .notConnectedToInternet)
        }

        // Back online: a successful fetch clears the flag.
        MockURLProtocol.route("example.test/fresh", [NetworkTests.json("ok")])
        _ = try await client(cache).get(URL(string: "https://example.test/fresh")!)
        let cleared = await cache.offlineSince
        XCTAssertNil(cleared)
    }

    func testErrorsAreNotCachedAndUnreadableEntriesAreDropped() async throws {
        let url = URL(string: "https://example.test/obj")!
        MockURLProtocol.route("example.test/obj", [NetworkTests.json("oops", status: 500), NetworkTests.json("{\"a\":1}")])
        let cache = ResponseCache(directory: dir)
        do { _ = try await client(cache).get(url, retries: 0); XCTFail("expected an error") } catch {}
        let afterError = await cache.data(for: ResponseCache.key(for: url), maxAge: nil)
        XCTAssertNil(afterError)

        let bad = URL(string: "https://example.test/bad")!
        await cache.store(Data("not json".utf8), for: ResponseCache.key(for: bad))
        do { _ = try await client(cache).getJSONObject(bad); XCTFail("expected a decoding error") } catch {}
        let afterDecode = await cache.data(for: ResponseCache.key(for: bad), maxAge: nil)
        XCTAssertNil(afterDecode)
    }

    func testKeysDropCredentialsAndSortQuery() {
        let a = ResponseCache.key(for: URL(string: "https://api.stlouisfed.org/fred/series/observations?series_id=DGS10&api_key=SECRET&file_type=json")!)
        XCTAssertFalse(a.contains("SECRET"))
        XCTAssertEqual(a, "https://api.stlouisfed.org/fred/series/observations?file_type=json&series_id=DGS10")
        XCTAssertEqual(ResponseCache.fileName(for: a).count, 32)
        XCTAssertNotEqual(ResponseCache.fileName(for: a), ResponseCache.fileName(for: a + "x"))
    }

    func testPruneRemovesOldestFirst() async {
        let cache = ResponseCache(directory: dir, maxBytes: 25)
        let now = Date()
        await cache.store(Data(repeating: 1, count: 10), for: "old", at: now.addingTimeInterval(-300))
        await cache.store(Data(repeating: 2, count: 10), for: "mid", at: now.addingTimeInterval(-200))
        await cache.store(Data(repeating: 3, count: 10), for: "new", at: now.addingTimeInterval(-100))
        await cache.prune()
        let old = await cache.data(for: "old", maxAge: nil)
        let mid = await cache.data(for: "mid", maxAge: nil)
        let new = await cache.data(for: "new", maxAge: nil)
        XCTAssertNil(old)
        XCTAssertNotNil(mid)
        XCTAssertNotNil(new)
        await cache.clear()
        let total = await cache.totalBytes()
        XCTAssertEqual(total, 0)
    }

    func testPolicies() {
        XCTAssertEqual(CachePolicy.finnhub(URL(string: "https://finnhub.io/api/v1/quote?symbol=A")!), 60)
        XCTAssertEqual(CachePolicy.finnhub(URL(string: "https://finnhub.io/api/v1/stock/profile2?symbol=A")!), 7 * 86_400)
        XCTAssertEqual(CachePolicy.edgar(URL(string: "https://www.sec.gov/Archives/edgar/data/320193/000032019324000123/index.json")!), 30 * 86_400)
        XCTAssertEqual(CachePolicy.edgar(URL(string: "https://data.sec.gov/submissions/CIK0000320193.json")!), 600)
    }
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

final class UpdateTests: XCTestCase {
    var session: URLSession!
    var dir: URL!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("upd-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        MockURLProtocol.reset()
        super.tearDown()
    }

    func release(tag: String, name: String, digest: String?, draft: Bool = false, withZip: Bool = true) -> String {
        var assets: [[String: Any]] = []
        if withZip {
            var zip: [String: Any] = ["name": "AutoAnalyst-macos-universal.zip",
                                      "browser_download_url": "https://github.com/o/r/releases/download/\(tag)/AutoAnalyst-macos-universal.zip"]
            if let digest { zip["digest"] = "sha256:\(digest)" }
            assets.append(zip)
        }
        assets.append(["name": "AutoAnalyst-macos-universal.zip.sha256",
                       "browser_download_url": "https://github.com/o/r/releases/download/\(tag)/AutoAnalyst-macos-universal.zip.sha256"])
        let obj: [String: Any] = ["tag_name": tag, "name": name, "body": "notes", "draft": draft,
                                  "html_url": "https://github.com/o/r/releases/tag/\(tag)", "assets": assets]
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    func testVersionsParseAndCompare() throws {
        XCTAssertEqual(AppVersion("v0.1.62")?.description, "0.1.62")
        XCTAssertEqual(AppVersion("AutoAnalyst 0.1.65 (nightly)")?.description, "0.1.65")
        XCTAssertNil(AppVersion("nightly"))
        let a = try XCTUnwrap(AppVersion("0.1.9")), b = try XCTUnwrap(AppVersion("0.1.10")), c = try XCTUnwrap(AppVersion("0.2"))
        XCTAssertLessThan(a, b)
        XCTAssertLessThan(b, c)
        XCTAssertEqual(AppVersion("1.0"), AppVersion("1.0.0"))
        XCTAssertEqual(Set([AppVersion("1.0")!, AppVersion("1.0.0")!]).count, 1)
    }

    func testStableAndNightlyReleasesAreRead() async throws {
        MockURLProtocol.route("releases/latest", [NetworkTests.json(release(tag: "v0.1.70", name: "AutoAnalyst 0.1.70", digest: String(repeating: "a", count: 64)))])
        MockURLProtocol.route("releases/tags/nightly", [NetworkTests.json(release(tag: "nightly", name: "AutoAnalyst 0.1.75 (nightly)", digest: nil))])
        let checker = UpdateChecker(repository: "o/r", session: session)
        let stable = try await checker.latest(.stable)
        XCTAssertEqual(stable.version.description, "0.1.70")
        XCTAssertEqual(stable.digest, String(repeating: "a", count: 64))
        let nightly = try await checker.latest(.nightly)
        XCTAssertEqual(nightly.version.description, "0.1.75")     // from the title: the tag is just "nightly"
        XCTAssertNil(nightly.digest)
        XCTAssertNotNil(nightly.checksumURL)

        XCTAssertNil(UpdateChecker.parse(Data(release(tag: "v1.0", name: "x", digest: nil, draft: true).utf8)))
        XCTAssertNil(UpdateChecker.parse(Data(release(tag: "v1.0", name: "x", digest: nil, withZip: false).utf8)))
        XCTAssertNil(UpdateChecker.parse(Data(release(tag: "nightly", name: "Nightly build", digest: nil).utf8)))
    }

    func testOfferOnlyNewerAndNotDismissed() throws {
        let u = try XCTUnwrap(UpdateChecker.parse(Data(release(tag: "v0.1.70", name: "", digest: nil).utf8)))
        XCTAssertTrue(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.62")!, dismissed: nil))
        XCTAssertFalse(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.70")!, dismissed: nil))
        XCTAssertFalse(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.80")!, dismissed: nil))
        XCTAssertFalse(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.62")!, dismissed: "0.1.70"))
        XCTAssertTrue(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.62")!, dismissed: "0.1.65"))
    }

    func testDownloadIsVerifiedAgainstDigestOrChecksumFile() async throws {
        let payload = Data("pretend zip".utf8)
        let file = dir.appendingPathComponent("p")
        try payload.write(to: file)
        let good = try UpdateChecker.sha256(of: file)
        XCTAssertEqual(good, "80dc3ec4b78904c051e55f986109aa4626fbb3b79bad2943fb5bcb1fab4f182a")   // = shasum -a 256
        let checker = UpdateChecker(repository: "o/r", session: session)
        let zipRoute = "releases/download/v0.1.70/AutoAnalyst-macos-universal.zip"

        // GitHub's digest matches.
        MockURLProtocol.route(zipRoute, [.init(status: 200, body: payload, contentType: "application/zip")])
        let ok = try XCTUnwrap(UpdateChecker.parse(Data(release(tag: "v0.1.70", name: "", digest: good).utf8)))
        let path = try await checker.download(ok, into: dir)
        XCTAssertEqual(try Data(contentsOf: path), payload)

        // Wrong digest: refused and removed.
        let bad = try XCTUnwrap(UpdateChecker.parse(Data(release(tag: "v0.1.70", name: "", digest: String(repeating: "0", count: 64)).utf8)))
        do { _ = try await checker.download(bad, into: dir); XCTFail("expected a mismatch") } catch let e as UpdateError {
            if case .checksumMismatch = e {} else { XCTFail("\(e)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("AutoAnalyst-macos-universal.zip").path))

        // No digest: falls back to the .sha256 file.
        MockURLProtocol.reset()
        MockURLProtocol.route(zipRoute + ".sha256", [.init(status: 200, body: Data("\(good)  AutoAnalyst-macos-universal.zip\n".utf8), contentType: "text/plain")])
        MockURLProtocol.route(zipRoute, [.init(status: 200, body: payload, contentType: "application/zip")])
        let viaFile = try XCTUnwrap(UpdateChecker.parse(Data(release(tag: "v0.1.70", name: "", digest: nil).utf8)))
        _ = try await checker.download(viaFile, into: dir)
    }
}

final class UpdateInstallerTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("inst-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// A minimal signed AutoAnalyst.app (the executable is a copy of /usr/bin/true).
    func makeApp(in folder: URL, id: String = "app.autoanalyst.AutoAnalyst", version: String) throws -> URL {
        let app = folder.appendingPathComponent("AutoAnalyst.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent("AutoAnalyst"))
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "AutoAnalyst", "CFBundlePackageType": "APPL",
                                    "CFBundleShortVersionString": version, "CFBundleVersion": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try UpdateInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        return app
    }

    func zip(_ app: URL, to name: String) throws -> URL {
        let z = dir.appendingPathComponent(name)
        try UpdateInstaller.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, z.path])
        return z
    }

    func folder(_ name: String) throws -> URL {
        let f = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    func testAcceptsAMatchingSignedUpdateAndRefusesOthers() throws {
        let id = "app.autoanalyst.AutoAnalyst"
        let good = try zip(try makeApp(in: try folder("src1"), version: "0.1.70"), to: "good.zip")
        let app = try UpdateInstaller.unpackAndVerify(good, in: try folder("w1"), expecting: AppVersion("0.1.70")!, bundleIdentifier: id)
        XCTAssertEqual(app.lastPathComponent, "AutoAnalyst.app")

        XCTAssertThrowsError(try UpdateInstaller.unpackAndVerify(good, in: try folder("w2"), expecting: AppVersion("0.1.71")!, bundleIdentifier: id))
        XCTAssertThrowsError(try UpdateInstaller.unpackAndVerify(good, in: try folder("w3"), expecting: AppVersion("0.1.70")!, bundleIdentifier: "other.app"))

        // Modified after signing: the signature no longer verifies.
        let tamperedApp = try makeApp(in: try folder("src2"), version: "0.1.70")
        try Data("#!/bin/sh\n".utf8).write(to: tamperedApp.appendingPathComponent("Contents/MacOS/AutoAnalyst"))
        let tampered = try zip(tamperedApp, to: "tampered.zip")
        XCTAssertThrowsError(try UpdateInstaller.unpackAndVerify(tampered, in: try folder("w4"), expecting: AppVersion("0.1.70")!, bundleIdentifier: id)) { e in
            XCTAssertEqual(e as? UpdateError, .notAnUpdate("its signature doesn't verify"))
        }
    }

    func testReplaceSwapsTheInstalledAppAndLeavesNoStagingCopy() throws {
        let installedFolder = try folder("Applications")
        let installed = try makeApp(in: installedFolder, version: "0.1.62")
        let newApp = try makeApp(in: try folder("new"), version: "0.1.70")
        try UpdateInstaller.replace(installed, with: newApp)
        let version = Bundle(url: installed).flatMap { _ in
            NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
        }
        XCTAssertEqual(version, "0.1.70")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: installedFolder.path)
        XCTAssertEqual(leftovers, ["AutoAnalyst.app"])
        XCTAssertNoThrow(try UpdateInstaller.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", installed.path]))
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

extension UpdateInstallerTests {
    func testDesignatedRequirementParsingAndCertificateCheck() throws {
        let out = "Executable=/A.app/Contents/MacOS/A\ndesignated => identifier \"app.autoanalyst.AutoAnalyst\" and certificate root = H\"4b6c\"\n"
        XCTAssertEqual(UpdateInstaller.parseDesignatedRequirement(out), "identifier \"app.autoanalyst.AutoAnalyst\" and certificate root = H\"4b6c\"")
        XCTAssertNil(UpdateInstaller.parseDesignatedRequirement("Executable=/x"))
        XCTAssertTrue(UpdateInstaller.isCertificateRequirement("identifier \"x\" and certificate root = H\"1\""))
        XCTAssertFalse(UpdateInstaller.isCertificateRequirement("cdhash H\"abc\""))
        XCTAssertFalse(UpdateInstaller.isCertificateRequirement(nil))

        // An ad-hoc signed bundle has a cdhash requirement.
        let adHoc = try makeApp(in: try folder("adhoc"), version: "0.1.70")
        XCTAssertFalse(UpdateInstaller.isCertificateRequirement(UpdateInstaller.designatedRequirement(of: adHoc)))
    }

    func testRequirementIsEnforcedWhenTheInstalledAppHasACertificate() throws {
        let zip = try zip(try makeApp(in: try folder("src"), version: "0.1.70"), to: "u.zip")
        let id = "app.autoanalyst.AutoAnalyst"
        // A requirement the (ad-hoc) download can't meet is refused…
        XCTAssertThrowsError(try UpdateInstaller.unpackAndVerify(zip, in: try folder("w1"), expecting: AppVersion("0.1.70")!, bundleIdentifier: id,
                                                                 requirement: "identifier \"\(id)\" and certificate root = H\"0000000000000000000000000000000000000000\"")) { e in
            XCTAssertEqual(e as? UpdateError, .notAnUpdate("it isn't signed with the same certificate as the installed app"))
        }
        // …an ad-hoc installed app (no certificate) doesn't impose one.
        XCTAssertNoThrow(try UpdateInstaller.unpackAndVerify(zip, in: try folder("w2"), expecting: AppVersion("0.1.70")!, bundleIdentifier: id,
                                                             requirement: "cdhash H\"abc\""))
    }
}

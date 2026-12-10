@testable import AutoAnalystCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest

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

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Short interest from FINRA's free consolidated short interest data (twice a month, no key needed).
public struct ShortInterestRecord: Codable, Hashable, Sendable {
    public let symbolCode: String
    public let currentShortPositionQuantity: Double?
    public let daysToCoverQuantity: Double?
    public let settlementDate: String?
}

public struct ShortInterestSyncInfo: Codable, Hashable, Sendable {
    public let settlementDate: String
    public let updated: Int
    public let date: Date

    public init(settlementDate: String, updated: Int, date: Date = Date()) {
        self.settlementDate = settlementDate
        self.updated = updated
        self.date = date
    }
}

public struct FINRAShortInterest: Sendable {
    static let base = "https://api.finra.org"
    static let dataset = "/group/otcMarket/name/consolidatedShortInterest"
    static let pageSize = 5_000

    let session: URLSession
    let limiter: RateLimiter

    public init(session: URLSession = .shared, limiter: RateLimiter = RateLimiter(maxRequests: 10, per: 1)) {
        self.session = session
        self.limiter = limiter
    }

    /// Settlement dates FINRA has published, newest first.
    public func settlementDates() async throws -> [String] {
        let data = try await HTTPClient(session: session, limiter: limiter, defaultHeaders: ["Accept": "application/json"])
            .get(URL(string: Self.base + "/partitions" + Self.dataset)!)
        return Self.parseDates(data)
    }

    static func parseDates(_ data: Data) -> [String] {
        struct Response: Decodable {
            struct Partition: Decodable { let partitions: [String] }
            let availablePartitions: [Partition]
        }
        let r = try? JSONDecoder().decode(Response.self, from: data)
        return (r?.availablePartitions.flatMap(\.partitions) ?? []).sorted(by: >)
    }

    /// Every record for one settlement date, page by page.
    public func records(settlementDate: String, progress: @Sendable (Int) -> Void = { _ in }) async throws -> [ShortInterestRecord] {
        var all: [ShortInterestRecord] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page = try await fetchPage(settlementDate: settlementDate, offset: offset)
            all += page
            progress(all.count)
            if page.count < Self.pageSize { break }
            offset += Self.pageSize
        }
        return all
    }

    private func fetchPage(settlementDate: String, offset: Int) async throws -> [ShortInterestRecord] {
        await limiter.acquire()
        var req = URLRequest(url: URL(string: Self.base + "/data" + Self.dataset)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: Any] = [
            "limit": Self.pageSize, "offset": offset,
            "compareFilters": [["compareType": "EQUAL", "fieldName": "settlementDate", "fieldValue": settlementDate]],
            "fields": ["symbolCode", "currentShortPositionQuantity", "daysToCoverQuantity", "settlementDate"],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ProviderError.http(status: status, message: String(decoding: data.prefix(300), as: UTF8.self))
        }
        if data.isEmpty { return [] }
        do {
            return try JSONDecoder().decode([ShortInterestRecord].self, from: data)
        } catch {
            throw ProviderError.decoding("FINRA short interest: \(error)")
        }
    }
}

public enum ShortInterestCalculator {
    /// "BRK-B", "BRK.B", "BRK/B" → "BRKB".
    static func symbolKey(_ s: String) -> String {
        s.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Ticker → short interest as % of float. Float is shares outstanding minus the insider stake when
    /// the universe has an insider-ownership estimate, otherwise shares outstanding. Capped at 100.
    public static func percentOfFloat(_ records: [ShortInterestRecord], universe: [UniverseEntry],
                                      sharesOutstanding: [String: Double]) -> [String: Double] {
        var short: [String: Double] = [:]
        for r in records {
            guard let q = r.currentShortPositionQuantity, q >= 0 else { continue }
            short[symbolKey(r.symbolCode), default: 0] += q
        }
        var out: [String: Double] = [:]
        for e in universe {
            guard let q = short[symbolKey(e.ticker)], let outstanding = sharesOutstanding[e.ticker], outstanding > 0 else { continue }
            let insiders = min(max(e.values[ParameterID.insiderOwnership.rawValue] ?? 0, 0), 95)
            let float = outstanding * (1 - insiders / 100)
            out[e.ticker] = min(100, q / float * 100)
        }
        return out
    }

    public static func apply(_ pct: [String: Double], to universe: [UniverseEntry]) -> (universe: [UniverseEntry], updated: Int) {
        var u = universe
        var n = 0
        for i in u.indices {
            if let v = pct[u[i].ticker] {
                u[i].values[ParameterID.shortInterestPctFloat.rawValue] = v
                n += 1
            }
        }
        return (u, n)
    }
}

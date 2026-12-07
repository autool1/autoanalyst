import Foundation

public struct SyncProgress: Sendable, Equatable {
    public var done: Int
    public var total: Int
    public var current: String?
    public var failures: Int

    public init(done: Int = 0, total: Int = 0, current: String? = nil, failures: Int = 0) {
        self.done = done
        self.total = total
        self.current = current
        self.failures = failures
    }

    public var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
}

/// Builds the local screening universe: takes the largest N NYSE/Nasdaq companies from the SEC
/// list, then pulls profile + metrics for each from the market-data provider (rate-limited).
/// Results are saved every 20 companies, so the job can be stopped and resumed.
public actor UniverseSync {
    private let market: any MarketDataProvider
    private let listing: any FilingsProvider
    private let store: JSONStore
    private var profileCache: [String: CompanyProfile]

    public init(market: any MarketDataProvider, listing: any FilingsProvider, store: JSONStore) async {
        self.market = market
        self.listing = listing
        self.store = store
        self.profileCache = await store.load([String: CompanyProfile].self, from: StoreFiles.profileCache) ?? [:]
    }

    /// - Parameters:
    ///   - size: how many of the largest companies to include.
    ///   - maxAge: entries refreshed more recently than this are skipped.
    ///   - extra: additional (e.g. non-US) listings to include after the US companies.
    public func run(size: Int, existing: [UniverseEntry], extra: [ListedCompany] = [], maxAge: TimeInterval = 20 * 3600,
                    progress: @Sendable @escaping (SyncProgress, [UniverseEntry]) -> Void) async throws -> [UniverseEntry] {
        let companies = try await listing.listedCompanies()
        let us = companies
            .filter { ["NYSE", "NASDAQ"].contains(($0.exchange ?? "").uppercased()) || $0.exchange == "DEMO" }
            .prefix(size)
        let usTickers = Set(us.map(\.ticker))
        let wanted = Array(us) + extra.filter { !usTickers.contains($0.ticker) }

        var byTicker = Dictionary(existing.map { ($0.ticker, $0) }, uniquingKeysWith: { a, _ in a })
        var state = SyncProgress(total: wanted.count)
        let now = Date()

        for (i, company) in wanted.enumerated() {
            try Task.checkCancellation()
            state.current = company.ticker
            if let e = byTicker[company.ticker], now.timeIntervalSince(e.updatedAt) < maxAge {
                state.done += 1
                continue
            }
            do {
                let entry = try await fetchEntry(company)
                byTicker[company.ticker] = entry
            } catch {
                state.failures += 1
            }
            state.done += 1
            if i % 20 == 19 {
                let snapshot = Array(byTicker.values)
                try? await store.save(snapshot, to: StoreFiles.universe)
                try? await store.save(profileCache, to: StoreFiles.profileCache)
                progress(state, snapshot)
            } else {
                progress(state, [])
            }
        }
        let merged = Array(byTicker.values)
        try await store.save(merged, to: StoreFiles.universe)
        try? await store.save(profileCache, to: StoreFiles.profileCache)
        state.current = nil
        progress(state, merged)
        return merged
    }

    private func fetchEntry(_ company: ListedCompany) async throws -> UniverseEntry {
        let profile: CompanyProfile
        if let cached = profileCache[company.ticker] {
            profile = cached
        } else {
            profile = try await market.profile(company.ticker)
            profileCache[company.ticker] = profile
        }
        let raw = try await market.rawMetrics(company.ticker)
        // Price ≈ market cap / shares (both in millions); avoids a third API call per company.
        var price: Double?
        if let mc = raw["marketCapitalization"] ?? profile.marketCapMillions,
           let sh = profile.sharesOutstandingMillions, sh > 0 { price = mc / sh }
        return UniverseEntry(ticker: company.ticker, name: profile.name, sector: profile.sector,
                             country: profile.country, exchange: profile.exchange ?? company.exchange,
                             values: ParameterRegistry.normalize(finnhubMetrics: raw, price: price), updatedAt: Date())
    }
}


// MARK: - International listings

public protocol ExchangeListingProvider: Sendable {
    /// Common stocks listed on one exchange (Finnhub exchange codes, e.g. "L", "DE", "T").
    func listedSymbols(exchange: String) async throws -> [ListedCompany]
}

public enum GlobalExchanges {
    public struct Exchange: Hashable, Sendable, Identifiable {
        public let code: String
        public let name: String
        public var id: String { code }
    }

    public static let all: [Exchange] = [
        ("L", "London"), ("DE", "Germany (XETRA)"), ("PA", "Paris"), ("AS", "Amsterdam"), ("MI", "Milan"), ("MC", "Madrid"),
        ("SW", "Switzerland"), ("ST", "Stockholm"), ("CO", "Copenhagen"), ("WA", "Warsaw"), ("T", "Tokyo"), ("HK", "Hong Kong"),
        ("TO", "Toronto"), ("AX", "Australia"),
    ].map { Exchange(code: $0.0, name: $0.1) }
}

import Foundation

/// Fully offline demo data so every screen works before any API key is entered.
/// All companies are fictional; tickers contain a digit so they can never be mistaken
/// for real US listings.
public struct DemoProvider: MarketDataProvider, PriceHistoryProvider, FilingsProvider, MacroProvider {
    public let name = "Demo data"

    public init() {}

    struct DemoCompany {
        let ticker: String
        let name: String
        let sector: String
        let raw: [String: Double]
        let price: Double
    }

    static let sectors: [(String, pe: Double, growth: Double, margin: Double, debt: Double, div: Double)] = [
        ("Technology", 28, 14, 24, 0.4, 0.6), ("Semiconductors", 24, 16, 26, 0.3, 1.0),
        ("Banking", 11, 5, 28, 1.2, 3.2), ("Pharmaceuticals", 16, 6, 20, 0.6, 2.6),
        ("Retail", 19, 7, 6, 0.9, 1.6), ("Energy", 10, 4, 12, 0.5, 3.8),
        ("Utilities", 17, 3, 13, 1.5, 3.6), ("Industrials", 20, 7, 12, 0.8, 1.8),
        ("Media", 18, 5, 14, 1.1, 1.2), ("Insurance", 12, 6, 11, 0.4, 2.4),
        ("Biotechnology", 35, 20, 4, 0.2, 0.0), ("Real Estate", 22, 4, 30, 1.4, 4.2),
    ]

    static let prefixes = ["Aster", "Borea", "Cobalt", "Dune", "Ember", "Fjord", "Granite", "Halcyon", "Ion", "Juniper",
                           "Keystone", "Lumen", "Meridian", "Nimbus", "Orchid", "Pinnacle", "Quarry", "Riverstone"]
    static let suffixes = ["Systems", "Holdings", "Labs", "Group", "Works", "Partners", "Dynamics", "Industries"]

    static let companies: [DemoCompany] = {
        var rng = SeededRandom(seed: 42)
        var out: [DemoCompany] = []
        var usedTickers: Set<String> = []
        for (si, s) in sectors.enumerated() {
            for j in 0..<12 {
                // 18 prefixes × 8 suffixes = 144 unique names for 12 sectors × 12 companies.
                let n = si * 12 + j
                let prefix = prefixes[n % prefixes.count]
                let suffix = suffixes[(n / prefixes.count) % suffixes.count]
                var ticker = String(prefix.prefix(3)).uppercased() + String(suffix.prefix(1)) + String((si + j) % 10)
                while usedTickers.contains(ticker) { ticker = String(ticker.dropLast()) + String(Int.random(in: 0...9, using: &rng)) }
                usedTickers.insert(ticker)

                func jitter(_ base: Double, _ spread: Double) -> Double { base * (1 + Double.random(in: -spread...spread, using: &rng)) }
                let pe = max(4, jitter(s.pe, 0.6))
                let growth5 = jitter(s.growth, 0.9)
                let netMargin = jitter(s.margin, 0.6)
                let price = Double.random(in: 12...420, using: &rng)
                let mcap = exp(Double.random(in: log(400.0)...log(900_000.0), using: &rng))
                let ps = max(0.3, pe * netMargin / 100)
                let hi = price * Double.random(in: 1.02...1.6, using: &rng)
                let lo = price * Double.random(in: 0.55...0.98, using: &rng)
                let eps = price / pe
                var raw: [String: Double] = [:]
                raw["marketCapitalization"] = mcap
                raw["enterpriseValue"] = mcap * jitter(1.1, 0.2)
                raw["peTTM"] = pe
                raw["forwardPE"] = pe * jitter(0.88, 0.1)
                raw["psTTM"] = ps
                raw["pbQuarterly"] = max(0.4, jitter(3, 0.8))
                raw["ptbvQuarterly"] = max(0.5, jitter(4, 0.8))
                raw["pfcfShareTTM"] = max(3, pe * jitter(0.95, 0.4))
                raw["evEbitdaTTM"] = max(3, pe * 0.62)
                raw["evRevenueTTM"] = ps * 1.1
                raw["currentDividendYieldTTM"] = max(0, jitter(s.div, 0.7))
                raw["revenueGrowthTTMYoy"] = jitter(growth5, 0.8)
                raw["revenueGrowth3Y"] = jitter(growth5, 0.4)
                raw["revenueGrowth5Y"] = growth5
                raw["epsGrowthTTMYoy"] = jitter(growth5 * 1.2, 1.0)
                raw["epsGrowth3Y"] = jitter(growth5 * 1.1, 0.6)
                raw["epsGrowth5Y"] = jitter(growth5 * 1.1, 0.5)
                raw["focfCagr5Y"] = jitter(growth5, 0.9)
                raw["bookValueShareGrowth5Y"] = jitter(6, 0.8)
                raw["dividendGrowthRate5Y"] = s.div > 0 ? jitter(6, 0.8) : 0
                raw["grossMarginTTM"] = min(95, max(5, jitter(netMargin * 2.4, 0.3)))
                raw["grossMargin5Y"] = min(95, max(5, netMargin * 2.3))
                raw["operatingMarginTTM"] = netMargin * 1.3
                raw["pretaxMarginTTM"] = netMargin * 1.2
                raw["netProfitMarginTTM"] = netMargin
                raw["roeTTM"] = jitter(netMargin * 0.9, 0.5)
                raw["roe5Y"] = jitter(netMargin * 0.85, 0.4)
                raw["roaTTM"] = jitter(netMargin * 0.4, 0.5)
                raw["roiTTM"] = jitter(netMargin * 0.7, 0.5)
                raw["totalDebt/totalEquityQuarterly"] = max(0, jitter(s.debt, 0.7))
                raw["longTermDebt/equityQuarterly"] = max(0, jitter(s.debt * 0.8, 0.7))
                raw["currentRatioQuarterly"] = max(0.4, jitter(1.7, 0.5))
                raw["quickRatioQuarterly"] = max(0.3, jitter(1.3, 0.5))
                raw["netInterestCoverageTTM"] = jitter(14, 0.8)
                raw["assetTurnoverTTM"] = max(0.1, jitter(0.8, 0.6))
                raw["inventoryTurnoverTTM"] = max(1, jitter(7, 0.6))
                raw["receivablesTurnoverTTM"] = max(1, jitter(8, 0.5))
                raw["revenueEmployeeTTM"] = max(80_000, jitter(450_000, 0.6))
                raw["payoutRatioTTM"] = s.div > 0 ? max(0, jitter(45, 0.5)) : 0
                raw["13WeekPriceReturnDaily"] = jitter(3, 4)
                raw["26WeekPriceReturnDaily"] = jitter(6, 3)
                raw["52WeekPriceReturnDaily"] = jitter(12, 2.5)
                raw["yearToDatePriceReturnDaily"] = jitter(10, 2.5)
                raw["priceRelativeToS&P50052Week"] = jitter(0.5, 20)
                raw["beta"] = max(0.2, jitter(1.0, 0.5))
                raw["3MonthADReturnStd"] = max(0.6, jitter(1.8, 0.5))
                raw["52WeekHigh"] = hi
                raw["52WeekLow"] = lo
                raw["3MonthAverageTradingVolume"] = mcap / price / 400
                raw["epsTTM"] = eps
                raw["bookValuePerShareQuarterly"] = price / max(0.4, jitter(3, 0.6))
                out.append(DemoCompany(ticker: ticker, name: "\(prefix) \(suffix)", sector: s.0, raw: raw, price: price))
            }
        }
        return out
    }()

    static func seed(for ticker: String) -> UInt64 {
        ticker.unicodeScalars.reduce(UInt64(7)) { $0 &* 31 &+ UInt64($1.value) }
    }

    static func company(_ ticker: String) throws -> DemoCompany {
        guard let c = companies.first(where: { $0.ticker == ticker.uppercased() }) else { throw ProviderError.notFound(ticker) }
        return c
    }

    /// A ready-made screening universe from the demo companies.
    public static func universe() -> [UniverseEntry] {
        companies.map { c in
            var values = ParameterRegistry.normalize(finnhubMetrics: c.raw, price: c.price)
            let years = financials(for: c)
            let mc = c.raw["marketCapitalization"].map { $0 * 1_000_000 }
            for (k, v) in FundamentalsCalculator.derivedValues(years, marketCapUSD: mc) { values[k] = v }
            return UniverseEntry(ticker: c.ticker, name: c.name, sector: c.sector, country: "US",
                                 exchange: c.raw["marketCapitalization", default: 0] > 50_000 ? "NYSE" : "NASDAQ",
                                 values: values)
        }
    }

    // MARK: MarketDataProvider

    public func search(_ query: String) async throws -> [SymbolMatch] {
        let q = query.lowercased()
        return Self.companies
            .filter { $0.ticker.lowercased().hasPrefix(q) || $0.name.lowercased().contains(q) }
            .prefix(25)
            .map { SymbolMatch(ticker: $0.ticker, name: $0.name, type: "Common Stock (demo)", exchange: "DEMO") }
    }

    public func profile(_ ticker: String) async throws -> CompanyProfile {
        let c = try Self.company(ticker)
        return CompanyProfile(ticker: c.ticker, name: c.name, exchange: "DEMO", country: "US", currency: "USD",
                              sector: c.sector, industry: c.sector, ipoDate: "2004-06-15",
                              marketCapMillions: c.raw["marketCapitalization"],
                              sharesOutstandingMillions: (c.raw["marketCapitalization"] ?? 0) / c.price,
                              description: "\(c.name) is a fictional \(c.sector.lowercased()) company used for AutoAnalyst's demo mode.")
    }

    public func quote(_ ticker: String) async throws -> Quote {
        let c = try Self.company(ticker)
        let chg = c.price * 0.0123
        return Quote(price: c.price, change: chg, percentChange: 1.23, high: c.price * 1.01, low: c.price * 0.98,
                     open: c.price - chg, previousClose: c.price - chg, timestamp: Date())
    }

    public func rawMetrics(_ ticker: String) async throws -> [String: Double] { try Self.company(ticker).raw }

    public func news(_ ticker: String, days: Int) async throws -> [NewsItem] {
        let c = try Self.company(ticker)
        let headlines = ["\(c.name) reports quarterly results ahead of internal plan",
                         "\(c.name) announces new capital return programme",
                         "Sector review: what rising input costs mean for \(c.sector.lowercased())",
                         "\(c.name) names new chief financial officer",
                         "\(c.name) expands into two new markets"]
        return headlines.enumerated().map { i, h in
            NewsItem(id: "\(c.ticker)-\(i)", headline: h, summary: "Demo article. Connect a Finnhub key for real news.",
                     source: "Demo Wire", url: nil, date: Date().addingTimeInterval(Double(-i) * 86_400 * 3))
        }
    }

    public func analystSummary(_ ticker: String) async throws -> AnalystSummary {
        let c = try Self.company(ticker)
        var rng = SeededRandom(seed: Self.seed(for: c.ticker))
        let cal = Calendar(identifier: .gregorian)
        let trends: [RecommendationTrend] = (0..<6).reversed().map { m in
            let date = cal.date(byAdding: .month, value: -m, to: Date())!
            return RecommendationTrend(period: DateFormats.ymd.string(from: date), strongBuy: Int.random(in: 2...9, using: &rng),
                                       buy: Int.random(in: 4...14, using: &rng), hold: Int.random(in: 3...12, using: &rng),
                                       sell: Int.random(in: 0...3, using: &rng), strongSell: Int.random(in: 0...1, using: &rng))
        }
        let eps = c.raw["epsTTM"] ?? 1
        let earnings: [EarningsSurprise] = (0..<4).reversed().map { q in
            let est = eps / 4 * (1 + Double(3 - q) * 0.02)
            let act = est * Double.random(in: 0.94...1.1, using: &rng)
            let date = cal.date(byAdding: .month, value: -3 * q, to: Date())!
            return EarningsSurprise(period: DateFormats.ymd.string(from: date), actual: act, estimate: est,
                                    surprisePercent: (act / est - 1) * 100)
        }
        return AnalystSummary(trends: trends,
                              priceTarget: PriceTarget(high: c.price * 1.45, low: c.price * 0.8, mean: c.price * 1.14,
                                                       median: c.price * 1.12, lastUpdated: DateFormats.ymd.string(from: Date())),
                              ratingChanges: [RatingChange(firm: "Demo Securities", fromGrade: "Hold", toGrade: "Buy",
                                                           action: "up", date: Date().addingTimeInterval(-86_400 * 12))],
                              earnings: earnings, notes: ["Demo data: fictional analyst figures."])
    }

    public func peers(_ ticker: String) async throws -> [String] {
        let c = try Self.company(ticker)
        return Self.companies.filter { $0.sector == c.sector && $0.ticker != c.ticker }.prefix(6).map(\.ticker)
    }

    public func insiderTransactions(_ ticker: String) async throws -> [InsiderTransaction] {
        let c = try Self.company(ticker)
        return [
            InsiderTransaction(name: "Jordan Demo (CEO)", sharesAfter: 1_200_000, change: 15_000,
                               transactionDate: DateFormats.ymd.string(from: Date().addingTimeInterval(-86_400 * 20)),
                               price: c.price * 0.97, code: "P"),
            InsiderTransaction(name: "Sam Example (CFO)", sharesAfter: 310_000, change: -8_000,
                               transactionDate: DateFormats.ymd.string(from: Date().addingTimeInterval(-86_400 * 45)),
                               price: c.price * 0.93, code: "S"),
        ]
    }

    // MARK: PriceHistoryProvider

    public func history(_ ticker: String, from: Date, to: Date) async throws -> [PriceBar] {
        let c = try Self.company(ticker)
        var rng = SeededRandom(seed: Self.seed(for: c.ticker) &+ 1)
        let days = max(2, Int(to.timeIntervalSince(from) / 86_400))
        // Walk backwards from today's price so the chart ends at the quote.
        var closes = [c.price]
        for _ in 1..<days { closes.append(closes.last! / exp(Double.random(in: -0.022...0.0235, using: &rng))) }
        closes.reverse()
        return closes.enumerated().compactMap { i, close in
            let d = from.addingTimeInterval(Double(i) * 86_400)
            let wd = Calendar(identifier: .gregorian).component(.weekday, from: d)
            guard wd != 1 && wd != 7 else { return nil }
            return PriceBar(date: d, open: close * 0.995, high: close * 1.01, low: close * 0.99, close: close,
                            volume: Double.random(in: 1e5...5e6, using: &rng))
        }
    }

    // MARK: FilingsProvider

    public func listedCompanies() async throws -> [ListedCompany] {
        Self.companies.enumerated().map { i, c in ListedCompany(cik: 9_000_000 + i, name: c.name, ticker: c.ticker, exchange: "DEMO") }
    }

    public func filings(_ ticker: String, limit: Int) async throws -> [Filing] {
        _ = try Self.company(ticker)
        let forms: [(String, String?, String)] = [("8-K", "2.02,9.01", "Results of operations"), ("10-Q", nil, "Quarterly report"),
                                                  ("4", nil, "Statement of changes in beneficial ownership"),
                                                  ("SC 13G/A", nil, "Beneficial ownership >5%"), ("8-K", "7.01", "Regulation FD disclosure"),
                                                  ("10-K", nil, "Annual report"), ("DEF 14A", nil, "Proxy statement")]
        return forms.enumerated().map { i, f in
            Filing(accessionNumber: "0000000000-26-\(String(format: "%06d", i))", form: f.0,
                   filedAt: Date().addingTimeInterval(Double(-i) * 86_400 * 18), reportDate: nil,
                   description: f.2 + " (demo)", items: f.1, documentURL: nil, indexURL: nil)
        }
    }

    public func annualFinancials(_ ticker: String) async throws -> [AnnualFinancials] {
        Self.financials(for: try Self.company(ticker))
    }

    static func financials(for c: DemoCompany) -> [AnnualFinancials] {
        var rng = SeededRandom(seed: seed(for: c.ticker) &+ 2)
        let mcap = (c.raw["marketCapitalization"] ?? 1_000) * 1_000_000
        let ps = c.raw["psTTM"] ?? 2
        let growth = (c.raw["revenueGrowth5Y"] ?? 5) / 100
        let margin = (c.raw["netProfitMarginTTM"] ?? 10) / 100
        let thisYear = Calendar(identifier: .gregorian).component(.year, from: Date()) - 1
        return (0..<6).map { k in
            let year = thisYear - (5 - k)
            let rev = mcap / ps / pow(1 + growth, Double(5 - k))
            let wobble = Double.random(in: 0.85...1.15, using: &rng)
            var f = AnnualFinancials(fiscalYear: year)
            f.revenue = rev
            f.grossProfit = rev * min(0.9, margin * 2.4) * Double.random(in: 0.95...1.05, using: &rng)
            f.operatingIncome = rev * margin * 1.3 * wobble
            f.netIncome = rev * margin * wobble
            f.operatingCashFlow = rev * margin * 1.25 * Double.random(in: 0.8...1.3, using: &rng)
            f.capex = rev * 0.05
            f.totalAssets = rev * 1.4
            f.totalLiabilities = rev * 0.7
            f.currentAssets = rev * 0.5
            f.currentLiabilities = rev * 0.3
            f.equity = rev * 0.7
            f.cash = rev * 0.15
            f.longTermDebt = rev * 0.35
            f.retainedEarnings = rev * 0.4
            f.sharesOutstanding = mcap / c.price * (1 + Double(5 - k) * 0.01)
            f.epsDiluted = (f.netIncome ?? 0) / (f.sharesOutstanding ?? 1)
            f.researchAndDevelopment = rev * 0.06
            f.stockBasedComp = rev * 0.015
            return f
        }
    }

    // MARK: MacroProvider

    public func latest(_ series: MacroSeries) async throws -> MacroObservation {
        let v: Double
        switch series {
        case .fedFunds: v = 3.9
        case .treasury10Y: v = 4.2
        case .treasury2Y: v = 3.8
        case .curve2s10s: v = 0.4
        case .cpiInflation: v = 2.8
        case .unemployment: v = 4.3
        case .payrolls: v = 120
        case .realGDPGrowth: v = 2.0
        case .wtiOil: v = 68
        case .natGas: v = 3.4
        case .copper: v = 9_800
        case .vix: v = 16
        case .highYieldSpread: v = 3.1
        case .dollarIndex: v = 122
        }
        return MacroObservation(seriesID: series.fredID, date: "demo", value: v)
    }
}

/// Deterministic generator so demo data is stable between launches.
public struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

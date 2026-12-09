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
        RelativeValue.annotate(rawUniverse())
    }

    static func rawUniverse() -> [UniverseEntry] {
        companies.map { c in
            var values = ParameterRegistry.normalize(finnhubMetrics: c.raw, price: c.price)
            let years = financials(for: c)
            let mc = c.raw["marketCapitalization"].map { $0 * 1_000_000 }
            for (k, v) in FundamentalsCalculator.derivedValues(years, marketCapUSD: mc) { values[k] = v }
            // Fictional 13F ownership: larger companies tend to be more widely held.
            let size = min(1, log10(max(c.raw["marketCapitalization"] ?? 1_000, 1)) / 6)
            values[ParameterID.institutionalOwnership.rawValue] = 25 + 55 * size + Double(seed(for: c.ticker) % 15)
            // Fictional insider stakes: mostly small, some founder-led companies with large ones.
            let s = seed(for: c.ticker)
            values[ParameterID.insiderOwnership.rawValue] = s % 7 == 0 ? 15 + Double(s % 30) : Double(s % 40) / 10
            values[ParameterID.shortInterestPctFloat.rawValue] = s % 11 == 0 ? 12 + Double(s % 15) : 0.5 + Double(s % 60) / 10
            // Fictional ownership signals.
            values[ParameterID.insiderBuyers90D.rawValue] = s % 9 == 0 ? Double(3 + s % 3) : Double(s % 3 == 0 ? 1 : 0)
            values[ParameterID.insiderNetBuying12M.rawValue] = s % 9 == 0 ? Double(s % 40) / 100 : -Double(s % 25) / 100
            values[ParameterID.shortDaysToCover.rawValue] = 0.5 + Double(s % 70) / 10
            values[ParameterID.shortInterestChange.rawValue] = Double(Int(s % 61) - 25)
            values[ParameterID.institutionalOwnershipChange.rawValue] = Double(Int(s % 81) - 40) / 10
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
                                                  ("10-K", nil, "Annual report"), ("DEF 14A", nil, "Proxy statement"),
                                                  ("10-K", nil, "Annual report (prior year)")]
        var out = forms.enumerated().map { i, f in
            Filing(accessionNumber: "0000000000-26-\(String(format: "%06d", i))", form: f.0,
                   filedAt: Date().addingTimeInterval(Double(-i) * 86_400 * 18),
                   reportDate: f.0.hasPrefix("10-") ? DateFormats.ymd.string(from: Date().addingTimeInterval(Double(-i) * 86_400 * 18 - 35 * 86_400)) : nil,
                   description: f.2 + " (demo)", items: f.1, documentURL: nil, indexURL: nil)
        }
        // Three earlier quarterly results releases, so guidance can be followed over time.
        for q in 1...3 {
            out.append(Filing(accessionNumber: "0000000000-26-\(String(format: "%06d", forms.count + q - 1))", form: "8-K",
                              filedAt: Date().addingTimeInterval(Double(-q) * 86_400 * 91), reportDate: nil,
                              description: "Results of operations (demo)", items: "2.02,9.01", documentURL: nil, indexURL: nil))
        }
        return out.sorted { $0.filedAt > $1.filedAt }
    }

    public func annualFinancials(_ ticker: String) async throws -> [AnnualFinancials] {
        Self.financials(for: try Self.company(ticker))
    }

    /// Synthesises a quarterly or annual history from the demo financials.
    public func filingNumbers(_ ticker: String, filing: Filing) async throws -> FilingNumbers? {
        let c = try Self.company(ticker)
        let years = Self.financials(for: c)
        let annual = filing.form.uppercased().hasPrefix("10-K")
        guard filing.form.uppercased().hasPrefix("10-") else { return nil }
        let cal = Calendar(identifier: .gregorian)
        // Period ends: year-ends for 10-K; quarter-ends for 10-Q.
        var ends: [(end: Date, start: Date, scale: Double, yearIndex: Int)] = []
        if annual {
            for (i, y) in years.enumerated() {
                let e = cal.date(from: DateComponents(year: y.fiscalYear, month: 12, day: 31))!
                ends.append((e, cal.date(byAdding: .day, value: -364, to: e)!, 1, i))
            }
        } else {
            // 10-Qs cover Q1–Q3 (Q4 is in the 10-K): nine quarters over the last three years.
            for (yi, y) in years.enumerated().suffix(3) {
                for month in [3, 6, 9] {
                    guard let e = cal.date(from: DateComponents(year: y.fiscalYear, month: month + 1, day: 0)) else { continue }
                    ends.append((e, cal.date(byAdding: .day, value: -90, to: e)!, 0.24 + Double(month) * 0.002, yi))
                }
            }
        }
        var rng = SeededRandom(seed: Self.seed(for: c.ticker) &+ 9)
        /// `flow`: has a start date; `scaled`: quarterly value is a fraction of the annual one.
        func series(_ f: (AnnualFinancials) -> Double?, flow: Bool, scaled: Bool) -> [FactPoint] {
            ends.compactMap { p in
                guard let v = f(years[p.yearIndex]) else { return nil }
                let wobble = Double.random(in: 0.97...1.03, using: &rng)
                return FactPoint(start: flow ? DateFormats.ymd.string(from: p.start) : nil, end: DateFormats.ymd.string(from: p.end),
                                 value: v * (scaled ? p.scale : 1) * wobble, form: filing.form, filed: nil, accession: nil)
            }
        }
        let lines: [(key: String, value: (AnnualFinancials) -> Double?, flow: Bool, scaled: Bool)] = [
            ("revenue", { $0.revenue }, true, true), ("grossProfit", { $0.grossProfit }, true, true),
            ("rnd", { $0.researchAndDevelopment }, true, true), ("operatingIncome", { $0.operatingIncome }, true, true),
            ("netIncome", { $0.netIncome }, true, true), ("eps", { $0.epsDiluted }, true, true),
            ("dilutedShares", { $0.sharesOutstanding }, true, false),
            ("operatingCashFlow", { $0.operatingCashFlow }, true, true), ("capex", { $0.capex }, true, true),
            ("cash", { $0.cash }, false, false), ("totalAssets", { $0.totalAssets }, false, false),
            ("longTermDebt", { $0.longTermDebt }, false, false), ("equity", { $0.equity }, false, false),
        ]
        var items: [FilingLineItem] = []
        for line in lines {
            guard let spec = LineItemCatalog.items.first(where: { $0.key == line.key }) else { continue }
            let h = series(line.value, flow: line.flow, scaled: line.scaled)
            guard let current = h.last, let e = current.endDate else { continue }
            let prior = h.first { p in
                guard let d = p.endDate else { return false }
                return abs(e.timeIntervalSince(d) / 86_400 - 365) < 20
            }
            items.append(FilingLineItem(spec: spec, current: current, prior: prior, history: h))
        }
        guard let end = items.first?.current.end else { return nil }
        return FilingNumbers(periodEnd: end, periodLabel: annual ? "12 months" : "3 months", items: items)
    }

    public func filingDocument(_ ticker: String, filing: Filing) async throws -> FilingDocument {
        let c = try Self.company(ticker)
        let growth = c.raw["revenueGrowthTTMYoy"] ?? c.raw["revenueGrowth5Y"] ?? 5
        let name = c.name
        let mdna = """
        Overview. \(name) is a fictional company used to demonstrate AutoAnalyst. All figures in this document are synthetic.
        Revenue increased \(String(format: "%.1f", growth))% compared with the prior-year period, driven primarily by higher unit volumes in our core segment and the full-period contribution of products launched last year, partially offset by lower pricing in certain regions.
        Gross margin was affected by a favourable product mix and lower freight costs, partially offset by higher component costs. We expect gross margin to remain within our long-term range next quarter.
        Research and development expense increased as we expanded engineering headcount to support our next product cycle. Selling, general and administrative expense grew more slowly than revenue, reflecting operating leverage.
        Operating income increased as a result of the factors above. Our effective tax rate was broadly unchanged.
        Liquidity and capital resources. Cash provided by operating activities was strong and funded capital expenditures for new manufacturing capacity, our quarterly dividend and share repurchases under the existing authorisation. We believe our cash and cash equivalents, together with available borrowing capacity, are sufficient to meet our needs for at least the next twelve months. Long-term debt was unchanged; our notes mature between 2029 and 2034.
        """
        // The prior-year 10-K (last in the demo list) has an older version of the risk factors, so the diff has something to show.
        let isPriorYear = filing.accessionNumber.hasSuffix("000007")
        let risks = isPriorYear ? """
        Our results depend on demand in a small number of end markets; a slowdown in those markets could reduce revenue.
        We rely on a limited number of suppliers for certain components, and supply disruptions could hurt our results.
        Changes in interest rates and foreign exchange rates may affect our financial results and the value of our investments.
        Our historical growth rates may not be sustainable, and we may not be able to manage our expansion into new regions effectively.
        """ : """
        Our results depend on demand in a small number of end markets; a slowdown in those markets could reduce revenue.
        We rely on a limited number of suppliers for certain components, and supply disruptions or cost increases could hurt our gross margin.
        Changes in interest rates and foreign exchange rates may affect our financial results and the value of our investments.
        We are increasing our use of AI tools in product development and customer support, which introduces regulatory, security and reputational risks.
        """
        if filing.form.uppercased().hasPrefix("10-") {
            let is10Q = filing.form.uppercased().hasPrefix("10-Q")
            return FilingDocument(sections: [
                FilingSection(key: is10Q ? "2" : "7", title: is10Q ? "Item 2. Management's Discussion & Analysis" : "Item 7. Management's Discussion & Analysis", text: mdna),
                FilingSection(key: "1A", title: "Item 1A. Risk Factors", text: risks),
            ], sourceURLs: [])
        }
        let release = """
        \(name) reports results (demo press release). Revenue grew \(String(format: "%.1f", growth))% year over year.         "We delivered another quarter of disciplined execution," said the chief executive officer of this fictional company.         The company reaffirmed its full-year outlook and announced a quarterly dividend.
        """
        return FilingDocument(sections: [FilingSection(key: "EX-99.1", title: "Exhibit 99.1 — Press release (demo)", text: release)], sourceURLs: [])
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
            f.costOfRevenue = rev - (f.grossProfit ?? 0)
            f.sga = rev * 0.18 * Double.random(in: 0.95...1.05, using: &rng)
            f.depreciation = rev * 0.04
            f.receivables = rev * 0.12 * Double.random(in: 0.9...1.1, using: &rng)
            f.inventory = rev * 0.09 * Double.random(in: 0.9...1.1, using: &rng)
            f.ppeNet = rev * 0.45
            f.goodwill = rev * 0.2
            f.acquisitions = k % 3 == 0 ? rev * 0.04 : 0
            f.interestExpense = (f.longTermDebt ?? 0) * 0.045
            f.pretaxIncome = (f.netIncome ?? 0) / 0.79
            f.incomeTax = (f.pretaxIncome ?? 0) * 0.21
            f.buybacks = rev * 0.03
            let yield = c.raw["currentDividendYieldTTM"] ?? c.raw["dividendYieldIndicatedAnnual"] ?? 0
            if yield > 0 {
                let dps = c.price * yield / 100 / pow(1.06, Double(5 - k))     // ~6% annual dividend growth
                f.dividendsPerShare = (dps * 100).rounded() / 100
                f.dividendsPaid = dps * (f.sharesOutstanding ?? 0)
            }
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
        case .treasury3M: v = 3.7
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

// MARK: - Demo calendar

extension DemoProvider: EarningsCalendarProvider, MacroCalendarProvider {
    public func earningsCalendar(from: Date, to: Date, ticker: String?) async throws -> [CalendarEvent] {
        let span = max(1, Int(to.timeIntervalSince(from) / 86_400))
        let list = ticker.map { t in Self.companies.filter { $0.ticker == t } } ?? Self.companies
        return list.compactMap { c in
            let offset = Int(Self.seed(for: c.ticker) % UInt64(max(1, min(span, 90))))
            guard offset <= span else { return nil }
            let d = from.addingTimeInterval(Double(offset) * 86_400)
            let eps = (c.raw["epsTTM"] ?? 4) / 4
            return CalendarEvent(kind: .earnings, date: DateFormats.ymd.string(from: d), ticker: c.ticker, title: "\(c.ticker) earnings (demo)",
                                 detail: offset % 2 == 0 ? "Before market open" : "After market close", epsEstimate: (eps * 100).rounded() / 100)
        }
    }

    public func releaseCalendar(from: Date, to: Date) async throws -> [CalendarEvent] {
        let releases: [(Int, String)] = [(3, "CPI inflation"), (5, "Jobs report (payrolls, unemployment)"), (12, "FOMC (Fed decision / minutes)"),
                                         (17, "Retail sales"), (24, "GDP"), (27, "PCE inflation & spending")]
        var out: [CalendarEvent] = []
        var month = from
        while month <= to {
            for (dayOffset, label) in releases {
                let d = month.addingTimeInterval(Double(dayOffset) * 86_400)
                if d >= from && d <= to {
                    out.append(CalendarEvent(kind: .macro, date: DateFormats.ymd.string(from: d), ticker: nil, title: label, detail: label + " (demo date)"))
                }
            }
            month = month.addingTimeInterval(30 * 86_400)
        }
        return out
    }
}

// MARK: - Demo macro history

extension DemoProvider {
    /// Smooth synthetic series ending at the demo "latest" values.
    public func observations(_ fredID: String, from: Date) async throws -> [MacroObservation] {
        let levels: [String: (end: Double, swing: Double, monthly: Bool)] = [
            "DFF": (3.9, 1.6, false), "DGS10": (4.2, 0.9, false), "DGS2": (3.8, 1.2, false), "T10Y2Y": (0.4, 0.8, false),
            "T10Y3M": (0.3, 0.9, false), "DGS3MO": (3.7, 1.5, false), "DGS1MO": (3.8, 1.5, false), "DGS6MO": (3.7, 1.4, false),
            "DGS1": (3.6, 1.3, false), "DGS5": (3.9, 1.0, false), "DGS30": (4.6, 0.7, false),
            "CPIAUCSL": (320, 0, true), "UNRATE": (4.3, 0.6, true), "PAYEMS": (160_000, 0, true), "A191RL1Q225SBEA": (2.0, 1.5, true),
            "DCOILWTICO": (68, 14, false), "DHHNGSP": (3.4, 1.2, false), "PCOPPUSDM": (9_800, 900, true), "VIXCLS": (16, 5, false),
            "BAMLH0A0HYM2": (3.1, 0.8, false), "DTWEXBGS": (122, 4, false), "ICSA": (225_000, 25_000, false),
        ]
        guard let spec = levels[fredID] else { throw ProviderError.notFound(fredID) }
        let step: TimeInterval = spec.monthly ? 30.4375 * 86_400 : 7 * 86_400
        let n = max(2, Int(Date().timeIntervalSince(from) / step))
        var rng = SeededRandom(seed: Self.seed(for: fredID))
        return (0..<n).map { k in
            let t = Double(k) / Double(n - 1)                    // 0 … 1, last = today
            let date = from.addingTimeInterval(Double(k) * step)
            let value: Double
            switch fredID {
            case "CPIAUCSL": value = spec.end / pow(1.028, Double(n - 1 - k) / 12)        // 2.8% a year
            case "PAYEMS": value = spec.end - Double(n - 1 - k) * 140                        // +140k a month
            default:
                let wave = sin(t * 3 * .pi) * spec.swing * (1 - t)
                value = spec.end + wave + Double.random(in: -0.04...0.04, using: &rng) * spec.swing
            }
            return MacroObservation(seriesID: fredID, date: DateFormats.ymd.string(from: date), value: value)
        }
    }
}

// MARK: - Demo 13F

extension DemoProvider: FundHoldingsProvider {
    public func fundReports(cik: Int, count: Int) async throws -> (name: String, reports: [FundReport]) {
        let names = ["Demo Value Partners", "Demo Growth Capital", "Demo Quality Fund"]
        let name = names[abs(cik) % names.count]
        var rng = SeededRandom(seed: UInt64(abs(cik)) &+ 77)
        let picks = Self.companies.shuffled(using: &rng).prefix(14)
        var reports: [FundReport] = []
        for q in 0..<max(1, min(count, 4)) {
            let filed = Date().addingTimeInterval(-Double(q) * 91 * 86_400 - 20 * 86_400)
            let holdings: [FundHolding] = picks.enumerated().compactMap { i, c in
                // Older quarters miss a couple of names (so the newest shows "new" positions) and have different sizes.
                if q > 0 && i < 2 { return nil }
                if q == 0 && i == 13 { return nil }
                let shares = Double(1_000_000 * (14 - i)) * (1 + Double(q) * (i % 3 == 0 ? 0.25 : -0.1))
                return FundHolding(cusip: String(format: "DEMO%05d", i), issuer: c.name.uppercased(), titleOfClass: "COM",
                                   value: shares * c.price, shares: shares, putCall: nil, ticker: c.ticker)
            }
            reports.append(FundReport(cik: cik, fundName: name, accession: "demo-13f-\(cik)-\(q)", filedAt: filed,
                                      period: DateFormats.ymd.string(from: filed.addingTimeInterval(-45 * 86_400)), holdings: holdings))
        }
        return (name, reports)
    }
}

// MARK: - Demo segments

extension DemoProvider: SegmentProvider {
    public func segments(_ ticker: String, filing: Filing) async throws -> [SegmentBreakdown] {
        let c = try Self.company(ticker)
        guard filing.form.uppercased().hasPrefix("10-"), let rev = Self.financials(for: c).last?.revenue else { return [] }
        let scale = filing.form.uppercased().hasPrefix("10-Q") ? 0.25 : 1
        func rows(_ parts: [(String, Double, Double)]) -> [SegmentRow] {
            parts.map { SegmentRow(member: "demo:\($0.0.replacingOccurrences(of: " ", with: ""))Member", label: $0.0, value: rev * scale * $0.1,
                                   prior: rev * scale * $0.1 / (1 + $0.2), operatingIncome: rev * scale * $0.1 * 0.2) }
        }
        let end = filing.reportDate ?? DateFormats.ymd.string(from: filing.filedAt)
        return [
            SegmentBreakdown(axis: "StatementBusinessSegmentsAxis", title: "Business segments", periodEnd: end,
                             rows: rows([("Core Products", 0.62, 0.05), ("Services", 0.28, 0.14), ("New Ventures", 0.10, 0.40)])),
            SegmentBreakdown(axis: "StatementGeographicalAxis", title: "Geography", periodEnd: end,
                             rows: rows([("Americas", 0.55, 0.06), ("Europe", 0.27, 0.03), ("Asia Pacific", 0.18, 0.12)])),
        ]
    }
}

extension DemoProvider: ExchangeListingProvider {
    public func listedSymbols(exchange: String) async throws -> [ListedCompany] { [] }
}


extension DemoProvider: SpecialSituationsProvider {
    public func specialSituations(days: Int) async throws -> [SpecialSituation] {
        let u = Self.universe()
        guard u.count > 12 else { return [] }
        let now = Date()
        func ago(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
        func x(_ kind: SpecialSituation.Kind, _ e: UniverseEntry, _ others: [String], _ first: Double, _ last: Double, _ n: Int, _ form: String) -> SpecialSituation {
            SpecialSituation(kind: kind, company: e.name, ticker: e.ticker, cik: nil, otherParties: others, firstFiled: ago(first), lastFiled: ago(last),
                             filingCount: n, latestForm: form, latestAccession: "demo-\(kind.rawValue)-\(e.ticker)", documentURL: nil)
        }
        return [
            x(.tenderOffer, u[3], ["Northwind Holdings"], 12, 1, 4, "SC TO-T/A"),
            x(.activistStake, u[7], ["Litware Capital Partners"], 2, 2, 1, "SCHEDULE 13D"),
            x(.spinOff, u[2], [], 40, 5, 3, "10-12B/A"),
            x(.mergerVote, u[9], [], 20, 8, 2, "DEFM14A"),
            x(.goingPrivate, u[11], ["Founder group"], 30, 15, 2, "SC 13E3/A"),
            x(.buybackTender, u[5], [], 18, 18, 1, "SC TO-I"),
        ].filter { now.timeIntervalSince($0.lastFiled) <= Double(days) * 86_400 }
    }
}

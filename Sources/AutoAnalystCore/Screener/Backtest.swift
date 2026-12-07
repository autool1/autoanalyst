import Foundation

/// Annual fundamentals for every filer for one calendar year (point in time: as reported for that year).
public protocol HistoricalFundamentalsProvider: Sendable {
    func annualFrames(year: Int) async throws -> [Int: AnnualFinancials]   // cik -> financials
}

/// Backtests a thesis profile: each spring (after 10-Ks are out) rank the companies using only data
/// that was public then, hold the top N equally weighted for a year, compare with the whole test universe.
public struct BacktestPeriod: Hashable, Sendable, Identifiable {
    public var id: Date { start }
    public let start: Date
    public let end: Date
    public let fiscalYear: Int
    public let picks: [String]
    public let pickReturn: Double          // %
    public let benchmarkReturn: Double     // % (equal weight, all companies with prices)
    public let pickReturns: [String: Double]
}

public struct BacktestResult: Hashable, Sendable {
    public let periods: [BacktestPeriod]
    public let usedCriteria: [ParameterID]
    public let droppedCriteria: [ParameterID]
    public let universeSize: Int
    public let topN: Int

    public var cumulativePicks: Double { periods.reduce(1) { $0 * (1 + $1.pickReturn / 100) } * 100 - 100 }
    public var cumulativeBenchmark: Double { periods.reduce(1) { $0 * (1 + $1.benchmarkReturn / 100) } * 100 - 100 }
    public var years: Double {
        guard let f = periods.first, let l = periods.last else { return 0 }
        return l.end.timeIntervalSince(f.start) / (365.25 * 86_400)
    }
    public var cagrPicks: Double? { years >= 0.5 ? (pow(1 + cumulativePicks / 100, 1 / years) - 1) * 100 : nil }
    public var cagrBenchmark: Double? { years >= 0.5 ? (pow(1 + cumulativeBenchmark / 100, 1 / years) - 1) * 100 : nil }
    public var hitRate: Double {
        periods.isEmpty ? 0 : Double(periods.filter { $0.pickReturn > $0.benchmarkReturn }.count) / Double(periods.count) * 100
    }
}

public enum BacktestEngine {
    /// Parameters that can be rebuilt historically from SEC annual data plus a price.
    public static let historicalParameters: Set<ParameterID> = [
        .marketCap, .peTTM, .earningsYield, .priceToSales, .priceToBook, .priceToFCF, .fcfYield, .dividendYield,
        .revenueGrowthYoY, .epsGrowthYoY, .grossMargin, .operatingMargin, .netMargin, .fcfMargin, .roe, .roa,
        .debtToEquity, .longTermDebtToEquity, .currentRatio, .altmanZ, .piotroskiF, .payoutRatio,
        .shareCountChange1Y, .rdToRevenue, .sbcToRevenue, .capexToRevenue, .revenueTTM,
    ]

    /// Values as they would have looked at a date, from the current and prior year's annual data and a price.
    public static func pointInTimeValues(current c: AnnualFinancials, prior: AnnualFinancials?, price: Double) -> [String: Double] {
        var v: [String: Double] = [:]
        func set(_ p: ParameterID, _ x: Double?) { if let x, x.isFinite { v[p.rawValue] = x } }
        let shares = c.sharesOutstanding
        let mcap = shares.map { $0 * price }
        set(.marketCap, mcap.map { $0 / 1e6 })
        set(.revenueTTM, c.revenue.map { $0 / 1e6 })
        if let eps = c.epsDiluted { set(.earningsYield, eps / price * 100); if eps > 0 { set(.peTTM, price / eps) } }
        if let mcap {
            if let r = c.revenue, r > 0 { set(.priceToSales, mcap / r) }
            if let e = c.equity, e > 0 { set(.priceToBook, mcap / e) }
            if let fcf = c.freeCashFlow {
                set(.fcfYield, fcf / mcap * 100)
                if fcf > 0 { set(.priceToFCF, mcap / fcf) }
            }
        }
        if let dps = c.dividendsPerShare { set(.dividendYield, dps / price * 100) }
        else if let paid = c.dividendsPaid, let mcap, mcap > 0 { set(.dividendYield, abs(paid) / mcap * 100) }
        if let r = c.revenue, r > 0 {
            set(.grossMargin, c.grossProfit.map { $0 / r * 100 })
            set(.operatingMargin, c.operatingIncome.map { $0 / r * 100 })
            set(.netMargin, c.netIncome.map { $0 / r * 100 })
            set(.fcfMargin, c.freeCashFlow.map { $0 / r * 100 })
        }
        if let ni = c.netIncome {
            if let e = c.equity, e > 0 { set(.roe, ni / e * 100) }
            if let a = c.totalAssets, a > 0 { set(.roa, ni / a * 100) }
            if ni > 0, let paid = c.dividendsPaid { set(.payoutRatio, abs(paid) / ni * 100) }
        }
        if let e = c.equity, e > 0, let d = c.longTermDebt {
            set(.longTermDebtToEquity, d / e)
            set(.debtToEquity, d / e)
        }
        if let ca = c.currentAssets, let cl = c.currentLiabilities, cl > 0 { set(.currentRatio, ca / cl) }
        if let p = prior {
            if let r1 = c.revenue, let r0 = p.revenue, r0 > 0 { set(.revenueGrowthYoY, (r1 / r0 - 1) * 100) }
            if let e1 = c.epsDiluted, let e0 = p.epsDiluted, e0 > 0 { set(.epsGrowthYoY, (e1 / e0 - 1) * 100) }
        }
        for (k, x) in FundamentalsCalculator.derivedValues(prior.map { [$0, c] } ?? [c], marketCapUSD: mcap) { v[k] = x }
        return v
    }

    static func price(_ bars: [PriceBar], onOrBefore date: Date) -> Double? {
        bars.last { $0.date <= date && $0.date > date.addingTimeInterval(-10 * 86_400) }?.close
    }

    /// - Parameters:
    ///   - companies: (ticker, cik, sector) of the test universe.
    ///   - frames: fiscal year -> cik -> financials (must include the year before the first rebalance year).
    ///   - prices: ticker -> daily bars covering the whole test.
    public static func run(profile: ThesisProfile, companies: [(ticker: String, cik: Int, sector: String?)],
                           frames: [Int: [Int: AnnualFinancials]], prices: [String: [PriceBar]],
                           fiscalYears: [Int], topN: Int, customMetrics: [CustomMetric] = [], now: Date = Date()) -> BacktestResult {
        let used = profile.criteria.map(\.parameter).filter { historicalParameters.contains($0) }
        let dropped = profile.criteria.map(\.parameter).filter { !historicalParameters.contains($0) }
        var historical = profile
        historical.criteria = profile.criteria.filter { historicalParameters.contains($0.parameter) }
        let cal = Calendar(identifier: .gregorian)
        let sortedPrices = prices.mapValues { $0.sorted { $0.date < $1.date } }

        var periods: [BacktestPeriod] = []
        let years = fiscalYears.sorted()
        for (i, fy) in years.enumerated() {
            // Rebalance mid-April of the following year, once December 10-Ks are public.
            guard let start = cal.date(from: DateComponents(year: fy + 1, month: 4, day: 15)), start < now else { continue }
            let end = i + 1 < years.count ? (cal.date(from: DateComponents(year: years[i + 1] + 1, month: 4, day: 15)) ?? now) : now
            let endDate = min(end, now)
            guard let current = frames[fy] else { continue }
            let prior = frames[fy - 1]

            var entries: [UniverseEntry] = []
            var forward: [String: Double] = [:]
            for c in companies {
                guard let bars = sortedPrices[c.ticker], let p0 = price(bars, onOrBefore: start), let p1 = price(bars, onOrBefore: endDate),
                      p0 > 0 else { continue }
                forward[c.ticker] = (p1 / p0 - 1) * 100
                guard let f = current[c.cik] else { continue }
                let values = pointInTimeValues(current: f, prior: prior?[c.cik], price: p0)
                entries.append(UniverseEntry(ticker: c.ticker, name: c.ticker, sector: c.sector, values: values))
            }
            guard !forward.isEmpty else { continue }
            let ranked = Screener.run(historical, universe: entries, customMetrics: customMetrics).filter { $0.coverage > 0.5 }
            let picks = ranked.prefix(topN).map(\.entry.ticker)
            let pickReturns = Dictionary(uniqueKeysWithValues: picks.compactMap { t in forward[t].map { (t, $0) } })
            let pickReturn = pickReturns.isEmpty ? 0 : pickReturns.values.reduce(0, +) / Double(pickReturns.count)
            let bench = forward.values.reduce(0, +) / Double(forward.count)
            periods.append(BacktestPeriod(start: start, end: endDate, fiscalYear: fy, picks: picks, pickReturn: pickReturn,
                                          benchmarkReturn: bench, pickReturns: pickReturns))
        }
        return BacktestResult(periods: periods, usedCriteria: used, droppedCriteria: dropped, universeSize: companies.count, topN: topN)
    }

    public static let caveats = [
        "Survivorship bias: the test universe is today's list of companies, so firms that failed or were acquired are missing. This flatters results.",
        "Point-in-time fundamentals assume December fiscal years and 10-Ks public by mid-April; other fiscal calendars are approximated.",
        "Returns are price-only (no dividends), equal-weighted, without costs or taxes.",
        "Criteria that need data the SEC filings don't contain (forward estimates, momentum, ownership) are ignored in the test.",
    ]
}

// MARK: - Providers

extension EdgarDeepSync {
    /// Broader concept list for backtests (adds EPS, equity, cash, dividends, SBC and current items).
    static let backtestConcepts: [Concept] = concepts + [
        Concept(path: \.epsDiluted, tags: ["EarningsPerShareDiluted"], unit: "USD/shares", instant: false),
        Concept(path: \.equity, tags: ["StockholdersEquity"], unit: "USD", instant: true),
        Concept(path: \.cash, tags: ["CashAndCashEquivalentsAtCarryingValue"], unit: "USD", instant: true),
        Concept(path: \.dividendsPaid, tags: ["PaymentsOfDividends", "PaymentsOfDividendsCommonStock"], unit: "USD", instant: false),
        Concept(path: \.dividendsPerShare, tags: ["CommonStockDividendsPerShareDeclared"], unit: "USD/shares", instant: false),
    ]

    public func annualFrames(year: Int) async throws -> [Int: AnnualFinancials] {
        guard configured else { throw ProviderError.missingConfiguration("SEC contact e-mail (required by the SEC for EDGAR access)") }
        var out: [Int: AnnualFinancials] = [:]
        for concept in Self.backtestConcepts {
            var filled: Set<Int> = []
            for tag in concept.tags {
                try Task.checkCancellation()
                let period = concept.instant ? "CY\(year)Q4I" : "CY\(year)"
                let values = (try? await frame(tag: tag, unit: concept.unit, period: period)) ?? [:]
                for (cik, v) in values where !filled.contains(cik) {
                    out[cik, default: AnnualFinancials(fiscalYear: year)][keyPath: concept.path] = v
                    filled.insert(cik)
                }
            }
        }
        return out
    }
}

extension EdgarProvider: HistoricalFundamentalsProvider {
    public func annualFrames(year: Int) async throws -> [Int: AnnualFinancials] {
        try await EdgarDeepSync(edgar: self).annualFrames(year: year)
    }
}

extension DemoProvider: HistoricalFundamentalsProvider {
    public func annualFrames(year: Int) async throws -> [Int: AnnualFinancials] {
        var out: [Int: AnnualFinancials] = [:]
        for (i, c) in Self.companies.enumerated() {
            if let f = Self.financials(for: c).first(where: { $0.fiscalYear == year }) { out[9_000_000 + i] = f }
        }
        return out
    }
}

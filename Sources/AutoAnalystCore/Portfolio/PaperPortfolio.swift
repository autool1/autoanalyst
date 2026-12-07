import Foundation

/// A hypothetical portfolio for research: exposures, risk statistics and stress tests. No trading.
public struct PaperPosition: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var ticker: String
    public var shares: Double
    /// Per-share cost (optional, for P&L).
    public var cost: Double?
    public var addedAt: Date
    public var note: String

    public init(id: UUID = UUID(), ticker: String, shares: Double, cost: Double? = nil, addedAt: Date = Date(), note: String = "") {
        self.id = id
        self.ticker = ticker.uppercased()
        self.shares = shares
        self.cost = cost
        self.addedAt = addedAt
        self.note = note
    }
}

public struct PaperPortfolio: Codable, Hashable, Sendable {
    public var name: String
    public var positions: [PaperPosition]
    public var cash: Double
    /// Holdings over time, recorded when they change (for performance tracking).
    public var snapshots: [HoldingsSnapshot]

    public init(name: String = "Paper portfolio", positions: [PaperPosition] = [], cash: Double = 0, snapshots: [HoldingsSnapshot] = []) {
        self.name = name
        self.positions = positions
        self.cash = cash
        self.snapshots = snapshots
    }

    enum CodingKeys: String, CodingKey { case name, positions, cash, snapshots }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        positions = try c.decode([PaperPosition].self, forKey: .positions)
        cash = try c.decode(Double.self, forKey: .cash)
        // Added later: older portfolios have no history.
        snapshots = try c.decodeIfPresent([HoldingsSnapshot].self, forKey: .snapshots) ?? []
    }
}

public struct PortfolioAnalytics: Hashable, Sendable {
    public struct Holding: Hashable, Sendable, Identifiable {
        public var id: String { ticker }
        public let ticker: String
        public let name: String
        public let sector: String
        public let value: Double
        public let weight: Double        // % of invested + cash
        public let pnlPercent: Double?
        public let beta: Double?
    }
    public struct Exposure: Hashable, Sendable, Identifiable {
        public var id: String { label }
        public let label: String
        public let weight: Double
    }
    public struct Pair: Hashable, Sendable, Identifiable {
        public var id: String { a + "|" + b }
        public let a: String
        public let b: String
        public let correlation: Double
    }

    public let totalValue: Double
    public let holdings: [Holding]
    public let sectors: [Exposure]
    public let weightedPE: Double?          // harmonic (earnings-weighted)
    public let weightedDividendYield: Double?
    public let weightedBeta: Double?
    public let weightedRevenueGrowth: Double?
    public let weightedROE: Double?
    public let annualVolatility: Double?    // %
    public let maxDrawdown: Double?         // %
    public let worstDay: Double?            // %
    public let worstMonth: Double?          // % (21 trading days)
    public let oneYearReturn: Double?       // % at today's weights
    public let effectiveHoldings: Double
    public let averageCorrelation: Double?
    public let correlations: [Pair]
}

public enum PortfolioAnalyzer {
    public static func analyze(_ p: PaperPortfolio, prices: [String: Double], universe: [UniverseEntry],
                               metrics: [String: [String: Double]], names: [String: String], sectors: [String: String],
                               history: [String: [PriceBar]]) -> PortfolioAnalytics {
        let values: [(PaperPosition, Double)] = p.positions.compactMap { pos in
            prices[pos.ticker].map { (pos, $0 * pos.shares) }
        }
        let invested = values.reduce(0) { $0 + $1.1 }
        let total = invested + max(p.cash, 0)
        func metric(_ t: String, _ id: ParameterID) -> Double? {
            metrics[t]?[id.rawValue] ?? universe.first { $0.ticker == t }?.value(id)
        }
        let holdings: [PortfolioAnalytics.Holding] = values.map { pos, v in
            let price = prices[pos.ticker] ?? 0
            return .init(ticker: pos.ticker, name: names[pos.ticker] ?? pos.ticker,
                         sector: sectors[pos.ticker] ?? universe.first { $0.ticker == pos.ticker }?.sector ?? "Other",
                         value: v, weight: total > 0 ? v / total * 100 : 0,
                         pnlPercent: pos.cost.flatMap { $0 > 0 ? (price / $0 - 1) * 100 : nil },
                         beta: metric(pos.ticker, .beta))
        }.sorted { $0.value > $1.value }

        var sectorWeights: [String: Double] = [:]
        for h in holdings { sectorWeights[h.sector, default: 0] += h.weight }
        if p.cash > 0, total > 0 { sectorWeights["Cash", default: 0] += p.cash / total * 100 }
        let sectorList = sectorWeights.map { PortfolioAnalytics.Exposure(label: $0.key, weight: $0.value) }.sorted { $0.weight > $1.weight }

        // Weighted characteristics over invested positions with data.
        func weighted(_ id: ParameterID) -> Double? {
            let pairs = holdings.compactMap { h in metric(h.ticker, id).map { (h.weight, $0) } }
            let w = pairs.reduce(0) { $0 + $1.0 }
            return w > 0 ? pairs.reduce(0) { $0 + $1.0 * $1.1 } / w : nil
        }
        // Harmonic P/E: weighted earnings yield, inverted (negative earnings count as zero yield).
        let ey = holdings.compactMap { h -> (Double, Double)? in
            guard let pe = metric(h.ticker, .peTTM) else { return nil }
            return (h.weight, pe > 0 ? 1 / pe : 0)
        }
        let eyW = ey.reduce(0) { $0 + $1.0 }
        let eyAvg = eyW > 0 ? ey.reduce(0) { $0 + $1.0 * $1.1 } / eyW : 0
        let harmonicPE = eyAvg > 0 ? 1 / eyAvg : nil

        // Daily returns at today's weights.
        let weightsByTicker = Dictionary(uniqueKeysWithValues: holdings.map { ($0.ticker, $0.weight / 100) })
        var returnsByTicker: [String: [String: Double]] = [:]
        for (t, bars) in history where weightsByTicker[t] != nil {
            let sorted = bars.sorted { $0.date < $1.date }
            var r: [String: Double] = [:]
            for i in 1..<max(1, sorted.count) where sorted[i - 1].close > 0 {
                r[DateFormats.ymd.string(from: sorted[i].date)] = sorted[i].close / sorted[i - 1].close - 1
            }
            returnsByTicker[t] = r
        }
        let commonDates = returnsByTicker.values.map { Set($0.keys) }.reduce(nil as Set<String>?) { acc, s in acc.map { $0.intersection(s) } ?? s }?.sorted() ?? []
        var portfolioReturns: [Double] = []
        if commonDates.count >= 20 {
            let investedShare = total > 0 ? invested / total : 1
            for d in commonDates {
                var r = 0.0, wsum = 0.0
                for (t, w) in weightsByTicker { if let x = returnsByTicker[t]?[d] { r += w * x; wsum += w } }
                portfolioReturns.append(wsum > 0 ? r / wsum * investedShare : 0)
            }
        }
        var vol: Double?, mdd: Double?, worstDay: Double?, worstMonth: Double?, oneYear: Double?
        if portfolioReturns.count >= 20 {
            let mean = portfolioReturns.reduce(0, +) / Double(portfolioReturns.count)
            let variance = portfolioReturns.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(portfolioReturns.count - 1)
            vol = (variance * 252).squareRoot() * 100
            var level = 1.0, peak = 1.0, dd = 0.0
            var levels: [Double] = [1]
            for r in portfolioReturns {
                level *= 1 + r
                levels.append(level)
                peak = max(peak, level)
                dd = min(dd, level / peak - 1)
            }
            mdd = dd * 100
            worstDay = (portfolioReturns.min() ?? 0) * 100
            if levels.count > 22 {
                // Typed in two steps: older compilers time out type-checking it as one expression.
                let monthly: [Double] = (21..<levels.count).map { (i: Int) -> Double in levels[i] / levels[i - 21] - 1 }
                worstMonth = monthly.min().map { $0 * 100 }
            }
            oneYear = (level - 1) * 100
        }

        // Pairwise correlations (top 12 holdings to keep it readable).
        var pairs: [PortfolioAnalytics.Pair] = []
        let top = holdings.prefix(12).map(\.ticker).filter { returnsByTicker[$0] != nil }
        for i in 0..<top.count {
            for j in (i + 1)..<max(i + 1, top.count) {
                let a = returnsByTicker[top[i]]!, b = returnsByTicker[top[j]]!
                let dates = Set(a.keys).intersection(b.keys)
                guard dates.count >= 20 else { continue }
                let xa = dates.map { a[$0]! }, xb = dates.map { b[$0]! }
                if let c = correlation(xa, xb) { pairs.append(.init(a: top[i], b: top[j], correlation: c)) }
            }
        }
        let avgCorr = pairs.isEmpty ? nil : pairs.reduce(0) { $0 + $1.correlation } / Double(pairs.count)
        // Concentration over invested positions only (cash isn't a holding).
        let hhi = invested > 0 ? holdings.reduce(0) { $0 + pow($1.value / invested, 2) } : 0

        return PortfolioAnalytics(totalValue: total, holdings: holdings, sectors: sectorList, weightedPE: harmonicPE,
                                  weightedDividendYield: weighted(.dividendYield), weightedBeta: weighted(.beta),
                                  weightedRevenueGrowth: weighted(.revenueGrowthYoY), weightedROE: weighted(.roe),
                                  annualVolatility: vol, maxDrawdown: mdd, worstDay: worstDay, worstMonth: worstMonth,
                                  oneYearReturn: oneYear, effectiveHoldings: hhi > 0 ? 1 / hhi : 0,
                                  averageCorrelation: avgCorr, correlations: pairs)
    }

    public static func correlation(_ x: [Double], _ y: [Double]) -> Double? {
        let n = Double(min(x.count, y.count))
        guard n > 2 else { return nil }
        let mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in 0..<Int(n) {
            sxy += (x[i] - mx) * (y[i] - my)
            sxx += (x[i] - mx) * (x[i] - mx)
            syy += (y[i] - my) * (y[i] - my)
        }
        guard sxx > 0, syy > 0 else { return nil }
        return sxy / (sxx * syy).squareRoot()
    }

    /// Portfolio-level impact of a scenario: weight-averaged returns of the holdings Claude assessed.
    public static func scenarioImpact(_ result: WatchlistScenarioResult, analytics: PortfolioAnalytics) -> (bear: Double, base: Double, bull: Double, covered: Double) {
        var bear = 0.0, base = 0.0, bull = 0.0, covered = 0.0
        for h in analytics.holdings {
            guard let r = result.rows.first(where: { $0.ticker.uppercased() == h.ticker }) else { continue }
            let w = h.weight / 100
            bear += w * r.bearReturnPercent
            base += w * r.baseReturnPercent
            bull += w * r.bullReturnPercent
            covered += h.weight
        }
        return (bear, base, bull, covered)
    }
}

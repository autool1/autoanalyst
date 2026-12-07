import Foundation

/// Classic equity "factors": the styles that explain much of how a group of stocks behaves.
public enum Factor: String, CaseIterable, Codable, Sendable, Identifiable {
    case value = "Value"
    case momentum = "Momentum"
    case quality = "Quality"
    case size = "Size"
    case lowVolatility = "Low volatility"
    case growth = "Growth"

    public var id: String { rawValue }

    /// Ingredients, each ranked across the universe. `true` = a higher value scores higher on the factor.
    public var components: [(ParameterID, Bool)] {
        switch self {
        case .value: return [(.earningsYield, true), (.fcfYield, true), (.priceToBook, false), (.evToEBITDA, false)]
        case .momentum: return [(.return52W, true), (.return26W, true)]
        case .quality: return [(.roe, true), (.grossMargin, true), (.debtToEquity, false), (.piotroskiF, true)]
        case .size: return [(.marketCap, true)]
        case .lowVolatility: return [(.beta, false), (.volatility3M, false)]
        case .growth: return [(.revenueGrowth3Y, true), (.epsGrowth3Y, true)]
        }
    }

    /// What a high score means, in plain words.
    public var highMeans: String {
        switch self {
        case .value: return "cheap on earnings, cash flow and book value"
        case .momentum: return "strong price performance over 6–12 months"
        case .quality: return "profitable, high-margin, low-debt businesses"
        case .size: return "large companies"
        case .lowVolatility: return "low beta and calm prices"
        case .growth: return "fast revenue and earnings growth"
        }
    }

    public var lowMeans: String {
        switch self {
        case .value: return "expensive"
        case .momentum: return "recent laggards"
        case .quality: return "weaker balance sheets or margins"
        case .size: return "small companies"
        case .lowVolatility: return "volatile, high-beta stocks"
        case .growth: return "slow growers"
        }
    }
}

public struct FactorExposure: Hashable, Sendable, Identifiable {
    public var id: Factor { factor }
    public let factor: Factor
    /// Weighted-average universe percentile (0–100); 50 = market average.
    public let score: Double
    /// Share of the group's weight that had data for this factor (%).
    public let coverage: Double

    public var tilt: Double { score - 50 }
}

public struct FactorHolding: Sendable {
    public let ticker: String
    public let weight: Double
    public let values: [String: Double]

    public init(ticker: String, weight: Double, values: [String: Double]) {
        self.ticker = ticker
        self.weight = weight
        self.values = values
    }
}

/// Ranks companies against the synced screening universe and averages the ranks into factor scores.
public struct FactorModel: Sendable {
    /// Below this many companies the ranks say little.
    public static let minimumUniverse = 30

    private let percentiles: SectorPercentiles
    public let universeCount: Int

    public init(universe: [UniverseEntry]) {
        // Rank across the whole universe: drop the sector so every entry falls in one bucket.
        let pooled = universe.map { e -> UniverseEntry in var c = e; c.sector = nil; return c }
        percentiles = SectorPercentiles(universe: pooled, parameters: Factor.allCases.flatMap { $0.components.map(\.0) })
        universeCount = universe.count
    }

    public var isMeaningful: Bool { universeCount >= Self.minimumUniverse }

    /// A company's 0–100 score on each factor it has data for.
    public func scores(values: [String: Double]) -> [Factor: Double] {
        var out: [Factor: Double] = [:]
        for f in Factor.allCases {
            let ranks = f.components.compactMap { id, higher -> Double? in
                guard let v = values[id.rawValue], v.isFinite,
                      let p = percentiles.percentile(of: v, parameter: id, sector: nil) else { return nil }
                return higher ? p : 100 - p
            }
            if !ranks.isEmpty { out[f] = ranks.reduce(0, +) / Double(ranks.count) }
        }
        return out
    }

    /// Weight-averaged factor scores for a group (portfolio or watchlist). Weights need not sum to 100.
    public func exposures(_ holdings: [FactorHolding]) -> [FactorExposure] {
        let totalWeight = holdings.reduce(0) { $0 + max($1.weight, 0) }
        guard totalWeight > 0 else { return [] }
        let perHolding = holdings.map { (max($0.weight, 0), scores(values: $0.values)) }
        return Factor.allCases.compactMap { f in
            let pairs = perHolding.compactMap { w, s in s[f].map { (w, $0) } }
            let w = pairs.reduce(0) { $0 + $1.0 }
            guard w > 0 else { return nil }
            return FactorExposure(factor: f, score: pairs.reduce(0) { $0 + $1.0 * $1.1 } / w, coverage: w / totalWeight * 100)
        }
    }
}

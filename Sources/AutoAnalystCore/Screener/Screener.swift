import Foundation

public enum CriterionMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Compare the raw value (e.g. P/E between 8 and 20).
    case absolute = "Absolute"
    /// Compare the company's percentile within its sector (0 = lowest in sector, 100 = highest).
    case sectorPercentile = "Sector percentile"

    public var id: String { rawValue }
}

public struct Criterion: Codable, Hashable, Sendable, Identifiable {
    public var id: ParameterID { parameter }
    public var parameter: ParameterID
    public var lower: Double
    public var upper: Double
    /// 0 = ignored for scoring (but still applied if `mustHave`), 5 = most important.
    public var weight: Int
    /// Hard filter: companies outside the range (or with no data) are dropped.
    public var mustHave: Bool
    public var mode: CriterionMode

    public init(parameter: ParameterID, lower: Double, upper: Double, weight: Int = 3,
                mustHave: Bool = false, mode: CriterionMode = .absolute) {
        self.parameter = parameter
        self.lower = lower
        self.upper = upper
        self.weight = weight
        self.mustHave = mustHave
        self.mode = mode
    }

    public init(defaultFor parameter: ParameterID) {
        let def = parameter.definition
        self.init(parameter: parameter, lower: def.defaultRange.lowerBound, upper: def.defaultRange.upperBound)
    }

    /// Bounds of the slider for the current mode.
    public var bounds: ClosedRange<Double> {
        mode == .sectorPercentile ? 0...100 : parameter.definition.bounds
    }

    /// Lower/upper at the slider bound mean "no limit on that side".
    public var effectiveLower: Double { lower <= bounds.lowerBound ? -.infinity : lower }
    public var effectiveUpper: Double { upper >= bounds.upperBound ? .infinity : upper }

    public func contains(_ v: Double) -> Bool { v >= effectiveLower && v <= effectiveUpper }

    /// 1 inside the range, decaying linearly to 0 at one range-width (or a quarter of the
    /// slider span, whichever is larger) outside it.
    public func score(_ v: Double) -> Double {
        if contains(v) { return 1 }
        let span = bounds.upperBound - bounds.lowerBound
        let finiteWidth = (effectiveUpper.isFinite && effectiveLower.isFinite) ? (effectiveUpper - effectiveLower) : 0
        let tolerance = max(finiteWidth, span * 0.25, .ulpOfOne)
        let distance = v < effectiveLower ? effectiveLower - v : v - effectiveUpper
        return max(0, 1 - distance / tolerance)
    }

    public var rangeDescription: String {
        let unit: ParameterUnit = mode == .sectorPercentile ? .number : parameter.definition.unit
        let suffix = mode == .sectorPercentile ? " pctl" : ""
        switch (effectiveLower.isFinite, effectiveUpper.isFinite) {
        case (true, true): return "\(unit.format(lower)) – \(unit.format(upper))\(suffix)"
        case (true, false): return "≥ \(unit.format(lower))\(suffix)"
        case (false, true): return "≤ \(unit.format(upper))\(suffix)"
        case (false, false): return "Any"
        }
    }
}

public struct CategoricalFilters: Codable, Hashable, Sendable {
    /// Empty set = any.
    public var sectors: Set<String>
    public var countries: Set<String>
    public var exchanges: Set<String>
    public var excludedTickers: Set<String>

    public init(sectors: Set<String> = [], countries: Set<String> = [], exchanges: Set<String> = [],
                excludedTickers: Set<String> = []) {
        self.sectors = sectors
        self.countries = countries
        self.exchanges = exchanges
        self.excludedTickers = excludedTickers
    }

    public func accepts(_ e: UniverseEntry) -> Bool {
        if excludedTickers.contains(e.ticker) { return false }
        if !sectors.isEmpty, !sectors.contains(e.sector ?? "") { return false }
        if !countries.isEmpty, !countries.contains(e.country ?? "") { return false }
        if !exchanges.isEmpty, !exchanges.contains(e.exchange ?? "") { return false }
        return true
    }
}

/// A saved "what I'm looking for" profile, the core of the screener.
public struct ThesisProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var notes: String
    public var criteria: [Criterion]
    public var filters: CategoricalFilters
    public var createdAt: Date
    public var updatedAt: Date
    /// Criteria on user-defined formula metrics.
    public var customCriteria: [CustomCriterion]

    public init(id: UUID = UUID(), name: String, notes: String = "", criteria: [Criterion] = [],
                filters: CategoricalFilters = .init(), createdAt: Date = Date(), updatedAt: Date = Date(),
                customCriteria: [CustomCriterion] = []) {
        self.id = id
        self.name = name
        self.notes = notes
        self.criteria = criteria
        self.filters = filters
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.customCriteria = customCriteria
    }

    enum CodingKeys: String, CodingKey {
        case id, name, notes, criteria, filters, createdAt, updatedAt, customCriteria
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        criteria = try c.decode([Criterion].self, forKey: .criteria)
        filters = try c.decodeIfPresent(CategoricalFilters.self, forKey: .filters) ?? .init()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        // Added later: older profiles have no custom criteria.
        customCriteria = try c.decodeIfPresent([CustomCriterion].self, forKey: .customCriteria) ?? []
    }
}

public struct CriterionResult: Hashable, Sendable, Identifiable {
    public var id: ParameterID { parameter }
    public let parameter: ParameterID
    /// The value compared: raw value or sector percentile, depending on mode.
    public let comparedValue: Double?
    public let rawValue: Double?
    public let score: Double
    public let passed: Bool
}

public struct ScreenResult: Hashable, Sendable, Identifiable {
    public var id: String { entry.ticker }
    public let entry: UniverseEntry
    /// 0–100 weighted fit.
    public let fitScore: Double
    /// Share of weighted criteria that had data (0–1). Low coverage = treat the score with care.
    public let coverage: Double
    public let details: [CriterionResult]
}

public enum Screener {
    /// Runs a profile against the universe: applies categorical filters and must-haves,
    /// then ranks the remaining companies by weighted fit score.
    public static func run(_ profile: ThesisProfile, universe: [UniverseEntry], customMetrics: [CustomMetric] = []) -> [ScreenResult] {
        let percentiles = SectorPercentiles(universe: universe,
                                            parameters: profile.criteria.filter { $0.mode == .sectorPercentile }.map(\.parameter))
        var results: [ScreenResult] = []
        results.reserveCapacity(universe.count)

        // Custom criteria: compiled once, evaluated per company.
        let custom: [(CustomCriterion, Formula, ClosedRange<Double>)] = profile.customCriteria.compactMap { cc in
            guard let m = customMetrics.first(where: { $0.id == cc.metricID }), let f = try? Formula.parse(m.formula) else { return nil }
            return (cc, f, m.bounds)
        }
        for entry in universe where profile.filters.accepts(entry) {
            guard var r = evaluate(entry, criteria: profile.criteria, percentiles: percentiles) else { continue }
            if !custom.isEmpty {
                guard let adjusted = applyCustom(custom, entry: entry, to: r, criteria: profile.criteria) else { continue }
                r = adjusted
            }
            results.append(r)
        }
        return results.sorted {
            if $0.fitScore != $1.fitScore { return $0.fitScore > $1.fitScore }
            return ($0.entry.value(.marketCap) ?? 0) > ($1.entry.value(.marketCap) ?? 0)
        }
    }

    /// Folds custom criteria into a result: recomputes the weighted fit and coverage; nil if a custom must-have fails.
    static func applyCustom(_ custom: [(CustomCriterion, Formula, ClosedRange<Double>)], entry: UniverseEntry,
                            to r: ScreenResult, criteria: [Criterion]) -> ScreenResult? {
        let baseWeight = criteria.reduce(0.0) { $0 + Double($1.weight) }
        var weighted = r.fitScore / 100 * baseWeight
        var total = baseWeight
        var covered = r.coverage * baseWeight
        for (cc, formula, bounds) in custom {
            let v = formula.evaluate(entry.values)
            let (passed, score) = v.map { cc.score($0, bounds: bounds) } ?? (false, 0)
            if cc.mustHave && !passed { return nil }
            let w = Double(cc.weight)
            guard w > 0 else { continue }
            total += w
            weighted += w * score
            if v != nil { covered += w }
        }
        return ScreenResult(entry: entry, fitScore: total > 0 ? weighted / total * 100 : 100,
                            coverage: total > 0 ? covered / total : 1, details: r.details)
    }

    /// Scores one company. Returns nil if it fails a must-have.
    public static func evaluate(_ entry: UniverseEntry, criteria: [Criterion],
                                percentiles: SectorPercentiles?) -> ScreenResult? {
        var details: [CriterionResult] = []
        var weighted = 0.0, totalWeight = 0.0, coveredWeight = 0.0

        for c in criteria {
            let raw = entry.value(c.parameter)
            let compared: Double? = {
                guard let raw else { return nil }
                if c.mode == .sectorPercentile {
                    return percentiles?.percentile(of: raw, parameter: c.parameter, sector: entry.sector)
                }
                return raw
            }()
            let passed = compared.map(c.contains) ?? false
            if c.mustHave && !passed { return nil }

            let s = compared.map(c.score) ?? 0
            let w = Double(c.weight)
            if w > 0 {
                totalWeight += w
                weighted += w * s
                if compared != nil { coveredWeight += w }
            }
            details.append(CriterionResult(parameter: c.parameter, comparedValue: compared, rawValue: raw,
                                           score: s, passed: passed))
        }
        let fit = totalWeight > 0 ? weighted / totalWeight * 100 : 100
        let coverage = totalWeight > 0 ? coveredWeight / totalWeight : 1
        return ScreenResult(entry: entry, fitScore: fit, coverage: coverage, details: details)
    }
}

/// Precomputed sorted values per (parameter, sector) for percentile lookups.
public struct SectorPercentiles: Sendable {
    private var sorted: [String: [Double]] = [:]

    private static func key(_ p: ParameterID, _ sector: String?) -> String { "\(p.rawValue)|\(sector ?? "")" }

    public init(universe: [UniverseEntry], parameters: [ParameterID]) {
        for p in Set(parameters) {
            var buckets: [String: [Double]] = [:]
            for e in universe {
                if let v = e.value(p) { buckets[Self.key(p, e.sector), default: []].append(v) }
            }
            for (k, vals) in buckets { sorted[k] = vals.sorted() }
        }
    }

    /// Percentile rank (0–100) using the midpoint convention for ties.
    public func percentile(of value: Double, parameter: ParameterID, sector: String?) -> Double? {
        guard let vals = sorted[Self.key(parameter, sector)], !vals.isEmpty else { return nil }
        if vals.count == 1 { return 50 }
        let below = lowerBound(vals, value)
        let atOrBelow = upperBound(vals, value)
        let rank = (Double(below) + Double(atOrBelow - below) / 2) / Double(vals.count)
        return rank * 100
    }

    public func median(parameter: ParameterID, sector: String?) -> Double? {
        guard let vals = sorted[Self.key(parameter, sector)], !vals.isEmpty else { return nil }
        let m = vals.count / 2
        return vals.count % 2 == 0 ? (vals[m - 1] + vals[m]) / 2 : vals[m]
    }

    private func lowerBound(_ a: [Double], _ x: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let mid = (lo + hi) / 2; if a[mid] < x { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    private func upperBound(_ a: [Double], _ x: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let mid = (lo + hi) / 2; if a[mid] <= x { lo = mid + 1 } else { hi = mid } }
        return lo
    }
}

// MARK: - Starter profiles

public extension ThesisProfile {
    static var starterProfiles: [ThesisProfile] {
        [
            ThesisProfile(name: "Quality compounder", notes: "High returns on capital, durable margins, sensible price.", criteria: [
                Criterion(parameter: .roi, lower: 15, upper: 80, weight: 5, mustHave: true),
                Criterion(parameter: .grossMargin, lower: 40, upper: 100, weight: 4),
                Criterion(parameter: .revenueGrowth5Y, lower: 8, upper: 80, weight: 4),
                Criterion(parameter: .debtToEquity, lower: 0, upper: 1, weight: 3),
                Criterion(parameter: .fcfMargin, lower: 15, upper: 60, weight: 3),
                Criterion(parameter: .peTTM, lower: 0, upper: 35, weight: 2),
                Criterion(parameter: .marketCap, lower: 5_000, upper: 3_000_000, weight: 0, mustHave: true),
            ]),
            ThesisProfile(name: "Deep value", notes: "Cheap on several measures, balance sheet not broken.", criteria: [
                Criterion(parameter: .peTTM, lower: 0, upper: 12, weight: 4),
                Criterion(parameter: .priceToBook, lower: 0, upper: 1.5, weight: 4),
                Criterion(parameter: .fcfYield, lower: 8, upper: 30, weight: 5),
                Criterion(parameter: .currentRatio, lower: 1.2, upper: 6, weight: 2),
                Criterion(parameter: .debtToEquity, lower: 0, upper: 1, weight: 3, mustHave: true),
            ]),
            ThesisProfile(name: "GARP", notes: "Growth at a reasonable price.", criteria: [
                Criterion(parameter: .epsGrowth5Y, lower: 12, upper: 100, weight: 5),
                Criterion(parameter: .revenueGrowthYoY, lower: 10, upper: 100, weight: 4),
                Criterion(parameter: .peg, lower: 0, upper: 1.5, weight: 5, mustHave: true),
                Criterion(parameter: .roe, lower: 15, upper: 100, weight: 3),
            ]),
            ThesisProfile(name: "Dividend grower", notes: "Sustainable, rising income.", criteria: [
                Criterion(parameter: .dividendYield, lower: 2, upper: 8, weight: 4, mustHave: true),
                Criterion(parameter: .dividendGrowth5Y, lower: 5, upper: 50, weight: 5),
                Criterion(parameter: .payoutRatio, lower: 0, upper: 70, weight: 4),
                Criterion(parameter: .debtToEquity, lower: 0, upper: 1.5, weight: 2),
            ]),
        ]
    }
}

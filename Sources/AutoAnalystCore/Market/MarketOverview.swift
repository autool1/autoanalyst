import Foundation

/// Universe-wide snapshot: sector × size heatmap of a metric, breadth and leaders/laggards.
public enum SizeBucket: String, CaseIterable, Sendable, Identifiable {
    case mega = "Mega (>$200B)", large = "Large ($10–200B)", mid = "Mid ($2–10B)", small = "Small (<$2B)"
    public var id: String { rawValue }

    public static func of(marketCapMillions mc: Double) -> SizeBucket {
        switch mc {
        case 200_000...: return .mega
        case 10_000..<200_000: return .large
        case 2_000..<10_000: return .mid
        default: return .small
        }
    }
}

public struct HeatCell: Hashable, Sendable, Identifiable {
    public var id: String { sector + "|" + bucket.rawValue }
    public let sector: String
    public let bucket: SizeBucket
    public let median: Double
    public let count: Int
}

public struct MarketBreadth: Hashable, Sendable {
    public let companies: Int
    public let positive13W: Double?        // % of companies
    public let nearHigh: Double?           // % within 5% of 52-week high
    public let deepDrawdown: Double?       // % more than 30% below 52-week high
    public let medianPE: Double?
    public let medianReturn52W: Double?
}

public enum MarketOverview {
    public static let heatMetrics: [ParameterID] = [.return13W, .return26W, .return52W, .returnYTD, .peTTM, .revenueGrowthYoY, .operatingMargin, .pctFrom52WeekHigh]

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s.count % 2 == 0 ? (s[s.count / 2 - 1] + s[s.count / 2]) / 2 : s[s.count / 2]
    }

    public static func heatmap(_ universe: [UniverseEntry], metric: ParameterID, minCount: Int = 3) -> [HeatCell] {
        var groups: [String: [Double]] = [:]
        for e in universe {
            guard let mc = e.value(.marketCap), let v = e.value(metric) else { continue }
            groups["\(e.sector ?? "Other")|\(SizeBucket.of(marketCapMillions: mc).rawValue)", default: []].append(v)
        }
        return groups.compactMap { key, vals in
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, vals.count >= minCount, let bucket = SizeBucket(rawValue: parts[1]), let m = median(vals) else { return nil }
            return HeatCell(sector: parts[0], bucket: bucket, median: m, count: vals.count)
        }
    }

    public static func breadth(_ universe: [UniverseEntry]) -> MarketBreadth {
        func share(_ p: ParameterID, _ test: (Double) -> Bool) -> Double? {
            let vals = universe.compactMap { $0.value(p) }
            return vals.isEmpty ? nil : Double(vals.filter(test).count) / Double(vals.count) * 100
        }
        return MarketBreadth(companies: universe.count,
                             positive13W: share(.return13W) { $0 > 0 },
                             // "% below 52-week high" is stored as a positive number.
                             nearHigh: share(.pctFrom52WeekHigh) { $0 <= 5 },
                             deepDrawdown: share(.pctFrom52WeekHigh) { $0 >= 30 },
                             medianPE: median(universe.compactMap { $0.value(.peTTM) }),
                             medianReturn52W: median(universe.compactMap { $0.value(.return52W) }))
    }

    public static func movers(_ universe: [UniverseEntry], metric: ParameterID, count: Int = 10) -> (leaders: [UniverseEntry], laggards: [UniverseEntry]) {
        let withValue = universe.filter { $0.value(metric) != nil }.sorted { $0.value(metric)! > $1.value(metric)! }
        return (Array(withValue.prefix(count)), Array(withValue.suffix(count).reversed()))
    }
}

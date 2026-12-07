import Foundation

/// Nearest neighbours in metric space, using robust z-scores (median / IQR) so outliers don't dominate.
public enum SimilarityMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case business = "Business profile"
    case businessAndValuation = "Business + valuation"
    public var id: String { rawValue }

    public var features: [ParameterID] {
        let business: [ParameterID] = [.marketCap, .revenueGrowthYoY, .revenueGrowth3Y, .grossMargin, .operatingMargin, .netMargin,
                                       .roe, .roi, .debtToEquity, .currentRatio, .rdToRevenue, .capexToRevenue, .assetTurnover, .beta]
        switch self {
        case .business: return business
        case .businessAndValuation: return business + [.peTTM, .evToEBITDA, .priceToSales, .fcfYield, .dividendYield]
        }
    }
}

public struct SimilarCompany: Hashable, Sendable, Identifiable {
    public var id: String { entry.ticker }
    public let entry: UniverseEntry
    /// 0–100, higher = more similar.
    public let similarity: Double
    public let closest: [ParameterID]
    public let biggestDifferences: [ParameterID]
    public let comparedFeatures: Int
}

public enum SimilarityFinder {
    struct Scale { let median: Double; let iqr: Double }

    static func transform(_ p: ParameterID, _ v: Double) -> Double {
        p == .marketCap ? log10(max(v, 1)) : v
    }

    static func scales(_ universe: [UniverseEntry], _ features: [ParameterID]) -> [ParameterID: Scale] {
        var out: [ParameterID: Scale] = [:]
        for p in features {
            let vals = universe.compactMap { $0.value(p) }.map { transform(p, $0) }.sorted()
            guard vals.count >= 10 else { continue }
            func q(_ x: Double) -> Double { vals[min(vals.count - 1, Int(Double(vals.count - 1) * x))] }
            let iqr = q(0.75) - q(0.25)
            out[p] = Scale(median: q(0.5), iqr: iqr > 0 ? iqr : max(abs(q(0.5)) * 0.1, 1e-6))
        }
        return out
    }

    public static func find(target: UniverseEntry, universe: [UniverseEntry], mode: SimilarityMode = .business,
                            sameSector: Bool = false, cheaperOnly: Bool = false, limit: Int = 15) -> [SimilarCompany] {
        let features = mode.features
        let sc = scales(universe, features)
        func z(_ e: UniverseEntry, _ p: ParameterID) -> Double? {
            guard let v = e.value(p), let s = sc[p] else { return nil }
            // Clip so a single extreme metric can't swamp the distance.
            return min(max((transform(p, v) - s.median) / s.iqr, -4), 4)
        }
        let targetZ = Dictionary(uniqueKeysWithValues: features.compactMap { p in z(target, p).map { (p, $0) } })
        guard targetZ.count >= 4 else { return [] }
        let targetPE = target.value(.peTTM)

        var results: [SimilarCompany] = []
        for e in universe where e.ticker != target.ticker {
            if sameSector, e.sector != target.sector { continue }
            if cheaperOnly {
                guard let pe = e.value(.peTTM), let tpe = targetPE, pe < tpe else { continue }
            }
            var diffs: [(ParameterID, Double)] = []
            for (p, tz) in targetZ {
                if let ez = z(e, p) { diffs.append((p, abs(ez - tz))) }
            }
            guard Double(diffs.count) >= Double(targetZ.count) * 0.6 else { continue }
            let rms = (diffs.reduce(0) { $0 + $1.1 * $1.1 } / Double(diffs.count)).squareRoot()
            // Map RMS distance (0 = identical, ~2 = very different) to 0–100; small sector bonus.
            var sim = 100 * exp(-rms / 1.2)
            if e.sector == target.sector { sim = min(100, sim + 5) }
            let sorted = diffs.sorted { $0.1 < $1.1 }
            results.append(SimilarCompany(entry: e, similarity: sim, closest: sorted.prefix(3).map(\.0),
                                          biggestDifferences: sorted.suffix(2).reversed().map(\.0), comparedFeatures: diffs.count))
        }
        return Array(results.sorted { $0.similarity > $1.similarity }.prefix(limit))
    }
}

// MARK: - Claude re-rank for business-model similarity

public struct SimilarRerank: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public let ticker: String
        public let businessSimilarity: Double
        public let why: String
    }
    public let items: [Item]
    public let note: String

    public static var jsonSchema: [String: Any] {
        let item: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": ["ticker": ["type": "string"], "businessSimilarity": ["type": "number"], "why": ["type": "string"]],
            "required": ["ticker", "businessSimilarity", "why"],
        ]
        return [
            "type": "object", "additionalProperties": false,
            "properties": ["items": ["type": "array", "items": item], "note": ["type": "string"]],
            "required": ["items", "note"],
        ]
    }

    public static let systemPrompt = """
    You re-rank candidate companies by how similar their *business model* is to a target company \
    (what they sell, to whom, how they make money, cyclicality, capital intensity), for a research app. \
    The candidates were pre-selected because their financial profile is similar. Score each 0–100 and give \
    one short reason. Use your general knowledge of these businesses, but say in the reason when you're \
    unsure what a company does. Return every candidate, most similar first. No investment advice.
    """

    public static func prompt(target: UniverseEntry, description: String?, candidates: [SimilarCompany]) -> String {
        var s = "# Target\n\(target.ticker) — \(target.name) (sector: \(target.sector ?? "?"))\n"
        if let d = description, !d.isEmpty { s += "Description: \(d.prefix(800))\n" }
        s += "\n# Candidates (ticker — name — sector — metric similarity)\n"
        for c in candidates {
            s += "\(c.entry.ticker) — \(c.entry.name) — \(c.entry.sector ?? "?") — \(Int(c.similarity))\n"
        }
        return s
    }
}

import Foundation

/// How a finished hypothesis turned out, judged against its own bear/base/bull projection.
public struct HypothesisOutcome: Hashable, Sendable, Identifiable {
    public var id: UUID { hypothesisID }
    public let hypothesisID: UUID
    public let ticker: String
    public let title: String
    public let sector: String
    public let confidence: String
    public let createdAt: Date
    public let horizonEnd: Date
    public let startPrice: Double
    public let endPrice: Double
    public let expectedPrice: Double
    /// The scenario whose target was closest to where the price ended (in log terms).
    public let realizedScenario: String
    /// Probability (0–1) the projection gave that scenario.
    public let probabilityOnRealized: Double
    /// Multi-class Brier score over the scenarios: 0 is perfect, lower is better.
    public let brier: Double
    /// The end price fell between the bear and bull targets.
    public let withinRange: Bool
    /// The expected price and the actual move pointed the same way (nil when the expected move was ~0).
    public let directionCorrect: Bool?
    /// End price vs expected price, %.
    public let expectedError: Double
    /// End price vs start price, %.
    public let returnPercent: Double
    /// A kill criterion broke before the horizon ended (nil if the hypothesis had none).
    public let killFiredBefore: Bool?
    /// Every scenario forecast: (probability 0–1, whether it was the realized one). For calibration.
    public let forecasts: [Forecast]

    public struct Forecast: Hashable, Sendable {
        public let probability: Double
        public let hit: Bool
    }
}

public struct Scorecard: Hashable, Sendable {
    public struct CalibrationBucket: Hashable, Sendable, Identifiable {
        public var id: String { label }
        public let label: String
        public let lower: Double
        public let upper: Double
        public let forecasts: Int
        public let hits: Int
        /// Average probability given in this bucket (0–1).
        public let meanProbability: Double
        public var hitRate: Double { forecasts > 0 ? Double(hits) / Double(forecasts) : 0 }
    }

    public struct Group: Hashable, Sendable, Identifiable {
        public var id: String { label }
        public let label: String
        public let count: Int
        public let meanProbabilityOnRealized: Double
        public let meanBrier: Double
    }

    public let outcomes: [HypothesisOutcome]
    public let meanBrier: Double
    /// Brier score of giving every scenario the same probability, for comparison.
    public let uniformBrier: Double
    public let meanProbabilityOnRealized: Double
    public let rangeHitRate: Double
    public let directionHitRate: Double?
    public let meanAbsoluteExpectedError: Double
    public let calibration: [CalibrationBucket]
    public let bySector: [Group]
    public let byConfidence: [Group]
    /// Among outcomes that ended in the bear case and had kill criteria: share where one fired first.
    public let killCriteriaWarnedBear: Double?

    /// Positive = probabilities were higher than hit rates (over-confident), negative = under-confident.
    /// Weighted by forecasts in each bucket, in percentage points.
    public var overconfidence: Double {
        let n = calibration.reduce(0) { $0 + $1.forecasts }
        guard n > 0 else { return 0 }
        return calibration.reduce(0) { $0 + Double($1.forecasts) * ($1.meanProbability - $1.hitRate) } / Double(n) * 100
    }
}

public enum ThesisScorer {
    public static func horizonEnd(_ h: SavedHypothesis) -> Date? {
        guard let p = h.projection else { return nil }
        return Calendar(identifier: .gregorian).date(byAdding: .month, value: p.horizonMonths, to: h.createdAt)
    }

    public static func isFinished(_ h: SavedHypothesis, now: Date = Date()) -> Bool {
        horizonEnd(h).map { $0 <= now } ?? false
    }

    /// Last close on or before `date` (within a week, so a gap in data doesn't pass for a price).
    public static func close(onOrBefore date: Date, in bars: [PriceBar]) -> Double? {
        guard let bar = bars.filter({ $0.date <= date }).max(by: { $0.date < $1.date }),
              date.timeIntervalSince(bar.date) <= 7 * 86_400 else { return nil }
        return bar.close
    }

    public static func outcome(for h: SavedHypothesis, endPrice: Double) -> HypothesisOutcome? {
        guard let p = h.projection, let end = horizonEnd(h), endPrice > 0 else { return nil }
        let scenarios = p.scenarios.filter { $0.priceTarget > 0 }
        let total = scenarios.reduce(0) { $0 + max($1.probability, 0) }
        guard !scenarios.isEmpty, total > 0 else { return nil }
        let realized = scenarios.min { abs(log(endPrice / $0.priceTarget)) < abs(log(endPrice / $1.priceTarget)) }!
        let forecasts = scenarios.map { s in
            HypothesisOutcome.Forecast(probability: max(s.probability, 0) / total, hit: s.name == realized.name)
        }
        let brier = forecasts.reduce(0) { $0 + pow($1.probability - ($1.hit ? 1 : 0), 2) }
        let targets = scenarios.map(\.priceTarget)
        let start = h.context.price
        let expectedMove = p.expectedPrice - start
        let directionCorrect: Bool? = abs(expectedMove) / max(start, 0.0001) < 0.005 ? nil : (expectedMove > 0) == (endPrice > start)
        let killFired: Bool? = h.killCriteria.isEmpty ? nil : h.killCriteria.contains { c in c.firstBrokenAt.map { $0 <= end } ?? false }
        return HypothesisOutcome(
            hypothesisID: h.id, ticker: h.input.ticker, title: h.title, sector: h.context.profile.sector ?? "Other",
            confidence: p.confidence.lowercased(), createdAt: h.createdAt, horizonEnd: end, startPrice: start, endPrice: endPrice,
            expectedPrice: p.expectedPrice, realizedScenario: realized.name.lowercased(),
            probabilityOnRealized: forecasts.first { $0.hit }?.probability ?? 0, brier: brier,
            withinRange: endPrice >= (targets.min() ?? 0) && endPrice <= (targets.max() ?? 0),
            directionCorrect: directionCorrect,
            expectedError: p.expectedPrice > 0 ? (endPrice / p.expectedPrice - 1) * 100 : 0,
            returnPercent: start > 0 ? (endPrice / start - 1) * 100 : 0,
            killFiredBefore: killFired, forecasts: forecasts)
    }

    public static func scorecard(_ outcomes: [HypothesisOutcome]) -> Scorecard? {
        guard !outcomes.isEmpty else { return nil }
        let n = Double(outcomes.count)
        func mean(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
        let uniform = mean(outcomes.map { o -> Double in
            let k = Double(o.forecasts.count)
            return o.forecasts.reduce(0) { $0 + pow(1 / k - ($1.hit ? 1 : 0), 2) }
        })
        let directional = outcomes.compactMap(\.directionCorrect)

        let edges: [(String, Double, Double)] = [("0–20%", 0, 0.2), ("20–40%", 0.2, 0.4), ("40–60%", 0.4, 0.6),
                                                  ("60–80%", 0.6, 0.8), ("80–100%", 0.8, 1.0001)]
        let all = outcomes.flatMap(\.forecasts)
        let calibration = edges.compactMap { label, lo, hi -> Scorecard.CalibrationBucket? in
            let inBucket = all.filter { $0.probability >= lo && $0.probability < hi }
            guard !inBucket.isEmpty else { return nil }
            return .init(label: label, lower: lo, upper: min(hi, 1), forecasts: inBucket.count, hits: inBucket.filter(\.hit).count,
                         meanProbability: mean(inBucket.map(\.probability)))
        }

        func groups(_ key: (HypothesisOutcome) -> String) -> [Scorecard.Group] {
            Dictionary(grouping: outcomes, by: key).map { label, os in
                Scorecard.Group(label: label, count: os.count, meanProbabilityOnRealized: mean(os.map(\.probabilityOnRealized)),
                                meanBrier: mean(os.map(\.brier)))
            }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
        }

        let bearWithCriteria = outcomes.filter { $0.realizedScenario == "bear" && $0.killFiredBefore != nil }
        return Scorecard(
            outcomes: outcomes.sorted { $0.horizonEnd > $1.horizonEnd },
            meanBrier: mean(outcomes.map(\.brier)), uniformBrier: uniform,
            meanProbabilityOnRealized: mean(outcomes.map(\.probabilityOnRealized)),
            rangeHitRate: Double(outcomes.filter(\.withinRange).count) / n,
            directionHitRate: directional.isEmpty ? nil : Double(directional.filter { $0 }.count) / Double(directional.count),
            meanAbsoluteExpectedError: mean(outcomes.map { abs($0.expectedError) }),
            calibration: calibration, bySector: groups(\.sector), byConfidence: groups(\.confidence),
            killCriteriaWarnedBear: bearWithCriteria.isEmpty ? nil
                : Double(bearWithCriteria.filter { $0.killFiredBefore == true }.count) / Double(bearWithCriteria.count))
    }
}

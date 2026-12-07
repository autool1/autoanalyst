import Foundation

/// How a stock moved around past results releases (8-K Item 2.02), optionally net of the market.
public struct EarningsReaction: Hashable, Sendable, Identifiable {
    public var id: Date { filed }
    public let filed: Date
    /// Close before the filing day → close the day after (covers before-open and after-close releases).
    public let twoDay: Double
    /// Close before the filing day → five trading days after.
    public let fiveDay: Double?
    /// Two-day move minus the benchmark's over the same days.
    public let excess: Double?
}

public struct EarningsReactionSummary: Hashable, Sendable {
    public let reactions: [EarningsReaction]
    public let averageAbsoluteMove: Double
    public let medianMove: Double
    public let positiveShare: Double
    public let largestUp: EarningsReaction?
    public let largestDown: EarningsReaction?
    /// Correlation between the two-day move and the following three days (post-earnings drift).
    public let driftContinuation: Double?
}

public enum EarningsReactions {
    public static func resultFilingDates(_ filings: [Filing]) -> [Date] {
        filings.filter { $0.form.uppercased().hasPrefix("8-K") && ($0.items ?? "").contains("2.02") }.map(\.filedAt)
    }

    public static func compute(eventDates: [Date], bars: [PriceBar], benchmark: [PriceBar] = []) -> EarningsReactionSummary? {
        let b = bars.sorted { $0.date < $1.date }
        let m = benchmark.sorted { $0.date < $1.date }
        let cal = Calendar(identifier: .gregorian)
        func index(before day: Date, in series: [PriceBar]) -> Int? {
            let start = cal.startOfDay(for: day)
            return series.lastIndex { $0.date < start }
        }
        var out: [EarningsReaction] = []
        for d in Set(eventDates.map { cal.startOfDay(for: $0) }).sorted() {
            guard let i = index(before: d, in: b), i + 2 < b.count, b[i].close > 0 else { continue }
            // Skip events where the "before" bar is stale (data gap).
            guard d.timeIntervalSince(b[i].date) < 6 * 86_400 else { continue }
            let base = b[i].close
            let two = (b[i + 2].close / base - 1) * 100
            let five = i + 5 < b.count ? (b[i + 5].close / base - 1) * 100 : nil
            var excess: Double?
            if let j = index(before: d, in: m), j + 2 < m.count, m[j].close > 0 {
                excess = two - (m[j + 2].close / m[j].close - 1) * 100
            }
            out.append(EarningsReaction(filed: d, twoDay: two, fiveDay: five, excess: excess))
        }
        guard !out.isEmpty else { return nil }
        let moves = out.map { $0.excess ?? $0.twoDay }
        let sorted = moves.sorted()
        let drift: Double? = {
            let pairs = out.compactMap { r in r.fiveDay.map { (r.twoDay, $0 - r.twoDay) } }
            guard pairs.count >= 4 else { return nil }
            return PortfolioAnalyzer.correlation(pairs.map(\.0), pairs.map(\.1))
        }()
        return EarningsReactionSummary(reactions: out.sorted { $0.filed > $1.filed },
                                       averageAbsoluteMove: moves.map(abs).reduce(0, +) / Double(moves.count),
                                       medianMove: sorted[sorted.count / 2],
                                       positiveShare: Double(moves.filter { $0 > 0 }.count) / Double(moves.count) * 100,
                                       largestUp: out.max { ($0.excess ?? $0.twoDay) < ($1.excess ?? $1.twoDay) },
                                       largestDown: out.min { ($0.excess ?? $0.twoDay) < ($1.excess ?? $1.twoDay) },
                                       driftContinuation: drift)
    }
}

import Foundation

/// What the paper portfolio held from `date` until the next snapshot.
public struct HoldingsSnapshot: Codable, Hashable, Sendable {
    public var date: Date
    public var shares: [String: Double]
    public var cash: Double

    public init(date: Date, shares: [String: Double], cash: Double) {
        self.date = date
        self.shares = shares.filter { $0.value != 0 }
        self.cash = cash
    }
}

public extension PaperPortfolio {
    var currentHoldings: [String: Double] {
        var out: [String: Double] = [:]
        for p in positions where p.shares != 0 { out[p.ticker, default: 0] += p.shares }
        return out
    }

    /// Records today's holdings if they changed since the last snapshot. Several edits on one day
    /// collapse into one snapshot, so typing a share count doesn't leave a trail of half-typed numbers.
    mutating func recordSnapshot(now: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) {
        let snap = HoldingsSnapshot(date: now, shares: currentHoldings, cash: cash)
        if snapshots.isEmpty {
            snapshots = Self.seed(positions: positions, cash: cash)
        }
        if let last = snapshots.last, last.shares == snap.shares, last.cash == snap.cash { return }
        if let last = snapshots.last, calendar.isDate(last.date, inSameDayAs: now) {
            snapshots[snapshots.count - 1] = HoldingsSnapshot(date: last.date, shares: snap.shares, cash: snap.cash)
            // A same-day edit that returns to the previous holdings undoes the change.
            if snapshots.count >= 2, snapshots[snapshots.count - 2].shares == snap.shares, snapshots[snapshots.count - 2].cash == snap.cash {
                snapshots.removeLast()
            }
        } else {
            snapshots.append(snap)
        }
    }

    /// History to analyse: the recorded snapshots, or (for portfolios from before snapshots existed)
    /// each position assumed held at today's size since it was added.
    var effectiveSnapshots: [HoldingsSnapshot] {
        snapshots.isEmpty ? Self.seed(positions: positions, cash: cash) : snapshots
    }

    static func seed(positions: [PaperPosition], cash: Double) -> [HoldingsSnapshot] {
        let held = positions.filter { $0.shares != 0 }
        let days = Set(held.map { Calendar(identifier: .gregorian).startOfDay(for: $0.addedAt) }).sorted()
        return days.map { day in
            var shares: [String: Double] = [:]
            for p in held where Calendar(identifier: .gregorian).startOfDay(for: p.addedAt) <= day { shares[p.ticker, default: 0] += p.shares }
            return HoldingsSnapshot(date: day, shares: shares, cash: cash)
        }
    }
}

public struct PerformancePoint: Hashable, Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    public let value: Double
    /// Time-weighted growth of 100 (adding or removing money doesn't move it).
    public let portfolioIndex: Double
    /// Benchmark growth of 100 over the same days.
    public let benchmarkIndex: Double?
}

/// One change to the portfolio, and how it has worked out since.
public struct PortfolioDecision: Hashable, Sendable, Identifiable {
    public var id: String { "\(ticker)|\(date.timeIntervalSince1970)" }
    public let date: Date
    public let ticker: String
    /// Positive = bought / added, negative = sold / trimmed.
    public let sharesChange: Double
    public let priceThen: Double
    public let priceNow: Double
    /// Gain or loss caused by the change since it was made (for a sale: what selling avoided or missed).
    public var impact: Double { sharesChange * (priceNow - priceThen) }
    public var moveSince: Double { priceThen > 0 ? (priceNow / priceThen - 1) * 100 : 0 }
}

public struct PerformanceSummary: Hashable, Sendable {
    public let points: [PerformancePoint]
    public let decisions: [PortfolioDecision]
    public let totalReturn: Double?
    public let benchmarkReturn: Double?
    public let maxDrawdown: Double?
    public var excessReturn: Double? { totalReturn.flatMap { t in benchmarkReturn.map { t - $0 } } }
}

public enum PerformanceAnalyzer {
    /// Last close on or before `day` (forward-filled across holidays and gaps).
    static func price(_ bars: [PriceBar], on day: Date) -> Double? {
        var lo = 0, hi = bars.count
        while lo < hi { let mid = (lo + hi) / 2; if bars[mid].date <= day { lo = mid + 1 } else { hi = mid } }
        return lo > 0 ? bars[lo - 1].close : nil
    }

    static func value(_ s: HoldingsSnapshot, on day: Date, history: [String: [PriceBar]]) -> Double? {
        var v = s.cash
        for (t, n) in s.shares {
            guard let p = price(history[t] ?? [], on: day) else { return nil }
            v += n * p
        }
        return v
    }

    /// Daily value and time-weighted return from the first snapshot to the last trading day.
    /// `calendarDays` are the trading days to use (the benchmark's dates work well).
    public static func analyze(snapshots: [HoldingsSnapshot], history: [String: [PriceBar]], benchmark: [PriceBar],
                               calendarDays: [Date]? = nil) -> PerformanceSummary {
        let snaps = snapshots.sorted { $0.date < $1.date }
        let sortedHistory = history.mapValues { $0.sorted { $0.date < $1.date } }
        let bench = benchmark.sorted { $0.date < $1.date }
        guard let first = snaps.first else { return PerformanceSummary(points: [], decisions: [], totalReturn: nil, benchmarkReturn: nil, maxDrawdown: nil) }
        let startDay = Calendar(identifier: .gregorian).startOfDay(for: first.date)
        // Trading days: given, else the benchmark's, else every date any holding traded.
        let allDays = calendarDays ?? (bench.isEmpty ? Array(Set(sortedHistory.values.flatMap { $0.map(\.date) })) : bench.map(\.date))
        let days = allDays.filter { $0 >= startDay }.sorted()

        var points: [PerformancePoint] = []
        var index = 100.0
        var prevValue: Double?
        var benchStart: Double?
        var s = 0
        for day in days {
            // The snapshot in force at the end of this day.
            var current = s
            while current + 1 < snaps.count, snaps[current + 1].date <= day.addingTimeInterval(86_399) { current += 1 }
            guard let v = value(snaps[current], on: day, history: sortedHistory) else { continue }
            if let pv = prevValue, pv > 0 {
                // Money moved in or out = the new holdings minus the old ones, both at today's prices.
                var flow = 0.0
                if current != s, let old = value(snaps[s], on: day, history: sortedHistory) { flow = v - old }
                index *= (v - flow) / pv
            }
            s = current
            prevValue = v
            let b = price(bench, on: day)
            if benchStart == nil, let b { benchStart = b }
            points.append(PerformancePoint(date: day, value: v, portfolioIndex: index,
                                           benchmarkIndex: b.flatMap { bv in benchStart.map { bv / $0 * 100 } }))
        }

        var peak = 0.0, drawdown = 0.0
        for p in points {
            peak = max(peak, p.portfolioIndex)
            if peak > 0 { drawdown = min(drawdown, (p.portfolioIndex / peak - 1) * 100) }
        }
        let last = points.last
        return PerformanceSummary(points: points, decisions: decisions(snaps, history: sortedHistory, latest: last?.date),
                                  totalReturn: last.map { $0.portfolioIndex - 100 },
                                  benchmarkReturn: last?.benchmarkIndex.map { $0 - 100 },
                                  maxDrawdown: points.isEmpty ? nil : drawdown)
    }

    /// Changes between consecutive snapshots (the first snapshot is the starting point, not a decision).
    static func decisions(_ snaps: [HoldingsSnapshot], history: [String: [PriceBar]], latest: Date?) -> [PortfolioDecision] {
        guard snaps.count >= 2, let latest else { return [] }
        var out: [PortfolioDecision] = []
        for i in 1..<snaps.count {
            let before = snaps[i - 1].shares, after = snaps[i].shares
            for t in Set(before.keys).union(after.keys).sorted() {
                let change = (after[t] ?? 0) - (before[t] ?? 0)
                guard abs(change) > 1e-9, let then = price(history[t] ?? [], on: snaps[i].date),
                      let now = price(history[t] ?? [], on: latest) else { continue }
                out.append(PortfolioDecision(date: snaps[i].date, ticker: t, sharesChange: change, priceThen: then, priceNow: now))
            }
        }
        return out.sorted { $0.date > $1.date }
    }

    /// Every ticker the portfolio has held.
    public static func tickers(_ snapshots: [HoldingsSnapshot]) -> Set<String> {
        Set(snapshots.flatMap { $0.shares.keys })
    }
}

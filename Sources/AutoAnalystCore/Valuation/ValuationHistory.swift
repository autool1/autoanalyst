import Foundation

/// "Cheap vs itself": monthly valuation multiples over up to ten years, from SEC annual data and
/// daily prices, using only fundamentals that were public at each date (fiscal year + ~75 days).
public enum HistoricalMultiple: String, CaseIterable, Codable, Sendable, Identifiable {
    case pe = "P/E"
    case ps = "P/S"
    case pfcf = "P/FCF"
    case evEbit = "EV/EBIT"
    case pb = "P/B"
    case fcfYield = "FCF yield"

    public var id: String { rawValue }

    /// For yields, higher = cheaper; for multiples, lower = cheaper.
    public var higherIsCheaper: Bool { self == .fcfYield }

    public func format(_ v: Double) -> String {
        self == .fcfYield ? String(format: "%.1f%%", v) : String(format: "%.1f×", v)
    }

    public var help: String {
        switch self {
        case .pe: return "Price ÷ diluted EPS of the latest annual report."
        case .ps: return "Market cap ÷ annual revenue."
        case .pfcf: return "Market cap ÷ free cash flow (operating cash flow − capex)."
        case .evEbit: return "(Market cap + long-term debt − cash) ÷ operating income. A proxy for EV/EBITDA, which needs D&A the free data doesn't break out."
        case .pb: return "Market cap ÷ shareholders' equity."
        case .fcfYield: return "Free cash flow ÷ market cap."
        }
    }
}

public struct MultipleHistory: Hashable, Sendable, Identifiable {
    public struct Point: Hashable, Sendable, Identifiable {
        public var id: Date { date }
        public let date: Date
        public let value: Double
    }
    public var id: HistoricalMultiple { multiple }
    public let multiple: HistoricalMultiple
    public let points: [Point]
    public let current: Double?
    public let median: Double
    public let p25: Double
    public let p75: Double
    public let min: Double
    public let max: Double
    /// Percentile of the current value within its own history (0–100).
    public let currentPercentile: Double?

    /// "Cheaper than 80% of the last 10 years" style reading, accounting for direction.
    public var cheapness: Double? {
        currentPercentile.map { multiple.higherIsCheaper ? $0 : 100 - $0 }
    }

    public var verdict: String? {
        guard let c = cheapness else { return nil }
        let years = points.count >= 2 ? Int((points.last!.date.timeIntervalSince(points.first!.date) / (365.25 * 86_400)).rounded()) : 0
        let span = years > 0 ? "\(years)-year" : "available"
        switch c {
        case 80...: return "Cheaper than \(Int(c))% of its \(span) history"
        case 60..<80: return "On the cheap side of its \(span) range"
        case 40..<60: return "Near the middle of its \(span) range"
        case 20..<40: return "On the expensive side of its \(span) range"
        default: return "More expensive than \(Int(100 - c))% of its \(span) history"
        }
    }
}

public enum ValuationHistory {
    /// Days after a fiscal-year end before the annual report is assumed public.
    static let reportingLag: TimeInterval = 75 * 86_400

    public static func compute(financials: [AnnualFinancials], bars: [PriceBar], fiscalYearEndMonth: Int = 12,
                               now: Date = Date()) -> [MultipleHistory] {
        let cal = Calendar(identifier: .gregorian)
        let sortedBars = bars.sorted { $0.date < $1.date }
        guard sortedBars.count > 20 else { return [] }
        // When each fiscal year's numbers became available.
        let available: [(Date, AnnualFinancials)] = financials.compactMap { f in
            guard let end = cal.date(from: DateComponents(year: f.fiscalYear, month: fiscalYearEndMonth + 1, day: 0)) else { return nil }
            return (end.addingTimeInterval(reportingLag), f)
        }.sorted { $0.0 < $1.0 }
        guard !available.isEmpty else { return [] }

        // Month-end samples (last bar of each month) plus the latest bar.
        var samples: [PriceBar] = []
        for (i, b) in sortedBars.enumerated() {
            let next = i + 1 < sortedBars.count ? sortedBars[i + 1] : nil
            if next == nil || cal.component(.month, from: next!.date) != cal.component(.month, from: b.date) { samples.append(b) }
        }

        var series: [HistoricalMultiple: [MultipleHistory.Point]] = [:]
        for bar in samples {
            guard let f = available.last(where: { $0.0 <= bar.date })?.1 else { continue }
            let price = bar.close
            guard price > 0 else { continue }
            let shares = f.sharesOutstanding
            let mcap = shares.map { $0 * price }
            func add(_ m: HistoricalMultiple, _ v: Double?) {
                guard let v, v.isFinite, v > 0 else { return }
                series[m, default: []].append(.init(date: bar.date, value: v))
            }
            if let eps = f.epsDiluted, eps > 0 { add(.pe, price / eps) }
            if let mcap, let rev = f.revenue, rev > 0 { add(.ps, mcap / rev) }
            if let mcap, let fcf = f.freeCashFlow, fcf > 0 {
                add(.pfcf, mcap / fcf)
                add(.fcfYield, fcf / mcap * 100)
            }
            if let mcap, let oi = f.operatingIncome, oi > 0 {
                add(.evEbit, (mcap + (f.longTermDebt ?? 0) - (f.cash ?? 0)) / oi)
            }
            if let mcap, let eq = f.equity, eq > 0 { add(.pb, mcap / eq) }
        }

        return HistoricalMultiple.allCases.compactMap { m in
            guard let pts = series[m], pts.count >= 12 else { return nil }
            // Trim extreme outliers (e.g. P/E when earnings briefly collapsed) from the statistics, not the chart.
            let vals = pts.map(\.value).sorted()
            func q(_ p: Double) -> Double { vals[Swift.min(vals.count - 1, Int(Double(vals.count - 1) * p))] }
            let current = pts.last?.value
            let pct = current.map { c in Double(vals.filter { $0 < c }.count) / Double(vals.count) * 100 }
            return MultipleHistory(multiple: m, points: pts, current: current, median: q(0.5), p25: q(0.25), p75: q(0.75),
                                   min: q(0.02), max: q(0.98), currentPercentile: pct)
        }
    }
}

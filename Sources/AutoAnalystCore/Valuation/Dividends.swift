import Foundation

/// Dividend history, growth streak, safety and yield vs its own history, from SEC annual data.
public struct DividendAnalysis: Hashable, Sendable {
    public struct Year: Hashable, Sendable, Identifiable {
        public var id: Int { fiscalYear }
        public let fiscalYear: Int
        public let dps: Double
        public let payoutRatio: Double?        // % of net income
        public let fcfCoverage: Double?        // FCF ÷ dividends paid
        public let yieldAtYearEnd: Double?     // %
    }
    public struct Factor: Hashable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let value: String
        /// 0–1 contribution to safety.
        public let score: Double
        public let note: String
    }

    public let years: [Year]
    public let growthStreak: Int             // consecutive annual increases up to the latest year
    public let yearsWithoutCut: Int
    public let cagr5: Double?
    public let cagr10: Double?
    public let currentYield: Double?
    public let medianYield: Double?
    public let yieldPercentile: Double?
    public let safetyScore: Int              // 0–100
    public let factors: [Factor]

    public var safetyLabel: String {
        switch safetyScore {
        case 75...: return "Well covered"
        case 55..<75: return "Adequately covered"
        case 35..<55: return "Stretched"
        default: return "At risk"
        }
    }
}

public enum DividendAnalyzer {
    public static func analyze(financials: [AnnualFinancials], bars: [PriceBar], currentPrice: Double?,
                               interestCoverage: Double?) -> DividendAnalysis? {
        let sorted = financials.sorted { $0.fiscalYear < $1.fiscalYear }
        let cal = Calendar(identifier: .gregorian)
        let sortedBars = bars.sorted { $0.date < $1.date }

        func dps(_ f: AnnualFinancials) -> Double? {
            if let d = f.dividendsPerShare, d > 0 { return d }
            if let paid = f.dividendsPaid.map(abs), paid > 0, let sh = f.sharesOutstanding, sh > 0 { return paid / sh }
            return nil
        }
        let years: [DividendAnalysis.Year] = sorted.compactMap { f in
            guard let d = dps(f) else { return nil }
            let paid = f.dividendsPaid.map(abs) ?? (f.sharesOutstanding.map { $0 * d })
            let payout = f.netIncome.flatMap { ni in ni > 0 ? paid.map { $0 / ni * 100 } : nil }
            let coverage = f.freeCashFlow.flatMap { fcf in paid.flatMap { $0 > 0 ? fcf / $0 : nil } }
            var y: Double?
            if let end = cal.date(from: DateComponents(year: f.fiscalYear, month: 12, day: 31)),
               let close = sortedBars.last(where: { $0.date <= end && $0.date > end.addingTimeInterval(-20 * 86_400) })?.close, close > 0 {
                y = d / close * 100
            }
            return .init(fiscalYear: f.fiscalYear, dps: d, payoutRatio: payout, fcfCoverage: coverage, yieldAtYearEnd: y)
        }
        guard let latest = years.last else { return nil }

        var streak = 0
        for i in stride(from: years.count - 1, to: 0, by: -1) {
            guard years[i].fiscalYear == years[i - 1].fiscalYear + 1, years[i].dps > years[i - 1].dps * 1.001 else { break }
            streak += 1
        }
        var noCut = 1
        for i in stride(from: years.count - 1, to: 0, by: -1) {
            guard years[i].fiscalYear == years[i - 1].fiscalYear + 1, years[i].dps >= years[i - 1].dps * 0.98 else { break }
            noCut += 1
        }
        func cagr(_ n: Int) -> Double? {
            guard let base = years.first(where: { $0.fiscalYear == latest.fiscalYear - n }), base.dps > 0 else { return nil }
            return (pow(latest.dps / base.dps, 1 / Double(n)) - 1) * 100
        }

        let currentYield = currentPrice.flatMap { $0 > 0 ? latest.dps / $0 * 100 : nil }
        let hist = years.compactMap(\.yieldAtYearEnd).sorted()
        let median = hist.isEmpty ? nil : hist[hist.count / 2]
        let pct = currentYield.flatMap { c in hist.count >= 3 ? Double(hist.filter { $0 < c }.count) / Double(hist.count) * 100 : nil }

        // Safety factors.
        var factors: [DividendAnalysis.Factor] = []
        if let p = latest.payoutRatio {
            let s: Double = p < 50 ? 1.0 : (p < 70 ? 0.75 : (p < 90 ? 0.45 : (p < 110 ? 0.2 : 0.0)))
            factors.append(.init(name: "Payout ratio", value: String(format: "%.0f%%", p), score: s, note: "Dividends ÷ net income. Under 60% leaves room for a bad year."))
        }
        if let c = latest.fcfCoverage {
            let s: Double = c > 2 ? 1.0 : (c > 1.4 ? 0.75 : (c > 1 ? 0.45 : (c > 0.7 ? 0.2 : 0.0)))
            factors.append(.init(name: "Free-cash-flow cover", value: String(format: "%.1f×", c), score: s, note: "Free cash flow ÷ dividends paid. Below 1× means the dividend isn't funded by cash generation."))
        }
        let f = sorted.last
        if let fcf = f?.freeCashFlow, fcf > 0 {
            let netDebt = (f?.longTermDebt ?? 0) - (f?.cash ?? 0)
            let lev = netDebt / fcf
            let s: Double = lev < 1 ? 1.0 : (lev < 3 ? 0.7 : (lev < 5 ? 0.35 : 0.1))
            factors.append(.init(name: "Net debt ÷ FCF", value: String(format: "%.1f yrs", max(lev, 0)), score: s, note: "Years of free cash flow to repay net debt."))
        }
        if let ic = interestCoverage {
            let s: Double = ic > 10 ? 1.0 : (ic > 5 ? 0.75 : (ic > 2.5 ? 0.4 : 0.1))
            factors.append(.init(name: "Interest coverage", value: String(format: "%.1f×", ic), score: s, note: "Operating profit ÷ interest."))
        }
        let recentLosses = sorted.suffix(5).filter { ($0.netIncome ?? 0) < 0 }.count
        factors.append(.init(name: "Earnings stability", value: recentLosses == 0 ? "No losses in 5 yrs" : "\(recentLosses) loss year\(recentLosses == 1 ? "" : "s")",
                             score: recentLosses == 0 ? 1.0 : (recentLosses == 1 ? 0.5 : 0.1), note: "Loss years in the last five reported."))
        factors.append(.init(name: "Track record", value: "\(noCut) yr\(noCut == 1 ? "" : "s") without a cut",
                             score: min(1, Double(noCut) / 8), note: "Consecutive years without a dividend cut in the available history."))
        let weights: [String: Double] = ["Payout ratio": 1.2, "Free-cash-flow cover": 1.5, "Net debt ÷ FCF": 1, "Interest coverage": 0.6,
                                         "Earnings stability": 0.8, "Track record": 0.7]
        let total = factors.reduce(0) { $0 + (weights[$1.name] ?? 1) }
        let score = total > 0 ? factors.reduce(0) { $0 + $1.score * (weights[$1.name] ?? 1) } / total * 100 : 0

        return DividendAnalysis(years: years, growthStreak: streak, yearsWithoutCut: noCut, cagr5: cagr(5), cagr10: cagr(10),
                                currentYield: currentYield, medianYield: median, yieldPercentile: pct,
                                safetyScore: Int(score.rounded()), factors: factors)
    }
}

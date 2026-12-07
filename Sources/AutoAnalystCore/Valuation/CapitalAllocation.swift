import Foundation

/// How management has used the company's cash: returns on invested capital, reinvestment, buybacks
/// (and whether they bought cheap or dear), dividends, acquisitions and dilution.
public struct CapitalAllocationReport: Hashable, Sendable {
    public struct Year: Hashable, Sendable, Identifiable {
        public var id: Int { fiscalYear }
        public let fiscalYear: Int
        public let roic: Double?            // %
        public let nopat: Double?
        public let investedCapital: Double?
        public let shareChange: Double?     // % vs prior year
        public let buybacks: Double
        public let peAtBuyback: Double?     // P/E using that year's average price and EPS
    }
    public struct Use: Hashable, Sendable, Identifiable {
        public var id: String { label }
        public let label: String
        public let amount: Double
        public let share: Double            // % of operating cash flow
    }

    public let years: [Year]
    public let uses: [Use]
    public let totalOperatingCashFlow: Double
    public let averageROIC: Double?
    public let incrementalROIC: Double?
    public let reinvestmentRate: Double?   // % of NOPAT reinvested (net capex + acquisitions)
    public let netShareChange: Double?     // % over the window
    public let buybackWeightedPE: Double?
    public let medianPE: Double?
    public let sbcOffsetByBuybacks: Double? // % of SBC cost covered by buybacks
    public let verdicts: [String]
}

public enum CapitalAllocationAnalyzer {
    static func taxRate(_ f: AnnualFinancials) -> Double {
        guard let pre = f.pretaxIncome, pre > 0, let tax = f.incomeTax else { return 0.21 }
        return min(max(tax / pre, 0), 0.35)
    }

    static func investedCapital(_ f: AnnualFinancials) -> Double? {
        guard let eq = f.equity else { return nil }
        let ic = eq + (f.longTermDebt ?? 0) - (f.cash ?? 0)
        return ic > 0 ? ic : nil
    }

    public static func analyze(financials: [AnnualFinancials], bars: [PriceBar]) -> CapitalAllocationReport? {
        let fs = financials.sorted { $0.fiscalYear < $1.fiscalYear }
        guard fs.count >= 2 else { return nil }
        let cal = Calendar(identifier: .gregorian)
        let sortedBars = bars.sorted { $0.date < $1.date }

        func avgPrice(_ year: Int) -> Double? {
            let closes = sortedBars.filter { cal.component(.year, from: $0.date) == year }.map(\.close)
            return closes.isEmpty ? nil : closes.reduce(0, +) / Double(closes.count)
        }

        var rows: [CapitalAllocationReport.Year] = []
        for (i, f) in fs.enumerated() {
            let nopat = f.operatingIncome.map { $0 * (1 - taxRate(f)) }
            let ic: Double? = {
                guard let now = investedCapital(f) else { return nil }
                if i > 0, let before = investedCapital(fs[i - 1]) { return (now + before) / 2 }
                return now
            }()
            let roic: Double? = { if let n = nopat, let c = ic { return n / c * 100 }; return nil }()
            let shareChange: Double? = {
                guard i > 0, let s1 = f.sharesOutstanding, let s0 = fs[i - 1].sharesOutstanding, s0 > 0 else { return nil }
                return (s1 / s0 - 1) * 100
            }()
            let pe: Double? = {
                guard let eps = f.epsDiluted, eps > 0, let p = avgPrice(f.fiscalYear) else { return nil }
                return p / eps
            }()
            rows.append(.init(fiscalYear: f.fiscalYear, roic: roic, nopat: nopat, investedCapital: ic, shareChange: shareChange,
                              buybacks: abs(f.buybacks ?? 0), peAtBuyback: pe))
        }

        // Uses of operating cash flow over the window.
        let cfo = fs.compactMap(\.operatingCashFlow).reduce(0, +)
        let capex = fs.compactMap(\.capex).map(abs).reduce(0, +)
        let acquisitions = fs.compactMap(\.acquisitions).map(abs).reduce(0, +)
        let dividends = fs.compactMap(\.dividendsPaid).map(abs).reduce(0, +)
        let buybacks = rows.reduce(0) { $0 + $1.buybacks }
        let debtChange = (fs.last?.longTermDebt ?? 0) - (fs.first?.longTermDebt ?? 0)
        let cashChange = (fs.last?.cash ?? 0) - (fs.first?.cash ?? 0)
        var uses: [CapitalAllocationReport.Use] = []
        func use(_ label: String, _ amount: Double) {
            guard amount != 0, cfo > 0 else { return }
            uses.append(.init(label: label, amount: amount, share: amount / cfo * 100))
        }
        use("Capital expenditure", capex)
        use("Acquisitions", acquisitions)
        use("Dividends", dividends)
        use("Buybacks", buybacks)
        if debtChange < 0 { use("Debt repaid", -debtChange) }
        if cashChange > 0 { use("Cash build-up", cashChange) }

        let roics = rows.compactMap(\.roic)
        let avgROIC = roics.isEmpty ? nil : roics.reduce(0, +) / Double(roics.count)
        var incremental: Double?
        if let first = rows.first(where: { $0.nopat != nil && $0.investedCapital != nil }),
           let last = rows.last(where: { $0.nopat != nil && $0.investedCapital != nil }), last.fiscalYear > first.fiscalYear,
           let dIC = last.investedCapital.flatMap({ l in first.investedCapital.map { l - $0 } }), dIC > 0,
           let dN = last.nopat.flatMap({ l in first.nopat.map { l - $0 } }) {
            incremental = dN / dIC * 100
        }
        let nopatTotal = rows.compactMap(\.nopat).reduce(0, +)
        let depreciation = fs.compactMap(\.depreciation).reduce(0, +)
        let reinvestment = nopatTotal > 0 ? (capex - depreciation + acquisitions) / nopatTotal * 100 : nil
        let netShares: Double? = {
            guard let s1 = fs.last?.sharesOutstanding, let s0 = fs.first?.sharesOutstanding, s0 > 0 else { return nil }
            return (s1 / s0 - 1) * 100
        }()
        let weighted = rows.filter { $0.buybacks > 0 && $0.peAtBuyback != nil }
        let wTotal = weighted.reduce(0) { $0 + $1.buybacks }
        let bwPE = wTotal > 0 ? weighted.reduce(0) { $0 + $1.buybacks * $1.peAtBuyback! } / wTotal : nil
        let pes = rows.compactMap(\.peAtBuyback).sorted()
        let medianPE = pes.isEmpty ? nil : pes[pes.count / 2]
        let sbc = fs.compactMap(\.stockBasedComp).reduce(0, +)
        let sbcOffset = sbc > 0 ? buybacks / sbc * 100 : nil

        var verdicts: [String] = []
        if let a = avgROIC {
            verdicts.append(a > 15 ? String(format: "High returns on capital: %.0f%% average ROIC.", a)
                            : a > 8 ? String(format: "Moderate returns on capital: %.0f%% average ROIC.", a)
                            : String(format: "Low returns on capital: %.0f%% average ROIC, likely below its cost of capital.", a))
        }
        if let inc = incremental {
            verdicts.append(String(format: "Each extra dollar invested earned about %.0f%% (incremental ROIC).", inc))
        }
        if let bw = bwPE, let m = medianPE, buybacks > 0 {
            verdicts.append(bw < m * 0.9 ? String(format: "Buybacks skewed to cheaper years (P/E %.1f vs median %.1f).", bw, m)
                            : bw > m * 1.1 ? String(format: "Buybacks skewed to expensive years (P/E %.1f vs median %.1f).", bw, m)
                            : "Buybacks were spread fairly evenly across valuations.")
        }
        if let n = netShares {
            verdicts.append(n < -1 ? String(format: "Share count fell %.1f%% over the period.", -n)
                            : n > 1 ? String(format: "Share count rose %.1f%%: dilution outpaced buybacks.", n)
                            : "Share count roughly flat.")
        }
        if let off = sbcOffset, off < 100, buybacks > 0 {
            verdicts.append(String(format: "Buybacks covered only %.0f%% of stock-based compensation.", off))
        }
        return CapitalAllocationReport(years: rows, uses: uses.sorted { $0.amount > $1.amount }, totalOperatingCashFlow: cfo,
                                       averageROIC: avgROIC, incrementalROIC: incremental, reinvestmentRate: reinvestment,
                                       netShareChange: netShares, buybackWeightedPE: bwPE, medianPE: medianPE,
                                       sbcOffsetByBuybacks: sbcOffset, verdicts: verdicts)
    }
}

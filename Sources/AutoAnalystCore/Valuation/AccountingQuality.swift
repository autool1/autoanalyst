import Foundation

/// Earnings-quality checks from SEC annual data: Beneish M-score, accruals, cash conversion and
/// working-capital trends. These are screening heuristics, not findings of wrongdoing.
public struct AccountingFlag: Hashable, Sendable, Identifiable {
    public enum Status: String, Sendable { case ok = "OK", watch = "Watch", flag = "Flag" }
    public var id: String { name }
    public let name: String
    public let value: String
    public let status: Status
    public let explanation: String
}

public struct BeneishScore: Hashable, Sendable {
    public let m: Double
    public let components: [(name: String, value: Double)]
    /// −1.78 is Beneish's original cut-off; above it resembles past manipulators.
    public var aboveThreshold: Bool { m > -1.78 }

    public static func == (a: BeneishScore, b: BeneishScore) -> Bool { a.m == b.m }
    public func hash(into h: inout Hasher) { h.combine(m) }
}

public struct AccountingReport: Hashable, Sendable {
    public struct Point: Hashable, Sendable, Identifiable {
        public var id: String { "\(series)|\(year)" }
        public let series: String
        public let year: Int
        public let value: Double
    }
    public let beneish: BeneishScore?
    public let flags: [AccountingFlag]
    /// DSO, DIO, cash conversion and accruals by year, for charts.
    public let trends: [Point]
    public var flagCount: Int { flags.filter { $0.status == .flag }.count }
    public var watchCount: Int { flags.filter { $0.status == .watch }.count }
}

public enum AccountingQuality {
    public static func beneish(current c: AnnualFinancials, prior p: AnnualFinancials) -> BeneishScore? {
        guard let s1 = c.revenue, let s0 = p.revenue, s1 > 0, s0 > 0,
              let ta1 = c.totalAssets, let ta0 = p.totalAssets, ta1 > 0, ta0 > 0 else { return nil }
        func gm(_ f: AnnualFinancials) -> Double? {
            if let gp = f.grossProfit, let r = f.revenue, r > 0 { return gp / r }
            if let cogs = f.costOfRevenue, let r = f.revenue, r > 0 { return (r - cogs) / r }
            return nil
        }
        // Missing components fall back to the neutral value 1 (or 0 for accruals) and are reported.
        let dsri: Double = { if let r1 = c.receivables, let r0 = p.receivables, r0 > 0 { return (r1 / s1) / (r0 / s0) }; return 1 }()
        let gmi: Double = { if let g0 = gm(p), let g1 = gm(c), g1 > 0 { return g0 / g1 }; return 1 }()
        let aqi: Double = {
            guard let ca1 = c.currentAssets, let ca0 = p.currentAssets, let pp1 = c.ppeNet, let pp0 = p.ppeNet else { return 1 }
            let q1 = 1 - (ca1 + pp1) / ta1, q0 = 1 - (ca0 + pp0) / ta0
            return q0 != 0 ? q1 / q0 : 1
        }()
        let sgi = s1 / s0
        let depi: Double = {
            guard let d1 = c.depreciation, let d0 = p.depreciation, let pp1 = c.ppeNet, let pp0 = p.ppeNet, d1 + pp1 > 0, d0 + pp0 > 0 else { return 1 }
            let r1 = d1 / (d1 + pp1), r0 = d0 / (d0 + pp0)
            return r1 > 0 ? r0 / r1 : 1
        }()
        let sgai: Double = { if let a1 = c.sga, let a0 = p.sga, a0 > 0 { return (a1 / s1) / (a0 / s0) }; return 1 }()
        let lvgi: Double = {
            guard let cl1 = c.currentLiabilities, let cl0 = p.currentLiabilities else { return 1 }
            let l1 = (cl1 + (c.longTermDebt ?? 0)) / ta1, l0 = (cl0 + (p.longTermDebt ?? 0)) / ta0
            return l0 > 0 ? l1 / l0 : 1
        }()
        let tata: Double = { if let ni = c.netIncome, let cfo = c.operatingCashFlow { return (ni - cfo) / ta1 }; return 0 }()
        let comps: [(name: String, value: Double)] = [("DSRI (receivables vs sales)", dsri), ("GMI (gross margin decline)", gmi), ("AQI (asset quality)", aqi),
                 ("SGI (sales growth)", sgi), ("DEPI (depreciation slowdown)", depi), ("SGAI (SG&A vs sales)", sgai),
                 ("LVGI (leverage)", lvgi), ("TATA (accruals / assets)", tata)]
        let m = -4.84 + 0.92 * dsri + 0.528 * gmi + 0.404 * aqi + 0.892 * sgi + 0.115 * depi - 0.172 * sgai + 4.679 * tata - 0.327 * lvgi
        return BeneishScore(m: m, components: comps)
    }

    public static func analyze(_ financials: [AnnualFinancials]) -> AccountingReport? {
        let years = financials.sorted { $0.fiscalYear < $1.fiscalYear }
        guard let c = years.last else { return nil }
        let p = years.count >= 2 ? years[years.count - 2] : nil
        var flags: [AccountingFlag] = []
        var trends: [AccountingReport.Point] = []

        for y in years {
            if let r = y.revenue, r > 0, let rec = y.receivables { trends.append(.init(series: "DSO (days)", year: y.fiscalYear, value: rec / r * 365)) }
            if let cogs = y.costOfRevenue ?? y.grossProfit.flatMap({ gp in y.revenue.map { $0 - gp } }), cogs > 0, let inv = y.inventory {
                trends.append(.init(series: "DIO (days)", year: y.fiscalYear, value: inv / cogs * 365))
            }
            if let ni = y.netIncome, ni > 0, let cfo = y.operatingCashFlow {
                trends.append(.init(series: "Cash conversion (CFO ÷ NI)", year: y.fiscalYear, value: cfo / ni))
            }
        }

        // Cash conversion over the last three years (more robust than one year).
        let recent = years.suffix(3)
        let ni3 = recent.compactMap(\.netIncome).reduce(0, +), cfo3 = recent.compactMap(\.operatingCashFlow).reduce(0, +)
        if ni3 > 0, recent.allSatisfy({ $0.netIncome != nil && $0.operatingCashFlow != nil }) {
            let conv = cfo3 / ni3
            flags.append(.init(name: "Cash conversion (3 yrs)", value: String(format: "%.2f×", conv),
                               status: conv < 0.8 ? .flag : (conv < 1 ? .watch : .ok),
                               explanation: "Operating cash flow ÷ net income. Persistently below 1 means profits aren't turning into cash."))
        }
        if let ni = c.netIncome, let cfo = c.operatingCashFlow, let ta = c.totalAssets, ta > 0 {
            let avgTA = ((p?.totalAssets ?? ta) + ta) / 2
            let accruals = (ni - cfo) / avgTA * 100
            flags.append(.init(name: "Accruals ratio", value: String(format: "%.1f%%", accruals),
                               status: accruals > 10 ? .flag : (accruals > 5 ? .watch : .ok),
                               explanation: "(Net income − operating cash flow) ÷ average assets. High accruals have historically preceded weaker returns."))
        }
        if let p, let r1 = c.revenue, let r0 = p.revenue, r0 > 0 {
            let salesGrowth = (r1 / r0 - 1) * 100
            if let a1 = c.receivables, let a0 = p.receivables, a0 > 0 {
                let g = (a1 / a0 - 1) * 100
                let gap = g - salesGrowth
                flags.append(.init(name: "Receivables vs sales growth", value: String(format: "%+.0f%% vs %+.0f%%", g, salesGrowth),
                                   status: gap > 20 ? .flag : (gap > 10 ? .watch : .ok),
                                   explanation: "Receivables growing much faster than revenue can mean looser credit terms or aggressive revenue recognition."))
            }
            if let i1 = c.inventory, let i0 = p.inventory, i0 > 0 {
                let g = (i1 / i0 - 1) * 100
                let gap = g - salesGrowth
                flags.append(.init(name: "Inventory vs sales growth", value: String(format: "%+.0f%% vs %+.0f%%", g, salesGrowth),
                                   status: gap > 25 ? .flag : (gap > 12 ? .watch : .ok),
                                   explanation: "Inventory building faster than sales can signal slowing demand or future write-downs."))
            }
        }
        if let rev = c.revenue, rev > 0, let sbc = c.stockBasedComp {
            let share = sbc / rev * 100
            flags.append(.init(name: "Stock-based comp", value: String(format: "%.1f%% of revenue", share),
                               status: share > 15 ? .flag : (share > 7 ? .watch : .ok),
                               explanation: "A real cost to shareholders that adjusted earnings often exclude."))
        }
        if let gw = c.goodwill, let eq = c.equity, eq > 0 {
            let r = gw / eq * 100
            flags.append(.init(name: "Goodwill ÷ equity", value: String(format: "%.0f%%", r), status: r > 100 ? .flag : (r > 60 ? .watch : .ok),
                               explanation: "Large goodwill from acquisitions can be written down if deals disappoint."))
        }
        if let pre = c.pretaxIncome, pre > 0, let tax = c.incomeTax {
            let rate = tax / pre * 100
            flags.append(.init(name: "Effective tax rate", value: String(format: "%.0f%%", rate), status: rate < 8 ? .watch : .ok,
                               explanation: "Very low tax rates can flatter earnings and may not last."))
        }

        let score = p.flatMap { beneish(current: c, prior: $0) }
        if let score {
            flags.insert(.init(name: "Beneish M-score", value: String(format: "%.2f", score.m),
                               status: score.m > -1.78 ? .flag : (score.m > -2.22 ? .watch : .ok),
                               explanation: "Combines eight ratios that distinguished past earnings manipulators. Above −1.78 resembles them; it's a screen, not proof."),
                         at: 0)
        }
        return AccountingReport(beneish: score, flags: flags, trends: trends)
    }
}

import Foundation

/// Every screenable parameter. Analyst opinions (ratings, price targets, up/downgrades) are
/// deliberately *not* here: they live only in `AnalystSummary` and the company page.
public enum ParameterID: String, CaseIterable, Codable, Sendable, Identifiable {
    // Size & liquidity
    case marketCap, enterpriseValue, revenueTTM, avgDollarVolume, employees
    // Valuation
    case peTTM, forwardPE, peg, priceToSales, priceToBook, priceToTangibleBook, priceToFCF
    case evToEBITDA, evToSales, earningsYield, fcfYield, dividendYield, grahamDiscount
    case relativeValueGap
    // Growth: historical
    case revenueGrowthYoY, revenueGrowth3Y, revenueGrowth5Y
    case epsGrowthYoY, epsGrowth3Y, epsGrowth5Y
    case fcfGrowth5Y, bookValueGrowth5Y, dividendGrowth5Y
    // Growth: projected (consensus estimates: numbers, not opinions)
    case projectedRevenueGrowthNextFY, projectedEPSGrowthNextFY, longTermGrowthEstimate
    // Profitability
    case grossMargin, operatingMargin, pretaxMargin, netMargin, fcfMargin
    case roe, roa, roi, grossMargin5YAvg, roe5YAvg
    // Financial health
    case debtToEquity, longTermDebtToEquity, currentRatio, quickRatio, interestCoverage
    case altmanZ, piotroskiF
    // Efficiency
    case assetTurnover, inventoryTurnover, receivablesTurnover, revenuePerEmployee
    // Capital allocation & dividends
    case payoutRatio, shareCountChange1Y, rdToRevenue, sbcToRevenue, capexToRevenue
    // Price, momentum & risk
    case return13W, return26W, return52W, returnYTD, relativeToSP500
    case beta, volatility3M, pctFrom52WeekHigh, position52WeekRange
    // Ownership & positioning
    case institutionalOwnership, insiderOwnership, shortInterestPctFloat
    // Ownership signals (changes and activity)
    case institutionalOwnershipChange, insiderBuyers90D, insiderNetBuying12M, shortDaysToCover, shortInterestChange

    public var id: String { rawValue }
    public var definition: ParameterDefinition { ParameterRegistry.definition(for: self) }
}

public enum ParameterGroup: String, CaseIterable, Codable, Sendable, Identifiable {
    case size = "Size & liquidity"
    case valuation = "Valuation"
    case growthHistorical = "Growth (historical)"
    case growthProjected = "Growth (projected)"
    case profitability = "Profitability"
    case health = "Financial health"
    case efficiency = "Efficiency"
    case capitalAllocation = "Capital allocation"
    case momentum = "Price, momentum & risk"
    case ownership = "Ownership & positioning"

    public var id: String { rawValue }
}

public enum ParameterUnit: String, Codable, Sendable {
    case percent      // 12.5 means 12.5 %
    case multiple     // 18.2 means 18.2×
    case millions     // USD millions
    case ratio        // plain ratio, e.g. current ratio 1.4
    case score        // Altman Z, Piotroski F
    case number

    public func format(_ v: Double) -> String {
        switch self {
        case .percent: return String(format: "%.1f%%", v)
        case .multiple: return String(format: "%.1f×", v)
        case .millions:
            if abs(v) >= 1_000_000 { return String(format: "$%.2fT", v / 1_000_000) }
            if abs(v) >= 1_000 { return String(format: "$%.1fB", v / 1_000) }
            return String(format: "$%.0fM", v)
        case .ratio: return String(format: "%.2f", v)
        case .score: return String(format: "%.1f", v)
        case .number:
            if abs(v) >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
            if abs(v) >= 1_000 { return String(format: "%.0fK", v / 1_000) }
            return String(format: "%.0f", v)
        }
    }
}

/// Where a parameter's value comes from.
public enum ParameterSource: Sendable, Hashable {
    /// Read straight from Finnhub `/stock/metric?metric=all`. The first key that is present wins.
    case finnhub([String])
    /// Computed locally from other values (see `ParameterRegistry.derive`).
    case derived
    /// Computed from SEC XBRL financials: on the company page directly, and across the universe
    /// after an EDGAR deep sync.
    case edgar
    /// Only the SEC syncs compute these; company pages take them from the synced universe.
    public var isFromSync: Bool { self == .thirteenF || self == .form4 || self == .finra || self == .peers }

    /// Aggregated from every manager's 13F filing (SEC quarterly data set) by the ownership sync.
    case thirteenF
    /// Summed from insiders' Form 3/4/5 filings (SEC quarterly data sets) by the insider ownership sync.
    case form4
    /// FINRA's consolidated short interest (twice a month), via the short interest sync.
    case finra
    /// Computed against the companies in the synced universe (e.g. value vs fundamentals).
    case peers
    /// Needs a paid data plan (e.g. consensus estimates, short interest).
    case premium

    public var isScreenableNow: Bool {
        switch self {
        case .finnhub, .derived, .edgar, .thirteenF, .form4, .finra, .peers: return true
        case .premium: return false
        }
    }

    public var availabilityNote: String? {
        switch self {
        case .finnhub, .derived: return nil
        case .edgar: return "Calculated from SEC filings. Run \"EDGAR deep sync\" in Thesis Profiles to screen on it."
        case .thirteenF: return "Estimated from all managers' 13F filings. Run \"Institutional ownership (13F)\" in Thesis Profiles to screen on it."
        case .form4: return "Estimated from insiders' Form 3/4/5 filings over the last two years. Run \"Insider ownership (Form 4)\" in Thesis Profiles to screen on it."
        case .finra: return "From FINRA's twice-monthly short interest report. Run \"Short interest (FINRA)\" in Thesis Profiles to screen on it."
        case .peers: return "Computed against the companies in your synced universe; it updates when the universe does."
        case .premium: return "Needs a paid data plan (e.g. Finnhub premium or FMP). Not available on the free tier."
        }
    }
}

public struct ParameterDefinition: Identifiable, Sendable {
    public let id: ParameterID
    public let name: String
    public let group: ParameterGroup
    public let unit: ParameterUnit
    /// Slider bounds. A range touching a bound is treated as open-ended ("≥ max").
    public let bounds: ClosedRange<Double>
    /// Sensible starting range when the criterion is added.
    public let defaultRange: ClosedRange<Double>
    /// nil = neither direction is inherently better (e.g. beta).
    public let higherIsBetter: Bool?
    public let help: String
    public let source: ParameterSource
}

public enum ParameterRegistry {
    public static let all: [ParameterDefinition] = ParameterID.allCases.map(definition(for:))

    public static func grouped() -> [(ParameterGroup, [ParameterDefinition])] {
        ParameterGroup.allCases.map { g in (g, all.filter { $0.group == g }) }
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    public static func definition(for id: ParameterID) -> ParameterDefinition {
        func d(_ name: String, _ group: ParameterGroup, _ unit: ParameterUnit, _ bounds: ClosedRange<Double>,
               _ def: ClosedRange<Double>, _ hib: Bool?, _ help: String, _ source: ParameterSource) -> ParameterDefinition {
            ParameterDefinition(id: id, name: name, group: group, unit: unit, bounds: bounds, defaultRange: def,
                                higherIsBetter: hib, help: help, source: source)
        }
        switch id {
        // Size
        case .marketCap:
            return d("Market cap", .size, .millions, 0...3_000_000, 2_000...3_000_000, nil,
                     "Equity market value.", .finnhub(["marketCapitalization"]))
        case .enterpriseValue:
            return d("Enterprise value", .size, .millions, 0...3_000_000, 2_000...3_000_000, nil,
                     "Market cap + debt − cash.", .finnhub(["enterpriseValue"]))
        case .revenueTTM:
            return d("Revenue (TTM)", .size, .millions, 0...700_000, 500...700_000, nil,
                     "Trailing-twelve-month revenue. Derived from revenue per share × shares.", .derived)
        case .avgDollarVolume:
            return d("Avg daily $ volume", .size, .millions, 0...5_000, 10...5_000, true,
                     "3-month average daily traded value. Liquidity filter.", .derived)
        case .employees:
            return d("Employees", .size, .number, 0...2_500_000, 0...2_500_000, nil,
                     "Derived from revenue ÷ revenue per employee.", .derived)

        // Valuation
        case .peTTM:
            return d("P/E (TTM)", .valuation, .multiple, 0...100, 5...25, false,
                     "Price ÷ trailing EPS. Negative earnings are excluded.", .finnhub(["peTTM", "peExclExtraTTM", "peBasicExclExtraTTM"]))
        case .forwardPE:
            return d("Forward P/E", .valuation, .multiple, 0...100, 5...22, false,
                     "Price ÷ next-year consensus EPS.", .finnhub(["forwardPE"]))
        case .peg:
            return d("PEG", .valuation, .ratio, 0...5, 0...1.5, false,
                     "P/E ÷ 5-year EPS growth (historical PEG).", .derived)
        case .priceToSales:
            return d("P/S (TTM)", .valuation, .multiple, 0...40, 0...5, false,
                     "Market cap ÷ revenue.", .finnhub(["psTTM", "psAnnual"]))
        case .priceToBook:
            return d("P/B", .valuation, .multiple, 0...30, 0...3, false,
                     "Price ÷ book value per share.", .finnhub(["pbQuarterly", "pbAnnual", "pb"]))
        case .priceToTangibleBook:
            return d("P/Tangible book", .valuation, .multiple, 0...30, 0...3, false,
                     "Excludes goodwill & intangibles.", .finnhub(["ptbvQuarterly", "ptbvAnnual"]))
        case .priceToFCF:
            return d("P/FCF (TTM)", .valuation, .multiple, 0...100, 0...20, false,
                     "Price ÷ free cash flow per share.", .finnhub(["pfcfShareTTM", "pfcfShareAnnual"]))
        case .evToEBITDA:
            return d("EV/EBITDA", .valuation, .multiple, 0...60, 0...12, false,
                     "Capital-structure-neutral valuation.", .finnhub(["evEbitdaTTM", "ev/ebitdaTTM", "enterpriseValueEbitdaTTM"]))
        case .evToSales:
            return d("EV/Sales", .valuation, .multiple, 0...40, 0...5, false,
                     "Enterprise value ÷ revenue.", .finnhub(["evRevenueTTM", "ev/revenueTTM"]))
        case .earningsYield:
            return d("Earnings yield", .valuation, .percent, -20...30, 4...30, true,
                     "Inverse of P/E (EPS ÷ price).", .derived)
        case .fcfYield:
            return d("FCF yield", .valuation, .percent, -20...30, 4...30, true,
                     "Inverse of P/FCF.", .derived)
        case .dividendYield:
            return d("Dividend yield", .valuation, .percent, 0...15, 0...15, true,
                     "Indicated annual dividend ÷ price.", .finnhub(["currentDividendYieldTTM", "dividendYieldIndicatedAnnual"]))
        case .grahamDiscount:
            return d("Discount to Graham number", .valuation, .percent, -300...100, 0...100, true,
                     "(√(22.5 × EPS × BVPS) − price) ÷ Graham number. Positive = trades below it.", .derived)

        // Growth: historical
        case .revenueGrowthYoY:
            return d("Revenue growth (YoY)", .growthHistorical, .percent, -50...100, 5...100, true,
                     "Trailing-twelve-month revenue vs a year earlier.", .finnhub(["revenueGrowthTTMYoy"]))
        case .revenueGrowth3Y:
            return d("Revenue growth (3Y CAGR)", .growthHistorical, .percent, -30...80, 5...80, true,
                     "", .finnhub(["revenueGrowth3Y"]))
        case .revenueGrowth5Y:
            return d("Revenue growth (5Y CAGR)", .growthHistorical, .percent, -30...80, 5...80, true,
                     "", .finnhub(["revenueGrowth5Y"]))
        case .epsGrowthYoY:
            return d("EPS growth (YoY)", .growthHistorical, .percent, -100...200, 5...200, true,
                     "", .finnhub(["epsGrowthTTMYoy"]))
        case .epsGrowth3Y:
            return d("EPS growth (3Y CAGR)", .growthHistorical, .percent, -50...100, 5...100, true,
                     "", .finnhub(["epsGrowth3Y"]))
        case .epsGrowth5Y:
            return d("EPS growth (5Y CAGR)", .growthHistorical, .percent, -50...100, 5...100, true,
                     "", .finnhub(["epsGrowth5Y"]))
        case .fcfGrowth5Y:
            return d("FCF growth (5Y CAGR)", .growthHistorical, .percent, -50...100, 5...100, true,
                     "Free operating cash flow CAGR.", .finnhub(["focfCagr5Y"]))
        case .bookValueGrowth5Y:
            return d("Book value growth (5Y)", .growthHistorical, .percent, -30...60, 3...60, true,
                     "", .finnhub(["bookValueShareGrowth5Y"]))
        case .dividendGrowth5Y:
            return d("Dividend growth (5Y)", .growthHistorical, .percent, -30...50, 3...50, true,
                     "", .finnhub(["dividendGrowthRate5Y"]))

        // Growth: projected
        case .projectedRevenueGrowthNextFY:
            return d("Projected revenue growth (next FY)", .growthProjected, .percent, -30...100, 5...100, true,
                     "Consensus revenue estimate vs current FY.", .premium)
        case .projectedEPSGrowthNextFY:
            return d("Projected EPS growth (next FY)", .growthProjected, .percent, -50...150, 5...150, true,
                     "Consensus EPS estimate vs current FY.", .premium)
        case .longTermGrowthEstimate:
            return d("Long-term EPS growth estimate", .growthProjected, .percent, -20...60, 8...60, true,
                     "Consensus 3–5 year EPS growth.", .premium)

        // Profitability
        case .grossMargin:
            return d("Gross margin", .profitability, .percent, -20...100, 30...100, true,
                     "", .finnhub(["grossMarginTTM", "grossMarginAnnual"]))
        case .operatingMargin:
            return d("Operating margin", .profitability, .percent, -50...70, 10...70, true,
                     "", .finnhub(["operatingMarginTTM", "operatingMarginAnnual"]))
        case .pretaxMargin:
            return d("Pre-tax margin", .profitability, .percent, -50...70, 10...70, true,
                     "", .finnhub(["pretaxMarginTTM", "pretaxMarginAnnual"]))
        case .netMargin:
            return d("Net margin", .profitability, .percent, -50...60, 8...60, true,
                     "", .finnhub(["netProfitMarginTTM", "netProfitMarginAnnual"]))
        case .fcfMargin:
            return d("FCF margin", .profitability, .percent, -50...60, 8...60, true,
                     "Free cash flow ÷ revenue (derived as P/S ÷ P/FCF).", .derived)
        case .roe:
            return d("ROE", .profitability, .percent, -50...100, 12...100, true,
                     "Return on equity (TTM).", .finnhub(["roeTTM", "roeRfy"]))
        case .roa:
            return d("ROA", .profitability, .percent, -30...50, 5...50, true,
                     "Return on assets (TTM).", .finnhub(["roaTTM", "roaRfy"]))
        case .roi:
            return d("ROI (ROIC proxy)", .profitability, .percent, -50...80, 10...80, true,
                     "Return on investment (TTM), Finnhub's closest ROIC equivalent.", .finnhub(["roiTTM", "roiAnnual"]))
        case .grossMargin5YAvg:
            return d("Gross margin (5Y avg)", .profitability, .percent, -20...100, 30...100, true,
                     "Stability check vs TTM margin.", .finnhub(["grossMargin5Y"]))
        case .roe5YAvg:
            return d("ROE (5Y avg)", .profitability, .percent, -50...100, 12...100, true,
                     "", .finnhub(["roe5Y"]))

        // Health
        case .debtToEquity:
            return d("Debt/Equity", .health, .ratio, 0...5, 0...1, false,
                     "Total debt ÷ shareholders' equity.", .finnhub(["totalDebt/totalEquityQuarterly", "totalDebt/totalEquityAnnual"]))
        case .longTermDebtToEquity:
            return d("Long-term debt/Equity", .health, .ratio, 0...5, 0...1, false,
                     "", .finnhub(["longTermDebt/equityQuarterly", "longTermDebt/equityAnnual"]))
        case .currentRatio:
            return d("Current ratio", .health, .ratio, 0...6, 1.2...6, true,
                     "Current assets ÷ current liabilities.", .finnhub(["currentRatioQuarterly", "currentRatioAnnual"]))
        case .quickRatio:
            return d("Quick ratio", .health, .ratio, 0...6, 1...6, true,
                     "Excludes inventory.", .finnhub(["quickRatioQuarterly", "quickRatioAnnual"]))
        case .interestCoverage:
            return d("Interest coverage", .health, .multiple, -10...100, 5...100, true,
                     "EBIT ÷ interest expense.", .finnhub(["netInterestCoverageTTM", "netInterestCoverageAnnual"]))
        case .altmanZ:
            return d("Altman Z-score", .health, .score, -5...15, 3...15, true,
                     ">3 safe, 1.8–3 grey zone, <1.8 distress.", .edgar)
        case .piotroskiF:
            return d("Piotroski F-score", .health, .score, 0...9, 6...9, true,
                     "9-point fundamental strength score.", .edgar)

        // Efficiency
        case .assetTurnover:
            return d("Asset turnover", .efficiency, .ratio, 0...5, 0.5...5, true,
                     "Revenue ÷ total assets.", .finnhub(["assetTurnoverTTM", "assetTurnoverAnnual"]))
        case .inventoryTurnover:
            return d("Inventory turnover", .efficiency, .ratio, 0...50, 4...50, true,
                     "", .finnhub(["inventoryTurnoverTTM", "inventoryTurnoverAnnual"]))
        case .receivablesTurnover:
            return d("Receivables turnover", .efficiency, .ratio, 0...50, 4...50, true,
                     "", .finnhub(["receivablesTurnoverTTM", "receivablesTurnoverAnnual"]))
        case .revenuePerEmployee:
            return d("Revenue per employee", .efficiency, .number, 0...5_000_000, 200_000...5_000_000, true,
                     "USD.", .finnhub(["revenueEmployeeTTM", "revenueEmployeeAnnual"]))

        // Capital allocation
        case .payoutRatio:
            return d("Payout ratio", .capitalAllocation, .percent, 0...150, 0...60, nil,
                     "Dividends ÷ net income.", .finnhub(["payoutRatioTTM", "payoutRatioAnnual"]))
        case .shareCountChange1Y:
            return d("Share count change (1Y)", .capitalAllocation, .percent, -15...30, -15...1, false,
                     "Negative = net buybacks; positive = dilution.", .edgar)
        case .rdToRevenue:
            return d("R&D / revenue", .capitalAllocation, .percent, 0...60, 0...60, nil,
                     "", .edgar)
        case .sbcToRevenue:
            return d("Stock comp / revenue", .capitalAllocation, .percent, 0...40, 0...5, false,
                     "", .edgar)
        case .capexToRevenue:
            return d("Capex / revenue", .capitalAllocation, .percent, 0...60, 0...60, nil,
                     "", .edgar)

        // Momentum
        case .return13W:
            return d("Return (13W)", .momentum, .percent, -80...200, -80...200, nil, "", .finnhub(["13WeekPriceReturnDaily"]))
        case .return26W:
            return d("Return (26W)", .momentum, .percent, -80...300, -80...300, nil, "", .finnhub(["26WeekPriceReturnDaily"]))
        case .return52W:
            return d("Return (52W)", .momentum, .percent, -90...500, -90...500, nil, "", .finnhub(["52WeekPriceReturnDaily"]))
        case .returnYTD:
            return d("Return (YTD)", .momentum, .percent, -90...300, -90...300, nil, "", .finnhub(["yearToDatePriceReturnDaily"]))
        case .relativeToSP500:
            return d("Relative to S&P 500 (52W)", .momentum, .percent, -100...300, 0...300, nil,
                     "52-week price return minus the S&P 500's.", .finnhub(["priceRelativeToS&P50052Week"]))
        case .beta:
            return d("Beta", .momentum, .ratio, -1...4, 0...1.5, nil, "Sensitivity to the market.", .finnhub(["beta"]))
        case .volatility3M:
            return d("Volatility (3M, daily σ)", .momentum, .percent, 0...10, 0...3, false,
                     "Standard deviation of daily returns.", .finnhub(["3MonthADReturnStd"]))
        case .pctFrom52WeekHigh:
            return d("% below 52-week high", .momentum, .percent, 0...100, 0...100, nil,
                     "0 = at the high.", .derived)
        case .position52WeekRange:
            return d("Position in 52-week range", .momentum, .percent, 0...100, 0...100, nil,
                     "0 = at the low, 100 = at the high.", .derived)

        // Ownership
        case .institutionalOwnership:
            return d("Institutional ownership", .ownership, .percent, 0...100, 0...100, nil,
                     "Share of the company held by institutions filing 13F reports, as of the last quarter-end.", .thirteenF)
        case .insiderOwnership:
            return d("Insider ownership", .ownership, .percent, 0...100, 5...100, true,
                     "Share held by officers, directors and 10% owners, from their latest Form 3/4/5 holdings. An estimate: rare filers can be missed.", .form4)
        case .relativeValueGap:
            return d("Value vs fundamentals (sector, %)", .valuation, .percent, -60...60, -60...0, false,
                     "EV/Sales against what revenue growth and operating margin predict among sector peers. Negative = cheaper than peers with similar fundamentals.", .peers)
        case .institutionalOwnershipChange:
            return d("Institutional ownership change (QoQ, pp)", .ownership, .percent, -20...20, 0...20, nil,
                     "Change in institutional ownership since the previous quarter's 13F filings, in percentage points.", .thirteenF)
        case .insiderBuyers90D:
            return d("Insiders buying (90 days)", .ownership, .number, 0...10, 2...10, true,
                     "Officers, directors and 10% owners who bought shares on the open market in the last 90 days. Three or more is a cluster buy.", .form4)
        case .insiderNetBuying12M:
            return d("Insider net buying (12M, % of market cap)", .ownership, .percent, -2...2, 0...2, true,
                     "Open-market purchases minus discretionary sales by insiders over 12 months, as % of market cap. Sales under 10b5-1 trading plans aren't counted.", .form4)
        case .shortDaysToCover:
            return d("Days to cover", .ownership, .ratio, 0...20, 0...5, nil,
                     "Shares sold short divided by average daily volume (FINRA).", .finra)
        case .shortInterestChange:
            return d("Short interest change (since last report)", .ownership, .percent, -50...100, -50...0, nil,
                     "Change in shares sold short since FINRA's previous report.", .finra)
        case .shortInterestPctFloat:
            return d("Short interest % float", .ownership, .percent, 0...60, 0...10, nil,
                     "Shares sold short (FINRA, last settlement date) as % of float, estimated as shares outstanding minus insider holdings.", .finra)
        }
    }

    // MARK: - Normalisation from raw provider data

    /// Turns a raw Finnhub `metric` dictionary (+ optional quote price) into screener values.
    public static func normalize(finnhubMetrics raw: [String: Double], price: Double?) -> [String: Double] {
        var out: [String: Double] = [:]
        for def in all {
            if case .finnhub(let keys) = def.source {
                if let v = keys.lazy.compactMap({ raw[$0] }).first, v.isFinite {
                    out[def.id.rawValue] = v
                }
            }
        }
        // Negative P/E is meaningless for screening.
        if let pe = out[ParameterID.peTTM.rawValue], pe <= 0 { out[ParameterID.peTTM.rawValue] = nil }
        derive(into: &out, raw: raw, price: price)
        return out
    }

    static func derive(into out: inout [String: Double], raw: [String: Double], price: Double?) {
        func v(_ id: ParameterID) -> Double? { out[id.rawValue] }
        func set(_ id: ParameterID, _ value: Double?) {
            if let value, value.isFinite { out[id.rawValue] = value }
        }

        // Yields
        if let pe = raw["peTTM"] ?? raw["peExclExtraTTM"], pe != 0 { set(.earningsYield, 100 / pe) }
        if let pfcf = v(.priceToFCF), pfcf != 0 { set(.fcfYield, 100 / pfcf) }
        // PEG
        if let pe = v(.peTTM), let g = v(.epsGrowth5Y), g > 0 { set(.peg, pe / g) }
        // FCF margin = (MC/Rev) / (MC/FCF)
        if let ps = v(.priceToSales), let pfcf = v(.priceToFCF), pfcf != 0 { set(.fcfMargin, ps / pfcf * 100) }
        // Revenue TTM & employees
        if let mc = v(.marketCap), let ps = v(.priceToSales), ps > 0 {
            let rev = mc / ps
            set(.revenueTTM, rev)
            if let rpe = v(.revenuePerEmployee), rpe > 0 { set(.employees, rev * 1_000_000 / rpe) }
        }
        // 52-week position
        if let p = price, let hi = raw["52WeekHigh"], let lo = raw["52WeekLow"], hi > 0 {
            set(.pctFrom52WeekHigh, max(0, (hi - p) / hi * 100))
            if hi > lo { set(.position52WeekRange, min(100, max(0, (p - lo) / (hi - lo) * 100))) }
        }
        // Liquidity (3-month avg volume is reported in millions of shares)
        if let p = price, let vol = raw["3MonthAverageTradingVolume"] { set(.avgDollarVolume, vol * p) }
        // Graham number
        if let p = price, let eps = raw["epsTTM"] ?? raw["epsExclExtraItemsTTM"],
           let bvps = raw["bookValuePerShareQuarterly"] ?? raw["bookValuePerShareAnnual"], eps > 0, bvps > 0 {
            let graham = (22.5 * eps * bvps).squareRoot()
            set(.grahamDiscount, (graham - p) / graham * 100)
        }
    }
}

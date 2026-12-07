import Foundation

/// Two-stage free-cash-flow DCF with a Gordon-growth terminal value, plus reverse DCF
/// ("what growth is the price implying?") and sensitivity grids. Percent inputs are in percent (8 = 8 %).
public struct DCFInputs: Codable, Hashable, Sendable {
    /// Starting free cash flow, USD (trailing or normalised).
    public var baseFCF: Double
    public var growthStage1: Double      // years 1–5, %
    public var growthStage2: Double      // years 6–10, % (fades linearly from stage 1 if `fade`)
    public var fade: Bool
    public var terminalGrowth: Double    // %
    public var discountRate: Double      // %
    /// Cash minus debt, USD (negative for net debt).
    public var netCash: Double
    public var sharesOutstanding: Double
    public var years: Int

    public init(baseFCF: Double, growthStage1: Double, growthStage2: Double, fade: Bool = true, terminalGrowth: Double = 2.5,
                discountRate: Double = 9, netCash: Double = 0, sharesOutstanding: Double, years: Int = 10) {
        self.baseFCF = baseFCF
        self.growthStage1 = growthStage1
        self.growthStage2 = growthStage2
        self.fade = fade
        self.terminalGrowth = terminalGrowth
        self.discountRate = discountRate
        self.netCash = netCash
        self.sharesOutstanding = sharesOutstanding
        self.years = years
    }
}

public struct DCFYear: Hashable, Sendable, Identifiable {
    public var id: Int { year }
    public let year: Int
    public let growth: Double     // %
    public let fcf: Double
    public let discountFactor: Double
    public let presentValue: Double
}

public struct DCFResult: Hashable, Sendable {
    public let years: [DCFYear]
    public let terminalValue: Double
    public let terminalPresentValue: Double
    public let enterpriseValue: Double
    public let equityValue: Double
    public let valuePerShare: Double
    /// Share of enterprise value that comes from the terminal value (0–1).
    public var terminalShare: Double { enterpriseValue > 0 ? terminalPresentValue / enterpriseValue : 0 }

    public func upside(price: Double) -> Double? { price > 0 ? (valuePerShare / price - 1) * 100 : nil }
}

public enum DCFError: LocalizedError, Equatable {
    case discountBelowTerminal
    case noShares
    public var errorDescription: String? {
        switch self {
        case .discountBelowTerminal: return "The discount rate must be higher than terminal growth."
        case .noShares: return "Shares outstanding is missing."
        }
    }
}

public enum DCF {
    public static func growthPath(_ i: DCFInputs) -> [Double] {
        (1...max(1, i.years)).map { y in
            let half = max(1, i.years / 2)
            if y <= half { return i.growthStage1 }
            guard i.fade else { return i.growthStage2 }
            // Linear fade from stage 1 to stage 2 across the second half, landing on stage 2 in the final year.
            let span = Double(max(1, i.years - half))
            let t = Double(y - half) / span
            return i.growthStage1 + (i.growthStage2 - i.growthStage1) * t
        }
    }

    public static func run(_ i: DCFInputs) throws -> DCFResult {
        guard i.discountRate > i.terminalGrowth else { throw DCFError.discountBelowTerminal }
        guard i.sharesOutstanding > 0 else { throw DCFError.noShares }
        let r = i.discountRate / 100
        var fcf = i.baseFCF
        var rows: [DCFYear] = []
        for (idx, g) in growthPath(i).enumerated() {
            fcf *= 1 + g / 100
            let df = 1 / pow(1 + r, Double(idx + 1))
            rows.append(DCFYear(year: idx + 1, growth: g, fcf: fcf, discountFactor: df, presentValue: fcf * df))
        }
        let gT = i.terminalGrowth / 100
        let tv = (rows.last?.fcf ?? i.baseFCF) * (1 + gT) / (r - gT)
        let tvPV = tv * (rows.last?.discountFactor ?? 1)
        let ev = rows.reduce(0) { $0 + $1.presentValue } + tvPV
        let equity = ev + i.netCash
        return DCFResult(years: rows, terminalValue: tv, terminalPresentValue: tvPV, enterpriseValue: ev,
                         equityValue: equity, valuePerShare: equity / i.sharesOutstanding)
    }

    /// Stage-1 growth (with stage 2 fading to `growthStage2`) that makes value per share equal `price`.
    /// Returns nil if no growth in −50 %…+100 % does it.
    public static func impliedStage1Growth(_ i: DCFInputs, price: Double) -> Double? {
        func value(_ g: Double) -> Double? {
            var x = i
            x.growthStage1 = g
            return try? run(x).valuePerShare
        }
        var lo = -50.0, hi = 100.0
        guard let vLo = value(lo), let vHi = value(hi) else { return nil }
        // Value rises with growth when FCF is positive, falls when negative.
        let increasing = vHi >= vLo
        guard (min(vLo, vHi)...max(vLo, vHi)).contains(price) else { return nil }
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            guard let v = value(mid) else { return nil }
            if (v < price) == increasing { lo = mid } else { hi = mid }
            if hi - lo < 1e-6 { break }
        }
        return (lo + hi) / 2
    }

    /// Discount rate that makes value per share equal `price` (the return the price implies).
    public static func impliedDiscountRate(_ i: DCFInputs, price: Double) -> Double? {
        var lo = i.terminalGrowth + 0.05, hi = 40.0
        func value(_ r: Double) -> Double? {
            var x = i
            x.discountRate = r
            return try? run(x).valuePerShare
        }
        guard let vLo = value(lo), let vHi = value(hi), vHi <= price, price <= vLo else { return nil }
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            guard let v = value(mid) else { return nil }
            if v > price { lo = mid } else { hi = mid }
            if hi - lo < 1e-6 { break }
        }
        return (lo + hi) / 2
    }

    /// Value per share across discount rates (rows) × terminal growth rates (columns).
    public static func sensitivity(_ i: DCFInputs, discountRates: [Double], terminalGrowths: [Double]) -> [[Double?]] {
        discountRates.map { r in
            terminalGrowths.map { g in
                var x = i
                x.discountRate = r
                x.terminalGrowth = g
                return try? run(x).valuePerShare
            }
        }
    }

    /// CAPM cost of equity: risk-free + beta × equity risk premium (all %).
    public static func costOfEquity(riskFree: Double, beta: Double, equityRiskPremium: Double = 5) -> Double {
        riskFree + beta * equityRiskPremium
    }

    /// Starting inputs from SEC annual data (latest year with cash-flow data).
    public static func defaults(financials: [AnnualFinancials], marketCapUSD: Double?, price: Double?,
                                metrics: [String: Double], riskFree: Double?) -> DCFInputs? {
        let withFCF = financials.filter { $0.freeCashFlow != nil }
        guard let latest = withFCF.last, let fcf = latest.freeCashFlow else { return nil }
        // Normalise: average of the last three years' FCF if all positive, to soften one-off years.
        let recent = withFCF.suffix(3).compactMap(\.freeCashFlow)
        let base = recent.count == 3 && recent.allSatisfy({ $0 > 0 }) ? recent.reduce(0, +) / 3 : fcf
        var shares = latest.sharesOutstanding ?? 0
        if shares <= 0, let mc = marketCapUSD, let p = price, p > 0 { shares = mc / p }
        let netCash = (latest.cash ?? 0) - (latest.longTermDebt ?? 0)
        // Historical revenue growth, capped to something a decade can plausibly sustain.
        let g5 = metrics[ParameterID.revenueGrowth5Y.rawValue] ?? metrics[ParameterID.revenueGrowth3Y.rawValue] ?? 5
        let g1 = min(25, max(-5, g5))
        let beta = metrics[ParameterID.beta.rawValue] ?? 1
        let rf = riskFree ?? 4.2
        let r = min(14, max(6.5, costOfEquity(riskFree: rf, beta: min(2.5, max(0.5, beta)))))
        return DCFInputs(baseFCF: base, growthStage1: (g1 * 2).rounded() / 2, growthStage2: 3, fade: true,
                         terminalGrowth: 2.5, discountRate: (r * 2).rounded() / 2, netCash: netCash, sharesOutstanding: shares)
    }
}

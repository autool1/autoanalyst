import Foundation

/// Classic, transparent recession / inflation indicators computed from FRED history.
public struct MacroIndicator: Hashable, Sendable, Identifiable {
    public enum Status: String, Sendable { case ok = "OK", watch = "Watch", warning = "Warning" }
    public var id: String { name }
    public let name: String
    public let value: String
    public let status: Status
    public let explanation: String
}

public struct MacroRegime: Hashable, Sendable {
    public let growth: String       // "Expansion" | "Late cycle" | "Slowdown" | "Contraction risk"
    public let inflation: String    // "Disinflation" | "Sticky" | "Re-accelerating" | "Near target"
    public let indicators: [MacroIndicator]
    public let summary: String
}

public struct YieldCurvePoint: Hashable, Sendable, Identifiable {
    public var id: String { label }
    public let label: String
    public let years: Double
    public let today: Double
    public let yearAgo: Double?

    public init(label: String, years: Double, today: Double, yearAgo: Double?) {
        self.label = label; self.years = years; self.today = today; self.yearAgo = yearAgo
    }
}

public enum MacroAnalyzer {
    public static let curveSeries: [(id: String, label: String, years: Double)] = [
        ("DGS1MO", "1M", 1.0 / 12), ("DGS3MO", "3M", 0.25), ("DGS6MO", "6M", 0.5), ("DGS1", "1Y", 1), ("DGS2", "2Y", 2),
        ("DGS5", "5Y", 5), ("DGS10", "10Y", 10), ("DGS30", "30Y", 30),
    ]

    /// Value on or just before a date.
    static func value(_ obs: [MacroObservation], onOrBefore date: String) -> Double? {
        obs.last { $0.date <= date }?.value
    }

    /// Sahm rule: 3-month average unemployment minus the lowest 3-month average of the prior 12 months.
    public static func sahm(_ unrate: [MacroObservation]) -> Double? {
        let v = unrate.map(\.value)
        guard v.count >= 15 else { return nil }
        func avg3(_ end: Int) -> Double { (v[end] + v[end - 1] + v[end - 2]) / 3 }
        let current = avg3(v.count - 1)
        let priorLows = (v.count - 13..<v.count - 1).map(avg3)
        return current - (priorLows.min() ?? current)
    }

    public static func analyze(history h: [String: [MacroObservation]]) -> MacroRegime {
        var indicators: [MacroIndicator] = []
        var warnings = 0, watches = 0

        func add(_ name: String, _ value: String, _ status: MacroIndicator.Status, _ text: String) {
            indicators.append(.init(name: name, value: value, status: status, explanation: text))
            if status == .warning { warnings += 1 } else if status == .watch { watches += 1 }
        }

        if let curve = h["T10Y2Y"], let last = curve.last?.value {
            let invertedDays = curve.suffix(260).filter { $0.value < 0 }.count
            let status: MacroIndicator.Status = last < 0 ? .warning : (invertedDays > 60 ? .watch : .ok)
            add("2s10s curve", String(format: "%+.2f pp", last), status,
                last < 0 ? "Inverted: historically a recession precursor (with long, variable lags)."
                    : invertedDays > 60 ? "Recently un-inverted. Recessions have often started after the curve re-steepens." : "Positively sloped.")
        }
        if let curve = h["T10Y3M"], let last = curve.last?.value {
            add("3m10y curve", String(format: "%+.2f pp", last), last < 0 ? .warning : .ok,
                "The New York Fed's preferred recession signal. " + (last < 0 ? "Inverted." : "Not inverted."))
        }
        if let un = h["UNRATE"], let s = sahm(un) {
            add("Sahm rule", String(format: "%.2f pp", s), s >= 0.5 ? .warning : (s >= 0.3 ? .watch : .ok),
                "Rise in the 3-month average unemployment rate vs its 12-month low. ≥0.5 has marked the start of past recessions.")
        }
        if let hy = h["BAMLH0A0HYM2"], let last = hy.last?.value {
            let yearAgo = hy.dropLast(250).last?.value
            let widening = yearAgo.map { last - $0 } ?? 0
            add("High-yield spread", String(format: "%.2f pp", last), last > 6 || widening > 1.5 ? .warning : (last > 4.5 || widening > 0.75 ? .watch : .ok),
                "Credit markets' read on default risk. " + (yearAgo.map { String(format: "%+.2f pp over a year.", last - $0) } ?? ""))
        }
        if let gdp = h["A191RL1Q225SBEA"], let last = gdp.last?.value {
            add("Real GDP growth", String(format: "%.1f%% (annualised)", last), last < 0 ? .warning : (last < 1 ? .watch : .ok),
                "Latest quarter, seasonally adjusted annual rate.")
        }
        if let claims = h["ICSA"], claims.count > 60 {
            let recent = claims.suffix(4).map(\.value).reduce(0, +) / 4
            let low = claims.suffix(52).map(\.value).min() ?? recent
            let rise = (recent / low - 1) * 100
            add("Jobless claims", String(format: "%.0fk (4-wk avg)", recent / 1_000), rise > 30 ? .warning : (rise > 15 ? .watch : .ok),
                String(format: "%.0f%% above the 52-week low.", rise))
        }
        if let vix = h["VIXCLS"]?.last?.value {
            add("VIX", String(format: "%.1f", vix), vix > 30 ? .warning : (vix > 22 ? .watch : .ok), "Expected S&P 500 volatility.")
        }

        // Inflation regime from CPI YoY (already transformed by the caller).
        var inflation = "Unknown"
        if let cpi = h["CPI_YOY"], let last = cpi.last?.value {
            let sixMonthsAgo = cpi.dropLast(6).last?.value ?? last
            switch (last, last - sixMonthsAgo) {
            case (..<2.5, _): inflation = "Near target"
            case (_, 0.3...): inflation = "Re-accelerating"
            case (_, ...(-0.3)): inflation = "Disinflation"
            default: inflation = "Sticky"
            }
            add("CPI inflation", String(format: "%.1f%% YoY", last), last > 4 ? .warning : (last > 3 ? .watch : .ok),
                String(format: "%+.1f pp vs six months ago.", last - sixMonthsAgo))
        }

        let growth: String
        switch (warnings, watches) {
        case (3..., _): growth = "Contraction risk"
        case (2, _), (1, 2...): growth = "Slowdown"
        case (1, _), (0, 2...): growth = "Late cycle"
        default: growth = "Expansion"
        }
        let summary = "\(growth) with \(inflation.lowercased()) inflation: \(warnings) warning\(warnings == 1 ? "" : "s") and \(watches) indicator\(watches == 1 ? "" : "s") to watch."
        return MacroRegime(growth: growth, inflation: inflation, indicators: indicators, summary: summary)
    }

    public static let narrativePrompt = """
    You explain the current US macro backdrop for a personal research app in plain English. Use only the \
    indicator readings provided. Cover: where we are in the cycle and why; what's driving inflation and rates; \
    which kinds of businesses tend to do relatively better or worse in this kind of backdrop and why (sectors \
    and business traits, not specific stock picks); and the 3 data releases that would most change the picture. \
    Research and education only. Markdown, under 350 words.
    """
}

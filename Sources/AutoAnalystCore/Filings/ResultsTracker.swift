import Foundation

/// Quarter-by-quarter results built from two filings' XBRL histories: the latest 10-Q (3-month periods)
/// and the latest 10-K (annual periods, from which the missing fourth quarters are derived).
public struct QuarterRow: Hashable, Sendable, Identifiable {
    public var id: String { periodEnd }
    public let periodEnd: String
    public var revenue: Double?
    public var grossProfit: Double?
    public var operatingIncome: Double?
    public var netIncome: Double?
    public var eps: Double?
    /// True when Q4 was derived as the annual figure minus the first three quarters.
    public var derived: Bool

    public var grossMargin: Double? { ratio(grossProfit) }
    public var operatingMargin: Double? { ratio(operatingIncome) }
    public var netMargin: Double? { ratio(netIncome) }
    func ratio(_ x: Double?) -> Double? {
        guard let x, let r = revenue, r != 0 else { return nil }
        return x / r * 100
    }

    public var label: String {
        guard let d = DateFormats.ymd.date(from: periodEnd) else { return periodEnd }
        let cal = Calendar(identifier: .gregorian)
        let q = (cal.component(.month, from: d) - 1) / 3 + 1
        return "Q\(q) \(cal.component(.year, from: d))"
    }
}

public struct QuarterComparison: Hashable, Sendable {
    public let row: QuarterRow
    public let previous: QuarterRow?
    public let yearAgo: QuarterRow?

    public var revenueYoY: Double? { growth(row.revenue, yearAgo?.revenue) }
    public var revenueQoQ: Double? { growth(row.revenue, previous?.revenue) }
    public var epsYoY: Double? { growth(row.eps, yearAgo?.eps) }
    public var operatingMarginChangeYoY: Double? {
        guard let a = row.operatingMargin, let b = yearAgo?.operatingMargin else { return nil }
        return a - b
    }

    func growth(_ a: Double?, _ b: Double?) -> Double? {
        guard let a, let b, b != 0 else { return nil }
        return (a / b - 1) * 100 * (b < 0 ? -1 : 1)
    }
}

public enum ResultsTracker {
    static let keys = ["revenue", "grossProfit", "operatingIncome", "netIncome", "eps"]

    public static func quarters(quarterly: FilingNumbers?, annual: FilingNumbers?) -> [QuarterRow] {
        var rows: [String: QuarterRow] = [:]
        func set(_ end: String, _ key: String, _ v: Double, derived: Bool) {
            var r = rows[end] ?? QuarterRow(periodEnd: end, derived: derived)
            switch key {
            case "revenue": r.revenue = v
            case "grossProfit": r.grossProfit = v
            case "operatingIncome": r.operatingIncome = v
            case "netIncome": r.netIncome = v
            case "eps": r.eps = v
            default: break
            }
            r.derived = r.derived || derived
            rows[end] = r
        }
        var quarterlyPoints: [String: [FactPoint]] = [:]
        if let q = quarterly, q.periodLabel == "3 months" {
            for key in keys {
                guard let item = q.item(key) else { continue }
                quarterlyPoints[key] = item.history
                for p in item.history { set(p.end, key, p.value, derived: false) }
            }
        }
        // Derive Q4 = annual − the three quarters that end within the fiscal year.
        if let a = annual {
            for key in keys {
                guard let item = a.item(key), let qs = quarterlyPoints[key] else { continue }
                for fy in item.history {
                    // Skip when a reported 3-month Q4 figure already exists.
                    guard let fyEnd = fy.endDate, rows[fy.end].flatMap({ value($0, key) }) == nil else { continue }
                    let inYear = qs.filter { p in
                        guard let d = p.endDate else { return false }
                        let days = fyEnd.timeIntervalSince(d) / 86_400
                        return days > 20 && days < 300
                    }
                    guard inYear.count == 3 else { continue }
                    set(fy.end, key, fy.value - inYear.reduce(0) { $0 + $1.value }, derived: true)
                }
            }
        }
        return rows.values.sorted { $0.periodEnd > $1.periodEnd }
    }

    static func value(_ r: QuarterRow, _ key: String) -> Double? {
        switch key {
        case "revenue": return r.revenue
        case "grossProfit": return r.grossProfit
        case "operatingIncome": return r.operatingIncome
        case "netIncome": return r.netIncome
        case "eps": return r.eps
        default: return nil
        }
    }

    public static func comparisons(_ rows: [QuarterRow]) -> [QuarterComparison] {
        let sorted = rows.sorted { $0.periodEnd > $1.periodEnd }
        return sorted.enumerated().map { i, r in
            let previous = i + 1 < sorted.count ? sorted[i + 1] : nil
            let yearAgo = sorted.first { other in
                guard let a = DateFormats.ymd.date(from: r.periodEnd), let b = DateFormats.ymd.date(from: other.periodEnd) else { return false }
                return abs(a.timeIntervalSince(b) / 86_400 - 365) < 20
            }
            return QuarterComparison(row: r, previous: previous, yearAgo: yearAgo)
        }
    }

    public static let systemPrompt = """
    You explain what changed in a company's latest quarter for a personal research app. Use the quarterly \
    table (Q4s marked derived = annual minus three quarters) and the MD&A excerpt. Cover: the headline change \
    vs a year ago and vs last quarter; what management says drove it; margin direction and why; anything \
    unusual (one-offs, restatements, segment shifts, guidance language changes); and what to watch next \
    quarter. Separate the filing's own explanations from your inferences. No buy/sell advice. Markdown, \
    under 350 words.
    """

    public static func prompt(company: String, comparisons: [QuarterComparison], mdna: String?) -> String {
        var s = "# \(company): quarterly results (USD; margins in %)\nquarter | revenue | gross m. | op. m. | net income | EPS | rev YoY | rev QoQ\n"
        for c in comparisons.prefix(9) {
            let r = c.row
            func m(_ v: Double?) -> String { v.map { FilingFormat.compact($0, unit: "USD") } ?? "–" }
            func p(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "–" }
            s += "\(r.label)\(r.derived ? " (derived)" : "") | \(m(r.revenue)) | \(p(r.grossMargin)) | \(p(r.operatingMargin)) | \(m(r.netIncome)) | "
            s += "\(r.eps.map { String(format: "%.2f", $0) } ?? "–") | \(p(c.revenueYoY)) | \(p(c.revenueQoQ))\n"
        }
        if let mdna, !mdna.isEmpty { s += "\n# MD&A excerpt (latest filing)\n" + String(mdna.prefix(30_000)) + "\n" }
        s += "\nExplain what changed."
        return s
    }
}

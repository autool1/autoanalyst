import Foundation

public struct CalendarEvent: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case earnings, macro }
    public var id: String { "\(kind.rawValue)|\(date)|\(ticker ?? title)" }
    public let kind: Kind
    /// yyyy-mm-dd
    public let date: String
    public let ticker: String?
    public let title: String
    /// e.g. "Before open", "After close", or the release's full name.
    public let detail: String
    /// Analyst consensus EPS (shown only as information, never used for screening).
    public let epsEstimate: Double?
    public let epsActual: Double?

    public init(kind: Kind, date: String, ticker: String?, title: String, detail: String, epsEstimate: Double? = nil, epsActual: Double? = nil) {
        self.kind = kind
        self.date = date
        self.ticker = ticker
        self.title = title
        self.detail = detail
        self.epsEstimate = epsEstimate
        self.epsActual = epsActual
    }

    public var day: Date? { DateFormats.ymd.date(from: date) }
}

public protocol EarningsCalendarProvider: Sendable {
    func earningsCalendar(from: Date, to: Date, ticker: String?) async throws -> [CalendarEvent]
}

public protocol MacroCalendarProvider: Sendable {
    func releaseCalendar(from: Date, to: Date) async throws -> [CalendarEvent]
}

public enum MacroReleases {
    /// FRED release names worth showing, with a short label. Matched case-insensitively by prefix/contains.
    public static let important: [(match: String, label: String)] = [
        ("consumer price index", "CPI inflation"),
        ("employment situation", "Jobs report (payrolls, unemployment)"),
        ("gross domestic product", "GDP"),
        ("personal income and outlays", "PCE inflation & spending"),
        ("producer price index", "PPI"),
        ("advance monthly sales for retail", "Retail sales"),
        ("job openings and labor turnover", "JOLTS job openings"),
        ("fomc", "FOMC (Fed decision / minutes)"),
        ("industrial production", "Industrial production"),
        ("surveys of consumers", "Consumer sentiment (UMich)"),
        ("new residential construction", "Housing starts"),
        ("unemployment insurance weekly claims", "Jobless claims"),
    ]

    public static func label(for releaseName: String) -> String? {
        let n = releaseName.lowercased()
        return important.first { n.contains($0.match) }?.label
    }
}

public enum EarningsBrief {
    public static let systemPrompt = """
    You prepare a short pre-earnings brief for a personal research app. Research and education only: no \
    buy/sell advice and no prediction of the stock's reaction. Using only the data provided, explain: what \
    the business is and what drives results right now; the 3–5 numbers or disclosures that will matter most \
    in this report and why (margins, guidance, segment trends, balance-sheet items); how the last few reports \
    went; and the questions worth listening for on the call. If the user's saved hypothesis is included, \
    note which items would confirm or challenge it. Markdown, under 450 words.
    """

    public static func prompt(context c: CompanyContext, event: CalendarEvent, surprises: [EarningsSurprise], hypothesis: SavedHypothesis?) -> String {
        var s = "# Upcoming report\n\(c.profile.name) (\(c.profile.ticker)) reports on \(event.date) (\(event.detail)).\n"
        s += "\n# Snapshot\nPrice \(String(format: "%.2f", c.price)); sector \(c.profile.sector ?? "?")\n"
        for d in ParameterRegistry.all where [.valuation, .growthHistorical, .profitability, .health].contains(d.group) {
            if let v = c.metrics[d.id.rawValue] { s += "- \(d.name): \(d.unit.format(v))\n" }
        }
        if !c.financials.isEmpty {
            s += "\n# Annual financials (USD millions)\nFY | revenue | op. income | net income | FCF\n"
            for y in c.financials {
                func m(_ v: Double?) -> String { v.map { String(format: "%.0f", $0 / 1e6) } ?? "–" }
                s += "\(y.fiscalYear) | \(m(y.revenue)) | \(m(y.operatingIncome)) | \(m(y.netIncome)) | \(m(y.freeCashFlow))\n"
            }
        }
        if !surprises.isEmpty {
            s += "\n# Recent reports (EPS actual vs consensus)\n"
            for e in surprises.prefix(6) {
                s += "- \(e.period): actual \(e.actual.map { String(format: "%.2f", $0) } ?? "–"), consensus \(e.estimate.map { String(format: "%.2f", $0) } ?? "–")"
                s += e.surprisePercent.map { String(format: " (%+.1f%%)", $0) } ?? ""
                s += "\n"
            }
        }
        if !c.headlines.isEmpty { s += "\n# Recent headlines\n" + c.headlines.map { "- \($0)" }.joined(separator: "\n") + "\n" }
        if let h = hypothesis {
            s += "\n# The user's saved hypothesis\n\(h.title)\n\(h.input.thesis)\n"
            if let p = h.projection { s += "Signposts: \(p.signposts.joined(separator: "; "))\nInvalidation signals: \(p.invalidationSignals.joined(separator: "; "))\n" }
        }
        s += "\nWrite the brief."
        return s
    }
}

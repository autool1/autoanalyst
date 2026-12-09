import Foundation

/// What one quarterly results press release (8-K item 2.02, exhibit 99) reports and guides, extracted by
/// Claude in a fixed vocabulary so releases can be lined up quarter after quarter.
public struct GuidanceReport: Codable, Hashable, Sendable {
    /// Standard metrics; "other" items are matched by their label.
    public static let metrics = ["revenue", "eps_gaap", "eps_adjusted", "gross_margin", "operating_margin", "operating_income",
                                 "ebitda", "free_cash_flow", "capex", "other"]
    public static let units = ["usd_millions", "usd_per_share", "percent", "other"]
    public static let changes = ["raised", "lowered", "maintained", "initiated", "withdrawn", "not_stated"]

    public struct Result: Codable, Hashable, Sendable {
        public let metric: String
        public let label: String
        /// "FY2026" or "FY2026-Q3", using the company's own fiscal calendar.
        public let period: String
        public let value: Double
        public let unit: String

        public init(metric: String, label: String, period: String, value: Double, unit: String) {
            self.metric = metric
            self.label = label
            self.period = period
            self.value = value
            self.unit = unit
        }
    }

    public struct Guide: Codable, Hashable, Sendable {
        public let metric: String
        public let label: String
        public let period: String
        /// Equal for a point estimate.
        public let low: Double
        public let high: Double
        public let unit: String
        /// What the company itself says it did with this guidance.
        public let statedChange: String
        public let quote: String

        public init(metric: String, label: String, period: String, low: Double, high: Double, unit: String, statedChange: String, quote: String) {
            self.metric = metric
            self.label = label
            self.period = period
            self.low = low
            self.high = high
            self.unit = unit
            self.statedChange = statedChange
            self.quote = quote
        }
        public var midpoint: Double { (low + high) / 2 }
    }

    public let periodReported: String
    public let summary: String
    public let results: [Result]
    public let guidance: [Guide]

    public init(periodReported: String, summary: String, results: [Result], guidance: [Guide]) {
        self.periodReported = periodReported
        self.summary = summary
        self.results = results
        self.guidance = guidance
    }

    public static var jsonSchema: [String: Any] {
        func object(_ props: [String: Any]) -> [String: Any] {
            ["type": "object", "additionalProperties": false, "properties": props, "required": Array(props.keys).sorted()]
        }
        let str: [String: Any] = ["type": "string"], num: [String: Any] = ["type": "number"]
        let metric: [String: Any] = ["type": "string", "enum": metrics], unit: [String: Any] = ["type": "string", "enum": units]
        return object([
            "periodReported": str,
            "summary": str,
            "results": ["type": "array", "items": object(["metric": metric, "label": str, "period": str, "value": num, "unit": unit])],
            "guidance": ["type": "array", "items": object(["metric": metric, "label": str, "period": str, "low": num, "high": num,
                                                            "unit": unit, "statedChange": ["type": "string", "enum": changes], "quote": str])],
        ])
    }

    public static let systemPrompt = """
    You read a company's quarterly results press release for a research app and record, in a fixed format, \
    what it reports and what it guides. Research and education only. Use only what the release says.
    - period: "FY2026" for a fiscal year, "FY2026-Q3" for a fiscal quarter, using the company's own fiscal \
    calendar as the release states it. periodReported is the quarter this release reports.
    - results: the headline figures for the quarter just reported (and the full year if this release closes it): \
    revenue, GAAP and adjusted EPS, margins, operating income, EBITDA, free cash flow, capex when given.
    - guidance: every quantified outlook for a future quarter or fiscal year. low and high are the range ends; \
    for a single figure use it for both. Convert money to USD millions (unit usd_millions), EPS to usd_per_share, \
    margins and growth rates to percent. Growth guidance ("revenue up 8–10%") goes in as metric "other" with a \
    label saying what grows. statedChange is what the release itself says (raised, lowered, maintained, \
    initiated, withdrawn), or not_stated. quote: a short verbatim phrase (under 25 words).
    - metric "other" needs a clear label (e.g. "Subscribers", "Same-store sales growth").
    - summary: one or two sentences on the quarter and the outlook. If there's no guidance, say so and leave it empty.
    """

    /// The press release (exhibit 99) text, or the filing itself when it has none.
    public static func prompt(company: String, filing: Filing, document: FilingDocument) -> String {
        let exhibits = document.sections.filter { $0.key.uppercased().hasPrefix("EX-99") }
        let parts = exhibits.isEmpty ? document.sections : exhibits
        var text = ""
        for s in parts where text.count < 80_000 {
            text += "<section title=\"\(s.title)\">\n\(s.text.prefix(80_000 - text.count))\n</section>\n"
        }
        return "Company: \(company)\nFiling: \(filing.form) filed \(DateFormats.ymd.string(from: filing.filedAt))"
            + (filing.items.map { " (items \($0))" } ?? "") + "\n\n" + text + "\nRecord the results and the guidance."
    }

    /// Whether a filing looks like a quarterly results release.
    public static func isResultsRelease(_ f: Filing) -> Bool {
        f.form.uppercased().hasPrefix("8-K") && (f.items ?? "").contains("2.02")
    }
}

/// A saved extraction (keyed by accession number in the store).
public struct SavedGuidance: Codable, Hashable, Sendable {
    public let ticker: String
    public let filedAt: Date
    public let report: GuidanceReport

    public init(ticker: String, filedAt: Date, report: GuidanceReport) {
        self.ticker = ticker
        self.filedAt = filedAt
        self.report = report
    }
}

/// Guidance lined up over time: how each guided figure was revised, and how results compared with it.
public struct GuidanceTrack: Hashable, Sendable {
    public struct Point: Hashable, Sendable {
        public let date: Date
        public let low: Double
        public let high: Double
        public var midpoint: Double { (low + high) / 2 }
    }

    public struct Revision: Hashable, Sendable, Identifiable {
        public var id: String { key }
        public let key: String
        public let label: String
        public let period: String
        public let unit: String
        public let points: [Point]
        /// Direction of the latest change of the midpoint, nil with a single point.
        public var lastChange: String? {
            guard points.count >= 2 else { return nil }
            return GuidanceTrack.direction(points[points.count - 2].midpoint, points[points.count - 1].midpoint)
        }
    }

    public struct Outcome: Hashable, Sendable, Identifiable {
        public var id: String { key }
        public let key: String
        public let label: String
        public let period: String
        public let unit: String
        public let low: Double
        public let high: Double
        public let actual: Double
        /// "above", "within" or "below" the company's own range.
        public let verdict: String
        public let reportedOn: Date
    }

    public let revisions: [Revision]
    public let outcomes: [Outcome]
    public let latestSummary: String?

    static func key(metric: String, label: String, period: String, unit: String) -> String {
        let what = metric == "other" ? "other:" + NameIndex.compact(label) : metric
        return what + "|" + period.uppercased().replacingOccurrences(of: " ", with: "") + "|" + unit
    }

    static func direction(_ from: Double, _ to: Double) -> String {
        let scale = max(abs(from), 1e-9)
        if (to - from) / scale > 0.005 { return "raised" }
        if (to - from) / scale < -0.005 { return "lowered" }
        return "maintained"
    }

    public static func build(_ saved: [SavedGuidance]) -> GuidanceTrack {
        let ordered = saved.sorted { $0.filedAt < $1.filedAt }
        var series: [String: (label: String, period: String, unit: String, points: [Point])] = [:]
        for s in ordered {
            for g in s.report.guidance {
                let k = key(metric: g.metric, label: g.label, period: g.period, unit: g.unit)
                var entry = series[k] ?? (g.label, g.period, g.unit, [])
                entry.points.append(Point(date: s.filedAt, low: min(g.low, g.high), high: max(g.low, g.high)))
                series[k] = entry
            }
        }
        let revisions = series.map { k, v in Revision(key: k, label: v.label, period: v.period, unit: v.unit, points: v.points) }
            .sorted { ($0.period, $0.label) > ($1.period, $1.label) }

        var outcomes: [Outcome] = []
        for s in ordered {
            for r in s.report.results {
                let k = key(metric: r.metric, label: r.label, period: r.period, unit: r.unit)
                // The latest guidance given before these results came out.
                guard let v = series[k], let g = v.points.last(where: { $0.date < s.filedAt }) else { continue }
                let tolerance = max(abs(g.high), abs(g.low), 1e-9) * 0.001
                let verdict = r.value > g.high + tolerance ? "above" : r.value < g.low - tolerance ? "below" : "within"
                outcomes.append(Outcome(key: k, label: r.label, period: r.period, unit: r.unit, low: g.low, high: g.high,
                                        actual: r.value, verdict: verdict, reportedOn: s.filedAt))
            }
        }
        return GuidanceTrack(revisions: revisions, outcomes: outcomes.sorted { $0.reportedOn > $1.reportedOn },
                             latestSummary: ordered.last?.report.summary)
    }

    public static func format(_ v: Double, unit: String) -> String {
        switch unit {
        case "usd_millions": return abs(v) >= 1_000 ? String(format: "$%.2fB", v / 1_000) : String(format: "$%.0fM", v)
        case "usd_per_share": return String(format: "$%.2f", v)
        case "percent": return String(format: "%.1f%%", v)
        default: return String(format: "%.2f", v)
        }
    }

    public static func range(_ low: Double, _ high: Double, unit: String) -> String {
        low == high ? format(low, unit: unit) : format(low, unit: unit) + "–" + format(high, unit: unit)
    }

    /// Plain-text summary for Claude's thesis reviews.
    public var promptText: String {
        var s = ""
        if let latest = latestSummary, !latest.isEmpty { s += "Latest results release: \(latest)\n" }
        for o in outcomes.prefix(8) {
            s += "- \(o.label) \(o.period): \(GuidanceTrack.format(o.actual, unit: o.unit)) vs guidance \(GuidanceTrack.range(o.low, o.high, unit: o.unit)) → \(o.verdict)\n"
        }
        for r in revisions.prefix(8) where r.points.count >= 2 {
            let path = r.points.map { GuidanceTrack.range($0.low, $0.high, unit: r.unit) }.joined(separator: " → ")
            s += "- Guidance for \(r.label) \(r.period): \(path) (\(r.lastChange ?? ""))\n"
        }
        return s
    }
}

public extension FilingAnalyst {
    /// Extracts one results release's figures and guidance (one Claude call with structured output).
    func guidance(company: String, filing: Filing, document: FilingDocument) async throws -> GuidanceReport {
        var final: AnthropicClient.ClaudeResponse?
        for try await event in client.stream(system: GuidanceReport.systemPrompt,
                                             messages: [.init(role: "user", content: GuidanceReport.prompt(company: company, filing: filing, document: document))],
                                             schema: GuidanceReport.jsonSchema, maxTokens: 12_000) {
            if case .done(let r) = event { final = r }
        }
        guard let r = final else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
        return try ResearchAssistant.decode(GuidanceReport.self, from: r.text)
    }
}

public extension GuidanceTrack {
    /// The saved guidance history for one company, as text for Claude (nil when there's none).
    static func promptText(for ticker: String, store: JSONStore) async -> String? {
        let saved = await store.load([String: SavedGuidance].self, from: StoreFiles.guidance) ?? [:]
        let mine = saved.values.filter { $0.ticker == ticker }
        guard !mine.isEmpty else { return nil }
        let text = build(Array(mine)).promptText
        return text.isEmpty ? nil : text
    }
}

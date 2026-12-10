import Foundation

/// Where a number in the agent's answer came from. The agent numbers them [S1], [S2]… per answer.
public struct AgentSource: Hashable, Sendable, Identifiable {
    public var id: Int { number }
    public var number: Int
    public let label: String
    public let url: URL?

    public init(number: Int = 0, label: String, url: URL?) {
        self.number = number
        self.label = label
        self.url = url
    }
}

/// A chart Claude asked to show inside its answer (the `show_chart` tool).
public struct AgentChart: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case line, bar }

    public struct Point: Hashable, Sendable {
        public let label: String
        /// Set when every x value in the chart is a yyyy-mm-dd date.
        public let date: Date?
        public let value: Double
    }

    public struct Series: Hashable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let points: [Point]
    }

    public let id = UUID()
    public let title: String
    public let kind: Kind
    public let unit: String
    public let series: [Series]
    public var usesDates: Bool { series.allSatisfy { $0.points.allSatisfy { $0.date != nil } } }

    static let maxSeries = 6
    static let maxPoints = 400

    /// Validates `show_chart` input; throws a message Claude can act on.
    static func parse(_ input: ToolInput) throws -> AgentChart {
        let title = try input.string("title")
        let kind = Kind(rawValue: input.optionalString("kind") ?? "line") ?? .line
        let rawSeries = input.objects("series")
        guard !rawSeries.isEmpty else { throw ToolInput.Invalid(message: "'series' needs at least one series") }
        guard rawSeries.count <= maxSeries else { throw ToolInput.Invalid(message: "at most \(maxSeries) series") }
        var series: [Series] = []
        for (i, s) in rawSeries.enumerated() {
            let name = (s["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Series \(i + 1)"
            let points = (s["points"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            guard !points.isEmpty, points.count <= maxPoints else {
                throw ToolInput.Invalid(message: "series '\(name)' needs 1–\(maxPoints) points")
            }
            var parsed: [Point] = []
            for p in points {
                let label: String
                if let x = p["x"] as? String { label = x } else if let n = p["x"] as? NSNumber { label = n.stringValue } else {
                    throw ToolInput.Invalid(message: "every point needs an 'x' (a label or yyyy-mm-dd date)")
                }
                guard let y = (p["y"] as? NSNumber)?.doubleValue, y.isFinite else {
                    throw ToolInput.Invalid(message: "every point needs a numeric 'y' (series '\(name)', x '\(label)')")
                }
                parsed.append(Point(label: label, date: DateFormats.ymd.date(from: label), value: y))
            }
            series.append(Series(name: name, points: parsed))
        }
        return AgentChart(title: title, kind: kind, unit: input.optionalString("unit") ?? "", series: series)
    }
}

extension ResearchAgent {
    static let chartTool: [String: Any] = [
        "name": "show_chart",
        "description": "Show the user a chart inside your answer, when a trend or comparison is clearer as a picture (price or metric history, margins over years, a peer comparison). Use the numbers you got from other tools; don't invent data. One or two charts per answer at most.",
        "input_schema": [
            "type": "object",
            "properties": [
                "title": ["type": "string"],
                "kind": ["type": "string", "enum": ["line", "bar"]],
                "unit": ["type": "string", "description": "Unit of y, e.g. '%', 'USD', '×'"],
                "series": [
                    "type": "array",
                    "description": "Up to 6 series of up to 400 points. x is a category label or a yyyy-mm-dd date.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"],
                            "points": ["type": "array", "items": ["type": "object", "properties": ["x": ["type": "string"], "y": ["type": "number"]],
                                                                   "required": ["x", "y"]]],
                        ],
                        "required": ["name", "points"],
                    ],
                ],
            ],
            "required": ["title", "series"],
        ] as [String: Any],
    ]

    static func edgarCompany(_ ticker: String, type: String = "") -> URL? {
        URL(string: "https://www.sec.gov/cgi-bin/browse-edgar?action=getcompany&CIK=\(ticker)&type=\(type)&dateb=&owner=include&count=40")
    }

    /// Sources for a tool call, from its name and input (the filing and news tools look up their own links).
    func sources(for name: String, _ input: ToolInput) async -> [AgentSource] {
        let t = input.optionalString("ticker")?.uppercased()
        switch name {
        case "get_company_snapshot":
            guard let t else { return [] }
            return [AgentSource(label: "\(t): market data and metrics (\(env.market.name))", url: nil),
                    AgentSource(label: "\(t): annual financials from SEC filings", url: Self.edgarCompany(t, type: "10-K"))]
        case "screen_universe", "sector_stats", "list_sectors":
            return [AgentSource(label: "Your synced screening universe (\(env.universe.count) companies)", url: nil)]
        case "compare_companies":
            return [AgentSource(label: "Metrics for " + input.strings("tickers").map { $0.uppercased() }.joined(separator: ", ")
                                + " (synced universe / \(env.market.name))", url: nil)]
        case "get_price_history":
            return t.map { [AgentSource(label: "\($0): daily prices", url: nil)] } ?? []
        case "get_recent_news":
            guard let t, let items = try? await env.market.news(t, days: input.optionalInt("days", default: 14, range: 1...60)) else { return [] }
            return items.prefix(6).map { AgentSource(label: "\($0.source ?? "News"): \($0.headline)", url: $0.url) }
        case "get_insider_activity":
            return t.map { [AgentSource(label: "\($0): insider transactions (Form 4)", url: Self.edgarCompany($0, type: "4"))] } ?? []
        case "list_filings":
            return t.map { [AgentSource(label: "\($0): SEC filing list", url: Self.edgarCompany($0))] } ?? []
        case "read_filing":
            guard let t, let acc = input.optionalString("accession"),
                  let f = try? await env.filings.filings(t, limit: 1, matching: { $0.accessionNumber == acc }).first else { return [] }
            return [AgentSource(label: "\(t) \(f.form) filed \(DateFormats.ymd.string(from: f.filedAt))", url: f.documentURL ?? f.indexURL)]
        case "run_dcf":
            return t.map { [AgentSource(label: "\($0): DCF calculated by AutoAnalyst from SEC cash flows", url: Self.edgarCompany($0, type: "10-K"))] } ?? []
        case "get_macro_snapshot":
            return [AgentSource(label: "FRED macro series", url: URL(string: "https://fred.stlouisfed.org"))]
        case "get_user_context":
            return [AgentSource(label: "Your watchlist, journal and notes", url: nil)]
        default:
            return []
        }
    }

    /// Runs a tool and gathers what the conversation loop needs besides its text.
    func executeWithSources(_ use: AnthropicClient.ToolUse) async -> (output: String, isError: Bool, sources: [AgentSource], chart: AgentChart?) {
        if use.name == "show_chart" {
            guard let raw = use.input else { return ("Invalid input: not JSON", true, [], nil) }
            do {
                let chart = try AgentChart.parse(ToolInput(raw: raw))
                return ("Chart shown to the user: \(chart.title).", false, [], chart)
            } catch let e as ToolInput.Invalid {
                return ("Invalid input: \(e.message)", true, [], nil)
            } catch {
                return ("Error: \(error.localizedDescription)", true, [], nil)
            }
        }
        let (out, isError) = await execute(use)
        guard !isError, let raw = use.input else { return (out, isError, [], nil) }
        return (out, false, await sources(for: use.name, ToolInput(raw: raw)), nil)
    }

    /// "[S3]" markers → markdown links where the source has a URL.
    public static func linkCitations(_ text: String, sources: [AgentSource]) -> String {
        guard !sources.isEmpty, let re = try? NSRegularExpression(pattern: #"\[S(\d+)\](?!\()"#) else { return text }
        let byNumber = Dictionary(sources.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let marker = ns.substring(with: m.range)
            if let n = Int(ns.substring(with: m.range(at: 1))), let url = byNumber[n]?.url {
                out += "[\(marker)](\(url.absoluteString))"
            } else {
                out += marker
            }
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
}

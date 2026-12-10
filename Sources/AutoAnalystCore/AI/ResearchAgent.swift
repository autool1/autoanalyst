import Foundation

/// "Ask AutoAnalyst": Claude answers open research questions by calling the app's own data tools
/// in a manual tool-use loop (streamed, with eager tool-input streaming and client-side validation).
public struct AgentEnvironment: Sendable {
    public let market: any MarketDataProvider
    public let filings: any FilingsProvider
    public let prices: any PriceHistoryProvider
    public let macro: any MacroProvider
    public let universe: [UniverseEntry]
    public let watchlist: [String]
    public let hypotheses: [SavedHypothesis]
    public let profiles: [ThesisProfile]
    public let notes: [String: String]

    public init(market: any MarketDataProvider, filings: any FilingsProvider, prices: any PriceHistoryProvider,
                macro: any MacroProvider, universe: [UniverseEntry], watchlist: [String], hypotheses: [SavedHypothesis],
                profiles: [ThesisProfile], notes: [String: String] = [:]) {
        self.market = market
        self.filings = filings
        self.prices = prices
        self.macro = macro
        self.universe = universe
        self.watchlist = watchlist
        self.hypotheses = hypotheses
        self.profiles = profiles
        self.notes = notes
    }
}

public enum AgentEvent: Sendable {
    case thinking(String)
    case text(String)
    case toolCall(id: String, name: String, summary: String)
    case toolResult(id: String, name: String, summary: String, isError: Bool)
    /// Sources a tool result added, numbered for citation as [S1], [S2]…
    case sources([AgentSource])
    /// A chart Claude asked to show at this point in the answer.
    case chart(AgentChart)
    /// A full assistant turn finished (the loop may continue with tool results).
    case usage(model: String, inputTokens: Int, outputTokens: Int)
    case finished(answer: String)
}

/// Validated access to a tool's JSON input.
struct ToolInput {
    let raw: [String: Any]
    struct Invalid: Error { let message: String }

    func string(_ key: String) throws -> String {
        guard let s = raw[key] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty else { throw Invalid(message: "'\(key)' must be a non-empty string") }
        return s
    }
    func optionalString(_ key: String) -> String? { (raw[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    func optionalNumber(_ key: String) -> Double? { (raw[key] as? NSNumber)?.doubleValue }
    func optionalInt(_ key: String, default d: Int, range: ClosedRange<Int>) -> Int {
        let v = (raw[key] as? NSNumber)?.intValue ?? d
        return min(max(v, range.lowerBound), range.upperBound)
    }
    func strings(_ key: String) -> [String] { (raw[key] as? [Any])?.compactMap { $0 as? String } ?? [] }
    func objects(_ key: String) -> [[String: Any]] { (raw[key] as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] }
}

public struct ResearchAgent: Sendable {
    public let client: AnthropicClient
    public let env: AgentEnvironment
    public static let maxIterations = 16
    static let maxResultCharacters = 14_000

    public init(client: AnthropicClient, env: AgentEnvironment) {
        self.client = client
        self.env = env
    }

    public static let systemPrompt = """
    You are AutoAnalyst's research assistant on macOS. You answer questions about listed companies, \
    the user's watchlist, saved hypotheses and the macro backdrop by calling the app's data tools. This is \
    research and education, not personalised financial advice: never tell the user to buy, sell or hold, \
    and don't add a disclaimer to every answer (the app shows one).

    Working style:
    - Use tools for facts. Don't state current prices, metrics or filing contents from memory; fetch them. \
    Make independent tool calls in parallel when you can.
    - Prefer the local universe tools (screen_universe, sector_stats) for cross-company questions: they are \
    instant and don't use rate-limited APIs. Fetch per-company data only for the handful of companies that matter.
    - Analyst ratings and price targets are deliberately not available to you; form views from fundamentals.
    - Be explicit about data gaps (free data has no forward estimates or ownership percentages).
    - Answer in concise markdown: lead with the answer, then the evidence (small tables are good), then caveats.
    - Cite facts with the [S#] markers listed at the end of each tool result, right after the number they \
    support, e.g. "revenue grew 12% [S2]". Use only markers you were given in this answer's tool results.
    - When a trend or comparison is clearer as a picture, call show_chart with numbers from your tool results \
    (at most one or two charts per answer).
    """

    // MARK: Tool definitions

    static var screenableIDs: [String] { ParameterRegistry.all.filter { $0.source.isScreenableNow }.map(\.id.rawValue) }

    public static var tools: [[String: Any]] {
        func obj(_ props: [String: Any], required: [String]) -> [String: Any] {
            ["type": "object", "properties": props, "required": required]
        }
        let ticker: [String: Any] = ["type": "string", "description": "Ticker symbol, e.g. AAPL"]
        return [
            chartTool,
            [
                "name": "search_companies",
                "description": "Find tickers by company name or partial ticker. Call this when the user names a company and you don't know its exact ticker.",
                "input_schema": obj(["query": ["type": "string"]], required: ["query"]),
            ],
            [
                "name": "get_company_snapshot",
                "description": "Profile, current price, every available key metric (valuation, growth, margins, health, momentum) and up to 6 years of SEC annual financials for one company. Call this before discussing a specific company's numbers.",
                "input_schema": obj(["ticker": ticker], required: ["ticker"]),
            ],
            [
                "name": "screen_universe",
                "description": "Screen the locally synced universe of US companies on metric ranges, instantly. Use for any 'find companies that…' or ranking question. Units follow each parameter (percent values like 12.5 mean 12.5%; multiples like 18 mean 18×; marketCap is USD millions).",
                "input_schema": obj([
                    "filters": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "parameter": ["type": "string", "enum": screenableIDs],
                                "min": ["type": "number"], "max": ["type": "number"],
                            ],
                            "required": ["parameter"],
                        ],
                    ],
                    "sectors": ["type": "array", "items": ["type": "string"], "description": "Restrict to these sectors (exact names from list_sectors)."],
                    "sort_by": ["type": "string", "enum": screenableIDs],
                    "descending": ["type": "boolean"],
                    "limit": ["type": "integer", "description": "1–50, default 15"],
                ], required: ["filters"]),
            ],
            [
                "name": "list_sectors",
                "description": "Sectors in the local universe with company counts. Call before filtering by sector.",
                "input_schema": obj([:], required: []),
            ],
            [
                "name": "sector_stats",
                "description": "Distribution (count, 10th/25th/50th/75th/90th percentiles) of one metric within a sector or the whole universe, and optionally where a given company ranks. Use to judge whether a number is high or low for its industry.",
                "input_schema": obj([
                    "parameter": ["type": "string", "enum": screenableIDs],
                    "sector": ["type": "string", "description": "Omit for the whole universe"],
                    "ticker": ["type": "string", "description": "Optional company to rank"],
                ], required: ["parameter"]),
            ],
            [
                "name": "compare_companies",
                "description": "Side-by-side key metrics for 2–8 companies (from the universe when synced, otherwise fetched).",
                "input_schema": obj(["tickers": ["type": "array", "items": ["type": "string"]]], required: ["tickers"]),
            ],
            [
                "name": "get_price_history",
                "description": "Price performance summary for a company over a period: total return, annualised volatility, max drawdown, high/low, and ~30 sampled closes.",
                "input_schema": obj(["ticker": ticker, "period": ["type": "string", "enum": ["3M", "6M", "1Y", "3Y", "5Y"]]], required: ["ticker"]),
            ],
            [
                "name": "get_recent_news",
                "description": "Recent headlines (with short summaries) for a company.",
                "input_schema": obj(["ticker": ticker, "days": ["type": "integer", "description": "1–60, default 14"]], required: ["ticker"]),
            ],
            [
                "name": "get_insider_activity",
                "description": "Recent insider transactions (Form 4) with open-market buy/sell totals.",
                "input_schema": obj(["ticker": ticker], required: ["ticker"]),
            ],
            [
                "name": "list_filings",
                "description": "Recent SEC filings for a company (form, date, accession number, description). Use before read_filing.",
                "input_schema": obj(["ticker": ticker, "forms": ["type": "array", "items": ["type": "string"], "description": "e.g. [\"10-K\",\"10-Q\",\"8-K\"]; omit for all"]], required: ["ticker"]),
            ],
            [
                "name": "read_filing",
                "description": "Reported numbers (with YoY) and the text of one section of a filing. Sections: '7' or '2' = MD&A, '1A' = risk factors, '1' = business, 'EX-99.1' = press release. Omit section to get the section list.",
                "input_schema": obj(["ticker": ticker, "accession": ["type": "string"], "section": ["type": "string"]], required: ["ticker", "accession"]),
            ],
            [
                "name": "run_dcf",
                "description": "Two-stage free-cash-flow DCF from SEC data with optional overrides; returns value per share, upside vs price and the growth implied by today's price (reverse DCF).",
                "input_schema": obj([
                    "ticker": ticker,
                    "growth_years_1_5": ["type": "number", "description": "% per year"],
                    "growth_years_6_10": ["type": "number", "description": "% per year, faded to"],
                    "terminal_growth": ["type": "number"], "discount_rate": ["type": "number"],
                ], required: ["ticker"]),
            ],
            [
                "name": "get_macro_snapshot",
                "description": "Latest US macro readings from FRED: policy rate, Treasury yields and curve, inflation, unemployment, payrolls, GDP growth, oil, gas, copper, VIX, credit spreads, dollar.",
                "input_schema": obj([:], required: []),
            ],
            [
                "name": "get_user_context",
                "description": "The user's watchlist, saved thesis profiles, saved hypotheses (with how they are tracking) and research notes. Call when the question refers to 'my' companies, theses or notes.",
                "input_schema": obj([:], required: []),
            ],
        ]
    }

    // MARK: Loop

    /// Runs one user turn: streams Claude, executes requested tools, loops until a final answer.
    /// `history` is the conversation so far (API messages); the returned stream ends with `.finished`.
    public func run(history: [AnthropicClient.Message], question: String,
                    onMessages: @escaping @Sendable ([AnthropicClient.Message]) -> Void) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var messages = history + [.init(role: "user", content: question)]
                    var answer = ""
                    var sourceCount = 0
                    for iteration in 0..<Self.maxIterations {
                        try Task.checkCancellation()
                        var response: AnthropicClient.ClaudeResponse?
                        for try await event in client.stream(system: Self.systemPrompt, messages: messages, tools: Self.tools,
                                                             maxTokens: 32_000, cacheConversation: true) {
                            switch event {
                            case .thinking(let t): continuation.yield(.thinking(t))
                            case .text(let t): continuation.yield(.text(t))
                            case .done(let r): response = r
                            }
                        }
                        guard let r = response else { throw AnthropicClient.ClaudeError.api("Stream ended without a final message.") }
                        continuation.yield(.usage(model: r.model, inputTokens: r.inputTokens, outputTokens: r.outputTokens))
                        messages.append(AnthropicClient.Message(turn: ChatTurn(role: "assistant", displayText: r.text, contentJSON: r.contentJSON)))
                        answer += r.text

                        guard r.stopReason == "tool_use", !r.toolUses.isEmpty else { break }
                        if iteration == Self.maxIterations - 1 {
                            answer += "\n\n_(Stopped after \(Self.maxIterations) tool rounds.)_"
                            // Close the open tool calls so the conversation stays valid for follow-ups.
                            messages.append(.init(role: "user", content: r.toolUses.map {
                                ["type": "tool_result", "tool_use_id": $0.id, "is_error": true, "content": "Tool budget exhausted."] as [String: Any]
                            }))
                            break
                        }
                        for use in r.toolUses {
                            continuation.yield(.toolCall(id: use.id, name: use.name, summary: Self.summarize(use)))
                        }
                        // Run this round's tools concurrently.
                        typealias Result = (Int, String, Bool, [AgentSource], AgentChart?)
                        let results = await withTaskGroup(of: Result.self) { group -> [Result] in
                            for (i, use) in r.toolUses.enumerated() {
                                group.addTask { let x = await executeWithSources(use); return (i, x.output, x.isError, x.sources, x.chart) }
                            }
                            var out: [Result] = []
                            for await item in group { out.append(item) }
                            return out.sorted { $0.0 < $1.0 }
                        }
                        var blocks: [[String: Any]] = []
                        for (i, result, isError, found, chart) in results {
                            let use = r.toolUses[i]
                            var output = result
                            if !found.isEmpty {
                                // Number the sources for this answer and tell Claude which markers to cite.
                                let numbered = found.map { s -> AgentSource in
                                    sourceCount += 1
                                    return AgentSource(number: sourceCount, label: s.label, url: s.url)
                                }
                                output += "\n\nSources to cite: " + numbered.map { "[S\($0.number)] \($0.label)" }.joined(separator: "; ")
                                continuation.yield(.sources(numbered))
                            }
                            if let chart { continuation.yield(.chart(chart)) }
                            continuation.yield(.toolResult(id: use.id, name: use.name,
                                                           summary: String(output.prefix(160)), isError: isError))
                            var block: [String: Any] = ["type": "tool_result", "tool_use_id": use.id, "content": output]
                            if isError { block["is_error"] = true }
                            blocks.append(block)
                        }
                        messages.append(.init(role: "user", content: blocks))
                    }
                    onMessages(messages)
                    continuation.yield(.finished(answer: answer))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func summarize(_ use: AnthropicClient.ToolUse) -> String {
        guard let input = use.input else { return "(invalid input)" }
        let parts = input.keys.sorted().compactMap { k -> String? in
            let v = input[k]!
            if let s = v as? String { return "\(k): \(s)" }
            if let n = v as? NSNumber { return "\(k): \(n)" }
            if let a = v as? [Any] { return "\(k): \(a.count) item\(a.count == 1 ? "" : "s")" }
            return nil
        }
        return parts.joined(separator: ", ")
    }

    /// Returns (output, isError). Invalid input never reaches a tool.
    func execute(_ use: AnthropicClient.ToolUse) async -> (String, Bool) {
        guard let raw = use.input else {
            let payload = (try? JSONSerialization.data(withJSONObject: ["INVALID_JSON": use.inputJSON])).flatMap { String(data: $0, encoding: .utf8) }
            return (payload ?? "{\"INVALID_JSON\": \"\"}", true)
        }
        do {
            let out = try await dispatch(use.name, ToolInput(raw: raw))
            return (out.count > Self.maxResultCharacters ? String(out.prefix(Self.maxResultCharacters)) + "\n…(truncated)" : out, false)
        } catch let e as ToolInput.Invalid {
            return ("Invalid input: \(e.message)", true)
        } catch {
            return ("Error: \(error.localizedDescription)", true)
        }
    }

    // MARK: Tools

    func dispatch(_ name: String, _ input: ToolInput) async throws -> String {
        switch name {
        case "search_companies":
            let matches = try await env.market.search(try input.string("query"))
            return matches.prefix(10).map { "\($0.ticker) — \($0.name)\($0.exchange.map { " (\($0))" } ?? "")" }.joined(separator: "\n")
                .ifEmpty("No matches.")
        case "get_company_snapshot": return try await snapshot(try input.string("ticker").uppercased())
        case "screen_universe": return screen(input)
        case "list_sectors": return listSectors()
        case "sector_stats": return try sectorStats(input)
        case "compare_companies": return await compare(input.strings("tickers").map { $0.uppercased() })
        case "get_price_history": return try await priceHistory(try input.string("ticker").uppercased(), period: input.optionalString("period") ?? "1Y")
        case "get_recent_news":
            let t = try input.string("ticker").uppercased()
            let items = try await env.market.news(t, days: input.optionalInt("days", default: 14, range: 1...60))
            return items.prefix(20).map { n in
                "\(DateFormats.ymd.string(from: n.date)) [\(n.source ?? "")] \(n.headline)" + (n.summary.map { " — \(String($0.prefix(240)))" } ?? "")
            }.joined(separator: "\n").ifEmpty("No news in that window.")
        case "get_insider_activity": return try await insiders(try input.string("ticker").uppercased())
        case "list_filings":
            let t = try input.string("ticker").uppercased()
            let forms = Set(input.strings("forms").map { $0.uppercased() })
            let filings = forms.isEmpty ? try await env.filings.filings(t, limit: 200)
                : try await env.filings.filings(t, limit: 25) { forms.contains($0.form.uppercased()) }
            return filings.prefix(25).map { f in
                "\(DateFormats.ymd.string(from: f.filedAt)) \(f.form) accession=\(f.accessionNumber)" +
                    (f.reportDate.map { " period=\($0)" } ?? "") + (f.description.map { " — \($0)" } ?? "") + (f.items.map { " items \($0)" } ?? "")
            }.joined(separator: "\n").ifEmpty("No filings found.")
        case "read_filing": return try await readFiling(input)
        case "run_dcf": return try await dcf(input)
        case "get_macro_snapshot": return await macroSnapshot()
        case "get_user_context": return userContext()
        default: throw ToolInput.Invalid(message: "unknown tool \(name)")
        }
    }

    func snapshot(_ t: String) async throws -> String {
        let c = try await CompanyContext.fetch(market: env.market, filings: env.filings, ticker: t, includeAnalyst: false, newsDays: 1)
        let p = c.profile
        var s = "\(p.name) (\(p.ticker)) | \(p.exchange ?? "") | sector: \(p.sector ?? "?") | industry: \(p.industry ?? "?") | country: \(p.country ?? "?")\n"
        s += "Price: \(String(format: "%.2f", c.price))"
        if let mc = p.marketCapMillions { s += " | Market cap: \(ParameterUnit.millions.format(mc))" }
        s += "\nMetrics:\n"
        var values = c.metrics
        if let e = env.universe.first(where: { $0.ticker == t }) { values.merge(e.values) { a, _ in a } }
        for d in ParameterRegistry.all { if let v = values[d.id.rawValue] { s += "- \(d.name): \(d.unit.format(v))\n" } }
        if !c.financials.isEmpty {
            s += "Annual financials (USD millions): FY | revenue | gross profit | op. income | net income | EPS | FCF | cash | LT debt | equity\n"
            for y in c.financials {
                s += "\(y.fiscalYear) | \(m(y.revenue)) | \(m(y.grossProfit)) | \(m(y.operatingIncome)) | \(m(y.netIncome)) | "
                s += "\(y.epsDiluted.map { String(format: "%.2f", $0) } ?? "–") | \(m(y.freeCashFlow)) | \(m(y.cash)) | \(m(y.longTermDebt)) | \(m(y.equity))\n"
            }
        }
        if let d = p.description, !d.isEmpty { s += "Business: \(d.prefix(600))\n" }
        return s
    }

    func m(_ v: Double?) -> String { v.map { String(format: "%.0f", $0 / 1e6) } ?? "–" }

    func screen(_ input: ToolInput) -> String {
        guard !env.universe.isEmpty else { return "The local universe is empty: ask the user to run 'Sync top N' in Thesis Profiles." }
        let sectors = Set(input.strings("sectors"))
        var rows = env.universe.filter { sectors.isEmpty || sectors.contains($0.sector ?? "") }
        var applied: [String] = []
        for f in input.objects("filters") {
            guard let pid = (f["parameter"] as? String).flatMap(ParameterID.init(rawValue:)) else { continue }
            let lo = (f["min"] as? NSNumber)?.doubleValue, hi = (f["max"] as? NSNumber)?.doubleValue
            rows = rows.filter { e in
                guard let v = e.value(pid) else { return false }
                return (lo.map { v >= $0 } ?? true) && (hi.map { v <= $0 } ?? true)
            }
            applied.append("\(pid.definition.name) \(lo.map { "≥ \($0)" } ?? "") \(hi.map { "≤ \($0)" } ?? "")")
        }
        let sortID = input.optionalString("sort_by").flatMap(ParameterID.init(rawValue:)) ?? .marketCap
        let desc = (input.raw["descending"] as? Bool) ?? true
        rows.sort { a, b in
            let va = a.value(sortID) ?? (desc ? -Double.infinity : .infinity), vb = b.value(sortID) ?? (desc ? -Double.infinity : .infinity)
            return desc ? va > vb : va < vb
        }
        let limit = input.optionalInt("limit", default: 15, range: 1...50)
        var shownParams: [ParameterID] = [sortID]
        let filterIDs = input.objects("filters").compactMap { ($0["parameter"] as? String).flatMap(ParameterID.init(rawValue:)) }
        for p in filterIDs + [ParameterID.marketCap, .peTTM] where !shownParams.contains(p) && shownParams.count < 6 {
            shownParams.append(p)
        }
        var s = "\(rows.count) of \(env.universe.count) companies match" + (applied.isEmpty ? "" : " (\(applied.joined(separator: "; ")))") + ". Sorted by \(sortID.definition.name).\n"
        s += "ticker | name | sector | " + shownParams.map(\.definition.name).joined(separator: " | ") + "\n"
        for e in rows.prefix(limit) {
            s += "\(e.ticker) | \(e.name) | \(e.sector ?? "") | " + shownParams.map { p in e.value(p).map(p.definition.unit.format) ?? "–" }.joined(separator: " | ") + "\n"
        }
        return s
    }

    func listSectors() -> String {
        var counts: [String: Int] = [:]
        for e in env.universe { counts[e.sector ?? "Unknown", default: 0] += 1 }
        guard !counts.isEmpty else { return "The local universe is empty." }
        return counts.sorted { $0.value > $1.value }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
    }

    func sectorStats(_ input: ToolInput) throws -> String {
        guard let pid = ParameterID(rawValue: try input.string("parameter")) else { throw ToolInput.Invalid(message: "unknown parameter") }
        let sector = input.optionalString("sector")
        let vals = env.universe.filter { sector == nil || $0.sector == sector }.compactMap { $0.value(pid) }.sorted()
        guard !vals.isEmpty else { return "No data for \(pid.definition.name)\(sector.map { " in \($0)" } ?? "")." }
        func q(_ p: Double) -> String { pid.definition.unit.format(vals[min(vals.count - 1, Int(Double(vals.count - 1) * p))]) }
        var s = "\(pid.definition.name) in \(sector ?? "the whole universe"): n=\(vals.count), p10 \(q(0.1)), p25 \(q(0.25)), median \(q(0.5)), p75 \(q(0.75)), p90 \(q(0.9))"
        if let t = input.optionalString("ticker")?.uppercased(), let v = env.universe.first(where: { $0.ticker == t })?.value(pid) {
            let below = vals.filter { $0 < v }.count
            s += "\n\(t): \(pid.definition.unit.format(v)), percentile \(Int(Double(below) / Double(vals.count) * 100))"
        }
        return s
    }

    func compare(_ tickers: [String]) async -> String {
        let list = Array(tickers.prefix(8))
        guard list.count >= 2 else { return "Give at least two tickers." }
        var columns: [(String, [String: Double])] = []
        for t in list {
            if let e = env.universe.first(where: { $0.ticker == t }) {
                columns.append((t, e.values))
            } else if let raw = try? await env.market.rawMetrics(t) {
                let price = try? await env.market.quote(t).price
                columns.append((t, ParameterRegistry.normalize(finnhubMetrics: raw, price: price)))
            } else {
                columns.append((t, [:]))
            }
        }
        let params: [ParameterID] = [.marketCap, .peTTM, .evToEBITDA, .priceToFCF, .fcfYield, .dividendYield, .revenueGrowthYoY,
                                     .revenueGrowth3Y, .epsGrowthYoY, .grossMargin, .operatingMargin, .netMargin, .roe, .roi,
                                     .debtToEquity, .currentRatio, .interestCoverage, .altmanZ, .piotroskiF, .beta, .return52W]
        var s = "metric | " + columns.map(\.0).joined(separator: " | ") + "\n"
        for p in params where columns.contains(where: { $0.1[p.rawValue] != nil }) {
            s += p.definition.name + " | " + columns.map { $0.1[p.rawValue].map(p.definition.unit.format) ?? "–" }.joined(separator: " | ") + "\n"
        }
        return s
    }

    func priceHistory(_ t: String, period: String) async throws -> String {
        let days: Double = ["3M": 92, "6M": 183, "1Y": 366, "3Y": 1_096, "5Y": 1_827][period] ?? 366
        let bars = try await env.prices.history(t, from: Date().addingTimeInterval(-days * 86_400), to: Date()).sorted { $0.date < $1.date }
        guard let first = bars.first, let last = bars.last, first.close > 0 else { return "No price history for \(t)." }
        var peak = first.close, maxDD = 0.0
        for b in bars { peak = max(peak, b.close); maxDD = min(maxDD, b.close / peak - 1) }
        let vol = BlackScholes.historicalVolatility(bars, window: bars.count) ?? 0
        let step = max(1, bars.count / 30)
        var samples = stride(from: 0, to: bars.count, by: step).map { bars[$0] }
        if (bars.count - 1) % step != 0 { samples.append(last) }
        var s = "\(t) \(period): \(DateFormats.ymd.string(from: first.date)) \(String(format: "%.2f", first.close)) → \(DateFormats.ymd.string(from: last.date)) \(String(format: "%.2f", last.close))"
        s += String(format: " | return %+.1f%% | annualised vol %.1f%% | max drawdown %.1f%%", (last.close / first.close - 1) * 100, vol * 100, maxDD * 100)
        s += String(format: " | high %.2f low %.2f\n", bars.map(\.close).max() ?? 0, bars.map(\.close).min() ?? 0)
        s += "Sampled closes: " + samples.map { "\(DateFormats.ymd.string(from: $0.date)) \(String(format: "%.2f", $0.close))" }.joined(separator: ", ")
        return s
    }

    func insiders(_ t: String) async throws -> String {
        let txs = try await env.market.insiderTransactions(t)
        guard !txs.isEmpty else { return "No insider transactions reported." }
        let buys = txs.filter { $0.code == "P" }, sells = txs.filter { $0.code == "S" }
        var s = "Open-market buys: \(buys.count) transactions, \(Int(buys.reduce(0) { $0 + $1.change })) shares; "
        s += "sells: \(sells.count) transactions, \(Int(abs(sells.reduce(0) { $0 + $1.change }))) shares.\n"
        s += txs.prefix(25).map { "\($0.transactionDate) \($0.name): \($0.codeDescription) \(Int($0.change)) @ \($0.price.map { String(format: "%.2f", $0) } ?? "–")" }
            .joined(separator: "\n")
        return s
    }

    func readFiling(_ input: ToolInput) async throws -> String {
        let t = try input.string("ticker").uppercased()
        let accession = try input.string("accession")
        guard let filing = try await env.filings.filings(t, limit: 1, matching: { $0.accessionNumber == accession }).first else {
            throw ToolInput.Invalid(message: "accession \(accession) not found for \(t); call list_filings first")
        }
        var s = "\(filing.form) filed \(DateFormats.ymd.string(from: filing.filedAt))\n"
        if let n = try? await env.filings.filingNumbers(t, filing: filing) { s += FilingAnalyst.numbersTable(n) + "\n" }
        let doc = try await env.filings.filingDocument(t, filing: filing)
        if let key = input.optionalString("section"), let section = doc.section(key) {
            s += "\n## \(section.title)\n" + String(section.text.prefix(Self.maxResultCharacters - s.count - 200))
        } else {
            s += "\nSections: " + doc.sections.map { "\($0.key) (\($0.title), \($0.text.count / 1000)k chars)" }.joined(separator: "; ")
        }
        return s
    }

    func dcf(_ input: ToolInput) async throws -> String {
        let t = try input.string("ticker").uppercased()
        async let fin = env.filings.annualFinancials(t)
        async let quote = env.market.quote(t)
        async let profile = env.market.profile(t)
        let price = try await quote.price
        let p = try? await profile
        let rf = try? await env.macro.latest(.treasury10Y).value
        var metrics: [String: Double] = env.universe.first { $0.ticker == t }?.values ?? [:]
        if metrics.isEmpty, let raw = try? await env.market.rawMetrics(t) { metrics = ParameterRegistry.normalize(finnhubMetrics: raw, price: price) }
        guard var inputs = DCF.defaults(financials: try await fin, marketCapUSD: p?.marketCapMillions.map { $0 * 1e6 }, price: price,
                                        metrics: metrics, riskFree: rf) else { return "No SEC cash-flow data for \(t); a DCF isn't possible from free data." }
        if let g = input.optionalNumber("growth_years_1_5") { inputs.growthStage1 = g }
        if let g = input.optionalNumber("growth_years_6_10") { inputs.growthStage2 = g }
        if let g = input.optionalNumber("terminal_growth") { inputs.terminalGrowth = g }
        if let r = input.optionalNumber("discount_rate") { inputs.discountRate = r }
        let r = try DCF.run(inputs)
        var s = String(format: "Inputs: base FCF $%.0fM, growth %.1f%% (yrs 1–5) fading to %.1f%%, terminal %.2f%%, discount %.2f%%, net cash $%.0fM, shares %.1fM\n",
                       inputs.baseFCF / 1e6, inputs.growthStage1, inputs.growthStage2, inputs.terminalGrowth, inputs.discountRate,
                       inputs.netCash / 1e6, inputs.sharesOutstanding / 1e6)
        s += String(format: "Value per share %.2f vs price %.2f (%+.1f%%); terminal value is %.0f%% of EV.\n",
                    r.valuePerShare, price, r.upside(price: price) ?? 0, r.terminalShare * 100)
        if let g = DCF.impliedStage1Growth(inputs, price: price) { s += String(format: "Reverse DCF: the price implies %.1f%% FCF growth in years 1–5.\n", g) }
        if let ret = DCF.impliedDiscountRate(inputs, price: price) { s += String(format: "With these growth inputs the price implies a %.1f%% annual return.\n", ret) }
        return s
    }

    func macroSnapshot() async -> String {
        await withTaskGroup(of: (Int, String).self, returning: String.self) { group in
            for (i, series) in MacroSeries.allCases.enumerated() {
                group.addTask {
                    guard let o = try? await env.macro.latest(series) else { return (i, "\(series.rawValue): unavailable") }
                    return (i, "\(series.rawValue) (\(series.fredID)): \(String(format: "%.2f", o.value)) as of \(o.date)")
                }
            }
            var lines: [(Int, String)] = []
            for await l in group { lines.append(l) }
            return lines.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: "\n")
        }
    }

    func userContext() -> String {
        var s = "Watchlist: " + (env.watchlist.isEmpty ? "(empty)" : env.watchlist.joined(separator: ", ")) + "\n"
        let profileLines = env.profiles.map { profile -> String in
            let criteria = profile.criteria.map { c in "\(c.parameter.rawValue) \(c.rangeDescription)" }
            return "\(profile.name) [\(criteria.joined(separator: ", "))]"
        }
        s += "Thesis profiles: " + profileLines.joined(separator: "; ") + "\n"
        if env.hypotheses.isEmpty { s += "Saved hypotheses: none\n" }
        for h in env.hypotheses.prefix(20) {
            s += "Hypothesis \"\(h.title)\" (\(DateFormats.ymd.string(from: h.createdAt)), \(h.input.horizon.rawValue)): price then \(String(format: "%.2f", h.context.price))"
            if let p = h.projection { s += String(format: ", expected %.2f, base %.2f", p.expectedPrice, p.scenario("base")?.priceTarget ?? 0) }
            if let last = h.checkIns.last { s += ", last check-in \(DateFormats.ymd.string(from: last.date)) at \(String(format: "%.2f", last.price))" + (last.review.map { " (\($0.status))" } ?? "") }
            s += "\n"
        }
        for (ticker, note) in env.notes.sorted(by: { $0.key < $1.key }) where !note.isEmpty {
            s += "Note on \(ticker): \(note.prefix(800))\n"
        }
        return s
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

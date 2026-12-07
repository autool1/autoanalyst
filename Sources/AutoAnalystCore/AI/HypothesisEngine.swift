import Foundation

/// Turns a thesis + macro assumptions + company snapshot into a Claude request,
/// and parses the structured projection that comes back.
public struct HypothesisEngine: Sendable {
    public let client: AnthropicClient

    public init(client: AnthropicClient) { self.client = client }

    public static let systemPrompt = """
    You are an equity research assistant inside AutoAnalyst, a personal research app. The user is \
    exploring "what if" hypotheses about a single listed company. Your job is to turn their thesis and \
    macro assumptions into a transparent, internally consistent scenario analysis with price projections.

    This is research and education, not personalised financial advice. Do not tell the user to buy or \
    sell. Do not add disclaimers to every field: the app already shows one.

    How to work:
    - Treat the user's macro sliders and event tags as given hypotheticals for the chosen horizon. If two \
      assumptions are hard to reconcile (e.g. 1% unemployment with a deep recession), say so in dataGaps \
      or the summary and proceed with your best interpretation.
    - Ground every number in the company data provided. Start from current revenue, margins, EPS, \
      balance sheet and valuation multiples, then explain how the assumptions move them.
    - Make the transmission channels explicit: rates and credit spreads affect discount rates, valuation \
      multiples and financing costs; inflation and commodities affect input costs and pricing power; jobs \
      and consumer spending affect demand; the dollar affects foreign revenue; tariffs and tax change margins.
    - Show the arithmetic: each scenario's priceTarget must equal eps × valuationMultiple (or the stated \
      multiple applied to the stated metric) to within rounding. revenueCAGR and operatingMargin are \
      percentages (e.g. 7.5 means 7.5%). Probabilities across bear/base/bull must sum to 100, and \
      expectedPrice must be their probability-weighted average.
    - Always return exactly three scenarios named bear, base and bull.
    - Sensitivities: 4–8 rows. Each is one assumption moved by a stated amount (e.g. "10Y yield", \
      "+100bp") and the approximate % impact on the base-case price.
    - List what would invalidate the thesis and the signposts to watch (data releases, company KPIs).
    - Be honest about uncertainty. If key data is missing, list it in dataGaps and lower confidence.
    - If analyst consensus is included, you may reference it, but form your own view from fundamentals.
    """

    // MARK: Prompt

    public static func userPrompt(input: HypothesisInput, context: CompanyContext) -> String {
        var s = ""
        let p = context.profile
        s += "# Company\n"
        s += "\(p.name) (\(p.ticker)), \(p.exchange ?? "?"), sector: \(p.sector ?? "?"), country: \(p.country ?? "?"), currency: \(p.currency ?? "USD")\n"
        s += "Current price: \(fmt(context.price)) as of \(DateFormats.ymd.string(from: context.asOf))\n"
        if let mc = p.marketCapMillions { s += "Market cap: \(ParameterUnit.millions.format(mc))\n" }
        if let sh = p.sharesOutstandingMillions { s += "Shares outstanding: \(fmt(sh))M\n" }

        s += "\n# Key metrics (TTM unless stated)\n"
        for def in ParameterRegistry.all {
            if let v = context.metrics[def.id.rawValue] { s += "- \(def.name): \(def.unit.format(v))\n" }
        }

        if !context.financials.isEmpty {
            s += "\n# Annual financials (USD millions, from SEC filings)\n"
            s += "FY | Revenue | Gross profit | Op. income | Net income | EPS (dil.) | Op. cash flow | Capex | Cash | LT debt | Equity\n"
            for f in context.financials {
                s += "\(f.fiscalYear) | \(m(f.revenue)) | \(m(f.grossProfit)) | \(m(f.operatingIncome)) | \(m(f.netIncome)) | "
                s += "\(f.epsDiluted.map { String(format: "%.2f", $0) } ?? "–") | \(m(f.operatingCashFlow)) | \(m(f.capex)) | "
                s += "\(m(f.cash)) | \(m(f.longTermDebt)) | \(m(f.equity))\n"
            }
        }

        if !context.headlines.isEmpty {
            s += "\n# Recent headlines\n"
            for h in context.headlines.prefix(15) { s += "- \(h)\n" }
        }

        if input.includeAnalystConsensus, let a = context.analyst {
            s += "\n# Analyst consensus (included at the user's request)\n"
            if let t = a.trends.last {
                s += "Ratings (\(t.period)): strong buy \(t.strongBuy), buy \(t.buy), hold \(t.hold), sell \(t.sell), strong sell \(t.strongSell)\n"
            }
            if let pt = a.priceTarget {
                s += "Price target: mean \(pt.mean.map(fmt) ?? "–"), low \(pt.low.map(fmt) ?? "–"), high \(pt.high.map(fmt) ?? "–")\n"
            }
        }

        s += "\n# Horizon\n\(input.horizon.rawValue) (\(input.horizon.months) months from today)\n"

        s += "\n# Macro assumptions for the horizon\n"
        for a in input.macro {
            let base = a.baseline.map { " (today: \(a.knob.format($0)))" } ?? " (no live baseline)"
            let flag = a.isAdjusted ? "  ← user-adjusted" : ""
            s += "- \(a.knob.name): \(a.knob.format(a.value))\(base)\(flag)\n"
        }

        if !input.tags.isEmpty {
            s += "\n# Events the user expects\n"
            for t in input.tags {
                var line = "- \(t.name)"
                if let p = t.probability { line += ", probability \(Int(p))%" }
                if !t.timing.isEmpty { line += ", timing: \(t.timing)" }
                s += line + "\n"
            }
        }

        let o = input.overrides
        if !o.isEmpty {
            s += "\n# Company-specific assumptions (base case)\n"
            if let v = o.revenueGrowth { s += "- Revenue growth: \(fmt(v))% per year\n" }
            if let v = o.operatingMargin { s += "- Operating margin: \(fmt(v))%\n" }
            if let v = o.exitMultiple { s += "- Exit P/E multiple: \(fmt(v))×\n" }
            if let v = o.buybackRate { s += "- Net share count reduction: \(fmt(v))% per year\n" }
        }

        s += "\n# The user's thesis\n"
        s += input.thesis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "(No written thesis. Use the macro assumptions and events above.)\n"
            : input.thesis + "\n"
        s += "\nProduce the projection."
        return s
    }

    private static func fmt(_ v: Double) -> String { String(format: "%.2f", v) }
    private static func m(_ v: Double?) -> String { v.map { String(format: "%.0f", $0 / 1_000_000) } ?? "–" }

    // MARK: Running

    /// Streams the initial projection. The final `.done` event's text is the projection JSON.
    public func project(input: HypothesisInput, context: CompanyContext) -> (prompt: String, stream: AsyncThrowingStream<AnthropicClient.StreamEvent, Error>) {
        let prompt = Self.userPrompt(input: input, context: context)
        let stream = client.stream(system: Self.systemPrompt,
                                   messages: [.init(role: "user", content: prompt)],
                                   schema: Projection.jsonSchema)
        return (prompt, stream)
    }

    /// Follow-up question in the same conversation. With `updateProjection`, Claude returns a new
    /// projection JSON; otherwise a prose answer.
    public func followUp(conversation: [ChatTurn], question: String, updateProjection: Bool) -> AsyncThrowingStream<AnthropicClient.StreamEvent, Error> {
        var messages = conversation.map(AnthropicClient.Message.init(turn:))
        let text = updateProjection
            ? question + "\n\nRe-run the full projection with this change and return the complete updated projection."
            : question + "\n\nAnswer in prose (markdown is fine). Keep it focused; reference numbers from the projection."
        messages.append(.init(role: "user", content: text))
        return client.stream(system: Self.systemPrompt, messages: messages,
                             schema: updateProjection ? Projection.jsonSchema : nil)
    }

    public static func parseProjection(_ text: String) throws -> Projection {
        guard let data = text.data(using: .utf8) else { throw AnthropicClient.ClaudeError.badOutput("empty") }
        do {
            return try JSONDecoder().decode(Projection.self, from: data)
        } catch {
            throw AnthropicClient.ClaudeError.badOutput("\(error)")
        }
    }

    /// Checks the arithmetic Claude was asked to keep. Returns human-readable warnings.
    public static func consistencyWarnings(_ p: Projection) -> [String] {
        var w: [String] = []
        let total = p.scenarios.reduce(0) { $0 + $1.probability }
        if abs(total - 100) > 1.5 { w.append(String(format: "Scenario probabilities sum to %.0f%%, not 100%%.", total)) }
        let weighted = p.scenarios.reduce(0) { $0 + $1.priceTarget * $1.probability / 100 }
        if total > 0, p.expectedPrice > 0, abs(weighted / (total / 100) - p.expectedPrice) / p.expectedPrice > 0.03 {
            w.append(String(format: "Expected price %.2f differs from the probability-weighted %.2f.", p.expectedPrice, weighted))
        }
        for s in p.scenarios where s.multipleType.uppercased().contains("P/E") && s.eps > 0 {
            let implied = s.eps * s.valuationMultiple
            if abs(implied - s.priceTarget) / max(s.priceTarget, 0.01) > 0.05 {
                w.append("\(s.name.capitalized) case: " + String(format: "EPS × multiple = %.2f but target is %.2f.", implied, s.priceTarget))
            }
        }
        return w
    }
}

import Foundation

// MARK: - Company snapshot (shared by the Hypothesis Creator, check-ins and reports)

public extension CompanyContext {
    /// Fetches a fresh snapshot. Profile and quote are required; everything else is best-effort.
    static func fetch(market: any MarketDataProvider, filings: any FilingsProvider, ticker: String,
                      includeAnalyst: Bool, newsDays: Int = 21) async throws -> CompanyContext {
        async let profile = market.profile(ticker)
        async let quote = market.quote(ticker)
        async let raw = optional { try await market.rawMetrics(ticker) }
        async let news = optional { try await market.news(ticker, days: newsDays) }
        async let years = optional { try await filings.annualFinancials(ticker) }
        async let analyst = optional { () async throws -> AnalystSummary? in
            guard includeAnalyst else { return nil }
            return try await market.analystSummary(ticker)
        }

        let p = try await profile
        let q = try await quote
        var metrics = ParameterRegistry.normalize(finnhubMetrics: await raw ?? [:], price: q.price)
        let fin = await years ?? []
        metrics.merge(FundamentalsCalculator.derivedValues(fin, marketCapUSD: p.marketCapMillions.map { $0 * 1e6 })) { current, _ in current }
        let headlines = (await news ?? []).prefix(15).map { "\(DateFormats.ymd.string(from: $0.date)): \($0.headline)" }
        let analystSummary = await analyst ?? nil
        return CompanyContext(profile: p, price: q.price, metrics: metrics, financials: Array(fin.suffix(6)),
                              headlines: headlines, analyst: analystSummary)
    }

    private static func optional<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

// MARK: - Check-ins

public struct CheckInReview: Codable, Hashable, Sendable {
    public struct Probabilities: Codable, Hashable, Sendable {
        public let bear: Double
        public let base: Double
        public let bull: Double
    }
    /// "on track" | "ahead" | "behind" | "at risk" | "invalidated"
    public let status: String
    public let summary: String
    public let whatChanged: [String]
    public let signpostsSeen: [String]
    public let invalidationSignalsSeen: [String]
    public let updatedBaseTarget: Double
    public let updatedProbabilities: Probabilities
    public let watchNext: [String]

    public static let statuses = ["on track", "ahead", "behind", "at risk", "invalidated"]

    public static var jsonSchema: [String: Any] {
        let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]
        let probs: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": ["bear": ["type": "number"], "base": ["type": "number"], "bull": ["type": "number"]],
            "required": ["bear", "base", "bull"],
        ]
        return [
            "type": "object", "additionalProperties": false,
            "properties": [
                "status": ["type": "string", "enum": statuses],
                "summary": ["type": "string"],
                "whatChanged": strings, "signpostsSeen": strings, "invalidationSignalsSeen": strings,
                "updatedBaseTarget": ["type": "number"],
                "updatedProbabilities": probs,
                "watchNext": strings,
            ],
            "required": ["status", "summary", "whatChanged", "signpostsSeen", "invalidationSignalsSeen",
                         "updatedBaseTarget", "updatedProbabilities", "watchNext"],
        ]
    }
}

public struct CheckIn: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var price: Double
    public var note: String
    public var review: CheckInReview?
    public var model: String?

    public init(id: UUID = UUID(), date: Date = Date(), price: Double, note: String = "", review: CheckInReview? = nil, model: String? = nil) {
        self.id = id
        self.date = date
        self.price = price
        self.note = note
        self.review = review
        self.model = model
    }
}

/// Where a saved hypothesis stands, computed locally.
public struct CheckInProgress: Hashable, Sendable {
    /// 0…1+ of the horizon elapsed.
    public let elapsed: Double
    public let returnSoFar: Double            // %
    /// Prices the bear / base / bull paths would be at today (geometric interpolation from the start price).
    public let pathToday: [String: Double]
    /// The scenario path today's price is closest to.
    public let nearestScenario: String?

    public init?(hypothesis h: SavedHypothesis, price: Double, now: Date = Date()) {
        guard let p = h.projection, h.context.price > 0, price > 0 else { return nil }
        let horizonDays = Double(max(1, p.horizonMonths)) * 30.4375
        elapsed = max(0, now.timeIntervalSince(h.createdAt) / 86_400 / horizonDays)
        returnSoFar = (price / h.context.price - 1) * 100
        let start = h.context.price, t = min(1, elapsed)
        var paths: [String: Double] = [:]
        for s in p.scenarios where s.priceTarget > 0 {
            paths[s.name.lowercased()] = start * pow(s.priceTarget / start, t)
        }
        pathToday = paths
        nearestScenario = paths.min { abs(log(price / $0.value)) < abs(log(price / $1.value)) }?.key
    }

    /// Points along each scenario's path for charting (fraction of horizon, price).
    public static func paths(for h: SavedHypothesis, steps: Int = 24) -> [(scenario: String, date: Date, price: Double)] {
        guard let p = h.projection, h.context.price > 0 else { return [] }
        let start = h.context.price
        let horizon = Double(max(1, p.horizonMonths)) * 30.4375 * 86_400
        var out: [(scenario: String, date: Date, price: Double)] = []
        for s in p.scenarios where s.priceTarget > 0 {
            for k in 0...steps {
                let t = Double(k) / Double(steps)
                out.append((s.name.lowercased(), h.createdAt.addingTimeInterval(horizon * t), start * pow(s.priceTarget / start, t)))
            }
        }
        return out
    }
}

public enum CheckInEngine {
    public static let systemPrompt = """
    You review a saved investment hypothesis against what has happened since, for a personal research \
    journal. Research and education only: never recommend buying or selling.

    Compare the original assumptions, scenarios, signposts and invalidation signals with today's data and \
    headlines. Be specific about what changed (price, fundamentals, macro, news) and whether it confirms or \
    contradicts the thesis. "ahead"/"behind" refer to the base-case path, adjusted for how much of the \
    horizon has elapsed. Only list signposts or invalidation signals you can actually see evidence of. \
    updatedProbabilities must sum to 100; updatedBaseTarget is for the original horizon end date. If data \
    is too thin to judge, say so in the summary and keep the probabilities close to the original.
    """

    public static func prompt(hypothesis h: SavedHypothesis, today: CompanyContext, progress: CheckInProgress?,
                              guidance: String? = nil) -> String {
        var s = "# Original hypothesis (\(DateFormats.ymd.string(from: h.createdAt)), horizon \(h.input.horizon.rawValue))\n"
        s += "Company: \(h.context.profile.name) (\(h.input.ticker)); price then: \(String(format: "%.2f", h.context.price))\n"
        if !h.input.thesis.isEmpty { s += "Thesis: \(h.input.thesis)\n" }
        let adjusted = h.input.macro.filter(\.isAdjusted)
        if !adjusted.isEmpty {
            s += "Macro assumptions: " + adjusted.map { "\($0.knob.name) \($0.knob.format($0.value))" }.joined(separator: "; ") + "\n"
        }
        if !h.input.tags.isEmpty { s += "Events expected: " + h.input.tags.map(\.name).joined(separator: ", ") + "\n" }
        if let p = h.projection {
            s += "\n## Original projection\n\(p.summary)\n"
            for sc in p.scenarios {
                s += "- \(sc.name): \(Int(sc.probability))% → \(String(format: "%.2f", sc.priceTarget)) (rev CAGR \(sc.revenueCAGR)%, op margin \(sc.operatingMargin)%, EPS \(sc.eps), \(sc.valuationMultiple)× \(sc.multipleType))\n"
            }
            s += "Signposts: " + p.signposts.joined(separator: "; ") + "\n"
            s += "Invalidation signals: " + p.invalidationSignals.joined(separator: "; ") + "\n"
        }
        if !h.killCriteria.isEmpty {
            let values = KillCriteria.values(metrics: today.metrics, price: today.price)
            s += "\n## The user's kill criteria (\"I'm wrong if…\")\n"
            for st in KillCriteria.evaluate(h.killCriteria, values: values) {
                let now = st.value.map { st.criterion.format($0) } ?? "no data"
                s += "- \(st.criterion.summary): now \(now) → \(st.state == .broken ? "BROKEN" : st.state == .holding ? "holding" : "unknown")"
                    + (st.criterion.note.isEmpty ? "" : " (\(st.criterion.note))") + "\n"
            }
        }
        s += "\n# Today (\(DateFormats.ymd.string(from: today.asOf)))\nPrice: \(String(format: "%.2f", today.price))\n"
        if let pr = progress {
            s += String(format: "Horizon elapsed: %.0f%%; return so far: %+.1f%%\n", pr.elapsed * 100, pr.returnSoFar)
            for (k, v) in pr.pathToday.sorted(by: { $0.key < $1.key }) { s += "Where the \(k) path would be today: \(String(format: "%.2f", v))\n" }
        }
        s += "\n## Metrics then → now\n"
        for def in ParameterRegistry.all {
            let then = h.context.metrics[def.id.rawValue], now = today.metrics[def.id.rawValue]
            guard then != nil || now != nil else { continue }
            s += "- \(def.name): \(then.map(def.unit.format) ?? "–") → \(now.map(def.unit.format) ?? "–")\n"
        }
        if let latest = today.financials.last, latest.fiscalYear > (h.context.financials.last?.fiscalYear ?? 0) {
            s += "\nNew annual report since: FY\(latest.fiscalYear) revenue \(latest.revenue.map { String(format: "%.0fM", $0 / 1e6) } ?? "–"), net income \(latest.netIncome.map { String(format: "%.0fM", $0 / 1e6) } ?? "–")\n"
        }
        if !today.headlines.isEmpty { s += "\n## Recent headlines\n" + today.headlines.map { "- \($0)" }.joined(separator: "\n") + "\n" }
        if let guidance, !guidance.isEmpty { s += "\n## Management guidance and how results compared with it\n" + guidance }
        s += "\nReview the hypothesis."
        return s
    }
}

// MARK: - Running a review (shared by the journal and the automatic monitor)

public extension CheckInEngine {
    /// Fetches today's data, asks Claude for a structured review and returns the check-in to append.
    static func review(_ h: SavedHypothesis, client: AnthropicClient, market: any MarketDataProvider,
                       filings: any FilingsProvider, note: String = "", guidance: String? = nil) async throws -> CheckIn {
        let today = try await CompanyContext.fetch(market: market, filings: filings, ticker: h.input.ticker,
                                                   includeAnalyst: false, newsDays: 60)
        let progress = CheckInProgress(hypothesis: h, price: today.price)
        var response: AnthropicClient.ClaudeResponse?
        for try await event in client.stream(system: systemPrompt,
                                             messages: [.init(role: "user", content: prompt(hypothesis: h, today: today, progress: progress, guidance: guidance))],
                                             schema: CheckInReview.jsonSchema, maxTokens: 16_000) {
            if case .done(let r) = event { response = r }
        }
        guard let r = response else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
        let review = try ResearchAssistant.decode(CheckInReview.self, from: r.text)
        return CheckIn(price: today.price, note: note, review: review, model: r.model)
    }

    /// Hypotheses due for an automatic review: last review (or creation) older than `everyDays`,
    /// with a projection, and not more than 90 days past their horizon.
    static func due(_ hypotheses: [SavedHypothesis], everyDays: Int, now: Date = Date()) -> [SavedHypothesis] {
        hypotheses.filter { h in
            guard let p = h.projection else { return false }
            let horizonEnd = h.createdAt.addingTimeInterval(Double(p.horizonMonths) * 30.4375 * 86_400)
            guard now < horizonEnd.addingTimeInterval(90 * 86_400) else { return false }
            let lastReview = h.checkIns.filter { $0.review != nil }.map(\.date).max() ?? h.createdAt
            return now.timeIntervalSince(lastReview) >= Double(everyDays) * 86_400
        }
        .sorted { ($0.checkIns.last?.date ?? $0.createdAt) < ($1.checkIns.last?.date ?? $1.createdAt) }
    }
}

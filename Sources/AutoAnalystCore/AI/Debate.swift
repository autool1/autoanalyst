import Foundation

/// Bull vs bear: two Claude analysts argue opposite sides from the same data, rebut each other, and a
/// judge distils the strongest point on each side and the questions that would settle it.
public struct DebateCase: Codable, Hashable, Sendable {
    public struct Argument: Codable, Hashable, Sendable {
        public let claim: String
        public let evidence: String
    }
    public let headline: String
    public let arguments: [Argument]
    public let whatWouldChangeMyMind: String

    public static var jsonSchema: [String: Any] {
        let arg: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": ["claim": ["type": "string"], "evidence": ["type": "string"]],
            "required": ["claim", "evidence"],
        ]
        return [
            "type": "object", "additionalProperties": false,
            "properties": ["headline": ["type": "string"], "arguments": ["type": "array", "items": arg],
                           "whatWouldChangeMyMind": ["type": "string"]],
            "required": ["headline", "arguments", "whatWouldChangeMyMind"],
        ]
    }
}

public struct DebateRebuttal: Codable, Hashable, Sendable {
    public struct Point: Codable, Hashable, Sendable {
        public let opponentClaim: String
        public let response: String
    }
    public let points: [Point]
    public let concession: String

    public static var jsonSchema: [String: Any] {
        let point: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": ["opponentClaim": ["type": "string"], "response": ["type": "string"]],
            "required": ["opponentClaim", "response"],
        ]
        return [
            "type": "object", "additionalProperties": false,
            "properties": ["points": ["type": "array", "items": point], "concession": ["type": "string"]],
            "required": ["points", "concession"],
        ]
    }
}

public struct DebateVerdict: Codable, Hashable, Sendable {
    public struct Crux: Codable, Hashable, Sendable {
        public let question: String
        public let whatToWatch: String
    }
    public let strongestBullPoint: String
    public let strongestBearPoint: String
    /// "leans bull" | "balanced" | "leans bear" — about the weight of evidence presented, not a recommendation.
    public let evidenceBalance: String
    public let balanceRationale: String
    public let cruxes: [Crux]
    public let blindSpots: [String]

    public static var jsonSchema: [String: Any] {
        let crux: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": ["question": ["type": "string"], "whatToWatch": ["type": "string"]],
            "required": ["question", "whatToWatch"],
        ]
        return [
            "type": "object", "additionalProperties": false,
            "properties": [
                "strongestBullPoint": ["type": "string"], "strongestBearPoint": ["type": "string"],
                "evidenceBalance": ["type": "string", "enum": ["leans bull", "balanced", "leans bear"]],
                "balanceRationale": ["type": "string"],
                "cruxes": ["type": "array", "items": crux],
                "blindSpots": ["type": "array", "items": ["type": "string"]],
            ],
            "required": ["strongestBullPoint", "strongestBearPoint", "evidenceBalance", "balanceRationale", "cruxes", "blindSpots"],
        ]
    }
}

public struct DebateResult: Codable, Hashable, Sendable {
    public var bull: DebateCase?
    public var bear: DebateCase?
    public var bullRebuttal: DebateRebuttal?
    public var bearRebuttal: DebateRebuttal?
    public var verdict: DebateVerdict?
    public init() {}
}

public enum DebateEvent: Sendable {
    case status(String)
    case updated(DebateResult)
}

public struct DebateEngine: Sendable {
    public let client: AnthropicClient
    public init(client: AnthropicClient) { self.client = client }

    static let common = """
    This is a structured debate inside a personal research app, for education. Never tell the user to buy, \
    sell or hold. Ground every argument in the data provided (cite the metric or fact) and be specific; \
    no generic platitudes. 4–6 arguments, strongest first.
    """

    static func sidePrompt(_ side: String) -> String {
        """
        You are the \(side) analyst. Make the strongest honest \(side) case for this company from the data. \
        Steelman, don't strawman: acknowledge the obvious counterpoint only where it sharpens your case. \
        \(common)
        """
    }

    static let rebuttalPrompt = """
    You are continuing a debate. Respond to your opponent's strongest claims point by point using the data, \
    and concede honestly where they are right. \(common)
    """

    static let judgePrompt = """
    You are a neutral moderator summarising a bull-vs-bear debate for a research journal. Identify the \
    single strongest point on each side, say which way the *evidence presented* leans (not a recommendation), \
    list the 2–4 cruxes that would settle the disagreement with what data or events to watch, and note \
    blind spots both sides missed. Never tell the user to buy, sell or hold.
    """

    public static func briefing(_ c: CompanyContext, thesis: String?) -> String {
        var s = "# \(c.profile.name) (\(c.profile.ticker))\nSector \(c.profile.sector ?? "?"), price \(String(format: "%.2f", c.price))\n"
        if let mc = c.profile.marketCapMillions { s += "Market cap \(ParameterUnit.millions.format(mc))\n" }
        s += "\n## Metrics\n"
        for d in ParameterRegistry.all { if let v = c.metrics[d.id.rawValue] { s += "- \(d.name): \(d.unit.format(v))\n" } }
        if !c.financials.isEmpty {
            s += "\n## Annual financials (USD millions)\nFY | revenue | gross profit | op. income | net income | FCF | cash | LT debt\n"
            func m(_ v: Double?) -> String { v.map { String(format: "%.0f", $0 / 1e6) } ?? "–" }
            for y in c.financials {
                s += "\(y.fiscalYear) | \(m(y.revenue)) | \(m(y.grossProfit)) | \(m(y.operatingIncome)) | \(m(y.netIncome)) | \(m(y.freeCashFlow)) | \(m(y.cash)) | \(m(y.longTermDebt))\n"
            }
        }
        if !c.headlines.isEmpty { s += "\n## Recent headlines\n" + c.headlines.map { "- \($0)" }.joined(separator: "\n") + "\n" }
        if let thesis, !thesis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            s += "\n## The user's thesis under debate\n\(thesis)\n"
        }
        return s
    }

    func structured<T: Decodable>(_ type: T.Type, system: String, prompt: String, schema: [String: Any]) async throws -> T {
        var response: AnthropicClient.ClaudeResponse?
        for try await e in client.stream(system: system, messages: [.init(role: "user", content: prompt)], schema: schema, maxTokens: 16_000) {
            if case .done(let r) = e { response = r }
        }
        guard let r = response else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
        return try ResearchAssistant.decode(T.self, from: r.text)
    }

    static func render(_ c: DebateCase) -> String {
        "Headline: \(c.headline)\n" + c.arguments.enumerated().map { "\($0.offset + 1). \($0.element.claim) — \($0.element.evidence)" }.joined(separator: "\n")
            + "\nWould change my mind: \(c.whatWouldChangeMyMind)"
    }

    static func render(_ r: DebateRebuttal) -> String {
        r.points.map { "On \"\($0.opponentClaim)\": \($0.response)" }.joined(separator: "\n") + "\nConcession: \(r.concession)"
    }

    public func run(context: CompanyContext, thesis: String?) -> AsyncThrowingStream<DebateEvent, Error> {
        let brief = Self.briefing(context, thesis: thesis)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var result = DebateResult()
                    continuation.yield(.status("Bull and bear are preparing their opening cases…"))
                    async let bull = structured(DebateCase.self, system: Self.sidePrompt("bull"), prompt: brief, schema: DebateCase.jsonSchema)
                    async let bear = structured(DebateCase.self, system: Self.sidePrompt("bear"), prompt: brief, schema: DebateCase.jsonSchema)
                    let (b1, b2) = try await (bull, bear)
                    result.bull = b1
                    result.bear = b2
                    continuation.yield(.updated(result))

                    continuation.yield(.status("Rebuttals…"))
                    let bullRebuttalPrompt = brief + "\n\n# Your opening (bull)\n" + Self.render(b1) + "\n\n# Opponent's opening (bear)\n" + Self.render(b2) + "\n\nRebut the bear."
                    let bearRebuttalPrompt = brief + "\n\n# Your opening (bear)\n" + Self.render(b2) + "\n\n# Opponent's opening (bull)\n" + Self.render(b1) + "\n\nRebut the bull."
                    async let r1 = structured(DebateRebuttal.self, system: Self.rebuttalPrompt, prompt: bullRebuttalPrompt, schema: DebateRebuttal.jsonSchema)
                    async let r2 = structured(DebateRebuttal.self, system: Self.rebuttalPrompt, prompt: bearRebuttalPrompt, schema: DebateRebuttal.jsonSchema)
                    let (rb1, rb2) = try await (r1, r2)
                    result.bullRebuttal = rb1
                    result.bearRebuttal = rb2
                    continuation.yield(.updated(result))

                    continuation.yield(.status("The moderator is weighing the arguments…"))
                    let transcript = brief + "\n\n# Bull opening\n" + Self.render(b1) + "\n\n# Bear opening\n" + Self.render(b2)
                        + "\n\n# Bull rebuttal\n" + Self.render(rb1) + "\n\n# Bear rebuttal\n" + Self.render(rb2)
                    result.verdict = try await structured(DebateVerdict.self, system: Self.judgePrompt, prompt: transcript, schema: DebateVerdict.jsonSchema)
                    continuation.yield(.updated(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public static func markdown(_ r: DebateResult, company: String) -> String {
        var s = "# Bull vs bear: \(company)\n\n_Research and education only. Not financial advice._\n\n"
        if let v = r.verdict {
            s += "## Moderator\n\n**Evidence \(v.evidenceBalance).** \(v.balanceRationale)\n\n"
            s += "- Strongest bull point: \(v.strongestBullPoint)\n- Strongest bear point: \(v.strongestBearPoint)\n\n"
            s += "### Cruxes\n\n" + v.cruxes.map { "- \($0.question) — watch: \($0.whatToWatch)" }.joined(separator: "\n") + "\n\n"
            if !v.blindSpots.isEmpty { s += "### Blind spots\n\n" + v.blindSpots.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
        }
        for (title, c) in [("Bull case", r.bull), ("Bear case", r.bear)] {
            guard let c else { continue }
            s += "## \(title): \(c.headline)\n\n" + c.arguments.map { "- **\($0.claim)** \($0.evidence)" }.joined(separator: "\n")
            s += "\n\n_Would change my mind:_ \(c.whatWouldChangeMyMind)\n\n"
        }
        for (title, rb) in [("Bull rebuttal", r.bullRebuttal), ("Bear rebuttal", r.bearRebuttal)] {
            guard let rb else { continue }
            s += "## \(title)\n\n" + rb.points.map { "- On \"\($0.opponentClaim)\": \($0.response)" }.joined(separator: "\n")
            s += "\n\n_Concedes:_ \(rb.concession)\n\n"
        }
        return s
    }
}

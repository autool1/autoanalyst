import Foundation

// MARK: - Thesis → screener sliders

/// Claude's translation of a plain-English investing thesis into screener criteria.
public struct ProfileDraft: Codable, Hashable, Sendable {
    public struct DraftCriterion: Codable, Hashable, Sendable {
        public let parameter: String
        public let lower: Double
        public let upper: Double
        public let weight: Int
        public let mustHave: Bool
        public let sectorRelative: Bool
        public let why: String
    }
    public let name: String
    public let summary: String
    public let criteria: [DraftCriterion]
    public let sectors: [String]
    public let countries: [String]
    /// Parts of the thesis that can't be expressed with the available data.
    public let notScreenable: [String]
}

public enum ProfileBuilder {
    public static let systemPrompt = """
    You turn an investor's plain-English idea into a stock-screener profile for a research app. \
    Choose 3–10 criteria from the parameter catalogue you are given, using each parameter's own units and \
    slider bounds. To leave one side of a range open, use the slider bound itself.

    Rules:
    - Use only parameter ids from the catalogue. Never screen on analyst ratings or price targets: the app \
      deliberately keeps those out of screening.
    - weight 1–5 reflects how central the criterion is to the idea; mustHave only for explicit hard \
      requirements ("must pay a dividend", "no losses").
    - sectorRelative = true when the idea is relative to peers ("cheap for its industry"); then lower/upper \
      are percentiles 0–100 within the sector, where 100 = highest value.
    - Pick sector and country names only from the lists given; leave the lists empty for "any".
    - Put anything you cannot express with the catalogue (management quality, moats, specific products, \
      analyst opinions) in notScreenable, briefly.
    - "why" is one short sentence linking the criterion to the idea.
    """

    public static func catalogue() -> String {
        ParameterRegistry.all.filter { $0.source.isScreenableNow }.map { d in
            "- \(d.id.rawValue): \(d.name) [\(d.unit)] bounds \(fmt(d.bounds.lowerBound))…\(fmt(d.bounds.upperBound))" +
                (d.help.isEmpty ? "" : " — \(d.help)")
        }.joined(separator: "\n")
    }

    public static func userPrompt(idea: String, sectors: [String], countries: [String]) -> String {
        """
        # Parameter catalogue (id: name [unit] bounds)
        \(catalogue())

        # Sectors in the universe
        \(sectors.isEmpty ? "(none synced yet)" : sectors.joined(separator: ", "))

        # Countries in the universe
        \(countries.isEmpty ? "(none synced yet)" : countries.joined(separator: ", "))

        # The idea
        \(idea.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }

    public static var jsonSchema: [String: Any] {
        let ids = ParameterRegistry.all.filter { $0.source.isScreenableNow }.map(\.id.rawValue)
        let criterion: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": [
                "parameter": ["type": "string", "enum": ids],
                "lower": ["type": "number"], "upper": ["type": "number"],
                "weight": ["type": "integer"], "mustHave": ["type": "boolean"],
                "sectorRelative": ["type": "boolean"], "why": ["type": "string"],
            ],
            "required": ["parameter", "lower", "upper", "weight", "mustHave", "sectorRelative", "why"],
        ]
        let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]
        return [
            "type": "object", "additionalProperties": false,
            "properties": [
                "name": ["type": "string"], "summary": ["type": "string"],
                "criteria": ["type": "array", "items": criterion],
                "sectors": strings, "countries": strings, "notScreenable": strings,
            ],
            "required": ["name", "summary", "criteria", "sectors", "countries", "notScreenable"],
        ]
    }

    /// Validates and clamps a draft into a profile the screener can run.
    public static func profile(from draft: ProfileDraft, knownSectors: Set<String>, knownCountries: Set<String>) -> ThesisProfile {
        var seen: Set<ParameterID> = []
        var criteria: [Criterion] = []
        for c in draft.criteria {
            guard let id = ParameterID(rawValue: c.parameter), id.definition.source.isScreenableNow, !seen.contains(id) else { continue }
            seen.insert(id)
            let mode: CriterionMode = c.sectorRelative ? .sectorPercentile : .absolute
            let bounds: ClosedRange<Double> = mode == .sectorPercentile ? 0.0...100.0 : id.definition.bounds
            var lo = min(c.lower, c.upper), hi = max(c.lower, c.upper)
            lo = min(max(lo, bounds.lowerBound), bounds.upperBound)
            hi = min(max(hi, bounds.lowerBound), bounds.upperBound)
            if lo == hi { hi = min(bounds.upperBound, lo + (bounds.upperBound - bounds.lowerBound) * 0.05) }
            criteria.append(Criterion(parameter: id, lower: lo, upper: hi, weight: min(5, max(0, c.weight)),
                                      mustHave: c.mustHave, mode: mode))
        }
        let notes = ([draft.summary] + draft.criteria.map { "• \($0.parameter): \($0.why)" } +
                     (draft.notScreenable.isEmpty ? [] : ["Not screenable: " + draft.notScreenable.joined(separator: "; ")]))
            .joined(separator: "\n")
        let filters = CategoricalFilters(sectors: Set(draft.sectors.filter(knownSectors.contains)),
                                         countries: Set(draft.countries.filter(knownCountries.contains)))
        return ThesisProfile(name: draft.name, notes: notes, criteria: criteria, filters: filters)
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v) }
}

// MARK: - Macro scenario presets

public struct MacroPreset: Identifiable, Hashable, Sendable {
    public enum Change: Hashable, Sendable {
        case set(Double)
        /// Added to today's value (or the knob's fallback when no live value).
        case shift(Double)
        /// Multiplies today's value (e.g. 1.4 = +40 %).
        case scale(Double)
    }
    public var id: String { name }
    public let name: String
    public let description: String
    public let changes: [MacroKnob: Change]
    public let tags: [String]

    /// Applies the preset to the current sliders, starting from baselines (not from earlier edits).
    public func apply(to assumptions: [MacroAssumption]) -> [MacroAssumption] {
        assumptions.map { a in
            var out = a
            let base = a.baseline ?? a.knob.fallbackValue
            switch changes[a.knob] {
            case .set(let v)?: out.value = v
            case .shift(let d)?: out.value = base + d
            case .scale(let f)?: out.value = base * f
            case nil: out.value = base
            }
            let r = a.knob.range
            out.value = min(max((out.value / a.knob.step).rounded() * a.knob.step, r.lowerBound), r.upperBound)
            return out
        }
    }

    public static let all: [MacroPreset] = [
        MacroPreset(name: "Soft landing", description: "Inflation eases toward target, gradual cuts, growth slows but stays positive.",
                    changes: [.fedFunds: .shift(-1), .cpiInflation: .set(2.3), .unemployment: .shift(0.3), .realGDPGrowth: .set(1.8),
                              .payrolls: .set(120), .vix: .set(15), .highYieldSpread: .shift(-0.3)],
                    tags: []),
        MacroPreset(name: "Recession", description: "Demand contracts, unemployment rises, aggressive cuts, credit spreads blow out.",
                    changes: [.fedFunds: .shift(-2.5), .treasury10Y: .shift(-1.2), .curve2s10s: .shift(1), .cpiInflation: .set(1.8),
                              .unemployment: .shift(2.5), .payrolls: .set(-150), .realGDPGrowth: .set(-1.5), .consumerSpendingGrowth: .set(-1),
                              .highYieldSpread: .set(7.5), .vix: .set(35), .wtiOil: .scale(0.7), .copper: .scale(0.8)],
                    tags: ["Recession"]),
        MacroPreset(name: "Stagflation", description: "Sticky high inflation with weak growth; the Fed can't cut.",
                    changes: [.fedFunds: .shift(0.75), .treasury10Y: .shift(1), .cpiInflation: .set(6), .unemployment: .shift(1.5),
                              .realGDPGrowth: .set(0), .consumerSpendingGrowth: .set(-0.5), .wtiOil: .scale(1.4),
                              .highYieldSpread: .shift(1.5), .vix: .set(28), .gold: .scale(1.25)],
                    tags: []),
        MacroPreset(name: "Reflation boom", description: "Strong growth and jobs, rising yields and commodities, tight credit spreads.",
                    changes: [.treasury10Y: .shift(0.8), .curve2s10s: .shift(0.5), .cpiInflation: .set(3.5), .unemployment: .shift(-0.4),
                              .payrolls: .set(300), .realGDPGrowth: .set(3.5), .consumerSpendingGrowth: .set(3.5),
                              .copper: .scale(1.3), .wtiOil: .scale(1.2), .highYieldSpread: .shift(-0.5), .vix: .set(13)],
                    tags: []),
        MacroPreset(name: "Rate-cut cycle", description: "Fed cuts 150bp, curve steepens, dollar weakens.",
                    changes: [.fedFunds: .shift(-1.5), .treasury10Y: .shift(-0.4), .curve2s10s: .shift(0.9), .dollarIndexChange: .set(-6)],
                    tags: ["Fed rate cut"]),
        MacroPreset(name: "Oil shock", description: "Supply disruption sends crude sharply higher; inflation and costs rise.",
                    changes: [.wtiOil: .scale(1.8), .natGas: .scale(1.5), .cpiInflation: .shift(1.5), .realGDPGrowth: .shift(-1),
                              .consumerSpendingGrowth: .shift(-1), .vix: .set(30)],
                    tags: ["Geopolitical escalation"]),
        MacroPreset(name: "Credit crunch", description: "Lending tightens, spreads widen, small and leveraged firms are squeezed.",
                    changes: [.highYieldSpread: .set(8), .vix: .set(32), .fedFunds: .shift(-1), .realGDPGrowth: .shift(-1.5),
                              .unemployment: .shift(1)],
                    tags: []),
        MacroPreset(name: "Strong dollar & tariffs", description: "Trade barriers rise and the dollar strengthens, hurting exporters and importers' margins.",
                    changes: [.tariffLevel: .set(20), .dollarIndexChange: .set(10), .cpiInflation: .shift(0.8), .realGDPGrowth: .shift(-0.7),
                              .copper: .scale(0.9)],
                    tags: ["New tariffs"]),
    ]
}

// MARK: - Scenario across the watchlist

public struct CompanyBrief: Codable, Hashable, Sendable {
    public let ticker: String
    public let name: String
    public let sector: String?
    public let price: Double?
    public let metrics: [String: Double]

    public init(ticker: String, name: String, sector: String?, price: Double?, metrics: [String: Double]) {
        self.ticker = ticker
        self.name = name
        self.sector = sector
        self.price = price
        self.metrics = metrics
    }

    static let keyParameters: [ParameterID] = [
        .marketCap, .peTTM, .forwardPE, .evToEBITDA, .fcfYield, .dividendYield, .revenueGrowthYoY, .revenueGrowth3Y,
        .grossMargin, .operatingMargin, .netMargin, .roe, .debtToEquity, .interestCoverage, .beta, .return52W,
    ]

    var line: String {
        var s = "\(ticker) — \(name) | sector: \(sector ?? "?") | price: \(price.map { String(format: "%.2f", $0) } ?? "?")"
        for p in Self.keyParameters {
            if let v = metrics[p.rawValue] { s += " | \(p.definition.name): \(p.definition.unit.format(v))" }
        }
        return s
    }
}

public struct WatchlistScenarioResult: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable, Identifiable {
        public var id: String { ticker }
        public let ticker: String
        public let exposure: String          // "beneficiary" | "neutral" | "hurt"
        public let bearReturnPercent: Double
        public let baseReturnPercent: Double
        public let bullReturnPercent: Double
        public let confidence: String        // "low" | "medium" | "high"
        public let keyDriver: String
        public let rationale: String
    }
    public let scenarioSummary: String
    public let rows: [Row]
    public let portfolioObservations: [String]

    public static var jsonSchema: [String: Any] {
        let row: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": [
                "ticker": ["type": "string"],
                "exposure": ["type": "string", "enum": ["beneficiary", "neutral", "hurt"]],
                "bearReturnPercent": ["type": "number"], "baseReturnPercent": ["type": "number"], "bullReturnPercent": ["type": "number"],
                "confidence": ["type": "string", "enum": ["low", "medium", "high"]],
                "keyDriver": ["type": "string"], "rationale": ["type": "string"],
            ],
            "required": ["ticker", "exposure", "bearReturnPercent", "baseReturnPercent", "bullReturnPercent", "confidence",
                         "keyDriver", "rationale"],
        ]
        return [
            "type": "object", "additionalProperties": false,
            "properties": [
                "scenarioSummary": ["type": "string"],
                "rows": ["type": "array", "items": row],
                "portfolioObservations": ["type": "array", "items": ["type": "string"]],
            ],
            "required": ["scenarioSummary", "rows", "portfolioObservations"],
        ]
    }
}

public struct ResearchAssistant: Sendable {
    public let client: AnthropicClient
    public init(client: AnthropicClient) { self.client = client }

    public func draftProfile(idea: String, sectors: [String], countries: [String]) -> AsyncThrowingStream<AnthropicClient.StreamEvent, Error> {
        client.stream(system: ProfileBuilder.systemPrompt,
                      messages: [.init(role: "user", content: ProfileBuilder.userPrompt(idea: idea, sectors: sectors, countries: countries))],
                      schema: ProfileBuilder.jsonSchema, maxTokens: 16_000)
    }

    public static let scenarioSystemPrompt = """
    You compare how a macro scenario would affect several listed companies over a horizon, for a personal \
    research app. Research and education only: never recommend buying or selling.

    For each company, reason from its business model and the metrics given: rate sensitivity (leverage, \
    duration of cash flows, valuation multiple), demand cyclicality, input costs and pricing power, foreign \
    revenue and the dollar, credit needs. Give bear / base / bull total-return estimates in percent for the \
    horizon *under this scenario* (bear and bull are the plausible range within the scenario, not other \
    scenarios). Keep relative ordering coherent across companies. Use confidence "low" when the metrics are \
    thin or the company is hard to read. Return one row per company, using the tickers exactly as given.
    """

    public static func scenarioPrompt(input: HypothesisInput, companies: [CompanyBrief]) -> String {
        var s = "# Horizon\n\(input.horizon.rawValue)\n\n# Macro scenario\n"
        for a in input.macro {
            let base = a.baseline.map { " (today: \(a.knob.format($0)))" } ?? ""
            s += "- \(a.knob.name): \(a.knob.format(a.value))\(base)\(a.isAdjusted ? "  ← changed" : "")\n"
        }
        if !input.tags.isEmpty {
            s += "\n# Events\n"
            for t in input.tags {
                s += "- \(t.name)" + (t.probability.map { ", probability \(Int($0))%" } ?? "") + (t.timing.isEmpty ? "" : ", timing: \(t.timing)") + "\n"
            }
        }
        let thesis = input.thesis.trimmingCharacters(in: .whitespacesAndNewlines)
        if !thesis.isEmpty { s += "\n# The user's thesis / scenario narrative\n\(thesis)\n" }
        s += "\n# Companies\n" + companies.map(\.line).joined(separator: "\n")
        s += "\n\nAssess each company under this scenario."
        return s
    }

    public func scenarioAcross(input: HypothesisInput, companies: [CompanyBrief]) -> AsyncThrowingStream<AnthropicClient.StreamEvent, Error> {
        client.stream(system: Self.scenarioSystemPrompt,
                      messages: [.init(role: "user", content: Self.scenarioPrompt(input: input, companies: companies))],
                      schema: WatchlistScenarioResult.jsonSchema, maxTokens: 32_000)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        guard let data = text.data(using: .utf8) else { throw AnthropicClient.ClaudeError.badOutput("empty") }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw AnthropicClient.ClaudeError.badOutput("\(error)") }
    }
}

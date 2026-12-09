import Foundation

// MARK: - Inputs

public enum Horizon: String, CaseIterable, Codable, Sendable, Identifiable {
    case sixMonths = "6 months", oneYear = "1 year", twoYears = "2 years", threeYears = "3 years", fiveYears = "5 years"
    public var id: String { rawValue }
    public var months: Int {
        switch self {
        case .sixMonths: return 6
        case .oneYear: return 12
        case .twoYears: return 24
        case .threeYears: return 36
        case .fiveYears: return 60
        }
    }
}

/// A macro slider in the Hypothesis Creator.
public enum MacroKnob: String, CaseIterable, Codable, Sendable, Identifiable {
    case fedFunds, treasury10Y, curve2s10s, cpiInflation, unemployment, payrolls, realGDPGrowth
    case consumerSpendingGrowth, dollarIndexChange, highYieldSpread, vix
    case wtiOil, natGas, copper, gold, corporateTaxChange, tariffLevel

    public var id: String { rawValue }

    public enum Category: String, CaseIterable, Sendable { case rates = "Rates", economy = "Economy & jobs", markets = "Markets & credit", commodities = "Commodities", policy = "Policy" }

    public var category: Category {
        switch self {
        case .fedFunds, .treasury10Y, .curve2s10s: return .rates
        case .cpiInflation, .unemployment, .payrolls, .realGDPGrowth, .consumerSpendingGrowth: return .economy
        case .dollarIndexChange, .highYieldSpread, .vix: return .markets
        case .wtiOil, .natGas, .copper, .gold: return .commodities
        case .corporateTaxChange, .tariffLevel: return .policy
        }
    }

    public var name: String {
        switch self {
        case .fedFunds: return "Fed funds rate"
        case .treasury10Y: return "10Y Treasury yield"
        case .curve2s10s: return "2s10s curve"
        case .cpiInflation: return "CPI inflation (YoY)"
        case .unemployment: return "Unemployment rate"
        case .payrolls: return "Monthly payroll gains"
        case .realGDPGrowth: return "Real GDP growth"
        case .consumerSpendingGrowth: return "Real consumer spending growth"
        case .dollarIndexChange: return "US dollar (change vs today)"
        case .highYieldSpread: return "High-yield credit spread"
        case .vix: return "VIX"
        case .wtiOil: return "WTI oil"
        case .natGas: return "Natural gas (Henry Hub)"
        case .copper: return "Copper"
        case .gold: return "Gold"
        case .corporateTaxChange: return "Corporate tax rate change"
        case .tariffLevel: return "Average US tariff rate"
        }
    }

    public var unit: String {
        switch self {
        case .fedFunds, .treasury10Y, .cpiInflation, .unemployment, .realGDPGrowth, .consumerSpendingGrowth,
             .dollarIndexChange, .tariffLevel: return "%"
        case .curve2s10s, .highYieldSpread, .corporateTaxChange: return "pp"
        case .payrolls: return "k/mo"
        case .vix: return ""
        case .wtiOil: return "$/bbl"
        case .natGas: return "$/MMBtu"
        case .copper: return "$/t"
        case .gold: return "$/oz"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .fedFunds: return 0...8
        case .treasury10Y: return 0...8
        case .curve2s10s: return -2...3
        case .cpiInflation: return -2...10
        case .unemployment: return 2...12
        case .payrolls: return -500...600
        case .realGDPGrowth: return -6...8
        case .consumerSpendingGrowth: return -6...8
        case .dollarIndexChange: return -25...25
        case .highYieldSpread: return 1...12
        case .vix: return 9...80
        case .wtiOil: return 20...200
        case .natGas: return 1...15
        case .copper: return 4_000...16_000
        case .gold: return 1_000...8_000
        case .corporateTaxChange: return -10...10
        case .tariffLevel: return 0...40
        }
    }

    public var step: Double {
        switch self {
        case .fedFunds: return 0.25
        case .payrolls: return 10
        case .vix: return 1
        case .wtiOil: return 1
        case .copper: return 100
        case .gold: return 50
        case .corporateTaxChange, .tariffLevel, .dollarIndexChange: return 0.5
        default: return 0.1
        }
    }

    /// The FRED series that provides today's baseline, if any.
    public var series: MacroSeries? {
        switch self {
        case .fedFunds: return .fedFunds
        case .treasury10Y: return .treasury10Y
        case .curve2s10s: return .curve2s10s
        case .cpiInflation: return .cpiInflation
        case .unemployment: return .unemployment
        case .payrolls: return .payrolls
        case .realGDPGrowth: return .realGDPGrowth
        case .highYieldSpread: return .highYieldSpread
        case .vix: return .vix
        case .wtiOil: return .wtiOil
        case .natGas: return .natGas
        case .copper: return .copper
        default: return nil
        }
    }

    /// Starting value when no live baseline is available.
    public var fallbackValue: Double {
        switch self {
        case .consumerSpendingGrowth: return 2.0
        case .dollarIndexChange, .corporateTaxChange: return 0
        case .gold: return 4_000
        case .tariffLevel: return 12
        default: return (range.lowerBound + range.upperBound) / 2
        }
    }

    public func format(_ v: Double) -> String {
        switch self {
        case .payrolls: return String(format: "%+.0f", v) + unit
        case .copper, .gold: return String(format: "%.0f ", v) + unit
        case .dollarIndexChange, .corporateTaxChange: return String(format: "%+.1f", v) + unit
        case .vix: return String(format: "%.0f", v)
        case .wtiOil, .natGas: return String(format: "%.1f ", v) + unit
        default: return String(format: "%.2f", v) + unit
        }
    }
}

public struct MacroAssumption: Codable, Hashable, Sendable, Identifiable {
    public var id: MacroKnob { knob }
    public var knob: MacroKnob
    public var value: Double
    /// Today's value (from FRED) if known.
    public var baseline: Double?

    public init(knob: MacroKnob, value: Double, baseline: Double?) {
        self.knob = knob
        self.value = value
        self.baseline = baseline
    }

    public var isAdjusted: Bool {
        guard let baseline else { return value != knob.fallbackValue }
        return abs(value - baseline) > knob.step / 2
    }
}

public struct EventTag: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// 0–100, nil = unspecified.
    public var probability: Double?
    /// Free text, e.g. "H2 2027".
    public var timing: String

    public init(id: UUID = UUID(), name: String, probability: Double? = nil, timing: String = "") {
        self.id = id
        self.name = name
        self.probability = probability
        self.timing = timing
    }

    public static let presets = [
        "Recession", "Soft landing", "Stagflation", "Fed cutting cycle", "Fed hiking cycle", "Tariff escalation",
        "Trade deal", "China stimulus", "AI capex boom", "AI capex slowdown", "Oil supply shock", "Banking stress",
        "Election outcome", "Major product launch", "M&A target", "Activist stake", "Regulatory approval",
        "Regulatory setback", "Litigation outcome", "CEO change", "Share buyback expansion", "Dividend cut",
    ]
}

/// Optional company-specific overrides in the Hypothesis Creator.
public struct CompanyOverrides: Codable, Hashable, Sendable {
    public var revenueGrowth: Double?
    public var operatingMargin: Double?
    public var exitMultiple: Double?
    public var buybackRate: Double?

    public init(revenueGrowth: Double? = nil, operatingMargin: Double? = nil, exitMultiple: Double? = nil, buybackRate: Double? = nil) {
        self.revenueGrowth = revenueGrowth
        self.operatingMargin = operatingMargin
        self.exitMultiple = exitMultiple
        self.buybackRate = buybackRate
    }

    public var isEmpty: Bool { revenueGrowth == nil && operatingMargin == nil && exitMultiple == nil && buybackRate == nil }
}

public struct HypothesisInput: Codable, Hashable, Sendable {
    public var ticker: String
    public var thesis: String
    public var horizon: Horizon
    public var macro: [MacroAssumption]
    public var tags: [EventTag]
    public var overrides: CompanyOverrides
    /// Off by default so the projection is formed independently of analyst opinion.
    public var includeAnalystConsensus: Bool

    public init(ticker: String = "", thesis: String = "", horizon: Horizon = .oneYear, macro: [MacroAssumption] = [],
                tags: [EventTag] = [], overrides: CompanyOverrides = .init(), includeAnalystConsensus: Bool = false) {
        self.ticker = ticker
        self.thesis = thesis
        self.horizon = horizon
        self.macro = macro
        self.tags = tags
        self.overrides = overrides
        self.includeAnalystConsensus = includeAnalystConsensus
    }
}

/// Data snapshot sent to Claude, stored with the hypothesis so it can be revisited later.
public struct CompanyContext: Codable, Hashable, Sendable {
    public var profile: CompanyProfile
    public var price: Double
    public var asOf: Date
    public var metrics: [String: Double]
    public var financials: [AnnualFinancials]
    public var headlines: [String]
    public var analyst: AnalystSummary?

    public init(profile: CompanyProfile, price: Double, asOf: Date = Date(), metrics: [String: Double],
                financials: [AnnualFinancials], headlines: [String], analyst: AnalystSummary?) {
        self.profile = profile
        self.price = price
        self.asOf = asOf
        self.metrics = metrics
        self.financials = financials
        self.headlines = headlines
        self.analyst = analyst
    }
}

// MARK: - Output

public struct Scenario: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    /// "bear", "base" or "bull".
    public let name: String
    /// Percent, the three scenarios sum to 100.
    public let probability: Double
    public let priceTarget: Double
    public let revenueCAGR: Double
    public let operatingMargin: Double
    public let eps: Double
    public let valuationMultiple: Double
    public let multipleType: String
    public let narrative: String

    public init(name: String, probability: Double, priceTarget: Double, revenueCAGR: Double, operatingMargin: Double, eps: Double,
                valuationMultiple: Double, multipleType: String, narrative: String) {
        self.name = name
        self.probability = probability
        self.priceTarget = priceTarget
        self.revenueCAGR = revenueCAGR
        self.operatingMargin = operatingMargin
        self.eps = eps
        self.valuationMultiple = valuationMultiple
        self.multipleType = multipleType
        self.narrative = narrative
    }
}

public struct Sensitivity: Codable, Hashable, Sendable, Identifiable {
    public var id: String { variable + change }
    public let variable: String
    public let change: String
    public let priceImpactPercent: Double
    public let explanation: String
}

public struct Projection: Codable, Hashable, Sendable {
    public let summary: String
    public let currentPrice: Double
    public let horizonMonths: Int
    public let scenarios: [Scenario]
    public let expectedPrice: Double
    public let sensitivities: [Sensitivity]
    public let keyDrivers: [String]
    public let risks: [String]
    public let invalidationSignals: [String]
    public let signposts: [String]
    public let dataGaps: [String]
    /// "low", "medium" or "high".
    public let confidence: String
    public let confidenceRationale: String

    public init(summary: String, currentPrice: Double, horizonMonths: Int, scenarios: [Scenario], expectedPrice: Double,
                sensitivities: [Sensitivity], keyDrivers: [String], risks: [String], invalidationSignals: [String],
                signposts: [String], dataGaps: [String], confidence: String, confidenceRationale: String) {
        self.summary = summary
        self.currentPrice = currentPrice
        self.horizonMonths = horizonMonths
        self.scenarios = scenarios
        self.expectedPrice = expectedPrice
        self.sensitivities = sensitivities
        self.keyDrivers = keyDrivers
        self.risks = risks
        self.invalidationSignals = invalidationSignals
        self.signposts = signposts
        self.dataGaps = dataGaps
        self.confidence = confidence
        self.confidenceRationale = confidenceRationale
    }

    public func scenario(_ name: String) -> Scenario? { scenarios.first { $0.name.lowercased() == name } }

    public var expectedReturnPercent: Double { currentPrice > 0 ? (expectedPrice / currentPrice - 1) * 100 : 0 }

    /// JSON schema for structured outputs: every object closed, every field required,
    /// no numeric constraints (not supported by structured outputs).
    public static var jsonSchema: [String: Any] {
        func obj(_ props: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": props, "required": Array(props.keys).sorted(), "additionalProperties": false]
        }
        let str: [String: Any] = ["type": "string"]
        let num: [String: Any] = ["type": "number"]
        let strList: [String: Any] = ["type": "array", "items": str]
        let scenario = obj([
            "name": ["type": "string", "enum": ["bear", "base", "bull"]],
            "probability": num, "priceTarget": num, "revenueCAGR": num, "operatingMargin": num,
            "eps": num, "valuationMultiple": num, "multipleType": str, "narrative": str,
        ])
        let sensitivity = obj(["variable": str, "change": str, "priceImpactPercent": num, "explanation": str])
        return obj([
            "summary": str, "currentPrice": num, "horizonMonths": ["type": "integer"],
            "scenarios": ["type": "array", "items": scenario],
            "expectedPrice": num,
            "sensitivities": ["type": "array", "items": sensitivity],
            "keyDrivers": strList, "risks": strList, "invalidationSignals": strList, "signposts": strList,
            "dataGaps": strList,
            "confidence": ["type": "string", "enum": ["low", "medium", "high"]],
            "confidenceRationale": str,
        ])
    }
}

// MARK: - Saved hypothesis (journal)

public struct ChatTurn: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var role: String          // "user" | "assistant"
    /// What the UI shows.
    public var displayText: String
    /// Exact content blocks as JSON (assistant turns are replayed unchanged, thinking blocks included).
    public var contentJSON: String
    public var date: Date

    public init(id: UUID = UUID(), role: String, displayText: String, contentJSON: String, date: Date = Date()) {
        self.id = id
        self.role = role
        self.displayText = displayText
        self.contentJSON = contentJSON
        self.date = date
    }
}

public struct SavedHypothesis: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var input: HypothesisInput
    public var context: CompanyContext
    public var projection: Projection?
    public var conversation: [ChatTurn]
    public var model: String
    public var checkIns: [CheckIn]
    /// "I'm wrong if…" rules the monitor checks on every pass.
    public var killCriteria: [KillCriterion]

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), input: HypothesisInput,
                context: CompanyContext, projection: Projection?, conversation: [ChatTurn], model: String,
                checkIns: [CheckIn] = [], killCriteria: [KillCriterion] = []) {
        self.checkIns = checkIns
        self.killCriteria = killCriteria
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.input = input
        self.context = context
        self.projection = projection
        self.conversation = conversation
        self.model = model
    }

    enum CodingKeys: String, CodingKey {
        case id, title, createdAt, input, context, projection, conversation, model, checkIns, killCriteria
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        input = try c.decode(HypothesisInput.self, forKey: .input)
        context = try c.decode(CompanyContext.self, forKey: .context)
        projection = try c.decodeIfPresent(Projection.self, forKey: .projection)
        conversation = try c.decodeIfPresent([ChatTurn].self, forKey: .conversation) ?? []
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        // Added after the first release: older journals have no check-ins.
        checkIns = try c.decodeIfPresent([CheckIn].self, forKey: .checkIns) ?? []
        killCriteria = try c.decodeIfPresent([KillCriterion].self, forKey: .killCriteria) ?? []
    }
}

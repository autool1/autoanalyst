import Foundation

/// An explicit "I'm wrong if…" rule attached to a saved hypothesis, e.g. "gross margin falls below 40%".
/// The monitor checks these on every pass and raises an alert when one breaks.
public struct KillCriterion: Codable, Hashable, Sendable, Identifiable {
    public enum Comparison: String, Codable, CaseIterable, Sendable, Identifiable {
        case below = "falls below"
        case above = "rises above"
        public var id: String { rawValue }
    }

    /// Metric key for the share price (everything else is a `ParameterID` raw value).
    public static let priceKey = "price"

    public var id: UUID
    /// `KillCriterion.priceKey` or a `ParameterID` raw value.
    public var metric: String
    public var comparison: Comparison
    public var threshold: Double
    /// Why this would mean the thesis is wrong (optional).
    public var note: String
    /// When the monitor first saw it broken (kept for the thesis scorecard).
    public var firstBrokenAt: Date?

    public init(id: UUID = UUID(), metric: String, comparison: Comparison, threshold: Double, note: String = "",
                firstBrokenAt: Date? = nil) {
        self.firstBrokenAt = firstBrokenAt
        self.id = id
        self.metric = metric
        self.comparison = comparison
        self.threshold = threshold
        self.note = note
    }

    public var parameter: ParameterID? { ParameterID(rawValue: metric) }

    public var metricName: String {
        metric == Self.priceKey ? "Price" : parameter?.definition.name ?? metric
    }

    public func format(_ v: Double) -> String {
        if metric == Self.priceKey { return String(format: "%.2f", v) }
        return parameter?.definition.unit.format(v) ?? String(format: "%.2f", v)
    }

    public var summary: String { "\(metricName) \(comparison.rawValue) \(format(threshold))" }

    public func isBroken(by value: Double) -> Bool {
        comparison == .below ? value < threshold : value > threshold
    }
}

public struct KillCriterionStatus: Hashable, Sendable, Identifiable {
    public enum State: String, Sendable {
        case holding, broken, noData
    }

    public var id: UUID { criterion.id }
    public let criterion: KillCriterion
    public let value: Double?
    public let state: State
}

public enum KillCriteria {
    /// Metrics a criterion can use: price, then every parameter available on free data.
    public static var metricChoices: [String] {
        [KillCriterion.priceKey] + ParameterRegistry.all.filter { $0.source.isScreenableNow }.map(\.id.rawValue)
    }

    /// One ticker's values keyed like `KillCriterion.metric`: normalized parameters plus the price.
    public static func values(metrics: [String: Double], price: Double?) -> [String: Double] {
        var v = metrics
        if let price { v[KillCriterion.priceKey] = price }
        return v
    }

    public static func evaluate(_ criteria: [KillCriterion], values: [String: Double]) -> [KillCriterionStatus] {
        criteria.map { c in
            guard let v = values[c.metric], v.isFinite else { return KillCriterionStatus(criterion: c, value: nil, state: .noData) }
            return KillCriterionStatus(criterion: c, value: v, state: c.isBroken(by: v) ? .broken : .holding)
        }
    }
}

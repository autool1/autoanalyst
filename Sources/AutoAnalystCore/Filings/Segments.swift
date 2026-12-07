import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Revenue (and operating income, when reported) by business segment, geography and product line,
/// parsed from a filing's XBRL instance (the companyfacts API leaves these dimensional facts out).
public struct SegmentRow: Hashable, Sendable, Identifiable {
    public var id: String { member }
    public let member: String
    public let label: String
    public let value: Double
    public let prior: Double?
    public let operatingIncome: Double?
    public var growth: Double? { prior.flatMap { $0 != 0 ? (value / $0 - 1) * 100 : nil } }
}

public struct SegmentBreakdown: Hashable, Sendable, Identifiable {
    public var id: String { axis }
    public let axis: String
    public let title: String
    public let periodEnd: String
    public let rows: [SegmentRow]
    public var total: Double { rows.reduce(0) { $0 + $1.value } }
    public func share(_ r: SegmentRow) -> Double { total > 0 ? r.value / total * 100 : 0 }
}

public protocol SegmentProvider: Sendable {
    func segments(_ ticker: String, filing: Filing) async throws -> [SegmentBreakdown]
}

public enum XBRLInstance {
    struct Context { var start: String?; var end: String?; var instant: String?; var dims: [String: String] = [:] }
    struct Fact { let concept: String; let context: String; let value: Double }

    static let revenueConcepts = ["Revenues", "RevenueFromContractWithCustomerExcludingAssessedTax",
                                  "RevenueFromContractWithCustomerIncludingAssessedTax", "SalesRevenueNet", "Revenue"]
    static let operatingConcepts = ["OperatingIncomeLoss", "ProfitLossFromOperatingActivities"]
    public static let axes: [(local: String, title: String)] = [
        ("StatementBusinessSegmentsAxis", "Business segments"),
        ("StatementGeographicalAxis", "Geography"),
        ("ProductOrServiceAxis", "Products & services"),
    ]

    /// Parses an XBRL instance (.xml) into segment breakdowns for its main reporting period.
    public static func segments(from data: Data, annual: Bool) -> [SegmentBreakdown] {
        let parser = XMLParser(data: data)
        let d = InstanceParser()
        parser.delegate = d
        parser.parse()
        return breakdowns(contexts: d.contexts, facts: d.facts, annual: annual)
    }

    static func days(_ c: Context) -> Double? {
        guard let s = c.start.flatMap(DateFormats.ymd.date(from:)), let e = c.end.flatMap(DateFormats.ymd.date(from:)) else { return nil }
        return e.timeIntervalSince(s) / 86_400
    }

    static func breakdowns(contexts: [String: Context], facts: [Fact], annual: Bool) -> [SegmentBreakdown] {
        let window: ClosedRange<Double> = annual ? 340...380 : 80...100
        let revenue = facts.filter { revenueConcepts.contains($0.concept) }
        // Main period end: latest end among undimensioned revenue facts of the right length.
        let totals = revenue.filter { f in
            guard let c = contexts[f.context], c.dims.isEmpty, let d = days(c) else { return false }
            return window.contains(d)
        }
        guard let periodEnd = totals.compactMap({ contexts[$0.context]?.end }).max(),
              let endDate = DateFormats.ymd.date(from: periodEnd) else { return [] }

        func isCurrent(_ c: Context) -> Bool { c.end == periodEnd && (days(c).map { window.contains($0) } ?? false) }
        func isPrior(_ c: Context) -> Bool {
            guard let e = c.end.flatMap(DateFormats.ymd.date(from:)), let d = days(c), window.contains(d) else { return false }
            return abs(endDate.timeIntervalSince(e) / 86_400 - 365) < 20
        }

        var out: [SegmentBreakdown] = []
        for axis in axes {
            // Facts with exactly one dimension, on this axis.
            func values(_ concepts: [String], _ period: (Context) -> Bool) -> [String: Double] {
                var v: [String: Double] = [:]
                for f in facts where concepts.contains(f.concept) {
                    guard let c = contexts[f.context], c.dims.count == 1, let pair = c.dims.first,
                          pair.key.hasSuffix(axis.local), period(c) else { continue }
                    if v[pair.value] == nil { v[pair.value] = f.value }
                }
                return v
            }
            let current = values(revenueConcepts, isCurrent)
            guard current.count >= 2 else { continue }
            let prior = values(revenueConcepts, isPrior)
            let opInc = values(operatingConcepts, isCurrent)
            let rows = current.map { member, value in
                SegmentRow(member: member, label: prettify(member), value: value, prior: prior[member], operatingIncome: opInc[member])
            }.sorted { $0.value > $1.value }
            out.append(SegmentBreakdown(axis: axis.local, title: axis.title, periodEnd: periodEnd, rows: rows))
        }
        return out
    }

    /// "aapl:GreaterChinaSegmentMember" → "Greater China"
    public static func prettify(_ member: String) -> String {
        var s = String(member.split(separator: ":").last ?? Substring(member))
        for suffix in ["SegmentMember", "Member", "Segment"] where s.hasSuffix(suffix) && s.count > suffix.count {
            s.removeLast(suffix.count)
            break
        }
        var out = ""
        let chars = Array(s)
        for (i, ch) in chars.enumerated() {
            if i > 0, ch.isUppercase, (chars[i - 1].isLowercase || (i + 1 < chars.count && chars[i + 1].isLowercase && chars[i - 1].isUppercase)) {
                out.append(" ")
            }
            out.append(ch)
        }
        return out.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Picks the XBRL instance from a filing folder's index.json: EDGAR's extracted "*_htm.xml" for
    /// inline filings, otherwise the largest non-linkbase .xml.
    public static func instanceName(fromIndex obj: Any) -> String? {
        guard let root = obj as? [String: Any], let dir = root["directory"] as? [String: Any],
              let items = dir["item"] as? [[String: Any]] else { return nil }
        let names = items.compactMap { $0["name"] as? String }
        if let htm = names.first(where: { $0.lowercased().hasSuffix("_htm.xml") }) { return htm }
        let excluded = ["_cal.xml", "_def.xml", "_lab.xml", "_pre.xml", "filingsummary.xml", "primary_doc.xml"]
        let candidates = items.compactMap { item -> (String, Int)? in
            guard let n = item["name"] as? String, n.lowercased().hasSuffix(".xml"),
                  !excluded.contains(where: { n.lowercased().hasSuffix($0) }), !n.hasPrefix("R") else { return nil }
            return (n, Int((item["size"] as? String) ?? "") ?? 0)
        }
        return candidates.max { $0.1 < $1.1 }?.0
    }
}

final class InstanceParser: NSObject, XMLParserDelegate {
    var contexts: [String: XBRLInstance.Context] = [:]
    var facts: [XBRLInstance.Fact] = []
    private var currentContextID: String?
    private var currentContext = XBRLInstance.Context()
    private var currentDimension: String?
    private var factConcept: String?
    private var factContext: String?
    private var text = ""

    static func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = Self.local(elementName)
        text = ""
        switch name {
        case "context":
            currentContextID = attributeDict["id"]
            currentContext = .init()
        case "explicitMember", "typedMember":
            currentDimension = attributeDict["dimension"]
        default:
            if currentContextID == nil, let ctx = attributeDict["contextRef"] {
                factConcept = name
                factContext = ctx
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = Self.local(elementName)
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if currentContextID != nil {
            switch name {
            case "startDate": currentContext.start = value
            case "endDate": currentContext.end = value
            case "instant": currentContext.instant = value
            case "explicitMember", "typedMember":
                if let d = currentDimension { currentContext.dims[d] = value.isEmpty ? "typed" : value }
                currentDimension = nil
            case "context":
                if let id = currentContextID { contexts[id] = currentContext }
                currentContextID = nil
            default: break
            }
        } else if name == factConcept, let ctx = factContext {
            if let v = Double(value) { facts.append(.init(concept: name, context: ctx, value: v)) }
            factConcept = nil
            factContext = nil
        }
        text = ""
    }
}

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Institutional managers' quarterly 13F holdings from EDGAR: what a fund owns, and what it bought,
/// sold, added to or trimmed since the previous quarter.
public struct FollowedFund: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { cik }
    public let cik: Int
    public var name: String
    public init(cik: Int, name: String) {
        self.cik = cik
        self.name = name
    }

    /// Well-known managers to start from (names are re-read from EDGAR when loaded).
    public static let suggestions: [FollowedFund] = [
        FollowedFund(cik: 1_067_983, name: "Berkshire Hathaway"),
        FollowedFund(cik: 1_336_528, name: "Pershing Square Capital Management"),
        FollowedFund(cik: 1_061_768, name: "Baupost Group"),
        FollowedFund(cik: 1_649_339, name: "Scion Asset Management"),
        FollowedFund(cik: 1_079_114, name: "Greenlight Capital"),
        FollowedFund(cik: 1_040_273, name: "Third Point"),
        FollowedFund(cik: 1_709_323, name: "Himalaya Capital Management"),
        FollowedFund(cik: 1_656_456, name: "Appaloosa"),
    ]
}

public struct FundHolding: Codable, Hashable, Sendable, Identifiable {
    public var id: String { cusip + (putCall ?? "") }
    public let cusip: String
    public let issuer: String
    public let titleOfClass: String
    /// USD.
    public var value: Double
    public var shares: Double
    /// "Put" / "Call" for option positions, nil for shares.
    public let putCall: String?
    /// Best-effort ticker from the issuer name.
    public var ticker: String?
}

public struct FundReport: Codable, Hashable, Sendable, Identifiable {
    public var id: String { accession }
    public let cik: Int
    public let fundName: String
    public let accession: String
    public let filedAt: Date
    public let period: String?
    public let holdings: [FundHolding]
    public var totalValue: Double { holdings.reduce(0) { $0 + $1.value } }
}

public struct FundChange: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case new = "New", exited = "Exited", added = "Added", trimmed = "Trimmed", unchanged = "Unchanged" }
    public var id: String { holding.id }
    public let holding: FundHolding
    public let kind: Kind
    public let previousShares: Double
    /// Percent change in shares (nil for new / exited).
    public let shareChangePercent: Double?
    /// Weight in the latest portfolio (%).
    public let weight: Double
}

public protocol FundHoldingsProvider: Sendable {
    /// The fund's name and its latest `count` 13F reports, newest first.
    func fundReports(cik: Int, count: Int) async throws -> (name: String, reports: [FundReport])
}

public enum Funds13F {
    /// Parses a 13F information table (namespaced or not) and aggregates rows by CUSIP and put/call.
    public static func parseInformationTable(_ data: Data, valuesInThousands: Bool) -> [FundHolding] {
        let delegate = InfoTableParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        var byKey: [String: FundHolding] = [:]
        for var h in delegate.rows {
            if valuesInThousands { h.value *= 1_000 }
            let key = h.cusip + (h.putCall ?? "")
            if var existing = byKey[key] {
                existing.value += h.value
                existing.shares += h.shares
                byKey[key] = existing
            } else {
                byKey[key] = h
            }
        }
        return byKey.values.sorted { $0.value > $1.value }
    }

    /// Since 2023 the SEC requires values in dollars; earlier filings reported thousands.
    public static func valuesInThousands(filedAt: Date) -> Bool {
        filedAt < (DateFormats.ymd.date(from: "2023-01-03") ?? .distantPast)
    }

    public static func changes(latest: FundReport, previous: FundReport?) -> [FundChange] {
        let total = max(latest.totalValue, 1)
        let prev = Dictionary(previous?.holdings.map { ($0.id, $0) } ?? [], uniquingKeysWith: { a, _ in a })
        var out: [FundChange] = latest.holdings.map { h in
            let weight = h.value / total * 100
            guard previous != nil else { return FundChange(holding: h, kind: .unchanged, previousShares: h.shares, shareChangePercent: nil, weight: weight) }
            guard let p = prev[h.id] else { return FundChange(holding: h, kind: .new, previousShares: 0, shareChangePercent: nil, weight: weight) }
            let pct = p.shares > 0 ? (h.shares / p.shares - 1) * 100 : 0
            let kind: FundChange.Kind = pct > 2 ? .added : (pct < -2 ? .trimmed : .unchanged)
            return FundChange(holding: h, kind: kind, previousShares: p.shares, shareChangePercent: pct, weight: weight)
        }
        if let previous {
            let latestIDs = Set(latest.holdings.map(\.id))
            for p in previous.holdings where !latestIDs.contains(p.id) {
                out.append(FundChange(holding: p, kind: .exited, previousShares: p.shares, shareChangePercent: -100, weight: 0))
            }
        }
        return out
    }

    // MARK: Issuer name → ticker

    static let suffixes: Set<String> = ["INC", "CORP", "CORPORATION", "CO", "COMPANY", "LTD", "PLC", "HLDGS", "HOLDINGS", "GROUP",
                                        "NEW", "DEL", "CL", "A", "B", "C", "COM", "THE", "SA", "NV", "AG", "LP", "LLC", "INCORPORATED", "&"]

    public static func normalize(_ name: String) -> String {
        name.uppercased()
            .replacingOccurrences(of: "[^A-Z0-9 ]", with: " ", options: .regularExpression)
            .split(separator: " ").map(String.init).filter { !suffixes.contains($0) }
            .joined(separator: " ")
    }

    /// Maps holdings to tickers by matching normalised issuer names against the SEC listing.
    public static func assignTickers(_ holdings: [FundHolding], listing: [ListedCompany]) -> [FundHolding] {
        var index: [String: String] = [:]
        for c in listing {
            let key = normalize(c.name)
            if !key.isEmpty, index[key] == nil { index[key] = c.ticker }
        }
        return holdings.map { h in
            var h = h
            if h.ticker == nil { h.ticker = index[normalize(h.issuer)] }
            return h
        }
    }
}

final class InfoTableParser: NSObject, XMLParserDelegate {
    var rows: [FundHolding] = []
    private var current: [String: String] = [:]
    private var text = ""
    private var inRow = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = Self.local(elementName)
        if name == "infoTable" { inRow = true; current = [:] }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = Self.local(elementName)
        if name == "infoTable" {
            inRow = false
            if let cusip = current["cusip"], let issuer = current["nameOfIssuer"],
               let value = Double(current["value"]?.replacingOccurrences(of: ",", with: "") ?? "") {
                let shares = Double(current["sshPrnamt"]?.replacingOccurrences(of: ",", with: "") ?? "") ?? 0
                let pc = current["putCall"].flatMap { $0.isEmpty ? nil : $0.capitalized }
                rows.append(FundHolding(cusip: cusip.uppercased(), issuer: issuer, titleOfClass: current["titleOfClass"] ?? "",
                                        value: value, shares: shares, putCall: pc, ticker: nil))
            }
        } else if inRow {
            current[name] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        text = ""
    }

    static func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }
}

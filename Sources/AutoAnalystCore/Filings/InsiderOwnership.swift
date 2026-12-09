import Foundation

/// Insider ownership estimated from Forms 3, 4 and 5 (the SEC's quarterly "insider transactions data sets").
///
/// Every Form 4 states what the insider holds after the transaction. For each company the latest
/// figure per insider and position is kept and summed:
/// - common stock rows, plus derivative rows that are themselves a class of common stock (founders'
///   convertible Class B shares); options, restricted units, preferred and warrants are left out;
/// - insiders who file together (a fund and its partners, joint filers) form one group, and within a
///   group positions within 0.5% of each other count once (the same holding described two ways);
/// - insiders with no filing for the company in the last ~15 months are dropped (they have likely left).
/// Holders who rarely file (long-term 10% owners) can be missed, so treat it as an estimate.
public struct InsiderOwnershipAggregator: Sendable {
    struct PositionKey: Hashable, Sendable {
        let issuer: Int
        let owners: String
        let title: String
        let direct: String
        let nature: String
    }

    struct Latest: Sendable {
        let date: Date
        let order: Int
        let shares: Double
    }

    private var filings: [String: (issuer: Int, date: Date)] = [:]
    /// Filings whose trades were made under a 10b5-1 plan (pre-scheduled, so not a judgement call).
    private var planned: Set<String> = []
    private var trades: [Trade] = []

    struct Trade: Sendable {
        let issuer: Int
        let owner: String
        let date: Date
        let value: Double
        let isBuy: Bool
        let planned: Bool
    }
    private var owners: [String: [String]] = [:]
    private var positions: [PositionKey: Latest] = [:]
    public private(set) var rowsRead = 0

    public init() {}

    public mutating func addSubmission(accession: String, issuerCIK: Int, filingDate: Date, tenB51Plan: Bool = false) {
        filings[accession] = (issuerCIK, filingDate)
        if tenB51Plan { planned.insert(accession) }
    }

    /// An open-market purchase (code P) or sale (code S); other codes (grants, exercises, gifts…) are ignored.
    public mutating func addTransaction(accession: String, code: String, date: Date, shares: Double, price: Double) {
        guard code == "P" || code == "S", shares > 0, price > 0, let f = filings[accession] else { return }
        let owner = Set(owners[accession] ?? []).sorted().joined(separator: "|")
        guard !owner.isEmpty else { return }
        trades.append(Trade(issuer: f.issuer, owner: owner, date: date, value: shares * price, isBuy: code == "P",
                            planned: planned.contains(accession)))
    }

    public struct Activity: Hashable, Sendable {
        /// Distinct insiders (or joint filers) who bought on the open market in the last 90 days.
        public let buyers90D: Int
        /// USD bought on the open market in the last 12 months.
        public let bought12M: Double
        /// USD sold outside 10b5-1 plans in the last 12 months.
        public let soldDiscretionary12M: Double
        public var net12M: Double { bought12M - soldDiscretionary12M }
    }

    /// Issuer CIK → insider trading activity, relative to the newest trade in the data.
    public func activity() -> [Int: Activity] {
        guard let newest = trades.map(\.date).max() else { return [:] }
        let since90 = newest.addingTimeInterval(-90 * 86_400), since365 = newest.addingTimeInterval(-365 * 86_400)
        var buyers: [Int: Set<String>] = [:], bought: [Int: Double] = [:], sold: [Int: Double] = [:]
        for t in trades where t.date > since365 {
            if t.isBuy {
                bought[t.issuer, default: 0] += t.value
                if t.date > since90 { buyers[t.issuer, default: []].insert(t.owner) }
            } else if !t.planned {
                sold[t.issuer, default: 0] += t.value
            }
        }
        var out: [Int: Activity] = [:]
        for issuer in Set(bought.keys).union(sold.keys) {
            out[issuer] = Activity(buyers90D: buyers[issuer]?.count ?? 0, bought12M: bought[issuer] ?? 0,
                                   soldDiscretionary12M: sold[issuer] ?? 0)
        }
        return out
    }

    public mutating func addOwner(accession: String, ownerCIK: String) {
        owners[accession, default: []].append(ownerCIK)
    }

    /// `order` is the row's sequence number in the data set (later rows in a filing are later holdings).
    public mutating func addPosition(accession: String, order: Int, title: String, sharesAfter: Double,
                                     directOrIndirect: String, nature: String, derivative: Bool) {
        rowsRead += 1
        guard let f = filings[accession], sharesAfter >= 0, Self.countsAsCommon(title, derivative: derivative) else { return }
        let ownerKey = Set(owners[accession] ?? []).sorted().joined(separator: "|")
        guard !ownerKey.isEmpty else { return }
        let key = PositionKey(issuer: f.issuer, owners: ownerKey,
                              title: title.uppercased().split(separator: " ").joined(separator: " "),
                              direct: directOrIndirect.uppercased(), nature: nature.uppercased().trimmingCharacters(in: .whitespaces))
        if let existing = positions[key], (existing.date, existing.order) >= (f.date, order) { return }
        positions[key] = Latest(date: f.date, order: order, shares: sharesAfter)
    }

    static let excludedWords = ["PREFERRED", "WARRANT", "NOTE", "DEBENTURE", "RIGHT", "OPTION"]

    static func countsAsCommon(_ title: String, derivative: Bool) -> Bool {
        let t = title.uppercased()
        if excludedWords.contains(where: { t.contains($0) }) { return false }
        guard derivative else { return true }
        // Founders' convertible shares ("Class B Common Stock"), not RSUs or other awards.
        return t.contains("COMMON") && t.contains("CLASS") && !t.contains("UNIT") && !t.contains("RESTRICTED")
    }

    /// Issuer CIK → shares held by insiders.
    public func insiderShares(staleAfterDays: Double = 455) -> [Int: Double] {
        guard let newest = positions.values.map(\.date).max() else { return [:] }
        let cutoff = newest.addingTimeInterval(-staleAfterDays * 86_400)

        // Group owners who ever file together for an issuer (union-find), and note each owner's latest filing.
        var parent: [String: String] = [:]
        func find(_ x: String) -> String {
            var x = x
            while let p = parent[x], p != x { parent[x] = parent[p] ?? p; x = p }
            parent[x] = parent[x] ?? x
            return x
        }
        var lastFiling: [String: Date] = [:]
        for (key, latest) in positions {
            let members = key.owners.split(separator: "|").map { "\(key.issuer)#\($0)" }
            for m in members { lastFiling[m] = max(lastFiling[m] ?? .distantPast, latest.date) }
            for m in members.dropFirst() { parent[find(m)] = find(members[0]) }
        }

        var groups: [String: [Latest]] = [:]
        var issuerOfGroup: [String: Int] = [:]
        for (key, latest) in positions where latest.shares > 0 {
            let members = key.owners.split(separator: "|").map { "\(key.issuer)#\($0)" }
            guard members.contains(where: { (lastFiling[$0] ?? .distantPast) >= cutoff }) else { continue }
            let g = find(members[0])
            groups[g, default: []].append(latest)
            issuerOfGroup[g] = key.issuer
        }

        var out: [Int: Double] = [:]
        for (g, held) in groups {
            var kept: [Double] = []
            for p in held.sorted(by: { ($0.date, $0.order) > ($1.date, $1.order) }) {
                if kept.contains(where: { abs($0 - p.shares) <= 0.005 * max($0, p.shares) }) { continue }
                kept.append(p.shares)
            }
            out[issuerOfGroup[g]!, default: 0] += kept.reduce(0, +)
        }
        return out
    }

    /// Dates in the data sets look like "31-JUL-2026".
    public static func date(_ s: String) -> Date? {
        let parts = s.split(separator: "-")
        let months = ["JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6, "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12]
        guard parts.count == 3, let d = Int(parts[0]), let m = months[parts[1].uppercased()], let y = Int(parts[2]) else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: TimeZone(identifier: "UTC"), year: y, month: m, day: d))
    }
}

public struct InsiderSyncInfo: Codable, Hashable, Sendable {
    public let quarters: [String]
    public let updated: Int
    public let date: Date

    public init(quarters: [String], updated: Int, date: Date = Date()) {
        self.quarters = quarters
        self.updated = updated
        self.date = date
    }
}

public struct InsiderOwnershipSync: Sendable {
    public static let listingPage = URL(string: "https://www.sec.gov/data-research/sec-markets-data/insider-transactions-data-sets")!

    let edgar: EdgarProvider
    let workDirectory: URL

    public init(edgar: EdgarProvider,
                workDirectory: URL = ResponseCache.defaultDirectory.deletingLastPathComponent().appendingPathComponent("form345")) {
        self.edgar = edgar
        self.workDirectory = workDirectory
    }

    /// Writes the insider trading signals. A company with insider filings but no trades gets zeros;
    /// one with no insider data at all gets nothing (unknown, not zero).
    static func applyActivity(_ a: InsiderOwnershipAggregator.Activity?, hasInsiderData: Bool, to entry: inout UniverseEntry) {
        guard a != nil || hasInsiderData else { return }
        entry.values[ParameterID.insiderBuyers90D.rawValue] = Double(a?.buyers90D ?? 0)
        if let mc = entry.values[ParameterID.marketCap.rawValue], mc > 0 {
            entry.values[ParameterID.insiderNetBuying12M.rawValue] = (a?.net12M ?? 0) / (mc * 1_000_000) * 100
        }
    }

    /// "…/2026q3_form345.zip" links, newest first.
    public static func links(fromHTML html: String) -> [URL] {
        guard let re = try? NSRegularExpression(pattern: #"href="([^"]*?(\d{4})q(\d)_form345\.zip)""#, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        var found: [(URL, Int)] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard let url = URL(string: ns.substring(with: m.range(at: 1)), relativeTo: URL(string: "https://www.sec.gov")!)?.absoluteURL,
                  let y = Int(ns.substring(with: m.range(at: 2))), let q = Int(ns.substring(with: m.range(at: 3))),
                  !found.contains(where: { $0.0 == url }) else { continue }
            found.append((url, y * 10 + q))
        }
        return found.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Downloads the latest `quarters` data sets and writes `insiderOwnership` into the universe.
    public func run(universe: [UniverseEntry], sharesOutstanding: [String: Double], listing: [ListedCompany], quarters: Int = 8,
                    progress: @escaping @Sendable (String) -> Void) async throws -> (universe: [UniverseEntry], info: InsiderSyncInfo) {
        progress("Form 4: finding the SEC data sets…")
        let html = String(decoding: try await edgar.httpClient.get(Self.listingPage), as: UTF8.self)
        let sets = Array(Self.links(fromHTML: html).prefix(quarters))
        guard !sets.isEmpty else { throw ProviderError.notFound("insider transactions data sets on sec.gov") }

        let fm = FileManager.default
        try? fm.removeItem(at: workDirectory)
        try fm.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDirectory) }

        var agg = InsiderOwnershipAggregator()
        // Oldest first, so submissions are known before their rows and later filings win ties naturally.
        for (i, url) in sets.reversed().enumerated() {
            try Task.checkCancellation()
            progress("Form 4: quarter \(i + 1) of \(sets.count) (\(url.lastPathComponent.prefix(6)))…")
            let dir = workDirectory.appendingPathComponent("q\(i)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let zip = dir.appendingPathComponent("data.zip")
            try await edgar.download(url, to: zip)
            let files = ["SUBMISSION.tsv", "REPORTINGOWNER.tsv", "NONDERIV_TRANS.tsv", "NONDERIV_HOLDING.tsv", "DERIV_TRANS.tsv", "DERIV_HOLDING.tsv"]
            try OwnershipSync.unzip(zip, files: files, into: dir)
            try? fm.removeItem(at: zip)

            try TSVReader(url: dir.appendingPathComponent("SUBMISSION.tsv"))
                .forEachRow(columns: ["ACCESSION_NUMBER", "ISSUERCIK", "FILING_DATE", "?AFF10B5ONE"]) { f in
                    if let cik = Int(f[1]), let d = InsiderOwnershipAggregator.date(f[2]) {
                        agg.addSubmission(accession: f[0], issuerCIK: cik, filingDate: d, tenB51Plan: f[3] == "1" || f[3].lowercased() == "true")
                    }
                }
            try TSVReader(url: dir.appendingPathComponent("REPORTINGOWNER.tsv"))
                .forEachRow(columns: ["ACCESSION_NUMBER", "RPTOWNERCIK"]) { agg.addOwner(accession: $0[0], ownerCIK: $0[1]) }
            for (file, order, derivative) in [("NONDERIV_TRANS.tsv", "NONDERIV_TRANS_SK", false), ("NONDERIV_HOLDING.tsv", "NONDERIV_HOLDING_SK", false),
                                              ("DERIV_TRANS.tsv", "DERIV_TRANS_SK", true), ("DERIV_HOLDING.tsv", "DERIV_HOLDING_SK", true)] {
                // Transaction tables also carry code, date, shares and price (holding tables leave them empty).
                try TSVReader(url: dir.appendingPathComponent(file))
                    .forEachRow(columns: ["ACCESSION_NUMBER", order, "SECURITY_TITLE", "SHRS_OWND_FOLWNG_TRANS",
                                          "DIRECT_INDIRECT_OWNERSHIP", "NATURE_OF_OWNERSHIP",
                                          "?TRANS_CODE", "?TRANS_DATE", "?TRANS_SHARES", "?TRANS_PRICEPERSHARE"]) { f in
                        if let shares = Double(f[3]) {
                            agg.addPosition(accession: f[0], order: Int(f[1]) ?? 0, title: f[2], sharesAfter: shares,
                                            directOrIndirect: f[4], nature: f[5], derivative: derivative)
                        }
                        if !derivative, InsiderOwnershipAggregator.countsAsCommon(f[2], derivative: false),
                           let date = InsiderOwnershipAggregator.date(f[7]), let n = Double(f[8]), let price = Double(f[9]) {
                            agg.addTransaction(accession: f[0], code: f[6], date: date, shares: n, price: price)
                        }
                    }
            }
            try? fm.removeItem(at: dir)
        }

        progress("Form 4: adding up holdings…")
        let held = agg.insiderShares()
        let activity = agg.activity()
        let cikByTicker = Dictionary(listing.map { ($0.ticker, $0.cik) }, uniquingKeysWith: { a, _ in a })
        var updated = universe
        var count = 0
        for i in updated.indices {
            let t = updated[i].ticker
            guard let cik = cikByTicker[t] else { continue }
            Self.applyActivity(activity[cik], hasInsiderData: held[cik] != nil, to: &updated[i])
            guard let shares = held[cik], let outstanding = sharesOutstanding[t], outstanding > 0 else { continue }
            updated[i].values[ParameterID.insiderOwnership.rawValue] = min(100, shares / outstanding * 100)
            count += 1
        }
        return (updated, InsiderSyncInfo(quarters: sets.map { String($0.lastPathComponent.prefix(6)) }, updated: count))
    }
}

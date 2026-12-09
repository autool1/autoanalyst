import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Institutional ownership estimated from every 13F filer's holdings, using the SEC's quarterly
/// "Form 13F data sets" (one zip with all information tables).
///
/// Method: the latest quarter's original 13F-HR reports; share positions only (no options or
/// principal amounts); rows whose implied price (value ÷ shares) is more than 3× away from the median
/// for that CUSIP are dropped (they are filing errors, e.g. dollars typed into the shares column);
/// issuers are matched to tickers by a vote over the names filers use; shares are divided by shares
/// outstanding. Amendments are ignored.
public struct OwnershipSyncInfo: Codable, Hashable, Sendable {
    /// Quarter-end of the holdings, e.g. "30-JUN-2026".
    public let period: String
    public let dataset: String
    public let filings: Int
    /// Universe companies that received a value.
    public let updated: Int
    public let date: Date

    public init(period: String, dataset: String, filings: Int, updated: Int, date: Date = Date()) {
        self.period = period
        self.dataset = dataset
        self.filings = filings
        self.updated = updated
        self.date = date
    }
}

/// Quarter-end ("30-JUN-2026") → ticker → institutional ownership %.
public typealias OwnershipHistory = [String: [String: Double]]

public enum OwnershipChange {
    static func date(_ period: String) -> Date? { InsiderOwnershipAggregator.date(period) }

    /// The latest quarter in `history` before `period`.
    public static func previousPeriod(before period: String, in history: OwnershipHistory) -> String? {
        guard let d = date(period) else { return nil }
        return history.keys.compactMap { k in date(k).map { (k, $0) } }.filter { $0.1 < d }.max { $0.1 < $1.1 }?.0
    }

    /// Ticker → change in percentage points from the previous quarter on record.
    public static func changes(history: OwnershipHistory, period: String) -> [String: Double] {
        guard let now = history[period], let prev = previousPeriod(before: period, in: history), let then = history[prev] else { return [:] }
        var out: [String: Double] = [:]
        for (t, v) in now { if let w = then[t] { out[t] = v - w } }
        return out
    }

    /// Keeps the newest `keep` quarters.
    public static func pruned(_ history: OwnershipHistory, keep: Int) -> OwnershipHistory {
        let newest = history.keys.sorted { (date($0) ?? .distantPast) > (date($1) ?? .distantPast) }.prefix(keep)
        return history.filter { newest.contains($0.key) }
    }
}

public enum ThirteenFDataSets {
    public static let listingPage = URL(string: "https://www.sec.gov/data-research/sec-markets-data/form-13f-data-sets")!

    /// Zip links on the SEC page, newest first (the folder in the path has changed over time, so links are read, not built).
    public static func links(fromHTML html: String) -> [URL] {
        let pattern = #"href="([^"]*form13f\.zip)""#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        var urls: [URL] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let href = ns.substring(with: m.range(at: 1))
            guard let url = URL(string: href, relativeTo: URL(string: "https://www.sec.gov")!)?.absoluteURL,
                  !urls.contains(url) else { continue }
            urls.append(url)
        }
        return urls.sorted { (endDate(of: $0) ?? .distantPast) > (endDate(of: $1) ?? .distantPast) }
    }

    /// "01jun2026-31aug2026_form13f.zip" → 31 Aug 2026.
    static func endDate(of url: URL) -> Date? {
        let name = url.lastPathComponent.lowercased()
        guard let dash = name.firstIndex(of: "-"), let underscore = name.firstIndex(of: "_") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "ddMMMyyyy"
        return f.date(from: String(name[name.index(after: dash)..<underscore]))
    }
}

// MARK: - Aggregation

public struct OwnershipAggregator: Sendable {
    private let accepted: Set<String>
    /// CUSIP → (shares, value in USD) per reported row.
    private var rows: [String: [Position]] = [:]
    /// First six CUSIP characters (the issuer) → issuer name → how many rows used it.
    private var names: [String: [String: Int]] = [:]
    public private(set) var rowsRead = 0

    struct Position: Sendable { let shares: Double; let value: Double }

    public init(accepted: Set<String>) {
        self.accepted = accepted
    }

    /// The latest period's original 13F-HR accession numbers, from SUBMISSION.tsv rows
    /// (ACCESSION_NUMBER, SUBMISSIONTYPE, PERIODOFREPORT).
    public static func acceptedAccessions(_ submissions: [(accession: String, type: String, period: String)])
        -> (accessions: Set<String>, period: String) {
        var counts: [String: Int] = [:]
        for s in submissions where s.type == "13F-HR" { counts[s.period, default: 0] += 1 }
        guard let period = counts.max(by: { $0.value < $1.value })?.key else { return ([], "") }
        return (Set(submissions.filter { $0.type == "13F-HR" && $0.period == period }.map(\.accession)), period)
    }

    public mutating func add(accession: String, issuer: String, cusip: String, value: Double, shares: Double,
                             amountType: String, putCall: String) {
        rowsRead += 1
        guard accepted.contains(accession), amountType == "SH", putCall.isEmpty, shares > 0, cusip.count >= 6 else { return }
        let c = cusip.uppercased()
        rows[c, default: []].append(Position(shares: shares, value: value))
        names[String(c.prefix(6)), default: [:]][issuer, default: 0] += 1
    }

    /// Shares per CUSIP, without rows whose implied price is more than `tolerance`× from the CUSIP's median.
    func cleanedShares(tolerance: Double = 3) -> [String: Double] {
        var out: [String: Double] = [:]
        for (cusip, positions) in rows {
            let prices = positions.filter { $0.value > 0 }.map { $0.value / $0.shares }.sorted()
            guard !prices.isEmpty else { continue }
            let mid = prices.count / 2
            let median = prices.count % 2 == 0 ? (prices[mid - 1] + prices[mid]) / 2 : prices[mid]
            guard median > 0 else { continue }
            let kept = positions.filter { p in
                guard p.value > 0 else { return false }
                let price = p.value / p.shares
                return price >= median / tolerance && price <= median * tolerance
            }
            out[cusip] = kept.reduce(0) { $0 + $1.shares }
        }
        return out
    }

    /// Issuer (6-character CUSIP prefix) → ticker, by a vote over all the names filers used for it.
    ///
    /// A few filers misname securities (e.g. a bank's ETF trust under the bank's own name), so an issuer
    /// needs at least `minimumShare` of its rows to agree, and each ticker keeps only the issuer with
    /// the most votes for it. Share classes of one company share an issuer prefix, so they still add up.
    public func tickers(listing: [ListedCompany], minimumShare: Double = 0.1) -> [String: String] {
        let index = NameIndex(listing)
        var bestIssuer: [String: (issuer: String, votes: Int)] = [:]
        for (issuer, variants) in names {
            var votes: [String: Int] = [:]
            for (name, n) in variants {
                if let t = index.ticker(for: name) { votes[t, default: 0] += n }
            }
            guard let best = votes.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) else { continue }
            let rows = variants.values.reduce(0, +)
            guard Double(best.value) >= minimumShare * Double(rows) else { continue }
            if let current = bestIssuer[best.key], current.votes > best.value || (current.votes == best.value && current.issuer < issuer) {
                continue
            }
            bestIssuer[best.key] = (issuer, best.value)
        }
        var out: [String: String] = [:]
        for (ticker, b) in bestIssuer { out[b.issuer] = ticker }
        return out
    }

    /// Ticker → institutional ownership (% of shares outstanding, capped at 100).
    /// `sharesOutstanding` is in shares; tickers without it get no value.
    public func ownership(listing: [ListedCompany], sharesOutstanding: [String: Double]) -> [String: Double] {
        let issuerTicker = tickers(listing: listing)
        var held: [String: Double] = [:]
        for (cusip, shares) in cleanedShares() {
            guard let t = issuerTicker[String(cusip.prefix(6))] else { continue }
            held[t, default: 0] += shares
        }
        var out: [String: Double] = [:]
        for (t, shares) in held {
            guard let outstanding = sharesOutstanding[t], outstanding > 0 else { continue }
            out[t] = min(100, shares / outstanding * 100)
        }
        return out
    }
}

// MARK: - Matching issuer names

/// Matches 13F issuer names ("APPLIED MATLS INC", "TAIWAN SEMICONDUCTOR MANUFAC") to SEC listing names
/// ("APPLIED MATERIALS INC /DE", "TAIWAN SEMICONDUCTOR MANUFACTURING CO LTD").
struct NameIndex {
    static let abbreviations: [String: String] = [
        "INTL": "INTERNATIONAL", "INTERNATL": "INTERNATIONAL", "MATLS": "MATERIALS", "MACHS": "MACHINES",
        "SYS": "SYSTEMS", "AMER": "AMERICA", "PETE": "PETROLEUM", "NAT": "NATURAL", "RES": "RESOURCES",
        "MFG": "MANUFACTURING", "INDS": "INDUSTRIES", "INDL": "INDUSTRIAL", "MKTS": "MARKETS", "SVCS": "SERVICES",
        "FINL": "FINANCIAL", "MGMT": "MANAGEMENT", "MANAGMT": "MANAGEMENT", "ENTMT": "ENTERTAINMENT",
        "LABS": "LABORATORIES", "PPTYS": "PROPERTIES", "RLTY": "REALTY", "COMMS": "COMMUNICATIONS",
        "BK": "BANK", "ELEC": "ELECTRIC", "ENGR": "ENGINEERING", "EQUIP": "EQUIPMENT", "GEN": "GENERAL",
        "MTRS": "MOTORS", "PRODS": "PRODUCTS", "TECHNOLOGIE": "TECHNOLOGIES", "PHARMACEUTICALS": "PHARMACEUTICAL",
        "NATL": "NATIONAL", "INVT": "INVESTMENT", "SVC": "SERVICE", "AMERN": "AMERICAN", "TOB": "TOBACCO",
        "RY": "RAILWAY", "NY": "NEW YORK",
    ]
    static let extraSuffixes: Set<String> = ["COMPANIES", "COS", "LIMITED", "HLDG", "HOLDING", "TR", "SHS", "ORD", "ADR"]

    /// Words of a name with state suffixes ("/DE/"), punctuation, legal suffixes and abbreviations normalised.
    static func words(_ name: String) -> [String] {
        let head = name.uppercased().split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
            .first.map(String.init) ?? ""
        return head.replacingOccurrences(of: "[^A-Z0-9 ]", with: " ", options: .regularExpression)
            .split(separator: " ").map { abbreviations[String($0)] ?? String($0) }
            .filter { !Funds13F.suffixes.contains($0) && !extraSuffixes.contains($0) }
    }

    static func compact(_ name: String) -> String { words(name).joined() }

    private var exact: [String: String] = [:]
    private var sorted: [(key: String, ticker: String)] = []

    init(_ listing: [ListedCompany]) {
        for c in listing {
            let key = Self.compact(c.name)
            if !key.isEmpty, exact[key] == nil { exact[key] = c.ticker }
        }
        sorted = exact.map { ($0.key, $0.value) }.sorted { $0.key < $1.key }
    }

    func ticker(for issuerName: String) -> String? {
        let key = Self.compact(issuerName)
        guard !key.isEmpty else { return nil }
        if let t = exact[key] { return t }
        // 13F names are often cut off at ~30 characters: accept a listing name that starts with it, if only one does.
        guard issuerName.count >= 24, key.count >= 12 else { return nil }
        var lo = 0, hi = sorted.count
        while lo < hi { let mid = (lo + hi) / 2; if sorted[mid].key < key { lo = mid + 1 } else { hi = mid } }
        var match: String?
        var i = lo
        while i < sorted.count, sorted[i].key.hasPrefix(key) {
            if let m = match, m != sorted[i].ticker { return nil }
            match = sorted[i].ticker
            i += 1
        }
        return match
    }
}

// MARK: - Reading the data set

/// Streams a tab-separated file line by line without loading it whole (INFOTABLE.tsv is ~400 MB).
public struct TSVReader {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// Calls `row` with the requested columns (by header name) for every data line. A name starting with
    /// "?" is optional: older files without that column give "".
    public func forEachRow(columns: [String], chunkSize: Int = 4 << 20, _ row: ([String]) throws -> Void) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw CocoaError(.fileReadNoSuchFile) }
        defer { try? handle.close() }
        var buffer = Data()
        var indices: [Int]?
        func process(_ line: Data) throws {
            var fields: [Substring] = []
            let text = String(decoding: line, as: UTF8.self)
            fields = text.split(separator: "\t", omittingEmptySubsequences: false)
            if let last = fields.last, last.hasSuffix("\r") { fields[fields.count - 1] = last.dropLast() }
            guard let idx = indices else {
                let header = fields.map { String($0) }
                indices = try columns.map { name in
                    let optional = name.hasPrefix("?")
                    let column = optional ? String(name.dropFirst()) : name
                    guard let i = header.firstIndex(of: column) else {
                        if optional { return Int.max }
                        throw ProviderError.decoding("data set has no \(column) column")
                    }
                    return i
                }
                return
            }
            try row(idx.map { $0 < fields.count ? String(fields[$0]) : "" })
        }
        while true {
            let chunk = handle.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            buffer.append(chunk)
            var start = buffer.startIndex
            while let nl = buffer[start...].firstIndex(of: 0x0A) {
                try process(buffer[start..<nl])
                start = buffer.index(after: nl)
            }
            buffer = Data(buffer[start...])
        }
        if !buffer.isEmpty { try process(buffer) }
    }
}

// MARK: - Running the sync

public struct OwnershipSync: Sendable {
    public enum Phase: Sendable, Equatable {
        case finding
        case downloading
        case reading(rows: Int)
        case matching
        case previousQuarter
    }

    let edgar: EdgarProvider
    let workDirectory: URL

    public init(edgar: EdgarProvider, workDirectory: URL = ResponseCache.defaultDirectory.deletingLastPathComponent().appendingPathComponent("13f")) {
        self.edgar = edgar
        self.workDirectory = workDirectory
    }

    /// The data sets on sec.gov, newest first.
    public func dataSets() async throws -> [URL] {
        let html = String(decoding: try await edgar.httpClient.get(ThirteenFDataSets.listingPage), as: UTF8.self)
        let links = ThirteenFDataSets.links(fromHTML: html)
        guard !links.isEmpty else { throw ProviderError.notFound("13F data sets on sec.gov") }
        return links
    }

    /// Downloads and aggregates one data set: its quarter, how many reports, and ticker → ownership %.
    func process(_ dataset: URL, listing: [ListedCompany], sharesOutstanding: [String: Double],
                 progress: @escaping @Sendable (Phase) -> Void) async throws -> (period: String, filings: Int, pct: [String: Double]) {
        progress(.downloading)
        let fm = FileManager.default
        try? fm.removeItem(at: workDirectory)
        try fm.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDirectory) }
        let zip = workDirectory.appendingPathComponent("dataset.zip")
        try await edgar.download(dataset, to: zip)
        try Task.checkCancellation()
        try Self.unzip(zip, files: ["SUBMISSION.tsv", "INFOTABLE.tsv"], into: workDirectory)

        var submissions: [(accession: String, type: String, period: String)] = []
        try TSVReader(url: workDirectory.appendingPathComponent("SUBMISSION.tsv"))
            .forEachRow(columns: ["ACCESSION_NUMBER", "SUBMISSIONTYPE", "PERIODOFREPORT"]) { f in
                submissions.append((f[0], f[1], f[2]))
            }
        let (accepted, period) = OwnershipAggregator.acceptedAccessions(submissions)
        guard !accepted.isEmpty else { throw ProviderError.decoding("13F data set has no 13F-HR reports") }

        var agg = OwnershipAggregator(accepted: accepted)
        try TSVReader(url: workDirectory.appendingPathComponent("INFOTABLE.tsv"))
            .forEachRow(columns: ["ACCESSION_NUMBER", "NAMEOFISSUER", "CUSIP", "VALUE", "SSHPRNAMT", "SSHPRNAMTTYPE", "PUTCALL"]) { f in
                agg.add(accession: f[0], issuer: f[1], cusip: f[2], value: Double(f[3]) ?? 0, shares: Double(f[4]) ?? 0,
                        amountType: f[5], putCall: f[6])
                if agg.rowsRead % 250_000 == 0 {
                    try Task.checkCancellation()
                    progress(.reading(rows: agg.rowsRead))
                }
            }
        progress(.matching)
        return (period, accepted.count, agg.ownership(listing: listing, sharesOutstanding: sharesOutstanding))
    }

    /// Downloads and aggregates the newest data set (and the previous quarter's, the first time, for the
    /// quarter-on-quarter change), then writes `institutionalOwnership` and `institutionalOwnershipChange`.
    /// - Parameters:
    ///   - sharesOutstanding: ticker → shares outstanding (shares, not millions).
    ///   - history: earlier results, quarter-end ("30-JUN-2026") → ticker → %; returned updated.
    public func run(universe: [UniverseEntry], sharesOutstanding: [String: Double], listing: [ListedCompany],
                    history: OwnershipHistory = [:],
                    progress: @escaping @Sendable (Phase) -> Void) async throws -> (universe: [UniverseEntry], info: OwnershipSyncInfo, history: OwnershipHistory) {
        progress(.finding)
        let sets = try await dataSets()
        try Task.checkCancellation()
        let newest = try await process(sets[0], listing: listing, sharesOutstanding: sharesOutstanding, progress: progress)
        var hist = history
        hist[newest.period] = newest.pct
        if OwnershipChange.previousPeriod(before: newest.period, in: hist) == nil, sets.count > 1 {
            progress(.previousQuarter)
            let prior = try await process(sets[1], listing: listing, sharesOutstanding: sharesOutstanding, progress: progress)
            if prior.period != newest.period { hist[prior.period] = prior.pct }
        }
        hist = OwnershipChange.pruned(hist, keep: 4)
        let change = OwnershipChange.changes(history: hist, period: newest.period)

        var updated = universe
        var count = 0
        for i in updated.indices {
            let t = updated[i].ticker
            if let v = newest.pct[t] {
                updated[i].values[ParameterID.institutionalOwnership.rawValue] = v
                count += 1
            }
            if let c = change[t] { updated[i].values[ParameterID.institutionalOwnershipChange.rawValue] = c }
        }
        let info = OwnershipSyncInfo(period: newest.period, dataset: sets[0].lastPathComponent, filings: newest.filings, updated: count)
        return (updated, info, hist)
    }

    static func unzip(_ zip: URL, files: [String], into dir: URL) throws {
        #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-o", "-q", zip.path] + files + ["-d", dir.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ProviderError.decoding("could not unzip the 13F data set (status \(p.terminationStatus))") }
        #else
        throw ProviderError.missingConfiguration("unzip (macOS only)")
        #endif
    }
}

extension EdgarProvider {
    /// Downloads a (large) SEC file straight to disk with the required User-Agent.
    func download(_ url: URL, to destination: URL) async throws {
        guard isConfigured else {
            throw ProviderError.missingConfiguration("SEC contact e-mail (required by the SEC for EDGAR access)")
        }
        await Self.sharedLimiter.acquire()
        var req = URLRequest(url: url)
        req.timeoutInterval = 600
        for (k, v) in httpClient.defaultHeaders { req.setValue(v, forHTTPHeaderField: k) }
        let (temp, response) = try await httpClient.session.download(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            try? FileManager.default.removeItem(at: temp)
            throw ProviderError.http(status: status, message: url.lastPathComponent)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temp, to: destination)
    }
}

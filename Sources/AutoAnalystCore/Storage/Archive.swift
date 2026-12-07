import Foundation

/// A portable bundle of the user's research (profiles, journal, notes, watchlist, portfolio, alert rules).
public struct ResearchArchive: Codable, Sendable {
    public static let fileExtension = "autoanalyst"
    public var format = "autoanalyst-archive"
    public var version = 1
    public var exportedAt = Date()
    public var profiles: [ThesisProfile]?
    public var hypotheses: [SavedHypothesis]?
    public var notes: [String: String]?
    public var watchlist: [String]?
    public var portfolio: PaperPortfolio?
    public var alertRules: [AlertRule]?

    public init(profiles: [ThesisProfile]? = nil, hypotheses: [SavedHypothesis]? = nil, notes: [String: String]? = nil,
                watchlist: [String]? = nil, portfolio: PaperPortfolio? = nil, alertRules: [AlertRule]? = nil) {
        self.profiles = profiles
        self.hypotheses = hypotheses
        self.notes = notes
        self.watchlist = watchlist
        self.portfolio = portfolio
        self.alertRules = alertRules
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    public static func decode(_ data: Data) throws -> ResearchArchive {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        // A single exported profile is also accepted.
        if let profile = try? d.decode(ThesisProfile.self, from: data) { return ResearchArchive(profiles: [profile]) }
        let archive = try d.decode(ResearchArchive.self, from: data)
        guard archive.format == "autoanalyst-archive" else { throw CocoaError(.fileReadCorruptFile) }
        return archive
    }

    public struct MergeSummary: Sendable, Equatable {
        public var profiles = 0, hypotheses = 0, notes = 0, watchlist = 0
        public var portfolioReplaced = false, alertRules = 0
        public var description: String {
            var parts: [String] = []
            if profiles > 0 { parts.append("\(profiles) profile\(profiles == 1 ? "" : "s")") }
            if hypotheses > 0 { parts.append("\(hypotheses) hypothes\(hypotheses == 1 ? "is" : "es")") }
            if notes > 0 { parts.append("\(notes) note\(notes == 1 ? "" : "s")") }
            if watchlist > 0 { parts.append("\(watchlist) watchlist compan\(watchlist == 1 ? "y" : "ies")") }
            if alertRules > 0 { parts.append("\(alertRules) alert rule\(alertRules == 1 ? "" : "s")") }
            if portfolioReplaced { parts.append("the paper portfolio") }
            return parts.isEmpty ? "Nothing new to import." : "Imported " + parts.joined(separator: ", ") + "."
        }
    }

    /// Merges into existing data without deleting anything. Items with the same id are skipped; notes for the
    /// same ticker are appended under an "Imported" divider. The portfolio is only filled if the current one is empty.
    public func merge(profiles: inout [ThesisProfile], hypotheses: inout [SavedHypothesis], notes: inout [String: String],
                      watchlist: inout [String], portfolio: inout PaperPortfolio, alertRules: inout [AlertRule]) -> MergeSummary {
        var s = MergeSummary()
        for p in self.profiles ?? [] where !profiles.contains(where: { $0.id == p.id }) {
            profiles.append(p); s.profiles += 1
        }
        for h in self.hypotheses ?? [] where !hypotheses.contains(where: { $0.id == h.id }) {
            hypotheses.append(h); s.hypotheses += 1
        }
        hypotheses.sort { $0.createdAt > $1.createdAt }
        for (t, text) in self.notes ?? [:] where !text.isEmpty {
            if let existing = notes[t], !existing.isEmpty {
                guard !existing.contains(text) else { continue }
                notes[t] = existing + "\n\n---\n_Imported_\n\n" + text
            } else {
                notes[t] = text
            }
            s.notes += 1
        }
        for t in self.watchlist ?? [] where !watchlist.contains(t) { watchlist.append(t); s.watchlist += 1 }
        if let p = self.portfolio, portfolio.positions.isEmpty, !p.positions.isEmpty { portfolio = p; s.portfolioReplaced = true }
        for r in self.alertRules ?? [] where !alertRules.contains(where: { $0.id == r.id }) { alertRules.append(r); s.alertRules += 1 }
        return s
    }
}

/// Minimal RFC 4180 CSV writer.
public enum CSV {
    public static func escape(_ s: String) -> String {
        s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    public static func make(header: [String], rows: [[String]]) -> String {
        ([header] + rows).map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    static func number(_ v: Double?) -> String { v.map { String(format: "%.4g", $0) } ?? "" }

    public static func screenResults(_ results: [ScreenResult], profile: ThesisProfile) -> String {
        let params = profile.criteria.map(\.parameter)
        let header = ["Ticker", "Name", "Sector", "Country", "Fit", "Coverage"] + params.map(\.definition.name)
        let rows = results.map { r in
            [r.entry.ticker, r.entry.name, r.entry.sector ?? "", r.entry.country ?? "", String(format: "%.1f", r.fitScore),
             String(format: "%.0f%%", r.coverage * 100)] + params.map { number(r.entry.value($0)) }
        }
        return make(header: header, rows: rows)
    }

    public static func comparison(_ companies: [(ticker: String, name: String, values: [String: Double])]) -> String {
        let params = ParameterRegistry.all.filter { d in companies.contains { $0.values[d.id.rawValue] != nil } }
        let header = ["Metric"] + companies.map(\.ticker)
        let rows = params.map { d in [d.name] + companies.map { number($0.values[d.id.rawValue]) } }
        return make(header: header, rows: rows)
    }

    public static func portfolio(_ a: PortfolioAnalytics) -> String {
        make(header: ["Ticker", "Name", "Sector", "Value", "Weight %", "P&L %", "Beta"],
             rows: a.holdings.map { [$0.ticker, $0.name, $0.sector, String(format: "%.2f", $0.value), String(format: "%.2f", $0.weight),
                                     number($0.pnlPercent), number($0.beta)] })
    }
}

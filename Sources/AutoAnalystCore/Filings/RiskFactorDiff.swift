import Foundation

/// Compares the Risk Factors section (Item 1A) of two annual reports paragraph by paragraph:
/// added, removed and reworded paragraphs, with a word-level diff for the reworded ones.
public struct RiskDiff: Hashable, Sendable {
    public struct Modified: Hashable, Sendable, Identifiable {
        public var id: String { new }
        public let old: String
        public let new: String
        public let similarity: Double
        public let words: [WordChange]
    }

    public enum WordChange: Hashable, Sendable {
        case same(String), added(String), removed(String)
    }

    public let oldFiling: Filing
    public let newFiling: Filing
    public let added: [String]
    public let removed: [String]
    public let modified: [Modified]
    public let unchangedCount: Int
    public let oldWordCount: Int
    public let newWordCount: Int

    public var changedShare: Double {
        let total = added.count + modified.count + unchangedCount
        return total > 0 ? Double(added.count + modified.count) / Double(total) : 0
    }
}

public enum RiskFactorDiffer {
    /// Paragraphs worth comparing. Lines under 60 characters (page numbers, short headings, table
    /// fragments) are skipped; risk-factor headings are usually full sentences and are kept. A line that
    /// starts in lower case continues an unfinished paragraph: one cut by a page break or line wrapping
    /// (JPMorgan's), which would otherwise count as a removed and an added paragraph.
    public static func paragraphs(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let first = line.first, first.isLowercase, let last = out.last, !endsSentence(last) {
                out[out.count - 1] = last + " " + line
            } else if line.count >= 60 && !line.lowercased().hasPrefix("table of contents") {
                out.append(line)
            }
        }
        return out
    }

    static func endsSentence(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "”’\")' "))
        return t.last.map { ".;:?!".contains($0) } ?? true
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    static func shingles(_ normalized: String) -> Set<String> {
        let words = normalized.split(separator: " ")
        guard words.count > 1 else { return Set(words.map(String.init)) }
        return Set((0..<(words.count - 1)).map { "\(words[$0]) \(words[$0 + 1])" })
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 1 }
        let inter = a.intersection(b).count
        return Double(inter) / Double(a.count + b.count - inter)
    }

    public static func diff(old: String, new: String, oldFiling: Filing, newFiling: Filing, threshold: Double = 0.45) -> RiskDiff {
        let oldParas = paragraphs(old), newParas = paragraphs(new)
        let oldNorm = oldParas.map(normalize), newNorm = newParas.map(normalize)
        var oldUsed = Set<Int>()
        var unchanged = 0
        var unmatchedNew: [Int] = []

        // Pass 1: exact matches (after normalisation).
        var oldIndexByText: [String: [Int]] = [:]
        for (i, t) in oldNorm.enumerated() { oldIndexByText[t, default: []].append(i) }
        for (j, t) in newNorm.enumerated() {
            if var candidates = oldIndexByText[t], let i = candidates.first {
                candidates.removeFirst()
                oldIndexByText[t] = candidates
                oldUsed.insert(i)
                unchanged += 1
            } else {
                unmatchedNew.append(j)
            }
        }

        // Pass 2: best fuzzy match for the rest.
        let oldShingles = oldNorm.map(shingles)
        var added: [String] = []
        var modified: [RiskDiff.Modified] = []
        for j in unmatchedNew {
            let s = shingles(newNorm[j])
            var best: (Int, Double)?
            for (i, os) in oldShingles.enumerated() where !oldUsed.contains(i) {
                let sim = jaccard(s, os)
                if sim > (best?.1 ?? 0) { best = (i, sim) }
            }
            if let match = best, match.1 >= threshold {
                let i = match.0, sim = match.1
                oldUsed.insert(i)
                modified.append(.init(old: oldParas[i], new: newParas[j], similarity: sim,
                                      words: wordDiff(oldParas[i], newParas[j])))
            } else {
                added.append(newParas[j])
            }
        }
        let removed = oldParas.indices.filter { !oldUsed.contains($0) }.map { oldParas[$0] }
        func words(_ s: String) -> Int { s.split(whereSeparator: { $0.isWhitespace }).count }
        return RiskDiff(oldFiling: oldFiling, newFiling: newFiling, added: added, removed: removed,
                        modified: modified.sorted { $0.similarity < $1.similarity }, unchangedCount: unchanged,
                        oldWordCount: words(old), newWordCount: words(new))
    }

    /// Word-level LCS diff (paragraphs are short enough for O(n·m)).
    public static func wordDiff(_ a: String, _ b: String, maxWords: Int = 500) -> [RiskDiff.WordChange] {
        let x = Array(a.split(whereSeparator: { $0.isWhitespace }).prefix(maxWords)).map(String.init)
        let y = Array(b.split(whereSeparator: { $0.isWhitespace }).prefix(maxWords)).map(String.init)
        let n = x.count, m = y.count
        guard n > 0 || m > 0 else { return [] }
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = x[i] == y[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var out: [RiskDiff.WordChange] = []
        var i = 0, j = 0
        while i < n && j < m {
            if x[i] == y[j] { out.append(.same(x[i])); i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { out.append(.removed(x[i])); i += 1 }
            else { out.append(.added(y[j])); j += 1 }
        }
        while i < n { out.append(.removed(x[i])); i += 1 }
        while j < m { out.append(.added(y[j])); j += 1 }
        return out
    }
}

// MARK: - Claude commentary

public struct RiskDiffReview: Codable, Hashable, Sendable {
    public struct Change: Codable, Hashable, Sendable {
        public let change: String
        public let kind: String          // "new" | "expanded" | "softened" | "removed"
        public let category: String
        public let whyItMatters: String
    }
    public let summary: String
    public let overallDirection: String  // "more risk disclosed" | "similar" | "less risk disclosed"
    public let mostSignificant: [Change]
    public let boilerplateNote: String

    public static var jsonSchema: [String: Any] {
        let change: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": [
                "change": ["type": "string"],
                "kind": ["type": "string", "enum": ["new", "expanded", "softened", "removed"]],
                "category": ["type": "string"], "whyItMatters": ["type": "string"],
            ],
            "required": ["change", "kind", "category", "whyItMatters"],
        ]
        return [
            "type": "object", "additionalProperties": false,
            "properties": [
                "summary": ["type": "string"],
                "overallDirection": ["type": "string", "enum": ["more risk disclosed", "similar", "less risk disclosed"]],
                "mostSignificant": ["type": "array", "items": change],
                "boilerplateNote": ["type": "string"],
            ],
            "required": ["summary", "overallDirection", "mostSignificant", "boilerplateNote"],
        ]
    }

    public static let systemPrompt = """
    You compare a company's Risk Factors between two annual reports for a research app. Research and \
    education only: no buy/sell advice. Most year-over-year edits are legal boilerplate; your job is to find \
    the few that signal something real (a new dependency, litigation, regulatory exposure, customer \
    concentration, financing stress, a risk that materialised) and say why. Quote short phrases. Rank \
    mostSignificant from most to least important, at most 8 items. If almost everything is cosmetic, say so.
    """

    public static func prompt(company: String, diff: RiskDiff, limit: Int = 90_000) -> String {
        var s = "Company: \(company)\nOlder report: \(diff.oldFiling.form) filed \(DateFormats.ymd.string(from: diff.oldFiling.filedAt))\n"
        s += "Newer report: \(diff.newFiling.form) filed \(DateFormats.ymd.string(from: diff.newFiling.filedAt))\n"
        s += "Unchanged paragraphs: \(diff.unchangedCount); added \(diff.added.count); removed \(diff.removed.count); reworded \(diff.modified.count). "
        s += "Length \(diff.oldWordCount) → \(diff.newWordCount) words.\n\n"
        var budget = limit
        func take(_ text: String) -> String? {
            guard budget > 0 else { return nil }
            let t = String(text.prefix(min(budget, 2_500)))
            budget -= t.count
            return t
        }
        s += "## Added paragraphs\n"
        for p in diff.added { guard let t = take(p) else { break }; s += "+ \(t)\n\n" }
        s += "## Removed paragraphs\n"
        for p in diff.removed { guard let t = take(p) else { break }; s += "- \(t)\n\n" }
        s += "## Reworded paragraphs (most changed first)\n"
        for m in diff.modified {
            guard let o = take(m.old), let n = take(m.new) else { break }
            s += "BEFORE: \(o)\nAFTER: \(n)\n\n"
        }
        return s
    }
}

public extension RiskFactorDiffer {
    enum LoadError: LocalizedError {
        case notEnoughReports
        case noRiskSection(String)
        public var errorDescription: String? {
            switch self {
            case .notEnoughReports: return "Need two annual reports (10-K) to compare."
            case .noRiskSection(let date): return "Couldn't find Item 1A (Risk Factors) in the report filed \(date)."
            }
        }
    }

    /// The two most recent annual reports, oldest first.
    static func annualPair(_ filings: [Filing]) -> (Filing, Filing)? {
        let annual = filings.filter { ["10-K", "10-K405"].contains($0.form.uppercased()) }.sorted { $0.filedAt > $1.filedAt }
        guard annual.count >= 2 else { return nil }
        return (annual[1], annual[0])
    }

    static func load(provider: any FilingsProvider, ticker: String, older: Filing? = nil, newer: Filing? = nil) async throws -> RiskDiff {
        var pair: (Filing, Filing)
        if let older, let newer {
            pair = (older, newer)
        } else {
            let annual = try await provider.filings(ticker, limit: 2) { ["10-K", "10-K405"].contains($0.form.uppercased()) }
            guard let p = annualPair(annual) else { throw LoadError.notEnoughReports }
            pair = p
        }
        if pair.0.filedAt > pair.1.filedAt { pair = (pair.1, pair.0) }
        let ordered = pair
        async let oldDoc = provider.filingDocument(ticker, filing: ordered.0)
        async let newDoc = provider.filingDocument(ticker, filing: ordered.1)
        let (o, n) = try await (oldDoc, newDoc)
        guard let oldRisk = o.section("1A") else { throw LoadError.noRiskSection(DateFormats.ymd.string(from: ordered.0.filedAt)) }
        guard let newRisk = n.section("1A") else { throw LoadError.noRiskSection(DateFormats.ymd.string(from: ordered.1.filedAt)) }
        return diff(old: oldRisk.text, new: newRisk.text, oldFiling: ordered.0, newFiling: ordered.1)
    }
}

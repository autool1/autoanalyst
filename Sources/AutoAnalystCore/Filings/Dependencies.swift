import Foundation

/// Customers, suppliers, debt maturities and lawsuits that a 10-K discloses, extracted by Claude with a
/// short verbatim quote for each item, and compared year to year in code.
public struct DependencyReport: Codable, Hashable, Sendable {
    public struct Customer: Codable, Hashable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        /// % of revenue; -1 when not disclosed.
        public let revenueSharePercent: Double
        public let detail: String
        public let quote: String

        public init(name: String, revenueSharePercent: Double, detail: String, quote: String) {
            self.name = name
            self.revenueSharePercent = revenueSharePercent
            self.detail = detail
            self.quote = quote
        }
        public var share: Double? { revenueSharePercent >= 0 ? revenueSharePercent : nil }
    }

    public struct Supplier: Codable, Hashable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let dependency: String
        public let quote: String

        public init(name: String, dependency: String, quote: String) {
            self.name = name
            self.dependency = dependency
            self.quote = quote
        }
    }

    public struct Maturity: Codable, Hashable, Sendable, Identifiable {
        public var id: String { "\(year)|\(detail)" }
        /// Calendar or fiscal year the amount falls due; 0 for "thereafter".
        public let year: Int
        public let amountMillions: Double
        public let detail: String

        public init(year: Int, amountMillions: Double, detail: String) {
            self.year = year
            self.amountMillions = amountMillions
            self.detail = detail
        }
    }

    public struct Lawsuit: Codable, Hashable, Sendable, Identifiable {
        public var id: String { matter }
        public let matter: String
        public let status: String
        /// e.g. "up to $200M", "not estimable".
        public let exposure: String
        public let quote: String

        public init(matter: String, status: String, exposure: String, quote: String) {
            self.matter = matter
            self.status = status
            self.exposure = exposure
            self.quote = quote
        }
    }

    public let fiscalYear: String
    public let summary: String
    public let customers: [Customer]
    public let suppliers: [Supplier]
    public let debtMaturities: [Maturity]
    public let lawsuits: [Lawsuit]
    public let otherConcentrations: [String]

    public init(fiscalYear: String, summary: String, customers: [Customer], suppliers: [Supplier], debtMaturities: [Maturity], lawsuits: [Lawsuit], otherConcentrations: [String]) {
        self.fiscalYear = fiscalYear
        self.summary = summary
        self.customers = customers
        self.suppliers = suppliers
        self.debtMaturities = debtMaturities
        self.lawsuits = lawsuits
        self.otherConcentrations = otherConcentrations
    }

    public var totalScheduledDebtMillions: Double { debtMaturities.reduce(0) { $0 + max($1.amountMillions, 0) } }

    public static var jsonSchema: [String: Any] {
        func object(_ props: [String: Any]) -> [String: Any] {
            ["type": "object", "additionalProperties": false, "properties": props, "required": Array(props.keys).sorted()]
        }
        let str: [String: Any] = ["type": "string"]
        let num: [String: Any] = ["type": "number"]
        return object([
            "fiscalYear": str,
            "summary": str,
            "customers": ["type": "array", "items": object(["name": str, "revenueSharePercent": num, "detail": str, "quote": str])],
            "suppliers": ["type": "array", "items": object(["name": str, "dependency": str, "quote": str])],
            "debtMaturities": ["type": "array", "items": object(["year": ["type": "integer"], "amountMillions": num, "detail": str])],
            "lawsuits": ["type": "array", "items": object(["matter": str, "status": str, "exposure": str, "quote": str])],
            "otherConcentrations": ["type": "array", "items": str],
        ])
    }

    public static let systemPrompt = """
    You extract dependencies and obligations from a company's annual report (10-K) for a research app. \
    Research and education only: no buy/sell advice. Use only what the filing says; never guess.
    - customers: named customers or customer groups the filing says are significant (e.g. "accounted for 14% \
    of revenue"). revenueSharePercent is the disclosed percentage for the latest year, or -1 if none is given. \
    If customers are unnamed ("Customer A"), use the filing's label.
    - suppliers: single-source or critical suppliers, contract manufacturers, licensors.
    - debtMaturities: the scheduled principal repayments of debt by year as stated (usually a table in the \
    debt note). amountMillions in USD millions; year 0 means "thereafter". Leave empty if not disclosed.
    - lawsuits: material legal proceedings and regulatory actions, with status and any quantified exposure.
    - otherConcentrations: other notable concentrations (a country, a product, a regulator, a single facility).
    - quote: a short verbatim phrase (under 25 words) from the filing that supports the item.
    - summary: two or three sentences on what matters most. fiscalYear: e.g. "FY2025".
    """

    /// The parts of a 10-K that hold these facts, within `limit` characters: business, risk factors, legal
    /// proceedings and MD&A, then paragraphs from the rest (notes) that mention the relevant words.
    public static func excerpt(_ doc: FilingDocument, limit: Int = 200_000) -> String {
        let keys = ["1", "1A", "3", "7"]
        var out = ""
        for key in keys {
            guard let s = doc.section(key) else { continue }
            let room = limit / 2 / keys.count
            out += "<section title=\"\(s.title)\">\n\(s.text.count > room ? String(s.text.prefix(room)) + "\n[…]" : s.text)\n</section>\n\n"
        }
        let words = ["maturit", "principal payments", "customer", "concentration", "supplier", "sole source", "single source",
                     "litigation", "lawsuit", "legal proceedings", "contingenc", "settlement"]
        var notes = ""
        var schedules = 0
        for s in doc.sections where !keys.contains(s.key.uppercased()) {
            let lines = s.text.components(separatedBy: "\n")
            var i = 0
            while i < lines.count {
                let p = lines[i], lower = p.lowercased()
                // A debt maturity schedule is a table of short rows (year, amount) that carry no keyword themselves:
                // keep the table under its introduction ("Annual maturities of long-term debt … are as follows").
                if Self.introducesDebtSchedule(lower), schedules < 30_000 {
                    // The table ends at the next paragraph of prose.
                    var block = lines[i] + "\n", j = i + 1
                    while j < lines.count && block.count < 3_000 && lines[j].count < 200 { block += lines[j] + "\n"; j += 1 }
                    if out.count + notes.count + block.count > limit { break }
                    notes += block
                    schedules += block.count
                    i = j
                    continue
                }
                if p.count > 60, words.contains(where: { lower.contains($0) }) {
                    if out.count + notes.count + p.count > limit { break }
                    notes += p + "\n"
                }
                i += 1
            }
        }
        if !notes.isEmpty { out += "<section title=\"Relevant paragraphs from the rest of the filing\">\n\(notes)</section>\n" }
        return out
    }

    static func introducesDebtSchedule(_ lower: String) -> Bool {
        lower.count < 1_200   // JPMorgan's introduction is a 742-character paragraph
            && ["maturit", "principal payments", "principal amount"].contains { lower.contains($0) }
            && ["debt", "notes", "borrowings"].contains { lower.contains($0) }
            && (["as follows", "following table"].contains { lower.contains($0) } || lower.trimmingCharacters(in: .whitespaces).hasSuffix(":"))
    }

    public static func prompt(company: String, filing: Filing, document: FilingDocument) -> String {
        "Company: \(company)\nFiling: \(filing.form) filed \(DateFormats.ymd.string(from: filing.filedAt))"
            + (filing.reportDate.map { " for the period ending \($0)" } ?? "") + "\n\n" + excerpt(document)
            + "\nExtract the dependencies and obligations."
    }
}

/// What changed between two years' reports.
public struct DependencyChanges: Hashable, Sendable {
    public struct ShareChange: Hashable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let before: Double
        public let after: Double
    }

    public let newCustomers: [String]
    public let droppedCustomers: [String]
    public let customerShareChanges: [ShareChange]
    public let newSuppliers: [String]
    public let droppedSuppliers: [String]
    public let newLawsuits: [String]
    public let resolvedOrDroppedLawsuits: [String]
    /// Total scheduled debt, USD millions.
    public let debtBefore: Double
    public let debtAfter: Double

    public var isEmpty: Bool {
        newCustomers.isEmpty && droppedCustomers.isEmpty && customerShareChanges.isEmpty && newSuppliers.isEmpty
            && droppedSuppliers.isEmpty && newLawsuits.isEmpty && resolvedOrDroppedLawsuits.isEmpty && abs(debtAfter - debtBefore) < 1
    }

    /// Names compared loosely: case, punctuation and legal suffixes ignored ("Walmart Inc." = "WALMART").
    static func key(_ name: String) -> String { NameIndex.compact(name) }

    public static func compare(older: DependencyReport, newer: DependencyReport) -> DependencyChanges {
        func diff(_ a: [String], _ b: [String]) -> (added: [String], removed: [String]) {
            let ka = Set(a.map(key)), kb = Set(b.map(key))
            return (b.filter { !ka.contains(key($0)) }, a.filter { !kb.contains(key($0)) })
        }
        let c = diff(older.customers.map(\.name), newer.customers.map(\.name))
        let s = diff(older.suppliers.map(\.name), newer.suppliers.map(\.name))
        let l = diff(older.lawsuits.map(\.matter), newer.lawsuits.map(\.matter))
        let oldShares = Dictionary(older.customers.compactMap { c in c.share.map { (key(c.name), $0) } }, uniquingKeysWith: { a, _ in a })
        let shareChanges = newer.customers.compactMap { c -> DependencyChanges.ShareChange? in
            guard let now = c.share, let then = oldShares[key(c.name)], abs(now - then) >= 1 else { return nil }
            return .init(name: c.name, before: then, after: now)
        }
        return DependencyChanges(newCustomers: c.added, droppedCustomers: c.removed, customerShareChanges: shareChanges,
                                 newSuppliers: s.added, droppedSuppliers: s.removed, newLawsuits: l.added, resolvedOrDroppedLawsuits: l.removed,
                                 debtBefore: older.totalScheduledDebtMillions, debtAfter: newer.totalScheduledDebtMillions)
    }
}

public extension FilingAnalyst {
    /// Extracts one 10-K's dependencies (one Claude call with structured output).
    func dependencies(company: String, filing: Filing, document: FilingDocument) async throws -> DependencyReport {
        var final: AnthropicClient.ClaudeResponse?
        for try await event in client.stream(system: DependencyReport.systemPrompt,
                                             messages: [.init(role: "user", content: DependencyReport.prompt(company: company, filing: filing, document: document))],
                                             schema: DependencyReport.jsonSchema, maxTokens: 16_000) {
            if case .done(let r) = event { final = r }
        }
        guard let r = final else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
        return try ResearchAssistant.decode(DependencyReport.self, from: r.text)
    }
}

import Foundation

/// What a proxy statement (DEF 14A) discloses about pay, the board, ownership and related parties,
/// extracted by Claude; judgements are worked out in code (`ProxyAnalysis`).
/// Money is in USD millions; -1 means "not disclosed".
public struct ProxyReport: Codable, Hashable, Sendable {
    public struct CEOPay: Codable, Hashable, Sendable {
        public let name: String
        public let totalPay: Double
        public let priorTotalPay: Double
        public let salary: Double
        public let bonus: Double
        public let stockAwards: Double
        public let optionAwards: Double
        public let nonEquityIncentive: Double
        public let other: Double

        public init(name: String, totalPay: Double, priorTotalPay: Double, salary: Double, bonus: Double, stockAwards: Double,
                    optionAwards: Double, nonEquityIncentive: Double, other: Double) {
            self.name = name
            self.totalPay = totalPay
            self.priorTotalPay = priorTotalPay
            self.salary = salary
            self.bonus = bonus
            self.stockAwards = stockAwards
            self.optionAwards = optionAwards
            self.nonEquityIncentive = nonEquityIncentive
            self.other = other
        }
    }

    /// One row of the "pay versus performance" table.
    public struct PayVersusPerformance: Codable, Hashable, Sendable {
        public let year: Int
        /// Compensation actually paid to the CEO (principal executive officer), USD millions.
        public let ceoCompensationActuallyPaid: Double
        /// Value of $100 invested at the start of the table's period.
        public let tsrValueOf100: Double
        public let netIncome: Double

        public init(year: Int, ceoCompensationActuallyPaid: Double, tsrValueOf100: Double, netIncome: Double) {
            self.year = year
            self.ceoCompensationActuallyPaid = ceoCompensationActuallyPaid
            self.tsrValueOf100 = tsrValueOf100
            self.netIncome = netIncome
        }
    }

    public struct Board: Codable, Hashable, Sendable {
        public let directors: Int
        public let independent: Int
        public let ceoIsChair: Bool
        public let leadIndependentDirector: Bool

        public init(directors: Int, independent: Int, ceoIsChair: Bool, leadIndependentDirector: Bool) {
            self.directors = directors
            self.independent = independent
            self.ceoIsChair = ceoIsChair
            self.leadIndependentDirector = leadIndependentDirector
        }
    }

    public struct Holder: Codable, Hashable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let percent: Double

        public init(name: String, percent: Double) {
            self.name = name
            self.percent = percent
        }
    }

    public struct Ownership: Codable, Hashable, Sendable {
        /// "All directors and executive officers as a group", % of shares outstanding (-1 if not given).
        public let directorsAndOfficersPercent: Double
        public let asOf: String
        /// Holders of 5% or more.
        public let majorHolders: [Holder]

        public init(directorsAndOfficersPercent: Double, asOf: String, majorHolders: [Holder]) {
            self.directorsAndOfficersPercent = directorsAndOfficersPercent
            self.asOf = asOf
            self.majorHolders = majorHolders
        }
    }

    public struct RelatedParty: Codable, Hashable, Sendable, Identifiable {
        public var id: String { counterparty + description }
        public let counterparty: String
        public let description: String
        public let amount: Double

        public init(counterparty: String, description: String, amount: Double) {
            self.counterparty = counterparty
            self.description = description
            self.amount = amount
        }
    }

    public let fiscalYear: String
    public let summary: String
    public let ceo: CEOPay
    /// CEO pay as a multiple of the median employee's (-1 if not given).
    public let payRatio: Double
    public let payVersusPerformance: [PayVersusPerformance]
    public let board: Board
    public let ownership: Ownership
    public let relatedParties: [RelatedParty]
    /// Support for last year's say-on-pay vote, % of votes cast (-1 if not mentioned).
    public let sayOnPaySupport: Double
    public let shareholderProposals: [String]

    public init(fiscalYear: String, summary: String, ceo: CEOPay, payRatio: Double, payVersusPerformance: [PayVersusPerformance],
                board: Board, ownership: Ownership, relatedParties: [RelatedParty], sayOnPaySupport: Double, shareholderProposals: [String]) {
        self.fiscalYear = fiscalYear
        self.summary = summary
        self.ceo = ceo
        self.payRatio = payRatio
        self.payVersusPerformance = payVersusPerformance
        self.board = board
        self.ownership = ownership
        self.relatedParties = relatedParties
        self.sayOnPaySupport = sayOnPaySupport
        self.shareholderProposals = shareholderProposals
    }

    public static var jsonSchema: [String: Any] {
        func object(_ props: [String: Any]) -> [String: Any] {
            ["type": "object", "additionalProperties": false, "properties": props, "required": Array(props.keys).sorted()]
        }
        let str: [String: Any] = ["type": "string"], num: [String: Any] = ["type": "number"]
        let int: [String: Any] = ["type": "integer"], bool: [String: Any] = ["type": "boolean"]
        return object([
            "fiscalYear": str, "summary": str, "payRatio": num, "sayOnPaySupport": num,
            "ceo": object(["name": str, "totalPay": num, "priorTotalPay": num, "salary": num, "bonus": num, "stockAwards": num,
                           "optionAwards": num, "nonEquityIncentive": num, "other": num]),
            "payVersusPerformance": ["type": "array", "items": object(["year": int, "ceoCompensationActuallyPaid": num,
                                                                       "tsrValueOf100": num, "netIncome": num])],
            "board": object(["directors": int, "independent": int, "ceoIsChair": bool, "leadIndependentDirector": bool]),
            "ownership": object(["directorsAndOfficersPercent": num, "asOf": str,
                                 "majorHolders": ["type": "array", "items": object(["name": str, "percent": num])]]),
            "relatedParties": ["type": "array", "items": object(["counterparty": str, "description": str, "amount": num])],
            "shareholderProposals": ["type": "array", "items": str],
        ])
    }

    public static let systemPrompt = """
    You read a company's proxy statement (DEF 14A) for a research app and record what it discloses, in a fixed \
    format. Research and education only. Use only what the document says; never estimate.
    - Money in USD millions (e.g. 14.2 for $14,200,000). Use -1 for anything not disclosed.
    - ceo: the principal executive officer's row of the Summary Compensation Table for the latest year \
    (totalPay) and the year before (priorTotalPay), with its components.
    - payRatio: the CEO pay ratio ("x to 1"), as x.
    - payVersusPerformance: every row of the Pay Versus Performance table: compensation actually paid to the \
    CEO (if there were two CEOs in a year, add them), the company's TSR as the value of a $100 investment, and \
    net income.
    - board: director nominees, how many are independent, whether the CEO is also chair, and whether there is a \
    lead independent director.
    - ownership: from the security ownership table, "all directors and executive officers as a group" as % of \
    shares outstanding (if the table gives several share classes, the % of total voting power is not wanted: use \
    the % of the main class, or -1 if unclear), the table's as-of date, and every holder of 5% or more with %.
    - relatedParties: transactions with related persons the proxy describes, with amounts (-1 if none given).
    - sayOnPaySupport: the % of votes cast in favour of last year's say-on-pay vote if the proxy mentions it.
    - shareholderProposals: one line each.
    - summary: two or three sentences on what stands out.
    """

    /// What to look for, most important first, with how much text after a match to keep, in characters:
    /// filers often put every table cell on its own line, so a table title needs a long window.
    static let passageGroups: [(keywords: [String], chars: Int)] = [
        (["summary compensation"], 9_000),   // Walmart titles it "Summary Compensation"
        (["pay versus performance", "compensation actually paid"], 7_000),
        (["security ownership of", "beneficial ownership of", "stock ownership of", "all directors and executive officers as a group",
          "directors and executive officers as a group", "as a group (", "greater than 5%", "more than 5%", "more than five percent"], 7_000),
        (["pay ratio"], 2_500),
        (["related person", "related party", "related-person", "related-party", "certain relationships and related"], 3_000),
        (["say-on-pay", "say on pay", "advisory vote to approve"], 2_000),
        (["lead independent director", "director independence", "board leadership structure", "independent chair",
          "are independent", "is independent"], 2_500),
        (["shareholder proposal", "stockholder proposal"], 1_500),
    ]

    /// The passages that hold these facts, within `limit` characters. Each group gets its own budget, so a
    /// common phrase can't crowd out the rest. Within a group, the passages with the most figures ("1,500,000")
    /// come first, which finds the table itself rather than mentions of it, then short lines (headings).
    public static func excerpt(_ doc: FilingDocument, limit: Int = 150_000) -> String {
        let lines = doc.sections.flatMap { $0.text.components(separatedBy: "\n") }.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let lower = lines.map { $0.lowercased() }
        // Each line joined to the next: hard-wrapped proxies (Apple's) break phrases across lines.
        let joined = lower.indices.map { $0 + 1 < lower.count ? lower[$0] + " " + lower[$0 + 1] : lower[$0] }
        let numberRE = try? NSRegularExpression(pattern: #"\d{1,3}(?:,\d{3})+"#)
        var figuresBefore = [0]   // figuresBefore[j]: grouped numbers in lines 0..<j
        for l in lines { figuresBefore.append(figuresBefore.last! + (numberRE?.numberOfMatches(in: l, range: NSRange(location: 0, length: (l as NSString).length)) ?? 0)) }
        let groupBudget = limit / passageGroups.count * 2
        var keep = IndexSet()
        var used = 0
        for group in passageGroups {
            let windowChars = min(group.chars, groupBudget)
            let candidates: [(start: Int, end: Int, figures: Int)] = lower.indices
                .filter { i in group.keywords.contains { k in
                    // On this line, or across the break to the next (but not wholly on the next line: that's its own match).
                    lower[i].contains(k) || (joined[i].contains(k) && !(i + 1 < lower.count && lower[i + 1].contains(k)))
                } }
                .map { i in
                    var end = i, chars = 0
                    while end < lines.count && chars < windowChars { chars += lines[end].count + 1; end += 1 }
                    return (i, end, figuresBefore[end] - figuresBefore[i])
                }
                .sorted { a, b in
                    (-a.figures, lines[a.start].count > 100 ? 1 : 0, a.start) < (-b.figures, lines[b.start].count > 100 ? 1 : 0, b.start)
                }
            var groupUsed = 0
            for c in candidates {
                let window = IndexSet(integersIn: c.start..<c.end).subtracting(keep)
                let size = window.reduce(0) { $0 + lines[$1].count + 1 }
                if size == 0 { continue }
                if groupUsed + size > groupBudget || used + size > limit { break }
                keep.formUnion(window)
                groupUsed += size
                used += size
            }
        }
        var out = ""
        var last = -2
        for i in keep {
            if i != last + 1 { out += "\n[…]\n" }
            out += lines[i] + "\n"
            last = i
        }
        return out
    }

    public static func prompt(company: String, filing: Filing, document: FilingDocument) -> String {
        "Company: \(company)\nFiling: \(filing.form) filed \(DateFormats.ymd.string(from: filing.filedAt))\n\n"
            + excerpt(document) + "\n\nRecord what the proxy statement discloses."
    }

    public static func isProxy(_ f: Filing) -> Bool { f.form.uppercased() == "DEF 14A" }
}

public struct SavedProxy: Codable, Hashable, Sendable {
    public let ticker: String
    public let filedAt: Date
    public let report: ProxyReport

    public init(ticker: String, filedAt: Date, report: ProxyReport) {
        self.ticker = ticker
        self.filedAt = filedAt
        self.report = report
    }
}

/// Judgements on a proxy, made in code from the extracted figures.
public struct ProxyAnalysis: Hashable, Sendable {
    public let payChangePercent: Double?
    /// Years where CEO pay actually paid and shareholder returns moved the same way, out of years compared.
    public let alignedYears: Int
    public let comparedYears: Int
    public let independencePercent: Double?
    public let flags: [String]

    public init(_ r: ProxyReport) {
        payChangePercent = r.ceo.totalPay > 0 && r.ceo.priorTotalPay > 0 ? (r.ceo.totalPay / r.ceo.priorTotalPay - 1) * 100 : nil
        let rows = r.payVersusPerformance.filter { $0.tsrValueOf100 > 0 }.sorted { $0.year < $1.year }
        var aligned = 0, compared = 0
        if rows.count >= 2 {
            for i in 1..<rows.count {
                let pay = rows[i].ceoCompensationActuallyPaid - rows[i - 1].ceoCompensationActuallyPaid
                let tsr = rows[i].tsrValueOf100 - rows[i - 1].tsrValueOf100
                guard pay != 0, tsr != 0 else { continue }
                compared += 1
                if (pay > 0) == (tsr > 0) { aligned += 1 }
            }
        }
        alignedYears = aligned
        comparedYears = compared
        independencePercent = r.board.directors > 0 ? Double(r.board.independent) / Double(r.board.directors) * 100 : nil

        var f: [String] = []
        if r.board.ceoIsChair && !r.board.leadIndependentDirector { f.append("The CEO also chairs the board, with no lead independent director.") }
        if let ind = independencePercent, ind < 67 { f.append(String(format: "Only %.0f%% of directors are independent.", ind)) }
        if let change = payChangePercent, change > 25, rows.count >= 2,
           rows[rows.count - 1].tsrValueOf100 < rows[rows.count - 2].tsrValueOf100 {
            f.append(String(format: "CEO pay rose %.0f%% in a year when shareholder returns fell.", change))
        }
        if compared >= 2, aligned * 2 < compared { f.append("CEO pay actually paid moved against shareholder returns in most years.") }
        if r.sayOnPaySupport >= 0, r.sayOnPaySupport < 70 { f.append(String(format: "Only %.0f%% support in last year's say-on-pay vote.", r.sayOnPaySupport)) }
        let material = r.relatedParties.filter { $0.amount < 0 || $0.amount >= 1 }
        if !material.isEmpty { f.append("\(material.count) related-party transaction\(material.count == 1 ? "" : "s") disclosed.") }
        flags = f
    }
}

public enum ProxyOwnership {
    /// Ticker → directors-and-officers ownership % from proxies filed in the last 15 months (the newest per ticker).
    /// The company's own figure is better than the Form 4 estimate, which misses holders who rarely trade.
    public static func overrides(_ saved: [SavedProxy], now: Date = Date()) -> [String: Double] {
        var latest: [String: SavedProxy] = [:]
        for s in saved where now.timeIntervalSince(s.filedAt) < 456 * 86_400 && s.report.ownership.directorsAndOfficersPercent >= 0 {
            if let cur = latest[s.ticker], cur.filedAt >= s.filedAt { continue }
            latest[s.ticker] = s
        }
        return latest.mapValues { min(100, $0.report.ownership.directorsAndOfficersPercent) }
    }

    public static func apply(_ overrides: [String: Double], to universe: [UniverseEntry]) -> [UniverseEntry] {
        universe.map { e in
            guard let v = overrides[e.ticker] else { return e }
            var c = e
            c.values[ParameterID.insiderOwnership.rawValue] = v
            return c
        }
    }
}

public extension FilingAnalyst {
    /// Extracts one proxy statement (one Claude call with structured output).
    func proxy(company: String, filing: Filing, document: FilingDocument) async throws -> ProxyReport {
        var final: AnthropicClient.ClaudeResponse?
        for try await event in client.stream(system: ProxyReport.systemPrompt,
                                             messages: [.init(role: "user", content: ProxyReport.prompt(company: company, filing: filing, document: document))],
                                             schema: ProxyReport.jsonSchema, maxTokens: 16_000) {
            if case .done(let r) = event { final = r }
        }
        guard let r = final else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
        return try ResearchAssistant.decode(ProxyReport.self, from: r.text)
    }
}

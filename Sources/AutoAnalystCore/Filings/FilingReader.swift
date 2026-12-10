import Foundation

// MARK: - Line items from a specific filing

public struct LineItemSpec: Sendable, Hashable {
    public let key: String
    public let label: String
    public let tags: [String]
    public let unit: String
    public let isFlow: Bool
    /// Words used to find MD&A paragraphs that discuss this line.
    public let keywords: [String]
}

public enum LineItemCatalog {
    public static let items: [LineItemSpec] = [
        LineItemSpec(key: "revenue", label: "Revenue", tags: ["Revenues", "RevenueFromContractWithCustomerExcludingAssessedTax", "SalesRevenueNet",
                                                                "RevenueFromContractWithCustomerIncludingAssessedTax"],
                     unit: "USD", isFlow: true, keywords: ["revenue", "net sales", "sales"]),
        LineItemSpec(key: "costOfRevenue", label: "Cost of revenue", tags: ["CostOfRevenue", "CostOfGoodsAndServicesSold"],
                     unit: "USD", isFlow: true, keywords: ["cost of revenue", "cost of sales", "cost of goods"]),
        LineItemSpec(key: "grossProfit", label: "Gross profit", tags: ["GrossProfit"], unit: "USD", isFlow: true,
                     keywords: ["gross margin", "gross profit"]),
        LineItemSpec(key: "rnd", label: "R&D expense", tags: ["ResearchAndDevelopmentExpense"], unit: "USD", isFlow: true,
                     keywords: ["research and development", "r&d"]),
        LineItemSpec(key: "sga", label: "SG&A expense", tags: ["SellingGeneralAndAdministrativeExpense"], unit: "USD", isFlow: true,
                     keywords: ["selling, general", "sg&a", "administrative"]),
        LineItemSpec(key: "operatingIncome", label: "Operating income", tags: ["OperatingIncomeLoss"], unit: "USD", isFlow: true,
                     keywords: ["operating income", "operating margin", "income from operations"]),
        LineItemSpec(key: "interestExpense", label: "Interest expense", tags: ["InterestExpense", "InterestExpenseNonoperating"], unit: "USD",
                     isFlow: true, keywords: ["interest expense"]),
        LineItemSpec(key: "incomeTax", label: "Income tax", tags: ["IncomeTaxExpenseBenefit"], unit: "USD", isFlow: true,
                     keywords: ["effective tax rate", "income tax"]),
        LineItemSpec(key: "netIncome", label: "Net income", tags: ["NetIncomeLoss", "ProfitLoss"], unit: "USD", isFlow: true,
                     keywords: ["net income", "net loss", "net earnings"]),
        LineItemSpec(key: "eps", label: "EPS (diluted)", tags: ["EarningsPerShareDiluted"], unit: "USD/shares", isFlow: true,
                     keywords: ["per diluted share", "earnings per share", "diluted"]),
        LineItemSpec(key: "dilutedShares", label: "Diluted shares", tags: ["WeightedAverageNumberOfDilutedSharesOutstanding"], unit: "shares",
                     isFlow: true, keywords: ["repurchase", "buyback", "shares outstanding"]),
        LineItemSpec(key: "operatingCashFlow", label: "Operating cash flow", tags: ["NetCashProvidedByUsedInOperatingActivities"], unit: "USD",
                     isFlow: true, keywords: ["cash provided by operating", "operating activities", "cash flow"]),
        LineItemSpec(key: "capex", label: "Capital expenditures", tags: ["PaymentsToAcquirePropertyPlantAndEquipment"], unit: "USD",
                     isFlow: true, keywords: ["capital expenditure", "property and equipment", "capex"]),
        LineItemSpec(key: "buybacks", label: "Share repurchases", tags: ["PaymentsForRepurchaseOfCommonStock"], unit: "USD", isFlow: true,
                     keywords: ["repurchase", "buyback"]),
        LineItemSpec(key: "dividends", label: "Dividends paid", tags: ["PaymentsOfDividends", "PaymentsOfDividendsCommonStock"], unit: "USD",
                     isFlow: true, keywords: ["dividend"]),
        LineItemSpec(key: "cash", label: "Cash & equivalents", tags: ["CashAndCashEquivalentsAtCarryingValue",
                                                                       "CashCashEquivalentsRestrictedCashAndRestrictedCashEquivalents"],
                     unit: "USD", isFlow: false, keywords: ["cash and cash equivalents", "liquidity"]),
        LineItemSpec(key: "inventory", label: "Inventory", tags: ["InventoryNet"], unit: "USD", isFlow: false, keywords: ["inventor"]),
        LineItemSpec(key: "receivables", label: "Accounts receivable", tags: ["AccountsReceivableNetCurrent"], unit: "USD", isFlow: false,
                     keywords: ["receivable"]),
        LineItemSpec(key: "totalAssets", label: "Total assets", tags: ["Assets"], unit: "USD", isFlow: false, keywords: ["total assets"]),
        LineItemSpec(key: "longTermDebt", label: "Long-term debt", tags: ["LongTermDebtNoncurrent", "LongTermDebt"], unit: "USD", isFlow: false,
                     keywords: ["debt", "notes", "borrowing"]),
        LineItemSpec(key: "totalLiabilities", label: "Total liabilities", tags: ["Liabilities"], unit: "USD", isFlow: false,
                     keywords: ["liabilities"]),
        LineItemSpec(key: "equity", label: "Shareholders' equity", tags: ["StockholdersEquity"], unit: "USD", isFlow: false,
                     keywords: ["stockholders' equity", "shareholders' equity"]),
    ]
}

public struct FactPoint: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(start ?? "")|\(end)" }
    public let start: String?
    public let end: String
    public let value: Double
    public let form: String?
    public let filed: String?
    public let accession: String?

    public init(start: String?, end: String, value: Double, form: String?, filed: String?, accession: String?) {
        self.start = start
        self.end = end
        self.value = value
        self.form = form
        self.filed = filed
        self.accession = accession
    }

    public var endDate: Date? { DateFormats.ymd.date(from: end) }

    public var durationDays: Double? {
        guard let s = start.flatMap(DateFormats.ymd.date(from:)), let e = endDate else { return nil }
        return e.timeIntervalSince(s) / 86_400
    }
}

public struct FilingLineItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { spec.key }
    public let spec: LineItemSpec
    public let current: FactPoint
    public let prior: FactPoint?
    /// Same-length periods over time, oldest first (up to 12).
    public let history: [FactPoint]
    /// True when only a year-to-date figure was reported (common for 10-Q cash-flow lines).
    public var yearToDate = false
    /// The prior-year figure as first reported, when it differs from the latest (restated) one.
    public var priorAsFirstReported: FactPoint?

    public var displayLabel: String { spec.label + (yearToDate ? " (year to date)" : "") }

    public var yoyPercent: Double? {
        guard let p = prior?.value, p != 0 else { return nil }
        return (current.value / p - 1) * 100 * (p < 0 ? -1 : 1)
    }
}

extension LineItemSpec: Codable {}

public struct FilingNumbers: Codable, Hashable, Sendable {
    public let periodEnd: String
    /// "3 months", "12 months", "point in time" etc.
    public let periodLabel: String
    public let items: [FilingLineItem]

    public func item(_ key: String) -> FilingLineItem? { items.first { $0.spec.key == key } }

    public func ratio(_ num: String, _ den: String) -> Double? {
        // Never mix a quarter with a year-to-date figure.
        guard let a = item(num), let b = item(den), a.yearToDate == b.yearToDate, b.current.value != 0 else { return nil }
        return a.current.value / b.current.value * 100
    }
}

public extension XBRLFacts {
    /// Extracts the line items reported in one filing (matched by accession number), with the
    /// prior-year comparable and a history of same-length periods.
    static func filingNumbers(from obj: Any, filing: Filing) -> FilingNumbers? {
        guard let root = obj as? [String: Any], let facts = root["facts"] as? [String: Any],
              let gaap = facts["us-gaap"] as? [String: Any] else { return nil }
        let accn = filing.accessionNumber
        let annual = ["10-K", "10-K/A", "20-F", "20-F/A", "40-F"].contains(filing.form.uppercased())
        let targetDays: ClosedRange<Double> = annual ? 340...380 : 80...100

        func points(_ tag: String, unit: String) -> [FactPoint] {
            guard let concept = gaap[tag] as? [String: Any], let units = concept["units"] as? [String: Any],
                  let entries = units[unit] as? [[String: Any]] else { return [] }
            return entries.compactMap { e in
                guard let end = e.string("end"), let v = e.double("val") else { return nil }
                return FactPoint(start: e.string("start"), end: end, value: v, form: e.string("form"),
                                 filed: e.string("filed"), accession: e.string("accn"))
            }
        }

        // Period end: the latest end date among this filing's flow facts of the target length.
        var periodEnd: String?
        for tag in ["Revenues", "RevenueFromContractWithCustomerExcludingAssessedTax", "NetIncomeLoss", "OperatingIncomeLoss", "Assets"] {
            let own = points(tag, unit: "USD").filter { $0.accession == accn }
            let candidates = own.filter { p in p.durationDays.map { targetDays.contains($0) } ?? true }
            if let e = candidates.map(\.end).max() { periodEnd = e; break }
        }
        guard let periodEnd, let periodEndDate = DateFormats.ymd.date(from: periodEnd) else { return nil }

        func lineItem(_ spec: LineItemSpec, tag: String, window: ClosedRange<Double>?, yearToDate: Bool) -> FilingLineItem? {
            let all = points(tag, unit: spec.unit).filter { p in
                guard let window else { return p.start == nil }          // instant (balance sheet)
                return p.durationDays.map { window.contains($0) } ?? false
            }
            let atEnd = all.filter { $0.end == periodEnd }
            // Prefer the value as reported in this filing; otherwise the latest-filed one.
            guard let current = atEnd.first(where: { $0.accession == accn })
                ?? atEnd.max(by: { ($0.filed ?? "") < ($1.filed ?? "") }) else { return nil }
            // Latest-filed value per period end.
            var byEnd: [String: FactPoint] = [:]
            for p in all {
                if let existing = byEnd[p.end], (existing.filed ?? "") >= (p.filed ?? "") { continue }
                byEnd[p.end] = p
            }
            let history = byEnd.values.filter { $0.end <= periodEnd }.sorted { $0.end < $1.end }.suffix(12)
            let prior = byEnd.values.first { p in
                guard let d = p.endDate else { return false }
                return abs(periodEndDate.timeIntervalSince(d) / 86_400 - 365) < 20
            }
            let firstReported = prior.flatMap { pr in
                all.filter { $0.end == pr.end }.min { ($0.filed ?? "") < ($1.filed ?? "") }
            }
            return FilingLineItem(spec: spec, current: current, prior: prior, history: Array(history), yearToDate: yearToDate,
                                  priorAsFirstReported: firstReported?.value == prior?.value ? nil : firstReported)
        }

        var items: [FilingLineItem] = []
        for spec in LineItemCatalog.items {
            var found: FilingLineItem?
            for tag in spec.tags {
                found = lineItem(spec, tag: tag, window: spec.isFlow ? targetDays : nil, yearToDate: false)
                if found != nil { break }
            }
            // 10-Q cash-flow statements are usually year-to-date only (6 or 9 months).
            if found == nil, spec.isFlow, !annual {
                for tag in spec.tags {
                    let ytd = points(tag, unit: spec.unit)
                        .filter { $0.end == periodEnd && $0.accession == accn }
                        .compactMap(\.durationDays).filter { $0 > 120 && $0 < 300 }.max()
                    guard let days = ytd else { continue }
                    found = lineItem(spec, tag: tag, window: (days - 15)...(days + 15), yearToDate: true)
                    if found != nil { break }
                }
            }
            if let found { items.append(found) }
        }
        return FilingNumbers(periodEnd: periodEnd, periodLabel: annual ? "12 months" : "3 months", items: items)
    }
}

// MARK: - Document text

public struct FilingSection: Codable, Hashable, Sendable, Identifiable {
    public var id: String { key }
    /// e.g. "1A", "7", "EX-99.1"
    public let key: String
    public let title: String
    public let text: String
}

public struct FilingDocument: Codable, Hashable, Sendable {
    public let sections: [FilingSection]
    public let sourceURLs: [URL]

    public var fullText: String { sections.map { "## \($0.title)\n\n\($0.text)" }.joined(separator: "\n\n") }

    public func section(_ key: String) -> FilingSection? { sections.first { $0.key.uppercased() == key.uppercased() } }

    /// Paragraphs mentioning any keyword, preferring MD&A, for explaining a number.
    public func paragraphs(matching keywords: [String], limit: Int = 8) -> [String] {
        let preferred = sections.sorted { a, b in
            (a.key == "7" || a.key == "2" || a.key.hasPrefix("EX-99")) && !(b.key == "7" || b.key == "2" || b.key.hasPrefix("EX-99"))
        }
        var out: [String] = []
        for s in preferred {
            for para in s.text.components(separatedBy: "\n") where para.count > 80 {
                let lower = para.lowercased()
                if keywords.contains(where: { lower.contains($0) }) {
                    out.append(String(para.prefix(1_200)))
                    if out.count >= limit { return out }
                }
            }
        }
        return out
    }
}

public enum HTMLText {
    /// Fast, dependency-free HTML → plain text good enough for filings.
    public static func extract(_ html: String) -> String {
        var s = html
        let rules: [(String, String)] = [
            ("(?is)<ix:header>.*?</ix:header>", " "),
            ("(?is)<(script|style|head)\\b[^>]*>.*?</\\1>", " "),
            ("(?is)<div[^>]*display:\\s*none[^>]*>.*?</div>", " "),
            ("(?i)<br\\s*/?>", "\n"),
            ("(?i)</(p|div|tr|li|h[1-6]|table)>", "\n"),
            ("(?i)</t[dh]>", " \t "),
            ("(?s)<[^>]+>", ""),
        ]
        for (pattern, template) in rules {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ s: String) -> String {
        var out = s
        let named = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'",
                     "&rsquo;": "’", "&lsquo;": "‘", "&ldquo;": "“", "&rdquo;": "”", "&mdash;": "—", "&ndash;": "–",
                     "&bull;": "•", "&#160;": " ", "&#8217;": "’", "&#8220;": "“", "&#8221;": "”", "&#8212;": "—", "&#8211;": "–"]
        for (k, v) in named { out = out.replacingOccurrences(of: k, with: v) }
        // Remaining numeric entities.
        guard let re = try? NSRegularExpression(pattern: "&#(x?)([0-9A-Fa-f]+);") else { return out }
        let ns = out as NSString
        var result = ""
        var last = 0
        for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let hex = ns.substring(with: m.range(at: 1)) == "x"
            let num = ns.substring(with: m.range(at: 2))
            if let code = UInt32(num, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
            }
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}

public enum FilingSections {
    static let titles10K: [String: String] = [
        "1": "Business", "1A": "Risk Factors", "1B": "Unresolved Staff Comments", "1C": "Cybersecurity", "2": "Properties",
        "3": "Legal Proceedings", "5": "Market for Common Equity", "7": "Management's Discussion & Analysis",
        "7A": "Market Risk", "8": "Financial Statements", "9A": "Controls and Procedures",
    ]
    static let titles10Q: [String: String] = [
        "1": "Financial Statements", "2": "Management's Discussion & Analysis", "3": "Market Risk", "4": "Controls and Procedures",
        "1A": "Risk Factors", "5": "Other Information", "6": "Exhibits",
    ]

    /// Splits a 10-K / 10-Q into its Items. The table of contents also lists every Item, so for each
    /// key we keep the longest section.
    public static func split(_ text: String, form: String) -> [FilingSection] {
        let is10Q = form.uppercased().hasPrefix("10-Q")
        let titles = is10Q ? titles10Q : titles10K
        guard let re = try? NSRegularExpression(pattern: "(?im)^\\s*item\\s+(\\d{1,2}[A-C]?)\\s*[\\.:\\-–—]?\\s*(.{0,100})$") else { return [] }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            if !is10Q, let found = riskFactorsByTitle(text) {
                return [FilingSection(key: "DOC", title: "Document", text: found.rest),
                        FilingSection(key: "1A", title: "Item 1A. Risk Factors", text: found.risks)]
            }
            return [FilingSection(key: "DOC", title: "Document", text: text)]
        }
        func key(_ i: Int) -> String { ns.substring(with: matches[i].range(at: 1)).uppercased() }
        var best: [String: (Int, String)] = [:]   // key -> (length, text)
        var i = 0
        while i < matches.count {
            // Some filers repeat the heading at the top of every page ("PART II  Item 7"): a run of headings with
            // the same key is one section, joined without the repeats, rather than a page each.
            var j = i + 1
            while j < matches.count && key(j) == key(i) { j += 1 }
            let pages: [String] = (i..<j).compactMap { k in
                let start = matches[k].range.location + matches[k].range.length
                let end = k + 1 < matches.count ? matches[k + 1].range.location : ns.length
                return end > start ? ns.substring(with: NSRange(location: start, length: end - start)) : nil
            }
            let body = pages.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            // 10-Q Part II restarts numbering at 1; Part II "Item 1A" is risk factors (kept as 1A).
            if body.count > (best[key(i)]?.0 ?? 0) { best[key(i)] = (body.count, body) }
            i = j
        }
        let order = titles.keys.sorted { a, b in
            let na = Int(a.prefix { $0.isNumber }) ?? 0, nb = Int(b.prefix { $0.isNumber }) ?? 0
            return na != nb ? na < nb : a < b
        }
        var out: [FilingSection] = []
        for key in order {
            if let entry = best[key], entry.0 > 400 {
                out.append(FilingSection(key: key, title: "Item \(key). \(titles[key] ?? "")", text: entry.1))
            }
        }
        for (key, value) in best.sorted(by: { $0.key < $1.key }) where titles[key] == nil && value.0 > 2_000 {
            out.append(FilingSection(key: key, title: "Item \(key)", text: value.1))
        }
        return out.isEmpty ? [FilingSection(key: "DOC", title: "Document", text: text)] : out
    }

    /// Some 10-Ks (Citigroup's) have no Item headings: a cross-reference index lists the sections with page
    /// numbers ("RISK FACTORS  49") and the body repeats each title alone on a line. The risk factors run from
    /// that title to the next title in the index; nil unless the layout is exactly that.
    static func riskFactorsByTitle(_ text: String) -> (risks: String, rest: String)? {
        let lines = text.components(separatedBy: "\n")
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let pageRef = try? NSRegularExpression(pattern: #"^(\S.*?\S)\s+\d{1,3}$"#) else { return nil }
        func indexTitle(_ i: Int) -> String? {
            let l = trimmed[i]
            guard l.count < 100, l == l.uppercased(),
                  let m = pageRef.firstMatch(in: l, range: NSRange(location: 0, length: (l as NSString).length)) else { return nil }
            return (l as NSString).substring(with: m.range(at: 1))
        }
        guard let listed = trimmed.indices.first(where: { indexTitle($0) == "RISK FACTORS" }),
              let start = trimmed.indices.first(where: { $0 > listed && trimmed[$0] == "RISK FACTORS" }) else { return nil }
        let titles = Set((0..<start).compactMap(indexTitle)).subtracting(["RISK FACTORS"])
        guard let end = trimmed.indices.first(where: { $0 > start && titles.contains(trimmed[$0]) }) else { return nil }
        let risks = lines[(start + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard risks.count > 2_000 else { return nil }
        let rest = (lines[..<start] + ["[Risk factors: see Item 1A]"] + lines[end...]).joined(separator: "\n")
        return (risks, rest)
    }
}

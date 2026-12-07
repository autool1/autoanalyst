import Foundation

// MARK: - Context for a number: industry comparison + its own history

public struct NumberContext: Hashable, Sendable {
    /// What is compared, e.g. "Gross margin".
    public let metric: String
    public let parameter: ParameterID
    /// The company's value for this filing's period (in the parameter's unit).
    public let companyValue: Double?
    public let sectorMedian: Double?
    /// 0–100 within its sector in the local universe.
    public let sectorPercentile: Double?
    public let sectorCount: Int
    public let sector: String?
    /// Caveat when the comparison isn't like-for-like (e.g. quarter vs TTM).
    public let note: String?

    public func format(_ v: Double?) -> String { v.map { parameter.definition.unit.format($0) } ?? "—" }

    /// One-line verdict, e.g. "Above sector median (68th percentile of 41 Technology companies)".
    public var verdict: String? {
        guard let p = sectorPercentile, sectorCount >= 5 else { return nil }
        let where_: String
        switch p {
        case ..<20: where_ = "Bottom quintile"
        case ..<40: where_ = "Below sector median"
        case ..<60: where_ = "Around sector median"
        case ..<80: where_ = "Above sector median"
        default: where_ = "Top quintile"
        }
        return "\(where_) (\(Self.ordinal(Int(p.rounded()))) percentile of \(sectorCount) \(sector ?? "") companies)"
    }

    static func ordinal(_ n: Int) -> String {
        let suffix: String
        switch (n % 10, n % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }
}

public enum FilingContextBuilder {
    /// How each line item maps onto a screenable, sector-comparable ratio.
    static func comparison(for key: String, numbers n: FilingNumbers) -> (ParameterID, Double?, String?)? {
        let item = n.item(key)
        let quarterly = n.periodLabel != "12 months"
        let ttmNote = quarterly ? "This filing's quarter vs peers' trailing-twelve-month figure." : nil
        switch key {
        case "revenue": return (.revenueGrowthYoY, item?.yoyPercent, ttmNote)
        case "grossProfit", "costOfRevenue": return (.grossMargin, n.ratio("grossProfit", "revenue"), ttmNote)
        case "operatingIncome", "sga": return (.operatingMargin, n.ratio("operatingIncome", "revenue"), ttmNote)
        case "netIncome", "incomeTax": return (.netMargin, n.ratio("netIncome", "revenue"), ttmNote)
        case "eps": return (.epsGrowthYoY, item?.yoyPercent, ttmNote)
        case "rnd": return (.rdToRevenue, n.ratio("rnd", "revenue"), ttmNote)
        case "capex": return (.capexToRevenue, n.ratio("capex", "revenue"), ttmNote)
        case "dilutedShares", "buybacks": return (.shareCountChange1Y, n.item("dilutedShares")?.yoyPercent, nil)
        case "interestExpense":
            guard let oi = n.item("operatingIncome")?.current.value, let ie = n.item("interestExpense")?.current.value, ie != 0
            else { return (.interestCoverage, nil, nil) }
            return (.interestCoverage, oi / abs(ie), nil)
        case "dividends": return (.payoutRatio, n.ratio("dividends", "netIncome"), ttmNote)
        case "longTermDebt", "equity":
            guard let d = n.item("longTermDebt")?.current.value, let e = n.item("equity")?.current.value, e > 0
            else { return (.longTermDebtToEquity, nil, nil) }
            return (.longTermDebtToEquity, d / e, nil)
        default: return nil
        }
    }

    public static func contexts(numbers: FilingNumbers, universe: [UniverseEntry], sector: String?) -> [String: NumberContext] {
        let params = numbers.items.compactMap { comparison(for: $0.spec.key, numbers: numbers)?.0 }
        let pct = SectorPercentiles(universe: universe, parameters: params)
        var counts: [ParameterID: Int] = [:]
        for p in Set(params) {
            counts[p] = universe.filter { $0.sector == sector && $0.value(p) != nil }.count
        }
        var out: [String: NumberContext] = [:]
        for item in numbers.items {
            guard let cmp = comparison(for: item.spec.key, numbers: numbers) else { continue }
            let (param, value, note) = cmp
            out[item.spec.key] = NumberContext(
                metric: param.definition.name, parameter: param, companyValue: value,
                sectorMedian: pct.median(parameter: param, sector: sector),
                sectorPercentile: value.flatMap { pct.percentile(of: $0, parameter: param, sector: sector) },
                sectorCount: counts[param] ?? 0, sector: sector, note: note)
        }
        return out
    }
}

/// Plain-language "story of the number" from its history, computed locally (no AI).
public enum NumberStory {
    public static func describe(_ item: FilingLineItem) -> [String] {
        let h = item.history
        var lines: [String] = []
        if let yoy = item.yoyPercent {
            lines.append("\(yoy >= 0 ? "Up" : "Down") \(String(format: "%.1f", abs(yoy)))% from the same period a year earlier.")
        }
        // Restatement: the prior-year figure was revised after it was first reported.
        if let original = item.priorAsFirstReported, let prior = item.prior {
            lines.append("The prior-year figure was revised from \(FilingFormat.compact(original.value, unit: item.spec.unit)) to \(FilingFormat.compact(prior.value, unit: item.spec.unit)) after it was first reported.")
        }
        guard h.count >= 3 else { return lines }
        let values = h.map(\.value)
        let ups = zip(values, values.dropFirst()).filter { $1 > $0 }.count
        let unit = item.spec.isFlow ? "periods" : "reporting dates"
        lines.append("Rose in \(ups) of the last \(values.count - 1) \(unit) shown.")

        if let maxV = values.max(), let minV = values.min() {
            if item.current.value >= maxV { lines.append("This is the highest value in the \(values.count)-period history.") }
            else if item.current.value <= minV { lines.append("This is the lowest value in the \(values.count)-period history.") }
        }
        // Annualised growth across the window, for positive series.
        if let first = h.first, let last = h.last, first.value > 0, last.value > 0,
           let d0 = first.endDate, let d1 = last.endDate {
            let years = d1.timeIntervalSince(d0) / (365.25 * 86_400)
            if years >= 1.5 {
                let cagr = (pow(last.value / first.value, 1 / years) - 1) * 100
                lines.append("Compound growth of \(String(format: "%.1f", cagr))% a year since \(first.end.prefix(4)).")
            }
        }
        // Acceleration: latest YoY vs the YoY one year before (matched by date: quarterly series skip Q4).
        if item.spec.isFlow, let yoy = item.yoyPercent, let end = item.current.endDate {
            func near(_ d: Date) -> FactPoint? {
                h.first { p in p.endDate.map { abs($0.timeIntervalSince(d)) < 20 * 86_400 } ?? false }
            }
            let year: TimeInterval = 365 * 86_400
            if let a = near(end.addingTimeInterval(-year)), let b = near(end.addingTimeInterval(-2 * year)), b.value > 0 {
                let prevYoY = (a.value / b.value - 1) * 100
                let delta = yoy - prevYoY
                if abs(delta) >= 2 {
                    lines.append("Growth \(delta > 0 ? "accelerated" : "slowed") from \(String(format: "%.1f", prevYoY))% a year ago.")
                }
            }
        }
        return lines
    }
}

// MARK: - Claude: explain, ask, summarise

public struct FilingSummary: Codable, Hashable, Sendable {
    public struct KeyNumber: Codable, Hashable, Sendable {
        public let label: String
        public let value: String
        public let comment: String
    }
    public let headline: String
    public let whatHappened: [String]
    public let keyNumbers: [KeyNumber]
    public let guidanceAndOutlook: String
    public let newOrChangedRisks: [String]
    public let managementTone: String
    public let redFlags: [String]
    public let questionsToInvestigate: [String]

    public static var jsonSchema: [String: Any] {
        func str() -> [String: Any] { ["type": "string"] }
        func arr(_ items: [String: Any]) -> [String: Any] { ["type": "array", "items": items] }
        let keyNumber: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": ["label": str(), "value": str(), "comment": str()],
            "required": ["label", "value", "comment"],
        ]
        return [
            "type": "object", "additionalProperties": false,
            "properties": [
                "headline": str(), "whatHappened": arr(str()), "keyNumbers": arr(keyNumber),
                "guidanceAndOutlook": str(), "newOrChangedRisks": arr(str()), "managementTone": str(),
                "redFlags": arr(str()), "questionsToInvestigate": arr(str()),
            ],
            "required": ["headline", "whatHappened", "keyNumbers", "guidanceAndOutlook", "newOrChangedRisks",
                         "managementTone", "redFlags", "questionsToInvestigate"],
        ]
    }
}

public struct FilingAnalyst: Sendable {
    public let client: AnthropicClient
    public init(client: AnthropicClient) { self.client = client }

    public static let systemPrompt = """
    You are a patient financial-statements tutor inside a research app. The user is reading an SEC filing \
    and wants to understand it. This is research and education, not investment advice: never tell the user \
    to buy, sell or hold.

    How to explain:
    - Lead with what the number or passage means in plain English, then why it moved, then what to watch.
    - Use the filing's own words (quote short phrases) and the structured figures supplied; say which is which.
    - Put numbers in context: history (the series provided), the sector comparison provided, and how such \
    figures typically behave in this kind of business. Say when a comparison isn't like-for-like.
    - If the filing doesn't explain something, say so plainly rather than guessing; label any inference as such.
    - Define accounting terms the first time (e.g. "operating leverage", "non-GAAP").
    - Be concise. Markdown is fine; no tables wider than four columns.
    """

    /// Caps the document so the request stays within a sensible size; MD&A, risk factors and press
    /// releases are kept first.
    public static func documentText(_ doc: FilingDocument, limit: Int = 350_000) -> String {
        let priority = ["7", "2", "1A", "EX-99.1", "EX-99", "1", "7A", "3"]
        let ordered = doc.sections.sorted { a, b in
            let ia = priority.firstIndex(of: a.key.uppercased()) ?? priority.count
            let ib = priority.firstIndex(of: b.key.uppercased()) ?? priority.count
            return ia < ib
        }
        var out = ""
        for s in ordered {
            let remaining = limit - out.count
            if remaining < 2_000 { break }
            let body = s.text.count > remaining ? String(s.text.prefix(remaining)) + "\n[…truncated]" : s.text
            out += "<section title=\"\(s.title)\">\n\(body)\n</section>\n\n"
        }
        return out
    }

    public static func numbersTable(_ n: FilingNumbers) -> String {
        var lines = ["Structured figures from this filing's XBRL (period ending \(n.periodEnd), \(n.periodLabel)):"]
        for item in n.items {
            let yoy = item.yoyPercent.map { String(format: " (YoY %+.1f%%)", $0) } ?? ""
            lines.append("- \(item.displayLabel): \(FilingFormat.compact(item.current.value, unit: item.spec.unit))\(yoy)")
        }
        return lines.joined(separator: "\n")
    }

    /// Opening user message: the filing as a cached content block followed by the task.
    static func openingContent(company: String, filing: Filing, document: FilingDocument?, numbers: FilingNumbers?,
                               task: String) -> [[String: Any]] {
        var header = "Company: \(company)\nFiling: \(filing.form) filed \(DateFormats.ymd.string(from: filing.filedAt))"
        if let r = filing.reportDate { header += ", period \(r)" }
        if let n = numbers { header += "\n\n" + numbersTable(n) }
        if let d = document { header += "\n\n<filing>\n" + documentText(d) + "</filing>" }
        return [
            ["type": "text", "text": header, "cache_control": ["type": "ephemeral"]],
            ["type": "text", "text": task],
        ]
    }

    public static func explainTask(item: FilingLineItem, context: NumberContext?, story: [String], paragraphs: [String]) -> String {
        var t = "Explain this number from the filing: **\(item.displayLabel)** = \(FilingFormat.compact(item.current.value, unit: item.spec.unit)) "
        t += "for the period ending \(item.current.end)."
        if let p = item.prior { t += "\nSame period a year earlier: \(FilingFormat.compact(p.value, unit: item.spec.unit))." }
        t += "\nHistory (period end: value): " + item.history.map { "\($0.end): \(FilingFormat.compact($0.value, unit: item.spec.unit))" }.joined(separator: "; ")
        if !story.isEmpty { t += "\nComputed observations: " + story.joined(separator: " ") }
        if let c = context {
            t += "\nSector comparison (\(c.metric)): company \(c.format(c.companyValue)), sector median \(c.format(c.sectorMedian))"
            if let v = c.verdict { t += ", \(v)" }
            if let n = c.note { t += ". Caveat: \(n)" }
            t += "."
        }
        if !paragraphs.isEmpty {
            t += "\n\nPassages from the filing that mention it:\n" + paragraphs.map { "> \($0)" }.joined(separator: "\n\n")
        }
        t += "\n\nCover: what it measures, what drove the change according to management, how it compares with history and the sector, "
        t += "and the one or two things to watch next quarter."
        return t
    }

    public static func summaryTask(form: String) -> String {
        """
        Summarise this \(form) for an investor doing research. Be specific: use figures from the filing. \
        "newOrChangedRisks" should focus on risks that look new or more prominent rather than boilerplate. \
        "redFlags" lists accounting or disclosure items worth a closer look (empty if none). \
        "questionsToInvestigate" are open questions the filing raises but does not answer.
        """
    }

    public func explain(company: String, filing: Filing, document: FilingDocument?, numbers: FilingNumbers?,
                        item: FilingLineItem, context: NumberContext?) -> (opening: AnthropicClient.Message, stream: AsyncThrowingStream<AnthropicClient.StreamEvent, Error>) {
        let paragraphs = document?.paragraphs(matching: item.spec.keywords) ?? []
        let task = Self.explainTask(item: item, context: context, story: NumberStory.describe(item), paragraphs: paragraphs)
        // The number questions don't need the whole document: passages are quoted in the task.
        let msg = AnthropicClient.Message(role: "user", content: Self.openingContent(
            company: company, filing: filing, document: nil, numbers: numbers, task: task))
        return (msg, client.stream(system: Self.systemPrompt, messages: [msg], maxTokens: 16_000))
    }

    public func ask(company: String, filing: Filing, document: FilingDocument?, numbers: FilingNumbers?,
                    section: FilingSection?, question: String) -> (opening: AnthropicClient.Message, stream: AsyncThrowingStream<AnthropicClient.StreamEvent, Error>) {
        var task = question
        if let s = section { task = "About \(s.title): \(question)" }
        let msg = AnthropicClient.Message(role: "user", content: Self.openingContent(
            company: company, filing: filing, document: document, numbers: numbers, task: task))
        return (msg, client.stream(system: Self.systemPrompt, messages: [msg], maxTokens: 16_000))
    }

    /// Continues a conversation (prior turns already contain the cached filing).
    public func followUp(history: [AnthropicClient.Message], question: String) -> AsyncThrowingStream<AnthropicClient.StreamEvent, Error> {
        client.stream(system: Self.systemPrompt, messages: history + [.init(role: "user", content: question)], maxTokens: 16_000)
    }

    public func summarize(company: String, filing: Filing, document: FilingDocument, numbers: FilingNumbers?) -> AsyncThrowingStream<AnthropicClient.StreamEvent, Error> {
        let msg = AnthropicClient.Message(role: "user", content: Self.openingContent(
            company: company, filing: filing, document: document, numbers: numbers, task: Self.summaryTask(form: filing.form)))
        return client.stream(system: Self.systemPrompt, messages: [msg], schema: FilingSummary.jsonSchema, maxTokens: 32_000)
    }

    public static func parseSummary(_ text: String) throws -> FilingSummary {
        guard let data = text.data(using: .utf8) else { throw AnthropicClient.ClaudeError.badOutput("empty") }
        do { return try JSONDecoder().decode(FilingSummary.self, from: data) }
        catch { throw AnthropicClient.ClaudeError.badOutput("\(error)") }
    }
}

// MARK: - Formatting shared by core and UI

public enum FilingFormat {
    /// 1234567890 USD -> "$1.23B"; shares -> "1.23B shares"; EPS -> "$1.23".
    public static func compact(_ v: Double, unit: String) -> String {
        if unit == "USD/shares" { return String(format: "$%.2f", v) }
        let a = abs(v)
        let (div, suffix): (Double, String) = a >= 1e12 ? (1e12, "T") : a >= 1e9 ? (1e9, "B") : a >= 1e6 ? (1e6, "M") : a >= 1e3 ? (1e3, "K") : (1, "")
        let num = String(format: "%.2f", v / div) + suffix
        return unit == "USD" ? (v < 0 ? "-$" + String(num.dropFirst()) : "$" + num) : num + (unit == "shares" ? " shares" : "")
    }
}

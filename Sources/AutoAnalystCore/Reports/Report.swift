import Foundation

/// Markdown research reports (and a small Markdown → HTML converter for PDF/HTML export).
public enum Report {
    static let disclaimer = "_Research and education only. Not financial advice. Projections are hypothetical and can be wrong._"

    static func f(_ v: Double?, _ digits: Int = 2) -> String { v.map { String(format: "%.\(digits)f", $0) } ?? "–" }
    static func m(_ v: Double?) -> String { v.map { String(format: "%.0f", $0 / 1e6) } ?? "–" }
    static func date(_ d: Date) -> String { DateFormats.ymd.string(from: d) }

    // MARK: Company

    public static func company(_ c: CompanyContext, filingSummary: FilingSummary? = nil, generated: Date = Date()) -> String {
        let p = c.profile
        var s = "# \(p.name) (\(p.ticker))\n\n"
        s += "\(p.exchange ?? "") · \(p.sector ?? "") · \(p.country ?? "") · generated \(date(generated))\n\n\(disclaimer)\n\n"
        s += "## Snapshot\n\n| | |\n|---|---|\n| Price | \(f(c.price)) |\n"
        if let mc = p.marketCapMillions { s += "| Market cap | \(ParameterUnit.millions.format(mc)) |\n" }
        if let web = p.website { s += "| Website | \(web.absoluteString) |\n" }
        s += "\n## Key metrics\n\n"
        for group in ParameterGroup.allCases {
            let rows = ParameterRegistry.all.filter { $0.group == group }.compactMap { d -> String? in
                c.metrics[d.id.rawValue].map { "| \(d.name) | \(d.unit.format($0)) |" }
            }
            guard !rows.isEmpty else { continue }
            s += "### \(group.rawValue)\n\n| Metric | Value |\n|---|---|\n" + rows.joined(separator: "\n") + "\n\n"
        }
        if !c.financials.isEmpty {
            s += "## Annual financials (USD millions, SEC filings)\n\n"
            s += "| FY | Revenue | Gross profit | Op. income | Net income | EPS | FCF | Cash | LT debt |\n|---|---|---|---|---|---|---|---|---|\n"
            for y in c.financials {
                s += "| \(y.fiscalYear) | \(m(y.revenue)) | \(m(y.grossProfit)) | \(m(y.operatingIncome)) | \(m(y.netIncome)) | \(f(y.epsDiluted)) | \(m(y.freeCashFlow)) | \(m(y.cash)) | \(m(y.longTermDebt)) |\n"
            }
            s += "\n"
        }
        if let fs = filingSummary { s += filing(fs) }
        if !c.headlines.isEmpty {
            s += "## Recent headlines\n\n" + c.headlines.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if let a = c.analyst {
            s += "## Analyst views (shown separately; not used in screening)\n\n"
            if let t = a.trends.last {
                s += "- Ratings \(t.period): strong buy \(t.strongBuy), buy \(t.buy), hold \(t.hold), sell \(t.sell), strong sell \(t.strongSell)\n"
            }
            if let pt = a.priceTarget { s += "- Price target: mean \(f(pt.mean)), low \(f(pt.low)), high \(f(pt.high))\n" }
            s += "\n"
        }
        return s
    }

    public static func filing(_ fs: FilingSummary) -> String {
        var s = "## Latest filing summary\n\n**\(fs.headline)**\n\n"
        s += fs.whatHappened.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        if !fs.keyNumbers.isEmpty {
            s += "| Item | Value | Comment |\n|---|---|---|\n" + fs.keyNumbers.map { "| \($0.label) | \($0.value) | \($0.comment) |" }.joined(separator: "\n") + "\n\n"
        }
        if !fs.guidanceAndOutlook.isEmpty { s += "**Outlook:** \(fs.guidanceAndOutlook)\n\n" }
        if !fs.newOrChangedRisks.isEmpty { s += "**New or changed risks**\n\n" + fs.newOrChangedRisks.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
        if !fs.redFlags.isEmpty { s += "**Red flags**\n\n" + fs.redFlags.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
        return s
    }

    // MARK: Hypothesis

    public static func hypothesis(_ h: SavedHypothesis, currentPrice: Double?, generated: Date = Date()) -> String {
        var s = "# Hypothesis: \(h.title)\n\n"
        s += "\(h.context.profile.name) (\(h.input.ticker)) · created \(date(h.createdAt)) · horizon \(h.input.horizon.rawValue)"
        s += h.model.isEmpty ? "\n\n" : " · \(h.model)\n\n"
        s += "\(disclaimer)\n\n"
        if !h.input.thesis.isEmpty { s += "## Thesis\n\n\(h.input.thesis)\n\n" }
        let adjusted = h.input.macro.filter(\.isAdjusted)
        if !adjusted.isEmpty {
            s += "## Macro assumptions\n\n| Variable | Assumed | Then |\n|---|---|---|\n"
            for a in adjusted { s += "| \(a.knob.name) | \(a.knob.format(a.value)) | \(a.baseline.map(a.knob.format) ?? "–") |\n" }
            s += "\n"
        }
        if !h.input.tags.isEmpty {
            s += "## Events\n\n" + h.input.tags.map { t in
                "- \(t.name)" + (t.probability.map { " (\(Int($0))%)" } ?? "") + (t.timing.isEmpty ? "" : ", \(t.timing)")
            }.joined(separator: "\n") + "\n\n"
        }
        if let p = h.projection {
            s += "## Projection\n\n\(p.summary)\n\n"
            s += "| Scenario | Probability | Price target | Revenue CAGR | Op. margin | EPS | Multiple |\n|---|---|---|---|---|---|---|\n"
            for sc in p.scenarios {
                s += "| \(sc.name.capitalized) | \(f(sc.probability, 0))% | \(f(sc.priceTarget)) | \(f(sc.revenueCAGR, 1))% | \(f(sc.operatingMargin, 1))% | \(f(sc.eps)) | \(f(sc.valuationMultiple, 1))× \(sc.multipleType) |\n"
            }
            s += "\nExpected price \(f(p.expectedPrice)) from \(f(p.currentPrice)) (\(f(p.expectedReturnPercent, 1))%). Confidence: \(p.confidence) — \(p.confidenceRationale)\n\n"
            for sc in p.scenarios { s += "**\(sc.name.capitalized).** \(sc.narrative)\n\n" }
            if !p.sensitivities.isEmpty {
                s += "### Sensitivities\n\n| Variable | Change | Impact on base |\n|---|---|---|\n"
                for x in p.sensitivities { s += "| \(x.variable) | \(x.change) | \(f(x.priceImpactPercent, 1))% |\n" }
                s += "\n"
            }
            s += list("Key drivers", p.keyDrivers) + list("Risks", p.risks) + list("What would invalidate it", p.invalidationSignals)
                + list("Signposts", p.signposts) + list("Data gaps", p.dataGaps)
        }
        if !h.killCriteria.isEmpty {
            s += "## Kill criteria (I'm wrong if…)\n\n" + h.killCriteria.map { c in
                "- \(c.summary)" + (c.note.isEmpty ? "" : ": \(c.note)")
            }.joined(separator: "\n") + "\n\n"
        }
        if let price = currentPrice, let prog = CheckInProgress(hypothesis: h, price: price, now: generated) {
            s += "## Where it stands (\(date(generated)))\n\n"
            s += "- Price \(f(price)) vs \(f(h.context.price)) then: \(f(prog.returnSoFar, 1))%\n"
            s += "- Horizon elapsed: \(f(prog.elapsed * 100, 0))%\n"
            if let near = prog.nearestScenario { s += "- Tracking closest to the **\(near)** path\n" }
            s += "\n"
        }
        if !h.checkIns.isEmpty {
            s += "## Check-ins\n\n"
            for c in h.checkIns.sorted(by: { $0.date < $1.date }) {
                s += "### \(date(c.date)) — price \(f(c.price))\n\n"
                if !c.note.isEmpty { s += "\(c.note)\n\n" }
                if let r = c.review {
                    s += "**\(r.status.capitalized).** \(r.summary)\n\n"
                    s += list("What changed", r.whatChanged, level: 4)
                    s += "Updated base target \(f(r.updatedBaseTarget)); probabilities bear \(f(r.updatedProbabilities.bear, 0))% / base \(f(r.updatedProbabilities.base, 0))% / bull \(f(r.updatedProbabilities.bull, 0))%\n\n"
                }
            }
        }
        return s
    }

    static func list(_ title: String, _ items: [String], level: Int = 3) -> String {
        guard !items.isEmpty else { return "" }
        return String(repeating: "#", count: level) + " \(title)\n\n" + items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
    }

    // MARK: Comparison

    public static func comparison(_ companies: [(ticker: String, name: String, values: [String: Double])], generated: Date = Date()) -> String {
        guard !companies.isEmpty else { return "" }
        var s = "# Comparison: " + companies.map(\.ticker).joined(separator: " · ") + "\n\nGenerated \(date(generated))\n\n\(disclaimer)\n\n"
        let header = "| Metric | " + companies.map(\.ticker).joined(separator: " | ") + " |\n|---|" + String(repeating: "---|", count: companies.count) + "\n"
        for group in ParameterGroup.allCases {
            let defs = ParameterRegistry.all.filter { d in d.group == group && companies.contains { $0.values[d.id.rawValue] != nil } }
            guard !defs.isEmpty else { continue }
            s += "## \(group.rawValue)\n\n" + header
            for d in defs {
                s += "| \(d.name) | " + companies.map { $0.values[d.id.rawValue].map(d.unit.format) ?? "–" }.joined(separator: " | ") + " |\n"
            }
            s += "\n"
        }
        return s
    }

    // MARK: Markdown → HTML

    /// Handles the subset the reports use: headings, paragraphs, bullet lists, tables, bold/italic, rules.
    public static func html(fromMarkdown md: String, title: String) -> String {
        var out: [String] = []
        var inList = false, inTable = false
        func closeBlocks() {
            if inList { out.append("</ul>"); inList = false }
            if inTable { out.append("</table>"); inTable = false }
        }
        for raw in md.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("|") {
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ $0.allSatisfy { $0 == "-" || $0 == ":" } && !$0.isEmpty }) { continue }   // separator row
                if !inTable {
                    closeBlocks()
                    out.append("<table>")
                    inTable = true
                    out.append("<tr>" + cells.map { "<th>\(inline($0))</th>" }.joined() + "</tr>")
                } else {
                    out.append("<tr>" + cells.map { "<td>\(inline($0))</td>" }.joined() + "</tr>")
                }
                continue
            }
            if line.hasPrefix("- ") {
                if inTable { out.append("</table>"); inTable = false }
                if !inList { out.append("<ul>"); inList = true }
                out.append("<li>\(inline(String(line.dropFirst(2))))</li>")
                continue
            }
            closeBlocks()
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let level = min(6, line.prefix { $0 == "#" }.count)
                out.append("<h\(level)>\(inline(String(line.dropFirst(level)).trimmingCharacters(in: .whitespaces)))</h\(level)>")
            } else if line == "---" {
                out.append("<hr>")
            } else {
                out.append("<p>\(inline(line))</p>")
            }
        }
        closeBlocks()
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>\(escape(title))</title>
        <style>
        body { font: 12px -apple-system, Helvetica, sans-serif; color: #1d1d1f; max-width: 820px; margin: 28px auto; line-height: 1.45; }
        h1 { font-size: 22px; } h2 { font-size: 16px; margin-top: 22px; border-bottom: 1px solid #ddd; padding-bottom: 3px; }
        h3 { font-size: 13px; } table { border-collapse: collapse; margin: 6px 0 12px; }
        th, td { border: 1px solid #ddd; padding: 3px 7px; text-align: left; font-size: 11px; } th { background: #f4f4f6; }
        em { color: #666; }
        </style></head><body>
        \(out.joined(separator: "\n"))
        </body></html>
        """
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    static func inline(_ s: String) -> String {
        var t = escape(s)
        t = t.replacingOccurrences(of: "\\*\\*(.+?)\\*\\*", with: "<strong>$1</strong>", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?<![\\w*])_(.+?)_(?![\\w*])", with: "<em>$1</em>", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?<![\\w*])\\*(?!\\s)(.+?)\\*(?![\\w*])", with: "<em>$1</em>", options: .regularExpression)
        return t
    }
}

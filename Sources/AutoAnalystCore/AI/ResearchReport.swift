import Foundation

/// A one-click, initiation-style company report, written by the research agent with the app's own tools
/// (so every figure carries an [S#] source) plus the user's saved research on the company.
public enum ResearchReportBrief {
    public static func question(company: String, ticker: String, savedResearch: String) -> String {
        var q = """
        Write an initiation-style research report on \(company) (\(ticker)) for a personal research app.

        Gather the facts with your tools first: the company snapshot, price history (1Y and 5Y), recent filings and \
        what they say, a DCF with the reverse DCF, sector statistics for its key metrics, insider activity and recent \
        news; macro only where it matters for this company.

        Then write markdown with exactly these sections:
        ## Summary (four or five bullets)
        ## Business
        ## Financial performance (the multi-year trend, not just the latest year)
        ## Valuation (multiples against the sector and the company's own history; what the DCF and reverse DCF imply)
        ## Quality and capital allocation
        ## Ownership and insiders
        ## Risks
        ## What to watch (upcoming results, guidance, catalysts)
        ## What would change the view

        Cite every figure with its [S#] marker. Use show_chart once or twice where a picture helps (for example \
        revenue and margins over the years, or the share price). No buy, sell or hold call and no price target: \
        this is research, not advice. Be specific and concise; say plainly where data is missing.
        """
        if !savedResearch.isEmpty {
            q += "\n\n# The user's saved research on this company\nEarlier extractions and notes. Use them, and say when a point comes from them.\n\n" + savedResearch
        }
        return q
    }

    /// Saved research as text: dependency, guidance and proxy extractions, notes and hypotheses.
    public static func savedResearch(dependencies: DependencyReport?, guidance: GuidanceTrack?, proxy: ProxyReport?,
                                     notes: String?, hypotheses: [SavedHypothesis]) -> String {
        var s = ""
        if let d = dependencies {
            s += "## From the latest annual report (\(d.fiscalYear))\n\(d.summary)\n"
            for c in d.customers { s += "- Customer: \(c.name)\(c.share.map { String(format: " (%.0f%% of revenue)", $0) } ?? "")\n" }
            for x in d.suppliers { s += "- Supplier: \(x.name): \(x.dependency)\n" }
            for l in d.lawsuits { s += "- Litigation: \(l.matter) (\(l.status); exposure \(l.exposure))\n" }
            if d.totalScheduledDebtMillions > 0 { s += String(format: "- Scheduled debt repayments: $%.0fM in total\n", d.totalScheduledDebtMillions) }
        }
        if let g = guidance, !g.promptText.isEmpty { s += "\n## Management guidance history\n" + g.promptText }
        if let p = proxy {
            let a = ProxyAnalysis(p)
            s += "\n## From the latest proxy statement (\(p.fiscalYear))\n\(p.summary)\n"
            if p.ceo.totalPay > 0 { s += String(format: "- CEO pay $%.1fM", p.ceo.totalPay) + (a.payChangePercent.map { String(format: " (%+.0f%% on the prior year)", $0) } ?? "") + "\n" }
            if p.ownership.directorsAndOfficersPercent >= 0 { s += String(format: "- Directors and officers own %.1f%%\n", p.ownership.directorsAndOfficersPercent) }
            for f in a.flags { s += "- \(f)\n" }
        }
        if let n = notes, !n.isEmpty { s += "\n## The user's notes\n\(n.prefix(4_000))\n" }
        for h in hypotheses.prefix(3) {
            s += "\n## Saved hypothesis: \(h.title) (\(DateFormats.ymd.string(from: h.createdAt)))\n"
            if !h.input.thesis.isEmpty { s += "Thesis: \(h.input.thesis)\n" }
            if let r = h.checkIns.last(where: { $0.review != nil })?.review { s += "Latest review: \(r.status). \(r.summary)\n" }
            for c in h.killCriteria { s += "- Kill criterion: \(c.summary)\(c.firstBrokenAt != nil ? " (broken)" : "")\n" }
        }
        return s
    }

    /// The report as a standalone document: linked citations and the list of sources.
    public static func markdown(title: String, body: String, sources: [AgentSource], model: String, date: Date = Date()) -> String {
        var s = "# \(title)\n\n_\(DateFormats.ymd.string(from: date)) · written by \(model) with AutoAnalyst's data tools. "
        s += "Research and education only, not financial advice._\n\n"
        s += ResearchAgent.linkCitations(body, sources: sources) + "\n"
        if !sources.isEmpty {
            s += "\n## Sources\n\n" + sources.map { src in
                "- [S\(src.number)] " + (src.url.map { "[\(src.label)](\($0.absoluteString))" } ?? src.label)
            }.joined(separator: "\n") + "\n"
        }
        return s
    }
}

public struct SavedResearchReport: Codable, Hashable, Sendable, Identifiable {
    public var id: Date { date }
    public let ticker: String
    public let date: Date
    public let markdown: String

    public init(ticker: String, date: Date = Date(), markdown: String) {
        self.ticker = ticker
        self.date = date
        self.markdown = markdown
    }
}

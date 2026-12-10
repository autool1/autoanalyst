@testable import AutoAnalystCore
import XCTest

final class FilingReaderTests: XCTestCase {
    func testHTMLTextExtraction() {
        let html = """
        <html><head><style>p{}</style></head><body><ix:header><ix:hidden>junk</ix:hidden></ix:header>
        <p>Revenue&nbsp;grew &amp; margins&#8217; rose</p><div style="display:none">hidden</div>
        <table><tr><td>A</td><td>1</td></tr></table><script>var x=1;</script></body></html>
        """
        let text = HTMLText.extract(html)
        XCTAssertTrue(text.contains("Revenue grew & margins’ rose"), text)
        XCTAssertFalse(text.contains("junk"))
        XCTAssertFalse(text.contains("hidden"))
        XCTAssertFalse(text.contains("var x"))
        XCTAssertTrue(text.contains("A"))
    }

    func testSectionSplitKeepsLongestOccurrence() {
        let filler = String(repeating: "Revenue increased due to strong demand in our core markets. ", count: 20)
        let text = """
        Table of Contents
        Item 1. Business
        Item 1A. Risk Factors
        Item 7. Management's Discussion and Analysis
        Item 1. Business
        \(filler)
        Item 1A. Risk Factors
        \(filler)\(filler)
        Item 7. Management's Discussion and Analysis of Financial Condition
        \(filler)
        Item 8. Financial Statements
        short
        """
        let sections = FilingSections.split(text, form: "10-K")
        XCTAssertEqual(sections.map(\.key), ["1", "1A", "7"])
        XCTAssertTrue(sections[1].text.hasPrefix("Revenue increased"))
        let doc = FilingDocument(sections: sections, sourceURLs: [])
        XCTAssertFalse(doc.paragraphs(matching: ["revenue"]).isEmpty)
    }

    func testRiskFactorsFoundByTitleWhenThereAreNoItems() {
        // Citigroup-style: a cross-reference index with page numbers, then the titles alone in the body.
        let para = String(repeating: "Rising rates could reduce the value of our securities portfolio. ", count: 20)
        let text = """
        FORM 10-K CROSS-REFERENCE INDEX
        MANAGEMENT’S DISCUSSION AND ANALYSIS \t 6
        RISK FACTORS \t 49
        HUMAN CAPITAL RESOURCES AND MANAGEMENT \t 60
        MANAGING GLOBAL RISK \t 64
        MANAGEMENT’S DISCUSSION AND ANALYSIS
        Revenues were up. \(para)
        RISK FACTORS
        MARKET-RELATED RISKS
        \(para)
        LIQUIDITY RISKS
        \(para)
        HUMAN CAPITAL RESOURCES AND MANAGEMENT
        We had 229,000 employees.
        MANAGING GLOBAL RISK
        LIQUIDITY RISK \t 91
        """
        let sections = FilingSections.split(text, form: "10-K")
        XCTAssertEqual(sections.map(\.key), ["DOC", "1A"])
        XCTAssertTrue(sections[1].text.hasPrefix("MARKET-RELATED RISKS"))
        XCTAssertTrue(sections[1].text.contains("LIQUIDITY RISKS"))
        XCTAssertFalse(sections[1].text.contains("229,000"))
        XCTAssertTrue(sections[0].text.contains("229,000") && sections[0].text.contains("Revenues were up."))
        XCTAssertFalse(sections[0].text.contains("MARKET-RELATED RISKS"))
        // Without the index entry it stays one document.
        XCTAssertEqual(FilingSections.split(text.replacingOccurrences(of: "RISK FACTORS \t 49\n", with: ""), form: "10-K").map(\.key), ["DOC"])
    }

    func testSplitJoinsPagesUnderARepeatedHeading() {
        // Microsoft-style: every page starts with "PART I" and the Item heading again.
        let page = String(repeating: "Our cloud business grew as customers moved workloads. ", count: 30)
        let text = """
        Item 1. Business
        Item 1A. Risk Factors
        Item 3. Legal Proceedings
        PART I
        Item 1
        BUSINESS first page. \(page)
        PART I
        Item 1
        BUSINESS second page. \(page)
        PART I
        Item 1A
        RISK FACTORS. \(page)
        PART I
        Item 1A
        Risk factors continued. \(page)
        PART I
        Item 1A
        Risk factors last page. \(page)
        Item 3
        Refer to Note 15 – Contingencies. \(page)
        """
        let sections = FilingSections.split(text, form: "10-K")
        XCTAssertEqual(sections.map(\.key), ["1", "1A", "3"])
        XCTAssertTrue(sections[0].text.hasPrefix("BUSINESS first page."))
        XCTAssertTrue(sections[0].text.contains("BUSINESS second page."))
        XCTAssertTrue(sections[1].text.contains("RISK FACTORS.") && sections[1].text.contains("Risk factors last page."))
        XCTAssertFalse(sections[1].text.contains("Item 1A"))
        XCTAssertFalse(sections[1].text.contains("Refer to Note 15"))
    }

    func testFilingNumbersMatchesAccessionAndPriorYear() throws {
        func fact(_ start: String?, _ end: String, _ v: Double, _ accn: String, _ filed: String, form: String = "10-Q") -> [String: Any] {
            var d: [String: Any] = ["end": end, "val": v, "accn": accn, "filed": filed, "form": form]
            if let start { d["start"] = start }
            return d
        }
        let revenue: [[String: Any]] = [
            fact("2025-04-01", "2025-06-30", 90, "A1", "2025-08-01"),
            fact("2025-01-01", "2025-06-30", 170, "A1", "2025-08-01"),          // 6-month YTD: ignored
            fact("2025-04-01", "2025-06-30", 92, "A2", "2026-08-01"),           // restated in next year's 10-Q
            fact("2026-04-01", "2026-06-30", 110, "A2", "2026-08-01"),
            fact("2026-01-01", "2026-03-31", 100, "A3", "2026-05-01"),
        ]
        let assets: [[String: Any]] = [fact(nil, "2026-06-30", 500, "A2", "2026-08-01"), fact(nil, "2025-12-31", 450, "K1", "2026-02-01", form: "10-K")]
        let cashFlow: [[String: Any]] = [   // year-to-date only, as most 10-Qs report cash flows
            fact("2025-01-01", "2025-06-30", 40, "A1", "2025-08-01"),
            fact("2026-01-01", "2026-06-30", 50, "A2", "2026-08-01"),
        ]
        let obj: [String: Any] = ["facts": ["us-gaap": [
            "Revenues": ["units": ["USD": revenue]],
            "Assets": ["units": ["USD": assets]],
            "NetCashProvidedByUsedInOperatingActivities": ["units": ["USD": cashFlow]],
        ]]]
        let filing = Filing(accessionNumber: "A2", form: "10-Q", filedAt: Date(), reportDate: "2026-06-30", description: nil,
                            items: nil, documentURL: nil, indexURL: nil)
        let n = try XCTUnwrap(XBRLFacts.filingNumbers(from: obj, filing: filing))
        XCTAssertEqual(n.periodEnd, "2026-06-30")
        let rev = try XCTUnwrap(n.item("revenue"))
        XCTAssertEqual(rev.current.value, 110)
        XCTAssertEqual(rev.prior?.value, 92)                 // latest-filed (restated) comparable
        XCTAssertEqual(rev.priorAsFirstReported?.value, 90)
        XCTAssertTrue(NumberStory.describe(rev).contains { $0.contains("revised") })
        XCTAssertEqual(rev.yoyPercent ?? 0, (110.0 / 92 - 1) * 100, accuracy: 1e-9)
        XCTAssertEqual(rev.history.map(\.end), ["2025-06-30", "2026-03-31", "2026-06-30"])
        XCTAssertEqual(n.item("totalAssets")?.current.value, 500)
        let ocf = try XCTUnwrap(n.item("operatingCashFlow"))
        XCTAssertTrue(ocf.yearToDate)
        XCTAssertEqual(ocf.current.value, 50)
        XCTAssertEqual(ocf.prior?.value, 40)
        XCTAssertFalse(rev.yearToDate)
        XCTAssertNil(n.ratio("operatingCashFlow", "revenue"))     // quarter vs YTD is not comparable
    }

    func testExhibitNamesFromIndex() {
        let obj: [String: Any] = ["directory": ["item": [
            ["name": "aapl-20260130.htm"], ["name": "a8-kex991q1fy26.htm"], ["name": "ex99-2.htm"], ["name": "R1.htm"],
            ["name": "ex99_1.jpg"],
        ]]]
        XCTAssertEqual(EdgarProvider.exhibitNames(fromIndex: obj), ["a8-kex991q1fy26.htm", "ex99-2.htm"])
    }

    func testDemoFilingReaderAndContext() async throws {
        let demo = DemoProvider()
        let ticker = DemoProvider.universe()[0].ticker
        let filings = try await demo.filings(ticker, limit: 20)
        let q = try XCTUnwrap(filings.first { $0.form == "10-Q" })
        let numbers = try await demo.filingNumbers(ticker, filing: q)
        let n = try XCTUnwrap(numbers)
        XCTAssertEqual(n.periodLabel, "3 months")
        let rev = try XCTUnwrap(n.item("revenue"))
        XCTAssertNotNil(rev.prior)
        XCTAssertFalse(NumberStory.describe(rev).isEmpty)

        let universe = DemoProvider.universe()
        let sector = universe[0].sector
        let ctx = FilingContextBuilder.contexts(numbers: n, universe: universe, sector: sector)
        let gm = try XCTUnwrap(ctx["grossProfit"])
        XCTAssertEqual(gm.parameter, .grossMargin)
        XCTAssertNotNil(gm.sectorMedian)
        XCTAssertNotNil(gm.note)                               // quarter vs TTM caveat

        let doc = try await demo.filingDocument(ticker, filing: q)
        XCTAssertEqual(doc.sections.first?.key, "2")
        let task = FilingAnalyst.explainTask(item: rev, context: ctx["revenue"], story: NumberStory.describe(rev),
                                             paragraphs: doc.paragraphs(matching: rev.spec.keywords))
        XCTAssertTrue(task.contains("Revenue"))
        XCTAssertTrue(task.contains("Passages from the filing"))
    }

    func testOrdinals() {
        XCTAssertEqual([1, 2, 3, 4, 11, 12, 13, 21, 22, 23, 100].map(NumberContext.ordinal),
                       ["1st", "2nd", "3rd", "4th", "11th", "12th", "13th", "21st", "22nd", "23rd", "100th"])
    }

    func testCompactFormatting() {
        XCTAssertEqual(FilingFormat.compact(1_234_000_000, unit: "USD"), "$1.23B")
        XCTAssertEqual(FilingFormat.compact(-5_600_000, unit: "USD"), "-$5.60M")
        XCTAssertEqual(FilingFormat.compact(1.5, unit: "USD/shares"), "$1.50")
        XCTAssertEqual(FilingFormat.compact(2_500_000_000, unit: "shares"), "2.50B shares")
    }
}

final class RiskDiffTests: XCTestCase {
    func filing(_ id: String, _ daysAgo: Double) -> Filing {
        Filing(accessionNumber: id, form: "10-K", filedAt: Date().addingTimeInterval(-daysAgo * 86_400), reportDate: nil,
               description: nil, items: nil, documentURL: nil, indexURL: nil)
    }

    func testDiffClassifiesParagraphs() {
        let old = """
        We depend on a small number of customers for a large share of our revenue, and losing one could hurt results.
        Our international operations expose us to currency fluctuations, trade restrictions and political instability.
        We may not be able to protect our intellectual property, and competitors could copy our products and technology.
        Page 12
        """
        let new = """
        We depend on a small number of customers for a large share of our revenue, and losing one could hurt results.
        Our international operations expose us to currency fluctuations, new tariffs, trade restrictions and political instability.
        We are subject to a pending class action alleging our disclosures were misleading, which could result in material damages.
        """
        let d = RiskFactorDiffer.diff(old: old, new: new, oldFiling: filing("a", 400), newFiling: filing("b", 30))
        XCTAssertEqual(d.unchangedCount, 1)
        XCTAssertEqual(d.modified.count, 1)
        XCTAssertEqual(d.added.count, 1)
        XCTAssertTrue(d.added[0].contains("class action"))
        XCTAssertEqual(d.removed.count, 1)
        XCTAssertTrue(d.removed[0].contains("intellectual property"))
        XCTAssertTrue(d.modified[0].words.contains(.added("tariffs,")))
        XCTAssertFalse(d.modified[0].words.contains { if case .removed = $0 { return true }; return false })
    }

    func testParagraphsCutByAPageBreakAreJoined() {
        let text = """
        Changes in interest rates could reduce the value of the securities portfolio and the firm’s net interest
        31
        Parts I and II
        income, which could adversely affect earnings, liquidity and capital levels across its businesses.
        Conduct risks, including the negative impact that could result from misconduct of employees.
        Reputation risks, including the commercial impact of decisions related to clients and business activities.
        """
        let paras = RiskFactorDiffer.paragraphs(text)
        XCTAssertEqual(paras.count, 3)
        XCTAssertTrue(paras[0].hasSuffix("net interest income, which could adversely affect earnings, liquidity and capital levels across its businesses."))
        XCTAssertTrue(paras[1].hasPrefix("Conduct risks"))
    }

    func testWordDiffRoundTrips() {
        let changes = RiskFactorDiffer.wordDiff("the quick brown fox", "the slow brown fox jumps")
        let rebuiltNew = changes.compactMap { c -> String? in
            switch c { case .same(let w), .added(let w): return w; case .removed: return nil }
        }.joined(separator: " ")
        let rebuiltOld = changes.compactMap { c -> String? in
            switch c { case .same(let w), .removed(let w): return w; case .added: return nil }
        }.joined(separator: " ")
        XCTAssertEqual(rebuiltNew, "the slow brown fox jumps")
        XCTAssertEqual(rebuiltOld, "the quick brown fox")
    }

    func testDemoRiskDiffLoads() async throws {
        let demo = DemoProvider()
        let ticker = DemoProvider.universe()[0].ticker
        let d = try await RiskFactorDiffer.load(provider: demo, ticker: ticker)
        XCTAssertLessThan(d.oldFiling.filedAt, d.newFiling.filedAt)
        XCTAssertFalse(d.added.isEmpty)
        XCTAssertTrue(d.added.contains { $0.contains("AI tools") } || d.modified.contains { $0.new.contains("AI tools") })
        let prompt = RiskDiffReview.prompt(company: "Demo", diff: d)
        XCTAssertTrue(prompt.contains("Added paragraphs"))
    }
}

final class DependencyTests: XCTestCase {
    func report(_ year: String, customers: [(String, Double)], suppliers: [String] = [], lawsuits: [String] = [], debt: [Double] = []) -> DependencyReport {
        DependencyReport(fiscalYear: year, summary: "",
                         customers: customers.map { .init(name: $0.0, revenueSharePercent: $0.1, detail: "", quote: "") },
                         suppliers: suppliers.map { .init(name: $0, dependency: "", quote: "") },
                         debtMaturities: debt.enumerated().map { .init(year: 2026 + $0.offset, amountMillions: $0.element, detail: "") },
                         lawsuits: lawsuits.map { .init(matter: $0, status: "", exposure: "", quote: "") }, otherConcentrations: [])
    }

    func testSchemaRequiresEveryPropertyAndForbidsExtras() throws {
        func check(_ schema: [String: Any], path: String) {
            if schema["type"] as? String == "object" {
                let props = schema["properties"] as? [String: Any] ?? [:]
                XCTAssertEqual(Set(schema["required"] as? [String] ?? []), Set(props.keys), path)
                XCTAssertEqual(schema["additionalProperties"] as? Bool, false, path)
                for (k, v) in props { if let o = v as? [String: Any] { check(o, path: path + "." + k) } }
            }
            if let items = schema["items"] as? [String: Any] { check(items, path: path + "[]") }
        }
        check(DependencyReport.jsonSchema, path: "$")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: DependencyReport.jsonSchema))
    }

    func testCompareFindsNewDroppedShareAndDebtChanges() {
        let older = report("FY2024", customers: [("Walmart Inc.", 12), ("Target Corp", 9)], suppliers: ["TSMC"], lawsuits: ["Patent suit"], debt: [500, 500])
        let newer = report("FY2025", customers: [("WALMART", 15), ("Costco Wholesale", -1)], suppliers: ["TSMC", "Samsung"], lawsuits: ["FTC inquiry"], debt: [800])
        let c = DependencyChanges.compare(older: older, newer: newer)
        XCTAssertEqual(c.newCustomers, ["Costco Wholesale"])
        XCTAssertEqual(c.droppedCustomers, ["Target Corp"])
        XCTAssertEqual(c.customerShareChanges.map(\.name), ["WALMART"])        // matched despite case and "Inc."
        XCTAssertEqual(c.customerShareChanges.first?.after, 15)
        XCTAssertEqual(c.newSuppliers, ["Samsung"])
        XCTAssertEqual(c.newLawsuits, ["FTC inquiry"])
        XCTAssertEqual(c.resolvedOrDroppedLawsuits, ["Patent suit"])
        XCTAssertEqual(c.debtBefore, 1_000)
        XCTAssertEqual(c.debtAfter, 800)
        XCTAssertFalse(c.isEmpty)
        XCTAssertTrue(DependencyChanges.compare(older: older, newer: older).isEmpty)
        XCTAssertNil(newer.customers[1].share)
    }

    func testExcerptKeepsKeySectionsAndRelevantNoteParagraphsWithinLimit() {
        let filler = String(repeating: "Unrelated accounting policy text that should not be included. ", count: 5)
        let doc = FilingDocument(sections: [
            FilingSection(key: "1", title: "Item 1. Business", text: "Business text."),
            FilingSection(key: "1A", title: "Item 1A. Risk Factors", text: "Risk text."),
            FilingSection(key: "3", title: "Item 3. Legal Proceedings", text: "Legal text."),
            FilingSection(key: "7", title: "Item 7. MD&A", text: String(repeating: "x", count: 100_000)),
            FilingSection(key: "8", title: "Item 8. Financial Statements",
                          text: filler + "\nThe aggregate principal payments on long-term debt are $500 million in 2026 and $1.5 billion thereafter.\n" + filler),
        ], sourceURLs: [])
        let e = DependencyReport.excerpt(doc, limit: 60_000)
        XCTAssertTrue(e.contains("Business text."))
        XCTAssertTrue(e.contains("Legal text."))
        XCTAssertTrue(e.contains("principal payments on long-term debt"))
        XCTAssertFalse(e.contains("Unrelated accounting policy"))
        XCTAssertLessThan(e.count, 62_000)                         // MD&A trimmed to its share
    }

    func testExcerptKeepsTheDebtMaturityTableUnderItsIntroduction() {
        let filler = String(repeating: "Unrelated accounting policy text that should not be included. ", count: 60)
        let doc = FilingDocument(sections: [
            FilingSection(key: "7", title: "Item 7. MD&A", text: "MD&A text."),
            FilingSection(key: "8", title: "Item 8. Financial Statements", text: [
                filler,
                "Annual maturities of long-term debt during the next five years and thereafter are as follows:",
                "Fiscal Year", "\t", "Annual Maturity", "2027", "$", "2,451", "2028", "4,208", "2029", "3,517", "Thereafter", "25,640",
                "Total", "$", "35,816",
                filler,
            ].joined(separator: "\n")),
        ], sourceURLs: [])
        let e = DependencyReport.excerpt(doc, limit: 60_000)
        XCTAssertTrue(e.contains("Annual maturities of long-term debt"))
        XCTAssertTrue(e.contains("2028\n4,208\n2029\n3,517\nThereafter\n25,640"))
        XCTAssertFalse(e.contains("Unrelated accounting policy"))
    }
}

final class GuidanceTests: XCTestCase {
    let d = { (s: String) in DateFormats.ymd.date(from: s)! }

    func report(_ period: String, results: [GuidanceReport.Result], guidance: [GuidanceReport.Guide]) -> GuidanceReport {
        GuidanceReport(periodReported: period, summary: "Summary \(period)", results: results, guidance: guidance)
    }
    func g(_ metric: String, _ label: String, _ period: String, _ low: Double, _ high: Double, unit: String = "usd_millions") -> GuidanceReport.Guide {
        .init(metric: metric, label: label, period: period, low: low, high: high, unit: unit, statedChange: "not_stated", quote: "")
    }
    func r(_ metric: String, _ label: String, _ period: String, _ value: Double, unit: String = "usd_millions") -> GuidanceReport.Result {
        .init(metric: metric, label: label, period: period, value: value, unit: unit)
    }

    func testSchemaIsClosedAndComplete() {
        func check(_ schema: [String: Any]) {
            if schema["type"] as? String == "object" {
                let props = schema["properties"] as? [String: Any] ?? [:]
                XCTAssertEqual(Set(schema["required"] as? [String] ?? []), Set(props.keys))
                XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
                props.values.compactMap { $0 as? [String: Any] }.forEach(check)
            }
            if let items = schema["items"] as? [String: Any] { check(items) }
        }
        check(GuidanceReport.jsonSchema)
    }

    func testTrackRevisionsAndOutcomes() throws {
        let saved = [
            // Q2 release: guides Q3 revenue 100–110 and FY revenue 400–420.
            SavedGuidance(ticker: "X", filedAt: d("2026-05-01"), report: report("FY2026-Q2",
                results: [r("revenue", "Revenue", "FY2026-Q2", 95)],
                guidance: [g("revenue", "Revenue", "FY2026-Q3", 100, 110), g("revenue", "Revenue", "FY2026", 400, 420),
                           g("gross_margin", "Gross margin", "FY2026-Q3", 40, 42, unit: "percent")])),
            // Q3 release: beats (112), margin within, raises FY to 420–430.
            SavedGuidance(ticker: "X", filedAt: d("2026-08-01"), report: report("FY2026-Q3",
                results: [r("revenue", "Revenue", "FY2026-Q3", 112), r("gross_margin", "Gross margin", "FY2026-Q3", 41, unit: "percent")],
                guidance: [g("revenue", "Revenue", "FY2026", 420, 430), g("revenue", "Revenue", "FY2026-Q4", 105, 108)])),
            // Q4 release: misses Q4, FY lands at 425 (within the latest range).
            SavedGuidance(ticker: "X", filedAt: d("2026-11-01"), report: report("FY2026-Q4",
                results: [r("revenue", "Revenue", "FY2026-Q4", 100), r("revenue", "Revenue", "FY2026", 425),
                          r("eps_gaap", "EPS", "FY2026-Q4", 1.1, unit: "usd_per_share")],
                guidance: [g("revenue", "Revenue", "FY2027", 450, 450)])),
        ]
        let t = GuidanceTrack.build(saved)
        let verdicts = Dictionary(uniqueKeysWithValues: t.outcomes.map { ("\($0.label) \($0.period)", $0.verdict) })
        XCTAssertEqual(verdicts, ["Revenue FY2026-Q3": "above", "Gross margin FY2026-Q3": "within",
                                  "Revenue FY2026-Q4": "below", "Revenue FY2026": "within"])   // EPS had no guidance
        let fy = try XCTUnwrap(t.revisions.first { $0.period == "FY2026" && $0.label == "Revenue" })
        XCTAssertEqual(fy.points.map(\.midpoint), [410, 425])
        XCTAssertEqual(fy.lastChange, "raised")
        XCTAssertNil(t.revisions.first { $0.period == "FY2027" }?.lastChange)
        XCTAssertEqual(t.latestSummary, "Summary FY2026-Q4")
        XCTAssertTrue(t.promptText.contains("Revenue FY2026-Q3: $112M vs guidance $100M–$110M → above"))
        XCTAssertTrue(t.promptText.contains("Guidance for Revenue FY2026: $400M–$420M → $420M–$430M (raised)"))
    }

    func testUnitsAndOtherLabelsKeepSeriesApart() {
        let saved = [
            SavedGuidance(ticker: "X", filedAt: d("2026-05-01"), report: report("Q", results: [],
                guidance: [g("other", "Same-store sales growth", "FY2026", 2, 4, unit: "percent"),
                           g("other", "Subscribers", "FY2026", 10, 12, unit: "other")])),
            SavedGuidance(ticker: "X", filedAt: d("2026-08-01"), report: report("Q", results: [],
                guidance: [g("other", "Same store sales growth", "FY2026", 1, 2, unit: "percent")])),
        ]
        let t = GuidanceTrack.build(saved)
        XCTAssertEqual(t.revisions.count, 2)
        XCTAssertEqual(t.revisions.first { $0.label.hasPrefix("Same") }?.lastChange, "lowered")   // labels matched loosely
    }

    func testResultsReleaseDetectionAndCheckInPrompt() {
        let f = { (form: String, items: String?) in
            Filing(accessionNumber: "a", form: form, filedAt: Date(), reportDate: nil, description: nil, items: items, documentURL: nil, indexURL: nil)
        }
        XCTAssertTrue(GuidanceReport.isResultsRelease(f("8-K", "2.02,9.01")))
        XCTAssertFalse(GuidanceReport.isResultsRelease(f("8-K", "5.02")))
        XCTAssertFalse(GuidanceReport.isResultsRelease(f("10-Q", nil)))
        let h = JournalAndReportTests.makeSample(created: Date())
        let today = CompanyContext(profile: h.context.profile, price: 100, metrics: [:], financials: [], headlines: [], analyst: nil)
        XCTAssertTrue(CheckInEngine.prompt(hypothesis: h, today: today, progress: nil, guidance: "- Revenue raised")
            .contains("## Management guidance and how results compared with it\n- Revenue raised"))
        XCTAssertFalse(CheckInEngine.prompt(hypothesis: h, today: today, progress: nil).contains("Management guidance"))
    }
}

final class ProxyTests: XCTestCase {
    func report(total: Double = 18.4, prior: Double = 12.9, pvp: [(Int, Double, Double)] = [(2023, 10, 120), (2024, 12, 130), (2025, 16, 110)],
                directors: Int = 10, independent: Int = 9, ceoChair: Bool = false, lead: Bool = true, dno: Double = 6.4,
                sayOnPay: Double = 92, related: [ProxyReport.RelatedParty] = []) -> ProxyReport {
        ProxyReport(fiscalYear: "FY2025", summary: "",
                    ceo: .init(name: "CEO", totalPay: total, priorTotalPay: prior, salary: 1, bonus: 0, stockAwards: 10, optionAwards: 0,
                               nonEquityIncentive: 2, other: 0),
                    payRatio: 200, payVersusPerformance: pvp.map { .init(year: $0.0, ceoCompensationActuallyPaid: $0.1, tsrValueOf100: $0.2, netIncome: -1) },
                    board: .init(directors: directors, independent: independent, ceoIsChair: ceoChair, leadIndependentDirector: lead),
                    ownership: .init(directorsAndOfficersPercent: dno, asOf: "", majorHolders: []),
                    relatedParties: related, sayOnPaySupport: sayOnPay, shareholderProposals: [])
    }

    func testSchemaIsClosedAndComplete() {
        func check(_ schema: [String: Any]) {
            if schema["type"] as? String == "object" {
                let props = schema["properties"] as? [String: Any] ?? [:]
                XCTAssertEqual(Set(schema["required"] as? [String] ?? []), Set(props.keys))
                XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
                props.values.compactMap { $0 as? [String: Any] }.forEach(check)
            }
            if let items = schema["items"] as? [String: Any] { check(items) }
        }
        check(ProxyReport.jsonSchema)
    }

    func testAnalysisFlagsAndAlignment() throws {
        let quiet = ProxyAnalysis(report(total: 13, prior: 12.9, pvp: [(2023, 10, 120), (2024, 12, 130)]))
        XCTAssertEqual(quiet.flags, [])
        XCTAssertEqual(quiet.alignedYears, 1); XCTAssertEqual(quiet.comparedYears, 1)
        XCTAssertEqual(try XCTUnwrap(quiet.independencePercent), 90, accuracy: 1e-9)

        let a = ProxyAnalysis(report(directors: 9, independent: 5, ceoChair: true, lead: false, sayOnPay: 61,
                                     related: [.init(counterparty: "Brother LLC", description: "Leases", amount: 2.5),
                                               .init(counterparty: "Tiny Co", description: "Supplies", amount: 0.05)]))
        XCTAssertEqual(try XCTUnwrap(a.payChangePercent), (18.4 / 12.9 - 1) * 100, accuracy: 1e-9)
        XCTAssertEqual(a.alignedYears, 1); XCTAssertEqual(a.comparedYears, 2)      // 2025: pay up, returns down
        XCTAssertEqual(a.flags, [
            "The CEO also chairs the board, with no lead independent director.",
            "Only 56% of directors are independent.",
            "CEO pay rose 43% in a year when shareholder returns fell.",
            "Only 61% support in last year's say-on-pay vote.",
            "1 related-party transaction disclosed.",
        ])
        XCTAssertTrue(ProxyAnalysis(report(pvp: [(2022, 10, 100), (2023, 12, 90), (2024, 9, 110), (2025, 11, 100)]))
            .flags.contains("CEO pay actually paid moved against shareholder returns in most years."))
    }

    func testOwnershipOverridesUseNewestRecentProxyWithAFigure() {
        let now = Date()
        let saved = [
            SavedProxy(ticker: "A", filedAt: now.addingTimeInterval(-400 * 86_400), report: report(dno: 30)),
            SavedProxy(ticker: "A", filedAt: now.addingTimeInterval(-30 * 86_400), report: report(dno: 45)),
            SavedProxy(ticker: "B", filedAt: now.addingTimeInterval(-500 * 86_400), report: report(dno: 12)),   // too old
            SavedProxy(ticker: "C", filedAt: now, report: report(dno: -1)),                                     // not given
        ]
        let o = ProxyOwnership.overrides(saved, now: now)
        XCTAssertEqual(o, ["A": 45])
        let u = ProxyOwnership.apply(o, to: [UniverseEntry(ticker: "A", name: "A", values: [ParameterID.insiderOwnership.rawValue: 6]),
                                             UniverseEntry(ticker: "B", name: "B", values: [ParameterID.insiderOwnership.rawValue: 3])])
        XCTAssertEqual(u.map { $0.values[ParameterID.insiderOwnership.rawValue] }, [45, 3])
    }

    func testExcerptKeepsPassagesAroundKeywords() {
        let filler = (0..<200).map { "Routine paragraph number \($0) about meeting logistics." }
        let text = (filler.prefix(100) + ["SUMMARY COMPENSATION TABLE", "Name | Salary | Stock awards | Total", "Dana | 1,200,000 | 13,100,000 | 18,400,000"]
                    + filler.suffix(100) + ["Security Ownership of Certain Beneficial Owners", "All directors and executive officers as a group (14 persons) 6.4%"])
            .joined(separator: "\n")
        let e = ProxyReport.excerpt(FilingDocument(sections: [FilingSection(key: "DEF 14A", title: "Proxy", text: text)], sourceURLs: []))
        XCTAssertTrue(e.contains("Dana | 1,200,000 | 13,100,000 | 18,400,000"))
        XCTAssertTrue(e.contains("as a group (14 persons) 6.4%"))
        XCTAssertFalse(e.contains("Routine paragraph number 50 "))
        XCTAssertTrue(ProxyReport.isProxy(Filing(accessionNumber: "a", form: "DEF 14A", filedAt: Date(), reportDate: nil, description: nil,
                                                 items: nil, documentURL: nil, indexURL: nil)))
    }

    func testExcerptGivesEachTopicItsOwnBudget() {
        // A long proxy where a lower-priority phrase appears hundreds of times before the tables: it must not use up
        // the limit, and the table titles must win over passing mentions of the same phrase.
        let chatter = (0..<400).map { "Our board considers shareholder proposal number \($0) at length, with a long explanation of the process that follows here." }
        let text = (chatter + ["In the narrative we mention the summary compensation table below, along with many other things that matter less to investors."]
                    + (0..<50).map { "Filler \($0)" }
                    + ["Summary Compensation Table", "Name | Salary | Total", "Dana | 1,200,000 | 18,400,000"]
                    + (0..<50).map { "Filler B\($0)" }
                    + ["Pay Versus Performance", "Year | Compensation actually paid | TSR", "2025 | 22,000,000 | 131"]
                    + (0..<50).map { "Filler C\($0)" }
                    + ["All directors and executive officers as a group (14 persons) 6.4%"])
            .joined(separator: "\n")
        let e = ProxyReport.excerpt(FilingDocument(sections: [FilingSection(key: "DEF 14A", title: "Proxy", text: text)], sourceURLs: []),
                                    limit: 12_000)
        XCTAssertLessThanOrEqual(e.count, 12_500)
        XCTAssertTrue(e.contains("Dana | 1,200,000 | 18,400,000"))
        XCTAssertTrue(e.contains("2025 | 22,000,000 | 131"))
        XCTAssertTrue(e.contains("as a group (14 persons) 6.4%"))
        XCTAssertLessThan(e.components(separatedBy: "shareholder proposal number").count - 1, 40)   // of 400
        // Kept passages stay in document order.
        XCTAssertLessThan(e.range(of: "Dana")!.lowerBound, e.range(of: "as a group")!.lowerBound)
    }

    func testExcerptKeepsATableWithOneCellPerLine() {
        // Walmart-style: every cell on its own line, so the CEO's row sits a few hundred lines below the title.
        var table = ["Summary Compensation Table", "Name and Principal Position", "Fiscal Year", "Salary ($)", "Stock Awards ($)", "Total ($)"]
        for name in ["Doug McMillon", "John David Rainey", "John Furner", "Kath McLay", "Chris Nicholas"] {
            for year in ["2026", "2025", "2024"] { table += [name, year, "1,500,000", "19,250,000", "27,408,854"].map { "\($0) " } + ["\t"] }
        }
        let text = (table + (0..<100).map { "Filler paragraph \($0) with enough words to look like running text in a proxy statement." })
            .joined(separator: "\n")
        let e = ProxyReport.excerpt(FilingDocument(sections: [FilingSection(key: "DEF 14A", title: "Proxy", text: text)], sourceURLs: []))
        XCTAssertTrue(e.contains("Chris Nicholas"))       // the last row of the table
        XCTAssertFalse(e.contains("Filler paragraph 99 "))
    }

    func testExhibitTypesFromFilingIndexPage() {
        let page = """
        <table class="tableFile" summary="Document Format Files">
        <tr><th>Seq</th><th>Description</th><th>Document</th><th>Type</th><th>Size</th></tr>
        <tr class="blueRow"><td>1</td><td>8-K</td><td><a href="/Archives/edgar/data/104169/000010416926000168/wmt-20261119.htm">wmt-20261119.htm</a></td><td>8-K</td><td>40000</td></tr>
        <tr><td>2</td><td>EX-99.2</td><td><a href="/Archives/edgar/data/104169/000010416926000168/earningspresentationfy27.htm">earningspresentationfy27.htm</a></td><td>EX-99.2</td><td>90000</td></tr>
        <tr class="blueRow"><td>3</td><td>EX-99.1</td><td><a href="/Archives/edgar/data/104169/000010416926000168/earningsreleasefy27q3.htm">earningsreleasefy27q3.htm</a></td><td>EX-99.1</td><td>300000</td></tr>
        <tr><td>4</td><td>GRAPHIC</td><td><a href="/Archives/edgar/data/104169/000010416926000168/logo.jpg">logo.jpg</a></td><td>GRAPHIC</td><td>9000</td></tr>
        </table>
        """
        XCTAssertEqual(EdgarProvider.exhibitNames(fromIndexPage: page), ["earningsreleasefy27q3.htm", "earningspresentationfy27.htm"])
        XCTAssertEqual(EdgarProvider.exhibitNames(fromIndexPage: "<html>No table</html>"), [])
    }
}

final class SpecialSituationsTests: XCTestCase {
    func hit(_ form: String, _ date: String, _ adsh: String, _ names: [String], ciks: [String] = ["0001380106"]) -> [String: Any] {
        ["_id": "\(adsh):doc.htm", "_source": ["form": form, "file_date": date, "adsh": adsh, "display_names": names, "ciks": ciks]]
    }
    func response(_ hits: [[String: Any]], total: Int? = nil) -> Data {
        try! JSONSerialization.data(withJSONObject: ["hits": ["total": ["value": total ?? hits.count], "hits": hits]])
    }

    func testDisplayNames() {
        let a = SpecialSituationsSearch.parseDisplayName("RAPID MICRO BIOSYSTEMS, INC.  (RPID)  (CIK 0001380106)")
        XCTAssertEqual(a.name, "RAPID MICRO BIOSYSTEMS, INC."); XCTAssertEqual(a.ticker, "RPID"); XCTAssertEqual(a.cik, "0001380106")
        let b = SpecialSituationsSearch.parseDisplayName("Merck KGaA  (CIK 0001764133)")
        XCTAssertEqual(b.name, "Merck KGaA"); XCTAssertNil(b.ticker)
        XCTAssertEqual(SpecialSituationsSearch.parseDisplayName("Alphabet Inc.  (GOOGL, GOOG)  (CIK 0001652044)").ticker, "GOOGL")
    }

    func testGroupsAmendmentsPerCompanyAndKeepsLatestDocument() throws {
        let rpid = "RAPID MICRO BIOSYSTEMS, INC.  (RPID)  (CIK 0001380106)", merck = "Merck KGaA  (CIK 0001764133)"
        let parsed = SpecialSituationsSearch.parse(response([
            hit("SC TO-T", "2026-11-20", "0001-26-1", [rpid, merck]),
            hit("SC 14D9/A", "2026-12-09", "0001-26-3", [rpid, merck]),
            hit("SC TO-T/A", "2026-12-01", "0001-26-2", [rpid, merck]),
        ], total: 3))
        XCTAssertEqual(parsed.total, 3)
        let g = SpecialSituationsSearch.group(parsed.hits, kind: .tenderOffer)
        let s = try XCTUnwrap(g.first)
        XCTAssertEqual(g.count, 1)
        XCTAssertEqual(s.ticker, "RPID")
        XCTAssertEqual(s.otherParties, ["Merck KGaA"])
        XCTAssertEqual(s.filingCount, 3)
        XCTAssertEqual(s.latestForm, "SC 14D9/A")
        XCTAssertEqual(DateFormats.ymd.string(from: s.firstFiled), "2026-11-20")
        XCTAssertEqual(s.documentURL?.absoluteString, "https://www.sec.gov/Archives/edgar/data/1380106/0001263/doc.htm")
    }

    func testActivistStakesCountInitialFilingsOnly() {
        let parsed = SpecialSituationsSearch.parse(response([
            hit("SCHEDULE 13D", "2026-12-01", "a1", ["Target Co  (TGT)  (CIK 1)", "Activist LP  (CIK 2)"]),
            hit("SCHEDULE 13D/A", "2026-12-05", "a2", ["Other Co  (OTH)  (CIK 3)", "Fund  (CIK 4)"]),
        ]))
        let g = SpecialSituationsSearch.group(parsed.hits, kind: .activistStake)
        XCTAssertEqual(g.map(\.ticker), ["TGT"])
        XCTAssertEqual(SpecialSituationsSearch.parse(Data("{}".utf8)).hits.count, 0)
    }

    func testSearchURL() {
        let u = SpecialSituationsSearch.url(forms: ["SC TO-T", "SC 14D9"], from: DateFormats.ymd.date(from: "2026-11-01")!,
                                            to: DateFormats.ymd.date(from: "2026-12-01")!, offset: 100).absoluteString
        XCTAssertTrue(u.hasPrefix("https://efts.sec.gov/LATEST/search-index?forms=SC%20TO-T,SC%2014D9&dateRange=custom"))
        XCTAssertTrue(u.contains("startdt=2026-11-01") && u.contains("enddt=2026-12-01") && u.contains("from=100"))
    }

    func testAlertArmsThenFiresForWatchlistCompanies() {
        let rule = AlertRule(kind: .specialSituation)
        var state = AlertState()
        func s(_ t: String, _ acc: String) -> SpecialSituation {
            SpecialSituation(kind: .tenderOffer, company: t, ticker: t, cik: nil, otherParties: ["Bidder"], firstFiled: Date(), lastFiled: Date(),
                             filingCount: 1, latestForm: "SC TO-T", latestAccession: acc, documentURL: nil)
        }
        func run(_ items: [SpecialSituation]) -> [AlertEvent] {
            var snap = MonitorSnapshot(watchlist: ["AAA"])
            snap.specialSituations = items
            let r = AlertEngine.evaluate(rules: [rule], snapshot: snap, state: state)
            state = r.state
            return r.events
        }
        XCTAssertEqual(run([s("AAA", "1")]).count, 0)               // first check only remembers
        let fired = run([s("AAA", "1"), s("AAA", "2"), s("ZZZ", "3")])
        XCTAssertEqual(fired.map(\.ticker), ["AAA"])                 // new filing, watchlist only
        XCTAssertTrue(fired.first?.title.contains("tender offer") ?? false)
        XCTAssertEqual(run([s("AAA", "2")]).count, 0)
        XCTAssertTrue(AlertEngine.defaultRules.contains { $0.kind == .specialSituation })
    }

    func testDemoSituationsAndDecodingOlderAlertState() async throws {
        let demo = try await DemoProvider().specialSituations(days: 30)
        XCTAssertEqual(Set(demo.map(\.kind)), Set(SpecialSituation.Kind.allCases))
        let recent = try await DemoProvider().specialSituations(days: 3)
        XCTAssertLessThan(recent.count, demo.count)
        let old = try JSONDecoder().decode(AlertState.self, from: JSONEncoder().encode(AlertState()))
        XCTAssertNil(old.seenSituations)
    }
}

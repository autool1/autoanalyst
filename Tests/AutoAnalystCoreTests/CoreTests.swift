@testable import AutoAnalystCore
import XCTest

final class ScreenerTests: XCTestCase {
    private func entry(_ t: String, sector: String = "Tech", _ values: [ParameterID: Double]) -> UniverseEntry {
        UniverseEntry(ticker: t, name: t, sector: sector,
                      values: Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) }))
    }

    func testMustHaveFiltersAndRanking() {
        let universe = [
            entry("CHEAP", [.peTTM: 8, .roe: 25]),
            entry("PRICEY", [.peTTM: 60, .roe: 30]),
            entry("NODATA", [.roe: 40]),
        ]
        let profile = ThesisProfile(name: "t", criteria: [
            Criterion(parameter: .peTTM, lower: 0, upper: 20, weight: 3, mustHave: true),
            Criterion(parameter: .roe, lower: 20, upper: 100, weight: 3),
        ])
        let results = Screener.run(profile, universe: universe)
        XCTAssertEqual(results.map(\.entry.ticker), ["CHEAP"], "must-have drops out-of-range and missing values")
        XCTAssertEqual(results[0].fitScore, 100, accuracy: 0.001)
    }

    func testOpenEndedRangeAtSliderBound() {
        // P/E bounds are 0...100: an upper of 100 means "no upper limit".
        let c = Criterion(parameter: .peTTM, lower: 10, upper: 100)
        XCTAssertTrue(c.contains(250))
        XCTAssertFalse(c.contains(5))
        XCTAssertEqual(c.rangeDescription, "≥ 10.0×")
    }

    func testScoreDecaysOutsideRange() {
        let c = Criterion(parameter: .peTTM, lower: 10, upper: 20)
        XCTAssertEqual(c.score(15), 1)
        XCTAssertLessThan(c.score(30), 1)
        XCTAssertGreaterThan(c.score(30), 0)
        XCTAssertEqual(c.score(99), 0)
    }

    func testSectorPercentileMode() {
        let universe = (1...10).map { entry("T\($0)", [.peTTM: Double($0 * 5)]) } + [entry("BANK", sector: "Banks", [.peTTM: 50])]
        let profile = ThesisProfile(name: "cheap vs sector", criteria: [
            Criterion(parameter: .peTTM, lower: 0, upper: 30, weight: 1, mustHave: true, mode: .sectorPercentile),
        ])
        let tickers = Screener.run(profile, universe: universe).map(\.entry.ticker)
        XCTAssertEqual(Set(tickers), ["T1", "T2", "T3"])
        XCTAssertFalse(tickers.contains("BANK"), "a single company is the 50th percentile of its own sector")
    }

    func testCategoricalFilters() {
        let universe = [entry("A", sector: "Tech", [:]), entry("B", sector: "Energy", [:])]
        var profile = ThesisProfile(name: "f")
        profile.filters.sectors = ["Energy"]
        XCTAssertEqual(Screener.run(profile, universe: universe).map(\.entry.ticker), ["B"])
    }

    func testDemoUniverseHasDataForEveryScreenableParameter() {
        let universe = DemoProvider.universe()
        XCTAssertEqual(universe.count, DemoProvider.sectors.count * 12)
        for def in ParameterRegistry.all where def.source.isScreenableNow {
            XCTAssertTrue(universe.contains { $0.values[def.id.rawValue] != nil }, "no demo data for \(def.id)")
        }
        XCTAssertTrue(universe.allSatisfy { $0.ticker.contains(where: \.isNumber) }, "demo tickers must contain a digit")
    }
}

final class ParameterTests: XCTestCase {
    func testNormalizationAndDerivedValues() {
        let raw: [String: Double] = ["peTTM": 20, "psTTM": 4, "pfcfShareTTM": 25, "marketCapitalization": 10_000,
                                     "epsGrowth5Y": 10, "52WeekHigh": 120, "52WeekLow": 80, "epsTTM": 5,
                                     "bookValuePerShareQuarterly": 20, "revenueEmployeeTTM": 500_000]
        let v = ParameterRegistry.normalize(finnhubMetrics: raw, price: 100)
        XCTAssertEqual(v["earningsYield"]!, 5, accuracy: 1e-9)
        XCTAssertEqual(v["fcfYield"]!, 4, accuracy: 1e-9)
        XCTAssertEqual(v["peg"]!, 2, accuracy: 1e-9)
        XCTAssertEqual(v["fcfMargin"]!, 16, accuracy: 1e-9)
        XCTAssertEqual(v["revenueTTM"]!, 2_500, accuracy: 1e-9)
        XCTAssertEqual(v["employees"]!, 5_000, accuracy: 1e-6)
        XCTAssertEqual(v["position52WeekRange"]!, 50, accuracy: 1e-9)
        XCTAssertEqual(v["pctFrom52WeekHigh"]!, 100.0 / 6, accuracy: 1e-9)
        // Graham number = sqrt(22.5 × 5 × 20) = 47.43 → price 100 is ~111% above it.
        XCTAssertEqual(v["grahamDiscount"]!, (47.434 - 100) / 47.434 * 100, accuracy: 0.05)
    }

    func testNegativePEIsDropped() {
        let v = ParameterRegistry.normalize(finnhubMetrics: ["peTTM": -12], price: 10)
        XCTAssertNil(v["peTTM"])
    }

    func testFirstAvailableKeyWins() {
        let v = ParameterRegistry.normalize(finnhubMetrics: ["pbAnnual": 3, "pbQuarterly": 2.5], price: nil)
        XCTAssertEqual(v["priceToBook"], 2.5)
    }

    func testAnalystOpinionsAreNotScreenable() {
        // Match on camelCase word boundaries so e.g. "operatingMargin" doesn't trip "rating".
        let names = ParameterID.allCases.map { id -> String in
            var words = " "
            for ch in id.rawValue {
                if ch.isUppercase || ch.isNumber { words.append(" ") }
                words.append(Character(ch.lowercased()))
            }
            return words
        }.joined(separator: " ")
        for banned in ["rating", "price target", "recommendation", "upgrade", "downgrade"] {
            XCTAssertFalse(names.contains(" " + banned), "ParameterID contains analyst-opinion term '\(banned)'")
        }
    }
}

final class FundamentalsTests: XCTestCase {
    func testXBRLAnnualExtractionPrefersAnnualDurationAndLatestFiling() throws {
        let json = """
        {"facts":{"us-gaap":{
          "Revenues":{"units":{"USD":[
            {"start":"2022-01-01","end":"2022-12-31","val":100,"form":"10-K","filed":"2023-02-01"},
            {"start":"2022-01-01","end":"2022-12-31","val":101,"form":"10-K","filed":"2024-02-01"},
            {"start":"2023-01-01","end":"2023-03-31","val":30,"form":"10-Q","filed":"2023-05-01"},
            {"start":"2023-01-01","end":"2023-12-31","val":120,"form":"10-K","filed":"2024-02-01"}]}},
          "RevenueFromContractWithCustomerExcludingAssessedTax":{"units":{"USD":[
            {"start":"2023-01-01","end":"2023-12-31","val":999,"form":"10-K","filed":"2024-02-01"},
            {"start":"2024-01-01","end":"2024-12-31","val":150,"form":"10-K","filed":"2025-02-01"}]}},
          "Assets":{"units":{"USD":[{"end":"2023-12-31","val":500,"form":"10-K","filed":"2024-02-01"}]}}
        }}}
        """
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let years = XBRLFacts.annualFinancials(from: obj)
        XCTAssertEqual(years.map(\.fiscalYear), [2022, 2023, 2024])
        XCTAssertEqual(years[0].revenue, 101, "restated figure from the later filing wins")
        XCTAssertEqual(years[1].revenue, 120, "earlier concept in the list wins for the same year")
        XCTAssertEqual(years[2].revenue, 150, "falls through to the alternative concept")
        XCTAssertEqual(years[1].totalAssets, 500)
    }

    func testPiotroskiPerfectScore() {
        var prior = AnnualFinancials(fiscalYear: 2023)
        prior.netIncome = 50; prior.totalAssets = 1_000; prior.operatingCashFlow = 60; prior.longTermDebt = 300
        prior.currentAssets = 200; prior.currentLiabilities = 150; prior.sharesOutstanding = 100
        prior.grossProfit = 300; prior.revenue = 800
        var cur = AnnualFinancials(fiscalYear: 2024)
        cur.netIncome = 80; cur.totalAssets = 1_000; cur.operatingCashFlow = 120; cur.longTermDebt = 250
        cur.currentAssets = 260; cur.currentLiabilities = 150; cur.sharesOutstanding = 98
        cur.grossProfit = 360; cur.revenue = 900
        XCTAssertEqual(FundamentalsCalculator.piotroskiF(current: cur, prior: prior), 9)
    }

    func testFilingCategories() {
        XCTAssertEqual(FilingCategory(form: "8-K", items: "2.02"), .pressRelease)
        XCTAssertEqual(FilingCategory(form: "SC 13G/A", items: nil), .ownership)
        XCTAssertEqual(FilingCategory(form: "SCHEDULE 13D", items: nil), .ownership)
        XCTAssertEqual(FilingCategory(form: "10-K", items: nil), .periodic)
        XCTAssertEqual(FilingCategory(form: "4", items: nil), .insider)
    }

    func testEdgarSubmissionsParsing() throws {
        let json = """
        {"filings":{"recent":{"accessionNumber":["0000320193-24-000123"],"form":["8-K"],"filingDate":["2024-08-01"],
         "reportDate":["2024-08-01"],"primaryDocument":["aapl-20240801.htm"],"primaryDocDescription":["8-K"],"items":["2.02,9.01"]}}}
        """
        let filings = try EdgarProvider.parseSubmissions(try JSONSerialization.jsonObject(with: Data(json.utf8)), cik: 320193, limit: 10)
        XCTAssertEqual(filings.count, 1)
        XCTAssertEqual(filings[0].documentURL?.absoluteString,
                       "https://www.sec.gov/Archives/edgar/data/320193/000032019324000123/aapl-20240801.htm")
        XCTAssertEqual(filings[0].category, .pressRelease)
    }

    func testFrameParsingAndDeepSyncYear() throws {
        let json = #"{"tag":"Assets","data":[{"cik":320193,"val":3.5E11,"end":"2024-09-28"},{"cik":789019,"val":5.1E11}]}"#
        let values = EdgarDeepSync.parseFrame(try JSONSerialization.jsonObject(with: Data(json.utf8)))
        XCTAssertEqual(values[320193], 3.5e11)
        XCTAssertEqual(values.count, 2)
        let cal = Calendar(identifier: .gregorian)
        XCTAssertEqual(EdgarDeepSync.latestCompleteYear(now: cal.date(from: DateComponents(year: 2026, month: 12, day: 7))!), 2025)
        XCTAssertEqual(EdgarDeepSync.latestCompleteYear(now: cal.date(from: DateComponents(year: 2026, month: 2, day: 1))!), 2024)
    }

    func testStooqCSV() {
        let bars = StooqProvider.parseCSV("Date,Open,High,Low,Close,Volume\n2024-01-02,10,11,9,10.5,1000\n2024-01-03,10.5,12,10,11,2000\n")
        XCTAssertEqual(bars.count, 2)
        XCTAssertEqual(bars[1].close, 11)
    }
}

final class ClaudeTests: XCTestCase {
    func testSchemaObjectsAreClosedAndFullyRequired() {
        func check(_ node: Any, path: String) {
            guard let dict = node as? [String: Any] else { return }
            if dict["type"] as? String == "object" {
                XCTAssertEqual(dict["additionalProperties"] as? Bool, false, path)
                let props = (dict["properties"] as? [String: Any]) ?? [:]
                XCTAssertEqual(Set(dict["required"] as? [String] ?? []), Set(props.keys), path)
                for (k, v) in props { check(v, path: path + "." + k) }
            }
            if let items = dict["items"] { check(items, path: path + "[]") }
        }
        check(Projection.jsonSchema, path: "$")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: Projection.jsonSchema))
        check(FilingSummary.jsonSchema, path: "summary")
        check(ProfileBuilder.jsonSchema, path: "profile")
        check(WatchlistScenarioResult.jsonSchema, path: "watchlist")
        check(CheckInReview.jsonSchema, path: "checkin")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: FilingSummary.jsonSchema))
    }

    func testStreamAccumulatorRebuildsBlocks() throws {
        var acc = StreamAccumulator()
        let events: [[String: Any]] = [
            ["type": "message_start", "message": ["model": "claude-opus-5-5", "usage": ["input_tokens": 12]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "Consider rates."]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig"]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "{\"a\":"]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "1}"]],
            ["type": "content_block_stop", "index": 1],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 40]],
        ]
        for e in events { _ = try acc.apply(e) }
        let r = try acc.finish()
        XCTAssertEqual(r.text, "{\"a\":1}")
        XCTAssertEqual(r.outputTokens, 40)
        let blocks = try JSONSerialization.jsonObject(with: Data(r.contentJSON.utf8)) as! [[String: Any]]
        XCTAssertEqual(blocks[0]["thinking"] as? String, "Consider rates.")
        XCTAssertEqual(blocks[0]["signature"] as? String, "sig")
    }

    func testRefusalSurfacesAsError() {
        var acc = StreamAccumulator()
        _ = try? acc.apply(["type": "message_delta", "delta": ["stop_reason": "refusal"]])
        XCTAssertThrowsError(try acc.finish())
    }

    func testRequestShape() throws {
        let client = AnthropicClient(apiKey: "test", effort: "high")
        let req = try client.makeRequest(system: "sys", messages: [.init(role: "user", content: "hi")],
                                         schema: Projection.jsonSchema, maxTokens: 1000)
        XCTAssertEqual(req.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertEqual(req.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")
        let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual((body["thinking"] as? [String: Any])?["type"] as? String, "adaptive")
        XCTAssertNil(body["temperature"])
        let oc = body["output_config"] as! [String: Any]
        XCTAssertEqual(oc["effort"] as? String, "high")
        XCTAssertEqual((oc["format"] as? [String: Any])?["type"] as? String, "json_schema")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
    }

    func testConsistencyWarnings() {
        let s = { (n: String, p: Double, t: Double) in
            Scenario(name: n, probability: p, priceTarget: t, revenueCAGR: 5, operatingMargin: 20, eps: t / 20,
                     valuationMultiple: 20, multipleType: "P/E", narrative: "")
        }
        let good = Projection(summary: "", currentPrice: 100, horizonMonths: 12,
                              scenarios: [s("bear", 25, 80), s("base", 50, 110), s("bull", 25, 140)],
                              expectedPrice: 110, sensitivities: [], keyDrivers: [], risks: [], invalidationSignals: [],
                              signposts: [], dataGaps: [], confidence: "medium", confidenceRationale: "")
        XCTAssertEqual(HypothesisEngine.consistencyWarnings(good), [])
        let bad = Projection(summary: "", currentPrice: 100, horizonMonths: 12,
                             scenarios: [s("bear", 30, 80), s("base", 50, 110), s("bull", 30, 140)],
                             expectedPrice: 150, sensitivities: [], keyDrivers: [], risks: [], invalidationSignals: [],
                             signposts: [], dataGaps: [], confidence: "medium", confidenceRationale: "")
        XCTAssertEqual(HypothesisEngine.consistencyWarnings(bad).count, 2)
    }

    func testPromptIncludesAssumptionsAndExcludesAnalystsByDefault() {
        let ctx = CompanyContext(profile: CompanyProfile(ticker: "TEST1", name: "Test Co"), price: 50, metrics: ["peTTM": 15],
                                 financials: [], headlines: ["Test Co beats"],
                                 analyst: AnalystSummary(priceTarget: PriceTarget(high: 99, low: 1, mean: 77, median: 70, lastUpdated: nil)))
        var input = HypothesisInput(ticker: "TEST1", thesis: "Rates fall.", horizon: .twoYears,
                                    macro: [MacroAssumption(knob: .fedFunds, value: 2.5, baseline: 4.0)],
                                    tags: [EventTag(name: "Recession", probability: 30, timing: "2027")])
        var prompt = HypothesisEngine.userPrompt(input: input, context: ctx)
        XCTAssertTrue(prompt.contains("Fed funds rate: 2.50% (today: 4.00%)  ← user-adjusted"))
        XCTAssertTrue(prompt.contains("Recession, probability 30%, timing: 2027"))
        XCTAssertTrue(prompt.contains("24 months"))
        XCTAssertFalse(prompt.contains("77.00"), "analyst targets excluded unless the toggle is on")
        input.includeAnalystConsensus = true
        prompt = HypothesisEngine.userPrompt(input: input, context: ctx)
        XCTAssertTrue(prompt.contains("77.00"))
    }
}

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

final class ValuationTests: XCTestCase {
    func testDCFMatchesHandCalculation() throws {
        // Flat 0% growth, 10% discount, 0% terminal: value = FCF/r (perpetuity).
        let i = DCFInputs(baseFCF: 100, growthStage1: 0, growthStage2: 0, fade: false, terminalGrowth: 0,
                          discountRate: 10, netCash: 50, sharesOutstanding: 10)
        let r = try DCF.run(i)
        XCTAssertEqual(r.enterpriseValue, 1_000, accuracy: 1e-6)
        XCTAssertEqual(r.valuePerShare, 105, accuracy: 1e-6)
        XCTAssertThrowsError(try DCF.run(DCFInputs(baseFCF: 1, growthStage1: 0, growthStage2: 0, terminalGrowth: 9,
                                                   discountRate: 8, sharesOutstanding: 1)))
    }

    func testGrowthFadeLandsOnStage2() {
        let path = DCF.growthPath(DCFInputs(baseFCF: 1, growthStage1: 20, growthStage2: 4, sharesOutstanding: 1))
        XCTAssertEqual(path.count, 10)
        XCTAssertEqual(path[0], 20)
        XCTAssertEqual(path[4], 20)
        XCTAssertEqual(path[9], 4, accuracy: 1e-9)
        XCTAssertTrue(path[5] < 20 && path[5] > 4)
    }

    func testReverseDCFRoundTrips() throws {
        var i = DCFInputs(baseFCF: 1_000, growthStage1: 12, growthStage2: 3, terminalGrowth: 2.5, discountRate: 9,
                          netCash: -500, sharesOutstanding: 100)
        let price = try DCF.run(i).valuePerShare
        i.growthStage1 = 0
        XCTAssertEqual(try XCTUnwrap(DCF.impliedStage1Growth(i, price: price)), 12, accuracy: 1e-4)
        i.growthStage1 = 12
        XCTAssertEqual(try XCTUnwrap(DCF.impliedDiscountRate(i, price: price)), 9, accuracy: 1e-4)
        let grid = DCF.sensitivity(i, discountRates: [8, 9, 10], terminalGrowths: [2, 2.5, 3])
        XCTAssertEqual(grid[1][1] ?? 0, price, accuracy: 1e-6)
        XCTAssertGreaterThan(grid[0][1] ?? 0, grid[2][1] ?? 0)   // lower discount rate, higher value
    }

    func testBlackScholesKnownValueAndParity() {
        // Hull's textbook example: S=42, K=40, r=10%, σ=20%, T=0.5 → call 4.76, put 0.81.
        let i = OptionInputs(spot: 42, strike: 40, years: 0.5, volatility: 0.2, rate: 0.1)
        let c = BlackScholes.evaluate(.call, i), p = BlackScholes.evaluate(.put, i)
        XCTAssertEqual(c.price, 4.76, accuracy: 0.01)
        XCTAssertEqual(p.price, 0.81, accuracy: 0.01)
        XCTAssertEqual(c.price - p.price, 42 - 40 * exp(-0.1 * 0.5), accuracy: 1e-9)   // put–call parity
        XCTAssertEqual(c.delta - p.delta, 1, accuracy: 1e-9)
        XCTAssertEqual(c.gamma, p.gamma, accuracy: 1e-12)
        XCTAssertLessThan(c.theta, 0)
    }

    func testImpliedVolRecoversInput() throws {
        let i = OptionInputs(spot: 100, strike: 120, years: 0.75, volatility: 0.37, rate: 0.04, dividendYield: 0.01)
        for kind in OptionKind.allCases {
            let premium = BlackScholes.evaluate(kind, i).price
            XCTAssertEqual(try XCTUnwrap(BlackScholes.impliedVolatility(kind, premium: premium, i)), 0.37, accuracy: 1e-5)
        }
        XCTAssertNil(BlackScholes.impliedVolatility(.call, premium: 0.0001, OptionInputs(spot: 100, strike: 50, years: 1, volatility: 0.2, rate: 0)))
    }

    func testHistoricalVolatility() {
        // Alternating ±1% daily moves → σ_daily ≈ 1%, annualised ≈ 15.9%.
        var price = 100.0
        let bars: [PriceBar] = (0..<100).map { n in
            price *= n % 2 == 0 ? 1.01 : 1 / 1.01
            return PriceBar(date: Date(timeIntervalSince1970: Double(n) * 86_400), open: price, high: price, low: price, close: price, volume: 0)
        }
        XCTAssertEqual(BlackScholes.historicalVolatility(bars) ?? 0, 0.01 * 252.0.squareRoot(), accuracy: 0.002)
    }

    func testPayoffAndBreakevens() {
        let legs = [OptionLeg(instrument: .call, quantity: 1, strike: 100, premium: 5)]
        let curve = Payoff.curve(legs, around: 100)
        XCTAssertEqual(Payoff.breakevens(curve).first ?? 0, 105, accuracy: 0.5)
        XCTAssertEqual(curve.first?.profit, -500)
        XCTAssertEqual(Payoff.netDebit(legs), 500)
        let condor = OptionStrategy.ironCondor.legs(spot: 100, years: 0.25, volatility: 0.3, rate: 0.04, dividendYield: 0)
        XCTAssertLessThan(Payoff.netDebit(condor), 0)   // credit strategy
        XCTAssertEqual(Payoff.breakevens(Payoff.curve(condor, around: 100)).count, 2)
    }
}

final class ResearchAssistantTests: XCTestCase {
    func testProfileDraftIsValidatedAndClamped() {
        typealias C = ProfileDraft.DraftCriterion
        let draft = ProfileDraft(
            name: "Cheap growers", summary: "Growth at a fair price.",
            criteria: [
                C(parameter: "revenueGrowthYoY", lower: 15, upper: 9_999, weight: 9, mustHave: false, sectorRelative: false, why: "growth"),
                C(parameter: "peTTM", lower: 30, upper: 5, weight: 3, mustHave: true, sectorRelative: false, why: "cheap"),
                C(parameter: "peTTM", lower: 1, upper: 2, weight: 3, mustHave: false, sectorRelative: false, why: "dup"),
                C(parameter: "evToEBITDA", lower: 0, upper: 30, weight: 2, mustHave: false, sectorRelative: true, why: "cheap vs peers"),
                C(parameter: "projectedEPSGrowthNextFY", lower: 0, upper: 50, weight: 2, mustHave: false, sectorRelative: false, why: "premium"),
                C(parameter: "notAParameter", lower: 0, upper: 1, weight: 2, mustHave: false, sectorRelative: false, why: "bogus"),
            ],
            sectors: ["Technology", "Made-up sector"], countries: ["US"], notScreenable: ["Great management"])
        let p = ProfileBuilder.profile(from: draft, knownSectors: ["Technology", "Banking"], knownCountries: ["US"])
        XCTAssertEqual(p.criteria.map(\.parameter), [.revenueGrowthYoY, .peTTM, .evToEBITDA])
        let growth = p.criteria[0]
        XCTAssertEqual(growth.weight, 5)
        XCTAssertEqual(growth.upper, ParameterID.revenueGrowthYoY.definition.bounds.upperBound)
        XCTAssertEqual(p.criteria[1].lower, 5)
        XCTAssertEqual(p.criteria[1].upper, 30)
        XCTAssertTrue(p.criteria[1].mustHave)
        XCTAssertEqual(p.criteria[2].mode, .sectorPercentile)
        XCTAssertEqual(p.filters.sectors, ["Technology"])
        XCTAssertTrue(p.notes.contains("Great management"))
    }

    func testCatalogueExcludesPremiumAndAnalystData() {
        let catalogue = ProfileBuilder.catalogue()
        XCTAssertTrue(catalogue.contains("peTTM"))
        XCTAssertFalse(catalogue.contains("projectedEPSGrowthNextFY"))
        XCTAssertFalse(catalogue.lowercased().contains("recommendation"))
    }

    func testMacroPresetAppliesFromBaselineAndClamps() {
        let macro = MacroKnob.allCases.map { MacroAssumption(knob: $0, value: $0.fallbackValue, baseline: $0 == .fedFunds ? 1.0 : nil) }
        let recession = MacroPreset.all.first { $0.name == "Recession" }!
        let out = recession.apply(to: macro)
        let ff = out.first { $0.knob == .fedFunds }!
        XCTAssertEqual(ff.value, MacroKnob.fedFunds.range.lowerBound)          // 1.0 − 2.5 clamps at 0
        let hy = out.first { $0.knob == .highYieldSpread }!
        XCTAssertEqual(hy.value, 7.5, accuracy: 1e-9)
        let untouched = out.first { $0.knob == .gold }!
        XCTAssertEqual(untouched.value, MacroKnob.gold.fallbackValue)
        for a in out { XCTAssertTrue(a.knob.range.contains(a.value), "\(a.knob)") }
    }

    func testScenarioPromptListsCompaniesAndChanges() {
        var input = HypothesisInput(thesis: "Rates fall fast.")
        input.macro = [MacroAssumption(knob: .fedFunds, value: 2, baseline: 4.25)]
        let briefs = [CompanyBrief(ticker: "AAA", name: "Alpha", sector: "Tech", price: 10, metrics: ["peTTM": 20])]
        let prompt = ResearchAssistant.scenarioPrompt(input: input, companies: briefs)
        XCTAssertTrue(prompt.contains("AAA — Alpha"))
        XCTAssertTrue(prompt.contains("changed"))
        XCTAssertTrue(prompt.contains("Rates fall fast."))
    }
}

final class JournalAndReportTests: XCTestCase {
    func sampleHypothesis(created: Date) -> SavedHypothesis { Self.makeSample(created: created) }

    static func makeSample(created: Date) -> SavedHypothesis {
        let s = { (n: String, p: Double, t: Double) in
            Scenario(name: n, probability: p, priceTarget: t, revenueCAGR: 5, operatingMargin: 20, eps: t / 20,
                     valuationMultiple: 20, multipleType: "P/E", narrative: "\(n) story")
        }
        let projection = Projection(summary: "Margins expand.", currentPrice: 100, horizonMonths: 12,
                                    scenarios: [s("bear", 25, 81), s("base", 50, 121), s("bull", 25, 144)],
                                    expectedPrice: 116.75, sensitivities: [], keyDrivers: ["Pricing"], risks: ["Competition"],
                                    invalidationSignals: ["Margin falls"], signposts: ["Q2 margin"], dataGaps: [],
                                    confidence: "medium", confidenceRationale: "Thin history")
        let context = CompanyContext(profile: CompanyProfile(ticker: "ABC", name: "Alpha Beta"), price: 100, metrics: ["peTTM": 20],
                                     financials: [], headlines: [], analyst: nil)
        return SavedHypothesis(title: "ABC: margins", createdAt: created,
                               input: HypothesisInput(ticker: "ABC", thesis: "Margins expand.", horizon: .oneYear),
                               context: context, projection: projection, conversation: [], model: "test")
    }

    func testCheckInProgressHalfway() throws {
        let created = Date(timeIntervalSince1970: 0)
        let h = sampleHypothesis(created: created)
        let halfway = created.addingTimeInterval(6 * 30.4375 * 86_400)
        let prog = try XCTUnwrap(CheckInProgress(hypothesis: h, price: 110, now: halfway))
        XCTAssertEqual(prog.elapsed, 0.5, accuracy: 1e-9)
        XCTAssertEqual(prog.returnSoFar, 10, accuracy: 1e-9)
        XCTAssertEqual(prog.pathToday["base"] ?? 0, 110, accuracy: 1e-9)    // sqrt(1.21) × 100
        XCTAssertEqual(prog.pathToday["bear"] ?? 0, 90, accuracy: 1e-9)
        XCTAssertEqual(prog.nearestScenario, "base")
        XCTAssertEqual(CheckInProgress.paths(for: h, steps: 4).count, 15)
    }

    func testOldJournalsDecodeWithoutCheckIns() throws {
        var h = sampleHypothesis(created: Date())
        h.checkIns = [CheckIn(price: 105, note: "fine")]
        let enc = JSONEncoder()
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: enc.encode(h)) as? [String: Any])
        XCTAssertNotNil(obj["checkIns"])
        obj.removeValue(forKey: "checkIns")
        let old = try JSONDecoder().decode(SavedHypothesis.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(old.checkIns, [])
        let roundTrip = try JSONDecoder().decode(SavedHypothesis.self, from: enc.encode(h))
        XCTAssertEqual(roundTrip.checkIns.first?.note, "fine")
    }

    func testCheckInPromptIncludesProgressAndSignals() {
        let h = sampleHypothesis(created: Date().addingTimeInterval(-90 * 86_400))
        var today = h.context
        today.price = 112
        today.metrics["peTTM"] = 22
        let prompt = CheckInEngine.prompt(hypothesis: h, today: today, progress: CheckInProgress(hypothesis: h, price: 112))
        XCTAssertTrue(prompt.contains("Margin falls"))
        XCTAssertTrue(prompt.contains("Horizon elapsed"))
        XCTAssertTrue(prompt.contains("20.0× → 22.0×"), prompt)
    }

    func testHypothesisReportAndHTML() {
        var h = sampleHypothesis(created: Date().addingTimeInterval(-30 * 86_400))
        h.checkIns = [CheckIn(price: 104, note: "Q1 fine")]
        let md = Report.hypothesis(h, currentPrice: 105)
        XCTAssertTrue(md.contains("| Base | 50% | 121.00 |"), md)
        XCTAssertTrue(md.contains("Where it stands"))
        XCTAssertTrue(md.contains("Q1 fine"))
        let html = Report.html(fromMarkdown: md, title: "T <1>")
        XCTAssertTrue(html.contains("<table>"))
        XCTAssertTrue(html.contains("<th>Scenario</th>"))
        XCTAssertFalse(html.contains("|---"))
        XCTAssertTrue(html.contains("<title>T &lt;1&gt;</title>"))
        XCTAssertTrue(html.contains("<strong>Base.</strong>"))
    }

    func testComparisonReportOnlyShowsRowsWithData() {
        let md = Report.comparison([("AAA", "Alpha", ["peTTM": 10]), ("BBB", "Beta", ["peTTM": 30, "roe": 15])])
        XCTAssertTrue(md.contains("| P/E (TTM) | 10.0× | 30.0× |") || md.contains("| 10.0× | 30.0× |"), md)
        XCTAssertTrue(md.contains("–"))
        XCTAssertFalse(md.contains("Altman"))
    }
}

final class ResearchAgentTests: XCTestCase {
    func demoAgent() -> ResearchAgent {
        let demo = DemoProvider()
        let env = AgentEnvironment(market: demo, filings: demo, prices: demo, macro: demo, universe: DemoProvider.universe(),
                                   watchlist: ["X"], hypotheses: [], profiles: ThesisProfile.starterProfiles, notes: ["X": "Watch margins"])
        return ResearchAgent(client: AnthropicClient(apiKey: "test"), env: env)
    }

    func use(_ name: String, _ input: [String: Any]?) -> AnthropicClient.ToolUse {
        AnthropicClient.ToolUse(id: "toolu_1", name: name, inputJSON: "{}", input: input)
    }

    func testToolDefinitionsAreWellFormed() throws {
        let tools = ResearchAgent.tools
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }).count, tools.count)
        for t in tools {
            XCTAssertNotNil(t["description"] as? String)
            let schema = try XCTUnwrap(t["input_schema"] as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            let props = schema["properties"] as? [String: Any] ?? [:]
            for r in schema["required"] as? [String] ?? [] { XCTAssertNotNil(props[r], "\(t["name"]!) requires \(r)") }
        }
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: tools))
        // Paid-only data stays out; ownership is now screenable (estimated from SEC 13F and Form 4 data).
        XCTAssertFalse(ResearchAgent.screenableIDs.contains("projectedEPSGrowthNextFY"))
        XCTAssertTrue(ResearchAgent.screenableIDs.contains("institutionalOwnership"))
        XCTAssertTrue(ResearchAgent.screenableIDs.contains("insiderOwnership"))
    }

    func testScreenToolFiltersAndSorts() async {
        let agent = demoAgent()
        let (out, isError) = await agent.execute(use("screen_universe", [
            "filters": [["parameter": "peTTM", "min": 5, "max": 25]], "sort_by": "roe", "limit": 5,
        ]))
        XCTAssertFalse(isError)
        XCTAssertTrue(out.contains("companies match"), out)
        let rows = out.split(separator: "\n").dropFirst(2)
        XCTAssertLessThanOrEqual(rows.count, 5)
    }

    func testInvalidInputIsReturnedAsErrorWithoutRunning() async {
        let agent = demoAgent()
        let (out, isError) = await agent.execute(AnthropicClient.ToolUse(id: "toolu_2", name: "get_company_snapshot", inputJSON: "{\"ticker\": \"AB", input: nil))
        XCTAssertTrue(isError)
        XCTAssertTrue(out.contains("INVALID_JSON"))
        let (out2, isError2) = await agent.execute(use("get_company_snapshot", ["ticker": ""]))
        XCTAssertTrue(isError2)
        XCTAssertTrue(out2.contains("ticker"))
        let (_, isError3) = await agent.execute(use("no_such_tool", [:]))
        XCTAssertTrue(isError3)
    }

    func testSnapshotStatsAndUserContext() async throws {
        let agent = demoAgent()
        let ticker = DemoProvider.universe()[0].ticker
        let (snap, e1) = await agent.execute(use("get_company_snapshot", ["ticker": ticker]))
        XCTAssertFalse(e1, snap)
        XCTAssertTrue(snap.contains("Metrics:"))
        let (stats, e2) = await agent.execute(use("sector_stats", ["parameter": "peTTM", "ticker": ticker]))
        XCTAssertFalse(e2, stats)
        XCTAssertTrue(stats.contains("median"))
        let (ctx, _) = await agent.execute(use("get_user_context", [:]))
        XCTAssertTrue(ctx.contains("Watch margins"))
        XCTAssertTrue(ctx.contains("Quality compounder") || ctx.contains("Thesis profiles"))
        let (dcf, e3) = await agent.execute(use("run_dcf", ["ticker": ticker, "discount_rate": 9]))
        XCTAssertFalse(e3, dcf)
        XCTAssertTrue(dcf.contains("Value per share"))
    }

    func testRequestIncludesToolsWithEagerStreamingAndCaching() throws {
        let client = AnthropicClient(apiKey: "k")
        let req = try client.makeRequest(system: "s", messages: [.init(role: "user", content: "hi")], schema: nil,
                                         tools: ResearchAgent.tools, maxTokens: 100, cacheConversation: true)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: req.httpBody!) as? [String: Any])
        let tools = try XCTUnwrap(body["tools"] as? [[String: Any]])
        XCTAssertTrue(tools.allSatisfy { $0["eager_input_streaming"] as? Bool == true })
        XCTAssertNotNil(body["cache_control"])
    }

    func testAccumulatorReportsToolUsesAndInvalidJSON() throws {
        var acc = StreamAccumulator()
        let events: [[String: Any]] = [
            ["type": "message_start", "message": ["model": "m", "usage": ["input_tokens": 5]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "tool_use", "id": "t1", "name": "list_sectors", "input": [:]]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": "{}"]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1, "content_block": ["type": "tool_use", "id": "t2", "name": "get_company_snapshot", "input": [:]]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "{\"ticker\": \"AB"]],
            ["type": "content_block_stop", "index": 1],
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 9]],
        ]
        for e in events { _ = try acc.apply(e) }
        let r = try acc.finish()
        XCTAssertEqual(r.stopReason, "tool_use")
        XCTAssertEqual(r.toolUses.map(\.name), ["list_sectors", "get_company_snapshot"])
        XCTAssertNotNil(r.toolUses[0].input)
        XCTAssertNil(r.toolUses[1].input)
        // The replayed content stays valid JSON with an object input.
        let blocks = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.contentJSON.utf8)) as? [[String: Any]])
        XCTAssertNotNil(blocks[1]["input"] as? [String: Any])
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

final class ValuationHistoryTests: XCTestCase {
    func testMultiplesUseOnlyPublishedFundamentals() throws {
        let cal = Calendar(identifier: .gregorian)
        var years: [AnnualFinancials] = []
        for (y, eps) in [(2021, 2.0), (2022, 4.0), (2023, 5.0)] {
            var f = AnnualFinancials(fiscalYear: y)
            f.epsDiluted = eps
            f.revenue = 1_000
            f.sharesOutstanding = 10
            f.operatingCashFlow = 120
            f.capex = 20
            years.append(f)
        }
        // Flat $100 price from mid-2022 to end of 2024.
        let start = cal.date(from: DateComponents(year: 2022, month: 6, day: 1))!
        let bars = (0..<940).map { i in
            PriceBar(date: start.addingTimeInterval(Double(i) * 86_400), open: 100, high: 100, low: 100, close: 100, volume: 0)
        }
        let h = ValuationHistory.compute(financials: years, bars: bars)
        let pe = try XCTUnwrap(h.first { $0.multiple == .pe })
        // Before mid-March 2023 the FY2021 EPS (2.0) applies: P/E 50; then FY2022 (4.0): 25; from mid-March 2024 FY2023: 20.
        let june2022 = try XCTUnwrap(pe.points.first)
        XCTAssertEqual(june2022.value, 50, accuracy: 1e-9)
        let mid2023 = try XCTUnwrap(pe.points.first { cal.component(.year, from: $0.date) == 2023 && cal.component(.month, from: $0.date) == 8 })
        XCTAssertEqual(mid2023.value, 25, accuracy: 1e-9)
        XCTAssertEqual(pe.current ?? 0, 20, accuracy: 1e-9)
        XCTAssertLessThan(pe.currentPercentile ?? 100, 40)
        XCTAssertGreaterThan(pe.cheapness ?? 0, 60)
        let ps = try XCTUnwrap(h.first { $0.multiple == .ps })
        XCTAssertEqual(ps.current ?? 0, 1.0, accuracy: 1e-9)          // 100 × 10 / 1000
        let fy = try XCTUnwrap(h.first { $0.multiple == .fcfYield })
        XCTAssertEqual(fy.current ?? 0, 10, accuracy: 1e-9)           // 100 / 1000
        XCTAssertNil(h.first { $0.multiple == .pb })                  // no equity data
    }
}

final class AlertEngineTests: XCTestCase {
    func filing(_ id: String, _ form: String = "8-K") -> Filing {
        Filing(accessionNumber: id, form: form, filedAt: Date(), reportDate: nil, description: "Results", items: "2.02",
               documentURL: nil, indexURL: nil)
    }

    func testPriceRuleArmsThenFiresOnceAndRearms() {
        let rule = AlertRule(kind: .priceAbove, ticker: "AAA", level: 100)
        var state = AlertState()
        func run(_ price: Double) -> Int {
            let r = AlertEngine.evaluate(rules: [rule], snapshot: MonitorSnapshot(quotes: ["AAA": Quote(price: price)]), state: state)
            state = r.state
            return r.events.count
        }
        XCTAssertEqual(run(105), 0)     // already above on first look: arm only
        XCTAssertEqual(run(95), 0)      // re-armed
        XCTAssertEqual(run(101), 1)     // crossed
        XCTAssertEqual(run(110), 0)     // still above: no repeat
    }

    func testNewFilingsAndInsiderBuysFireOnlyForNewItems() {
        let rules = [AlertRule(kind: .newFiling), AlertRule(kind: .insiderBuying)]
        var snap = MonitorSnapshot(watchlist: ["AAA"])
        snap.filings["AAA"] = [filing("1"), filing("2", "4")]
        snap.insiders["AAA"] = [InsiderTransaction(name: "CEO", sharesAfter: nil, change: 1_000, transactionDate: "2026-12-01", price: 10, code: "P")]
        var r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: AlertState())
        XCTAssertTrue(r.events.isEmpty)                                    // first run seeds memory
        snap.filings["AAA"]!.append(filing("3", "10-Q"))
        snap.filings["AAA"]!.append(filing("4", "4"))                       // form 4 not watched by default
        snap.insiders["AAA"]!.append(InsiderTransaction(name: "CFO", sharesAfter: nil, change: 500, transactionDate: "2026-12-03", price: 11, code: "P"))
        r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: r.state)
        XCTAssertEqual(r.events.count, 2)
        XCTAssertTrue(r.events.contains { $0.title.contains("10-Q") })
        XCTAssertTrue(r.events.contains { $0.body.contains("CFO") })
        r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: r.state)
        XCTAssertTrue(r.events.isEmpty)
    }

    func testDailyMoveOncePerDayAndScreenerChanges() {
        let pid = UUID()
        let rules = [AlertRule(kind: .dailyMove, level: 4), AlertRule(kind: .screenerChange, profileID: pid, topN: 3)]
        var snap = MonitorSnapshot(quotes: ["AAA": Quote(price: 10, percentChange: -6.5), "BBB": Quote(price: 5, percentChange: 1)],
                                   topByProfile: [pid: ["A", "B", "C", "D"]], profileNames: [pid: "Value"], watchlist: ["AAA", "BBB"])
        var r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: AlertState())
        XCTAssertEqual(r.events.count, 1)
        XCTAssertTrue(r.events[0].title.contains("down 6.5%"))
        snap.topByProfile[pid] = ["A", "C", "E"]
        r = AlertEngine.evaluate(rules: rules, snapshot: snap, state: r.state)
        XCTAssertEqual(r.events.count, 1)
        XCTAssertTrue(r.events[0].body.contains("Entered: E"))
        XCTAssertTrue(r.events[0].body.contains("Left: B"))
    }

    func testBriefPromptIncludesFilingsAndBuys() {
        let day = DailyBriefBuilder.CompanyDay(ticker: "AAA", name: "Alpha", quote: Quote(price: 10, percentChange: 3), headlines: ["Alpha wins contract"],
                                               filings: [filing("9")], insiderBuys: [])
        let p = DailyBriefBuilder.prompt(date: Date(), companies: [day], macro: ["vix: 15"], alerts: [])
        XCTAssertTrue(p.contains("Alpha wins contract"))
        XCTAssertTrue(p.contains("8-K"))
        XCTAssertTrue(p.contains("+3.00%"))
    }
}

final class CalendarTests: XCTestCase {
    func testMacroReleaseLabels() {
        XCTAssertEqual(MacroReleases.label(for: "Consumer Price Index"), "CPI inflation")
        XCTAssertEqual(MacroReleases.label(for: "Employment Situation"), "Jobs report (payrolls, unemployment)")
        XCTAssertNil(MacroReleases.label(for: "Z.1 Financial Accounts of the United States"))
    }

    func testDemoCalendarAndBriefPrompt() async throws {
        let demo = DemoProvider()
        let from = Date(), to = from.addingTimeInterval(30 * 86_400)
        let earnings = try await demo.earningsCalendar(from: from, to: to, ticker: nil)
        XCTAssertFalse(earnings.isEmpty)
        XCTAssertTrue(earnings.allSatisfy { ($0.day ?? .distantPast) <= to.addingTimeInterval(86_400) })
        let macro = try await demo.releaseCalendar(from: from, to: to)
        XCTAssertTrue(macro.contains { $0.title.contains("CPI") })
        let ticker = try XCTUnwrap(earnings.first?.ticker)
        let ctx = try await CompanyContext.fetch(market: demo, filings: demo, ticker: ticker, includeAnalyst: false)
        let prompt = EarningsBrief.prompt(context: ctx, event: earnings[0], surprises: [EarningsSurprise(period: "2026-09-30", actual: 1.1, estimate: 1.0, surprisePercent: 10)], hypothesis: nil)
        XCTAssertTrue(prompt.contains("+10.0%"))
        XCTAssertTrue(prompt.contains(ticker))
    }
}

final class DebateTests: XCTestCase {
    func testDebateSchemasAndMarkdown() throws {
        for schema in [DebateCase.jsonSchema, DebateRebuttal.jsonSchema, DebateVerdict.jsonSchema] {
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            let props = schema["properties"] as? [String: Any] ?? [:]
            XCTAssertEqual(Set(schema["required"] as? [String] ?? []), Set(props.keys))
        }
        var r = DebateResult()
        r.bull = DebateCase(headline: "Cheap compounder", arguments: [.init(claim: "ROE 25%", evidence: "Return on equity 25%")], whatWouldChangeMyMind: "Margin falls")
        r.verdict = DebateVerdict(strongestBullPoint: "ROE", strongestBearPoint: "Debt", evidenceBalance: "balanced", balanceRationale: "Both fair",
                                  cruxes: [.init(question: "Can margins hold?", whatToWatch: "Q2 gross margin")], blindSpots: [])
        let md = DebateEngine.markdown(r, company: "Alpha")
        XCTAssertTrue(md.contains("Evidence balanced"))
        XCTAssertTrue(md.contains("Cheap compounder"))
        XCTAssertTrue(md.contains("Q2 gross margin"))
    }

    func testBriefingIncludesThesisAndMetrics() async throws {
        let demo = DemoProvider()
        let t = DemoProvider.universe()[0].ticker
        let ctx = try await CompanyContext.fetch(market: demo, filings: demo, ticker: t, includeAnalyst: false)
        let b = DebateEngine.briefing(ctx, thesis: "Margins expand")
        XCTAssertTrue(b.contains("Margins expand"))
        XCTAssertTrue(b.contains("## Metrics"))
    }
}

final class SimilarityTests: XCTestCase {
    func testNearestNeighbourIsTheNearTwin() throws {
        var universe: [UniverseEntry] = []
        for i in 0..<40 {
            let v: [String: Double] = [
                "marketCap": Double(1_000 + i * 900), "revenueGrowthYoY": Double(i % 20), "revenueGrowth3Y": Double((i * 3) % 25),
                "grossMargin": Double(20 + (i * 7) % 60), "operatingMargin": Double((i * 5) % 35), "netMargin": Double((i * 3) % 25),
                "roe": Double((i * 11) % 40), "debtToEquity": Double(i % 7) / 3, "beta": 0.6 + Double(i % 9) / 10,
            ]
            universe.append(UniverseEntry(ticker: "T\(i)", name: "Co \(i)", sector: i % 2 == 0 ? "Tech" : "Retail", values: v))
        }
        var twinValues = universe[10].values
        twinValues["grossMargin"]! += 1
        twinValues["roe"]! += 0.5
        universe.append(UniverseEntry(ticker: "TWIN", name: "Twin", sector: "Tech", values: twinValues))
        let r = SimilarityFinder.find(target: universe[10], universe: universe)
        XCTAssertEqual(r.first?.entry.ticker, "TWIN")
        XCTAssertGreaterThan(r.first?.similarity ?? 0, 80)
        XCTAssertFalse(r.contains { $0.entry.ticker == "T10" })
        let sameSector = SimilarityFinder.find(target: universe[10], universe: universe, sameSector: true)
        XCTAssertTrue(sameSector.allSatisfy { $0.entry.sector == "Tech" })
    }
}

final class MacroTests: XCTestCase {
    func obs(_ values: [Double], id: String = "X") -> [MacroObservation] {
        values.enumerated().map { i, v in
            MacroObservation(seriesID: id, date: DateFormats.ymd.string(from: Date(timeIntervalSince1970: Double(i) * 31 * 86_400)), value: v)
        }
    }

    func testSahmRule() {
        let flat = obs(Array(repeating: 4.0, count: 15))
        XCTAssertEqual(MacroAnalyzer.sahm(flat) ?? -1, 0, accuracy: 1e-9)
        let rising = obs(Array(repeating: 3.5, count: 12) + [4.0, 4.2, 4.4])
        XCTAssertEqual(MacroAnalyzer.sahm(rising) ?? 0, 4.2 - 3.5, accuracy: 1e-9)
    }

    func testRegimeClassification() {
        let calm: [String: [MacroObservation]] = [
            "T10Y2Y": obs(Array(repeating: 0.8, count: 300)), "UNRATE": obs(Array(repeating: 4.0, count: 20)),
            "BAMLH0A0HYM2": obs(Array(repeating: 3.0, count: 300)), "A191RL1Q225SBEA": obs([2.5, 2.4]),
            "CPI_YOY": obs([2.2, 2.1, 2.1, 2.0, 2.1, 2.0, 2.0]),
        ]
        let r = MacroAnalyzer.analyze(history: calm)
        XCTAssertEqual(r.growth, "Expansion")
        XCTAssertEqual(r.inflation, "Near target")
        let stress: [String: [MacroObservation]] = [
            "T10Y2Y": obs(Array(repeating: -0.4, count: 300)), "UNRATE": obs(Array(repeating: 3.5, count: 12) + [4.0, 4.2, 4.4]),
            "BAMLH0A0HYM2": obs(Array(repeating: 3.0, count: 260) + Array(repeating: 6.5, count: 40)), "A191RL1Q225SBEA": obs([1.0, -0.5]),
            "CPI_YOY": obs([3.0, 3.2, 3.4, 3.6, 3.8, 4.0, 4.3]),
        ]
        let s = MacroAnalyzer.analyze(history: stress)
        XCTAssertEqual(s.growth, "Contraction risk")
        XCTAssertEqual(s.inflation, "Re-accelerating")
    }

    func testHistoryTransformsYoY() async throws {
        let demo = DemoProvider()
        let from = Date().addingTimeInterval(-3 * 365 * 86_400)
        let cpi = try await demo.history(.cpiInflation, from: from)
        XCTAssertFalse(cpi.isEmpty)
        XCTAssertEqual(cpi.last?.value ?? 0, 2.8, accuracy: 0.2)
        let payrolls = try await demo.history(.payrolls, from: from)
        XCTAssertEqual(payrolls.last?.value ?? 0, 140, accuracy: 1)
    }
}

final class DividendTests: XCTestCase {
    func testStreakCoverageAndScore() throws {
        var years: [AnnualFinancials] = []
        for (i, dps) in [1.00, 1.05, 1.10, 1.10, 1.20, 1.30].enumerated() {
            var f = AnnualFinancials(fiscalYear: 2020 + i)
            f.dividendsPerShare = dps
            f.sharesOutstanding = 100
            f.dividendsPaid = dps * 100
            f.netIncome = 300
            f.operatingCashFlow = 400
            f.capex = 100
            f.longTermDebt = 200
            f.cash = 100
            years.append(f)
        }
        let a = try XCTUnwrap(DividendAnalyzer.analyze(financials: years, bars: [], currentPrice: 40, interestCoverage: 12))
        XCTAssertEqual(a.growthStreak, 2)                // 1.10 → 1.20 → 1.30
        XCTAssertEqual(a.yearsWithoutCut, 6)
        XCTAssertEqual(a.cagr5 ?? 0, (pow(1.3, 0.2) - 1) * 100, accuracy: 1e-9)
        XCTAssertEqual(a.currentYield ?? 0, 1.3 / 40 * 100, accuracy: 1e-9)
        XCTAssertEqual(a.years.last?.payoutRatio ?? 0, 130 / 300 * 100, accuracy: 1e-9)
        XCTAssertEqual(a.years.last?.fcfCoverage ?? 0, 300 / 130, accuracy: 1e-9)
        XCTAssertGreaterThan(a.safetyScore, 75)
        XCTAssertNil(DividendAnalyzer.analyze(financials: [AnnualFinancials(fiscalYear: 2024)], bars: [], currentPrice: 10, interestCoverage: nil))
    }
}

final class Funds13FTests: XCTestCase {
    func testParseNamespacedInformationTable() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ns1:informationTable xmlns:ns1="http://www.sec.gov/edgar/document/thirteenf/informationtable">
          <ns1:infoTable>
            <ns1:nameOfIssuer>APPLE INC</ns1:nameOfIssuer><ns1:titleOfClass>COM</ns1:titleOfClass><ns1:cusip>037833100</ns1:cusip>
            <ns1:value>1000000</ns1:value><ns1:shrsOrPrnAmt><ns1:sshPrnamt>5000</ns1:sshPrnamt><ns1:sshPrnamtType>SH</ns1:sshPrnamtType></ns1:shrsOrPrnAmt>
          </ns1:infoTable>
          <ns1:infoTable>
            <ns1:nameOfIssuer>APPLE INC</ns1:nameOfIssuer><ns1:titleOfClass>COM</ns1:titleOfClass><ns1:cusip>037833100</ns1:cusip>
            <ns1:value>500000</ns1:value><ns1:shrsOrPrnAmt><ns1:sshPrnamt>2500</ns1:sshPrnamt><ns1:sshPrnamtType>SH</ns1:sshPrnamtType></ns1:shrsOrPrnAmt>
          </ns1:infoTable>
          <ns1:infoTable>
            <ns1:nameOfIssuer>COCA COLA CO</ns1:nameOfIssuer><ns1:titleOfClass>COM</ns1:titleOfClass><ns1:cusip>191216100</ns1:cusip>
            <ns1:value>200000</ns1:value><ns1:shrsOrPrnAmt><ns1:sshPrnamt>3000</ns1:sshPrnamt><ns1:sshPrnamtType>SH</ns1:sshPrnamtType></ns1:shrsOrPrnAmt>
            <ns1:putCall>Put</ns1:putCall>
          </ns1:infoTable>
        </ns1:informationTable>
        """
        let rows = Funds13F.parseInformationTable(Data(xml.utf8), valuesInThousands: false)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].issuer, "APPLE INC")
        XCTAssertEqual(rows[0].value, 1_500_000)
        XCTAssertEqual(rows[0].shares, 7_500)
        XCTAssertEqual(rows[1].putCall, "Put")
        let thousands = Funds13F.parseInformationTable(Data(xml.utf8), valuesInThousands: true)
        XCTAssertEqual(thousands[0].value, 1_500_000_000)
    }

    func testTickerMatchingAndChanges() {
        let listing = [ListedCompany(cik: 1, name: "Apple Inc.", ticker: "AAPL", exchange: "Nasdaq"),
                       ListedCompany(cik: 2, name: "COCA COLA CO", ticker: "KO", exchange: "NYSE")]
        func h(_ cusip: String, _ issuer: String, _ shares: Double) -> FundHolding {
            FundHolding(cusip: cusip, issuer: issuer, titleOfClass: "COM", value: shares * 10, shares: shares, putCall: nil, ticker: nil)
        }
        let mapped = Funds13F.assignTickers([h("1", "APPLE INC", 100), h("2", "Coca-Cola Co", 50)], listing: listing)
        XCTAssertEqual(mapped.map(\.ticker), ["AAPL", "KO"])
        let prev = FundReport(cik: 1, fundName: "F", accession: "a", filedAt: Date(), period: nil, holdings: [h("1", "A", 100), h("3", "C", 10)])
        let latest = FundReport(cik: 1, fundName: "F", accession: "b", filedAt: Date(), period: nil, holdings: [h("1", "A", 150), h("2", "B", 50)])
        let c = Funds13F.changes(latest: latest, previous: prev)
        XCTAssertEqual(c.first { $0.holding.cusip == "1" }?.kind, .added)
        XCTAssertEqual(c.first { $0.holding.cusip == "2" }?.kind, .new)
        XCTAssertEqual(c.first { $0.holding.cusip == "3" }?.kind, .exited)
        XCTAssertEqual(c.filter { $0.kind != .exited }.reduce(0) { $0 + $1.weight }, 100, accuracy: 1e-9)
        XCTAssertTrue(Funds13F.valuesInThousands(filedAt: DateFormats.ymd.date(from: "2022-11-14")!))
        XCTAssertFalse(Funds13F.valuesInThousands(filedAt: DateFormats.ymd.date(from: "2024-02-14")!))
    }

    func testInformationTablePicker() {
        let index: [String: Any] = ["directory": ["item": [["name": "primary_doc.xml", "size": "5000"], ["name": "46994.xml", "size": "90000"],
                                                         ["name": "0001.txt", "size": "100"]]]]
        XCTAssertEqual(EdgarProvider.informationTableName(fromIndex: index), "46994.xml")
    }
}

final class PortfolioTests: XCTestCase {
    func bars(_ closes: [Double]) -> [PriceBar] {
        closes.enumerated().map { i, c in PriceBar(date: Date(timeIntervalSince1970: Double(i) * 86_400), open: c, high: c, low: c, close: c, volume: 0) }
    }

    func testWeightsRiskAndCorrelation() throws {
        let p = PaperPortfolio(positions: [PaperPosition(ticker: "AAA", shares: 10, cost: 50), PaperPosition(ticker: "BBB", shares: 20)], cash: 1_000)
        var a: [Double] = [100], b: [Double] = [50]
        for i in 1..<60 {
            let r = (i % 2 == 0 ? 0.01 : -0.008)
            a.append(a.last! * (1 + r))
            b.append(b.last! * (1 + 2 * r))                  // perfectly correlated, twice as volatile
        }
        let analytics = PortfolioAnalyzer.analyze(p, prices: ["AAA": 100, "BBB": 50], universe: [],
                                                  metrics: ["AAA": ["peTTM": 20, "beta": 1.0], "BBB": ["peTTM": 10, "beta": 2.0]],
                                                  names: [:], sectors: ["AAA": "Tech", "BBB": "Energy"],
                                                  history: ["AAA": bars(a), "BBB": bars(b)])
        XCTAssertEqual(analytics.totalValue, 3_000, accuracy: 1e-9)
        XCTAssertEqual(analytics.holdings.first { $0.ticker == "AAA" }?.weight ?? 0, 100 / 3, accuracy: 1e-9)
        XCTAssertEqual(analytics.holdings.first { $0.ticker == "AAA" }?.pnlPercent ?? 0, 100, accuracy: 1e-9)
        XCTAssertEqual(analytics.sectors.first { $0.label == "Cash" }?.weight ?? 0, 100 / 3, accuracy: 1e-9)
        XCTAssertEqual(analytics.weightedBeta ?? 0, 1.5, accuracy: 1e-9)
        XCTAssertEqual(analytics.weightedPE ?? 0, 1 / ((1.0 / 20 + 1.0 / 10) / 2), accuracy: 1e-9)   // harmonic
        XCTAssertEqual(analytics.correlations.first?.correlation ?? 0, 1, accuracy: 1e-6)
        XCTAssertEqual(analytics.effectiveHoldings, 2, accuracy: 1e-9)
        XCTAssertNotNil(analytics.annualVolatility)
        XCTAssertLessThanOrEqual(analytics.maxDrawdown ?? 1, 0)

        let result = WatchlistScenarioResult(scenarioSummary: "", rows: [
            .init(ticker: "AAA", exposure: "hurt", bearReturnPercent: -30, baseReturnPercent: -15, bullReturnPercent: 0, confidence: "medium", keyDriver: "", rationale: ""),
            .init(ticker: "BBB", exposure: "beneficiary", bearReturnPercent: -10, baseReturnPercent: 15, bullReturnPercent: 30, confidence: "medium", keyDriver: "", rationale: ""),
        ], portfolioObservations: [])
        let impact = PortfolioAnalyzer.scenarioImpact(result, analytics: analytics)
        XCTAssertEqual(impact.base, 0, accuracy: 1e-9)                 // cash dilutes; AAA and BBB equal weight
        XCTAssertEqual(impact.covered, 200 / 3, accuracy: 1e-9)
    }
}

final class BacktestTests: XCTestCase {
    func testPointInTimeValues() {
        var c = AnnualFinancials(fiscalYear: 2024)
        c.revenue = 1_000; c.netIncome = 100; c.epsDiluted = 2; c.sharesOutstanding = 50; c.equity = 500
        c.operatingCashFlow = 150; c.capex = 50; c.grossProfit = 400
        var p = AnnualFinancials(fiscalYear: 2023)
        p.revenue = 800; p.epsDiluted = 1.6; p.sharesOutstanding = 52
        let v = BacktestEngine.pointInTimeValues(current: c, prior: p, price: 40)
        XCTAssertEqual(v["peTTM"] ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(v["marketCap"] ?? 0, 2_000 / 1e6, accuracy: 1e-12)
        XCTAssertEqual(v["priceToSales"] ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(v["revenueGrowthYoY"] ?? 0, 25, accuracy: 1e-9)
        XCTAssertEqual(v["epsGrowthYoY"] ?? 0, 25, accuracy: 1e-9)
        XCTAssertEqual(v["roe"] ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(v["fcfYield"] ?? 0, 5, accuracy: 1e-9)
        XCTAssertEqual(v["grossMargin"] ?? 0, 40, accuracy: 1e-9)
    }

    func testEngineUsesOnlyPublishedDataAndScoresPicks() {
        let cal = Calendar(identifier: .gregorian)
        func f(_ year: Int, eps: Double) -> AnnualFinancials {
            var a = AnnualFinancials(fiscalYear: year)
            a.epsDiluted = eps; a.sharesOutstanding = 10; a.revenue = 100
            return a
        }
        // CHEAP has P/E 5 on FY2022 data, DEAR has P/E 50; CHEAP then rises 20%, DEAR falls 10%.
        let frames: [Int: [Int: AnnualFinancials]] = [2021: [1: f(2021, eps: 1), 2: f(2021, eps: 1)],
                                                      2022: [1: f(2022, eps: 2), 2: f(2022, eps: 0.2)]]
        let start = cal.date(from: DateComponents(year: 2023, month: 4, day: 14))!
        func bars(_ p0: Double, _ p1: Double) -> [PriceBar] {
            [PriceBar(date: start, open: p0, high: p0, low: p0, close: p0, volume: 0),
             PriceBar(date: start.addingTimeInterval(400 * 86_400), open: p1, high: p1, low: p1, close: p1, volume: 0)]
        }
        let realProfile = ThesisProfile(name: "Cheap", criteria: [Criterion(parameter: .peTTM, lower: 0, upper: 15, weight: 5),
                                                                  Criterion(parameter: .return52W, lower: 0, upper: 100, weight: 1)])
        let r = BacktestEngine.run(profile: realProfile, companies: [("CHEAP", 1, "X"), ("DEAR", 2, "X")], frames: frames,
                                   prices: ["CHEAP": bars(10, 12), "DEAR": bars(10, 9)], fiscalYears: [2022], topN: 1,
                                   now: start.addingTimeInterval(405 * 86_400))
        XCTAssertEqual(r.periods.count, 1)
        XCTAssertEqual(r.periods[0].picks, ["CHEAP"])
        XCTAssertEqual(r.periods[0].pickReturn, 20, accuracy: 1e-9)
        XCTAssertEqual(r.periods[0].benchmarkReturn, 5, accuracy: 1e-9)
        XCTAssertEqual(r.droppedCriteria, [.return52W])
        XCTAssertEqual(r.hitRate, 100)
    }
}

final class ResultsTrackerTests: XCTestCase {
    func testDerivedQ4AndComparisons() throws {
        let spec = try XCTUnwrap(LineItemCatalog.items.first { $0.key == "revenue" })
        func pt(_ start: String?, _ end: String, _ v: Double) -> FactPoint {
            FactPoint(start: start, end: end, value: v, form: nil, filed: nil, accession: nil)
        }
        let qHistory = [pt("2025-01-01", "2025-03-31", 100), pt("2025-04-01", "2025-06-30", 110), pt("2025-07-01", "2025-09-30", 120),
                        pt("2026-01-01", "2026-03-31", 115)]
        let quarterly = FilingNumbers(periodEnd: "2026-03-31", periodLabel: "3 months",
                                      items: [FilingLineItem(spec: spec, current: qHistory.last!, prior: qHistory[0], history: qHistory)])
        let aHistory = [pt("2025-01-01", "2025-12-31", 460)]
        let annual = FilingNumbers(periodEnd: "2025-12-31", periodLabel: "12 months",
                                   items: [FilingLineItem(spec: spec, current: aHistory[0], prior: nil, history: aHistory)])
        let rows = ResultsTracker.quarters(quarterly: quarterly, annual: annual)
        XCTAssertEqual(rows.map(\.periodEnd), ["2026-03-31", "2025-12-31", "2025-09-30", "2025-06-30", "2025-03-31"])
        let q4 = try XCTUnwrap(rows.first { $0.periodEnd == "2025-12-31" })
        XCTAssertEqual(q4.revenue, 130)
        XCTAssertTrue(q4.derived)
        XCTAssertEqual(q4.label, "Q4 2025")
        let latest = try XCTUnwrap(ResultsTracker.comparisons(rows).first)
        XCTAssertEqual(latest.revenueYoY ?? 0, 15, accuracy: 1e-9)
        XCTAssertEqual(latest.revenueQoQ ?? 0, (115.0 / 130 - 1) * 100, accuracy: 1e-9)
        XCTAssertTrue(ResultsTracker.prompt(company: "X", comparisons: [latest], mdna: "Demand rose").contains("Demand rose"))
    }
}

final class MarketOverviewTests: XCTestCase {
    func testHeatmapBreadthAndMovers() {
        var u: [UniverseEntry] = []
        for i in 0..<12 {
            u.append(UniverseEntry(ticker: "T\(i)", name: "Co\(i)", sector: i < 6 ? "Tech" : "Banks",
                                   values: ["marketCap": i % 2 == 0 ? 300_000 : 5_000, "return13W": Double(i) - 5,
                                            "pctFrom52WeekHigh": Double(i * 4), "peTTM": 10 + Double(i)]))
        }
        let cells = MarketOverview.heatmap(u, metric: .return13W)
        XCTAssertEqual(cells.count, 4)                                  // 2 sectors × 2 buckets, 3 companies each
        let techMega = cells.first { $0.sector == "Tech" && $0.bucket == .mega }
        XCTAssertEqual(techMega?.median, -3)                             // returns -5, -3, -1
        let b = MarketOverview.breadth(u)
        XCTAssertEqual(b.positive13W ?? 0, 50, accuracy: 1e-9)
        XCTAssertEqual(b.nearHigh ?? 0, 2.0 / 12 * 100, accuracy: 1e-9) // 0 and 4
        XCTAssertEqual(b.deepDrawdown ?? 0, 4.0 / 12 * 100, accuracy: 1e-9) // 32, 36, 40, 44
        let m = MarketOverview.movers(u, metric: .return13W, count: 2)
        XCTAssertEqual(m.leaders.map(\.ticker), ["T11", "T10"])
        XCTAssertEqual(m.laggards.map(\.ticker), ["T0", "T1"])
        XCTAssertEqual(SizeBucket.of(marketCapMillions: 1_500), .small)
    }
}

final class ArchiveTests: XCTestCase {
    func testRoundTripAndMerge() throws {
        let profile = ThesisProfile(name: "Value")
        let archive = ResearchArchive(profiles: [profile], notes: ["AAA": "Watch margins"], watchlist: ["AAA", "BBB"],
                                      portfolio: PaperPortfolio(positions: [PaperPosition(ticker: "AAA", shares: 5)]))
        let decoded = try ResearchArchive.decode(archive.encoded())
        var profiles: [ThesisProfile] = [profile], hyps: [SavedHypothesis] = [], notes = ["AAA": "Old note"], watch = ["BBB"]
        var portfolio = PaperPortfolio(), rules: [AlertRule] = []
        let s = decoded.merge(profiles: &profiles, hypotheses: &hyps, notes: &notes, watchlist: &watch, portfolio: &portfolio, alertRules: &rules)
        XCTAssertEqual(s.profiles, 0)                                  // same id already present
        XCTAssertEqual(watch, ["BBB", "AAA"])
        XCTAssertTrue(notes["AAA"]!.contains("Old note") && notes["AAA"]!.contains("Watch margins"))
        XCTAssertTrue(s.portfolioReplaced)
        XCTAssertEqual(portfolio.positions.first?.ticker, "AAA")
        // A single exported profile is accepted too.
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let single = try ResearchArchive.decode(e.encode(ThesisProfile(name: "Solo")))
        XCTAssertEqual(single.profiles?.first?.name, "Solo")
        XCTAssertThrowsError(try ResearchArchive.decode(Data("{\"hello\": 1}".utf8)))
    }

    func testCSVEscaping() {
        let csv = CSV.make(header: ["A", "B"], rows: [["x,y", "say \"hi\""]])
        XCTAssertEqual(csv, "A,B\r\n\"x,y\",\"say \"\"hi\"\"\"\r\n")
    }
}

final class GlobalCoverageTests: XCTestCase {
    func testStooqSymbols() {
        XCTAssertEqual(StooqProvider.stooqSymbol("AAPL"), "aapl.us")
        XCTAssertEqual(StooqProvider.stooqSymbol("BRK.B"), "brk-b.us")
        XCTAssertEqual(StooqProvider.stooqSymbol("VOD.L"), "vod.uk")
        XCTAssertEqual(StooqProvider.stooqSymbol("CDR.WA"), "cdr.pl")
        XCTAssertEqual(StooqProvider.stooqSymbol("7203.T"), "7203.jp")
    }

    func testIFRSFallbackKeepsCurrencyAndSkipsAltman() {
        func entry(_ end: String, _ val: Double, start: String? = nil) -> [String: Any] {
            var d: [String: Any] = ["end": end, "val": val, "form": "20-F", "filed": "2025-03-01"]
            if let start { d["start"] = start }
            return d
        }
        let obj: [String: Any] = ["facts": ["ifrs-full": [
            "Revenue": ["units": ["EUR": [entry("2024-12-31", 1_000, start: "2024-01-01")]]],
            "ProfitLoss": ["units": ["EUR": [entry("2024-12-31", 100, start: "2024-01-01")]]],
            "Assets": ["units": ["EUR": [entry("2024-12-31", 2_000)]]],
            "Equity": ["units": ["EUR": [entry("2024-12-31", 800)]]],
        ]]]
        let years = XBRLFacts.annualFinancials(from: obj)
        XCTAssertEqual(years.count, 1)
        XCTAssertEqual(years[0].revenue, 1_000)
        XCTAssertEqual(years[0].netIncome, 100)
        XCTAssertEqual(years[0].equity, 800)
        XCTAssertEqual(years[0].currency, "EUR")
        XCTAssertNil(FundamentalsCalculator.derivedValues(years, marketCapUSD: 5_000)["altmanZ"])
    }
}

final class AccountingQualityTests: XCTestCase {
    func year(_ y: Int, rev: Double, rec: Double, ni: Double, cfo: Double) -> AnnualFinancials {
        var f = AnnualFinancials(fiscalYear: y)
        f.revenue = rev; f.grossProfit = rev * 0.4; f.receivables = rec; f.netIncome = ni; f.operatingCashFlow = cfo
        f.totalAssets = 1_000; f.currentAssets = 400; f.ppeNet = 300; f.currentLiabilities = 200; f.longTermDebt = 200
        f.sga = rev * 0.2; f.depreciation = 30; f.inventory = rev * 0.1; f.costOfRevenue = rev * 0.6
        return f
    }

    func testNeutralCompanyScoresLowAndAggressiveOneIsFlagged() throws {
        let steady = [year(2023, rev: 1_000, rec: 100, ni: 100, cfo: 120), year(2024, rev: 1_050, rec: 105, ni: 105, cfo: 125)]
        let s = try XCTUnwrap(AccountingQuality.analyze(steady))
        XCTAssertLessThan(s.beneish?.m ?? 0, -2.22)
        XCTAssertEqual(s.flagCount, 0)
        // Receivables double, profits far above cash flow.
        let aggressive = [year(2023, rev: 1_000, rec: 100, ni: 100, cfo: 120), year(2024, rev: 1_300, rec: 320, ni: 200, cfo: 40)]
        let a = try XCTUnwrap(AccountingQuality.analyze(aggressive))
        XCTAssertGreaterThan(a.beneish?.m ?? -9, -1.78)
        XCTAssertTrue(a.flags.contains { $0.name == "Receivables vs sales growth" && $0.status == .flag })
        XCTAssertTrue(a.flags.contains { $0.name == "Accruals ratio" && $0.status == .flag })
        XCTAssertTrue(a.trends.contains { $0.series.hasPrefix("DSO") && $0.year == 2024 })
    }
}

final class CapitalAllocationTests: XCTestCase {
    func testROICUsesAndBuybackTiming() throws {
        let cal = Calendar(identifier: .gregorian)
        var years: [AnnualFinancials] = []
        for (i, y) in [2022, 2023, 2024].enumerated() {
            var f = AnnualFinancials(fiscalYear: y)
            f.operatingIncome = 100 + Double(i) * 20
            f.pretaxIncome = 100; f.incomeTax = 20                // 20% tax
            f.equity = 400; f.longTermDebt = 200; f.cash = 100     // IC 500
            f.operatingCashFlow = 120; f.capex = 30; f.dividendsPaid = 20
            f.buybacks = i == 0 ? 60 : 0                           // all buybacks in the cheap year
            f.sharesOutstanding = 100 - Double(i) * 2
            f.epsDiluted = 1
            f.stockBasedComp = 10
            years.append(f)
        }
        // Price 10 in 2022 (P/E 10), 20 in 2023 and 2024 (P/E 20).
        var bars: [PriceBar] = []
        for y in [2022, 2023, 2024] {
            let d = cal.date(from: DateComponents(year: y, month: 6, day: 1))!
            let p = y == 2022 ? 10.0 : 20.0
            bars.append(PriceBar(date: d, open: p, high: p, low: p, close: p, volume: 0))
        }
        let r = try XCTUnwrap(CapitalAllocationAnalyzer.analyze(financials: years, bars: bars))
        XCTAssertEqual(r.years[0].roic ?? 0, 100 * 0.8 / 500 * 100, accuracy: 1e-9)   // 16%
        XCTAssertEqual(r.buybackWeightedPE ?? 0, 10, accuracy: 1e-9)
        XCTAssertEqual(r.medianPE ?? 0, 20, accuracy: 1e-9)
        XCTAssertTrue(r.verdicts.contains { $0.contains("cheaper years") })
        XCTAssertEqual(r.netShareChange ?? 0, -4, accuracy: 1e-9)
        XCTAssertEqual(r.uses.first { $0.label == "Buybacks" }?.share ?? 0, 60.0 / 360 * 100, accuracy: 1e-9)
        XCTAssertEqual(r.sbcOffsetByBuybacks ?? 0, 200, accuracy: 1e-9)
    }
}

final class EarningsReactionTests: XCTestCase {
    func testTwoDayMoveNetOfMarket() throws {
        let cal = Calendar(identifier: .gregorian)
        let start = cal.date(from: DateComponents(year: 2026, month: 1, day: 5))!   // Monday
        func series(_ closes: [Double]) -> [PriceBar] {
            closes.enumerated().map { i, c in PriceBar(date: start.addingTimeInterval(Double(i) * 86_400), open: c, high: c, low: c, close: c, volume: 0) }
        }
        let stock = series([100, 100, 100, 110, 112, 112, 115, 115, 115, 115])
        let spy = series([400, 400, 400, 404, 404, 404, 404, 404, 404, 404])
        // Results filed on day 2 → base = day 1 close (100), +2 bars = day 3 (110): +10%; market +1% → excess 9%.
        let filed = start.addingTimeInterval(2 * 86_400 + 3_600)
        let s = try XCTUnwrap(EarningsReactions.compute(eventDates: [filed], bars: stock, benchmark: spy))
        XCTAssertEqual(s.reactions.count, 1)
        XCTAssertEqual(s.reactions[0].twoDay, 10, accuracy: 1e-9)
        XCTAssertEqual(s.reactions[0].excess ?? 0, 9, accuracy: 1e-9)
        XCTAssertEqual(s.reactions[0].fiveDay ?? 0, 15, accuracy: 1e-9)
        XCTAssertEqual(s.positiveShare, 100)
        let filings = [Filing(accessionNumber: "1", form: "8-K", filedAt: filed, reportDate: nil, description: nil, items: "2.02,9.01", documentURL: nil, indexURL: nil),
                       Filing(accessionNumber: "2", form: "8-K", filedAt: filed, reportDate: nil, description: nil, items: "5.02", documentURL: nil, indexURL: nil)]
        XCTAssertEqual(EarningsReactions.resultFilingDates(filings).count, 1)
    }
}

final class AutoCheckInTests: XCTestCase {
    func testDueSelection() {
        let now = Date()
        let old = JournalAndReportTests.makeSample(created: now.addingTimeInterval(-40 * 86_400))
        var recent = JournalAndReportTests.makeSample(created: now.addingTimeInterval(-40 * 86_400))
        recent.id = UUID()
        recent.checkIns = [CheckIn(date: now.addingTimeInterval(-5 * 86_400), price: 100,
                                   review: CheckInReview(status: "on track", summary: "", whatChanged: [], signpostsSeen: [], invalidationSignalsSeen: [],
                                                         updatedBaseTarget: 120, updatedProbabilities: .init(bear: 25, base: 50, bull: 25), watchNext: []))]
        var expired = JournalAndReportTests.makeSample(created: now.addingTimeInterval(-500 * 86_400))
        expired.id = UUID()
        let due = CheckInEngine.due([old, recent, expired], everyDays: 30, now: now)
        XCTAssertEqual(due.map(\.id), [old.id])
    }
}

final class CustomMetricTests: XCTestCase {
    func testFormulaParsingAndEvaluation() throws {
        let f = try Formula.validate("(fcfYield - dividendYield) * 2 + max(roe, 10) / 2 ^ 1")
        XCTAssertEqual(f.variables, ["fcfYield", "dividendYield", "roe"])
        XCTAssertEqual(f.evaluate(["fcfYield": 8, "dividendYield": 3, "roe": 4]) ?? 0, 15, accuracy: 1e-9)   // 10 + 10/2
        XCTAssertNil(f.evaluate(["fcfYield": 8]))                                                          // missing variable
        XCTAssertNil(try Formula.parse("peTTM / 0").evaluate(["peTTM": 5]))
        XCTAssertEqual(try Formula.parse("-2 ^ 2").evaluate([:]), -4)                                        // unary minus binds looser than ^
        XCTAssertThrowsError(try Formula.validate("notAMetric + 1"))
        XCTAssertThrowsError(try Formula.parse("(peTTM + 1"))
        XCTAssertThrowsError(try Formula.parse("foo(1)"))
    }

    func testCustomCriteriaAffectScreening() {
        let metric = CustomMetric(name: "Cash return", formula: "fcfYield + dividendYield", unit: .percent, lowerBound: 0, upperBound: 20, higherIsBetter: true)
        let universe = [UniverseEntry(ticker: "HIGH", name: "High", values: ["fcfYield": 8, "dividendYield": 4]),
                        UniverseEntry(ticker: "LOW", name: "Low", values: ["fcfYield": 1, "dividendYield": 0]),
                        UniverseEntry(ticker: "NONE", name: "None", values: [:])]
        var profile = ThesisProfile(name: "Cash")
        profile.customCriteria = [CustomCriterion(metricID: metric.id, lower: 10, upper: 20, weight: 5, mustHave: false)]
        let r = Screener.run(profile, universe: universe, customMetrics: [metric])
        XCTAssertEqual(r.first?.entry.ticker, "HIGH")
        XCTAssertEqual(r.first?.fitScore ?? 0, 100, accuracy: 1e-9)
        profile.customCriteria[0].mustHave = true
        XCTAssertEqual(Screener.run(profile, universe: universe, customMetrics: [metric]).map(\.entry.ticker), ["HIGH"])
        // Older saved profiles (no customCriteria key) still decode.
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        var obj = try! JSONSerialization.jsonObject(with: e.encode(ThesisProfile(name: "Old"))) as! [String: Any]
        obj.removeValue(forKey: "customCriteria")
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try d.decode(ThesisProfile.self, from: JSONSerialization.data(withJSONObject: obj)).customCriteria, [])
    }
}

final class SegmentTests: XCTestCase {
    func testInstanceParsingBySegmentAndGeography() throws {
        let xml = """
        <?xml version="1.0"?>
        <xbrli:xbrl xmlns:xbrli="http://www.xbrl.org/2003/instance" xmlns:us-gaap="http://fasb.org/us-gaap/2024" xmlns:xbrldi="http://xbrl.org/2006/xbrldi">
          <xbrli:context id="FY24"><xbrli:entity><xbrli:identifier scheme="x">1</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-01-01</xbrli:startDate><xbrli:endDate>2024-12-31</xbrli:endDate></xbrli:period></xbrli:context>
          <xbrli:context id="FY24_A"><xbrli:entity><xbrli:identifier scheme="x">1</xbrli:identifier>
            <xbrli:segment><xbrldi:explicitMember dimension="us-gaap:StatementBusinessSegmentsAxis">abc:CloudSegmentMember</xbrldi:explicitMember></xbrli:segment></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-01-01</xbrli:startDate><xbrli:endDate>2024-12-31</xbrli:endDate></xbrli:period></xbrli:context>
          <xbrli:context id="FY24_B"><xbrli:entity><xbrli:identifier scheme="x">1</xbrli:identifier>
            <xbrli:segment><xbrldi:explicitMember dimension="us-gaap:StatementBusinessSegmentsAxis">abc:DevicesSegmentMember</xbrldi:explicitMember></xbrli:segment></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-01-01</xbrli:startDate><xbrli:endDate>2024-12-31</xbrli:endDate></xbrli:period></xbrli:context>
          <xbrli:context id="FY23_A"><xbrli:entity><xbrli:identifier scheme="x">1</xbrli:identifier>
            <xbrli:segment><xbrldi:explicitMember dimension="us-gaap:StatementBusinessSegmentsAxis">abc:CloudSegmentMember</xbrldi:explicitMember></xbrli:segment></xbrli:entity>
            <xbrli:period><xbrli:startDate>2023-01-01</xbrli:startDate><xbrli:endDate>2023-12-31</xbrli:endDate></xbrli:period></xbrli:context>
          <us-gaap:Revenues contextRef="FY24" unitRef="usd" decimals="-6">1000</us-gaap:Revenues>
          <us-gaap:Revenues contextRef="FY24_A" unitRef="usd" decimals="-6">600</us-gaap:Revenues>
          <us-gaap:Revenues contextRef="FY24_B" unitRef="usd" decimals="-6">400</us-gaap:Revenues>
          <us-gaap:Revenues contextRef="FY23_A" unitRef="usd" decimals="-6">500</us-gaap:Revenues>
          <us-gaap:OperatingIncomeLoss contextRef="FY24_A" unitRef="usd" decimals="-6">150</us-gaap:OperatingIncomeLoss>
        </xbrli:xbrl>
        """
        let b = XBRLInstance.segments(from: Data(xml.utf8), annual: true)
        XCTAssertEqual(b.count, 1)
        let seg = try XCTUnwrap(b.first)
        XCTAssertEqual(seg.title, "Business segments")
        XCTAssertEqual(seg.rows.map(\.label), ["Cloud", "Devices"])
        XCTAssertEqual(seg.rows[0].growth ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(seg.rows[0].operatingIncome, 150)
        XCTAssertEqual(seg.share(seg.rows[1]), 40, accuracy: 1e-9)
    }

    func testPrettifyAndInstancePicker() {
        XCTAssertEqual(XBRLInstance.prettify("aapl:GreaterChinaSegmentMember"), "Greater China")
        XCTAssertEqual(XBRLInstance.prettify("us-gaap:NonUsMember"), "Non Us")
        let index: [String: Any] = ["directory": ["item": [["name": "abc-20241231.htm"], ["name": "abc-20241231_htm.xml"], ["name": "abc-20241231_lab.xml"]]]]
        XCTAssertEqual(XBRLInstance.instanceName(fromIndex: index), "abc-20241231_htm.xml")
    }
}

final class GlobalUniverseTests: XCTestCase {
    func testExtraListingsAreAppendedWithoutDuplicates() async throws {
        let demo = DemoProvider()
        let store = JSONStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("aa-test-\(UUID().uuidString)"))
        let sync = await UniverseSync(market: demo, listing: demo, store: store)
        let us = try await demo.listedCompanies()
        let extra = [ListedCompany(cik: 0, name: us[0].name, ticker: us[0].ticker, exchange: "L"),   // duplicate of a US ticker
                     ListedCompany(cik: 0, name: "Ghost", ticker: "NOPE.L", exchange: "L")]          // unknown to the demo provider
        let result = try await sync.run(size: 3, existing: [], extra: extra) { _, _ in }
        XCTAssertEqual(result.count, 3)                    // NOPE.L fails (counted), the duplicate is skipped
        XCTAssertEqual(GlobalExchanges.all.first { $0.code == "WA" }?.name, "Warsaw")
    }
}

final class KillCriteriaTests: XCTestCase {
    func testEvaluateHoldingBrokenAndNoData() {
        let criteria = [
            KillCriterion(metric: "grossMargin", comparison: .below, threshold: 40),
            KillCriterion(metric: KillCriterion.priceKey, comparison: .above, threshold: 150),
            KillCriterion(metric: "altmanZ", comparison: .below, threshold: 1.8),
        ]
        let values = KillCriteria.values(metrics: ["grossMargin": 38.5], price: 120)
        let s = KillCriteria.evaluate(criteria, values: values)
        XCTAssertEqual(s.map(\.state), [.broken, .holding, .noData])
        XCTAssertEqual(s[0].value, 38.5)
        XCTAssertEqual(s[1].value, 120)
        XCTAssertNil(s[2].value)
    }

    func testSummaryUsesParameterNameAndUnit() {
        let c = KillCriterion(metric: "grossMargin", comparison: .below, threshold: 40)
        XCTAssertEqual(c.summary, "\(ParameterID.grossMargin.definition.name) falls below 40.0%")
        XCTAssertEqual(KillCriterion(metric: KillCriterion.priceKey, comparison: .above, threshold: 12.5).summary, "Price rises above 12.50")
    }

    func testMetricChoicesExcludePremiumParameters() {
        let choices = KillCriteria.metricChoices
        XCTAssertEqual(choices.first, KillCriterion.priceKey)
        XCTAssertFalse(choices.contains(ParameterID.projectedEPSGrowthNextFY.rawValue))
        XCTAssertTrue(choices.contains(ParameterID.grossMargin.rawValue))
    }

    func testOlderJournalsDecodeWithoutKillCriteria() throws {
        var h = JournalAndReportTests.makeSample(created: Date(timeIntervalSince1970: 1_700_000_000))
        h.killCriteria = [KillCriterion(metric: "grossMargin", comparison: .below, threshold: 40, note: "Pricing power gone")]
        let data = try JSONEncoder().encode(h)
        XCTAssertEqual(try JSONDecoder().decode(SavedHypothesis.self, from: data).killCriteria, h.killCriteria)

        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj["killCriteria"] = nil
        let old = try JSONSerialization.data(withJSONObject: obj)
        XCTAssertEqual(try JSONDecoder().decode(SavedHypothesis.self, from: old).killCriteria, [])
    }

    func testAlertFiresOnceWhileBrokenAndRearmsAfterRecovery() {
        var h = JournalAndReportTests.makeSample(created: Date())
        h.killCriteria = [KillCriterion(metric: "grossMargin", comparison: .below, threshold: 40)]
        var state = AlertState()
        func run(_ margin: Double?) -> [AlertEvent] {
            var snap = MonitorSnapshot(quotes: ["ABC": Quote(price: 100)], hypotheses: [h])
            if let margin { snap.metrics["ABC"] = ["grossMargin": margin] }
            let r = AlertEngine.evaluate(rules: [], snapshot: snap, state: state)
            state = r.state
            return r.events
        }
        XCTAssertEqual(run(45).count, 0)          // holding
        let broken = run(38)
        XCTAssertEqual(broken.count, 1)           // breaks → one alert, even without any alert rules
        XCTAssertEqual(broken.first?.ticker, "ABC")
        XCTAssertTrue(broken.first?.body.contains("now 38.0%") ?? false)
        XCTAssertEqual(run(37).count, 0)          // still broken → no repeat
        XCTAssertEqual(run(nil).count, 0)         // no data → no change
        XCTAssertEqual(run(37).count, 0)          // still remembered as sent
        XCTAssertEqual(run(42).count, 0)          // recovers → re-armed
        XCTAssertEqual(run(39).count, 1)          // breaks again → alerts again
    }

    func testKillCriteriaTickersAndCheckInPrompt() {
        var h = JournalAndReportTests.makeSample(created: Date())
        XCTAssertTrue(AlertEngine.killCriteriaTickers([h]).isEmpty)
        h.killCriteria = [KillCriterion(metric: KillCriterion.priceKey, comparison: .below, threshold: 90, note: "Market disagrees")]
        XCTAssertEqual(AlertEngine.killCriteriaTickers([h]), ["ABC"])
        let today = CompanyContext(profile: h.context.profile, price: 85, metrics: [:], financials: [], headlines: [], analyst: nil)
        let prompt = CheckInEngine.prompt(hypothesis: h, today: today, progress: nil)
        XCTAssertTrue(prompt.contains("Price falls below 90.00: now 85.00 → BROKEN (Market disagrees)"))
        XCTAssertTrue(Report.hypothesis(h, currentPrice: 85).contains("## Kill criteria"))
    }
}

final class FactorExposureTests: XCTestCase {
    /// 100 companies where company i has market cap i, P/B i, 52-week return i.
    func universe() -> [UniverseEntry] {
        (1...100).map { i in
            UniverseEntry(ticker: "T\(i)", name: "T\(i)", sector: i.isMultiple(of: 2) ? "Tech" : "Energy",
                          values: ["marketCap": Double(i), "priceToBook": Double(i), "return52W": Double(i)])
        }
    }

    func testScoresRankAcrossWholeUniverseAndInvertLowerIsBetter() throws {
        let m = FactorModel(universe: universe())
        XCTAssertTrue(m.isMeaningful)
        let big = m.scores(values: ["marketCap": 100, "priceToBook": 100, "return52W": 100])
        // Midpoint percentile of the top value of 100: 99.5. Sector is ignored (Tech/Energy mixed).
        XCTAssertEqual(try XCTUnwrap(big[.size]), 99.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(big[.momentum]), 99.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(big[.value]), 0.5, accuracy: 1e-9)       // highest P/B = most expensive
        XCTAssertNil(big[.quality])                                             // no ingredients → no score
    }

    func testComponentsAreAveraged() throws {
        let m = FactorModel(universe: universe())
        // Momentum averages return52W (rank 99.5) and return26W (absent from the universe → skipped).
        let s = m.scores(values: ["return52W": 100, "return26W": 5])
        XCTAssertEqual(try XCTUnwrap(s[.momentum]), 99.5, accuracy: 1e-9)
    }

    func testExposuresAreWeightedAndReportCoverage() throws {
        let m = FactorModel(universe: universe())
        let e = m.exposures([
            FactorHolding(ticker: "BIG", weight: 75, values: ["marketCap": 100]),
            FactorHolding(ticker: "SMALL", weight: 25, values: ["marketCap": 1, "return52W": 1]),
        ])
        let size = try XCTUnwrap(e.first { $0.factor == .size })
        XCTAssertEqual(size.score, 0.75 * 99.5 + 0.25 * 0.5, accuracy: 1e-9)
        XCTAssertEqual(size.coverage, 100, accuracy: 1e-9)
        XCTAssertEqual(size.tilt, size.score - 50, accuracy: 1e-9)
        let momentum = try XCTUnwrap(e.first { $0.factor == .momentum })
        XCTAssertEqual(momentum.score, 0.5, accuracy: 1e-9)                     // only SMALL has data
        XCTAssertEqual(momentum.coverage, 25, accuracy: 1e-9)
        XCTAssertNil(e.first { $0.factor == .quality })
    }

    func testSmallUniverseIsNotMeaningfulAndEmptyGroupHasNoExposure() {
        XCTAssertFalse(FactorModel(universe: Array(universe().prefix(10))).isMeaningful)
        XCTAssertTrue(FactorModel(universe: universe()).exposures([]).isEmpty)
    }

    func testDemoUniverseCoversEveryFactor() {
        let m = FactorModel(universe: DemoProvider.universe())
        let e = m.exposures(DemoProvider.universe().prefix(5).map { FactorHolding(ticker: $0.ticker, weight: 1, values: $0.values) })
        XCTAssertEqual(Set(e.map(\.factor)), Set(Factor.allCases), "demo data should exercise every factor")
    }
}

final class InstitutionalOwnershipTests: XCTestCase {
    func testDataSetLinksAreAbsoluteAndNewestFirst() {
        let html = """
        <a href="/files/structureddata/data/form-13f-data-sets/01mar2026-31may2026_form13f.zip">Q</a>
        <a href="/files/datastandardsinnovation/data/form-13f-data-sets/01jun2026-31aug2026_form13f.zip">Q</a>
        <a href="/files/structureddata/data/form-13f-data-sets/01dec2025-28feb2026_form13f.zip">Q</a>
        <a href="/files/other.pdf">x</a>
        """
        let links = ThirteenFDataSets.links(fromHTML: html)
        XCTAssertEqual(links.map(\.lastPathComponent),
                       ["01jun2026-31aug2026_form13f.zip", "01mar2026-31may2026_form13f.zip", "01dec2025-28feb2026_form13f.zip"])
        XCTAssertEqual(links.first?.absoluteString,
                       "https://www.sec.gov/files/datastandardsinnovation/data/form-13f-data-sets/01jun2026-31aug2026_form13f.zip")
    }

    func testAcceptedAccessionsUseMostCommonPeriodAndOriginalsOnly() {
        let (acc, period) = OwnershipAggregator.acceptedAccessions([
            ("a1", "13F-HR", "30-JUN-2026"), ("a2", "13F-HR", "30-JUN-2026"), ("a3", "13F-HR/A", "30-JUN-2026"),
            ("a4", "13F-NT", "30-JUN-2026"), ("a5", "13F-HR", "31-MAR-2026"),
        ])
        XCTAssertEqual(period, "30-JUN-2026")
        XCTAssertEqual(acc, ["a1", "a2"])
    }

    func testOwnershipDropsOutliersOptionsAndUnacceptedRowsAndVotesOnNames() throws {
        var agg = OwnershipAggregator(accepted: ["f1", "f2", "f3", "f4"])
        // ACME: three sane rows at ~$10/share, one filer typed dollars into the shares column.
        agg.add(accession: "f1", issuer: "ACME CORP", cusip: "000001101", value: 1_000, shares: 100, amountType: "SH", putCall: "")
        agg.add(accession: "f2", issuer: "ACME CORPORATION", cusip: "000001101", value: 2_100, shares: 200, amountType: "SH", putCall: "")
        agg.add(accession: "f3", issuer: "ACMECORP", cusip: "000001101", value: 950, shares: 100, amountType: "SH", putCall: "")
        agg.add(accession: "f4", issuer: "ACME CORP", cusip: "000001101", value: 1_000_000, shares: 1_000_000_000, amountType: "SH", putCall: "")
        // Second share class of the same issuer counts too.
        agg.add(accession: "f1", issuer: "ACME CORP", cusip: "000001202", value: 500, shares: 50, amountType: "SH", putCall: "")
        // Ignored: options, bonds, a filing that isn't accepted.
        agg.add(accession: "f1", issuer: "ACME CORP", cusip: "000001101", value: 5_000, shares: 500, amountType: "SH", putCall: "Call")
        agg.add(accession: "f1", issuer: "ACME CORP", cusip: "000001AB1", value: 5_000, shares: 5_000, amountType: "PRN", putCall: "")
        agg.add(accession: "zz", issuer: "ACME CORP", cusip: "000001101", value: 5_000, shares: 500, amountType: "SH", putCall: "")
        // An issuer that matches nothing in the listing, and one held beyond its share count.
        agg.add(accession: "f1", issuer: "UNKNOWN THING", cusip: "999999101", value: 100, shares: 10, amountType: "SH", putCall: "")
        agg.add(accession: "f2", issuer: "BIG HOLDINGS INC", cusip: "555555101", value: 3_000, shares: 300, amountType: "SH", putCall: "")
        XCTAssertEqual(agg.rowsRead, 10)

        let listing = [ListedCompany(cik: 1, name: "Acme Corp", ticker: "ACME", exchange: "NYSE"),
                       ListedCompany(cik: 2, name: "Big Holdings, Inc.", ticker: "BIG", exchange: "NYSE")]
        let issuers = agg.tickers(listing: listing)
        XCTAssertEqual(issuers["000001"], "ACME")       // "ACMECORP" alone wouldn't match; the vote does
        XCTAssertNil(issuers["999999"])

        let pct = agg.ownership(listing: listing, sharesOutstanding: ["ACME": 1_000, "BIG": 200])
        XCTAssertEqual(try XCTUnwrap(pct["ACME"]), 45, accuracy: 1e-9)   // (100 + 200 + 100 + 50) / 1000
        XCTAssertEqual(pct["BIG"], 100)                                   // capped
        XCTAssertEqual(agg.ownership(listing: listing, sharesOutstanding: [:]), [:])
    }

    func testNameIndexHandlesStateSuffixesAbbreviationsSpacingAndTruncation() {
        let index = NameIndex([
            ListedCompany(cik: 1, name: "APPLIED MATERIALS INC /DE", ticker: "AMAT", exchange: "Nasdaq"),
            ListedCompany(cik: 2, name: "WELLS FARGO & COMPANY/MN", ticker: "WFC", exchange: "NYSE"),
            ListedCompany(cik: 3, name: "ExxonMobil Holdings Corp", ticker: "XOM", exchange: "NYSE"),
            ListedCompany(cik: 4, name: "TAIWAN SEMICONDUCTOR MANUFACTURING CO LTD", ticker: "TSM", exchange: "NYSE"),
            ListedCompany(cik: 5, name: "US BANCORP \\DE\\", ticker: "USB", exchange: "NYSE"),
            ListedCompany(cik: 6, name: "Cisco Systems, Inc.", ticker: "CSCO", exchange: "Nasdaq"),
            ListedCompany(cik: 7, name: "ACME WIDGETS INTERNATIONAL ONE INC", ticker: "AW1", exchange: "NYSE"),
            ListedCompany(cik: 8, name: "ACME WIDGETS INTERNATIONAL TWO INC", ticker: "AW2", exchange: "NYSE"),
        ])
        XCTAssertEqual(index.ticker(for: "APPLIED MATLS INC"), "AMAT")
        XCTAssertEqual(index.ticker(for: "WELLS FARGO CO NEW"), "WFC")
        XCTAssertEqual(index.ticker(for: "EXXON MOBIL CORP"), "XOM")
        XCTAssertEqual(index.ticker(for: "TAIWAN SEMICONDUCTOR MANUFAC"), "TSM")      // truncated
        XCTAssertEqual(index.ticker(for: "US BANCORP DEL"), "USB")
        XCTAssertEqual(index.ticker(for: "CISCO SYS INC"), "CSCO")
        XCTAssertNil(index.ticker(for: "ACME WIDGETS INTERNATIONAL"))                  // ambiguous prefix
        XCTAssertNil(index.ticker(for: "CISCO"))                                        // too short to treat as truncated
    }

    func testTSVReaderStreamsAcrossChunksAndHandlesCRLF() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tsv-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: url) }
        var text = "A\tB\tC\r\n"
        for i in 0..<500 { text += "a\(i)\t\tc\(i)\r\n" }
        text += "last\tb\tend"                                             // no trailing newline
        try Data(text.utf8).write(to: url)
        var rows: [[String]] = []
        try TSVReader(url: url).forEachRow(columns: ["C", "B"], chunkSize: 37) { rows.append($0) }
        XCTAssertEqual(rows.count, 501)
        XCTAssertEqual(rows[0], ["c0", ""])
        XCTAssertEqual(rows[499], ["c499", ""])
        XCTAssertEqual(rows[500], ["end", "b"])
        XCTAssertThrowsError(try TSVReader(url: url).forEachRow(columns: ["MISSING"]) { _ in })
    }

    func testOwnershipIsScreenableAndPresentInDemoData() {
        let def = ParameterID.institutionalOwnership.definition
        XCTAssertTrue(def.source.isScreenableNow)
        XCTAssertNotNil(def.source.availabilityNote)
        let values = DemoProvider.universe().compactMap { $0.values[ParameterID.institutionalOwnership.rawValue] }
        XCTAssertEqual(values.count, DemoProvider.universe().count)
        XCTAssertTrue(values.allSatisfy { (0...100).contains($0) })
        XCTAssertTrue(KillCriteria.metricChoices.contains(ParameterID.institutionalOwnership.rawValue))
    }
}

final class ThesisScorecardTests: XCTestCase {
    let created = Date(timeIntervalSince1970: 1_700_000_000)

    func testOutcomePicksClosestScenarioAndScores() throws {
        let h = JournalAndReportTests.makeSample(created: created)
        // Bear 81 (25%), base 121 (50%), bull 144 (25%); start 100, expected 116.75.
        let o = try XCTUnwrap(ThesisScorer.outcome(for: h, endPrice: 125))
        XCTAssertEqual(o.realizedScenario, "base")
        XCTAssertEqual(o.probabilityOnRealized, 0.5, accuracy: 1e-9)
        XCTAssertEqual(o.brier, 0.25 * 0.25 + 0.5 * 0.5 + 0.25 * 0.25, accuracy: 1e-9)   // 0.375
        XCTAssertTrue(o.withinRange)
        XCTAssertEqual(o.directionCorrect, true)
        XCTAssertEqual(o.returnPercent, 25, accuracy: 1e-9)
        XCTAssertNil(o.killFiredBefore)

        let crash = try XCTUnwrap(ThesisScorer.outcome(for: h, endPrice: 60))
        XCTAssertEqual(crash.realizedScenario, "bear")
        XCTAssertFalse(crash.withinRange)
        XCTAssertEqual(crash.directionCorrect, false)
        XCTAssertNil(ThesisScorer.outcome(for: h, endPrice: 0))
    }

    func testHorizonAndClosePriceLookup() throws {
        let h = JournalAndReportTests.makeSample(created: created)
        let end = try XCTUnwrap(ThesisScorer.horizonEnd(h))
        XCTAssertEqual(Calendar(identifier: .gregorian).dateComponents([.month], from: created, to: end).month, 12)
        XCTAssertTrue(ThesisScorer.isFinished(h, now: end.addingTimeInterval(1)))
        XCTAssertFalse(ThesisScorer.isFinished(h, now: end.addingTimeInterval(-86_400)))
        let bar = { (d: Double, c: Double) in PriceBar(date: end.addingTimeInterval(d * 86_400), open: c, high: c, low: c, close: c, volume: 0) }
        XCTAssertEqual(ThesisScorer.close(onOrBefore: end, in: [bar(-5, 90), bar(-2, 95), bar(1, 99)]), 95)
        XCTAssertNil(ThesisScorer.close(onOrBefore: end, in: [bar(-10, 90)]))          // too old to stand in
    }

    func testKillCriteriaCountOnlyIfBrokenBeforeHorizon() throws {
        var h = JournalAndReportTests.makeSample(created: created)
        let end = try XCTUnwrap(ThesisScorer.horizonEnd(h))
        h.killCriteria = [KillCriterion(metric: "price", comparison: .below, threshold: 90, firstBrokenAt: end.addingTimeInterval(86_400))]
        XCTAssertEqual(ThesisScorer.outcome(for: h, endPrice: 80)?.killFiredBefore, false)
        h.killCriteria[0].firstBrokenAt = end.addingTimeInterval(-30 * 86_400)
        XCTAssertEqual(ThesisScorer.outcome(for: h, endPrice: 80)?.killFiredBefore, true)
    }

    func testScorecardAggregatesCalibrationAndGroups() throws {
        let h = JournalAndReportTests.makeSample(created: created)
        let outcomes = [125.0, 122, 80, 150].compactMap { ThesisScorer.outcome(for: h, endPrice: $0) }
        let c = try XCTUnwrap(ThesisScorer.scorecard(outcomes))
        XCTAssertEqual(c.outcomes.count, 4)
        // Realized: base, base, bear, bull → probabilities 0.5, 0.5, 0.25, 0.25.
        XCTAssertEqual(c.meanProbabilityOnRealized, 0.375, accuracy: 1e-9)
        XCTAssertEqual(c.rangeHitRate, 0.5, accuracy: 1e-9)                    // 80 and 150 fall outside 81–144
        XCTAssertEqual(c.uniformBrier, 2.0 / 3.0, accuracy: 1e-9)
        // 25% bucket: 8 forecasts, 2 hits; 50% bucket: 4 forecasts, 2 hits.
        let low = try XCTUnwrap(c.calibration.first { $0.label == "20–40%" })
        XCTAssertEqual(low.forecasts, 8); XCTAssertEqual(low.hits, 2)
        let mid = try XCTUnwrap(c.calibration.first { $0.label == "40–60%" })
        XCTAssertEqual(mid.forecasts, 4); XCTAssertEqual(mid.hits, 2)
        XCTAssertEqual(c.overconfidence, 0, accuracy: 1e-9)                    // 25% vs 25% hit, 50% vs 50% hit
        XCTAssertEqual(c.byConfidence.map(\.label), ["medium"])
        XCTAssertEqual(c.bySector.first?.count, 4)
        XCTAssertNil(ThesisScorer.scorecard([]))
    }

    func testOlderKillCriteriaDecodeWithoutBreakDate() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","metric":"price","comparison":"falls below","threshold":90,"note":""}"#
        let c = try JSONDecoder().decode(KillCriterion.self, from: Data(json.utf8))
        XCTAssertNil(c.firstBrokenAt)
    }
}

final class InsiderOwnershipTests: XCTestCase {
    func day(_ s: String) -> Date { InsiderOwnershipAggregator.date(s)! }

    func testDatesAndLinks() {
        XCTAssertEqual(DateFormats.ymd.string(from: day("31-JUL-2026")), "2026-07-31")
        XCTAssertNil(InsiderOwnershipAggregator.date("2026-07-31"))
        let html = """
        <a href="/files/structureddata/data/insider-transactions-data-sets/2025q4_form345.zip">
        <a href="/files/datastandardsinnovation/data/insider-transactions-data-sets/2026q3_form345.zip">
        <a href="/files/structureddata/data/insider-transactions-data-sets/2026q1_form345.zip">
        """
        XCTAssertEqual(InsiderOwnershipSync.links(fromHTML: html).map(\.lastPathComponent),
                       ["2026q3_form345.zip", "2026q1_form345.zip", "2025q4_form345.zip"])
    }

    func testWhichTitlesCount() {
        XCTAssertTrue(InsiderOwnershipAggregator.countsAsCommon("Common Stock", derivative: false))
        XCTAssertTrue(InsiderOwnershipAggregator.countsAsCommon("Class B Common Stock", derivative: true))
        XCTAssertFalse(InsiderOwnershipAggregator.countsAsCommon("Stock Option (right to buy)", derivative: true))
        XCTAssertFalse(InsiderOwnershipAggregator.countsAsCommon("Restricted Stock Units", derivative: true))
        XCTAssertFalse(InsiderOwnershipAggregator.countsAsCommon("Class A Common Stock Units", derivative: true))
        XCTAssertFalse(InsiderOwnershipAggregator.countsAsCommon("Series A Preferred Stock", derivative: false))
        XCTAssertFalse(InsiderOwnershipAggregator.countsAsCommon("Common Stock", derivative: true))   // e.g. an RSU titled oddly
    }

    func testLatestHoldingPerInsiderGroupingAndStaleness() throws {
        var a = InsiderOwnershipAggregator()
        func filing(_ acc: String, _ issuer: Int, _ date: String, _ owners: [String]) {
            a.addSubmission(accession: acc, issuerCIK: issuer, filingDate: day(date))
            for o in owners { a.addOwner(accession: acc, ownerCIK: o) }
        }
        // CEO: older filing 100, newer 80 (sold); two rows in the newer filing, the later one wins.
        filing("f1", 1, "01-JAN-2026", ["ceo"])
        a.addPosition(accession: "f1", order: 1, title: "Common Stock", sharesAfter: 100, directOrIndirect: "D", nature: "", derivative: false)
        filing("f2", 1, "01-MAR-2026", ["ceo"])
        a.addPosition(accession: "f2", order: 5, title: "Common Stock", sharesAfter: 90, directOrIndirect: "D", nature: "", derivative: false)
        a.addPosition(accession: "f2", order: 6, title: "Common Stock", sharesAfter: 80, directOrIndirect: "D", nature: "", derivative: false)
        // The same trust holding described two ways ("By Trust" vs blank): counted once.
        a.addPosition(accession: "f1", order: 2, title: "Common Stock", sharesAfter: 500, directOrIndirect: "I", nature: "By Trust", derivative: false)
        a.addPosition(accession: "f2", order: 7, title: "Common Stock", sharesAfter: 501, directOrIndirect: "I", nature: "", derivative: false)
        // Founder's Class B in the derivative table counts; options don't.
        a.addPosition(accession: "f2", order: 8, title: "Class B Common Stock", sharesAfter: 1_000, directOrIndirect: "D", nature: "", derivative: true)
        a.addPosition(accession: "f2", order: 9, title: "Stock Option", sharesAfter: 9_999, directOrIndirect: "D", nature: "", derivative: true)
        // A fund and its partner file jointly, and the partner alone also reports the fund's stake indirectly.
        filing("f3", 1, "01-APR-2026", ["fund", "partner"])
        a.addPosition(accession: "f3", order: 1, title: "Common Stock", sharesAfter: 2_000, directOrIndirect: "I", nature: "By fund", derivative: false)
        filing("f4", 1, "02-APR-2026", ["partner"])
        a.addPosition(accession: "f4", order: 1, title: "Common Stock", sharesAfter: 2_000, directOrIndirect: "I", nature: "Held by Fund LP", derivative: false)
        // An ex-director whose last filing is ~2 years older than the newest data: dropped.
        filing("f5", 1, "01-JAN-2024", ["exdirector"])
        a.addPosition(accession: "f5", order: 1, title: "Common Stock", sharesAfter: 7_000, directOrIndirect: "D", nature: "", derivative: false)
        // Another company.
        filing("f6", 2, "01-MAY-2026", ["other"])
        a.addPosition(accession: "f6", order: 1, title: "Common Stock", sharesAfter: 42, directOrIndirect: "D", nature: "", derivative: false)
        // A row for a filing we never saw is ignored.
        a.addPosition(accession: "zz", order: 1, title: "Common Stock", sharesAfter: 1, directOrIndirect: "D", nature: "", derivative: false)

        let held = a.insiderShares()
        XCTAssertEqual(try XCTUnwrap(held[1]), 80 + 501 + 1_000 + 2_000, accuracy: 1e-9)
        XCTAssertEqual(held[2], 42)
        XCTAssertEqual(a.rowsRead, 12)
    }

    func testInsiderOwnershipIsScreenableAndInDemoData() {
        XCTAssertTrue(ParameterID.insiderOwnership.definition.source.isScreenableNow)
        XCTAssertTrue(ParameterID.insiderOwnership.definition.source.isFromSync)
        let values = DemoProvider.universe().compactMap { $0.values[ParameterID.insiderOwnership.rawValue] }
        XCTAssertEqual(values.count, DemoProvider.universe().count)
        XCTAssertTrue(values.allSatisfy { (0...100).contains($0) })
    }
}

final class ShortInterestTests: XCTestCase {
    func testSettlementDatesNewestFirst() {
        let json = #"{"availablePartitions":[{"partitions":["2026-10-30"]},{"partitions":["2026-11-13"]},{"partitions":["2018-01-12"]}]}"#
        XCTAssertEqual(FINRAShortInterest.parseDates(Data(json.utf8)), ["2026-11-13", "2026-10-30", "2018-01-12"])
        XCTAssertEqual(FINRAShortInterest.parseDates(Data("nope".utf8)), [])
    }

    func testPercentOfFloatUsesInsiderEstimateAndMatchesShareClassSpelling() throws {
        let universe = [
            UniverseEntry(ticker: "AAA", name: "A", values: [:]),
            UniverseEntry(ticker: "BRK-B", name: "B", values: [ParameterID.insiderOwnership.rawValue: 20]),
            UniverseEntry(ticker: "NOSHORT", name: "N", values: [:]),
            UniverseEntry(ticker: "NOSHARES", name: "S", values: [:]),
        ]
        let records = [
            ShortInterestRecord(symbolCode: "AAA", currentShortPositionQuantity: 5_000, daysToCoverQuantity: 2, settlementDate: "2026-11-13"),
            ShortInterestRecord(symbolCode: "BRK.B", currentShortPositionQuantity: 8_000, daysToCoverQuantity: 1, settlementDate: "2026-11-13"),
            ShortInterestRecord(symbolCode: "NOSHARES", currentShortPositionQuantity: 1, daysToCoverQuantity: 1, settlementDate: "2026-11-13"),
            ShortInterestRecord(symbolCode: "XYZ", currentShortPositionQuantity: nil, daysToCoverQuantity: nil, settlementDate: nil),
        ]
        let pct = ShortInterestCalculator.percentOfFloat(records, universe: universe,
                                                         sharesOutstanding: ["AAA": 100_000, "BRK-B": 100_000, "NOSHORT": 1_000])
        XCTAssertEqual(try XCTUnwrap(pct["AAA"]), 5, accuracy: 1e-9)          // 5k / 100k
        XCTAssertEqual(try XCTUnwrap(pct["BRK-B"]), 10, accuracy: 1e-9)       // 8k / (100k × 80%)
        XCTAssertNil(pct["NOSHORT"])
        XCTAssertNil(pct["NOSHARES"])
        let (u, n) = ShortInterestCalculator.apply(pct, to: universe)
        XCTAssertEqual(n, 2)
        XCTAssertEqual(u[0].values[ParameterID.shortInterestPctFloat.rawValue], 5)
    }

    func testRecordsArePagedUntilAShortPage() async throws {
        MockURLProtocol.reset()
        defer { MockURLProtocol.reset() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        func page(_ n: Int, from start: Int) -> MockURLProtocol.Canned {
            let rows = (start..<start + n).map { #"{"symbolCode":"S\#($0)","currentShortPositionQuantity":\#($0),"daysToCoverQuantity":1,"settlementDate":"2026-11-13"}"# }
            return NetworkTests.json("[" + rows.joined(separator: ",") + "]")
        }
        MockURLProtocol.route("api.finra.org/data", [page(5_000, from: 0), page(7, from: 5_000)])
        let finra = FINRAShortInterest(session: URLSession(configuration: config), limiter: RateLimiter(maxRequests: 100, per: 1))
        let records = try await finra.records(settlementDate: "2026-11-13")
        XCTAssertEqual(records.count, 5_007)
        XCTAssertEqual(records.last?.symbolCode, "S5006")
        let bodies = MockURLProtocol.recordedBodies("api.finra.org/data").compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        XCTAssertEqual(bodies.map { $0["offset"] as? Int }, [0, 5_000])
        let filter = (bodies.first?["compareFilters"] as? [[String: Any]])?.first
        XCTAssertEqual(filter?["fieldName"] as? String, "settlementDate")
        XCTAssertEqual(filter?["fieldValue"] as? String, "2026-11-13")
    }

    func testShortInterestIsScreenableAndInDemoData() {
        XCTAssertTrue(ParameterID.shortInterestPctFloat.definition.source.isScreenableNow)
        XCTAssertEqual(DemoProvider.universe().compactMap { $0.values[ParameterID.shortInterestPctFloat.rawValue] }.count,
                       DemoProvider.universe().count)
    }
}

final class PortfolioPerformanceTests: XCTestCase {
    let cal = Calendar(identifier: .gregorian)
    func d(_ s: String) -> Date { DateFormats.ymd.date(from: s)! }
    func bars(_ closes: [(String, Double)]) -> [PriceBar] {
        closes.map { PriceBar(date: d($0.0), open: $0.1, high: $0.1, low: $0.1, close: $0.1, volume: 0) }
    }

    func testRecordSnapshotSeedsCollapsesSameDayAndUndoes() {
        var p = PaperPortfolio(positions: [PaperPosition(ticker: "AAA", shares: 10, addedAt: d("2026-01-05"))], cash: 100)
        p.recordSnapshot(now: d("2026-01-05").addingTimeInterval(3_600), calendar: cal)
        XCTAssertEqual(p.snapshots.count, 1)                          // seeded; nothing changed since
        p.positions[0].shares = 12
        p.recordSnapshot(now: d("2026-02-01"), calendar: cal)
        p.positions[0].shares = 15                                    // same day: replaces, doesn't add
        p.recordSnapshot(now: d("2026-02-01").addingTimeInterval(600), calendar: cal)
        XCTAssertEqual(p.snapshots.map { $0.shares["AAA"] }, [10, 15])
        p.positions[0].shares = 10                                    // back to before, same day: change undone
        p.recordSnapshot(now: d("2026-02-01").addingTimeInterval(1_200), calendar: cal)
        XCTAssertEqual(p.snapshots.count, 1)
    }

    func testOlderPortfolioDecodesAndSeedsFromAddedDates() throws {
        let p = PaperPortfolio(positions: [PaperPosition(ticker: "AAA", shares: 1, addedAt: d("2026-01-05")),
                                           PaperPosition(ticker: "BBB", shares: 2, addedAt: d("2026-03-01")),
                                           PaperPosition(ticker: "ZERO", shares: 0, addedAt: d("2025-01-01"))])
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        obj["snapshots"] = nil
        let old = try JSONDecoder().decode(PaperPortfolio.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(old.snapshots, [])
        let seeded = old.effectiveSnapshots
        XCTAssertEqual(seeded.count, 2)
        XCTAssertEqual(seeded[0].shares, ["AAA": 1])
        XCTAssertEqual(seeded[1].shares, ["AAA": 1, "BBB": 2])
    }

    func testTimeWeightedReturnIgnoresAddedMoneyAndTracksBenchmark() throws {
        // AAA: 10 → 11 → 11 → 12.1. On day 2 the position doubles (new money), which must not count as a gain.
        let history = ["AAA": bars([("2026-03-02", 10), ("2026-03-03", 11), ("2026-03-04", 11), ("2026-03-05", 12.1)])]
        let spy = bars([("2026-03-02", 500), ("2026-03-03", 505), ("2026-03-04", 510), ("2026-03-05", 515)])
        let snaps = [HoldingsSnapshot(date: d("2026-03-02"), shares: ["AAA": 10], cash: 0),
                     HoldingsSnapshot(date: d("2026-03-04").addingTimeInterval(3_600), shares: ["AAA": 20], cash: 0)]
        let s = PerformanceAnalyzer.analyze(snapshots: snaps, history: history, benchmark: spy)
        XCTAssertEqual(s.points.map(\.value), [100, 110, 220, 242])
        XCTAssertEqual(try XCTUnwrap(s.totalReturn), 21, accuracy: 1e-9)        // 10% then 0% then 10%
        XCTAssertEqual(try XCTUnwrap(s.benchmarkReturn), 3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(s.excessReturn), 18, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(s.maxDrawdown), 0, accuracy: 1e-9)
        let decision = try XCTUnwrap(s.decisions.first)
        XCTAssertEqual(decision.ticker, "AAA")
        XCTAssertEqual(decision.sharesChange, 10)
        XCTAssertEqual(decision.priceThen, 11)
        XCTAssertEqual(decision.impact, 10 * (12.1 - 11), accuracy: 1e-9)
    }

    func testDrawdownSellDecisionAndFallbackCalendar() throws {
        let history = ["AAA": bars([("2026-03-02", 10), ("2026-03-03", 8), ("2026-03-04", 9), ("2026-03-05", 12)])]
        let snaps = [HoldingsSnapshot(date: d("2026-03-02"), shares: ["AAA": 10], cash: 50),
                     HoldingsSnapshot(date: d("2026-03-03").addingTimeInterval(3_600), shares: ["AAA": 4], cash: 98)]
        let s = PerformanceAnalyzer.analyze(snapshots: snaps, history: history, benchmark: [])   // no SPY: holdings' dates
        XCTAssertEqual(s.points.count, 4)
        XCTAssertNil(s.benchmarkReturn)
        XCTAssertEqual(try XCTUnwrap(s.maxDrawdown), (130.0 / 150.0 - 1) * 100, accuracy: 1e-9)  // 150 → 130 on day 2
        let sold = try XCTUnwrap(s.decisions.first)
        XCTAssertEqual(sold.sharesChange, -6)
        XCTAssertEqual(sold.impact, -6 * (12 - 8), accuracy: 1e-9)    // sold at 8, now 12: selling missed 24
        XCTAssertEqual(PerformanceAnalyzer.tickers(snaps), ["AAA"])
    }
}

final class AgentChartsAndSourcesTests: XCTestCase {
    let helper = ResearchAgentTests()

    func testShowChartIsValidatedAndReturnedWithoutCallingData() async {
        let agent = helper.demoAgent()
        let ok = await agent.executeWithSources(helper.use("show_chart", [
            "title": "Gross margin", "kind": "line", "unit": "%",
            "series": [["name": "X", "points": [["x": "2024-12-31", "y": 41.5], ["x": "2025-12-31", "y": 43]]]],
        ]))
        XCTAssertFalse(ok.isError)
        XCTAssertEqual(ok.chart?.title, "Gross margin")
        XCTAssertEqual(ok.chart?.usesDates, true)
        XCTAssertEqual(ok.chart?.series.first?.points.map(\.value), [41.5, 43])

        let bar = await agent.executeWithSources(helper.use("show_chart", [
            "title": "P/E", "kind": "bar", "series": [["name": "P/E", "points": [["x": "AAA", "y": 12], ["x": "BBB", "y": 30]]]],
        ]))
        XCTAssertEqual(bar.chart?.kind, .bar)
        XCTAssertEqual(bar.chart?.usesDates, false)

        let noY = await agent.executeWithSources(helper.use("show_chart", ["title": "T", "series": [["name": "A", "points": [["x": "a"]]]]]))
        XCTAssertTrue(noY.isError)
        XCTAssertTrue(noY.output.contains("numeric 'y'"))
        let tooMany = await agent.executeWithSources(helper.use("show_chart", [
            "title": "T", "series": (0..<7).map { ["name": "s\($0)", "points": [["x": "a", "y": 1]]] },
        ]))
        XCTAssertTrue(tooMany.isError)
        let empty = await agent.executeWithSources(helper.use("show_chart", ["title": "T", "series": []]))
        XCTAssertTrue(empty.isError)
    }

    func testToolsReportSources() async throws {
        let agent = helper.demoAgent()
        let t = DemoProvider.universe()[0].ticker
        let snap = await agent.executeWithSources(helper.use("get_company_snapshot", ["ticker": t]))
        XCTAssertFalse(snap.isError)
        XCTAssertEqual(snap.sources.count, 2)
        XCTAssertTrue(snap.sources[1].url?.absoluteString.contains("sec.gov") ?? false)
        let screen = await agent.executeWithSources(helper.use("screen_universe", ["filters": [], "limit": 3]))
        XCTAssertTrue(screen.sources.first?.label.contains("screening universe") ?? false)

        let filings = try await DemoProvider().filings(t, limit: 10)
        let f = try XCTUnwrap(filings.first)
        let read = await agent.executeWithSources(helper.use("read_filing", ["ticker": t, "accession": f.accessionNumber]))
        XCTAssertFalse(read.isError)
        XCTAssertEqual(read.sources.first?.label.hasPrefix("\(t) \(f.form) filed"), true)

        // A failed tool reports no sources.
        let bad = await agent.executeWithSources(helper.use("read_filing", ["ticker": t, "accession": "nope"]))
        XCTAssertTrue(bad.isError)
        XCTAssertTrue(bad.sources.isEmpty)
    }

    func testCitationsBecomeLinksOnlyWhereThereIsAURL() {
        let sources = [AgentSource(number: 1, label: "10-K", url: URL(string: "https://www.sec.gov/x")),
                       AgentSource(number: 2, label: "Universe", url: nil)]
        let text = "Revenue grew 12% [S1], margins held [S2], see [S9]. Already linked [S1](https://a.b)."
        XCTAssertEqual(ResearchAgent.linkCitations(text, sources: sources),
                       "Revenue grew 12% [[S1]](https://www.sec.gov/x), margins held [S2], see [S9]. Already linked [S1](https://a.b).")
        XCTAssertEqual(ResearchAgent.linkCitations("no markers", sources: sources), "no markers")
    }

    func testSystemPromptAndToolsMentionCitationsAndCharts() {
        XCTAssertTrue(ResearchAgent.systemPrompt.contains("[S#]"))
        XCTAssertTrue(ResearchAgent.tools.contains { $0["name"] as? String == "show_chart" })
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
}

final class AppLinkTests: XCTestCase {
    func testParsesEveryKindAndRoundTrips() throws {
        let id = UUID()
        let links: [AppLink] = [.company("AAPL"), .company("BRK-B"), .ask("Which banks look cheap? 50% & up"), .addToWatchlist("MSFT"),
                                .hypothesis(id), .notes("NVDA"), .brief, .search("apple inc")]
        for l in links {
            XCTAssertEqual(AppLink(url: l.url), l, l.url.absoluteString)
        }
        XCTAssertEqual(AppLink.company("AAPL").url.absoluteString, "autoanalyst://company/AAPL")
        XCTAssertEqual(AppLink(url: URL(string: "AUTOANALYST://Company/aapl")!), .company("AAPL"))
        XCTAssertEqual(AppLink(url: URL(string: "autoanalyst://watchlist/add/tsla")!), .addToWatchlist("TSLA"))
        XCTAssertEqual(AppLink(url: URL(string: "autoanalyst://ask?q=%20hello%20")!), .ask("hello"))
    }

    func testRejectsMalformedLinks() {
        for s in ["https://company/AAPL", "autoanalyst://company", "autoanalyst://company/%3Cscript%3E", "autoanalyst://ask",
                  "autoanalyst://ask?q=%20", "autoanalyst://watchlist/remove/AAPL", "autoanalyst://hypothesis/not-a-uuid",
                  "autoanalyst://unknown", "autoanalyst://company/ABCDEFGHIJKLMNOPQ"] {
            XCTAssertNil(AppLink(url: URL(string: s)!), s)
        }
    }
}

final class MarkdownPreviewTests: XCTestCase {
    func testStripsMarkdownIntoOneLine() {
        let md = """
        ## Why I'm watching

        - **Margins** expanded three years running.
        * Check [the 10-Q](https://sec.gov/x) for `pricing`.
        1. Next: _guidance_
        > Quote
        """
        XCTAssertEqual(MarkdownPreview.plain(md),
                       "Why I'm watching · Margins expanded three years running. · Check the 10-Q for pricing. · Next: guidance · Quote")
        XCTAssertEqual(MarkdownPreview.plain("snake_case_name stays"), "snake_case_name stays")
        XCTAssertEqual(MarkdownPreview.plain("abcdefghij", limit: 5), "abcde…")
        XCTAssertEqual(MarkdownPreview.plain(""), "")
    }
}

final class OwnershipSignalTests: XCTestCase {
    func day(_ s: String) -> Date { InsiderOwnershipAggregator.date(s)! }

    func testInsiderActivityCountsBuyersAndDiscretionaryNet() throws {
        var a = InsiderOwnershipAggregator()
        func filing(_ acc: String, _ owners: [String], plan: Bool = false) {
            a.addSubmission(accession: acc, issuerCIK: 1, filingDate: day("01-DEC-2026"), tenB51Plan: plan)
            for o in owners { a.addOwner(accession: acc, ownerCIK: o) }
        }
        filing("b1", ["ceo"]); a.addTransaction(accession: "b1", code: "P", date: day("20-NOV-2026"), shares: 1_000, price: 10)
        filing("b2", ["cfo"]); a.addTransaction(accession: "b2", code: "P", date: day("25-NOV-2026"), shares: 500, price: 10)
        filing("b3", ["ceo"]); a.addTransaction(accession: "b3", code: "P", date: day("26-NOV-2026"), shares: 100, price: 10)   // same buyer
        filing("old", ["dir"]); a.addTransaction(accession: "old", code: "P", date: day("01-JUN-2026"), shares: 100, price: 10) // > 90 days
        filing("s1", ["vp"]); a.addTransaction(accession: "s1", code: "S", date: day("10-NOV-2026"), shares: 300, price: 10)
        filing("s2", ["vp"], plan: true); a.addTransaction(accession: "s2", code: "S", date: day("12-NOV-2026"), shares: 9_999, price: 10)
        filing("g", ["ceo"]); a.addTransaction(accession: "g", code: "A", date: day("27-NOV-2026"), shares: 50_000, price: 0)   // grant: ignored
        filing("ancient", ["dir"]); a.addTransaction(accession: "ancient", code: "P", date: day("01-JAN-2025"), shares: 999, price: 10)

        let act = try XCTUnwrap(a.activity()[1])
        XCTAssertEqual(act.buyers90D, 2)                                   // ceo, cfo
        XCTAssertEqual(act.bought12M, 10_000 + 5_000 + 1_000 + 1_000, accuracy: 1e-9)
        XCTAssertEqual(act.soldDiscretionary12M, 3_000, accuracy: 1e-9)    // 10b5-1 sale left out
        XCTAssertEqual(act.net12M, 14_000, accuracy: 1e-9)

        var entry = UniverseEntry(ticker: "X", name: "X", values: [ParameterID.marketCap.rawValue: 1])   // $1M
        InsiderOwnershipSync.applyActivity(act, hasInsiderData: true, to: &entry)
        XCTAssertEqual(entry.values[ParameterID.insiderBuyers90D.rawValue], 2)
        XCTAssertEqual(try XCTUnwrap(entry.values[ParameterID.insiderNetBuying12M.rawValue]), 1.4, accuracy: 1e-9)
        var quiet = UniverseEntry(ticker: "Q", name: "Q", values: [:])
        InsiderOwnershipSync.applyActivity(nil, hasInsiderData: true, to: &quiet)
        XCTAssertEqual(quiet.values[ParameterID.insiderBuyers90D.rawValue], 0)
        var unknown = UniverseEntry(ticker: "U", name: "U", values: [:])
        InsiderOwnershipSync.applyActivity(nil, hasInsiderData: false, to: &unknown)
        XCTAssertTrue(unknown.values.isEmpty)
    }

    func testOptionalTSVColumns() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opt-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("A\tB\n1\t2\n".utf8).write(to: url)
        var rows: [[String]] = []
        try TSVReader(url: url).forEachRow(columns: ["B", "?MISSING", "A"]) { rows.append($0) }
        XCTAssertEqual(rows, [["2", "", "1"]])
    }

    func testShortInterestSignals() throws {
        let universe = [UniverseEntry(ticker: "AAA", name: "A", values: [:]), UniverseEntry(ticker: "BRK-B", name: "B", values: [:]),
                        UniverseEntry(ticker: "NEW", name: "N", values: [:])]
        let r = { (s: String, c: Double, p: Double?, d: Double) in
            ShortInterestRecord(symbolCode: s, currentShortPositionQuantity: c, daysToCoverQuantity: d, settlementDate: "2026-11-13",
                                previousShortPositionQuantity: p)
        }
        let sig = ShortInterestCalculator.signals([r("AAA", 1_200, 1_000, 2.5), r("BRK.B", 500, 1_000, 1.2), r("NEW", 10, nil, 0.4)],
                                                  universe: universe)
        XCTAssertEqual(try XCTUnwrap(sig["AAA"]?.change), 20, accuracy: 1e-9)
        XCTAssertEqual(sig["AAA"]?.daysToCover, 2.5)
        XCTAssertEqual(try XCTUnwrap(sig["BRK-B"]?.change), -50, accuracy: 1e-9)
        XCTAssertNil(try XCTUnwrap(sig["NEW"]).change)
        let (u, _) = ShortInterestCalculator.apply([:], signals: sig, to: universe)
        XCTAssertEqual(u[0].values[ParameterID.shortDaysToCover.rawValue], 2.5)
        XCTAssertEqual(u[1].values[ParameterID.shortInterestChange.rawValue], -50)
        XCTAssertNil(u[2].values[ParameterID.shortInterestChange.rawValue])
    }

    func testOwnershipHistoryChangeAndPruning() {
        let history: OwnershipHistory = ["31-MAR-2026": ["A": 50, "B": 70], "30-JUN-2026": ["A": 55, "C": 10],
                                         "31-DEC-2025": ["A": 1], "30-SEP-2025": ["A": 2], "30-JUN-2025": ["A": 3]]
        XCTAssertEqual(OwnershipChange.previousPeriod(before: "30-JUN-2026", in: history), "31-MAR-2026")
        XCTAssertNil(OwnershipChange.previousPeriod(before: "30-JUN-2025", in: history))
        XCTAssertEqual(OwnershipChange.changes(history: history, period: "30-JUN-2026"), ["A": 5])
        XCTAssertEqual(Set(OwnershipChange.pruned(history, keep: 3).keys), ["30-JUN-2026", "31-MAR-2026", "31-DEC-2025"])
    }

    func testSignalsAreScreenableAndInDemoData() {
        let ids: [ParameterID] = [.institutionalOwnershipChange, .insiderBuyers90D, .insiderNetBuying12M, .shortDaysToCover, .shortInterestChange]
        let demo = DemoProvider.universe()
        for id in ids {
            XCTAssertTrue(id.definition.source.isScreenableNow, id.rawValue)
            XCTAssertTrue(id.definition.source.isFromSync, id.rawValue)
            XCTAssertEqual(demo.compactMap { $0.values[id.rawValue] }.count, demo.count, id.rawValue)
        }
        XCTAssertTrue(demo.contains { ($0.values[ParameterID.insiderBuyers90D.rawValue] ?? 0) >= 3 })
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
        let e = ProxyReport.excerpt(FilingDocument(sections: [FilingSection(key: "DEF 14A", title: "Proxy", text: text)], sourceURLs: []), following: 3)
        XCTAssertTrue(e.contains("Dana | 1,200,000 | 13,100,000 | 18,400,000"))
        XCTAssertTrue(e.contains("as a group (14 persons) 6.4%"))
        XCTAssertFalse(e.contains("Routine paragraph number 50 "))
        XCTAssertTrue(ProxyReport.isProxy(Filing(accessionNumber: "a", form: "DEF 14A", filedAt: Date(), reportDate: nil, description: nil,
                                                 items: nil, documentURL: nil, indexURL: nil)))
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

final class ResearchReportTests: XCTestCase {
    func testQuestionAsksForSectionsCitationsAndNoAdvice() {
        let q = ResearchReportBrief.question(company: "Aster Systems", ticker: "ASTS0", savedResearch: "SAVED")
        for section in ["## Summary", "## Valuation", "## Ownership and insiders", "## Risks", "## What would change the view"] {
            XCTAssertTrue(q.contains(section), section)
        }
        XCTAssertTrue(q.contains("[S#]"))
        XCTAssertTrue(q.contains("No buy, sell or hold call"))
        XCTAssertTrue(q.hasSuffix("SAVED"))
        XCTAssertFalse(ResearchReportBrief.question(company: "A", ticker: "A", savedResearch: "").contains("saved research on this company"))
    }

    func testSavedResearchCombinesExtractionsNotesAndHypotheses() {
        let deps = DependencyReport(fiscalYear: "FY2025", summary: "Concentrated.", customers: [.init(name: "Northwind", revenueSharePercent: 18, detail: "", quote: "")],
                                    suppliers: [.init(name: "Fabrikam", dependency: "sole foundry", quote: "")],
                                    debtMaturities: [.init(year: 2027, amountMillions: 500, detail: "")], lawsuits: [], otherConcentrations: [])
        let proxy = ProxyReport(fiscalYear: "FY2025", summary: "Pay up.",
                                ceo: .init(name: "CEO", totalPay: 18.4, priorTotalPay: 12.9, salary: 1, bonus: 0, stockAwards: 13, optionAwards: 0, nonEquityIncentive: 2, other: 0),
                                payRatio: 200, payVersusPerformance: [], board: .init(directors: 10, independent: 9, ceoIsChair: true, leadIndependentDirector: false),
                                ownership: .init(directorsAndOfficersPercent: 6.4, asOf: "", majorHolders: []), relatedParties: [], sayOnPaySupport: -1, shareholderProposals: [])
        var h = JournalAndReportTests.makeSample(created: Date(timeIntervalSince1970: 1_700_000_000))
        h.killCriteria = [KillCriterion(metric: "grossMargin", comparison: .below, threshold: 40)]
        let s = ResearchReportBrief.savedResearch(dependencies: deps, guidance: nil, proxy: proxy, notes: "Watch pricing.", hypotheses: [h])
        XCTAssertTrue(s.contains("Customer: Northwind (18% of revenue)"))
        XCTAssertTrue(s.contains("Supplier: Fabrikam: sole foundry"))
        XCTAssertTrue(s.contains("Scheduled debt repayments: $500M"))
        XCTAssertTrue(s.contains("CEO pay $18.4M (+43% on the prior year)"))
        XCTAssertTrue(s.contains("Directors and officers own 6.4%"))
        XCTAssertTrue(s.contains("The CEO also chairs the board, with no lead independent director."))
        XCTAssertTrue(s.contains("Watch pricing."))
        XCTAssertTrue(s.contains("Kill criterion: \(ParameterID.grossMargin.definition.name) falls below 40.0%"))
        XCTAssertEqual(ResearchReportBrief.savedResearch(dependencies: nil, guidance: nil, proxy: nil, notes: nil, hypotheses: []), "")
    }

    func testMarkdownLinksCitationsAndListsSources() {
        let md = ResearchReportBrief.markdown(title: "X report", body: "Revenue grew [S1]; cheap vs peers [S2].",
                                              sources: [AgentSource(number: 1, label: "10-K", url: URL(string: "https://sec.gov/a")),
                                                        AgentSource(number: 2, label: "Universe", url: nil)],
                                              model: "claude", date: DateFormats.ymd.date(from: "2026-12-09")!)
        XCTAssertTrue(md.hasPrefix("# X report\n\n_2026-12-09 · written by claude"))
        XCTAssertTrue(md.contains("Revenue grew [[S1]](https://sec.gov/a); cheap vs peers [S2]."))
        XCTAssertTrue(md.contains("- [S1] [10-K](https://sec.gov/a)\n- [S2] Universe"))
    }
}

final class RelativeValueTests: XCTestCase {
    func testRegressionsRecoverExactRelationships() throws {
        let xs = [1.0, 2, 3, 4, 5], ys = xs.map { 2 + 0.5 * $0 }
        let f = try XCTUnwrap(RelativeValue.ols(xs, ys))
        XCTAssertEqual(f.intercept, 2, accuracy: 1e-9); XCTAssertEqual(f.slope, 0.5, accuracy: 1e-9); XCTAssertEqual(f.r2, 1, accuracy: 1e-9)
        let x1 = [1.0, 2, 3, 4, 5, 6], x2 = [3.0, 1, 4, 1, 5, 9]
        let y = zip(x1, x2).map { 1 + 2 * $0.0 - 0.5 * $0.1 }
        let b = try XCTUnwrap(RelativeValue.ols2(x1, x2, y))
        XCTAssertEqual(b.b0, 1, accuracy: 1e-9); XCTAssertEqual(b.b1, 2, accuracy: 1e-9); XCTAssertEqual(b.b2, -0.5, accuracy: 1e-9)
        XCTAssertNil(RelativeValue.ols([1, 1, 1], [1, 2, 3]))                 // no spread in x
    }

    /// Sector peers on an exact curve EV/Sales = exp(0.05·growth + 0.02·margin), plus one cheap and one rich company.
    func universe(sector: String = "Tech", count: Int = 20) -> [UniverseEntry] {
        var u: [UniverseEntry] = (0..<count).map { i in
            let g = Double(i % 10) * 2, m = Double((i * 7) % 13) * 3
            return UniverseEntry(ticker: "\(sector)\(i)", name: "\(sector) \(i)", sector: sector,
                                 values: ["revenueGrowth3Y": g, "operatingMargin": m, "evToSales": exp(0.05 * g + 0.02 * m)])
        }
        u.append(UniverseEntry(ticker: "CHEAP", name: "Cheap", sector: sector, values: ["revenueGrowth3Y": 10, "operatingMargin": 20, "evToSales": exp(0.5 + 0.4) * 0.5]))
        u.append(UniverseEntry(ticker: "RICH", name: "Rich", sector: sector, values: ["revenueGrowth3Y": 10, "operatingMargin": 20, "evToSales": exp(0.5 + 0.4) * 2]))
        return u
    }

    func testAnnotateFindsCheapAndRichAgainstSectorPeers() throws {
        let out = RelativeValue.annotate(universe())
        let gap = { (t: String) in out.first { $0.ticker == t }?.values[ParameterID.relativeValueGap.rawValue] }
        XCTAssertLessThan(try XCTUnwrap(gap("CHEAP")), -35)
        XCTAssertGreaterThan(try XCTUnwrap(gap("RICH")), 60)
        XCTAssertEqual(try XCTUnwrap(gap("Tech3")), 0, accuracy: 15)          // on the curve
        // A company missing a figure gets no value; re-annotating replaces old values.
        var u = universe()
        u.append(UniverseEntry(ticker: "NOMARGIN", name: "N", sector: "Tech", values: ["revenueGrowth3Y": 5, "evToSales": 2, "relativeValueGap": 99]))
        XCTAssertNil(RelativeValue.annotate(u).first { $0.ticker == "NOMARGIN" }?.values["relativeValueGap"])
    }

    func testSmallSectorsUseTheWholeUniverse() {
        var u = universe(sector: "Tech", count: 20)
        u.append(UniverseEntry(ticker: "LONE", name: "Lone", sector: "Tiny", values: ["revenueGrowth3Y": 4, "operatingMargin": 9, "evToSales": exp(0.2 + 0.18)]))
        let lone = RelativeValue.annotate(u).first { $0.ticker == "LONE" }?.values["relativeValueGap"]
        XCTAssertNotNil(lone)
        XCTAssertEqual(lone ?? 0, 0, accuracy: 20)
    }

    func testMapAndParameter() throws {
        let (fit, points) = try XCTUnwrap(RelativeValue.map(universe(), sector: "Tech", x: .revenueGrowth3Y, y: .evToSales))
        XCTAssertEqual(points.count, 22)
        XCTAssertGreaterThan(fit.slope, 0)
        XCTAssertNil(RelativeValue.map(universe(), sector: "Nope", x: .revenueGrowth3Y, y: .evToSales))
        let def = ParameterID.relativeValueGap.definition
        XCTAssertTrue(def.source.isScreenableNow)
        XCTAssertEqual(def.higherIsBetter, false)
        XCTAssertGreaterThan(RelativeValue.annotate(DemoProvider.universe()).filter { $0.values["relativeValueGap"] != nil }.count, 100)
    }
}

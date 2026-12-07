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
        let names = ParameterID.allCases.map(\.rawValue).joined(separator: " ").lowercased()
        for banned in ["rating", "pricetarget", "recommendation", "upgrade"] {
            XCTAssertFalse(names.contains(banned))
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

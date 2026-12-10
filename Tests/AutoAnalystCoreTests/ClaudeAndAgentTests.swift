@testable import AutoAnalystCore
import XCTest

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

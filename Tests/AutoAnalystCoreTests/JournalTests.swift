@testable import AutoAnalystCore
import XCTest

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

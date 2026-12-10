@testable import AutoAnalystCore
import XCTest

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

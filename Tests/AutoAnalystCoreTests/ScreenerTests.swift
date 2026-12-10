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

@testable import AutoAnalystCore
import XCTest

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

    func testNoteProgrammeProspectusesDoNotCrowdOutReports() throws {
        // A bank's feed: thousands of 424B2 / FWP note supplements around the filings that matter.
        var forms = Array(repeating: "424B2", count: 3_000) + ["8-K"] + Array(repeating: "FWP", count: 500) + ["DEF 14A", "424B5", "10-K"]
        forms.insert("4", at: 5)
        let n = forms.count
        let recent: [String: Any] = ["accessionNumber": (0..<n).map { "0000019617-26-\($0)" }, "form": forms,
                                     "filingDate": Array(repeating: "2026-06-01", count: n)]
        let filings = try EdgarProvider.parseSubmissions(["filings": ["recent": recent]], cik: 19617, limit: 30)
        XCTAssertEqual(filings.filter { ["424B2", "FWP"].contains($0.form) }.count, 10)
        XCTAssertEqual(filings.map(\.form).filter { !["424B2", "FWP"].contains($0) }, ["4", "8-K", "DEF 14A", "424B5", "10-K"])
        XCTAssertEqual(try EdgarProvider.parseSubmissions(["filings": ["recent": recent]], cik: 19617, limit: 3).count, 3)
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

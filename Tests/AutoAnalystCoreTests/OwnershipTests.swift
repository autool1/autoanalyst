@testable import AutoAnalystCore
import XCTest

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

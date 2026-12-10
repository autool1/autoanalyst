import Foundation

/// SEC EDGAR (free, official). The SEC requires a descriptive User-Agent with a contact
/// address, e.g. "AutoAnalyst research tool you@example.com". It is set in Settings.
/// Fair-access limit: 10 requests/second.
public struct EdgarProvider: FilingsProvider {
    private let http: HTTPClient
    private let userAgent: String
    private let cache: CIKCache

    public static let sharedLimiter = RateLimiter(maxRequests: 8, per: 1)

    public init(userAgent: String, cache: CIKCache = .shared, responseCache: ResponseCache? = nil) {
        self.userAgent = userAgent
        self.cache = cache
        self.http = HTTPClient(limiter: Self.sharedLimiter,
                               defaultHeaders: ["User-Agent": userAgent],
                               cache: responseCache, cacheTTL: CachePolicy.edgar)
    }

    var httpClient: HTTPClient { http }

    /// The SEC requires a contact e-mail in the User-Agent.
    public var isConfigured: Bool { userAgent.contains("@") }

    private func checkConfigured() throws {
        guard userAgent.contains("@") else {
            throw ProviderError.missingConfiguration("SEC contact e-mail (required by the SEC for EDGAR access)")
        }
    }

    // MARK: Listed companies & CIK lookup

    public func listedCompanies() async throws -> [ListedCompany] {
        let cachedCompanies = await cache.companies
        if let cached = cachedCompanies { return cached }
        try checkConfigured()
        let obj = try await http.getJSONObject(URL(string: "https://www.sec.gov/files/company_tickers_exchange.json")!)
        guard let root = obj as? [String: Any], let fields = root["fields"] as? [String],
              let rows = root["data"] as? [[Any]] else { throw ProviderError.decoding("company_tickers_exchange") }
        let ci = fields.firstIndex(of: "cik"), ni = fields.firstIndex(of: "name"),
            ti = fields.firstIndex(of: "ticker"), ei = fields.firstIndex(of: "exchange")
        let companies: [ListedCompany] = rows.compactMap { row in
            guard let ci, let ni, let ti, row.count > max(ci, ni, ti),
                  let cik = (row[ci] as? NSNumber)?.intValue ?? (row[ci] as? Int),
                  let name = row[ni] as? String, let ticker = row[ti] as? String else { return nil }
            let exch = ei.flatMap { row.count > $0 ? row[$0] as? String : nil }
            return ListedCompany(cik: cik, name: name, ticker: ticker, exchange: exch)
        }
        await cache.store(companies)
        return companies
    }

    func cik(for ticker: String) async throws -> Int {
        let companies = try await listedCompanies()
        let t = ticker.uppercased().replacingOccurrences(of: ".", with: "-")
        guard let c = companies.first(where: { $0.ticker.uppercased() == t }) else {
            throw ProviderError.notFound("SEC CIK for \(ticker)")
        }
        return c.cik
    }

    static func paddedCIK(_ cik: Int) -> String { String(format: "%010d", cik) }

    // MARK: Filings

    public func filings(_ ticker: String, limit: Int = 200) async throws -> [Filing] {
        try checkConfigured()
        let cik = try await cik(for: ticker)
        let obj = try await http.getJSONObject(Self.submissionsURL("CIK\(Self.paddedCIK(cik)).json"))
        return try Self.parseSubmissions(obj, cik: cik, limit: limit)
    }

    /// Searches the whole recent block (at least a year), then older pages of the history while fewer than
    /// `limit` have been found: a bank's year can hold 26,000 filings, and a prior 10-K sits months of pages back.
    public func filings(_ ticker: String, limit: Int, matching: (Filing) -> Bool) async throws -> [Filing] {
        try checkConfigured()
        let cik = try await cik(for: ticker)
        let obj = try await http.getJSONObject(Self.submissionsURL("CIK\(Self.paddedCIK(cik)).json"))
        guard let filings = (obj as? [String: Any])?["filings"] as? [String: Any],
              let recent = filings["recent"] as? [String: Any] else { throw ProviderError.decoding("submissions") }
        var out = try Self.parseColumns(recent, cik: cik, limit: limit, capNotes: false, matching: matching)
        let older = (filings["files"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        for name in older.prefix(Self.olderPagesSearched) where out.count < limit {
            let page = try await http.getJSONObject(Self.submissionsURL(name))
            out += try Self.parseColumns(page, cik: cik, limit: limit - out.count, capNotes: false, matching: matching)
        }
        return out
    }

    static func submissionsURL(_ file: String) -> URL { URL(string: "https://data.sec.gov/submissions/\(file)")! }
    /// About a month each for the busiest filers, years for most companies.
    static let olderPagesSearched = 15

    static func parseSubmissions(_ obj: Any, cik: Int, limit: Int) throws -> [Filing] {
        guard let root = obj as? [String: Any], let filings = root["filings"] as? [String: Any],
              let recent = filings["recent"] as? [String: Any] else { throw ProviderError.decoding("submissions") }
        return try parseColumns(recent, cik: cik, limit: limit, capNotes: true) { _ in true }
    }

    /// One block of the submissions history: parallel arrays, newest first (the recent block and older pages alike).
    static func parseColumns(_ obj: Any, cik: Int, limit: Int, capNotes: Bool, matching: (Filing) -> Bool) throws -> [Filing] {
        guard let recent = obj as? [String: Any],
              let acc = recent["accessionNumber"] as? [String], let forms = recent["form"] as? [String],
              let dates = recent["filingDate"] as? [String] else { throw ProviderError.decoding("submissions") }
        let reportDates = recent["reportDate"] as? [String] ?? []
        let docs = recent["primaryDocument"] as? [String] ?? []
        let descs = recent["primaryDocDescription"] as? [String] ?? []
        let items = recent["items"] as? [String] ?? []

        var out: [Filing] = []
        var notes = 0
        for i in 0..<min(acc.count, forms.count, dates.count) where out.count < limit {
            // Banks file tens of thousands of note-programme prospectuses a year (JPMorgan: 26,000 of its 26,400
            // filings); past a few they would push the annual report, proxy and 8-Ks out of the list.
            if capNotes, noteProgrammeForms.contains(forms[i]) {
                notes += 1
                if notes > noteProgrammeCap { continue }
            }
            guard let filed = DateFormats.ymd.date(from: dates[i]) else { continue }
            let accNoDash = acc[i].replacingOccurrences(of: "-", with: "")
            let folder = "https://www.sec.gov/Archives/edgar/data/\(cik)/\(accNoDash)/"
            let doc = i < docs.count && !docs[i].isEmpty ? URL(string: folder + docs[i]) : nil
            let filing = Filing(accessionNumber: acc[i], form: forms[i], filedAt: filed,
                                reportDate: i < reportDates.count && !reportDates[i].isEmpty ? reportDates[i] : nil,
                                description: i < descs.count && !descs[i].isEmpty ? descs[i] : nil,
                                items: i < items.count && !items[i].isEmpty ? items[i] : nil,
                                documentURL: doc, indexURL: URL(string: folder))
            if matching(filing) { out.append(filing) }
        }
        return out
    }

    static let noteProgrammeForms: Set<String> = ["424B2", "424B3", "FWP"]
    static let noteProgrammeCap = 10

    // MARK: Financials (XBRL company facts)

    public func annualFinancials(_ ticker: String) async throws -> [AnnualFinancials] {
        try checkConfigured()
        let cik = try await cik(for: ticker)
        let obj = try await http.getJSONObject(
            URL(string: "https://data.sec.gov/api/xbrl/companyfacts/CIK\(Self.paddedCIK(cik)).json")!)
        return XBRLFacts.annualFinancials(from: obj)
    }

    // MARK: Filing reader

    private func companyFacts(cik: Int) async throws -> Any {
        if let data = await cache.facts(cik), let obj = try? JSONSerialization.jsonObject(with: data) { return obj }
        let data = try await http.get(URL(string: "https://data.sec.gov/api/xbrl/companyfacts/CIK\(Self.paddedCIK(cik)).json")!)
        await cache.storeFacts(data, cik: cik)
        do { return try JSONSerialization.jsonObject(with: data) } catch { throw ProviderError.decoding("companyfacts") }
    }

    public func filingNumbers(_ ticker: String, filing: Filing) async throws -> FilingNumbers? {
        // Only periodic reports carry financial statements; skip the multi-MB facts download otherwise.
        let form = filing.form.uppercased()
        guard form.hasPrefix("10-K") || form.hasPrefix("10-Q") || form.hasPrefix("20-F") || form.hasPrefix("40-F") else { return nil }
        try checkConfigured()
        let cik = try await cik(for: ticker)
        return XBRLFacts.filingNumbers(from: try await companyFacts(cik: cik), filing: filing)
    }

    public func filingDocument(_ ticker: String, filing: Filing) async throws -> FilingDocument {
        try checkConfigured()
        var sections: [FilingSection] = []
        var urls: [URL] = []
        if let doc = filing.documentURL {
            let text = HTMLText.extract(Self.decode(try await http.get(doc)))
            urls.append(doc)
            sections = filing.form.uppercased().hasPrefix("10-")
                ? FilingSections.split(text, form: filing.form)
                : [FilingSection(key: filing.form.uppercased(), title: "\(filing.form) — \(filing.description ?? "main document")", text: text)]
        }
        // 8-K: the press release is usually exhibit 99.x.
        if filing.form.uppercased().hasPrefix("8-K"), let folder = filing.indexURL {   // the filing's folder URL
            // The index page lists each document's exhibit type (file names don't always say "ex99",
            // e.g. Walmart's "earningsreleasefy27q3.htm"); the file-name check is the fallback.
            var names: [String] = []
            if let page = try? await http.get(folder.appendingPathComponent("\(filing.accessionNumber)-index.htm")) {
                names = Self.exhibitNames(fromIndexPage: String(decoding: page, as: UTF8.self))
            }
            if names.isEmpty, let obj = try? await http.getJSONObject(folder.appendingPathComponent("index.json")) {
                names = Self.exhibitNames(fromIndex: obj)
            }
            do {
                for name in names.prefix(3) {
                    let url = folder.appendingPathComponent(name)
                    guard let data = try? await http.get(url) else { continue }
                    let text = name.lowercased().hasSuffix(".txt") ? Self.decode(data) : HTMLText.extract(Self.decode(data))
                    urls.append(url)
                    sections.append(FilingSection(key: "EX-99.\(sections.count)", title: "Exhibit 99 — \(name)", text: text))
                }
            }
        }
        guard !sections.isEmpty else { throw ProviderError.notFound("filing document") }
        return FilingDocument(sections: sections, sourceURLs: urls)
    }

    static func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// EX-99 documents from a filing's index page ("…-index.htm"), whose table gives each document's type,
    /// in exhibit order (99.1 before 99.2).
    static func exhibitNames(fromIndexPage html: String) -> [String] {
        guard let typeRE = try? NSRegularExpression(pattern: #"<td[^>]*>\s*(EX-99[^<]*?)\s*</td>"#, options: [.caseInsensitive]),
              let hrefRE = try? NSRegularExpression(pattern: #"href="[^"]*/([^/"]+\.(?:htm|html|txt))""#, options: [.caseInsensitive]) else { return [] }
        var found: [(type: String, file: String)] = []
        for row in html.components(separatedBy: "<tr").dropFirst() {
            let ns = row as NSString
            guard let t = typeRE.firstMatch(in: row, range: NSRange(location: 0, length: ns.length)),
                  let h = hrefRE.firstMatch(in: row, range: NSRange(location: 0, length: ns.length)) else { continue }
            let file = ns.substring(with: h.range(at: 1))
            if !found.contains(where: { $0.file == file }) { found.append((ns.substring(with: t.range(at: 1)).uppercased(), file)) }
        }
        return found.sorted { $0.type.localizedStandardCompare($1.type) == .orderedAscending }.map(\.file)
    }

    /// EX-99 exhibit file names from a filing folder's index.json.
    static func exhibitNames(fromIndex obj: Any) -> [String] {
        guard let root = obj as? [String: Any], let dir = root["directory"] as? [String: Any],
              let items = dir["item"] as? [[String: Any]] else { return [] }
        return items.compactMap { $0["name"] as? String }.filter { name in
            let n = name.lowercased()
            return (n.contains("ex99") || n.contains("ex-99") || n.contains("ex_99") || n.contains("exhibit99"))
                && (n.hasSuffix(".htm") || n.hasSuffix(".html") || n.hasSuffix(".txt"))
        }.sorted()
    }
}

// MARK: - Segments

extension EdgarProvider: SegmentProvider {
    public func segments(_ ticker: String, filing: Filing) async throws -> [SegmentBreakdown] {
        try checkConfigured()
        let form = filing.form.uppercased()
        guard form.hasPrefix("10-K") || form.hasPrefix("10-Q") || form.hasPrefix("20-F") || form.hasPrefix("40-F"),
              let folder = filing.indexURL else { return [] }
        let index = try await http.getJSONObject(folder.appendingPathComponent("index.json"))
        guard let name = XBRLInstance.instanceName(fromIndex: index) else { return [] }
        let data = try await http.get(folder.appendingPathComponent(name))
        return XBRLInstance.segments(from: data, annual: !form.hasPrefix("10-Q"))
    }
}

// MARK: - 13F holdings

extension EdgarProvider: FundHoldingsProvider {
    public func fundReports(cik: Int, count: Int) async throws -> (name: String, reports: [FundReport]) {
        try checkConfigured()
        let obj = try await http.getJSONObject(URL(string: "https://data.sec.gov/submissions/CIK\(Self.paddedCIK(cik)).json")!)
        let name = ((obj as? [String: Any])?["name"] as? String) ?? "CIK \(cik)"
        let filings = try Self.parseSubmissions(obj, cik: cik, limit: 400)
            .filter { $0.form.uppercased() == "13F-HR" || $0.form.uppercased() == "13F-HR/A" }
        // One report per period: the original 13F-HR (amendments can be partial); an amendment only if no original is listed.
        var byPeriod: [String: Filing] = [:]
        for f in filings {
            let key = f.reportDate ?? DateFormats.ymd.string(from: f.filedAt)
            if let existing = byPeriod[key], existing.form.uppercased() == "13F-HR" { continue }
            if f.form.uppercased() == "13F-HR" || byPeriod[key] == nil { byPeriod[key] = f }
        }
        let chosen = byPeriod.values.sorted { $0.filedAt > $1.filedAt }.prefix(count)
        let listing = (try? await listedCompanies()) ?? []
        var reports: [FundReport] = []
        for f in chosen {
            guard let folder = f.indexURL,
                  let index = try? await http.getJSONObject(folder.appendingPathComponent("index.json")),
                  let file = Self.informationTableName(fromIndex: index),
                  let data = try? await http.get(folder.appendingPathComponent(file)) else { continue }
            var holdings = Funds13F.parseInformationTable(data, valuesInThousands: Funds13F.valuesInThousands(filedAt: f.filedAt))
            holdings = Funds13F.assignTickers(holdings, listing: listing)
            reports.append(FundReport(cik: cik, fundName: name, accession: f.accessionNumber, filedAt: f.filedAt,
                                      period: f.reportDate, holdings: holdings))
        }
        return (name, reports)
    }

    /// Picks the information-table XML from a 13F filing folder's index.json.
    static func informationTableName(fromIndex obj: Any) -> String? {
        guard let root = obj as? [String: Any], let dir = root["directory"] as? [String: Any],
              let items = dir["item"] as? [[String: Any]] else { return nil }
        let xmls = items.compactMap { item -> (String, Int)? in
            guard let name = item["name"] as? String, name.lowercased().hasSuffix(".xml"), name.lowercased() != "primary_doc.xml" else { return nil }
            let size = Int((item["size"] as? String) ?? "") ?? (item["size"] as? Int) ?? 0
            return (name, size)
        }
        if let info = xmls.first(where: { $0.0.lowercased().contains("info") }) { return info.0 }
        return xmls.max { $0.1 < $1.1 }?.0
    }
}

public actor CIKCache {
    public static let shared = CIKCache()
    private(set) var companies: [ListedCompany]?
    func store(_ c: [ListedCompany]) { companies = c }

    // A few recent companyfacts documents (several MB each), most recent last.
    private var factsData: [(cik: Int, data: Data)] = []
    func facts(_ cik: Int) -> Data? { factsData.last { $0.cik == cik }?.data }
    func storeFacts(_ data: Data, cik: Int) {
        factsData.removeAll { $0.cik == cik }
        factsData.append((cik, data))
        if factsData.count > 4 { factsData.removeFirst() }
    }
}

/// Extracts annual statement lines from an XBRL companyfacts document.
public enum XBRLFacts {
    /// Concept alternatives per line item, in order of preference (companies switch tags over time).
    static let concepts: [(WritableKeyPath<AnnualFinancials, Double?>, [String], unit: String, isFlow: Bool)] = [
        (\.revenue, ["Revenues", "RevenueFromContractWithCustomerExcludingAssessedTax", "SalesRevenueNet",
                     "RevenueFromContractWithCustomerIncludingAssessedTax"], "USD", true),
        (\.grossProfit, ["GrossProfit"], "USD", true),
        (\.operatingIncome, ["OperatingIncomeLoss"], "USD", true),
        (\.netIncome, ["NetIncomeLoss", "ProfitLoss"], "USD", true),
        (\.epsDiluted, ["EarningsPerShareDiluted"], "USD/shares", true),
        (\.operatingCashFlow, ["NetCashProvidedByUsedInOperatingActivities"], "USD", true),
        (\.capex, ["PaymentsToAcquirePropertyPlantAndEquipment"], "USD", true),
        (\.dividendsPaid, ["PaymentsOfDividends", "PaymentsOfDividendsCommonStock"], "USD", true),
        (\.buybacks, ["PaymentsForRepurchaseOfCommonStock"], "USD", true),
        (\.dividendsPerShare, ["CommonStockDividendsPerShareDeclared", "CommonStockDividendsPerShareCashPaid"], "USD/shares", true),
        (\.costOfRevenue, ["CostOfRevenue", "CostOfGoodsAndServicesSold"], "USD", true),
        (\.sga, ["SellingGeneralAndAdministrativeExpense"], "USD", true),
        (\.depreciation, ["DepreciationDepletionAndAmortization", "DepreciationAndAmortization", "Depreciation"], "USD", true),
        (\.acquisitions, ["PaymentsToAcquireBusinessesNetOfCashAcquired"], "USD", true),
        (\.interestExpense, ["InterestExpense", "InterestExpenseNonoperating"], "USD", true),
        (\.incomeTax, ["IncomeTaxExpenseBenefit"], "USD", true),
        (\.pretaxIncome, ["IncomeLossFromContinuingOperationsBeforeIncomeTaxesExtraordinaryItemsNoncontrollingInterest",
                          "IncomeLossFromContinuingOperationsBeforeIncomeTaxesMinorityInterestAndIncomeLossFromEquityMethodInvestments"], "USD", true),
        (\.receivables, ["AccountsReceivableNetCurrent"], "USD", false),
        (\.inventory, ["InventoryNet"], "USD", false),
        (\.ppeNet, ["PropertyPlantAndEquipmentNet"], "USD", false),
        (\.goodwill, ["Goodwill"], "USD", false),
        (\.researchAndDevelopment, ["ResearchAndDevelopmentExpense"], "USD", true),
        (\.stockBasedComp, ["ShareBasedCompensation", "AllocatedShareBasedCompensationExpense"], "USD", true),
        (\.sharesOutstanding, ["WeightedAverageNumberOfDilutedSharesOutstanding"], "shares", true),
        (\.totalAssets, ["Assets"], "USD", false),
        (\.totalLiabilities, ["Liabilities"], "USD", false),
        (\.currentAssets, ["AssetsCurrent"], "USD", false),
        (\.currentLiabilities, ["LiabilitiesCurrent"], "USD", false),
        (\.equity, ["StockholdersEquity", "StockholdersEquityIncludingPortionAttributableToNoncontrollingInterest"], "USD", false),
        (\.cash, ["CashAndCashEquivalentsAtCarryingValue",
                  "CashCashEquivalentsRestrictedCashAndRestrictedCashEquivalents"], "USD", false),
        (\.longTermDebt, ["LongTermDebtNoncurrent", "LongTermDebt"], "USD", false),
        (\.retainedEarnings, ["RetainedEarningsAccumulatedDeficit"], "USD", false),
    ]

    private static let annualForms: Set<String> = ["10-K", "10-K/A", "20-F", "20-F/A", "40-F", "40-F/A"]

    /// IFRS (ifrs-full) equivalents used by foreign private issuers filing 20-F / 40-F.
    static let ifrsConcepts: [(WritableKeyPath<AnnualFinancials, Double?>, [String], unit: String, isFlow: Bool)] = [
        (\.revenue, ["Revenue", "RevenueFromContractsWithCustomers"], "CUR", true),
        (\.grossProfit, ["GrossProfit"], "CUR", true),
        (\.operatingIncome, ["ProfitLossFromOperatingActivities"], "CUR", true),
        (\.netIncome, ["ProfitLossAttributableToOwnersOfParent", "ProfitLoss"], "CUR", true),
        (\.epsDiluted, ["DilutedEarningsLossPerShare"], "CUR/shares", true),
        (\.operatingCashFlow, ["CashFlowsFromUsedInOperatingActivities"], "CUR", true),
        (\.capex, ["PurchaseOfPropertyPlantAndEquipmentClassifiedAsInvestingActivities", "PurchaseOfPropertyPlantAndEquipment"], "CUR", true),
        (\.dividendsPaid, ["DividendsPaidClassifiedAsFinancingActivities", "DividendsPaid"], "CUR", true),
        (\.researchAndDevelopment, ["ResearchAndDevelopmentExpense"], "CUR", true),
        (\.sharesOutstanding, ["AdjustedWeightedAverageShares", "WeightedAverageShares"], "shares", true),
        (\.totalAssets, ["Assets"], "CUR", false),
        (\.totalLiabilities, ["Liabilities"], "CUR", false),
        (\.currentAssets, ["CurrentAssets"], "CUR", false),
        (\.currentLiabilities, ["CurrentLiabilities"], "CUR", false),
        (\.equity, ["EquityAttributableToOwnersOfParent", "Equity"], "CUR", false),
        (\.cash, ["CashAndCashEquivalents"], "CUR", false),
        (\.retainedEarnings, ["RetainedEarnings"], "CUR", false),
        (\.costOfRevenue, ["CostOfSales"], "CUR", true),
        (\.depreciation, ["DepreciationAndAmortisationExpense", "DepreciationExpense"], "CUR", true),
        (\.incomeTax, ["IncomeTaxExpenseContinuingOperations"], "CUR", true),
        (\.pretaxIncome, ["ProfitLossBeforeTax"], "CUR", true),
        (\.receivables, ["TradeAndOtherCurrentReceivables", "CurrentTradeReceivables"], "CUR", false),
        (\.inventory, ["Inventories"], "CUR", false),
        (\.ppeNet, ["PropertyPlantAndEquipment"], "CUR", false),
        (\.goodwill, ["Goodwill"], "CUR", false),
    ]

    public static func annualFinancials(from obj: Any, maxYears: Int = 10) -> [AnnualFinancials] {
        guard let root = obj as? [String: Any], let facts = root["facts"] as? [String: Any] else { return [] }
        var gaapYears: [AnnualFinancials] = []
        if let gaap = facts["us-gaap"] as? [String: Any] {
            gaapYears = extract(gaap, concepts: concepts, currency: nil, maxYears: maxYears)
            if gaapYears.contains(where: { $0.revenue != nil || $0.netIncome != nil }) { return gaapYears }
        }
        if let ifrs = facts["ifrs-full"] as? [String: Any], let currency = reportingCurrency(ifrs) {
            let ifrsYears = extract(ifrs, concepts: ifrsConcepts, currency: currency, maxYears: maxYears)
            if !ifrsYears.isEmpty { return ifrsYears }
        }
        return gaapYears
    }

    /// The currency most IFRS monetary facts are reported in.
    static func reportingCurrency(_ taxonomy: [String: Any]) -> String? {
        var counts: [String: Int] = [:]
        for name in ["Revenue", "ProfitLoss", "Assets", "Equity"] {
            guard let units = (taxonomy[name] as? [String: Any])?["units"] as? [String: Any] else { continue }
            for k in units.keys where k.count == 3 && k.uppercased() == k { counts[k, default: 0] += 1 }
        }
        return counts.max { $0.value < $1.value }?.key
    }

    static func extract(_ taxonomy: [String: Any], concepts: [(WritableKeyPath<AnnualFinancials, Double?>, [String], unit: String, isFlow: Bool)],
                        currency: String?, maxYears: Int) -> [AnnualFinancials] {
        var years: [Int: AnnualFinancials] = [:]
        for (path, names, unitTemplate, isFlow) in concepts {
            let unit = currency.map { unitTemplate.replacingOccurrences(of: "CUR", with: $0) } ?? unitTemplate
            var filled: Set<Int> = []
            for name in names {
                guard let concept = taxonomy[name] as? [String: Any], let units = concept["units"] as? [String: Any],
                      let entries = units[unit] as? [[String: Any]] else { continue }
                // year -> (value, filed date) keeping the most recently filed figure
                var best: [Int: (Double, String)] = [:]
                for e in entries {
                    guard let form = e.string("form"), annualForms.contains(form),
                          let endStr = e.string("end"), let end = DateFormats.ymd.date(from: endStr),
                          let val = e.double("val") else { continue }
                    if isFlow {
                        guard let startStr = e.string("start"), let start = DateFormats.ymd.date(from: startStr) else { continue }
                        let days = end.timeIntervalSince(start) / 86_400
                        guard (340...380).contains(days) else { continue }
                    }
                    let year = Calendar(identifier: .gregorian).component(.year, from: end)
                    let filed = e.string("filed") ?? ""
                    if let existing = best[year], existing.1 >= filed { continue }
                    best[year] = (val, filed)
                }
                for (year, (val, _)) in best where !filled.contains(year) {
                    years[year, default: AnnualFinancials(fiscalYear: year)][keyPath: path] = val
                    filled.insert(year)
                }
            }
        }
        if let currency, currency != "USD" { for k in years.keys { years[k]?.currency = currency } }
        return years.values.sorted { $0.fiscalYear < $1.fiscalYear }.suffix(maxYears).map { $0 }
    }
}

/// Scores and ratios computed from as-reported annual financials.
public enum FundamentalsCalculator {
    /// Altman Z-score (original manufacturing formula). Needs the latest year and market cap (USD).
    public static func altmanZ(_ f: AnnualFinancials, marketCap: Double) -> Double? {
        guard let ta = f.totalAssets, ta > 0, let tl = f.totalLiabilities, tl > 0,
              let ca = f.currentAssets, let cl = f.currentLiabilities,
              let re = f.retainedEarnings, let ebit = f.operatingIncome, let sales = f.revenue else { return nil }
        let wc = ca - cl
        return 1.2 * wc / ta + 1.4 * re / ta + 3.3 * ebit / ta + 0.6 * marketCap / tl + 1.0 * sales / ta
    }

    /// Piotroski F-score (0–9) comparing the latest year with the prior year.
    /// Returns nil if fewer than 7 of the 9 tests can be evaluated.
    public static func piotroskiF(current c: AnnualFinancials, prior p: AnnualFinancials) -> Int? {
        var score = 0, evaluated = 0
        func test(_ cond: Bool?) { if let cond { evaluated += 1; if cond { score += 1 } } }

        let roaC = ratio(c.netIncome, c.totalAssets), roaP = ratio(p.netIncome, p.totalAssets)
        test(roaC.map { $0 > 0 })
        test(c.operatingCashFlow.map { $0 > 0 })
        test(both(roaC, roaP).map { $0.0 > $0.1 })
        test(both(c.operatingCashFlow, c.netIncome).map { $0.0 > $0.1 })
        test(both(ratio(c.longTermDebt ?? 0, c.totalAssets), ratio(p.longTermDebt ?? 0, p.totalAssets)).map { $0.0 <= $0.1 })
        test(both(ratio(c.currentAssets, c.currentLiabilities), ratio(p.currentAssets, p.currentLiabilities)).map { $0.0 > $0.1 })
        test(both(c.sharesOutstanding, p.sharesOutstanding).map { $0.0 <= $0.1 * 1.005 })
        test(both(ratio(c.grossProfit, c.revenue), ratio(p.grossProfit, p.revenue)).map { $0.0 > $0.1 })
        test(both(ratio(c.revenue, c.totalAssets), ratio(p.revenue, p.totalAssets)).map { $0.0 > $0.1 })

        return evaluated >= 7 ? score : nil
    }

    /// EDGAR-derived screener values for one company (latest year vs prior).
    public static func derivedValues(_ years: [AnnualFinancials], marketCapUSD: Double?) -> [String: Double] {
        guard let c = years.last else { return [:] }
        var out: [String: Double] = [:]
        // Altman Z mixes market cap (USD) with balance-sheet items, so only when both are in USD.
        if c.currency == nil || c.currency == "USD", let mc = marketCapUSD, let z = altmanZ(c, marketCap: mc) {
            out[ParameterID.altmanZ.rawValue] = z
        }
        if years.count >= 2, let f = piotroskiF(current: c, prior: years[years.count - 2]) {
            out[ParameterID.piotroskiF.rawValue] = Double(f)
            if let s1 = c.sharesOutstanding, let s0 = years[years.count - 2].sharesOutstanding, s0 > 0 {
                out[ParameterID.shareCountChange1Y.rawValue] = (s1 / s0 - 1) * 100
            }
        }
        if let rev = c.revenue, rev > 0 {
            if let rd = c.researchAndDevelopment { out[ParameterID.rdToRevenue.rawValue] = rd / rev * 100 }
            if let sbc = c.stockBasedComp { out[ParameterID.sbcToRevenue.rawValue] = sbc / rev * 100 }
            if let capex = c.capex { out[ParameterID.capexToRevenue.rawValue] = abs(capex) / rev * 100 }
        }
        return out
    }

    private static func ratio(_ a: Double?, _ b: Double?) -> Double? {
        guard let a, let b, b != 0 else { return nil }
        return a / b
    }

    private static func both(_ a: Double?, _ b: Double?) -> (Double, Double)? {
        guard let a, let b else { return nil }
        return (a, b)
    }
}

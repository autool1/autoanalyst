import Foundation

/// Makes the EDGAR-derived parameters (Altman Z, Piotroski F, dilution, R&D / SBC / capex ratios)
/// screenable across the whole universe.
///
/// Uses SEC's XBRL *frames* API: one request returns one line item for every filer for one calendar
/// period, so ~32 requests cover thousands of companies, instead of one multi-MB companyfacts file each.
public struct EdgarDeepSync: Sendable {
    let http: HTTPClient
    let configured: Bool

    public init(edgar: EdgarProvider) {
        self.http = edgar.httpClient
        self.configured = edgar.isConfigured
    }

    // KeyPath isn't Sendable before Swift 6, but a key path to a stored property is an immutable value.
    struct Concept: @unchecked Sendable {
        let path: WritableKeyPath<AnnualFinancials, Double?>
        let tags: [String]
        let unit: String
        let instant: Bool
    }

    static let concepts: [Concept] = [
        Concept(path: \.revenue, tags: ["Revenues", "RevenueFromContractWithCustomerExcludingAssessedTax"], unit: "USD", instant: false),
        Concept(path: \.grossProfit, tags: ["GrossProfit"], unit: "USD", instant: false),
        Concept(path: \.operatingIncome, tags: ["OperatingIncomeLoss"], unit: "USD", instant: false),
        Concept(path: \.netIncome, tags: ["NetIncomeLoss"], unit: "USD", instant: false),
        Concept(path: \.operatingCashFlow, tags: ["NetCashProvidedByUsedInOperatingActivities"], unit: "USD", instant: false),
        Concept(path: \.capex, tags: ["PaymentsToAcquirePropertyPlantAndEquipment"], unit: "USD", instant: false),
        Concept(path: \.researchAndDevelopment, tags: ["ResearchAndDevelopmentExpense"], unit: "USD", instant: false),
        Concept(path: \.stockBasedComp, tags: ["ShareBasedCompensation"], unit: "USD", instant: false),
        Concept(path: \.sharesOutstanding, tags: ["WeightedAverageNumberOfDilutedSharesOutstanding"], unit: "shares", instant: false),
        Concept(path: \.totalAssets, tags: ["Assets"], unit: "USD", instant: true),
        Concept(path: \.totalLiabilities, tags: ["Liabilities"], unit: "USD", instant: true),
        Concept(path: \.currentAssets, tags: ["AssetsCurrent"], unit: "USD", instant: true),
        Concept(path: \.currentLiabilities, tags: ["LiabilitiesCurrent"], unit: "USD", instant: true),
        Concept(path: \.retainedEarnings, tags: ["RetainedEarningsAccumulatedDeficit"], unit: "USD", instant: true),
        Concept(path: \.longTermDebt, tags: ["LongTermDebtNoncurrent"], unit: "USD", instant: true),
    ]

    /// The most recent calendar year for which most 10-Ks are filed (they arrive Feb–Mar).
    public static func latestCompleteYear(now: Date = Date()) -> Int {
        let cal = Calendar(identifier: .gregorian)
        let year = cal.component(.year, from: now)
        return cal.component(.month, from: now) >= 4 ? year - 1 : year - 2
    }

    public static var requestCount: Int { concepts.reduce(0) { $0 + $1.tags.count } * 2 }

    /// Fetches two years of frames and merges EDGAR-derived values into the universe entries.
    public func run(universe: [UniverseEntry], listing: [ListedCompany], year: Int = EdgarDeepSync.latestCompleteYear(),
                    progress: @Sendable @escaping (Int, Int) -> Void) async throws -> [UniverseEntry] {
        guard configured else {
            throw ProviderError.missingConfiguration("SEC contact e-mail (required by the SEC for EDGAR access)")
        }
        var byYear: [Int: [Int: AnnualFinancials]] = [year: [:], year - 1: [:]]   // year -> cik -> financials
        let total = Self.requestCount
        var done = 0

        for y in [year, year - 1] {
            for concept in Self.concepts {
                var filled: Set<Int> = []
                for tag in concept.tags {
                    try Task.checkCancellation()
                    let period = concept.instant ? "CY\(y)Q4I" : "CY\(y)"
                    let values = (try? await frame(tag: tag, unit: concept.unit, period: period)) ?? [:]
                    for (cik, v) in values where !filled.contains(cik) {
                        byYear[y, default: [:]][cik, default: AnnualFinancials(fiscalYear: y)][keyPath: concept.path] = v
                        filled.insert(cik)
                    }
                    done += 1
                    progress(done, total)
                }
            }
        }

        let cikByTicker = Dictionary(listing.map { ($0.ticker.uppercased(), $0.cik) }, uniquingKeysWith: { a, _ in a })
        return universe.map { entry in
            guard let cik = cikByTicker[entry.ticker.uppercased().replacingOccurrences(of: ".", with: "-")],
                  let current = byYear[year]?[cik] else { return entry }
            var years = [current]
            if let prior = byYear[year - 1]?[cik] { years.insert(prior, at: 0) }
            let mc = entry.value(.marketCap).map { $0 * 1_000_000 }
            var e = entry
            for (k, v) in FundamentalsCalculator.derivedValues(years, marketCapUSD: mc) { e.values[k] = v }
            return e
        }
    }

    /// cik -> value for one XBRL concept and calendar period.
    func frame(tag: String, unit: String, period: String) async throws -> [Int: Double] {
        let url = URL(string: "https://data.sec.gov/api/xbrl/frames/us-gaap/\(tag)/\(unit)/\(period).json")!
        let obj = try await http.getJSONObject(url)
        return Self.parseFrame(obj)
    }

    static func parseFrame(_ obj: Any) -> [Int: Double] {
        guard let root = obj as? [String: Any], let data = root["data"] as? [[String: Any]] else { return [:] }
        var out: [Int: Double] = [:]
        for row in data {
            guard let cik = (row["cik"] as? NSNumber)?.intValue ?? (row["cik"] as? Int), let v = row.double("val") else { continue }
            out[cik] = v
        }
        return out
    }
}

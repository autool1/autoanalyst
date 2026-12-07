import Foundation

// MARK: - Search & identity

public struct SymbolMatch: Hashable, Codable, Identifiable, Sendable {
    public var id: String { ticker }
    public let ticker: String
    public let name: String
    public let type: String?
    public let exchange: String?

    public init(ticker: String, name: String, type: String? = nil, exchange: String? = nil) {
        self.ticker = ticker
        self.name = name
        self.type = type
        self.exchange = exchange
    }
}

public struct CompanyProfile: Codable, Hashable, Sendable {
    public let ticker: String
    public var name: String
    public var exchange: String?
    public var country: String?
    public var currency: String?
    /// Finnhub's industry classification (about 40 buckets), used as "sector" in the screener.
    public var sector: String?
    public var industry: String?
    public var ipoDate: String?
    /// Millions of `currency`.
    public var marketCapMillions: Double?
    /// Millions of shares.
    public var sharesOutstandingMillions: Double?
    public var logoURL: URL?
    public var website: URL?
    public var description: String?

    public init(ticker: String, name: String, exchange: String? = nil, country: String? = nil,
                currency: String? = nil, sector: String? = nil, industry: String? = nil,
                ipoDate: String? = nil, marketCapMillions: Double? = nil,
                sharesOutstandingMillions: Double? = nil, logoURL: URL? = nil,
                website: URL? = nil, description: String? = nil) {
        self.ticker = ticker
        self.name = name
        self.exchange = exchange
        self.country = country
        self.currency = currency
        self.sector = sector
        self.industry = industry
        self.ipoDate = ipoDate
        self.marketCapMillions = marketCapMillions
        self.sharesOutstandingMillions = sharesOutstandingMillions
        self.logoURL = logoURL
        self.website = website
        self.description = description
    }
}

// MARK: - Prices

public struct Quote: Codable, Hashable, Sendable {
    public let price: Double
    public let change: Double?
    public let percentChange: Double?
    public let high: Double?
    public let low: Double?
    public let open: Double?
    public let previousClose: Double?
    public let timestamp: Date?

    public init(price: Double, change: Double? = nil, percentChange: Double? = nil, high: Double? = nil,
                low: Double? = nil, open: Double? = nil, previousClose: Double? = nil, timestamp: Date? = nil) {
        self.price = price
        self.change = change
        self.percentChange = percentChange
        self.high = high
        self.low = low
        self.open = open
        self.previousClose = previousClose
        self.timestamp = timestamp
    }
}

public struct PriceBar: Codable, Hashable, Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    public let open: Double
    public let high: Double
    public let low: Double
    public let close: Double
    public let volume: Double

    public init(date: Date, open: Double, high: Double, low: Double, close: Double, volume: Double) {
        self.date = date
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = volume
    }
}

public enum ChartRange: String, CaseIterable, Codable, Sendable, Identifiable {
    case oneMonth = "1M", threeMonths = "3M", sixMonths = "6M", ytd = "YTD"
    case oneYear = "1Y", threeYears = "3Y", fiveYears = "5Y", max = "Max"

    public var id: String { rawValue }

    public func startDate(from now: Date = Date()) -> Date {
        let cal = Calendar(identifier: .gregorian)
        switch self {
        case .oneMonth: return cal.date(byAdding: .month, value: -1, to: now)!
        case .threeMonths: return cal.date(byAdding: .month, value: -3, to: now)!
        case .sixMonths: return cal.date(byAdding: .month, value: -6, to: now)!
        case .ytd: return cal.date(from: cal.dateComponents([.year], from: now))!
        case .oneYear: return cal.date(byAdding: .year, value: -1, to: now)!
        case .threeYears: return cal.date(byAdding: .year, value: -3, to: now)!
        case .fiveYears: return cal.date(byAdding: .year, value: -5, to: now)!
        case .max: return cal.date(byAdding: .year, value: -30, to: now)!
        }
    }
}

// MARK: - News, filings, ownership

public struct NewsItem: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let headline: String
    public let summary: String?
    public let source: String?
    public let url: URL?
    public let date: Date
    public let imageURL: URL?

    public init(id: String, headline: String, summary: String?, source: String?, url: URL?, date: Date, imageURL: URL? = nil) {
        self.id = id
        self.headline = headline
        self.summary = summary
        self.source = source
        self.url = url
        self.date = date
        self.imageURL = imageURL
    }
}

public struct Filing: Codable, Hashable, Sendable, Identifiable {
    public var id: String { accessionNumber }
    public let accessionNumber: String
    public let form: String
    public let filedAt: Date
    public let reportDate: String?
    public let description: String?
    /// 8-K item codes, e.g. "2.02,9.01".
    public let items: String?
    public let documentURL: URL?
    public let indexURL: URL?

    public init(accessionNumber: String, form: String, filedAt: Date, reportDate: String?, description: String?,
                items: String?, documentURL: URL?, indexURL: URL?) {
        self.accessionNumber = accessionNumber
        self.form = form
        self.filedAt = filedAt
        self.reportDate = reportDate
        self.description = description
        self.items = items
        self.documentURL = documentURL
        self.indexURL = indexURL
    }

    public var category: FilingCategory { FilingCategory(form: form, items: items) }
}

public enum FilingCategory: String, Codable, Sendable, CaseIterable {
    case periodic = "Annual & quarterly reports"
    case pressRelease = "Press releases (8-K)"
    case ownership = "Major holders (13D/13G)"
    case insider = "Insider filings (Forms 3/4/5)"
    case proxy = "Proxy & governance"
    case other = "Other"

    public init(form: String, items: String?) {
        let f = form.uppercased()
        switch f {
        case "10-K", "10-Q", "20-F", "40-F", "10-K/A", "10-Q/A", "6-K":
            self = .periodic
        case "8-K", "8-K/A":
            self = .pressRelease
        case _ where f.contains("13D") || f.contains("13G"):
            self = .ownership
        case "3", "4", "5", "3/A", "4/A", "5/A":
            self = .insider
        case "DEF 14A", "DEFA14A", "PRE 14A", "DEF 14C":
            self = .proxy
        default:
            self = .other
        }
    }
}

public struct InsiderTransaction: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(name)-\(transactionDate)-\(change)-\(code)" }
    public let name: String
    /// Shares held after the transaction.
    public let sharesAfter: Double?
    /// Positive = acquired, negative = disposed.
    public let change: Double
    public let transactionDate: String
    public let price: Double?
    /// SEC transaction code: P = open-market purchase, S = sale, A = award, M = option exercise, ...
    public let code: String

    public init(name: String, sharesAfter: Double?, change: Double, transactionDate: String, price: Double?, code: String) {
        self.name = name
        self.sharesAfter = sharesAfter
        self.change = change
        self.transactionDate = transactionDate
        self.price = price
        self.code = code
    }

    public var codeDescription: String {
        switch code {
        case "P": return "Open-market buy"
        case "S": return "Open-market sale"
        case "A": return "Grant / award"
        case "M": return "Option exercise"
        case "F": return "Tax withholding"
        case "G": return "Gift"
        case "D": return "Disposition to issuer"
        case "C": return "Conversion"
        default: return code
        }
    }
}

// MARK: - Analysts (display-only, never screenable)

public struct RecommendationTrend: Codable, Hashable, Sendable, Identifiable {
    public var id: String { period }
    public let period: String
    public let strongBuy: Int
    public let buy: Int
    public let hold: Int
    public let sell: Int
    public let strongSell: Int

    public init(period: String, strongBuy: Int, buy: Int, hold: Int, sell: Int, strongSell: Int) {
        self.period = period
        self.strongBuy = strongBuy
        self.buy = buy
        self.hold = hold
        self.sell = sell
        self.strongSell = strongSell
    }

    public var total: Int { strongBuy + buy + hold + sell + strongSell }

    /// 1 = strong buy … 5 = strong sell.
    public var meanScore: Double? {
        guard total > 0 else { return nil }
        let s = Double(strongBuy * 1 + buy * 2 + hold * 3 + sell * 4 + strongSell * 5)
        return s / Double(total)
    }
}

public struct PriceTarget: Codable, Hashable, Sendable {
    public let high: Double?
    public let low: Double?
    public let mean: Double?
    public let median: Double?
    public let lastUpdated: String?

    public init(high: Double?, low: Double?, mean: Double?, median: Double?, lastUpdated: String?) {
        self.high = high
        self.low = low
        self.mean = mean
        self.median = median
        self.lastUpdated = lastUpdated
    }
}

public struct RatingChange: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(firm)-\(date.timeIntervalSince1970)" }
    public let firm: String
    public let fromGrade: String?
    public let toGrade: String?
    public let action: String?
    public let date: Date

    public init(firm: String, fromGrade: String?, toGrade: String?, action: String?, date: Date) {
        self.firm = firm
        self.fromGrade = fromGrade
        self.toGrade = toGrade
        self.action = action
        self.date = date
    }
}

public struct EarningsSurprise: Codable, Hashable, Sendable, Identifiable {
    public var id: String { period }
    public let period: String
    public let actual: Double?
    public let estimate: Double?
    public let surprisePercent: Double?

    public init(period: String, actual: Double?, estimate: Double?, surprisePercent: Double?) {
        self.period = period
        self.actual = actual
        self.estimate = estimate
        self.surprisePercent = surprisePercent
    }
}

public struct AnalystSummary: Codable, Hashable, Sendable {
    public var trends: [RecommendationTrend]
    public var priceTarget: PriceTarget?
    public var ratingChanges: [RatingChange]
    public var earnings: [EarningsSurprise]
    /// Explains which pieces were unavailable on the current data plan.
    public var notes: [String]

    public init(trends: [RecommendationTrend] = [], priceTarget: PriceTarget? = nil,
                ratingChanges: [RatingChange] = [], earnings: [EarningsSurprise] = [], notes: [String] = []) {
        self.trends = trends
        self.priceTarget = priceTarget
        self.ratingChanges = ratingChanges
        self.earnings = earnings
        self.notes = notes
    }
}

// MARK: - Financial statements (from SEC XBRL company facts)

public struct AnnualFinancials: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { fiscalYear }
    public let fiscalYear: Int
    public var revenue: Double?
    public var grossProfit: Double?
    public var operatingIncome: Double?
    public var netIncome: Double?
    public var epsDiluted: Double?
    public var operatingCashFlow: Double?
    public var capex: Double?
    public var totalAssets: Double?
    public var totalLiabilities: Double?
    public var currentAssets: Double?
    public var currentLiabilities: Double?
    public var equity: Double?
    public var cash: Double?
    public var longTermDebt: Double?
    public var retainedEarnings: Double?
    public var sharesOutstanding: Double?
    public var dividendsPaid: Double?
    public var buybacks: Double?
    public var researchAndDevelopment: Double?
    public var stockBasedComp: Double?
    /// Declared (or paid) dividends per common share for the fiscal year.
    public var dividendsPerShare: Double?
    /// Reporting currency (nil = USD). IFRS filers (20-F) often report in EUR, JPY, etc.
    public var currency: String?
    // Lines used by accounting-quality and capital-allocation analysis.
    public var receivables: Double?
    public var inventory: Double?
    public var costOfRevenue: Double?
    public var sga: Double?
    public var depreciation: Double?
    public var ppeNet: Double?
    public var goodwill: Double?
    public var acquisitions: Double?
    public var interestExpense: Double?
    public var incomeTax: Double?
    public var pretaxIncome: Double?

    public init(fiscalYear: Int) { self.fiscalYear = fiscalYear }

    public var freeCashFlow: Double? {
        guard let ocf = operatingCashFlow else { return nil }
        return ocf - abs(capex ?? 0)
    }
}

// MARK: - Macro

public struct MacroObservation: Codable, Hashable, Sendable {
    public let seriesID: String
    public let date: String
    public let value: Double

    public init(seriesID: String, date: String, value: Double) {
        self.seriesID = seriesID
        self.date = date
        self.value = value
    }
}

// MARK: - Screener universe

/// One company's row in the locally cached screening universe.
public struct UniverseEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: String { ticker }
    public let ticker: String
    public var name: String
    public var sector: String?
    public var country: String?
    public var exchange: String?
    /// Values keyed by `ParameterID.rawValue`, already normalised (see `ParameterRegistry`).
    public var values: [String: Double]
    public var updatedAt: Date

    public init(ticker: String, name: String, sector: String? = nil, country: String? = nil,
                exchange: String? = nil, values: [String: Double] = [:], updatedAt: Date = Date()) {
        self.ticker = ticker
        self.name = name
        self.sector = sector
        self.country = country
        self.exchange = exchange
        self.values = values
        self.updatedAt = updatedAt
    }

    public func value(_ id: ParameterID) -> Double? { values[id.rawValue] }
}

import Foundation

/// Company-level market data: search, profile, quote, metrics, news, analysts, insiders.
public protocol MarketDataProvider: Sendable {
    var name: String { get }
    func search(_ query: String) async throws -> [SymbolMatch]
    func profile(_ ticker: String) async throws -> CompanyProfile
    func quote(_ ticker: String) async throws -> Quote
    /// Raw provider metric dictionary; normalise with `ParameterRegistry.normalize`.
    func rawMetrics(_ ticker: String) async throws -> [String: Double]
    func news(_ ticker: String, days: Int) async throws -> [NewsItem]
    func analystSummary(_ ticker: String) async throws -> AnalystSummary
    func peers(_ ticker: String) async throws -> [String]
    func insiderTransactions(_ ticker: String) async throws -> [InsiderTransaction]
}

public protocol PriceHistoryProvider: Sendable {
    var name: String { get }
    func history(_ ticker: String, from: Date, to: Date) async throws -> [PriceBar]
}

public struct ListedCompany: Codable, Hashable, Sendable {
    public let cik: Int
    public let name: String
    public let ticker: String
    public let exchange: String?

    public init(cik: Int, name: String, ticker: String, exchange: String?) {
        self.cik = cik
        self.name = name
        self.ticker = ticker
        self.exchange = exchange
    }
}

/// Regulatory filings and as-reported financials.
public protocol FilingsProvider: Sendable {
    /// All listed US companies, roughly ordered by size (SEC's own ordering).
    func listedCompanies() async throws -> [ListedCompany]
    func filings(_ ticker: String, limit: Int) async throws -> [Filing]
    /// The newest filings that satisfy `matching`, up to `limit`, looking as far back as needed rather than
    /// within the newest `limit` filings: use it to find a particular kind of report.
    func filings(_ ticker: String, limit: Int, matching: (Filing) -> Bool) async throws -> [Filing]
    func annualFinancials(_ ticker: String) async throws -> [AnnualFinancials]
    /// Line items reported in one 10-Q / 10-K, with prior-year comparables and history.
    func filingNumbers(_ ticker: String, filing: Filing) async throws -> FilingNumbers?
    /// The filing's text split into sections (Items for 10-K/10-Q; exhibits such as EX-99.1 for 8-K).
    func filingDocument(_ ticker: String, filing: Filing) async throws -> FilingDocument
}

public extension FilingsProvider {
    func filings(_ ticker: String, limit: Int, matching: (Filing) -> Bool) async throws -> [Filing] {
        Array(try await filings(ticker, limit: 1_000).filter(matching).prefix(limit))
    }
}

public protocol MacroProvider: Sendable {
    func latest(_ series: MacroSeries) async throws -> MacroObservation
    /// Raw observations of any FRED series id since `from`, oldest first.
    func observations(_ fredID: String, from: Date) async throws -> [MacroObservation]
}

public extension MacroProvider {
    /// History of a known series with its transform applied (CPI as YoY %, payrolls as monthly change).
    func history(_ series: MacroSeries, from: Date) async throws -> [MacroObservation] {
        let lookback: TimeInterval = series.transform == .level ? 0 : 400 * 86_400
        let raw = try await observations(series.fredID, from: from.addingTimeInterval(-lookback))
        let fromString = DateFormats.ymd.string(from: from)
        switch series.transform {
        case .level:
            return raw
        case .yoyPercent:
            guard raw.count > 12 else { return [] }
            return (12..<raw.count).map { i in
                MacroObservation(seriesID: series.fredID, date: raw[i].date, value: (raw[i].value / raw[i - 12].value - 1) * 100)
            }.filter { $0.date >= fromString }
        case .monthlyChange:
            guard raw.count > 1 else { return [] }
            return (1..<raw.count).map { i in
                MacroObservation(seriesID: series.fredID, date: raw[i].date, value: raw[i].value - raw[i - 1].value)
            }.filter { $0.date >= fromString }
        }
    }
}

/// Tries each price source in turn: e.g. Tiingo (if a key is set), then Stooq, then Finnhub.
public struct FallbackPriceHistory: PriceHistoryProvider {
    public let sources: [any PriceHistoryProvider]
    public var name: String { sources.map(\.name).joined(separator: " → ") }

    public init(_ sources: [any PriceHistoryProvider]) { self.sources = sources }

    public func history(_ ticker: String, from: Date, to: Date) async throws -> [PriceBar] {
        var lastError: Error = ProviderError.notFound("price history for \(ticker)")
        for s in sources {
            do {
                let bars = try await s.history(ticker, from: from, to: to)
                if !bars.isEmpty { return bars }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

import Foundation

/// Finnhub (https://finnhub.io). The free tier covers search, profile, quote, basic financials,
/// company news, recommendation trends, earnings surprises, peers and insider transactions.
/// Price targets, upgrades/downgrades, estimates and candles are premium: those calls
/// fail softly with `ProviderError.notOnPlan` and the UI explains it.
public struct FinnhubProvider: MarketDataProvider, PriceHistoryProvider {
    public let name = "Finnhub"
    private let apiKey: String
    private let http: HTTPClient
    private static let base = "https://finnhub.io/api/v1"

    /// Free tier allows 60 calls/minute; we stay a little under.
    public static let sharedLimiter = RateLimiter(maxRequests: 55, per: 60)

    /// "US" limits search to US listings; nil searches every exchange.
    public var searchExchange: String?

    public init(apiKey: String, limiter: RateLimiter = FinnhubProvider.sharedLimiter, searchExchange: String? = "US",
                cache: ResponseCache? = nil) {
        self.apiKey = apiKey
        self.searchExchange = searchExchange
        self.http = HTTPClient(limiter: limiter, defaultHeaders: ["X-Finnhub-Token": apiKey],
                               cache: cache, cacheTTL: CachePolicy.finnhub)
    }

    private func url(_ path: String, _ q: [String: String] = [:]) throws -> URL {
        guard !apiKey.isEmpty else { throw ProviderError.missingAPIKey("Finnhub") }
        return URL.make(Self.base, path, q)
    }

    // MARK: Search & profile

    struct SearchResponse: Decodable {
        struct Item: Decodable { let description: String; let displaySymbol: String; let symbol: String; let type: String? }
        let result: [Item]
    }

    public func search(_ query: String) async throws -> [SymbolMatch] {
        var q = ["q": query]
        if let searchExchange { q["exchange"] = searchExchange }
        let r = try await http.getJSON(try url("/search", q), as: SearchResponse.self)
        return r.result
            .filter { $0.type == nil || $0.type == "Common Stock" || $0.type == "ADR" || $0.type?.isEmpty == true }
            .map { SymbolMatch(ticker: $0.symbol, name: $0.description.capitalized, type: $0.type,
                               exchange: $0.symbol.contains(".") && searchExchange == nil ? String($0.symbol.split(separator: ".").last ?? "") : "US") }
    }

    struct Profile2: Decodable {
        let country: String?; let currency: String?; let exchange: String?; let finnhubIndustry: String?
        let ipo: String?; let logo: String?; let marketCapitalization: Double?; let name: String?
        let shareOutstanding: Double?; let ticker: String?; let weburl: String?
    }

    public func profile(_ ticker: String) async throws -> CompanyProfile {
        let p = try await http.getJSON(try url("/stock/profile2", ["symbol": ticker]), as: Profile2.self)
        guard let name = p.name, !name.isEmpty else { throw ProviderError.notFound(ticker) }
        return CompanyProfile(ticker: p.ticker ?? ticker, name: name, exchange: Self.shortExchange(p.exchange),
                              country: p.country, currency: p.currency, sector: p.finnhubIndustry,
                              industry: p.finnhubIndustry, ipoDate: p.ipo,
                              marketCapMillions: p.marketCapitalization, sharesOutstandingMillions: p.shareOutstanding,
                              logoURL: p.logo.flatMap(URL.init(string:)), website: p.weburl.flatMap(URL.init(string:)))
    }

    static func shortExchange(_ s: String?) -> String? {
        guard let s else { return nil }
        let u = s.uppercased()
        if u.contains("NASDAQ") { return "NASDAQ" }
        if u.contains("NEW YORK") || u.contains("NYSE") { return "NYSE" }
        return s
    }

    // MARK: Quote & metrics

    struct QuoteDTO: Decodable { let c: Double?; let d: Double?; let dp: Double?; let h: Double?; let l: Double?; let o: Double?; let pc: Double?; let t: Double? }

    public func quote(_ ticker: String) async throws -> Quote {
        let q = try await http.getJSON(try url("/quote", ["symbol": ticker]), as: QuoteDTO.self)
        guard let c = q.c, c > 0 else { throw ProviderError.notFound("quote for \(ticker)") }
        return Quote(price: c, change: q.d, percentChange: q.dp, high: q.h, low: q.l, open: q.o,
                     previousClose: q.pc, timestamp: q.t.map { Date(timeIntervalSince1970: $0) })
    }

    public func rawMetrics(_ ticker: String) async throws -> [String: Double] {
        let obj = try await http.getJSONObject(try url("/stock/metric", ["symbol": ticker, "metric": "all"]))
        guard let root = obj as? [String: Any], let metric = root["metric"] as? [String: Any] else {
            throw ProviderError.decoding("metric")
        }
        var out: [String: Double] = [:]
        for (k, _) in metric { if let v = metric.double(k) { out[k] = v } }
        return out
    }

    // MARK: News

    struct NewsDTO: Decodable {
        let id: Int?; let datetime: Double; let headline: String; let summary: String?
        let source: String?; let url: String?; let image: String?
    }

    public func news(_ ticker: String, days: Int) async throws -> [NewsItem] {
        let to = Date()
        let from = Calendar.current.date(byAdding: .day, value: -days, to: to)!
        let items = try await http.getJSON(try url("/company-news", ["symbol": ticker,
                                                                    "from": DateFormats.ymd.string(from: from),
                                                                    "to": DateFormats.ymd.string(from: to)]),
                                           as: [NewsDTO].self)
        return items.map {
            NewsItem(id: $0.id.map(String.init) ?? "\($0.datetime)-\($0.headline.hashValue)",
                     headline: $0.headline, summary: $0.summary, source: $0.source,
                     url: $0.url.flatMap(URL.init(string:)), date: Date(timeIntervalSince1970: $0.datetime),
                     imageURL: $0.image.flatMap { $0.isEmpty ? nil : URL(string: $0) })
        }.sorted { $0.date > $1.date }
    }

    // MARK: Analysts (display-only)

    struct RecDTO: Decodable { let period: String; let strongBuy: Int?; let buy: Int?; let hold: Int?; let sell: Int?; let strongSell: Int? }
    struct TargetDTO: Decodable { let targetHigh: Double?; let targetLow: Double?; let targetMean: Double?; let targetMedian: Double?; let lastUpdated: String? }
    struct GradeDTO: Decodable { let company: String?; let fromGrade: String?; let toGrade: String?; let action: String?; let gradeTime: Double? }
    struct EarnDTO: Decodable { let period: String?; let actual: Double?; let estimate: Double?; let surprisePercent: Double? }

    public func analystSummary(_ ticker: String) async throws -> AnalystSummary {
        let recURL = try url("/stock/recommendation", ["symbol": ticker])
        let targetURL = try url("/stock/price-target", ["symbol": ticker])
        let gradesURL = try url("/stock/upgrade-downgrade", ["symbol": ticker])
        let earnURL = try url("/stock/earnings", ["symbol": ticker])
        async let recs = http.getJSON(recURL, as: [RecDTO].self)
        async let target = http.getJSON(targetURL, as: TargetDTO.self)
        async let grades = http.getJSON(gradesURL, as: [GradeDTO].self)
        async let earnings = http.getJSON(earnURL, as: [EarnDTO].self)

        var summary = AnalystSummary()
        do {
            summary.trends = try await recs.map {
                RecommendationTrend(period: $0.period, strongBuy: $0.strongBuy ?? 0, buy: $0.buy ?? 0,
                                    hold: $0.hold ?? 0, sell: $0.sell ?? 0, strongSell: $0.strongSell ?? 0)
            }.sorted { $0.period < $1.period }
        } catch { summary.notes.append("Recommendation trends unavailable: \(error.localizedDescription)") }

        do {
            let t = try await target
            if t.targetMean != nil || t.targetHigh != nil {
                summary.priceTarget = PriceTarget(high: t.targetHigh, low: t.targetLow, mean: t.targetMean,
                                                  median: t.targetMedian, lastUpdated: t.lastUpdated)
            }
        } catch ProviderError.notOnPlan {
            summary.notes.append("Price targets need a Finnhub premium plan.")
        } catch { summary.notes.append("Price targets unavailable.") }

        do {
            summary.ratingChanges = try await grades.prefix(50).compactMap { g in
                guard let firm = g.company, let t = g.gradeTime else { return nil }
                return RatingChange(firm: firm, fromGrade: g.fromGrade, toGrade: g.toGrade, action: g.action,
                                    date: Date(timeIntervalSince1970: t))
            }
        } catch ProviderError.notOnPlan {
            summary.notes.append("Upgrade/downgrade history needs a Finnhub premium plan.")
        } catch { summary.notes.append("Upgrade/downgrade history unavailable.") }

        do {
            summary.earnings = try await earnings.compactMap { e in
                guard let p = e.period else { return nil }
                return EarningsSurprise(period: p, actual: e.actual, estimate: e.estimate, surprisePercent: e.surprisePercent)
            }.sorted { $0.period < $1.period }
        } catch { summary.notes.append("Earnings history unavailable.") }

        return summary
    }

    // MARK: Peers & insiders

    public func peers(_ ticker: String) async throws -> [String] {
        try await http.getJSON(try url("/stock/peers", ["symbol": ticker]), as: [String].self).filter { $0 != ticker }
    }

    struct InsiderResponse: Decodable {
        struct Item: Decodable {
            let name: String?; let share: Double?; let change: Double?; let transactionDate: String?
            let transactionPrice: Double?; let transactionCode: String?
        }
        let data: [Item]
    }

    public func insiderTransactions(_ ticker: String) async throws -> [InsiderTransaction] {
        let r = try await http.getJSON(try url("/stock/insider-transactions", ["symbol": ticker]), as: InsiderResponse.self)
        return r.data.prefix(200).compactMap { i in
            guard let name = i.name, let change = i.change, let date = i.transactionDate else { return nil }
            return InsiderTransaction(name: name, sharesAfter: i.share, change: change, transactionDate: date,
                                      price: i.transactionPrice, code: i.transactionCode ?? "?")
        }
    }

    // MARK: Candles (premium on current Finnhub plans; kept as the last fallback)

    struct CandleDTO: Decodable { let c: [Double]?; let h: [Double]?; let l: [Double]?; let o: [Double]?; let t: [Double]?; let v: [Double]?; let s: String }

    public func history(_ ticker: String, from: Date, to: Date) async throws -> [PriceBar] {
        let r = try await http.getJSON(try url("/stock/candle", ["symbol": ticker, "resolution": "D",
                                                                 "from": String(Int(from.timeIntervalSince1970)),
                                                                 "to": String(Int(to.timeIntervalSince1970))]),
                                       as: CandleDTO.self)
        guard r.s == "ok", let t = r.t, let c = r.c, let o = r.o, let h = r.h, let l = r.l else { return [] }
        let v = r.v ?? Array(repeating: 0, count: t.count)
        return t.indices.map { i in
            PriceBar(date: Date(timeIntervalSince1970: t[i]), open: o[i], high: h[i], low: l[i], close: c[i], volume: v[i])
        }
    }
}

// MARK: - Earnings calendar (free tier)

extension FinnhubProvider: EarningsCalendarProvider {
    struct EarningsCalendarResponse: Decodable {
        struct Item: Decodable {
            let date: String?; let epsActual: Double?; let epsEstimate: Double?; let hour: String?
            let quarter: Int?; let year: Int?; let symbol: String?
        }
        let earningsCalendar: [Item]?
    }

    public func earningsCalendar(from: Date, to: Date, ticker: String?) async throws -> [CalendarEvent] {
        var q = ["from": DateFormats.ymd.string(from: from), "to": DateFormats.ymd.string(from: to)]
        if let ticker { q["symbol"] = ticker }
        let r = try await http.getJSON(try url("/calendar/earnings", q), as: EarningsCalendarResponse.self)
        return (r.earningsCalendar ?? []).compactMap { i in
            guard let d = i.date, let s = i.symbol else { return nil }
            let timing: String
            switch i.hour?.lowercased() {
            case "bmo": timing = "Before market open"
            case "amc": timing = "After market close"
            case "dmh": timing = "During market hours"
            default: timing = "Time not announced"
            }
            let period = [i.quarter.map { "Q\($0)" }, i.year.map(String.init)].compactMap { $0 }.joined(separator: " ")
            return CalendarEvent(kind: .earnings, date: d, ticker: s, title: "\(s) earnings" + (period.isEmpty ? "" : " (\(period))"),
                                 detail: timing, epsEstimate: i.epsEstimate, epsActual: i.epsActual)
        }
    }
}


// MARK: - Exchange symbol lists

extension FinnhubProvider: ExchangeListingProvider {
    struct SymbolDTO: Decodable { let symbol: String; let description: String?; let type: String?; let mic: String? }

    public func listedSymbols(exchange: String) async throws -> [ListedCompany] {
        let list = try await http.getJSON(try url("/stock/symbol", ["exchange": exchange]), as: [SymbolDTO].self)
        return list
            .filter { ($0.type ?? "").localizedCaseInsensitiveContains("common stock") || $0.type == "EQS" }
            .map { ListedCompany(cik: 0, name: ($0.description ?? $0.symbol).capitalized, ticker: $0.symbol, exchange: exchange) }
    }
}

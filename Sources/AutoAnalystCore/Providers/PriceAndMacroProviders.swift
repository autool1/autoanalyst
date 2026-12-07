import Foundation

// MARK: - Tiingo (free key: daily EOD history, adjusted)

public struct TiingoProvider: PriceHistoryProvider {
    public let name = "Tiingo"
    private let apiKey: String
    private let http: HTTPClient

    public init(apiKey: String, cache: ResponseCache? = nil) {
        self.apiKey = apiKey
        self.http = HTTPClient(limiter: RateLimiter(maxRequests: 40, per: 60), cache: cache, cacheTTL: CachePolicy.prices)
    }

    struct Bar: Decodable {
        let date: String
        let adjOpen: Double?; let adjHigh: Double?; let adjLow: Double?; let adjClose: Double?; let adjVolume: Double?
        let open: Double; let high: Double; let low: Double; let close: Double; let volume: Double?
    }

    public func history(_ ticker: String, from: Date, to: Date) async throws -> [PriceBar] {
        guard !apiKey.isEmpty else { throw ProviderError.missingAPIKey("Tiingo") }
        let symbol = ticker.lowercased().replacingOccurrences(of: ".", with: "-")
        let url = URL.make("https://api.tiingo.com", "/tiingo/daily/\(symbol)/prices",
                           ["startDate": DateFormats.ymd.string(from: from), "endDate": DateFormats.ymd.string(from: to)])
        let bars = try await http.getJSON(url, as: [Bar].self, headers: ["Authorization": "Token \(apiKey)"])
        return bars.compactMap { b in
            guard let d = DateFormats.iso8601(b.date) ?? DateFormats.ymd.date(from: String(b.date.prefix(10))) else { return nil }
            return PriceBar(date: d, open: b.adjOpen ?? b.open, high: b.adjHigh ?? b.high, low: b.adjLow ?? b.low,
                            close: b.adjClose ?? b.close, volume: b.adjVolume ?? b.volume ?? 0)
        }
    }
}

// MARK: - Stooq (no key, daily CSV; best-effort)

public struct StooqProvider: PriceHistoryProvider {
    public let name = "Stooq"
    private let http: HTTPClient

    public init(cache: ResponseCache? = nil) {
        self.http = HTTPClient(limiter: RateLimiter(maxRequests: 20, per: 60), cache: cache, cacheTTL: CachePolicy.prices)
    }

    /// Finnhub-style exchange suffixes → Stooq market codes. Unknown or no suffix = US (where "." marks a share class).
    static let suffixMap: [String: String] = ["L": "uk", "DE": "de", "F": "de", "T": "jp", "HK": "hk", "WA": "pl", "PA": "fr",
                                              "BD": "hu", "MI": "it", "AS": "nl", "MC": "es"]

    static func stooqSymbol(_ ticker: String) -> String {
        let t = ticker.lowercased()
        if let dot = t.lastIndex(of: ".") {
            let suffix = String(t[t.index(after: dot)...]).uppercased()
            if let market = suffixMap[suffix] { return String(t[..<dot]) + "." + market }
        }
        return t.replacingOccurrences(of: ".", with: "-") + ".us"
    }

    public func history(_ ticker: String, from: Date, to: Date) async throws -> [PriceBar] {
        let symbol = Self.stooqSymbol(ticker)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        f.timeZone = TimeZone(identifier: "UTC")
        let url = URL.make("https://stooq.com", "/q/d/l/", ["s": symbol, "i": "d",
                                                           "d1": f.string(from: from), "d2": f.string(from: to)])
        let data = try await http.get(url)
        guard let csv = String(data: data, encoding: .utf8) else { throw ProviderError.decoding("Stooq CSV") }
        return Self.parseCSV(csv)
    }

    static func parseCSV(_ csv: String) -> [PriceBar] {
        var bars: [PriceBar] = []
        for line in csv.split(whereSeparator: \.isNewline).dropFirst() {
            let c = line.split(separator: ",")
            guard c.count >= 5, let d = DateFormats.ymd.date(from: String(c[0])),
                  let o = Double(c[1]), let h = Double(c[2]), let l = Double(c[3]), let cl = Double(c[4]) else { continue }
            let v = c.count > 5 ? Double(c[5]) ?? 0 : 0
            bars.append(PriceBar(date: d, open: o, high: h, low: l, close: cl, volume: v))
        }
        return bars
    }
}

// MARK: - FRED macro series

public enum MacroTransform: String, Codable, Sendable {
    case level
    /// Year-over-year % change of a monthly index (e.g. CPI).
    case yoyPercent
    /// Month-over-month change of a level (e.g. payrolls, in thousands).
    case monthlyChange
}

/// Macro series used as baselines in the Hypothesis Creator.
public enum MacroSeries: String, CaseIterable, Codable, Sendable, Identifiable {
    case fedFunds, treasury3M, treasury10Y, treasury2Y, curve2s10s, cpiInflation, unemployment, payrolls
    case realGDPGrowth, wtiOil, natGas, copper, vix, highYieldSpread, dollarIndex

    public var id: String { rawValue }

    public var fredID: String {
        switch self {
        case .fedFunds: return "DFF"
        case .treasury10Y: return "DGS10"
        case .treasury2Y: return "DGS2"
        case .treasury3M: return "DGS3MO"
        case .curve2s10s: return "T10Y2Y"
        case .cpiInflation: return "CPIAUCSL"
        case .unemployment: return "UNRATE"
        case .payrolls: return "PAYEMS"
        case .realGDPGrowth: return "A191RL1Q225SBEA"
        case .wtiOil: return "DCOILWTICO"
        case .natGas: return "DHHNGSP"
        case .copper: return "PCOPPUSDM"
        case .vix: return "VIXCLS"
        case .highYieldSpread: return "BAMLH0A0HYM2"
        case .dollarIndex: return "DTWEXBGS"
        }
    }

    public var transform: MacroTransform {
        switch self {
        case .cpiInflation: return .yoyPercent
        case .payrolls: return .monthlyChange
        default: return .level
        }
    }
}

public struct FREDProvider: MacroProvider {
    private let apiKey: String
    private let http: HTTPClient

    public init(apiKey: String, cache: ResponseCache? = nil) {
        self.apiKey = apiKey
        self.http = HTTPClient(limiter: RateLimiter(maxRequests: 100, per: 60), cache: cache, cacheTTL: CachePolicy.fred)
    }

    struct Response: Decodable {
        struct Obs: Decodable { let date: String; let value: String }
        let observations: [Obs]
    }

    public func latest(_ series: MacroSeries) async throws -> MacroObservation {
        guard !apiKey.isEmpty else { throw ProviderError.missingAPIKey("FRED") }
        let limit = series.transform == .yoyPercent ? 14 : (series.transform == .monthlyChange ? 3 : 10)
        let url = URL.make("https://api.stlouisfed.org", "/fred/series/observations",
                           ["series_id": series.fredID, "api_key": apiKey, "file_type": "json",
                            "sort_order": "desc", "limit": String(limit)])
        let r = try await http.getJSON(url, as: Response.self)
        let obs = r.observations.compactMap { o in Double(o.value).map { (o.date, $0) } } // "." = missing
        guard let first = obs.first else { throw ProviderError.notFound(series.fredID) }
        switch series.transform {
        case .level:
            return MacroObservation(seriesID: series.fredID, date: first.0, value: first.1)
        case .yoyPercent:
            guard obs.count >= 13 else { throw ProviderError.notFound("\(series.fredID) history") }
            return MacroObservation(seriesID: series.fredID, date: first.0, value: (first.1 / obs[12].1 - 1) * 100)
        case .monthlyChange:
            guard obs.count >= 2 else { throw ProviderError.notFound("\(series.fredID) history") }
            return MacroObservation(seriesID: series.fredID, date: first.0, value: first.1 - obs[1].1)
        }
    }
}

// MARK: - Release calendar

extension FREDProvider: MacroCalendarProvider {
    struct ReleaseDates: Decodable {
        struct Item: Decodable { let release_id: Int?; let release_name: String?; let date: String? }
        let release_dates: [Item]?
    }

    public func releaseCalendar(from: Date, to: Date) async throws -> [CalendarEvent] {
        guard !apiKey.isEmpty else { throw ProviderError.missingAPIKey("FRED") }
        let url = URL.make("https://api.stlouisfed.org", "/fred/releases/dates",
                           ["api_key": apiKey, "file_type": "json", "realtime_start": DateFormats.ymd.string(from: from),
                            "realtime_end": DateFormats.ymd.string(from: to), "include_release_dates_with_no_data": "true",
                            "sort_order": "asc", "limit": "1000"])
        let r = try await http.getJSON(url, as: ReleaseDates.self)
        var seen = Set<String>()
        return (r.release_dates ?? []).compactMap { i in
            guard let name = i.release_name, let d = i.date, let label = MacroReleases.label(for: name) else { return nil }
            guard seen.insert("\(label)|\(d)").inserted else { return nil }
            return CalendarEvent(kind: .macro, date: d, ticker: nil, title: label, detail: name)
        }
    }
}

extension FREDProvider {
    public func observations(_ fredID: String, from: Date) async throws -> [MacroObservation] {
        guard !apiKey.isEmpty else { throw ProviderError.missingAPIKey("FRED") }
        let url = URL.make("https://api.stlouisfed.org", "/fred/series/observations",
                           ["series_id": fredID, "api_key": apiKey, "file_type": "json", "sort_order": "asc",
                            "observation_start": DateFormats.ymd.string(from: from)])
        let r = try await http.getJSON(url, as: Response.self)
        return r.observations.compactMap { o in Double(o.value).map { MacroObservation(seriesID: fredID, date: o.date, value: $0) } }
    }
}

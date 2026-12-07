import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ProviderError: LocalizedError, Sendable, Equatable {
    case missingAPIKey(String)
    case missingConfiguration(String)
    /// The endpoint exists but the current (free) plan does not include it.
    case notOnPlan(String)
    case http(status: Int, message: String)
    case decoding(String)
    case rateLimited
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let s): return "Missing API key for \(s). Add it in Settings."
        case .missingConfiguration(let s): return "Missing setting: \(s). Add it in Settings."
        case .notOnPlan(let s): return "\(s) is not included in the current data plan."
        case .http(let status, let message): return "HTTP \(status): \(message)"
        case .decoding(let s): return "Could not read the data: \(s)"
        case .rateLimited: return "Rate limit reached. Retrying shortly."
        case .notFound(let s): return "Not found: \(s)"
        }
    }
}

/// Sliding-window limiter: at most `maxRequests` per `interval` seconds.
public actor RateLimiter {
    private let maxRequests: Int
    private let interval: TimeInterval
    private var timestamps: [Date] = []

    public init(maxRequests: Int, per interval: TimeInterval) {
        self.maxRequests = maxRequests
        self.interval = interval
    }

    public func acquire() async {
        while true {
            let now = Date()
            timestamps.removeAll { now.timeIntervalSince($0) >= interval }
            if timestamps.count < maxRequests {
                timestamps.append(now)
                return
            }
            let wait = interval - now.timeIntervalSince(timestamps[0]) + 0.05
            try? await Task.sleep(nanoseconds: UInt64(max(wait, 0.05) * 1_000_000_000))
        }
    }
}

public struct HTTPClient: Sendable {
    public let session: URLSession
    public let limiter: RateLimiter?
    public let defaultHeaders: [String: String]
    /// Optional on-disk cache; responses are cached only when `cacheTTL` returns a lifetime for the URL.
    public let cache: ResponseCache?
    public let cacheTTL: (@Sendable (URL) -> TimeInterval?)?

    public init(session: URLSession = .shared, limiter: RateLimiter? = nil, defaultHeaders: [String: String] = [:],
                cache: ResponseCache? = nil, cacheTTL: (@Sendable (URL) -> TimeInterval?)? = nil) {
        self.session = session
        self.limiter = limiter
        self.defaultHeaders = defaultHeaders
        self.cache = cache
        self.cacheTTL = cacheTTL
    }

    /// GET through the cache (when configured): a fresh copy skips the network; when the network is
    /// unreachable, any cached copy is served.
    public func get(_ url: URL, headers: [String: String] = [:], retries: Int = 2) async throws -> Data {
        guard let cache, let maxAge = cacheTTL?(url) else { return try await fetch(url, headers: headers, retries: retries) }
        let key = ResponseCache.key(for: url)
        if let fresh = await cache.data(for: key, maxAge: maxAge) { return fresh }
        do {
            let data = try await fetch(url, headers: headers, retries: retries)
            await cache.store(data, for: key)
            await cache.noteOnline()
            return data
        } catch let e as URLError where e.meansOffline {
            guard let stale = await cache.data(for: key, maxAge: nil) else { throw e }
            await cache.noteServedStale()
            return stale
        }
    }

    /// Drops a cached response that turned out to be unreadable, so the next call fetches it again.
    private func discardCached(_ url: URL) async {
        guard let cache, cacheTTL?(url) != nil else { return }
        await cache.remove(ResponseCache.key(for: url))
    }

    /// GET with rate limiting and a couple of retries on 429 / transient 5xx.
    private func fetch(_ url: URL, headers: [String: String], retries: Int) async throws -> Data {
        var attempt = 0
        while true {
            if let limiter { await limiter.acquire() }
            var req = URLRequest(url: url)
            req.timeoutInterval = 30
            for (k, v) in defaultHeaders.merging(headers, uniquingKeysWith: { $1 }) { req.setValue(v, forHTTPHeaderField: k) }
            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (status == 429 || (500..<600).contains(status)) && attempt < retries {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 1_000_000_000))
                continue
            }
            switch status {
            case 200..<300:
                return data
            case 429:
                throw ProviderError.rateLimited
            case 401, 403:
                let body = String(data: data, encoding: .utf8) ?? ""
                if body.localizedCaseInsensitiveContains("access") || body.localizedCaseInsensitiveContains("premium")
                    || body.localizedCaseInsensitiveContains("plan") {
                    throw ProviderError.notOnPlan(url.path)
                }
                throw ProviderError.http(status: status, message: String(body.prefix(300)))
            case 404:
                throw ProviderError.notFound(url.path)
            default:
                throw ProviderError.http(status: status, message: String((String(data: data, encoding: .utf8) ?? "").prefix(300)))
            }
        }
    }

    public func getJSON<T: Decodable>(_ url: URL, as type: T.Type, headers: [String: String] = [:],
                                      decoder: JSONDecoder = JSONDecoder()) async throws -> T {
        let data = try await get(url, headers: headers)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            await discardCached(url)
            throw ProviderError.decoding("\(T.self): \(error)")
        }
    }

    public func getJSONObject(_ url: URL, headers: [String: String] = [:]) async throws -> Any {
        let data = try await get(url, headers: headers)
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            await discardCached(url)
            throw ProviderError.decoding("\(url.path): \(error)")
        }
    }
}

public extension URL {
    /// Builds a URL from a base string, path and query items. Crashes only on a programmer error (bad base).
    static func make(_ base: String, _ path: String, _ query: [String: String] = [:]) -> URL {
        var comps = URLComponents(string: base + path)!
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return comps.url!
    }
}

public enum DateFormats {
    public static let ymd: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    public static func iso8601(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

extension Dictionary where Key == String, Value == Any {
    func double(_ key: String) -> Double? {
        switch self[key] {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    func string(_ key: String) -> String? {
        switch self[key] {
        case let s as String: return s.isEmpty ? nil : s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }
}

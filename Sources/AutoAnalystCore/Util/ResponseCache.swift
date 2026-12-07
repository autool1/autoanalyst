import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// On-disk cache of successful HTTP responses, keyed by URL (with API keys stripped).
///
/// Providers decide how long each kind of response stays fresh (`HTTPClient.cacheTTL`). A fresh hit
/// skips the network and the rate limiter; when the network is unreachable, any cached copy is served
/// regardless of age so pages still open offline.
public actor ResponseCache {
    public let directory: URL
    public let maxBytes: Int
    /// Set when a stale copy was served because the network was unreachable; cleared by the next successful fetch.
    public private(set) var offlineSince: Date?

    public init(directory: URL, maxBytes: Int = 300_000_000) {
        self.directory = directory
        self.maxBytes = maxBytes
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// `~/Library/Caches/AutoAnalyst/http`: outside the (possibly iCloud) data folder, and macOS may purge it.
    public static var defaultDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("AutoAnalyst/http", isDirectory: true)
    }

    // MARK: Keys

    /// Query parameters that carry credentials; never part of a cache key.
    static let secretParameters: Set<String> = ["api_key", "apikey", "token", "key"]

    public static func key(for url: URL) -> String {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        if let items = comps.queryItems {
            let kept = items.filter { !secretParameters.contains($0.name.lowercased()) }.sorted { $0.name < $1.name }
            comps.queryItems = kept.isEmpty ? nil : kept
        }
        return comps.string ?? url.absoluteString
    }

    /// Two FNV-1a 64-bit hashes with different offsets → a 32-hex-character file name.
    static func fileName(for key: String) -> String {
        func fnv(_ offset: UInt64) -> UInt64 {
            var h = offset
            for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            return h
        }
        return String(format: "%016llx%016llx", fnv(0xcbf29ce484222325), fnv(0x84222325cbf29ce4))
    }

    private func file(for key: String) -> URL { directory.appendingPathComponent(Self.fileName(for: key)) }

    // MARK: Reading and writing

    /// The cached body if younger than `maxAge` seconds; `nil` maxAge accepts any age.
    public func data(for key: String, maxAge: TimeInterval?, now: Date = Date()) -> Data? {
        let url = file(for: key)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date else { return nil }
        if let maxAge, now.timeIntervalSince(modified) > maxAge { return nil }
        return try? Data(contentsOf: url)
    }

    public func store(_ data: Data, for key: String, at date: Date = Date()) {
        let url = file(for: key)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    public func remove(_ key: String) {
        try? FileManager.default.removeItem(at: file(for: key))
    }

    func noteOnline() { offlineSince = nil }
    func noteServedStale() { if offlineSince == nil { offlineSince = Date() } }

    // MARK: Housekeeping

    private func entries() -> [(url: URL, size: Int, modified: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
            return (u, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
    }

    public func totalBytes() -> Int { entries().reduce(0) { $0 + $1.size } }

    /// Deletes the oldest responses until the cache fits in `maxBytes`.
    public func prune() {
        var all = entries().sorted { $0.modified < $1.modified }
        var total = all.reduce(0) { $0 + $1.size }
        while total > maxBytes, !all.isEmpty {
            let oldest = all.removeFirst()
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }

    public func clear() {
        for e in entries() { try? FileManager.default.removeItem(at: e.url) }
        offlineSince = nil
    }
}

extension URLError {
    /// Errors that mean "no network", as opposed to a server answering badly.
    var meansOffline: Bool {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
             .timedOut, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
            return true
        default:
            return false
        }
    }
}

// MARK: - How long each provider's responses stay fresh

public enum CachePolicy {
    static let minute: TimeInterval = 60, hour: TimeInterval = 3_600, day: TimeInterval = 86_400

    @Sendable public static func finnhub(_ url: URL) -> TimeInterval? {
        switch url.path.replacingOccurrences(of: "/api/v1", with: "") {
        case "/quote": return minute
        case "/company-news": return 30 * minute
        case "/stock/metric", "/stock/insider-transactions", "/stock/candle", "/calendar/earnings": return 6 * hour
        case "/search", "/stock/recommendation", "/stock/price-target", "/stock/upgrade-downgrade", "/stock/earnings": return day
        case "/stock/profile2", "/stock/peers", "/stock/symbol": return 7 * day
        default: return hour
        }
    }

    @Sendable public static func edgar(_ url: URL) -> TimeInterval? {
        let path = url.path
        // Filing documents and their indexes never change once filed.
        if path.hasPrefix("/Archives/") { return 30 * day }
        // Short, so "new filing" alerts aren't delayed by much.
        if path.hasPrefix("/submissions/") { return 10 * minute }
        if path.contains("/api/xbrl/frames/") { return 7 * day }
        if path.contains("/api/xbrl/companyfacts/") { return 12 * hour }
        if path.hasSuffix("company_tickers_exchange.json") { return day }
        return hour
    }

    @Sendable public static func prices(_ url: URL) -> TimeInterval? { hour }
    @Sendable public static func fred(_ url: URL) -> TimeInterval? { 6 * hour }
}

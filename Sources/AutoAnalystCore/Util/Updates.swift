import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A dotted version like 0.1.62, compared part by part (missing parts count as 0).
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    /// Reads the first dotted number in the text: "v0.1.62", "AutoAnalyst 0.1.65 (nightly)", "0.1.62".
    public init?(_ text: String) {
        guard let range = text.range(of: #"\d+(\.\d+)+"#, options: .regularExpression) else { return nil }
        parts = text[range].split(separator: ".").compactMap { Int($0) }
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
    public func hash(into h: inout Hasher) { h.combine(parts.reversed().drop { $0 == 0 }.reversed() as [Int]) }
    public var description: String { parts.map(String.init).joined(separator: ".") }
}

public enum UpdateChannel: String, Sendable, CaseIterable {
    case stable, nightly
}

/// One published build, as GitHub's releases API describes it.
public struct AvailableUpdate: Hashable, Sendable {
    public let version: AppVersion
    public let tag: String
    public let title: String
    public let notes: String
    public let pageURL: URL
    public let zipURL: URL
    /// SHA-256 (hex) GitHub computed for the zip, when it publishes one.
    public let digest: String?
    /// Our own `<zip>.sha256` file, the fallback.
    public let checksumURL: URL?
}

public struct UpdateChecker: Sendable {
    public static let assetName = "AutoAnalyst-macos-universal.zip"

    public let repository: String
    let session: URLSession

    public init(repository: String, session: URLSession = .shared) {
        self.repository = repository
        self.session = session
    }

    /// The newest build on `channel` (stable = the latest release, nightly = the "nightly" pre-release).
    public func latest(_ channel: UpdateChannel) async throws -> AvailableUpdate {
        let path = channel == .stable ? "releases/latest" : "releases/tags/nightly"
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/\(path)")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("AutoAnalyst-updater", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw ProviderError.http(status: status, message: status == 404 ? "no \(channel.rawValue) release yet" : "GitHub releases")
        }
        guard let update = Self.parse(data) else { throw ProviderError.decoding("release has no \(Self.assetName) or version") }
        return update
    }

    static func parse(_ data: Data) -> AvailableUpdate? {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }
            let tag_name: String
            let name: String?
            let body: String?
            let html_url: URL
            let draft: Bool?
            let assets: [Asset]
        }
        guard let r = try? JSONDecoder().decode(Release.self, from: data), r.draft != true,
              let zip = r.assets.first(where: { $0.name == assetName }),
              // Nightly's tag is fixed ("nightly"); its title carries the version.
              let version = AppVersion(r.tag_name) ?? r.name.flatMap(AppVersion.init) else { return nil }
        let digest = zip.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)).lowercased() : nil }
        return AvailableUpdate(version: version, tag: r.tag_name, title: r.name ?? r.tag_name, notes: r.body ?? "",
                               pageURL: r.html_url, zipURL: zip.browser_download_url, digest: digest,
                               checksumURL: r.assets.first { $0.name == assetName + ".sha256" }?.browser_download_url)
    }

    /// Whether to offer `update` to an app at `current` that the user hasn't dismissed it for.
    public static func shouldOffer(_ update: AvailableUpdate, current: AppVersion, dismissed: String?) -> Bool {
        update.version > current && dismissed != update.version.description
    }

    /// Downloads the zip and checks it against GitHub's digest (or our .sha256 file). Returns the zip's location.
    public func download(_ update: AvailableUpdate, into directory: URL) async throws -> URL {
        var expected = update.digest
        if expected == nil, let url = update.checksumURL {
            let (data, _) = try await session.data(from: url)
            expected = String(decoding: data, as: UTF8.self).split(separator: " ").first.map { String($0).lowercased() }
        }
        guard let expected, expected.count == 64 else { throw UpdateError.noChecksum }
        let (temp, response) = try await session.download(from: update.zipURL)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw ProviderError.http(status: status, message: update.zipURL.lastPathComponent) }
        let dest = directory.appendingPathComponent(Self.assetName)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
        let actual = try Self.sha256(of: dest)
        guard actual == expected else {
            try? FileManager.default.removeItem(at: dest)
            throw UpdateError.checksumMismatch(expected: expected, actual: actual)
        }
        return dest
    }

    public static func sha256(of url: URL) throws -> String {
        #if canImport(CryptoKit)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        throw UpdateError.noChecksum
        #endif
    }
}

public enum UpdateError: LocalizedError, Equatable {
    case noChecksum
    case checksumMismatch(expected: String, actual: String)
    case notAnUpdate(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noChecksum: return "The release has no checksum to verify the download against."
        case .checksumMismatch: return "The download doesn't match its published checksum. Nothing was changed."
        case .notAnUpdate(let s): return "The downloaded app isn't a valid update: \(s)"
        case .installFailed(let s): return "Couldn't install the update: \(s)"
        }
    }
}

import Foundation
#if canImport(Security)
import Security
#endif

/// Small JSON-file persistence in ~/Library/Application Support/AutoAnalyst.
public actor JSONStore {
    public let directory: URL

    /// UserDefaults key for a custom data folder (e.g. in iCloud Drive), applied at launch.
    public static let customFolderKey = "dataFolderPath"

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("AutoAnalyst", isDirectory: true)
    }

    public static var configuredDirectory: URL {
        // A separate folder for screenshot runs and tests, so they never touch real data.
        if let path = ProcessInfo.processInfo.environment["AUTOANALYST_DATA_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if let path = UserDefaults.standard.string(forKey: customFolderKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultDirectory
    }

    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.configuredDirectory
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    /// Copies every JSON file from one data folder to another (existing files are replaced).
    public static func copyData(from: URL, to: URL) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        let files = try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        for f in files {
            let dest = to.appendingPathComponent(f.lastPathComponent)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: f, to: dest)
        }
        return files.count
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func load<T: Decodable>(_ type: T.Type, from file: String) -> T? {
        let url = directory.appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(T.self, from: data)
    }

    public func save<T: Encodable>(_ value: T, to file: String) throws {
        let data = try Self.encoder.encode(value)
        try data.write(to: directory.appendingPathComponent(file), options: .atomic)
    }
}

public enum StoreFiles {
    public static let profiles = "profiles.json"
    public static let hypotheses = "hypotheses.json"
    public static let watchlist = "watchlist.json"
    public static let universe = "universe.json"
    public static let profileCache = "profile-cache.json"
    public static let ownershipSync = "ownership-sync.json"
    /// 13F ownership by quarter, for the quarter-on-quarter change.
    public static let ownershipHistory = "ownership-history.json"
    public static let insiderSync = "insider-sync.json"
    public static let shortInterestSync = "short-interest-sync.json"
    /// Claude's 10-K dependency extractions, by accession number.
    public static let dependencies = "dependencies.json"
    /// Claude's results-release extractions (SavedGuidance), by accession number.
    public static let guidance = "guidance.json"
    /// Claude's proxy statement extractions (SavedProxy), by accession number.
    public static let proxies = "proxies.json"
    /// Claude's special-situation summaries, by accession number.
    public static let situationSummaries = "situation-summaries.json"
    /// Saved research reports (SavedResearchReport), newest first.
    public static let researchReports = "research-reports.json"
    public static let notes = "notes.json"
    public static let alerts = "alerts.json"
    public static let alertState = "alert-state.json"
    public static let briefs = "briefs.json"
    public static let funds = "funds.json"
    public static let portfolio = "portfolio.json"
}

// MARK: - Secrets

public enum SecretKey: String, CaseIterable, Sendable, Identifiable {
    case finnhub = "finnhub-api-key"
    case fred = "fred-api-key"
    case tiingo = "tiingo-api-key"
    case anthropic = "anthropic-api-key"
    // Alert delivery (all secret-ish: whoever has them can post to you).
    case ntfyTopic = "ntfy-topic"
    case telegramToken = "telegram-bot-token"
    case discordWebhook = "discord-webhook-url"
    case slackWebhook = "slack-webhook-url"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .finnhub: return "Finnhub API key"
        case .fred: return "FRED API key"
        case .tiingo: return "Tiingo API key (optional, price history)"
        case .anthropic: return "Anthropic API key"
        case .ntfyTopic: return "ntfy topic"
        case .telegramToken: return "Telegram bot token"
        case .discordWebhook: return "Discord webhook URL"
        case .slackWebhook: return "Slack webhook URL"
        }
    }

    public var signupURL: URL {
        switch self {
        case .finnhub: return URL(string: "https://finnhub.io/register")!
        case .fred: return URL(string: "https://fred.stlouisfed.org/docs/api/api_key.html")!
        case .tiingo: return URL(string: "https://www.tiingo.com/account/api/token")!
        case .anthropic: return URL(string: "https://platform.claude.com/settings/keys")!
        case .ntfyTopic: return URL(string: "https://docs.ntfy.sh/")!
        case .telegramToken: return URL(string: "https://core.telegram.org/bots/features#creating-a-new-bot")!
        case .discordWebhook: return URL(string: "https://support.discord.com/hc/en-us/articles/228383668")!
        case .slackWebhook: return URL(string: "https://api.slack.com/messaging/webhooks")!
        }
    }
}

public protocol SecretsStore: Sendable {
    func get(_ key: SecretKey) -> String?
    func set(_ key: SecretKey, _ value: String?)
}

#if canImport(Security)
/// Stores API keys as generic passwords in the user's login Keychain.
/// Values are cached in memory after the first read: views ask for keys on every render, and each
/// Keychain query can trigger a permission prompt for unsigned development builds.
public final class KeychainStore: SecretsStore, @unchecked Sendable {
    private let service = "app.autoanalyst"
    private var cache: [SecretKey: String] = [:]
    private var misses: Set<SecretKey> = []
    private let lock = NSLock()

    public init() {}

    public func get(_ key: SecretKey) -> String? {
        lock.lock()
        if let v = cache[key] { lock.unlock(); return v }
        if misses.contains(key) { lock.unlock(); return nil }
        lock.unlock()
        let v = readFromKeychain(key)
        lock.lock()
        if let v { cache[key] = v } else { misses.insert(key) }
        lock.unlock()
        return v
    }

    private func readFromKeychain(_ key: SecretKey) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    public func set(_ key: SecretKey, _ value: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        lock.lock()
        cache[key] = nil
        misses.remove(key)
        if let value, !value.isEmpty { cache[key] = value } else { misses.insert(key) }
        lock.unlock()
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
#endif

/// In-memory secrets (tests, previews).
public final class MemorySecretsStore: SecretsStore, @unchecked Sendable {
    private var values: [SecretKey: String]
    private let lock = NSLock()

    public init(_ values: [SecretKey: String] = [:]) { self.values = values }

    public func get(_ key: SecretKey) -> String? { lock.lock(); defer { lock.unlock() }; return values[key] }
    public func set(_ key: SecretKey, _ value: String?) { lock.lock(); values[key] = value; lock.unlock() }
}

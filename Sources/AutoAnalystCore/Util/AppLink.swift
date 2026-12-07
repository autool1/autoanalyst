import Foundation

/// `autoanalyst://` links: used by Shortcuts ("Open URL"), Spotlight results and anywhere else that
/// wants to drive the app.
///
///     autoanalyst://company/AAPL
///     autoanalyst://ask?q=Which%20banks%20look%20cheap%3F
///     autoanalyst://watchlist/add/AAPL
///     autoanalyst://hypothesis/<uuid>
///     autoanalyst://notes/AAPL
///     autoanalyst://brief
///     autoanalyst://search?q=apple
public enum AppLink: Hashable, Sendable {
    case company(String)
    case ask(String)
    case addToWatchlist(String)
    case hypothesis(UUID)
    case notes(String)
    case brief
    case search(String)

    public static let scheme = "autoanalyst"

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let host = url.host?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        func ticker(_ s: String?) -> String? {
            guard let s = s?.trimmingCharacters(in: .whitespaces).uppercased(), !s.isEmpty, s.count <= 15,
                  s.allSatisfy({ $0.isLetter || $0.isNumber || ".-".contains($0) }) else { return nil }
            return s
        }
        switch host {
        case "company": guard let t = ticker(parts.first) else { return nil }; self = .company(t)
        case "notes": guard let t = ticker(parts.first) else { return nil }; self = .notes(t)
        case "ask": guard let q = query, !q.isEmpty else { return nil }; self = .ask(String(q.prefix(2_000)))
        case "search": guard let q = query, !q.isEmpty else { return nil }; self = .search(String(q.prefix(200)))
        case "watchlist":
            guard parts.first?.lowercased() == "add", let t = ticker(parts.dropFirst().first) else { return nil }
            self = .addToWatchlist(t)
        case "hypothesis": guard let id = parts.first.flatMap(UUID.init(uuidString:)) else { return nil }; self = .hypothesis(id)
        case "brief": self = .brief
        default: return nil
        }
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        switch self {
        case .company(let t): c.host = "company"; c.path = "/" + t
        case .notes(let t): c.host = "notes"; c.path = "/" + t
        case .ask(let q): c.host = "ask"; c.queryItems = [URLQueryItem(name: "q", value: q)]
        case .search(let q): c.host = "search"; c.queryItems = [URLQueryItem(name: "q", value: q)]
        case .addToWatchlist(let t): c.host = "watchlist"; c.path = "/add/" + t
        case .hypothesis(let id): c.host = "hypothesis"; c.path = "/" + id.uuidString
        case .brief: c.host = "brief"
        }
        return c.url!
    }
}

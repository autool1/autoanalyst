import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Live checks for each data source, used by onboarding and Settings.
public enum KeyCheck: Sendable, Equatable {
    case ok(String)
    case failed(String)

    public var isOK: Bool { if case .ok = self { return true }; return false }
    public var message: String {
        switch self {
        case .ok(let m), .failed(let m): return m
        }
    }
}

public enum KeyValidator {
    public static func finnhub(_ key: String) async -> KeyCheck {
        guard !key.isEmpty else { return .failed("No key entered.") }
        do {
            let q = try await FinnhubProvider(apiKey: key).quote("AAPL")
            return .ok(String(format: "Working — AAPL %.2f", q.price))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public static func fred(_ key: String) async -> KeyCheck {
        guard !key.isEmpty else { return .failed("No key entered.") }
        do {
            let o = try await FREDProvider(apiKey: key).latest(.treasury10Y)
            return .ok("Working — 10Y yield \(String(format: "%.2f", o.value))% (\(o.date))")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public static func tiingo(_ key: String) async -> KeyCheck {
        guard !key.isEmpty else { return .failed("No key entered (optional).") }
        do {
            let bars = try await TiingoProvider(apiKey: key).history("SPY", from: Date().addingTimeInterval(-10 * 86_400), to: Date())
            return bars.isEmpty ? .failed("No data returned.") : .ok("Working — \(bars.count) recent SPY bars")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public static func sec(_ contact: String) async -> KeyCheck {
        guard contact.contains("@") else { return .failed("Enter an e-mail address: the SEC requires a contact in every request.") }
        do {
            let list = try await EdgarProvider(userAgent: "AutoAnalyst/0.1 (personal research) \(contact)").listedCompanies()
            return .ok("Working — \(list.count) listed companies")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Lists models, which costs nothing, to confirm the key.
    public static func anthropic(_ key: String) async -> KeyCheck {
        guard !key.isEmpty else { return .failed("No key entered.") }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue(AnthropicClient.apiVersion, forHTTPHeaderField: "anthropic-version")
        req.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return .ok("Working") }
            let message = AnthropicClient.errorMessage(from: String(data: data, encoding: .utf8) ?? "") ?? "HTTP \(status)"
            return .failed(status == 401 ? "The key was rejected (\(message))." : message)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

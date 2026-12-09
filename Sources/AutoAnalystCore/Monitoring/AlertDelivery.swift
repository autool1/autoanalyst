import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends alerts and the daily brief to a phone or chat: ntfy (free push, no account), a Telegram bot,
/// or a Discord / Slack incoming webhook.
public enum AlertChannel: String, CaseIterable, Codable, Sendable, Identifiable {
    case ntfy = "ntfy"
    case telegram = "Telegram"
    case discord = "Discord"
    case slack = "Slack"

    public var id: String { rawValue }

    /// The Keychain item holding the channel's secret (topic, bot token or webhook URL).
    public var secretKey: SecretKey {
        switch self {
        case .ntfy: return .ntfyTopic
        case .telegram: return .telegramToken
        case .discord: return .discordWebhook
        case .slack: return .slackWebhook
        }
    }

    /// Longest message the service accepts (with room to spare).
    var maxLength: Int {
        switch self {
        case .ntfy: return 3_800
        case .telegram: return 3_900
        case .discord: return 1_900
        case .slack: return 3_900
        }
    }

    public var setupHelp: String {
        switch self {
        case .ntfy: return "Install the ntfy app, subscribe to a hard-to-guess topic name (anyone who knows it can read it) and enter the same name here."
        case .telegram: return "Create a bot with @BotFather, send it a message, then enter its token and your chat ID (shown by @userinfobot)."
        case .discord: return "Channel settings → Integrations → Webhooks → New webhook → Copy URL."
        case .slack: return "Create an incoming webhook for a channel (api.slack.com/messaging/webhooks) and paste its URL."
        }
    }
}

public struct AlertMessage: Hashable, Sendable {
    public let title: String
    public let body: String
    /// An autoanalyst:// link or a web page to open.
    public let link: URL?

    public init(title: String, body: String, link: URL? = nil) {
        self.title = title
        self.body = body
        self.link = link
    }
}

public struct AlertDelivery: Sendable {
    let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    static func truncated(_ s: String, to max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max - 1)) + "…"
    }

    /// The HTTP request for one message. `secret` is the topic, bot token or webhook URL; `chatID` is
    /// Telegram's; `server` is the ntfy server (ntfy.sh by default).
    public static func request(_ m: AlertMessage, channel: AlertChannel, secret: String, chatID: String? = nil,
                               server: String = "https://ntfy.sh") throws -> URLRequest {
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { throw ProviderError.missingConfiguration("\(channel.rawValue) \(channel.secretKey.label)") }
        let text = truncated(m.body, to: channel.maxLength - m.title.count - 4)
        var req: URLRequest
        switch channel {
        case .ntfy:
            let topic = secret.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? secret
            guard let url = URL(string: server.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/" + topic) else {
                throw ProviderError.missingConfiguration("ntfy server")
            }
            req = URLRequest(url: url)
            req.httpBody = Data(text.utf8)
            // HTTP headers must be ASCII; ntfy decodes RFC 2047 for anything else.
            let title = m.title.allSatisfy(\.isASCII) ? m.title : "=?UTF-8?B?" + Data(m.title.utf8).base64EncodedString() + "?="
            req.setValue(title, forHTTPHeaderField: "Title")
            req.setValue("chart_with_upwards_trend", forHTTPHeaderField: "Tags")
            if let link = m.link { req.setValue(link.absoluteString, forHTTPHeaderField: "Click") }
        case .telegram:
            guard let chatID = chatID?.trimmingCharacters(in: .whitespaces), !chatID.isEmpty else {
                throw ProviderError.missingConfiguration("Telegram chat ID")
            }
            guard let url = URL(string: "https://api.telegram.org/bot\(secret)/sendMessage") else { throw ProviderError.missingConfiguration("Telegram bot token") }
            req = URLRequest(url: url)
            req.httpBody = try JSONSerialization.data(withJSONObject: ["chat_id": chatID, "text": "\(m.title)\n\n\(text)",
                                                                       "disable_web_page_preview": true])
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .discord, .slack:
            guard let url = URL(string: secret), url.scheme == "https" else { throw ProviderError.missingConfiguration("\(channel.rawValue) webhook URL") }
            req = URLRequest(url: url)
            let body: [String: Any] = channel == .discord ? ["content": "**\(m.title)**\n\(text)"] : ["text": "*\(m.title)*\n\(text)"]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        return req
    }

    public func send(_ m: AlertMessage, channel: AlertChannel, secret: String, chatID: String? = nil, server: String = "https://ntfy.sh") async throws {
        let req = try Self.request(m, channel: channel, secret: secret, chatID: chatID, server: server)
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ProviderError.http(status: status, message: String(decoding: data.prefix(200), as: UTF8.self))
        }
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Minimal Claude Messages API client over raw HTTP (there is no official Swift SDK).
/// Supports streaming (SSE), adaptive thinking with summarized display, effort,
/// structured outputs, and the server-side refusal fallback.
public struct AnthropicClient: Sendable {
    public static let defaultModel = "claude-opus-5-5"
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    public let apiKey: String
    public var model: String
    /// "low" | "medium" | "high" | "xhigh" | "max". Opus 5.5 defaults to medium; we use high for projections.
    public var effort: String
    private let session: URLSession

    public init(apiKey: String, model: String = AnthropicClient.defaultModel, effort: String = "high",
                session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.effort = effort
        self.session = session
    }

    public enum StreamEvent: Sendable {
        /// Summarized reasoning, streamed as it is produced.
        case thinking(String)
        /// Visible text (for structured output this is the JSON as it forms).
        case text(String)
        case done(ClaudeResponse)
    }

    public struct ClaudeResponse: Sendable {
        public let model: String
        public let stopReason: String?
        /// Exact content blocks, JSON-encoded, for replaying in the next turn.
        public let contentJSON: String
        public let text: String
        public let inputTokens: Int
        public let outputTokens: Int
        /// True when the fallback model produced (part of) this reply.
        public let usedFallback: Bool
        /// Client tool calls requested in this turn (stop reason "tool_use").
        public var toolUses: [ToolUse] = []
    }

    /// One `tool_use` block. `inputJSON` is the raw accumulated input; `input` is nil when it isn't valid JSON.
    public struct ToolUse: @unchecked Sendable {
        public let id: String
        public let name: String
        public let inputJSON: String
        public let input: [String: Any]?
    }

    public enum ClaudeError: LocalizedError {
        case missingKey
        case api(String)
        case refused(String?)
        case truncated
        case badOutput(String)

        public var errorDescription: String? {
            switch self {
            case .missingKey: return "Add your Anthropic API key in Settings to use the Claude features (Hypothesis Creator, filing explanations)."
            case .api(let m): return "Claude API error: \(m)"
            case .refused(let m): return "Claude declined this request\(m.map { ": \($0)" } ?? ".")"
            case .truncated: return "The response hit the output limit before finishing. Try a shorter thesis or ask again."
            case .badOutput(let m): return "Could not read Claude's projection: \(m)"
            }
        }
    }

    /// A message for the request. `content` is either a String or an array of content-block dictionaries.
    public struct Message: @unchecked Sendable {
        public let role: String
        public let content: Any
        public init(role: String, content: Any) { self.role = role; self.content = content }

        public init(turn: ChatTurn) {
            role = turn.role
            if let data = turn.contentJSON.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) {
                content = obj
            } else {
                content = turn.displayText
            }
        }
    }

    /// - Parameters:
    ///   - tools: client tool definitions (each gets `eager_input_streaming`; inputs are validated by the caller).
    ///   - cacheConversation: adds top-level automatic caching so a growing conversation / tool loop reuses its prefix.
    public func stream(system: String, messages: [Message], schema: [String: Any]? = nil, tools: [[String: Any]]? = nil,
                       maxTokens: Int = 64_000, cacheConversation: Bool = false) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeRequest(system: system, messages: messages, schema: schema, tools: tools,
                                                  maxTokens: maxTokens, cacheConversation: cacheConversation)
                    let (bytes, httpResponse) = try await session.bytes(for: request)
                    let status = (httpResponse as? HTTPURLResponse)?.statusCode ?? 0
                    if status != 200 {
                        var body = ""
                        for try await line in bytes.lines { body += line; if body.count > 4_000 { break } }
                        throw ClaudeError.api(Self.errorMessage(from: body) ?? "HTTP \(status)")
                    }
                    var acc = StreamAccumulator()
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = payload.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        for out in try acc.apply(event) { continuation.yield(out) }
                    }
                    let response = try acc.finish()
                    continuation.yield(.done(response))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func makeRequest(system: String, messages: [Message], schema: [String: Any]?, tools: [[String: Any]]? = nil,
                     maxTokens: Int, cacheConversation: Bool = false) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw ClaudeError.missingKey }
        var outputConfig: [String: Any] = ["effort": effort]
        if let schema { outputConfig["format"] = ["type": "json_schema", "schema": schema] }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": true,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "thinking": ["type": "adaptive", "display": "summarized"],
            "output_config": outputConfig,
            // If a safety classifier declines, the API re-runs the request on a fallback model in the same call.
            "fallbacks": "default",
        ]
        if let tools, !tools.isEmpty {
            body["tools"] = tools.map { t -> [String: Any] in
                var t = t
                t["eager_input_streaming"] = true
                return t
            }
        }
        if cacheConversation { body["cache_control"] = ["type": "ephemeral"] }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        req.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        // Sorted keys keep the bytes identical between requests, which prompt caching depends on.
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return req
    }

    static func errorMessage(from body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = obj["error"] as? [String: Any] else { return body.isEmpty ? nil : String(body.prefix(300)) }
        return err["message"] as? String
    }
}

/// Rebuilds content blocks from SSE events so assistant turns can be replayed byte-for-byte.
struct StreamAccumulator {
    private var blocks: [Int: [String: Any]] = [:]
    private var model = ""
    private var stopReason: String?
    private var stopDetails: String?
    private var inputTokens = 0
    private var outputTokens = 0
    private var usedFallback = false
    private var invalidToolInputs: [String: String] = [:]   // tool_use id -> raw partial JSON

    mutating func apply(_ event: [String: Any]) throws -> [AnthropicClient.StreamEvent] {
        switch event["type"] as? String {
        case "message_start":
            if let msg = event["message"] as? [String: Any] {
                model = msg["model"] as? String ?? model
                if let usage = msg["usage"] as? [String: Any] { inputTokens = usage["input_tokens"] as? Int ?? 0 }
            }
        case "content_block_start":
            guard let i = event["index"] as? Int, let block = event["content_block"] as? [String: Any] else { break }
            blocks[i] = block
            if block["type"] as? String == "fallback" { usedFallback = true }
        case "content_block_delta":
            guard let i = event["index"] as? Int, let delta = event["delta"] as? [String: Any],
                  var block = blocks[i] else { break }
            var out: [AnthropicClient.StreamEvent] = []
            switch delta["type"] as? String {
            case "text_delta":
                let t = delta["text"] as? String ?? ""
                block["text"] = (block["text"] as? String ?? "") + t
                out.append(.text(t))
            case "thinking_delta":
                let t = delta["thinking"] as? String ?? ""
                block["thinking"] = (block["thinking"] as? String ?? "") + t
                out.append(.thinking(t))
            case "signature_delta":
                block["signature"] = (block["signature"] as? String ?? "") + (delta["signature"] as? String ?? "")
            case "input_json_delta":
                block["_partial_json"] = (block["_partial_json"] as? String ?? "") + (delta["partial_json"] as? String ?? "")
            default:
                break
            }
            blocks[i] = block
            return out
        case "content_block_stop":
            // Tool-use inputs arrive as partial JSON; materialise them when the block closes.
            if let i = event["index"] as? Int, var block = blocks[i], let partial = block["_partial_json"] as? String {
                let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    block["input"] = [String: Any]()
                } else if let obj = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] {
                    block["input"] = obj
                } else {
                    // Keep the replayed block valid; the caller answers it with an INVALID_JSON error result.
                    block["input"] = [String: Any]()
                    if let id = block["id"] as? String { invalidToolInputs[id] = partial }
                }
                block.removeValue(forKey: "_partial_json")
                blocks[i] = block
            }
        case "message_delta":
            if let delta = event["delta"] as? [String: Any] {
                stopReason = delta["stop_reason"] as? String ?? stopReason
                if let details = delta["stop_details"] as? [String: Any] { stopDetails = details["explanation"] as? String }
            }
            if let usage = event["usage"] as? [String: Any] { outputTokens = usage["output_tokens"] as? Int ?? outputTokens }
        case "error":
            let err = event["error"] as? [String: Any]
            throw AnthropicClient.ClaudeError.api(err?["message"] as? String ?? "stream error")
        default:
            break
        }
        return []
    }

    func finish() throws -> AnthropicClient.ClaudeResponse {
        if stopReason == "refusal" { throw AnthropicClient.ClaudeError.refused(stopDetails) }
        if stopReason == "max_tokens" { throw AnthropicClient.ClaudeError.truncated }
        let ordered = blocks.keys.sorted().compactMap { blocks[$0] }
        let text = ordered.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        let json = (try? JSONSerialization.data(withJSONObject: ordered)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let toolUses: [AnthropicClient.ToolUse] = ordered.filter { $0["type"] as? String == "tool_use" }.compactMap { b in
            guard let id = b["id"] as? String, let name = b["name"] as? String else { return nil }
            if let raw = invalidToolInputs[id] { return AnthropicClient.ToolUse(id: id, name: name, inputJSON: raw, input: nil) }
            let input = b["input"] as? [String: Any] ?? [:]
            let raw = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return AnthropicClient.ToolUse(id: id, name: name, inputJSON: raw, input: input)
        }
        var response = AnthropicClient.ClaudeResponse(model: model, stopReason: stopReason, contentJSON: json, text: text,
                                                      inputTokens: inputTokens, outputTokens: outputTokens, usedFallback: usedFallback)
        response.toolUses = toolUses
        return response
    }
}

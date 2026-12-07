import AutoAnalystCore
import Foundation
import Observation

/// Conversation state for "Ask AutoAnalyst". Lives in AppState so it survives navigation.
@MainActor
@Observable
final class AgentModel {
    struct Step: Identifiable, Hashable {
        let id: String
        let tool: String
        let input: String
        var result: String?
        var isError = false
    }

    struct Turn: Identifiable, Hashable {
        let id = UUID()
        let question: String
        var steps: [Step] = []
        var answer = ""
        var error: String?
        var done = false
        var sources: [AgentSource] = []
        /// Charts, each placed after this many characters of the answer.
        var charts: [(offset: Int, chart: AgentChart)] = []

        static func == (a: Turn, b: Turn) -> Bool { a.id == b.id && a.answer == b.answer && a.steps == b.steps && a.done == b.done
            && a.error == b.error && a.sources == b.sources && a.charts.map(\.chart) == b.charts.map(\.chart) }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    var turns: [Turn] = []
    var history: [AnthropicClient.Message] = []
    var thinking = ""
    var running = false
    var usage: String?
    private var task: Task<Void, Never>?
    private var tokensIn = 0
    private var tokensOut = 0

    static let suggestions = [
        "Which companies on my watchlist have the strongest balance sheets, and which the weakest? Why?",
        "Find five profitable mid-caps growing revenue over 15% that trade below 20× earnings.",
        "How do my saved hypotheses stand today? Which looks shakiest?",
        "What does the current macro backdrop mean for regional banks?",
        "Summarise the latest 10-Q for my first watchlist company: what changed?",
        "Run a DCF on my largest watchlist company and tell me what growth the price implies.",
    ]

    func ask(_ question: String, state: AppState) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !running else { return }
        let env = AgentEnvironment(market: state.market, filings: state.filings, prices: state.prices, macro: state.macro,
                                   universe: state.universe, watchlist: state.watchlist, hypotheses: state.hypotheses,
                                   profiles: state.profiles, notes: state.notes)
        let client = AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: state.claudeEffort)
        let agent = ResearchAgent(client: client, env: env)
        turns.append(Turn(question: q))
        running = true
        thinking = ""
        let idx = turns.count - 1
        let stream = agent.run(history: history, question: q) { [weak self] messages in
            Task { @MainActor in self?.history = messages }
        }
        task = Task {
            do {
                for try await event in stream {
                    switch event {
                    case .thinking(let t): thinking += t
                    case .text(let t): turns[idx].answer += t
                    case .toolCall(let id, let name, let summary):
                        // Text written before a tool call is narration; keep it but separate it.
                        if !turns[idx].answer.isEmpty, !turns[idx].answer.hasSuffix("\n\n") { turns[idx].answer += "\n\n" }
                        turns[idx].steps.append(Step(id: id, tool: name, input: summary))
                    case .toolResult(let id, _, let summary, let isError):
                        if let s = turns[idx].steps.firstIndex(where: { $0.id == id }) {
                            turns[idx].steps[s].result = summary
                            turns[idx].steps[s].isError = isError
                        }
                    case .usage(let model, let input, let output):
                        tokensIn += input
                        tokensOut += output
                        usage = "\(model) · \(tokensIn) in / \(tokensOut) out tokens this conversation"
                    case .sources(let s):
                        turns[idx].sources += s
                    case .chart(let c):
                        turns[idx].charts.append((turns[idx].answer.count, c))
                    case .finished:
                        turns[idx].done = true
                    }
                }
            } catch let e where e is CancellationError || Task.isCancelled {
                turns[idx].error = "Stopped."
            } catch {
                turns[idx].error = error.localizedDescription
            }
            turns[idx].done = true
            thinking = ""
            running = false
        }
    }

    func stop() {
        task?.cancel()
        running = false
    }

    func reset() {
        stop()
        turns = []
        history = []
        usage = nil
        tokensIn = 0
        tokensOut = 0
    }

    var markdownTranscript: String {
        var s = "# Ask AutoAnalyst\n\n_Research and education only. Not financial advice._\n\n"
        for t in turns {
            s += "## \(t.question)\n\n"
            if !t.steps.isEmpty {
                s += "Tools used: " + t.steps.map { "`\($0.tool)`" + ($0.input.isEmpty ? "" : " (\($0.input))") }.joined(separator: ", ") + "\n\n"
            }
            s += ResearchAgent.linkCitations(t.answer, sources: t.sources) + "\n\n"
            if !t.charts.isEmpty { s += "_Charts: " + t.charts.map(\.chart.title).joined(separator: "; ") + "._\n\n" }
            if !t.sources.isEmpty {
                s += "Sources:\n" + t.sources.map { src in "- [S\(src.number)] " + (src.url.map { "[\(src.label)](\($0.absoluteString))" } ?? src.label) }
                    .joined(separator: "\n") + "\n\n"
            }
        }
        return s
    }
}

import AutoAnalystCore
import Foundation
import Observation

/// State for the filing reader: one selected filing, its XBRL numbers with context, its text, and a
/// Claude conversation about it.
@MainActor
@Observable
final class FilingReaderModel {
    let ticker: String
    var selected: Filing?
    var numbers: Loadable<FilingNumbers> = .idle
    var segments: Loadable<[SegmentBreakdown]> = .idle
    var document: Loadable<FilingDocument> = .idle
    var contexts: [String: NumberContext] = [:]
    var expandedItem: String?
    var sectionKey: String?

    // Summary
    var summary: FilingSummary?
    var summaryRunning = false
    var summaryError: String?

    // Conversation (explain / ask / follow-ups)
    struct Entry: Identifiable, Hashable {
        let id = UUID()
        let role: String   // "user" | "assistant"
        let text: String
    }
    var entries: [Entry] = []
    var apiHistory: [AnthropicClient.Message] = []
    var streamingText = ""
    var thinkingText = ""
    var asking = false
    var askError: String?
    var usage: String?

    // Risk-factor diff (two latest 10-Ks)
    var riskDiff: Loadable<RiskDiff> = .idle
    var riskReview: RiskDiffReview?
    var riskReviewing = false
    var riskError: String?

    // Dependencies & obligations (two latest 10-Ks, extracted by Claude, saved per filing)
    var dependencyReports: [(filing: Filing, report: DependencyReport)] = []   // newest first
    var dependencyStatus: String?
    var dependencyError: String?

    // Guidance (results releases, extracted by Claude, saved per filing)
    var guidance: [SavedGuidance] = []
    var guidanceStatus: String?
    var guidanceError: String?
    var guidancePending = 0

    // Proxy statement (latest DEF 14A, extracted by Claude, saved per filing)
    var proxy: SavedProxy?
    var proxyFiling: Filing?
    var proxyStatus: String?
    var proxyError: String?

    private var loadTask: Task<Void, Never>?
    private var claudeTask: Task<Void, Never>?

    init(ticker: String) { self.ticker = ticker }

    static func isReadable(_ f: Filing) -> Bool {
        let form = f.form.uppercased()
        return form.hasPrefix("10-K") || form.hasPrefix("10-Q") || form.hasPrefix("20-F") || form.hasPrefix("8-K")
            || form.hasPrefix("6-K") || form.hasPrefix("40-F")
    }

    static func defaultFiling(_ filings: [Filing]) -> Filing? {
        filings.first { ["10-Q", "10-K", "20-F", "40-F"].contains($0.form.uppercased()) } ?? filings.first(where: isReadable)
    }

    func select(_ filing: Filing, state: AppState, sector: String?) {
        guard filing != selected else { return }
        selected = filing
        numbers = .loading
        document = .loading
        segments = .loading
        contexts = [:]
        expandedItem = nil
        sectionKey = nil
        summary = nil
        summaryError = nil
        resetConversation()

        let provider = state.filings, t = ticker, universe = state.universe, segmentProvider = state.segmentProvider
        loadTask?.cancel()
        loadTask = Task {
            async let n = Self.capture { try await provider.filingNumbers(t, filing: filing) }
            async let d = Self.capture { try await provider.filingDocument(t, filing: filing) }
            async let seg = Self.capture { try await segmentProvider.segments(t, filing: filing) }
            let numbersResult = await n
            let documentResult = await d
            guard !Task.isCancelled, self.selected == filing else { return }
            switch numbersResult {
            case .loaded(let value?):
                numbers = .loaded(value)
                contexts = FilingContextBuilder.contexts(numbers: value, universe: universe, sector: sector)
            case .loaded(nil):
                numbers = .failed(filing.form.uppercased().hasPrefix("10-")
                                  ? "No XBRL figures were found for this filing."
                                  : "\(filing.form) filings don't carry financial statements; read the text below.")
            case .failed(let m): numbers = .failed(m)
            default: break
            }
            document = documentResult
            segments = await seg
            if let doc = documentResult.value {
                sectionKey = doc.sections.first { ["7", "2", "EX-99.1"].contains($0.key) }?.key ?? doc.sections.first?.key
            }
        }
    }

    func resetConversation() {
        claudeTask?.cancel()
        entries = []
        apiHistory = []
        streamingText = ""
        thinkingText = ""
        asking = false
        askError = nil
    }

    // MARK: Claude

    func explain(_ item: FilingLineItem, state: AppState, company: String) {
        guard let filing = selected else { return }
        let analyst = state.filingAnalyst()
        let (opening, stream) = analyst.explain(company: company, filing: filing, document: document.value,
                                                numbers: numbers.value, item: item, context: contexts[item.spec.key])
        startConversation(display: "Explain \(item.spec.label) (\(FilingFormat.compact(item.current.value, unit: item.spec.unit)))",
                          opening: opening, stream: stream)
    }

    func ask(_ question: String, state: AppState, company: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let filing = selected else { return }
        let analyst = state.filingAnalyst()
        if apiHistory.isEmpty {
            let section = document.value?.section(sectionKey ?? "")
            let (opening, stream) = analyst.ask(company: company, filing: filing, document: document.value,
                                                numbers: numbers.value, section: section, question: q)
            startConversation(display: q, opening: opening, stream: stream)
        } else {
            let message = AnthropicClient.Message(role: "user", content: q)
            let stream = analyst.followUp(history: apiHistory, question: q)
            run(display: q, userMessage: message, stream: stream)
        }
    }

    private func startConversation(display: String, opening: AnthropicClient.Message,
                                    stream: AsyncThrowingStream<AnthropicClient.StreamEvent, Error>) {
        resetConversation()
        run(display: display, userMessage: opening, stream: stream)
    }

    private func run(display: String, userMessage: AnthropicClient.Message,
                     stream: AsyncThrowingStream<AnthropicClient.StreamEvent, Error>) {
        claudeTask?.cancel()
        entries.append(Entry(role: "user", text: display))
        asking = true
        askError = nil
        streamingText = ""
        thinkingText = ""
        claudeTask = Task {
            do {
                var finalResponse: AnthropicClient.ClaudeResponse?
                for try await event in stream {
                    switch event {
                    case .thinking(let t): thinkingText += t
                    case .text(let t): streamingText += t
                    case .done(let r): finalResponse = r
                    }
                }
                guard let r = finalResponse else { throw AnthropicClient.ClaudeError.api("Stream ended without a final message.") }
                if r.stopReason == "refusal" { throw AnthropicClient.ClaudeError.refused(nil) }
                entries.append(Entry(role: "assistant", text: r.text))
                apiHistory.append(userMessage)
                apiHistory.append(AnthropicClient.Message(turn: ChatTurn(role: "assistant", displayText: r.text, contentJSON: r.contentJSON)))
                usage = "\(r.model) · \(r.inputTokens) in / \(r.outputTokens) out" + (r.usedFallback ? " · fallback model" : "")
                if r.stopReason == "max_tokens" { askError = "The answer was cut off at the length limit." }
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                askError = error.localizedDescription
                // Drop the unanswered question so the next one starts cleanly.
                if entries.last?.role == "user" { entries.removeLast() }
            }
            streamingText = ""
            asking = false
        }
    }

    func cancelClaude() {
        claudeTask?.cancel()
        asking = false
        summaryRunning = false
    }

    func summarize(state: AppState, company: String) {
        guard let filing = selected, let doc = document.value else { return }
        let stream = state.filingAnalyst().summarize(company: company, filing: filing, document: doc, numbers: numbers.value)
        summaryRunning = true
        summaryError = nil
        claudeTask?.cancel()
        claudeTask = Task {
            do {
                var finalResponse: AnthropicClient.ClaudeResponse?
                for try await event in stream {
                    switch event {
                    case .thinking(let t): thinkingText += t
                    case .text: break
                    case .done(let r): finalResponse = r
                    }
                }
                guard let r = finalResponse else { throw AnthropicClient.ClaudeError.api("Stream ended without a final message.") }
                if r.stopReason == "refusal" { throw AnthropicClient.ClaudeError.refused(nil) }
                if r.stopReason == "max_tokens" { throw AnthropicClient.ClaudeError.truncated }
                if selected == filing { summary = try FilingAnalyst.parseSummary(r.text) }
                usage = "\(r.model) · \(r.inputTokens) in / \(r.outputTokens) out" + (r.usedFallback ? " · fallback model" : "")
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                summaryError = error.localizedDescription
            }
            thinkingText = ""
            summaryRunning = false
        }
    }

    func loadRiskDiff(state: AppState) {
        if case .loading = riskDiff { return }
        riskDiff = .loading
        let provider = state.filings, t = ticker
        Task {
            riskDiff = await Self.capture { try await RiskFactorDiffer.load(provider: provider, ticker: t) }
        }
    }

    func reviewRiskDiff(state: AppState, company: String) {
        guard let diff = riskDiff.value else { return }
        let client = AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: state.claudeEffort)
        riskReviewing = true
        riskError = nil
        Task {
            do {
                var finalResponse: AnthropicClient.ClaudeResponse?
                for try await event in client.stream(system: RiskDiffReview.systemPrompt,
                                                     messages: [.init(role: "user", content: RiskDiffReview.prompt(company: company, diff: diff))],
                                                     schema: RiskDiffReview.jsonSchema, maxTokens: 16_000) {
                    if case .done(let r) = event { finalResponse = r }
                }
                guard let r = finalResponse else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
                riskReview = try ResearchAssistant.decode(RiskDiffReview.self, from: r.text)
            } catch {
                riskError = error.localizedDescription
            }
            riskReviewing = false
        }
    }

    /// Loads saved extractions, and with `extract` asks Claude for any of the two latest 10-Ks not yet extracted.
    func loadDependencies(state: AppState, company: String, extract: Bool) {
        guard dependencyStatus == nil else { return }
        let provider = state.filings, t = ticker, store = JSONStore()
        let analyst = state.filingAnalyst()
        dependencyError = nil
        dependencyStatus = "Finding annual reports…"
        Task {
            defer { dependencyStatus = nil }
            do {
                let filings = try await provider.filings(t, limit: 300)
                let annual = filings.filter { ["10-K", "10-K405", "20-F", "40-F"].contains($0.form.uppercased()) }
                    .sorted { $0.filedAt > $1.filedAt }.prefix(2)
                guard !annual.isEmpty else { throw ProviderError.notFound("annual report for \(t)") }
                var saved = await store.load([String: DependencyReport].self, from: StoreFiles.dependencies) ?? [:]
                var out: [(Filing, DependencyReport)] = []
                for f in annual {
                    if let r = saved[f.accessionNumber] { out.append((f, r)); continue }
                    guard extract else { continue }
                    dependencyStatus = "Claude is reading the \(f.form) filed \(DateFormats.ymd.string(from: f.filedAt))…"
                    let doc = try await provider.filingDocument(t, filing: f)
                    let r = try await analyst.dependencies(company: company, filing: f, document: doc)
                    saved[f.accessionNumber] = r
                    try? await store.save(saved, to: StoreFiles.dependencies)
                    out.append((f, r))
                }
                dependencyReports = out.map { (filing: $0.0, report: $0.1) }
            } catch {
                dependencyError = error.localizedDescription
            }
        }
    }

    /// Loads saved extractions of the latest results releases; with `extract`, asks Claude for the missing ones.
    func loadGuidance(state: AppState, company: String, extract: Bool, releases: Int = 6) {
        guard guidanceStatus == nil else { return }
        let provider = state.filings, t = ticker, store = JSONStore()
        let analyst = state.filingAnalyst()
        guidanceError = nil
        guidanceStatus = "Finding results releases…"
        Task {
            defer { guidanceStatus = nil }
            do {
                let filings = try await provider.filings(t, limit: 300).filter(GuidanceReport.isResultsRelease)
                    .sorted { $0.filedAt > $1.filedAt }.prefix(releases)
                var saved = await store.load([String: SavedGuidance].self, from: StoreFiles.guidance) ?? [:]
                guidancePending = filings.filter { saved[$0.accessionNumber] == nil }.count
                if extract {
                    for (i, f) in filings.enumerated() where saved[f.accessionNumber] == nil {
                        guidanceStatus = "Claude is reading the results release of \(DateFormats.ymd.string(from: f.filedAt)) (\(i + 1) of \(filings.count))…"
                        let doc = try await provider.filingDocument(t, filing: f)
                        let report = try await analyst.guidance(company: company, filing: f, document: doc)
                        saved[f.accessionNumber] = SavedGuidance(ticker: t, filedAt: f.filedAt, report: report)
                        try? await store.save(saved, to: StoreFiles.guidance)
                        guidancePending -= 1
                    }
                }
                guidance = saved.values.filter { $0.ticker == t }.sorted { $0.filedAt > $1.filedAt }
            } catch {
                guidanceError = error.localizedDescription
            }
        }
    }

    /// Loads the saved extraction of the latest proxy statement; with `extract`, asks Claude if it's missing.
    /// The proxy's directors-and-officers ownership then replaces the Form 4 estimate for this company.
    func loadProxy(state: AppState, company: String, extract: Bool) {
        guard proxyStatus == nil else { return }
        let provider = state.filings, t = ticker, store = JSONStore()
        let analyst = state.filingAnalyst()
        proxyError = nil
        proxyStatus = "Finding the latest proxy statement…"
        Task {
            defer { proxyStatus = nil }
            do {
                guard let f = try await provider.filings(t, limit: 300).filter(ProxyReport.isProxy).max(by: { $0.filedAt < $1.filedAt }) else {
                    throw ProviderError.notFound("proxy statement (DEF 14A) for \(t)")
                }
                proxyFiling = f
                var saved = await store.load([String: SavedProxy].self, from: StoreFiles.proxies) ?? [:]
                if saved[f.accessionNumber] == nil, extract {
                    proxyStatus = "Claude is reading the proxy statement filed \(DateFormats.ymd.string(from: f.filedAt))…"
                    let doc = try await provider.filingDocument(t, filing: f)
                    let report = try await analyst.proxy(company: company, filing: f, document: doc)
                    saved[f.accessionNumber] = SavedProxy(ticker: t, filedAt: f.filedAt, report: report)
                    try? await store.save(saved, to: StoreFiles.proxies)
                    state.applyProxyOwnership(Array(saved.values))
                }
                proxy = saved[f.accessionNumber] ?? saved.values.filter { $0.ticker == t }.max { $0.filedAt < $1.filedAt }
            } catch {
                proxyError = error.localizedDescription
            }
        }
    }

    nonisolated static func capture<T>(_ work: @escaping @Sendable () async throws -> T) async -> Loadable<T> {
        do { return .loaded(try await work()) } catch { return .failed(error.localizedDescription) }
    }
}

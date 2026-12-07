import AutoAnalystCore
import Foundation
import Observation

@MainActor
@Observable
final class HypothesisViewModel {
    var input = HypothesisInput()
    var baselines: [MacroKnob: Double] = [:]
    var baselinesLoaded = false

    var context: CompanyContext?
    var projection: Projection?
    var warnings: [String] = []
    var conversation: [ChatTurn] = []
    var thinkingText = ""
    var streamingText = ""
    var isRunning = false
    var status: String?
    var error: String?
    var usage: String?
    var savedID: UUID?
    var model = ""
    private var task: Task<Void, Never>?

    init() {
        input.macro = MacroKnob.allCases.map { MacroAssumption(knob: $0, value: $0.fallbackValue, baseline: nil) }
    }

    /// Clears the current hypothesis (keeps today's macro baselines).
    func startNew(ticker: String) {
        guard !isRunning else { return }
        let macro = input.macro
        input = HypothesisInput(ticker: ticker)
        input.macro = macro
        resetMacro()
        context = nil; projection = nil; warnings = []; conversation = []
        thinkingText = ""; streamingText = ""; error = nil; usage = nil; savedID = nil
    }

    // MARK: Baselines

    func loadBaselines(_ state: AppState) async {
        guard !baselinesLoaded else { return }
        let macro = state.macro
        await withTaskGroup(of: (MacroKnob, Double?).self) { group in
            for knob in MacroKnob.allCases {
                guard let series = knob.series else { continue }
                group.addTask { (knob, try? await macro.latest(series).value) }
            }
            for await (knob, value) in group {
                if let value { baselines[knob] = value }
            }
        }
        for i in input.macro.indices {
            let knob = input.macro[i].knob
            if let b = baselines[knob] {
                input.macro[i].baseline = b
                if !input.macro[i].isAdjustedFromFallback { input.macro[i].value = Self.snap(b, knob) }
            }
        }
        baselinesLoaded = true
    }

    static func snap(_ v: Double, _ knob: MacroKnob) -> Double {
        let snapped = (v / knob.step).rounded() * knob.step
        return min(max(snapped, knob.range.lowerBound), knob.range.upperBound)
    }

    /// Applies a scenario preset (from today's baselines) and adds its event tags.
    func applyPreset(_ preset: MacroPreset) {
        input.macro = preset.apply(to: input.macro)
        for name in preset.tags where !input.tags.contains(where: { $0.name == name }) {
            input.tags.append(EventTag(name: name))
        }
        appliedPreset = preset.name
    }

    var appliedPreset: String?

    func resetMacro() {
        appliedPreset = nil
        for i in input.macro.indices {
            let knob = input.macro[i].knob
            input.macro[i].value = input.macro[i].baseline.map { Self.snap($0, knob) } ?? knob.fallbackValue
        }
    }

    // MARK: Running

    func run(_ state: AppState) {
        guard !isRunning else { return }
        let ticker = input.ticker.trimmingCharacters(in: .whitespaces).uppercased()
        guard !ticker.isEmpty else { error = "Choose a company first."; return }
        input.ticker = ticker
        error = nil; projection = nil; warnings = []; thinkingText = ""; streamingText = ""; usage = nil
        conversation = []; savedID = nil
        isRunning = true
        let engine = state.claudeEngine()
        model = engine.client.model

        task = Task {
            do {
                status = "Gathering company data…"
                let ctx = try await buildContext(state, ticker: ticker)
                context = ctx
                status = "Claude is thinking…"
                let (prompt, stream) = engine.project(input: input, context: ctx)
                conversation.append(ChatTurn(role: "user", displayText: "Initial projection request",
                                             contentJSON: Self.jsonString(prompt)))
                let response = try await consume(stream)
                let p = try HypothesisEngine.parseProjection(response.text)
                projection = p
                warnings = HypothesisEngine.consistencyWarnings(p)
                conversation.append(ChatTurn(role: "assistant", displayText: p.summary, contentJSON: response.contentJSON))
                finish(response)
                save(state)
            } catch is CancellationError {
                status = "Stopped."
            } catch {
                self.error = error.localizedDescription
            }
            isRunning = false
            status = nil
        }
    }

    func followUp(_ question: String, updateProjection: Bool, state: AppState) {
        guard !isRunning, !conversation.isEmpty else { return }
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        error = nil; thinkingText = ""; streamingText = ""
        isRunning = true
        let engine = state.claudeEngine()
        let history = conversation
        let fullText = updateProjection
            ? q + "\n\nRe-run the full projection with this change and return the complete updated projection."
            : q + "\n\nAnswer in prose (markdown is fine). Keep it focused; reference numbers from the projection."

        task = Task {
            do {
                status = updateProjection ? "Updating projection…" : "Claude is answering…"
                let response = try await consume(engine.followUp(conversation: history, question: q,
                                                                 updateProjection: updateProjection))
                conversation.append(ChatTurn(role: "user", displayText: q, contentJSON: Self.jsonString(fullText)))
                if updateProjection {
                    let p = try HypothesisEngine.parseProjection(response.text)
                    projection = p
                    warnings = HypothesisEngine.consistencyWarnings(p)
                    conversation.append(ChatTurn(role: "assistant", displayText: "Updated projection: " + p.summary,
                                                 contentJSON: response.contentJSON))
                } else {
                    conversation.append(ChatTurn(role: "assistant", displayText: response.text, contentJSON: response.contentJSON))
                }
                finish(response)
                save(state)
            } catch is CancellationError {
                status = "Stopped."
            } catch {
                self.error = error.localizedDescription
            }
            isRunning = false
            status = nil
        }
    }

    func stop() { task?.cancel() }

    private func consume(_ stream: AsyncThrowingStream<AnthropicClient.StreamEvent, Error>) async throws -> AnthropicClient.ClaudeResponse {
        for try await event in stream {
            switch event {
            case .thinking(let t): thinkingText += t
            case .text(let t): streamingText += t; status = "Writing…"
            case .done(let r): return r
            }
        }
        throw AnthropicClient.ClaudeError.api("Stream ended without a final message.")
    }

    private func finish(_ r: AnthropicClient.ClaudeResponse) {
        model = r.model
        usage = "\(r.model) · \(r.inputTokens) in / \(r.outputTokens) out tokens" + (r.usedFallback ? " · served by fallback model" : "")
        streamingText = ""
    }

    private func buildContext(_ state: AppState, ticker: String) async throws -> CompanyContext {
        let market = state.market, filings = state.filings, wantAnalyst = input.includeAnalystConsensus
        async let profile = market.profile(ticker)
        async let quote = market.quote(ticker)
        async let raw = Self.attempt { try await market.rawMetrics(ticker) }
        async let news = Self.attempt { try await market.news(ticker, days: 21) }
        async let years = Self.attempt { try await filings.annualFinancials(ticker) }
        async let analyst = Self.attempt { () async throws -> AnalystSummary? in
            guard wantAnalyst else { return nil }
            return try await market.analystSummary(ticker)
        }

        let p = try await profile
        let q = try await quote
        var metrics = ParameterRegistry.normalize(finnhubMetrics: await raw ?? [:], price: q.price)
        let fin = await years ?? []
        let marketCapUSD = p.marketCapMillions.map { $0 * 1e6 }
        metrics.merge(FundamentalsCalculator.derivedValues(fin, marketCapUSD: marketCapUSD)) { current, _ in current }
        let recent = await news ?? []
        let headlines = recent.prefix(15).map { "\(DateFormats.ymd.string(from: $0.date)): \($0.headline)" }
        let analystSummary = await analyst ?? nil
        return CompanyContext(profile: p, price: q.price, metrics: metrics, financials: Array(fin.suffix(6)),
                              headlines: headlines, analyst: analystSummary)
    }

    /// Runs `work`, turning any error into nil (optional data must never block a projection).
    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }

    // MARK: Journal

    func save(_ state: AppState) {
        guard let context else { return }
        let id = savedID ?? UUID()
        savedID = id
        let firstLine = input.thesis.split(separator: "\n").first.map { String($0.prefix(60)) }
        let title = "\(input.ticker): " + (firstLine ?? "Hypothesis")
        let created = state.hypotheses.first { $0.id == id }?.createdAt ?? Date()
        state.upsert(SavedHypothesis(id: id, title: title, createdAt: created, input: input, context: context,
                                     projection: projection, conversation: conversation, model: model))
    }

    func load(_ h: SavedHypothesis) {
        input = h.input
        // Keep any knobs added since the hypothesis was saved.
        for knob in MacroKnob.allCases where !input.macro.contains(where: { $0.knob == knob }) {
            input.macro.append(MacroAssumption(knob: knob, value: knob.fallbackValue, baseline: baselines[knob]))
        }
        context = h.context
        projection = h.projection
        warnings = h.projection.map(HypothesisEngine.consistencyWarnings) ?? []
        conversation = h.conversation
        savedID = h.id
        model = h.model
        error = nil
        baselinesLoaded = true
    }

    static func jsonString(_ text: String) -> String {
        (try? JSONSerialization.data(withJSONObject: [["type": "text", "text": text]]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

private extension MacroAssumption {
    var isAdjustedFromFallback: Bool { abs(value - knob.fallbackValue) > knob.step / 2 }
}

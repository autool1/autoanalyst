import AutoAnalystCore
import SwiftUI

/// Runs the current macro scenario (sliders, events, narrative) across every watchlist company in one
/// Claude call and ranks them by base-case return under the scenario.
@MainActor
struct WatchlistScenarioSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let input: HypothesisInput

    @State private var status = ""
    @State private var thinking = ""
    @State private var running = false
    @State private var error: String?
    @State private var result: WatchlistScenarioResult?
    @State private var names: [String: String] = [:]
    @State private var task: Task<Void, Never>?
    @State private var sort: Sort = .base

    enum Sort: String, CaseIterable, Identifiable {
        case base = "Base case", bull = "Bull case", bear = "Bear case", ticker = "Ticker"
        var id: String { rawValue }
    }

    static let maxCompanies = 25

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Scenario across your watchlist").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { task?.cancel(); dismiss() }
            }
            Text(scenarioLine).font(.callout).foregroundStyle(.secondary)
            DisclaimerBanner()

            if running {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(status).font(.callout)
                    Spacer()
                    Button("Stop") { task?.cancel(); running = false }
                }
                if !thinking.isEmpty {
                    Text(thinking.suffix(400)).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }

            if let result {
                Text(result.scenarioSummary).font(.callout)
                Picker("Sort by", selection: $sort) { ForEach(Sort.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).frame(maxWidth: 420)
                Table(sorted(result.rows)) {
                    TableColumn("Company") { r in
                        VStack(alignment: .leading) {
                            Text(r.ticker).font(.callout.weight(.semibold))
                            Text(names[r.ticker] ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 120, ideal: 150)
                    TableColumn("Exposure") { r in
                        Text(r.exposure.capitalized).foregroundStyle(exposureColor(r.exposure))
                    }
                    .width(90)
                    TableColumn("Bear") { r in pct(r.bearReturnPercent) }.width(60)
                    TableColumn("Base") { r in pct(r.baseReturnPercent).fontWeight(.semibold) }.width(60)
                    TableColumn("Bull") { r in pct(r.bullReturnPercent) }.width(60)
                    TableColumn("Confidence") { r in Text(r.confidence.capitalized).foregroundStyle(.secondary) }.width(80)
                    TableColumn("Key driver & rationale") { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.keyDriver).font(.callout.weight(.medium))
                            Text(r.rationale).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                        }
                    }
                }
                .frame(minHeight: 280)
                if !result.portfolioObservations.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Across the list").font(.caption.weight(.semibold))
                        ForEach(result.portfolioObservations, id: \.self) { Text("• " + $0).font(.callout) }
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 900, minHeight: 560)
        .onAppear { if result == nil && !running { run() } }
    }

    private var scenarioLine: String {
        let changed = input.macro.filter(\.isAdjusted).map { "\($0.knob.name) \($0.knob.format($0.value))" }
        var parts = ["Horizon \(input.horizon.rawValue)"]
        parts.append(changed.isEmpty ? "macro at today's values" : changed.joined(separator: ", "))
        if !input.tags.isEmpty { parts.append("events: " + input.tags.map(\.name).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func sorted(_ rows: [WatchlistScenarioResult.Row]) -> [WatchlistScenarioResult.Row] {
        switch sort {
        case .base: return rows.sorted { $0.baseReturnPercent > $1.baseReturnPercent }
        case .bull: return rows.sorted { $0.bullReturnPercent > $1.bullReturnPercent }
        case .bear: return rows.sorted { $0.bearReturnPercent > $1.bearReturnPercent }
        case .ticker: return rows.sorted { $0.ticker < $1.ticker }
        }
    }

    private func pct(_ v: Double) -> Text {
        Text(String(format: "%+.0f%%", v)).foregroundColor(v >= 0 ? .green : .red)
    }

    private func exposureColor(_ e: String) -> Color {
        switch e {
        case "beneficiary": return .green
        case "hurt": return .red
        default: return .secondary
        }
    }

    @MainActor private func run() {
        guard state.hasAnthropicKey else { error = "Add an Anthropic API key in Settings first."; return }
        let tickers = Array(state.watchlist.prefix(Self.maxCompanies))
        let market = state.market, universe = state.universe, assistant = state.researchAssistant(), scenario = input
        running = true
        error = nil
        task = Task {
            do {
                var briefs: [CompanyBrief] = []
                for (n, t) in tickers.enumerated() {
                    try Task.checkCancellation()
                    status = "Gathering data \(n + 1)/\(tickers.count): \(t)"
                    briefs.append(await Self.brief(t, market: market, universe: universe))
                }
                names = Dictionary(briefs.map { ($0.ticker, $0.name) }, uniquingKeysWith: { a, _ in a })
                status = "Claude is assessing \(briefs.count) companies…"
                var finalResponse: AnthropicClient.ClaudeResponse?
                for try await event in assistant.scenarioAcross(input: scenario, companies: briefs) {
                    switch event {
                    case .thinking(let t): thinking += t
                    case .text: status = "Writing results…"
                    case .done(let r): finalResponse = r
                    }
                }
                guard let r = finalResponse else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
                if r.stopReason == "refusal" { throw AnthropicClient.ClaudeError.refused(nil) }
                if r.stopReason == "max_tokens" { throw AnthropicClient.ClaudeError.truncated }
                result = try ResearchAssistant.decode(WatchlistScenarioResult.self, from: r.text)
                if state.watchlist.count > Self.maxCompanies {
                    error = "Only the first \(Self.maxCompanies) watchlist companies were included."
                }
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self.error = error.localizedDescription
            }
            running = false
        }
    }

    /// Uses the synced universe when possible; otherwise fetches a snapshot.
    nonisolated static func brief(_ ticker: String, market: any MarketDataProvider, universe: [UniverseEntry]) async -> CompanyBrief {
        if let e = universe.first(where: { $0.ticker == ticker }) {
            return CompanyBrief(ticker: ticker, name: e.name, sector: e.sector, price: nil, metrics: e.values)
        }
        async let profile = attempt { try await market.profile(ticker) }
        async let quote = attempt { try await market.quote(ticker) }
        async let raw = attempt { try await market.rawMetrics(ticker) }
        let p = await profile, q = await quote
        let metrics = ParameterRegistry.normalize(finnhubMetrics: await raw ?? [:], price: q?.price)
        return CompanyBrief(ticker: ticker, name: p?.name ?? ticker, sector: p?.sector, price: q?.price, metrics: metrics)
    }

    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

import AutoAnalystCore
import SwiftUI

/// Nearest neighbours in the synced universe by financial profile, optionally re-ranked by Claude for
/// business-model similarity.
@MainActor
struct SimilarCompaniesCard: View {
    @Environment(AppState.self) private var state
    let model: CompanyViewModel
    @State private var mode: SimilarityMode = .business
    @State private var sameSector = false
    @State private var cheaperOnly = false
    @State private var rerank: SimilarRerank?
    @State private var reranking = false
    @State private var error: String?

    private var target: UniverseEntry? {
        if let e = state.universe.first(where: { $0.ticker == model.ticker }) { return e }
        guard let metrics = model.metrics.value, let p = model.profile.value else { return nil }
        return UniverseEntry(ticker: model.ticker, name: p.name, sector: p.sector, country: p.country, exchange: p.exchange, values: metrics)
    }

    var body: some View {
        SectionCard(title: "Similar companies", subtitle: "Closest financial profiles in your synced universe (growth, margins, returns, leverage, size, capital intensity).") {
            HStack {
                Picker("", selection: $mode) { ForEach(SimilarityMode.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320)
                Toggle("Same sector", isOn: $sameSector)
                Toggle("Cheaper on P/E", isOn: $cheaperOnly)
                Spacer()
                Button {
                    runRerank()
                } label: { Label(reranking ? "Re-ranking…" : "Re-rank by business model", systemImage: "sparkles") }
                    .disabled(!state.hasAnthropicKey || reranking || results.isEmpty)
            }
            .font(.callout)
            if state.universe.count < 50 {
                Text("Sync the screening universe (Thesis Profiles → Sync) for meaningful results.").font(.caption).foregroundStyle(.secondary)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let rerank { Text(rerank.note).font(.caption).foregroundStyle(.secondary) }
            if results.isEmpty {
                Text(target == nil ? "Waiting for this company's metrics…" : "No close matches with enough comparable data.")
                    .foregroundStyle(.secondary)
            }
            ForEach(ordered) { r in
                HStack(alignment: .firstTextBaseline) {
                    Button(r.entry.ticker) { state.openCompany(r.entry.ticker) }.buttonStyle(.link)
                        .font(.callout.monospaced().weight(.semibold)).frame(width: 70, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.entry.name).font(.callout).lineLimit(1)
                        if let why = rerank?.items.first(where: { $0.ticker == r.entry.ticker })?.why {
                            Text(why).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Closest on " + r.closest.map(\.definition.name).joined(separator: ", ")
                                 + " · differs most on " + r.biggestDifferences.map(\.definition.name).joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    Text(r.entry.sector ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 140, alignment: .trailing)
                    Text("P/E " + Fmt.param(.peTTM, r.entry.value(.peTTM))).font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
                    scoreBadge(r)
                    Button { state.addToComparison(r.entry.ticker) } label: { Image(systemName: "rectangle.split.3x1") }
                        .buttonStyle(.borderless).help("Add to Compare")
                }
            }
        }
        .onChange(of: mode) { _, _ in rerank = nil }
        .onChange(of: sameSector) { _, _ in rerank = nil }
        .onChange(of: cheaperOnly) { _, _ in rerank = nil }
    }

    private var results: [SimilarCompany] {
        guard let target else { return [] }
        return SimilarityFinder.find(target: target, universe: state.universe, mode: mode, sameSector: sameSector, cheaperOnly: cheaperOnly)
    }

    /// Claude's order when re-ranked, otherwise metric similarity.
    private var ordered: [SimilarCompany] {
        let base = results
        guard let rerank else { return base }
        let rank = Dictionary(uniqueKeysWithValues: rerank.items.enumerated().map { ($0.element.ticker, $0.offset) })
        return base.sorted { (rank[$0.entry.ticker] ?? 999) < (rank[$1.entry.ticker] ?? 999) }
    }

    private func scoreBadge(_ r: SimilarCompany) -> some View {
        let business = rerank?.items.first { $0.ticker == r.entry.ticker }?.businessSimilarity
        return VStack(alignment: .trailing, spacing: 0) {
            Text("\(Int(r.similarity))").font(.callout.monospacedDigit().weight(.semibold))
            Text(business.map { "biz \(Int($0))" } ?? "metrics").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: 54, alignment: .trailing)
    }

    private func runRerank() {
        guard let target else { return }
        let candidates = results
        let prompt = SimilarRerank.prompt(target: target, description: model.profile.value?.description, candidates: candidates)
        let client = AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: "medium")
        reranking = true
        error = nil
        Task {
            do {
                var response: AnthropicClient.ClaudeResponse?
                for try await e in client.stream(system: SimilarRerank.systemPrompt, messages: [.init(role: "user", content: prompt)],
                                                 schema: SimilarRerank.jsonSchema, maxTokens: 8_000) {
                    if case .done(let r) = e { response = r }
                }
                guard let r = response else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
                rerank = try ResearchAssistant.decode(SimilarRerank.self, from: r.text)
            } catch {
                self.error = error.localizedDescription
            }
            reranking = false
        }
    }
}

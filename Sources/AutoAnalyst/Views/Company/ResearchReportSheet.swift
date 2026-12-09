import AutoAnalystCore
import Observation
import SwiftUI

/// Writes an initiation-style report on one company with the research agent and the user's saved research.
@MainActor
@Observable
final class ResearchReportModel {
    let ticker: String
    var body = ""
    var sources: [AgentSource] = []
    var charts: [(offset: Int, chart: AgentChart)] = []
    var steps: [String] = []
    var running = false
    var error: String?
    var model = ""
    var saved: [SavedResearchReport] = []
    var showingSaved: SavedResearchReport?
    private var task: Task<Void, Never>?

    init(ticker: String) { self.ticker = ticker }

    func loadSaved() async {
        let all = await JSONStore().load([SavedResearchReport].self, from: StoreFiles.researchReports) ?? []
        saved = all.filter { $0.ticker == ticker }.sorted { $0.date > $1.date }
        if body.isEmpty { showingSaved = saved.first }
    }

    func write(state: AppState, company: String) {
        guard !running else { return }
        running = true
        error = nil
        body = ""
        sources = []
        charts = []
        steps = []
        showingSaved = nil
        let t = ticker
        let env = AgentEnvironment(market: state.market, filings: state.filings, prices: state.prices, macro: state.macro,
                                   universe: state.universe, watchlist: state.watchlist, hypotheses: state.hypotheses,
                                   profiles: state.profiles, notes: state.notes)
        let client = AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: state.claudeEffort)
        let filingsProvider = state.filings, notes = state.notes[t], hypotheses = state.hypotheses.filter { $0.input.ticker == t }
        task = Task {
            defer { running = false }
            do {
                let research = await Self.savedResearch(ticker: t, filings: filingsProvider, notes: notes, hypotheses: hypotheses)
                let question = ResearchReportBrief.question(company: company, ticker: t, savedResearch: research)
                for try await event in ResearchAgent(client: client, env: env).run(history: [], question: question, onMessages: { _ in }) {
                    switch event {
                    case .text(let s): body += s
                    case .toolCall(_, let name, let summary): steps.append(name + (summary.isEmpty ? "" : " (\(summary))"))
                    case .sources(let s): sources += s
                    case .chart(let c): charts.append((body.count, c))
                    case .usage(let m, _, _): model = m
                    default: break
                    }
                }
                await save(company: company)
            } catch let e where e is CancellationError || Task.isCancelled {
                error = "Stopped."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func stop() { task?.cancel() }

    func markdown(company: String) -> String {
        if let s = showingSaved { return s.markdown }
        return ResearchReportBrief.markdown(title: "\(company) (\(ticker)): research report", body: body, sources: sources,
                                            model: model.isEmpty ? "Claude" : model)
    }

    private func save(company: String) async {
        guard !body.isEmpty else { return }
        let store = JSONStore()
        var all = await store.load([SavedResearchReport].self, from: StoreFiles.researchReports) ?? []
        all.insert(SavedResearchReport(ticker: ticker, markdown: markdown(company: company)), at: 0)
        // Keep the five newest per company.
        var kept: [String: Int] = [:]
        all = all.filter { r in kept[r.ticker, default: 0] += 1; return kept[r.ticker]! <= 5 }
        try? await store.save(all, to: StoreFiles.researchReports)
        saved = all.filter { $0.ticker == ticker }
    }

    /// The company's saved extractions, notes and hypotheses.
    nonisolated static func savedResearch(ticker t: String, filings: any FilingsProvider, notes: String?,
                                          hypotheses: [SavedHypothesis]) async -> String {
        let store = JSONStore()
        let deps = await store.load([String: DependencyReport].self, from: StoreFiles.dependencies) ?? [:]
        let latest10K = (try? await filings.filings(t, limit: 300))?
            .filter { ["10-K", "20-F", "40-F"].contains($0.form.uppercased()) }.max { $0.filedAt < $1.filedAt }
        let guidance = (await store.load([String: SavedGuidance].self, from: StoreFiles.guidance) ?? [:]).values.filter { $0.ticker == t }
        let proxy = (await store.load([String: SavedProxy].self, from: StoreFiles.proxies) ?? [:]).values
            .filter { $0.ticker == t }.max { $0.filedAt < $1.filedAt }
        return ResearchReportBrief.savedResearch(dependencies: latest10K.flatMap { deps[$0.accessionNumber] },
                                                 guidance: guidance.isEmpty ? nil : GuidanceTrack.build(Array(guidance)),
                                                 proxy: proxy?.report, notes: notes, hypotheses: hypotheses)
    }
}

@MainActor
struct ResearchReportSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State var model: ResearchReportModel
    let company: String

    /// The report text split where charts were drawn.
    private var segments: [(text: String, chart: AgentChart?)] {
        var out: [(String, AgentChart?)] = []
        var start = model.body.startIndex
        for (offset, chart) in model.charts {
            let end = model.body.index(model.body.startIndex, offsetBy: min(offset, model.body.count), limitedBy: model.body.endIndex) ?? model.body.endIndex
            let cut = max(start, end)
            out.append((String(model.body[start..<cut]), chart))
            start = cut
        }
        out.append((String(model.body[start...]), nil))
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Research report: \(company)").font(.title3.weight(.semibold))
                    Text("Written by Claude with the app's data tools and your saved research. Research only, not advice.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.running {
                    ProgressView().controlSize(.small)
                    Button("Stop") { model.stop() }
                } else {
                    Button {
                        model.write(state: state, company: company)
                    } label: {
                        Label(model.saved.isEmpty ? "Write report" : "Write a new version", systemImage: "sparkles")
                    }
                    .disabled(!state.hasAnthropicKey)
                    Button {
                        ReportExporter.export(markdown: model.markdown(company: company), title: "\(company) research report",
                                              suggestedName: "\(model.ticker) research report")
                    } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .disabled(model.body.isEmpty && model.showingSaved == nil)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .frame(minWidth: 820, idealWidth: 900, minHeight: 620, idealHeight: 760)
        .task { await model.loadSaved() }
    }

    @ViewBuilder private var content: some View {
        if !state.hasAnthropicKey && model.showingSaved == nil {
            Label("Needs an Anthropic API key (Settings → Claude).", systemImage: "key").foregroundStyle(.secondary)
        }
        if let e = model.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        if model.running || !model.steps.isEmpty, model.showingSaved == nil {
            DisclosureGroup("\(model.running ? "Gathering data" : "Used") · \(model.steps.count) tool call\(model.steps.count == 1 ? "" : "s")") {
                ForEach(Array(model.steps.enumerated()), id: \.offset) { _, s in Text(s).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }
            .font(.caption)
        }
        if let saved = model.showingSaved {
            Text("Saved \(saved.date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
            MarkdownText(saved.markdown)
        } else if !model.body.isEmpty {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                if !seg.text.isEmpty { MarkdownText(ResearchAgent.linkCitations(seg.text, sources: model.sources)) }
                if let c = seg.chart { AgentChartView(chart: c) }
            }
            if !model.sources.isEmpty, !model.running { SourcesList(sources: model.sources) }
        } else if !model.running {
            Text("The report covers the business, the multi-year financial trend, valuation against the sector and the company's own history (with a DCF), quality and capital allocation, ownership and insiders, risks, what to watch and what would change the view. It uses your saved research on this company (annual report, guidance and proxy extractions, notes and hypotheses). It takes a minute or two.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if model.saved.count > 1 {
            Divider()
            Text("Earlier versions").font(.caption.weight(.semibold))
            ForEach(model.saved) { r in
                Button(r.date.formatted(date: .abbreviated, time: .shortened)) { model.showingSaved = r }.buttonStyle(.link).font(.caption)
            }
        }
    }
}

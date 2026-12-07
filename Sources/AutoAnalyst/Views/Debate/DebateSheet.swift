import AutoAnalystCore
import SwiftUI

@MainActor
struct DebateSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let ticker: String

    @State private var thesis = ""
    @State private var result = DebateResult()
    @State private var status = ""
    @State private var running = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var companyName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Bull vs bear: \(ticker)").font(.title2.weight(.semibold))
                Spacer()
                if result.verdict != nil {
                    Button {
                        ReportExporter.export(markdown: DebateEngine.markdown(result, company: companyName.isEmpty ? ticker : companyName),
                                              title: "Bull vs bear \(ticker)", suggestedName: "\(ticker) bull vs bear")
                    } label: { Label("Export", systemImage: "square.and.arrow.up") }
                }
                Button("Close") { task?.cancel(); dismiss() }
            }
            Text("Two analysts argue opposite sides from the same data, rebut each other, and a moderator summarises the cruxes. Research only — not advice.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .bottom) {
                TextField("Optional: the thesis to put on trial (e.g. “margins can expand to 30% as the new plant ramps”)", text: $thesis, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...3)
                if running {
                    ProgressView().controlSize(.small)
                    Button("Stop") { task?.cancel(); running = false }
                } else {
                    Button(result.bull == nil ? "Start debate" : "Run again") { start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!state.hasAnthropicKey)
                }
            }
            if running { Text(status).font(.caption).foregroundStyle(.secondary) }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let v = result.verdict { verdict(v) }
                    HStack(alignment: .top, spacing: 14) {
                        side("Bull", color: .green, c: result.bull, rebuttal: result.bullRebuttal)
                        side("Bear", color: .red, c: result.bear, rebuttal: result.bearRebuttal)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(minWidth: 980, minHeight: 680)
        .onAppear {
            if thesis.isEmpty, let h = state.hypotheses.first(where: { $0.input.ticker == ticker }) { thesis = h.input.thesis }
        }
    }

    private func verdict(_ v: DebateVerdict) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Moderator").font(.headline)
                Text("Evidence \(v.evidenceBalance)").font(.caption.weight(.bold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }
            Text(v.balanceRationale).font(.callout)
            Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow { Text("Strongest bull point").font(.caption.weight(.semibold)).foregroundStyle(.green); Text(v.strongestBullPoint).font(.callout) }
                GridRow { Text("Strongest bear point").font(.caption.weight(.semibold)).foregroundStyle(.red); Text(v.strongestBearPoint).font(.callout) }
            }
            Text("What would settle it").font(.caption.weight(.semibold)).padding(.top, 4)
            ForEach(v.cruxes, id: \.self) { c in
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.question).font(.callout.weight(.medium))
                    Text("Watch: \(c.whatToWatch)").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !v.blindSpots.isEmpty {
                Text("Blind spots").font(.caption.weight(.semibold)).padding(.top, 4)
                ForEach(v.blindSpots, id: \.self) { Text("• " + $0).font(.callout) }
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func side(_ title: String, color: Color, c: DebateCase?, rebuttal: DebateRebuttal?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(color)
            if let c {
                Text(c.headline).font(.callout.weight(.semibold))
                ForEach(Array(c.arguments.enumerated()), id: \.offset) { i, a in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(i + 1). \(a.claim)").font(.callout.weight(.medium))
                        Text(a.evidence).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Would change my mind: \(c.whatWouldChangeMyMind)").font(.caption).italic()
            } else if running {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let r = rebuttal {
                Divider()
                Text("Rebuttal").font(.caption.weight(.semibold))
                ForEach(r.points, id: \.self) { p in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("“\(p.opponentClaim)”").font(.caption).foregroundStyle(.secondary)
                        Text(p.response).font(.callout)
                    }
                }
                Text("Concedes: \(r.concession)").font(.caption).italic()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(color.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func start() {
        let market = state.market, filings = state.filings, t = ticker, text = thesis
        let engine = DebateEngine(client: AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: state.claudeEffort))
        result = DebateResult()
        running = true
        error = nil
        status = "Gathering company data…"
        task = Task {
            do {
                let context = try await CompanyContext.fetch(market: market, filings: filings, ticker: t, includeAnalyst: false, newsDays: 30)
                companyName = context.profile.name
                for try await e in engine.run(context: context, thesis: text) {
                    switch e {
                    case .status(let s): status = s
                    case .updated(let r): result = r
                    }
                }
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self.error = error.localizedDescription
            }
            running = false
        }
    }
}

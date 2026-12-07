import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct QuarterlyResultsCard: View {
    @Environment(AppState.self) private var state
    let model: CompanyViewModel
    @State private var rows: Loadable<[QuarterComparison]> = .idle
    @State private var digest = ""
    @State private var digesting = false
    @State private var error: String?

    var body: some View {
        SectionCard(title: "Quarterly results", subtitle: "From SEC XBRL. Fourth quarters are derived as the annual figure minus Q1–Q3 (marked *).") {
            switch rows {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity, minHeight: 50)
            case .failed(let m):
                Label(m, systemImage: "info.circle").foregroundStyle(.secondary)
            case .loaded(let comps):
                if comps.isEmpty {
                    Text("No quarterly data found.").foregroundStyle(.secondary)
                } else {
                    charts(comps)
                    table(comps)
                    HStack {
                        Button {
                            explain(comps)
                        } label: { Label(digesting ? "Reading…" : "What changed? (Claude)", systemImage: "sparkles") }
                            .disabled(!state.hasAnthropicKey || digesting)
                        if digesting { ProgressView().controlSize(.small) }
                    }
                    if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    if !digest.isEmpty { MarkdownText(digest).textSelection(.enabled) }
                }
            }
        }
        .task(id: model.filings.value?.count) { await load() }
    }

    private func charts(_ comps: [QuarterComparison]) -> some View {
        let ordered = comps.prefix(12).reversed()
        return HStack(spacing: 16) {
            Chart(Array(ordered), id: \.row.periodEnd) { c in
                BarMark(x: .value("Quarter", c.row.label), y: .value("Revenue", c.row.revenue ?? 0))
                    .foregroundStyle(c.row.derived ? Color.accentColor.opacity(0.45) : Color.accentColor.opacity(0.8))
            }
            .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(FilingFormat.compact(d, unit: "USD")).font(.caption2) } } } }
            .frame(height: 150)
            Chart(Array(ordered), id: \.row.periodEnd) { c in
                if let m = c.row.operatingMargin {
                    LineMark(x: .value("Quarter", c.row.label), y: .value("Operating margin", m)).symbol(.circle)
                }
            }
            .chartYAxisLabel("Operating margin %")
            .frame(height: 150)
        }
    }

    private func table(_ comps: [QuarterComparison]) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("Quarter").gridColumnAlignment(.leading)
                Text("Revenue"); Text("YoY"); Text("QoQ"); Text("Gross m."); Text("Op. m."); Text("Δ op. m. YoY"); Text("EPS"); Text("EPS YoY")
            }
            .font(.caption.weight(.semibold))
            ForEach(comps.prefix(9), id: \.row.periodEnd) { c in
                GridRow {
                    Text(c.row.label + (c.row.derived ? "*" : ""))
                    Text(c.row.revenue.map { FilingFormat.compact($0, unit: "USD") } ?? "–")
                    pct(c.revenueYoY)
                    pct(c.revenueQoQ)
                    Text(c.row.grossMargin.map { String(format: "%.1f%%", $0) } ?? "–")
                    Text(c.row.operatingMargin.map { String(format: "%.1f%%", $0) } ?? "–")
                    Text(c.operatingMarginChangeYoY.map { String(format: "%+.1f pp", $0) } ?? "–")
                        .foregroundStyle(Fmt.change(c.operatingMarginChangeYoY))
                    Text(c.row.eps.map { String(format: "%.2f", $0) } ?? "–")
                    pct(c.epsYoY)
                }
                .font(.callout.monospacedDigit())
            }
        }
    }

    private func pct(_ v: Double?) -> some View {
        Text(v.map { String(format: "%+.1f%%", $0) } ?? "–").foregroundStyle(Fmt.change(v))
    }

    private func load() async {
        guard let filings = model.filings.value else { return }
        let provider = state.filings, t = model.ticker
        let q = filings.first { $0.form.uppercased() == "10-Q" }
        let k = filings.first { $0.form.uppercased() == "10-K" }
        guard q != nil || k != nil else { rows = .failed("No 10-Q or 10-K filings found."); return }
        rows = .loading
        async let qn = Self.attempt { () async throws -> FilingNumbers? in
            guard let q else { return nil }
            return try await provider.filingNumbers(t, filing: q)
        }
        async let kn = Self.attempt { () async throws -> FilingNumbers? in
            guard let k else { return nil }
            return try await provider.filingNumbers(t, filing: k)
        }
        let quarters = ResultsTracker.quarters(quarterly: (await qn) ?? nil, annual: (await kn) ?? nil)
        rows = .loaded(ResultsTracker.comparisons(quarters))
    }

    private func explain(_ comps: [QuarterComparison]) {
        guard let filings = model.filings.value else { return }
        let provider = state.filings, t = model.ticker
        let latest = filings.first { ["10-Q", "10-K"].contains($0.form.uppercased()) }
        let client = AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: "medium")
        let company = model.profile.value?.name ?? t
        digesting = true
        digest = ""
        error = nil
        Task {
            var mdna: String?
            if let latest, let doc = try? await provider.filingDocument(t, filing: latest) {
                mdna = (doc.section("2") ?? doc.section("7"))?.text
            }
            do {
                for try await e in client.stream(system: ResultsTracker.systemPrompt,
                                                 messages: [.init(role: "user", content: ResultsTracker.prompt(company: company, comparisons: comps, mdna: mdna))],
                                                 maxTokens: 6_000) {
                    if case .text(let s) = e { digest += s }
                }
            } catch {
                self.error = error.localizedDescription
            }
            digesting = false
        }
    }

    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

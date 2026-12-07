import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct EarningsReactionsCard: View {
    @Environment(AppState.self) private var state
    let model: CompanyViewModel
    @State private var summary: Loadable<EarningsReactionSummary?> = .idle

    var body: some View {
        SectionCard(title: "How the stock reacts to results",
                    subtitle: "Two-day moves around each results release (8-K Item 2.02), net of the S&P 500 (SPY) where available.") {
            switch summary {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity, minHeight: 40)
            case .failed(let m):
                Label(m, systemImage: "info.circle").foregroundStyle(.secondary)
            case .loaded(nil):
                Text("No results releases with price data found.").foregroundStyle(.secondary)
            case .loaded(let s?):
                HStack(spacing: 12) {
                    StatTile(title: "Typical move (avg abs.)", value: String(format: "±%.1f%%", s.averageAbsoluteMove))
                    StatTile(title: "Median move", value: String(format: "%+.1f%%", s.medianMove), tint: Fmt.change(s.medianMove))
                    StatTile(title: "Up after results", value: String(format: "%.0f%% of %d", s.positiveShare, s.reactions.count))
                    if let d = s.driftContinuation {
                        StatTile(title: "Drift after day 2", value: String(format: "corr %.2f", d),
                                 detail: d > 0.2 ? "moves tend to continue" : (d < -0.2 ? "moves tend to reverse" : "no clear pattern"))
                    }
                }
                Chart(s.reactions.reversed()) { r in
                    BarMark(x: .value("Release", r.filed, unit: .day), y: .value("Move %", r.excess ?? r.twoDay))
                        .foregroundStyle((r.excess ?? r.twoDay) >= 0 ? Color.green.opacity(0.75) : Color.red.opacity(0.75))
                }
                .chartYAxisLabel("2-day move, % (net of market where available)")
                .frame(height: 170)
                Text("Past reactions describe how the market has treated this company's reports; they don't predict the next one.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .task(id: model.filings.value?.count) { await load() }
    }

    private func load() async {
        guard let filings = model.filings.value else { return }
        let dates = EarningsReactions.resultFilingDates(filings)
        guard !dates.isEmpty else { summary = .loaded(nil); return }
        summary = .loading
        let prices = state.prices, t = model.ticker
        let from = (dates.min() ?? Date()).addingTimeInterval(-15 * 86_400)
        async let stock = Self.attempt { try await prices.history(t, from: from, to: Date()) }
        async let market = Self.attempt { try await prices.history("SPY", from: from, to: Date()) }
        let bars = await stock ?? [], bench = await market ?? []
        summary = bars.isEmpty ? .failed("No price history available.") : .loaded(EarningsReactions.compute(eventDates: dates, bars: bars, benchmark: bench))
    }

    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

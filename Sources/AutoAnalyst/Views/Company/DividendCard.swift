import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct DividendCard: View {
    @Environment(AppState.self) private var state
    let model: CompanyViewModel
    @State private var bars: [PriceBar] = []

    private var analysis: DividendAnalysis? {
        guard let fin = model.financials.value else { return nil }
        return DividendAnalyzer.analyze(financials: fin, bars: bars, currentPrice: model.quote?.price,
                                        interestCoverage: model.metrics.value?[ParameterID.interestCoverage.rawValue])
    }

    var body: some View {
        SectionCard(title: "Dividends", subtitle: "From SEC filings: dividends per share, coverage and yield vs the company's own history.") {
            if let a = analysis {
                HStack(spacing: 12) {
                    StatTile(title: "Safety", value: "\(a.safetyScore) · \(a.safetyLabel)",
                             tint: a.safetyScore >= 75 ? .green : (a.safetyScore >= 55 ? .primary : (a.safetyScore >= 35 ? .orange : .red)))
                    StatTile(title: "Yield", value: a.currentYield.map { String(format: "%.2f%%", $0) } ?? "–",
                             detail: a.medianYield.map { String(format: "median %.2f%%", $0) })
                    StatTile(title: "Growth streak", value: "\(a.growthStreak) yr\(a.growthStreak == 1 ? "" : "s")")
                    StatTile(title: "5-yr dividend CAGR", value: a.cagr5.map { String(format: "%.1f%%", $0) } ?? "–")
                }
                if let p = a.yieldPercentile {
                    Text(p >= 70 ? "The yield is high relative to its own history (often a sign the price is low, or the market doubts the payout)."
                         : p <= 30 ? "The yield is low relative to its own history." : "The yield is near the middle of its own history.")
                        .font(.callout)
                }
                HStack(alignment: .top, spacing: 18) {
                    Chart(a.years) { y in
                        BarMark(x: .value("FY", String(y.fiscalYear)), y: .value("DPS", y.dps))
                            .foregroundStyle(Color.accentColor.opacity(0.75))
                    }
                    .chartYAxisLabel("Dividends per share ($)")
                    .frame(width: 340, height: 170)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(a.factors) { f in
                            HStack(alignment: .firstTextBaseline) {
                                Circle().fill(f.score >= 0.7 ? Color.green : (f.score >= 0.4 ? Color.orange : Color.red)).frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 0) {
                                    HStack { Text(f.name).font(.callout.weight(.medium)); Text(f.value).font(.callout.monospacedDigit()) }
                                    Text(f.note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Text("Safety is a transparent checklist score, not a prediction. History covers the fiscal years in SEC data (up to 10).")
                    .font(.caption2).foregroundStyle(.tertiary)
            } else if case .loading = model.financials {
                ProgressView().frame(maxWidth: .infinity, minHeight: 40)
            } else {
                Text("No dividends in the available SEC history.").foregroundStyle(.secondary)
            }
        }
        .task(id: model.ticker) {
            let prices = state.prices, t = model.ticker
            bars = (try? await prices.history(t, from: Date().addingTimeInterval(-3_660 * 86_400), to: Date())) ?? []
        }
    }
}

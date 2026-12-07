import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct CapitalAllocationCard: View {
    @Environment(AppState.self) private var state
    let model: CompanyViewModel
    @State private var bars: [PriceBar] = []

    var body: some View {
        SectionCard(title: "Capital allocation", subtitle: "Where operating cash went, what it earned, and whether buybacks happened at good prices. From SEC filings.") {
            if let fin = model.financials.value, let r = CapitalAllocationAnalyzer.analyze(financials: fin, bars: bars) {
                HStack(spacing: 12) {
                    StatTile(title: "Average ROIC", value: r.averageROIC.map { String(format: "%.1f%%", $0) } ?? "–",
                             tint: (r.averageROIC ?? 0) > 12 ? .green : .primary)
                    StatTile(title: "Incremental ROIC", value: r.incrementalROIC.map { String(format: "%.0f%%", $0) } ?? "–")
                    StatTile(title: "Reinvestment rate", value: r.reinvestmentRate.map { String(format: "%.0f%% of NOPAT", $0) } ?? "–")
                    StatTile(title: "Net share change", value: r.netShareChange.map { String(format: "%+.1f%%", $0) } ?? "–",
                             tint: (r.netShareChange ?? 0) > 1 ? .red : ((r.netShareChange ?? 0) < -1 ? .green : .primary))
                    StatTile(title: "Buyback P/E vs median", value: r.buybackWeightedPE.map { pe in
                        String(format: "%.1f vs %.1f", pe, r.medianPE ?? 0) } ?? "–")
                }
                ForEach(r.verdicts, id: \.self) { Text("• " + $0).font(.callout) }
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading) {
                        Text("Uses of \(FilingFormat.compact(r.totalOperatingCashFlow, unit: "USD")) operating cash flow, \(r.years.first.map { String($0.fiscalYear) } ?? "")–\(r.years.last.map { String($0.fiscalYear) } ?? "")")
                            .font(.caption.weight(.semibold))
                        Chart(r.uses) { u in
                            BarMark(x: .value("Share of CFO", u.share), y: .value("Use", u.label))
                                .foregroundStyle(Color.accentColor.opacity(0.75))
                                .annotation(position: .trailing) { Text(String(format: "%.0f%%", u.share)).font(.caption2) }
                        }
                        .frame(height: max(120, CGFloat(r.uses.count) * 28))
                    }
                    VStack(alignment: .leading) {
                        Text("ROIC by year").font(.caption.weight(.semibold))
                        Chart(r.years.filter { $0.roic != nil }) { y in
                            BarMark(x: .value("FY", String(y.fiscalYear)), y: .value("ROIC %", y.roic ?? 0))
                                .foregroundStyle((y.roic ?? 0) >= 0 ? Color.green.opacity(0.7) : Color.red.opacity(0.7))
                        }
                        .frame(height: 150)
                    }
                }
                Text("ROIC = operating income after tax ÷ (equity + long-term debt − cash). Uses can exceed 100% when funded by debt or cash on hand.")
                    .font(.caption2).foregroundStyle(.tertiary)
            } else if case .loading = model.financials {
                ProgressView().frame(maxWidth: .infinity, minHeight: 40)
            } else {
                Text("Not enough SEC annual data.").foregroundStyle(.secondary)
            }
        }
        .task(id: model.ticker) {
            let prices = state.prices, t = model.ticker
            bars = (try? await prices.history(t, from: Date().addingTimeInterval(-3_700 * 86_400), to: Date())) ?? []
        }
    }
}

import AutoAnalystCore
import Charts
import SwiftUI

/// Factor tilts of a group of companies (paper portfolio or watchlist) against the synced universe.
@MainActor
struct FactorExposureCard: View {
    let title: String
    let subtitle: String
    let holdings: [FactorHolding]
    let universe: [UniverseEntry]
    /// Also show each company's own scores (top holdings by weight).
    var showHoldings = true

    var body: some View {
        let model = FactorModel(universe: universe)
        let exposures = model.exposures(holdings)
        SectionCard(title: title, subtitle: subtitle) {
            if !model.isMeaningful {
                Label("Factor ranks need a screening universe of at least \(FactorModel.minimumUniverse) companies. Use Thesis Profiles → Sync to build it.",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            } else if exposures.isEmpty {
                Text("No factor data for these companies yet.").foregroundStyle(.secondary)
            } else {
                Chart(exposures) { e in
                    BarMark(x: .value("Tilt", e.tilt), y: .value("Factor", e.factor.rawValue))
                        .foregroundStyle(e.tilt >= 0 ? Color.green.opacity(0.7) : Color.red.opacity(0.7))
                        .annotation(position: e.tilt >= 0 ? .trailing : .leading) {
                            Text(String(format: "%.0f", e.score)).font(.caption2).monospacedDigit()
                        }
                }
                .chartXScale(domain: -50...50)
                .chartXAxis {
                    AxisMarks(values: [-50, -25, 0, 25, 50]) { v in
                        AxisGridLine()
                        AxisValueLabel { Text(v.as(Double.self).map { $0 == 0 ? "market" : String(format: "%+.0f", $0) } ?? "") }
                    }
                }
                .frame(height: CGFloat(exposures.count) * 30 + 30)

                VStack(alignment: .leading, spacing: 3) {
                    ForEach(exposures.filter { abs($0.tilt) >= 10 }) { e in
                        Text(tiltLine(e)).font(.callout)
                    }
                    if exposures.allSatisfy({ abs($0.tilt) < 10 }) {
                        Text("Close to the market on every factor.").font(.callout)
                    }
                    Text("Scores are universe percentiles (50 = average of the \(model.universeCount) synced companies), weighted by position.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if showHoldings { holdingsGrid(model) }
            }
        }
    }

    /// A Text built from a plain String doesn't render markdown, so build an AttributedString.
    private func tiltLine(_ e: FactorExposure) -> AttributedString {
        let line = "• **\(e.factor.rawValue)**: tilted toward \(e.tilt > 0 ? e.factor.highMeans : e.factor.lowMeans)"
            + (e.coverage < 80 ? String(format: " (data for %.0f%% of the weight)", e.coverage) : "")
        return (try? AttributedString(markdown: line)) ?? AttributedString(line)
    }

    private func holdingsGrid(_ model: FactorModel) -> some View {
        let top = holdings.sorted { $0.weight > $1.weight }.prefix(12)
        return Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                ForEach(Factor.allCases) { Text($0.rawValue).font(.caption.weight(.semibold)) }
            }
            Divider()
            ForEach(Array(top), id: \.ticker) { h in
                let s = model.scores(values: h.values)
                GridRow {
                    Text(h.ticker).font(.callout.weight(.medium))
                    ForEach(Factor.allCases) { f in
                        Text(s[f].map { String(format: "%.0f", $0) } ?? "–")
                            .font(.callout).monospacedDigit()
                            .foregroundStyle(s[f].map { $0 >= 70 ? Color.green : $0 <= 30 ? Color.red : Color.primary } ?? .secondary)
                    }
                }
            }
        }
        .padding(.top, 6)
    }
}

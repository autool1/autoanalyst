import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct AccountingCard: View {
    let model: CompanyViewModel
    @State private var showComponents = false

    var body: some View {
        SectionCard(title: "Accounting quality", subtitle: "Heuristics from SEC filings that have historically flagged aggressive accounting. A flag is a reason to read the notes, not proof of a problem.") {
            if let fin = model.financials.value, let r = AccountingQuality.analyze(fin) {
                HStack(spacing: 12) {
                    StatTile(title: "Flags", value: "\(r.flagCount)", tint: r.flagCount > 0 ? .red : .green)
                    StatTile(title: "Watch", value: "\(r.watchCount)", tint: r.watchCount > 0 ? .orange : .primary)
                    if let b = r.beneish {
                        StatTile(title: "Beneish M-score", value: String(format: "%.2f", b.m), detail: "threshold −1.78",
                                 tint: b.aboveThreshold ? .red : .green)
                    }
                }
                ForEach(r.flags) { f in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: f.status == .ok ? "checkmark.circle.fill" : (f.status == .watch ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill"))
                            .foregroundStyle(f.status == .ok ? Color.green : (f.status == .watch ? Color.orange : Color.red))
                        VStack(alignment: .leading, spacing: 1) {
                            HStack { Text(f.name).font(.callout.weight(.medium)); Text(f.value).font(.callout.monospacedDigit()) }
                            Text(f.explanation).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let b = r.beneish {
                    DisclosureGroup("M-score components", isExpanded: $showComponents) {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                            ForEach(Array(b.components.enumerated()), id: \.offset) { _, c in
                                GridRow {
                                    Text(c.name).font(.caption)
                                    Text(String(format: "%.3f", c.value)).font(.caption.monospacedDigit())
                                }
                            }
                        }
                        Text("Missing inputs default to neutral values (1, or 0 for accruals).").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .font(.callout)
                }
                if !r.trends.isEmpty {
                    Chart(r.trends) { p in
                        LineMark(x: .value("FY", String(p.year)), y: .value("Value", p.value), series: .value("Series", p.series))
                            .foregroundStyle(by: .value("Series", p.series))
                            .symbol(.circle)
                    }
                    .frame(height: 170)
                }
            } else if case .loading = model.financials {
                ProgressView().frame(maxWidth: .infinity, minHeight: 40)
            } else {
                Text("Not enough SEC annual data.").foregroundStyle(.secondary)
            }
        }
    }
}

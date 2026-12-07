import AutoAnalystCore
import Charts
import SwiftUI

/// How well finished hypotheses were called: calibration, Brier score, range and direction hits,
/// by sector and by stated confidence.
@MainActor
struct ScorecardView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var outcomes: [HypothesisOutcome] = []
    @State private var missing: [String] = []
    @State private var loading = true

    private var finished: [SavedHypothesis] { state.hypotheses.filter { ThesisScorer.isFinished($0) } }
    private var inProgress: Int { state.hypotheses.filter { $0.projection != nil && !ThesisScorer.isFinished($0) }.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Thesis scorecard").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }.padding(20)
            }
        }
        .frame(minWidth: 760, idealWidth: 860, minHeight: 560, idealHeight: 720)
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        if loading {
            ProgressView("Looking up prices at each horizon…")
        } else if let card = ThesisScorer.scorecard(outcomes) {
            summary(card)
            calibrationCard(card)
            HStack(alignment: .top, spacing: 14) {
                groupCard("By stated confidence", card.byConfidence)
                groupCard("By sector", card.bySector)
            }
            outcomesCard(card)
        } else {
            ContentUnavailableView("Nothing to score yet", systemImage: "target",
                                   description: Text("A hypothesis is scored once its horizon has passed. \(inProgress) still in progress."))
        }
        if !missing.isEmpty {
            Text("No price at the horizon for: \(missing.joined(separator: ", ")).").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Sections

    private func summary(_ c: Scorecard) -> some View {
        SectionCard(title: "Summary", subtitle: "\(c.outcomes.count) finished hypotheses, \(inProgress) in progress.") {
            HStack(spacing: 10) {
                StatTile(title: "Probability you gave what happened", value: pct(c.meanProbabilityOnRealized),
                         detail: "even odds would be \(pct(1 / 3))")
                StatTile(title: "Brier score (lower is better)", value: String(format: "%.2f", c.meanBrier),
                         detail: String(format: "even odds: %.2f", c.uniformBrier),
                         tint: c.meanBrier < c.uniformBrier ? .green : .red)
                StatTile(title: "Ended inside bear–bull range", value: pct(c.rangeHitRate))
                StatTile(title: "Direction right", value: c.directionHitRate.map(pct) ?? "–")
                StatTile(title: "Miss vs expected price", value: String(format: "%.0f%%", c.meanAbsoluteExpectedError), detail: "average, either way")
            }
            Text(verdict(c)).font(.callout)
            if let k = c.killCriteriaWarnedBear {
                Text("Kill criteria fired before the horizon in \(pct(k)) of the hypotheses that ended in the bear case (among those that had criteria).")
                    .font(.callout)
            }
            if c.outcomes.count < 10 {
                Label("Fewer than 10 finished hypotheses: treat these numbers as a first impression.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func verdict(_ c: Scorecard) -> String {
        let o = c.overconfidence
        let skill = c.uniformBrier > 0 ? (1 - c.meanBrier / c.uniformBrier) * 100 : 0
        let calibration: String
        if o > 5 {
            calibration = String(format: "Your probabilities have run about %.0f points higher than how often those scenarios happened: you've tended to be over-confident.", o)
        } else if o < -5 {
            calibration = String(format: "Scenarios happened about %.0f points more often than the probabilities you gave: you've tended to be under-confident.", -o)
        } else {
            calibration = "Your probabilities have matched how often scenarios happened fairly well."
        }
        let versus = skill >= 0 ? String(format: "Overall your scenario probabilities beat even odds by %.0f%%.", skill)
                                : String(format: "Overall your scenario probabilities did %.0f%% worse than even odds.", -skill)
        return calibration + " " + versus
    }

    private struct CalPoint: Identifiable {
        let id = UUID()
        let x: Double
        let y: Double
        let series: String
    }

    private func calibrationCard(_ c: Scorecard) -> some View {
        SectionCard(title: "Calibration", subtitle: "Every scenario probability you gave, grouped, against how often that scenario was the one that happened. On the diagonal = well calibrated.") {
            let diagonal = [CalPoint(x: 0, y: 0, series: "perfect"), CalPoint(x: 100, y: 100, series: "perfect")]
            Chart {
                ForEach(diagonal) { p in
                    LineMark(x: .value("Probability given", p.x), y: .value("Happened", p.y), series: .value("Series", p.series))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                ForEach(c.calibration) { b in
                    PointMark(x: .value("Probability given", b.meanProbability * 100), y: .value("Happened", b.hitRate * 100))
                        .symbolSize(CGFloat(40 + b.forecasts * 12))
                        .foregroundStyle(Color.accentColor)
                        .annotation(position: .top) { Text("\(b.hits)/\(b.forecasts)").font(.caption2) }
                }
            }
            .chartXScale(domain: 0...100)
            .chartYScale(domain: 0...100)
            .chartXAxisLabel("Probability you gave (%)")
            .chartYAxisLabel("How often it happened (%)")
            .frame(height: 260)
        }
    }

    private func groupCard(_ title: String, _ groups: [Scorecard.Group]) -> some View {
        SectionCard(title: title) {
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    Text("Count").font(.caption.weight(.semibold))
                    Text("Prob. on outcome").font(.caption.weight(.semibold))
                    Text("Brier").font(.caption.weight(.semibold))
                }
                ForEach(groups) { g in
                    GridRow {
                        Text(g.label.capitalized)
                        Text("\(g.count)").monospacedDigit()
                        Text(pct(g.meanProbabilityOnRealized)).monospacedDigit()
                        Text(String(format: "%.2f", g.meanBrier)).monospacedDigit()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func outcomesCard(_ c: Scorecard) -> some View {
        SectionCard(title: "Finished hypotheses") {
            ForEach(c.outcomes) { o in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(o.title).font(.callout.weight(.medium)).lineLimit(1)
                        Text("\(Fmt.date(o.createdAt)) → \(Fmt.date(o.horizonEnd)) · \(o.confidence) confidence")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(Fmt.price(o.startPrice)) → \(Fmt.price(o.endPrice))").monospacedDigit()
                    Text(Fmt.percent(o.returnPercent)).foregroundStyle(Fmt.change(o.returnPercent)).monospacedDigit()
                        .frame(width: 70, alignment: .trailing)
                    Text(o.realizedScenario.capitalized).font(.caption.weight(.bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(color(o.realizedScenario).opacity(0.18), in: Capsule())
                        .foregroundStyle(color(o.realizedScenario))
                    Text("you gave it \(pct(o.probabilityOnRealized))").font(.caption).foregroundStyle(.secondary)
                        .frame(width: 110, alignment: .trailing)
                }
                Divider()
            }
        }
    }

    // MARK: Helpers

    private func pct(_ v: Double) -> String { String(format: "%.0f%%", v * 100) }

    private func color(_ scenario: String) -> Color {
        switch scenario {
        case "bull": return .green
        case "bear": return .red
        default: return .blue
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        var results: [HypothesisOutcome] = []
        var noPrice: [String] = []
        let prices = state.prices
        for h in finished {
            guard let end = ThesisScorer.horizonEnd(h) else { continue }
            let bars = (try? await prices.history(h.input.ticker, from: end.addingTimeInterval(-14 * 86_400),
                                                   to: end.addingTimeInterval(86_400))) ?? []
            if let close = ThesisScorer.close(onOrBefore: end, in: bars), let o = ThesisScorer.outcome(for: h, endPrice: close) {
                results.append(o)
            } else {
                noPrice.append(h.input.ticker)
            }
        }
        outcomes = results
        missing = noPrice
    }
}

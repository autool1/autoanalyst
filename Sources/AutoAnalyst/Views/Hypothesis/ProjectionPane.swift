import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct ProjectionPane: View {
    @Environment(AppState.self) private var state
    @Bindable var model: HypothesisViewModel
    @State private var question = ""
    @State private var showThinking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let p = model.projection {
                    ProjectionView(projection: p, warnings: model.warnings, context: model.context)
                    conversationView
                } else if model.isRunning {
                    runningView
                } else {
                    ContentUnavailableView("No projection yet", systemImage: "chart.line.uptrend.xyaxis",
                                           description: Text("Pick a company, write your thesis, set the macro sliders and tags, then generate."))
                        .frame(minHeight: 400)
                }
                if model.projection != nil && model.isRunning { runningView }
                if let usage = model.usage {
                    Text(usage).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(16)
        }
    }

    private var runningView: some View {
        SectionCard(title: model.status ?? "Working…") {
            ProgressView().controlSize(.small)
            if !model.thinkingText.isEmpty {
                DisclosureGroup("Claude's reasoning (summary)", isExpanded: $showThinking) {
                    Text(model.thinkingText).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !model.streamingText.isEmpty {
                Text("\(model.streamingText.count) characters received…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var conversationView: some View {
        SectionCard(title: "Follow-up", subtitle: "Ask about the projection, or change an assumption and update it.") {
            ForEach(model.conversation.dropFirst(2)) { turn in
                VStack(alignment: .leading, spacing: 2) {
                    Text(turn.role == "user" ? "You" : "Claude").font(.caption.weight(.semibold))
                        .foregroundStyle(turn.role == "user" ? Color.accentColor : Color.purple)
                    Text(markdown(turn.displayText)).textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(turn.role == "user" ? Color.accentColor.opacity(0.07) : Color.purple.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 6))
            }
            TextField("e.g. What if the 10Y stays at 5% for the whole period?", text: $question, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Ask") { send(update: false) }.disabled(question.isEmpty || model.isRunning)
                Button("Update projection") { send(update: true) }.disabled(question.isEmpty || model.isRunning)
                    .buttonStyle(.borderedProminent)
                Spacer()
                if let id = model.savedID {
                    Label("Saved to journal", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                        .id(id)
                }
            }
        }
    }

    private func send(update: Bool) {
        model.followUp(question, updateProjection: update, state: state)
        question = ""
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

@MainActor
struct ProjectionView: View {
    let projection: Projection
    let warnings: [String]
    let context: CompanyContext?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            HStack(alignment: .top, spacing: 10) {
                ForEach(["bear", "base", "bull"], id: \.self) { name in
                    if let s = projection.scenario(name) { ScenarioCard(scenario: s, current: projection.currentPrice) }
                }
            }
            FanChart(projection: projection)
            if !warnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption) }
                }
                .foregroundStyle(.orange)
            }
            sensitivityTable
            HStack(alignment: .top, spacing: 14) {
                bulletCard("Key drivers", projection.keyDrivers, icon: "arrow.up.right")
                bulletCard("Risks", projection.risks, icon: "exclamationmark.octagon")
            }
            HStack(alignment: .top, spacing: 14) {
                bulletCard("What would invalidate the thesis", projection.invalidationSignals, icon: "xmark.seal")
                bulletCard("Signposts to watch", projection.signposts, icon: "binoculars")
            }
            if !projection.dataGaps.isEmpty { bulletCard("Data gaps", projection.dataGaps, icon: "questionmark.circle") }
        }
    }

    private var header: some View {
        SectionCard(title: "Projection: \(context?.profile.name ?? "") over \(projection.horizonMonths) months") {
            HStack(spacing: 10) {
                StatTile(title: "Current price", value: Fmt.price(projection.currentPrice))
                StatTile(title: "Probability-weighted", value: Fmt.price(projection.expectedPrice),
                         detail: Fmt.percent(projection.expectedReturnPercent), tint: Color.change(projection.expectedReturnPercent))
                StatTile(title: "Confidence", value: projection.confidence.capitalized)
            }
            Text(projection.summary).textSelection(.enabled)
            Text(projection.confidenceRationale).font(.caption).foregroundStyle(.secondary)
            if let ctx = context {
                Text("Data snapshot from \(Fmt.date(ctx.asOf)) at \(Fmt.price(ctx.price)).").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var sensitivityTable: some View {
        SectionCard(title: "Sensitivities", subtitle: "Approximate effect on the base-case price") {
            ForEach(projection.sensitivities) { s in
                HStack(alignment: .firstTextBaseline) {
                    Text(s.variable).fontWeight(.medium).frame(width: 160, alignment: .leading)
                    Text(s.change).font(.callout.monospacedDigit()).frame(width: 80, alignment: .leading)
                    Text(Fmt.percent(s.priceImpactPercent)).font(.callout.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Color.change(s.priceImpactPercent)).frame(width: 70, alignment: .trailing)
                    Text(s.explanation).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func bulletCard(_ title: String, _ items: [String], icon: String) -> some View {
        SectionCard(title: title) {
            ForEach(items, id: \.self) { item in
                Label { Text(item).textSelection(.enabled) } icon: { Image(systemName: icon).foregroundStyle(.secondary) }
                    .font(.callout)
            }
        }
    }
}

@MainActor
struct ScenarioCard: View {
    let scenario: Scenario
    let current: Double

    private var tint: Color {
        switch scenario.name.lowercased() {
        case "bear": return .red
        case "bull": return .green
        default: return .blue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(scenario.name.capitalized).font(.headline).foregroundStyle(tint)
                Spacer()
                Text(String(format: "%.0f%%", scenario.probability)).font(.caption.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2).background(tint.opacity(0.15), in: Capsule())
            }
            Text(Fmt.price(scenario.priceTarget)).font(.title2.weight(.bold)).monospacedDigit()
            Text(Fmt.percent(current > 0 ? (scenario.priceTarget / current - 1) * 100 : nil))
                .font(.caption).foregroundStyle(Color.change(scenario.priceTarget - current))
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                GridRow { Text("Revenue CAGR").foregroundStyle(.secondary); Text(String(format: "%.1f%%", scenario.revenueCAGR)) }
                GridRow { Text("Op. margin").foregroundStyle(.secondary); Text(String(format: "%.1f%%", scenario.operatingMargin)) }
                GridRow { Text("EPS").foregroundStyle(.secondary); Text(String(format: "%.2f", scenario.eps)) }
                GridRow { Text(scenario.multipleType).foregroundStyle(.secondary); Text(String(format: "%.1f×", scenario.valuationMultiple)) }
            }
            .font(.caption.monospacedDigit())
            Text(scenario.narrative).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(tint.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.3)))
    }
}

/// Bear–bull band with each scenario's path from today's price (geometric interpolation).
@MainActor
struct FanChart: View {
    let projection: Projection

    struct Point: Identifiable {
        let id = UUID()
        let month: Int
        let scenario: String
        let price: Double
    }

    struct Band: Identifiable {
        let month: Int
        let low: Double
        let high: Double
        var id: Int { month }
    }

    static func band(bear: [Point], bull: [Point]) -> [Band] {
        zip(bear, bull).map { Band(month: $0.month, low: min($0.price, $1.price), high: max($0.price, $1.price)) }
    }

    private var points: [Point] {
        let h = max(projection.horizonMonths, 1)
        let steps = Array(stride(from: 0, through: h, by: max(1, h / 12)))
        return projection.scenarios.flatMap { s in
            steps.map { m in
                let ratio = projection.currentPrice > 0 ? s.priceTarget / projection.currentPrice : 1
                let price = projection.currentPrice * pow(max(ratio, 0.0001), Double(m) / Double(h))
                return Point(month: m, scenario: s.name.capitalized, price: price)
            }
        }
    }

    var body: some View {
        let pts = points
        let bear = pts.filter { $0.scenario == "Bear" }
        let bull = pts.filter { $0.scenario == "Bull" }
        SectionCard(title: "Scenario paths") {
            Chart {
                ForEach(Self.band(bear: bear, bull: bull)) { b in
                    AreaMark(x: .value("Month", b.month), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
                        .foregroundStyle(Color.blue.opacity(0.08))
                }
                ForEach(pts) { p in
                    LineMark(x: .value("Month", p.month), y: .value("Price", p.price))
                        .foregroundStyle(by: .value("Scenario", p.scenario))
                }
                RuleMark(y: .value("Expected", projection.expectedPrice))
                    .foregroundStyle(.gray)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("Probability-weighted \(Fmt.price(projection.expectedPrice))").font(.caption2).foregroundStyle(.secondary)
                    }
            }
            .chartForegroundStyleScale(["Bear": Color.red, "Base": Color.blue, "Bull": Color.green])
            .chartXAxisLabel("Months from today")
            .frame(height: 220)
        }
    }
}

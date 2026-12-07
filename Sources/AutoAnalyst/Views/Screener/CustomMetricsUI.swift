import AutoAnalystCore
import SwiftUI

/// Custom-metric criteria inside a thesis profile, plus the menu to create metrics.
@MainActor
struct CustomCriteriaEditor: View {
    @Environment(AppState.self) private var state
    @Binding var profile: ThesisProfile
    @State private var editing: CustomMetric?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Custom metrics").font(.headline)
                Spacer()
                Menu {
                    ForEach(state.customMetrics) { m in
                        Button(m.name) { add(m) }
                            .disabled(profile.customCriteria.contains { $0.metricID == m.id })
                    }
                    if !state.customMetrics.isEmpty { Divider() }
                    Button("New custom metric…") { editing = CustomMetric(name: "", formula: "") }
                } label: { Label("Add", systemImage: "function") }
                    .fixedSize()
            }
            if profile.customCriteria.isEmpty {
                Text("Define your own metric with a formula, e.g. fcfYield - dividendYield, or operatingMargin * revenueGrowthYoY.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach($profile.customCriteria) { $cc in
                if let m = state.customMetrics.first(where: { $0.id == cc.metricID }) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(m.name).font(.callout.weight(.semibold))
                            Text(m.formula).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button { editing = m } label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                            Button { profile.customCriteria.removeAll { $0.metricID == cc.metricID } } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                        }
                        RangeSlider(lower: $cc.lower, upper: $cc.upper, bounds: m.bounds)
                        HStack {
                            Text("\(m.unit.format(cc.lower)) – \(m.unit.format(cc.upper))").font(.caption.monospacedDigit())
                            Spacer()
                            Stepper("Weight \(cc.weight)", value: $cc.weight, in: 0...5).font(.caption)
                            Toggle("Must have", isOn: $cc.mustHave).font(.caption)
                        }
                    }
                    .padding(8)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .sheet(item: $editing) { m in
            CustomMetricEditor(metric: m) { saved in
                if let i = state.customMetrics.firstIndex(where: { $0.id == saved.id }) {
                    state.customMetrics[i] = saved
                } else {
                    state.customMetrics.append(saved)
                    add(saved)
                }
                state.saveCustomMetrics()
            }
        }
    }

    private func add(_ m: CustomMetric) {
        guard !profile.customCriteria.contains(where: { $0.metricID == m.id }) else { return }
        let b = m.bounds
        let mid = (b.lowerBound + b.upperBound) / 2
        let lower = m.higherIsBetter == true ? mid : b.lowerBound
        let upper = m.higherIsBetter == false ? mid : b.upperBound
        profile.customCriteria.append(CustomCriterion(metricID: m.id, lower: lower, upper: upper))
    }
}

@MainActor
struct CustomMetricEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State var metric: CustomMetric
    let onSave: (CustomMetric) -> Void
    @State private var direction = 0   // 0 neutral, 1 higher better, -1 lower better

    private var parsed: Result<Formula, Error> { Result { try Formula.validate(metric.formula) } }

    /// Values across the universe, for suggested bounds and a preview.
    private var sample: [(String, Double)] {
        guard case .success(let f) = parsed else { return [] }
        return state.universe.compactMap { e in f.evaluate(e.values).map { (e.ticker, $0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(metric.name.isEmpty ? "New custom metric" : metric.name).font(.title3.weight(.semibold))
            Form {
                TextField("Name", text: $metric.name)
                TextField("Formula", text: $metric.formula, prompt: Text("e.g. fcfYield - dividendYield"))
                    .font(.body.monospaced())
                Menu("Insert metric") {
                    ForEach(ParameterGroup.allCases, id: \.self) { g in
                        Menu(g.rawValue) {
                            ForEach(ParameterRegistry.all.filter { $0.group == g }) { d in
                                Button("\(d.name)  (\(d.id.rawValue))") { metric.formula += (metric.formula.isEmpty ? "" : " ") + d.id.rawValue }
                            }
                        }
                    }
                }
                Picker("Unit", selection: $metric.unit) {
                    Text("Number").tag(ParameterUnit.number)
                    Text("Percent").tag(ParameterUnit.percent)
                    Text("Multiple (×)").tag(ParameterUnit.multiple)
                    Text("Ratio").tag(ParameterUnit.ratio)
                    Text("USD millions").tag(ParameterUnit.millions)
                }
                Picker("Better when", selection: $direction) {
                    Text("Neither").tag(0); Text("Higher").tag(1); Text("Lower").tag(-1)
                }
                HStack {
                    TextField("Slider min", value: $metric.lowerBound, format: .number)
                    TextField("Slider max", value: $metric.upperBound, format: .number)
                    Button("Suggest from universe") { suggestBounds() }.disabled(sample.count < 10)
                }
            }
            switch parsed {
            case .failure(let e):
                Label(metric.formula.isEmpty ? "Enter a formula. Use metric ids, + − × ÷ ^, parentheses, min, max, abs, log, sqrt." : e.localizedDescription,
                      systemImage: metric.formula.isEmpty ? "info.circle" : "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(metric.formula.isEmpty ? Color.secondary : Color.orange)
            case .success:
                let top = sample.sorted { $0.1 > $1.1 }.prefix(5)
                Text("Computable for \(sample.count) of \(state.universe.count) companies. Highest: " +
                     top.map { "\($0.0) \(metric.unit.format($0.1))" }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    metric.higherIsBetter = direction == 0 ? nil : direction > 0
                    onSave(metric)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(metric.name.trimmingCharacters(in: .whitespaces).isEmpty || (try? parsed.get()) == nil)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { direction = metric.higherIsBetter.map { $0 ? 1 : -1 } ?? 0 }
    }

    private func suggestBounds() {
        let vals = sample.map(\.1).sorted()
        guard vals.count >= 10 else { return }
        metric.lowerBound = vals[Int(Double(vals.count - 1) * 0.05)]
        metric.upperBound = vals[Int(Double(vals.count - 1) * 0.95)]
    }
}

import AutoAnalystCore
import SwiftUI

@MainActor
struct HypothesisView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var model = state.hypothesisModel
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    DisclaimerBanner()
                    CompanyPickerField(ticker: $model.input.ticker)
                    ThesisEditor(model: model)
                    MacroSlidersView(model: model)
                    EventTagsView(tags: $model.input.tags)
                    OverridesView(overrides: $model.input.overrides)
                    Toggle("Include analyst consensus in Claude's context", isOn: $model.input.includeAnalystConsensus)
                        .help("Off by default, so the projection is formed independently of analyst opinion.")
                    RunBar(model: model)
                }
                .padding(16)
            }
            .frame(minWidth: 440, idealWidth: 500, maxWidth: 640)

            ProjectionPane(model: model)
                .frame(minWidth: 480)
        }
        .navigationTitle("Hypothesis Creator")
        .toolbar {
            ToolbarItem {
                Button {
                    model.startNew(ticker: "")
                } label: {
                    Label("New hypothesis", systemImage: "plus")
                }
                .disabled(model.isRunning)
            }
        }
        .task { await model.loadBaselines(state) }
    }

}

@MainActor
struct ThesisEditor: View {
    @Bindable var model: HypothesisViewModel

    var body: some View {
        SectionCard(title: "Your thesis", subtitle: "Spell it out: what happens, why, and what it means for this company.") {
            TextEditor(text: $model.input.thesis)
                .font(.body)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topLeading) {
                    if model.input.thesis.isEmpty {
                        Text("e.g. The Fed cuts to 2.75% by end-2027 as unemployment drifts to 5%. Data-centre capex keeps growing 20%/yr, but tariffs on components squeeze hardware gross margins by ~2pp…")
                            .foregroundStyle(.tertiary).padding(10).allowsHitTesting(false)
                    }
                }
            Picker("Horizon", selection: $model.input.horizon) {
                ForEach(Horizon.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }
}

@MainActor
struct RunBar: View {
    @Environment(AppState.self) private var state
    let model: HypothesisViewModel
    @State private var showingWatchlist = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if model.isRunning {
                    Button(role: .cancel) { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    ProgressView().controlSize(.small)
                    Text(model.status ?? "").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button {
                        model.run(state)
                    } label: {
                        Label("Generate projection", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.input.ticker.isEmpty)
                    Button {
                        showingWatchlist = true
                    } label: {
                        Label("Run across watchlist", systemImage: "list.bullet.rectangle")
                    }
                    .disabled(state.watchlist.isEmpty)
                    .help(state.watchlist.isEmpty ? "Add companies to your watchlist first." : "Compare how this macro scenario affects every watchlist company.")
                }
                Spacer()
            }
            if !state.hasAnthropicKey {
                Label("Add your Anthropic API key in Settings to generate projections.", systemImage: "key")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let e = model.error {
                Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
            }
        }
        .sheet(isPresented: $showingWatchlist) {
            WatchlistScenarioSheet(input: model.input)
        }
    }
}

// MARK: - Company picker

@MainActor
struct CompanyPickerField: View {
    @Environment(AppState.self) private var state
    @Binding var ticker: String
    @State private var query = ""
    @State private var suggestions: [SymbolMatch] = []

    var body: some View {
        SectionCard(title: "Company") {
            HStack {
                TextField("Ticker or name", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { ticker = query.uppercased() }
                if !ticker.isEmpty {
                    Text(ticker).font(.headline.monospaced())
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
            }
            if !suggestions.isEmpty && query.uppercased() != ticker {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(suggestions.prefix(6)) { s in
                        Button {
                            ticker = s.ticker
                            query = s.ticker
                            suggestions = []
                        } label: {
                            HStack {
                                Text(s.ticker).font(.callout.monospaced().weight(.semibold)).frame(width: 70, alignment: .leading)
                                Text(s.name).font(.callout).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .onAppear { if query.isEmpty { query = ticker } }
        .onChange(of: ticker) { if query != ticker { query = ticker } }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 1, q.uppercased() != ticker else { suggestions = []; return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            suggestions = (try? await state.market.search(q)) ?? []
        }
    }
}

// MARK: - Macro sliders

@MainActor
struct MacroSlidersView: View {
    @Bindable var model: HypothesisViewModel

    var body: some View {
        SectionCard(title: "Macro environment", subtitle: "Where you think these will be over the horizon. Tick marks show today's value.") {
            HStack {
                Text(model.baselinesLoaded ? "Baselines loaded" : "Loading today's values…").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Menu(model.appliedPreset.map { "Scenario: \($0)" } ?? "Scenario presets") {
                    ForEach(MacroPreset.all) { preset in
                        Button {
                            model.applyPreset(preset)
                        } label: {
                            Text(preset.name)
                            Text(preset.description)
                        }
                    }
                }
                .font(.caption)
                .fixedSize()
                .help("Sets the sliders relative to today's values. You can fine-tune afterwards.")
                Button("Reset to today") { model.resetMacro() }.font(.caption)
            }
            ForEach(MacroKnob.Category.allCases, id: \.self) { category in
                DisclosureGroup {
                    VStack(spacing: 8) {
                        ForEach($model.input.macro) { $assumption in
                            if assumption.knob.category == category {
                                MacroSliderRow(assumption: $assumption)
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    let adjusted = model.input.macro.filter { $0.knob.category == category && $0.isAdjusted }.count
                    HStack {
                        Text(category.rawValue).font(.callout.weight(.semibold))
                        if adjusted > 0 { Text("\(adjusted) adjusted").font(.caption).foregroundStyle(.orange) }
                    }
                }
            }
        }
    }
}

@MainActor
struct MacroSliderRow: View {
    @Binding var assumption: MacroAssumption

    var body: some View {
        let knob = assumption.knob
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(knob.name).font(.callout)
                Spacer()
                Text(knob.format(assumption.value)).font(.callout.monospacedDigit().weight(.medium))
                    .foregroundStyle(assumption.isAdjusted ? Color.orange : Color.primary)
                if let b = assumption.baseline {
                    Text("today \(knob.format(b))").font(.caption2).foregroundStyle(.secondary)
                }
            }
            ZStack(alignment: .leading) {
                Slider(value: $assumption.value, in: knob.range, step: knob.step)
                if let b = assumption.baseline {
                    GeometryReader { g in
                        let span = knob.range.upperBound - knob.range.lowerBound
                        let x = CGFloat((min(max(b, knob.range.lowerBound), knob.range.upperBound) - knob.range.lowerBound) / span)
                        Rectangle().fill(Color.secondary).frame(width: 2, height: 8)
                            .offset(x: 8 + x * (g.size.width - 16) - 1, y: g.size.height - 6)
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(height: 22)
        }
    }
}

// MARK: - Event tags

@MainActor
struct EventTagsView: View {
    @Binding var tags: [EventTag]
    @State private var custom = ""

    var body: some View {
        SectionCard(title: "Expected events", subtitle: "Tap to add. Set probability and timing on each tag.") {
            FlowLayout {
                ForEach(EventTag.presets, id: \.self) { name in
                    Chip(text: name, selected: tags.contains { $0.name == name }) { toggle(name) }
                }
            }
            HStack {
                TextField("Custom event, e.g. \"FDA decision on lead drug\"", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addCustom)
                Button("Add", action: addCustom).disabled(custom.isEmpty)
            }
            ForEach($tags) { $tag in
                HStack {
                    Text(tag.name).font(.callout.weight(.medium)).frame(width: 150, alignment: .leading)
                    Slider(value: Binding(get: { tag.probability ?? 50 }, set: { tag.probability = $0 }), in: 0...100, step: 5)
                        .frame(width: 120)
                    Text(tag.probability.map { "\(Int($0))%" } ?? "–").font(.caption.monospacedDigit()).frame(width: 34)
                    TextField("Timing", text: $tag.timing).textFieldStyle(.roundedBorder).frame(width: 110)
                    Button { tags.removeAll { $0.id == tag.id } } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func toggle(_ name: String) {
        if let i = tags.firstIndex(where: { $0.name == name }) { tags.remove(at: i) } else { tags.append(EventTag(name: name)) }
    }

    private func addCustom() {
        let c = custom.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return }
        tags.append(EventTag(name: c))
        custom = ""
    }
}

// MARK: - Overrides

@MainActor
struct OverridesView: View {
    @Binding var overrides: CompanyOverrides
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Company-specific assumptions (optional)", isExpanded: $expanded) {
            Grid(alignment: .leading, verticalSpacing: 6) {
                row("Revenue growth (%/yr)", $overrides.revenueGrowth)
                row("Operating margin (%)", $overrides.operatingMargin)
                row("Exit P/E multiple (×)", $overrides.exitMultiple)
                row("Net buybacks (% of shares/yr)", $overrides.buybackRate)
            }
            .padding(.top, 6)
        }
        .font(.callout)
    }

    private func row(_ title: String, _ value: Binding<Double?>) -> some View {
        GridRow {
            Text(title)
            TextField("auto", value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
        }
    }
}

import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct AgentView: View {
    @Environment(AppState.self) private var state
    @State private var question = ""

    private var model: AgentModel { state.agentModel }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if model.turns.isEmpty { welcome }
                        ForEach(model.turns) { turn in
                            TurnView(turn: turn, isLast: turn.id == model.turns.last?.id, thinking: model.running ? model.thinking : "")
                                .id(turn.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(20)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: model.turns.last?.answer.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: model.turns.last?.steps.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            Divider()
            inputBar.padding(12)
        }
        .navigationTitle("Ask AutoAnalyst")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    ReportExporter.export(markdown: model.markdownTranscript, title: "Ask AutoAnalyst",
                                          suggestedName: "AutoAnalyst research \(DateFormats.ymd.string(from: Date()))")
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .disabled(model.turns.isEmpty)
                Button { model.reset() } label: { Label("New conversation", systemImage: "square.and.pencil") }
                    .disabled(model.turns.isEmpty)
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask anything about companies, your watchlist, your theses or the macro backdrop.")
                .font(.title3.weight(.semibold))
            Text("Claude answers by using AutoAnalyst's own tools: screening your synced universe, fetching metrics, filings, prices, news and insider data, running DCFs and reading your journal. Analyst ratings are deliberately not available to it.")
                .foregroundStyle(.secondary)
            if !state.hasAnthropicKey {
                Label("Add an Anthropic API key in Settings first.", systemImage: "key").foregroundStyle(.orange)
            }
            if state.universe.isEmpty {
                Label("Tip: sync the screening universe (Thesis Profiles → Sync) so cross-company questions are instant.", systemImage: "lightbulb")
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(AgentModel.suggestions, id: \.self) { s in
                    Button {
                        question = s
                    } label: {
                        Label(s, systemImage: "text.bubble").font(.callout).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            DisclaimerBanner()
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom) {
                TextField(model.turns.isEmpty ? "Ask a research question…" : "Follow-up…", text: $question, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...6)
                    .onSubmit(send)
                if model.running {
                    Button("Stop") { model.stop() }
                } else {
                    Button("Ask", action: send)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || !state.hasAnthropicKey)
                }
            }
            if let usage = model.usage { Text(usage).font(.caption2).foregroundStyle(.tertiary) }
        }
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }

    private func send() {
        guard !model.running else { return }
        model.ask(question, state: state)
        question = ""
    }
}

@MainActor
private struct TurnView: View {
    let turn: AgentModel.Turn
    let isLast: Bool
    let thinking: String
    @State private var showSteps = false

    /// The answer split at the points where charts were shown.
    private var segments: [(text: String, chart: AgentChart?)] {
        var out: [(String, AgentChart?)] = []
        var start = turn.answer.startIndex
        for (offset, chart) in turn.charts {
            let end = turn.answer.index(turn.answer.startIndex, offsetBy: min(offset, turn.answer.count), limitedBy: turn.answer.endIndex) ?? turn.answer.endIndex
            let cut = max(start, end)
            out.append((String(turn.answer[start..<cut]), chart))
            start = cut
        }
        out.append((String(turn.answer[start...]), nil))
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(turn.question)
                .font(.callout.weight(.semibold))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            if !turn.steps.isEmpty {
                DisclosureGroup(isExpanded: $showSteps) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(turn.steps) { step in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: step.result == nil ? "hourglass" : (step.isError ? "exclamationmark.triangle" : "checkmark.circle"))
                                    .foregroundStyle(step.isError ? Color.orange : Color.secondary)
                                Text(step.tool).font(.caption.monospaced().weight(.semibold))
                                Text(step.input).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                } label: {
                    let pending = turn.steps.filter { $0.result == nil }.count
                    Text(pending > 0 ? "Using tools… (\(turn.steps.count - pending)/\(turn.steps.count))" : "Used \(turn.steps.count) tool call\(turn.steps.count == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                if !segment.text.isEmpty {
                    MarkdownText(ResearchAgent.linkCitations(segment.text, sources: turn.sources)).textSelection(.enabled)
                }
                if let chart = segment.chart { AgentChartView(chart: chart) }
            }
            if !turn.sources.isEmpty, turn.done { SourcesList(sources: turn.sources) }
            if isLast, !turn.done {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(thinking.isEmpty ? "Working…" : String(thinking.suffix(220)))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            if let e = turn.error { Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
        }
    }
}

@MainActor
private struct AgentChartView: View {
    let chart: AgentChart

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(chart.title).font(.callout.weight(.semibold))
            Chart {
                ForEach(chart.series) { s in
                    ForEach(Array(s.points.enumerated()), id: \.offset) { _, p in
                        if chart.kind == .bar {
                            BarMark(x: .value("x", p.label), y: .value(chart.unit.isEmpty ? "Value" : chart.unit, p.value))
                                .foregroundStyle(by: .value("Series", s.name))
                                .position(by: .value("Series", s.name))
                        } else if chart.usesDates, let d = p.date {
                            LineMark(x: .value("Date", d), y: .value(chart.unit.isEmpty ? "Value" : chart.unit, p.value), series: .value("Series", s.name))
                                .foregroundStyle(by: .value("Series", s.name))
                        } else {
                            LineMark(x: .value("x", p.label), y: .value(chart.unit.isEmpty ? "Value" : chart.unit, p.value), series: .value("Series", s.name))
                                .foregroundStyle(by: .value("Series", s.name))
                                .symbol(by: .value("Series", s.name))
                        }
                    }
                }
            }
            .chartYScale(domain: .automatic(includesZero: chart.kind == .bar))
            .chartLegend(chart.series.count > 1 ? .visible : .hidden)
            .chartYAxisLabel(chart.unit)
            .frame(height: 220)
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }
}

@MainActor
private struct SourcesList: View {
    let sources: [AgentSource]
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(sources) { s in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("[S\(s.number)]").font(.caption.monospaced()).foregroundStyle(.secondary)
                        if let url = s.url {
                            Link(s.label, destination: url).font(.caption)
                        } else {
                            Text(s.label).font(.caption)
                        }
                    }
                }
            }
        } label: {
            Text("\(sources.count) source\(sources.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
        }
    }
}

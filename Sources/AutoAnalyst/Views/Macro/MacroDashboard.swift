import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
@Observable
final class MacroDashboardModel {
    struct Panel: Identifiable {
        let id: String
        let title: String
        let unit: String
        let points: [MacroObservation]
    }

    var panels: [Panel] = []
    var curve: [YieldCurvePoint] = []
    var regime: MacroRegime?
    var loading = false
    var error: String?
    var narrative = ""
    var narrating = false
    var loadedAt: Date?

    static let panelSpecs: [(id: String, title: String, unit: String, series: MacroSeries?)] = [
        ("DFF", "Fed funds rate", "%", .fedFunds), ("DGS10", "10Y Treasury", "%", .treasury10Y), ("T10Y2Y", "2s10s curve", "pp", .curve2s10s),
        ("T10Y3M", "3m10y curve", "pp", nil), ("CPI_YOY", "CPI inflation (YoY)", "%", .cpiInflation), ("UNRATE", "Unemployment", "%", .unemployment),
        ("PAYEMS_CHG", "Payrolls (monthly change)", "k", .payrolls), ("A191RL1Q225SBEA", "Real GDP growth", "%", .realGDPGrowth),
        ("BAMLH0A0HYM2", "High-yield spread", "pp", .highYieldSpread), ("VIXCLS", "VIX", "", .vix),
        ("DCOILWTICO", "WTI oil", "$", .wtiOil), ("ICSA", "Initial jobless claims", "", nil), ("DTWEXBGS", "US dollar index", "", .dollarIndex),
    ]

    func load(_ macro: any MacroProvider) async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        let from = Date().addingTimeInterval(-5 * 365.25 * 86_400)
        var histories: [String: [MacroObservation]] = [:]
        await withTaskGroup(of: (String, [MacroObservation]).self) { group in
            for spec in Self.panelSpecs {
                group.addTask {
                    let obs: [MacroObservation]?
                    if let s = spec.series, s.transform != .level {
                        obs = try? await macro.history(s, from: from)
                    } else {
                        obs = try? await macro.observations(spec.id, from: from)
                    }
                    return (spec.id, obs ?? [])
                }
            }
            for await (id, obs) in group { histories[id] = obs }
        }
        panels = Self.panelSpecs.compactMap { spec in
            guard let pts = histories[spec.id], !pts.isEmpty else { return nil }
            return Panel(id: spec.id, title: spec.title, unit: spec.unit, points: Self.thin(pts, to: 260))
        }
        if panels.isEmpty { error = "Couldn't load macro data. Check your FRED key in Settings." }
        regime = MacroAnalyzer.analyze(history: histories)

        // Yield curve: today vs a year ago.
        let curveFrom = Date().addingTimeInterval(-400 * 86_400)
        let yearAgo = DateFormats.ymd.string(from: Date().addingTimeInterval(-365 * 86_400))
        var points: [YieldCurvePoint] = []
        await withTaskGroup(of: YieldCurvePoint?.self) { group in
            for c in MacroAnalyzer.curveSeries {
                group.addTask {
                    guard let obs = try? await macro.observations(c.id, from: curveFrom), let today = obs.last?.value else { return nil }
                    return YieldCurvePoint(label: c.label, years: c.years, today: today, yearAgo: obs.last { $0.date <= yearAgo }?.value)
                }
            }
            for await p in group { if let p { points.append(p) } }
        }
        curve = points.sorted { $0.years < $1.years }
        loadedAt = Date()
    }

    /// Keeps charts light: at most `n` evenly spaced points (always including the last).
    static func thin(_ pts: [MacroObservation], to n: Int) -> [MacroObservation] {
        guard pts.count > n else { return pts }
        let step = Double(pts.count - 1) / Double(n - 1)
        return (0..<n).map { pts[Int((Double($0) * step).rounded())] }
    }

    func explain(_ state: AppState) async {
        guard let regime else { return }
        narrating = true
        narrative = ""
        defer { narrating = false }
        var prompt = "Regime: \(regime.summary)\n\nIndicators:\n"
        for i in regime.indicators { prompt += "- \(i.name): \(i.value) [\(i.status.rawValue)] — \(i.explanation)\n" }
        for p in panels { if let last = p.points.last { prompt += "- \(p.title) latest: \(String(format: "%.2f", last.value)) (\(last.date))\n" } }
        if !curve.isEmpty {
            prompt += "Yield curve today: " + curve.map { "\($0.label) \(String(format: "%.2f", $0.today))" }.joined(separator: ", ") + "\n"
        }
        let client = AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: "medium")
        do {
            for try await e in client.stream(system: MacroAnalyzer.narrativePrompt, messages: [.init(role: "user", content: prompt)], maxTokens: 6_000) {
                if case .text(let t) = e { narrative += t }
            }
        } catch {
            narrative += "\n\n_Error: \(error.localizedDescription)_"
        }
    }
}

@MainActor
struct MacroDashboardView: View {
    @Environment(AppState.self) private var state
    private var model: MacroDashboardModel { state.macroModel }
    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if state.macroIsDemo {
                    Label("Showing synthetic demo data. Add a free FRED key in Settings for real series.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.orange)
                }
                if let e = model.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let r = model.regime { regimeCard(r) }
                if !model.curve.isEmpty { curveCard }
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(model.panels) { p in panel(p) }
                }
                if model.loading && model.panels.isEmpty { ProgressView("Loading FRED series…").frame(maxWidth: .infinity, minHeight: 120) }
            }
            .padding(20)
        }
        .navigationTitle("Macro")
        .toolbar {
            ToolbarItem {
                Button { Task { await model.load(state.macro) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .disabled(model.loading)
            }
        }
        .task { if model.loadedAt == nil { await model.load(state.macro) } }
    }

    private func regimeCard(_ r: MacroRegime) -> some View {
        SectionCard(title: "Where we are", subtitle: "Transparent rules on FRED data — not a forecast.") {
            HStack(spacing: 12) {
                StatTile(title: "Growth", value: r.growth,
                         tint: r.growth == "Expansion" ? .green : (r.growth == "Contraction risk" ? .red : .orange))
                StatTile(title: "Inflation", value: r.inflation)
            }
            Text(r.summary).font(.callout)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10)], alignment: .leading, spacing: 8) {
                ForEach(r.indicators) { i in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(color(i.status)).frame(width: 9, height: 9).padding(.top, 4)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack { Text(i.name).font(.callout.weight(.semibold)); Text(i.value).font(.callout.monospacedDigit()) }
                            Text(i.explanation).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Button {
                    Task { await model.explain(state) }
                } label: { Label("Explain with Claude", systemImage: "sparkles") }
                    .disabled(!state.hasAnthropicKey || model.narrating)
                Button {
                    let hm = state.hypothesisModel
                    hm.input.thesis = "Macro backdrop: \(r.summary)\n\n" + hm.input.thesis
                    state.selection = .hypothesis
                } label: { Label("Use in Hypothesis Creator", systemImage: "wand.and.stars") }
                    .help("Adds this regime read to your thesis; the sliders already start from today's FRED values.")
                if model.narrating { ProgressView().controlSize(.small) }
            }
            if !model.narrative.isEmpty { MarkdownText(model.narrative).textSelection(.enabled) }
        }
    }

    private var curveCard: some View {
        SectionCard(title: "Treasury yield curve", subtitle: "Today vs a year ago") {
            Chart {
                ForEach(model.curve) { p in
                    LineMark(x: .value("Maturity", p.label), y: .value("Yield", p.today), series: .value("When", "Today"))
                        .foregroundStyle(by: .value("When", "Today"))
                        .symbol(.circle)
                    if let y = p.yearAgo {
                        LineMark(x: .value("Maturity", p.label), y: .value("Yield", y), series: .value("When", "A year ago"))
                            .foregroundStyle(by: .value("When", "A year ago"))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
            }
            .chartXScale(domain: model.curve.map(\.label))
            .chartYScale(domain: .automatic(includesZero: false))
            .chartForegroundStyleScale(["Today": Color.accentColor, "A year ago": Color.secondary])
            .frame(height: 200)
        }
    }

    private func panel(_ p: MacroDashboardModel.Panel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(p.title).font(.callout.weight(.semibold))
                Spacer()
                if let last = p.points.last {
                    Text(format(last.value, p) ).font(.callout.monospacedDigit())
                }
            }
            Chart(p.points, id: \.date) { o in
                LineMark(x: .value("Date", DateFormats.ymd.date(from: o.date) ?? Date()), y: .value(p.title, o.value))
                    .foregroundStyle(Color.accentColor)
            }
            .chartYScale(domain: ChartDomain.padded(p.points.map(\.value), minimumSpan: 0.5))
            .chartXAxis { AxisMarks(values: .stride(by: .year)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.year(.twoDigits)) } }
            .frame(height: 110)
            if let last = p.points.last { Text("as of \(last.date)").font(.caption2).foregroundStyle(.tertiary) }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func format(_ v: Double, _ p: MacroDashboardModel.Panel) -> String {
        switch p.unit {
        case "%": return String(format: "%.2f%%", v)
        case "pp": return String(format: "%+.2f pp", v)
        case "$": return String(format: "$%.2f", v)
        case "k": return String(format: "%+.0fk", v)
        default: return v >= 10_000 ? String(format: "%.0fk", v / 1_000) : String(format: "%.1f", v)
        }
    }

    private func color(_ s: MacroIndicator.Status) -> Color {
        switch s {
        case .ok: return .green
        case .watch: return .orange
        case .warning: return .red
        }
    }
}

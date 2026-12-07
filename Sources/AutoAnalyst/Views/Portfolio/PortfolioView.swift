import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
@Observable
final class PortfolioModel {
    var portfolio = PaperPortfolio()
    var prices: [String: Double] = [:]
    var names: [String: String] = [:]
    var sectors: [String: String] = [:]
    var metrics: [String: [String: Double]] = [:]
    var history: [String: [PriceBar]] = [:]
    var analytics: PortfolioAnalytics?
    var loading = false

    // Stress test
    var preset: MacroPreset = MacroPreset.all[1]
    var stress: WatchlistScenarioResult?
    var stressRunning = false
    var stressError: String?
    var stressStatus = ""

    private let store = JSONStore()

    func load() async {
        portfolio = await store.load(PaperPortfolio.self, from: StoreFiles.portfolio) ?? PaperPortfolio()
    }

    func save() {
        let p = portfolio, store = self.store
        Task { try? await store.save(p, to: StoreFiles.portfolio) }
    }

    func refresh(_ state: AppState) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let market = state.market, pricesProvider = state.prices
        let tickers = Set(portfolio.positions.map(\.ticker))
        for t in tickers {
            if prices[t] == nil || names[t] == nil {
                if let q = try? await market.quote(t) { prices[t] = q.price }
                if let p = try? await market.profile(t) { names[t] = p.name; sectors[t] = p.sector }
            }
            if metrics[t] == nil {
                if let e = state.universe.first(where: { $0.ticker == t }) {
                    metrics[t] = e.values
                } else if let raw = try? await market.rawMetrics(t) {
                    metrics[t] = ParameterRegistry.normalize(finnhubMetrics: raw, price: prices[t])
                }
            }
            if history[t] == nil {
                history[t] = (try? await pricesProvider.history(t, from: Date().addingTimeInterval(-372 * 86_400), to: Date())) ?? []
            }
        }
        recompute(state)
    }

    func recompute(_ state: AppState) {
        analytics = PortfolioAnalyzer.analyze(portfolio, prices: prices, universe: state.universe, metrics: metrics,
                                              names: names, sectors: sectors, history: history)
    }

    func runStress(_ state: AppState) {
        guard let analytics, !analytics.holdings.isEmpty else { return }
        let hm = state.hypothesisModel
        let assistant = state.researchAssistant()
        let preset = self.preset
        stressRunning = true
        stressError = nil
        stress = nil
        stressStatus = "Loading today's macro values…"
        Task {
            await hm.loadBaselines(state)
            var input = HypothesisInput(thesis: "Stress test of a research portfolio under the \"\(preset.name)\" scenario: \(preset.description)",
                                        horizon: .oneYear)
            input.macro = preset.apply(to: hm.input.macro)
            input.tags = preset.tags.map { EventTag(name: $0) }
            let briefs = analytics.holdings.prefix(25).map { h in
                CompanyBrief(ticker: h.ticker, name: h.name, sector: h.sector, price: prices[h.ticker], metrics: metrics[h.ticker] ?? [:])
            }
            stressStatus = "Claude is assessing \(briefs.count) holdings…"
            do {
                var response: AnthropicClient.ClaudeResponse?
                for try await e in assistant.scenarioAcross(input: input, companies: Array(briefs)) {
                    if case .done(let r) = e { response = r }
                }
                guard let r = response else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
                stress = try ResearchAssistant.decode(WatchlistScenarioResult.self, from: r.text)
            } catch {
                stressError = error.localizedDescription
            }
            stressRunning = false
        }
    }
}

@MainActor
struct PortfolioView: View {
    @Environment(AppState.self) private var state
    @State private var newTicker = ""
    @State private var newShares = ""
    @State private var newCost = ""

    private var model: PortfolioModel { state.portfolioModel }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("A hypothetical portfolio for research: no orders, no brokerage connection.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                positionsCard
                if let a = model.analytics, !a.holdings.isEmpty {
                    statsCard(a)
                    HStack(alignment: .top, spacing: 14) {
                        sectorCard(a)
                        correlationCard(a)
                    }
                    FactorExposureCard(title: "Factor exposure",
                                       subtitle: "How the portfolio leans on common investment styles, compared with the synced universe.",
                                       holdings: a.holdings.map { h in
                                           FactorHolding(ticker: h.ticker, weight: h.weight,
                                                         values: (state.universe.first { $0.ticker == h.ticker }?.values ?? [:])
                                                             .merging(model.metrics[h.ticker] ?? [:]) { _, fresh in fresh })
                                       },
                                       universe: state.universe)
                    stressCard(a)
                }
            }
            .padding(20)
        }
        .navigationTitle("Paper Portfolio")
        .toolbar {
            ToolbarItemGroup {
                Button { Task { await model.refresh(state) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .disabled(model.loading)
                Button {
                    for t in state.watchlist where !model.portfolio.positions.contains(where: { $0.ticker == t }) {
                        model.portfolio.positions.append(PaperPosition(ticker: t, shares: 0))
                    }
                    model.save()
                } label: { Label("Add watchlist", systemImage: "star") }
                    .help("Adds watchlist companies with 0 shares; set the sizes afterwards.")
                Button {
                    if let a = model.analytics { ArchiveActions.saveText(CSV.portfolio(a), suggestedName: model.portfolio.name, ext: "csv") }
                } label: { Label("Export CSV", systemImage: "tablecells") }
                    .disabled(model.analytics == nil)
            }
        }
        .task { await model.refresh(state) }
    }

    private var positionsCard: some View {
        SectionCard(title: "Positions") {
            HStack {
                TextField("Ticker", text: $newTicker).frame(width: 90)
                TextField("Shares", text: $newShares).frame(width: 90)
                TextField("Cost / share (optional)", text: $newCost).frame(width: 160)
                Button("Add") { add() }.disabled(newTicker.isEmpty || Double(newShares) == nil)
                Spacer()
                Text("Cash")
                TextField("0", value: Binding(get: { model.portfolio.cash }, set: { model.portfolio.cash = $0; model.save(); model.recompute(state) }),
                          format: .number).frame(width: 100)
            }
            .textFieldStyle(.roundedBorder)
            if model.portfolio.positions.isEmpty {
                Text("Add positions (or your watchlist) to see exposures, risk and stress tests.").foregroundStyle(.secondary)
            }
            ForEach(model.portfolio.positions) { pos in
                let h = model.analytics?.holdings.first { $0.ticker == pos.ticker }
                HStack {
                    Button(pos.ticker) { state.openCompany(pos.ticker) }.buttonStyle(.link)
                        .font(.callout.monospaced().weight(.semibold)).frame(width: 70, alignment: .leading)
                    Text(model.names[pos.ticker] ?? "").font(.callout).lineLimit(1).frame(width: 180, alignment: .leading)
                    TextField("Shares", value: binding(pos.id, \.shares), format: .number).frame(width: 90)
                    Text(Fmt.price(model.prices[pos.ticker])).monospacedDigit().frame(width: 80, alignment: .trailing)
                    Text(FilingFormat.compact(h?.value ?? 0, unit: "USD")).monospacedDigit().frame(width: 90, alignment: .trailing)
                    Text(String(format: "%.1f%%", h?.weight ?? 0)).monospacedDigit().frame(width: 60, alignment: .trailing)
                    Text(Fmt.percent(h?.pnlPercent)).foregroundStyle(Fmt.change(h?.pnlPercent)).monospacedDigit().frame(width: 70, alignment: .trailing)
                    Spacer()
                    Button(role: .destructive) {
                        model.portfolio.positions.removeAll { $0.id == pos.id }
                        model.save()
                        model.recompute(state)
                    } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                .textFieldStyle(.roundedBorder)
                .font(.callout)
            }
        }
    }

    private func binding(_ id: UUID, _ key: WritableKeyPath<PaperPosition, Double>) -> Binding<Double> {
        Binding(get: { model.portfolio.positions.first { $0.id == id }?[keyPath: key] ?? 0 },
                set: { v in
                    if let i = model.portfolio.positions.firstIndex(where: { $0.id == id }) {
                        model.portfolio.positions[i][keyPath: key] = v
                        model.save()
                        model.recompute(state)
                    }
                })
    }

    private func add() {
        guard let shares = Double(newShares) else { return }
        model.portfolio.positions.append(PaperPosition(ticker: newTicker, shares: shares, cost: Double(newCost)))
        model.save()
        newTicker = ""; newShares = ""; newCost = ""
        Task { await model.refresh(state) }
    }

    private func statsCard(_ a: PortfolioAnalytics) -> some View {
        SectionCard(title: "Characteristics & risk", subtitle: "Risk uses the last 12 months of daily prices at today's weights.") {
            HStack(spacing: 10) {
                StatTile(title: "Value", value: FilingFormat.compact(a.totalValue, unit: "USD"))
                StatTile(title: "1-yr return (today's weights)", value: Fmt.percent(a.oneYearReturn), tint: Fmt.change(a.oneYearReturn))
                StatTile(title: "Volatility", value: a.annualVolatility.map { String(format: "%.1f%%", $0) } ?? "–")
                StatTile(title: "Max drawdown", value: a.maxDrawdown.map { String(format: "%.1f%%", $0) } ?? "–", tint: .red)
                StatTile(title: "Worst month", value: a.worstMonth.map { String(format: "%.1f%%", $0) } ?? "–")
            }
            HStack(spacing: 10) {
                StatTile(title: "P/E (earnings-weighted)", value: a.weightedPE.map { String(format: "%.1f×", $0) } ?? "–")
                StatTile(title: "Dividend yield", value: a.weightedDividendYield.map { String(format: "%.2f%%", $0) } ?? "–")
                StatTile(title: "Beta", value: a.weightedBeta.map { String(format: "%.2f", $0) } ?? "–")
                StatTile(title: "Revenue growth", value: a.weightedRevenueGrowth.map { String(format: "%.1f%%", $0) } ?? "–")
                StatTile(title: "Effective holdings", value: String(format: "%.1f", a.effectiveHoldings),
                         detail: a.averageCorrelation.map { String(format: "avg corr %.2f", $0) })
            }
        }
    }

    private func sectorCard(_ a: PortfolioAnalytics) -> some View {
        SectionCard(title: "Sector exposure") {
            Chart(a.sectors) { s in
                BarMark(x: .value("Weight", s.weight), y: .value("Sector", s.label))
                    .foregroundStyle(Color.accentColor.opacity(0.75))
                    .annotation(position: .trailing) { Text(String(format: "%.0f%%", s.weight)).font(.caption2) }
            }
            .frame(height: max(120, CGFloat(a.sectors.count) * 26))
        }
        .frame(maxWidth: .infinity)
    }

    private func correlationCard(_ a: PortfolioAnalytics) -> some View {
        SectionCard(title: "Correlations", subtitle: "Daily returns, last 12 months (top holdings)") {
            if a.correlations.isEmpty {
                Text("Needs price history for at least two holdings.").foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(a.correlations) { p in
                        RectangleMark(x: .value("A", p.a), y: .value("B", p.b))
                            .foregroundStyle(by: .value("Correlation", p.correlation))
                            .annotation(position: .overlay) { Text(String(format: "%.2f", p.correlation)).font(.caption2) }
                    }
                }
                .chartForegroundStyleScale(range: Gradient(colors: [.blue, .white, .red]))
                .frame(height: 260)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func stressCard(_ a: PortfolioAnalytics) -> some View {
        SectionCard(title: "Macro stress test", subtitle: "Claude estimates each holding's 12-month return under a scenario; the portfolio figure is weight-averaged.") {
            HStack {
                Picker("Scenario", selection: Binding(get: { model.preset.name }, set: { n in
                    if let p = MacroPreset.all.first(where: { $0.name == n }) { model.preset = p }
                })) {
                    ForEach(MacroPreset.all) { Text($0.name).tag($0.name) }
                }
                .frame(width: 280)
                Button {
                    model.runStress(state)
                } label: { Label("Run stress test", systemImage: "sparkles") }
                    .disabled(model.stressRunning || !state.hasAnthropicKey)
                if model.stressRunning { ProgressView().controlSize(.small); Text(model.stressStatus).font(.caption) }
            }
            Text(model.preset.description).font(.caption).foregroundStyle(.secondary)
            if let e = model.stressError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let r = model.stress {
                let impact = PortfolioAnalyzer.scenarioImpact(r, analytics: a)
                HStack(spacing: 10) {
                    StatTile(title: "Portfolio, bear", value: String(format: "%+.1f%%", impact.bear), tint: Fmt.change(impact.bear))
                    StatTile(title: "Portfolio, base", value: String(format: "%+.1f%%", impact.base), tint: Fmt.change(impact.base))
                    StatTile(title: "Portfolio, bull", value: String(format: "%+.1f%%", impact.bull), tint: Fmt.change(impact.bull))
                    StatTile(title: "Weight assessed", value: String(format: "%.0f%%", impact.covered))
                }
                Text(r.scenarioSummary).font(.callout)
                ForEach(r.rows.sorted { $0.baseReturnPercent < $1.baseReturnPercent }) { row in
                    HStack {
                        Text(row.ticker).font(.callout.monospaced().weight(.semibold)).frame(width: 70, alignment: .leading)
                        Text(String(format: "%+.0f%% / %+.0f%% / %+.0f%%", row.bearReturnPercent, row.baseReturnPercent, row.bullReturnPercent))
                            .font(.callout.monospacedDigit()).frame(width: 160, alignment: .leading)
                        Text(row.keyDriver).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                ForEach(r.portfolioObservations, id: \.self) { Text("• " + $0).font(.callout) }
            }
        }
    }
}

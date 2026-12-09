import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct CompanyView: View {
    @Environment(AppState.self) private var state
    @State private var model: CompanyViewModel
    @State private var tab: Tab = .overview
    @State private var showDebate = false
    @State private var showNotes = false
    @State private var showReport = false

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview", financials = "Financials", valuation = "Valuation", analysts = "Analysts", news = "News"
        case filings = "Filings & Releases", reader = "Filing reader", ownership = "Ownership", peers = "Peers"
        var id: String { rawValue }
    }

    init(ticker: String) {
        _model = State(initialValue: CompanyViewModel(ticker: ticker))
    }

    private func takeTabRequest() {
        guard let raw = state.companyTabRequest, let t = Tab(rawValue: raw) else { return }
        state.companyTabRequest = nil
        tab = t
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                PriceChartCard(model: model)
                Picker("Section", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onAppear { takeTabRequest() }
                .onChange(of: state.companyTabRequest) { _, _ in takeTabRequest() }

                switch tab {
                case .overview: OverviewSection(model: model)
                case .financials:
                    QuarterlyResultsCard(model: model)
                    FinancialsSection(model: model)
                    DividendCard(model: model)
                    AccountingCard(model: model)
                    CapitalAllocationCard(model: model)
                case .valuation: ValuationView(company: model)
                case .analysts: AnalystSection(model: model)
                case .news: NewsSection(model: model)
                case .filings:
                    EarningsReactionsCard(model: model)
                    FilingsSection(model: model) { filing in
                        model.reader.select(filing, state: state, sector: model.profile.value?.sector)
                        tab = .reader
                    }
                case .reader: FilingReaderView(company: model)
                case .ownership:
                    HeldByFundsCard(ticker: model.ticker)
                    OwnershipSection(model: model)
                case .peers:
                    PeersSection(model: model)
                    SimilarCompaniesCard(model: model)
                }
            }
            .padding(20)
        }
        .navigationTitle(model.ticker)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    state.toggleWatchlist(model.ticker)
                } label: {
                    Label("Watchlist", systemImage: state.watchlist.contains(model.ticker) ? "star.fill" : "star")
                }
                Button {
                    state.openInHypothesisCreator(model.ticker)
                } label: {
                    Label("Open in Hypothesis Creator", systemImage: "wand.and.stars")
                }
                Button {
                    showNotes.toggle()
                } label: {
                    Label("Notes", systemImage: state.notes[model.ticker]?.isEmpty == false ? "note.text" : "note.text.badge.plus")
                }
                .help("Your research notes on this company")
                Button {
                    showDebate = true
                } label: {
                    Label("Bull vs bear", systemImage: "person.2.wave.2")
                }
                .help("Two Claude analysts debate this company")
                Button {
                    showReport = true
                } label: {
                    Label("Research report", systemImage: "doc.richtext")
                }
                .help("Claude writes a full research report on this company, with sources")
                if !state.universe.contains(where: { $0.ticker == model.ticker }) {
                    Button {
                        guard let p = model.profile.value, let m = model.metrics.value else { return }
                        state.addToUniverse(UniverseEntry(ticker: model.ticker, name: p.name, sector: p.sector, country: p.country,
                                                          exchange: p.exchange, values: m))
                    } label: {
                        Label("Add to screening universe", systemImage: "plus.square.on.square")
                    }
                    .disabled(model.metrics.value == nil)
                    .help("Include this company (e.g. a non-US listing) in thesis-profile screening")
                }
                Button {
                    state.addToComparison(model.ticker)
                } label: {
                    Label("Compare", systemImage: "rectangle.split.3x1")
                }
                .help("Add to the Compare view")
                Button {
                    exportReport()
                } label: {
                    Label("Export report", systemImage: "square.and.arrow.up")
                }
                .disabled(model.profile.value == nil)
                Button {
                    Task { await model.loadAll(state) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .task {
            if case .idle = model.profile { await model.loadAll(state) }
        }
        .sheet(isPresented: $showDebate) { DebateSheet(ticker: model.ticker) }
        .sheet(isPresented: $showReport) {
            ResearchReportSheet(model: ResearchReportModel(ticker: model.ticker), company: model.profile.value?.name ?? model.ticker)
        }
        .onChange(of: state.reportRequest) { _, t in if t == model.ticker { state.reportRequest = nil; showReport = true } }
        .onAppear { if state.reportRequest == model.ticker { state.reportRequest = nil; showReport = true } }
        .inspector(isPresented: $showNotes) {
            NoteEditor(ticker: model.ticker, company: model)
                .inspectorColumnWidth(min: 280, ideal: 360, max: 520)
        }
    }

    private func exportReport() {
        guard let profile = model.profile.value else { return }
        let headlines = (model.news.value ?? []).prefix(15).map { "\(DateFormats.ymd.string(from: $0.date)): \($0.headline)" }
        let context = CompanyContext(profile: profile, price: model.quote?.price ?? 0, metrics: model.metrics.value ?? [:],
                                     financials: Array((model.financials.value ?? []).suffix(6)), headlines: headlines,
                                     analyst: model.analysts.value)
        ReportExporter.export(markdown: Report.company(context, filingSummary: model.reader.summary),
                              title: "\(profile.name) research report",
                              suggestedName: "\(model.ticker) report \(DateFormats.ymd.string(from: Date()))")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.profile.value?.name ?? model.ticker).font(.largeTitle.weight(.bold))
                HStack(spacing: 8) {
                    Text(model.ticker).font(.headline.monospaced())
                    if let p = model.profile.value {
                        ForEach([p.exchange, p.sector, p.country].compactMap { $0 }, id: \.self) { tag in
                            Text(tag).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }
            Spacer()
            if let q = model.quote {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Fmt.price(q.price, currency: model.profile.value?.currency)).font(.largeTitle.weight(.semibold)).monospacedDigit()
                    Text("\(q.change.map { String(format: "%+.2f", $0) } ?? "–") (\(Fmt.percent(q.percentChange)))")
                        .foregroundStyle(Color.change(q.change)).monospacedDigit()
                }
            }
        }
    }
}

// MARK: - Chart

@MainActor
struct PriceChartCard: View {
    @Environment(AppState.self) private var state
    @Bindable var model: CompanyViewModel

    var body: some View {
        SectionCard(title: "Price") {
            Picker("Range", selection: $model.chartRange) {
                ForEach(ChartRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)
            .onChange(of: model.chartRange) { Task { await model.loadHistory(state) } }

            LoadingOrError(state: model.history) { bars in
                if bars.isEmpty {
                    Text("No price history returned. Add a free Tiingo key in Settings for reliable daily history.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    let up = (bars.last?.close ?? 0) >= (bars.first?.close ?? 0)
                    let minClose = bars.map(\.close).min() ?? 0
                    let maxClose = bars.map(\.close).max() ?? 1
                    Chart(bars) { bar in
                        AreaMark(x: .value("Date", bar.date), yStart: .value("Base", minClose * 0.98), yEnd: .value("Close", bar.close))
                            .foregroundStyle(LinearGradient(colors: [(up ? Color.green : Color.red).opacity(0.25), .clear],
                                                            startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Date", bar.date), y: .value("Close", bar.close))
                            .foregroundStyle(up ? Color.green : Color.red)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                    .chartYScale(domain: (minClose * 0.98)...(maxClose * 1.02))
                    .frame(height: 240)
                    let change = (bars.last!.close / bars.first!.close - 1) * 100
                    Text("\(model.chartRange.rawValue) change: \(Fmt.percent(change))")
                        .font(.caption).foregroundStyle(Color.change(change))
                }
            }
        }
    }
}

// MARK: - Overview: key stats + profile fit

@MainActor
struct OverviewSection: View {
    @Environment(AppState.self) private var state
    let model: CompanyViewModel
    @State private var profileID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let desc = model.profile.value?.description {
                Text(desc).foregroundStyle(.secondary)
            }
            if let p = model.profile.value {
                HStack {
                    StatTile(title: "Market cap", value: p.marketCapMillions.map(ParameterUnit.millions.format) ?? "–")
                    StatTile(title: "P/E (TTM)", value: Fmt.param(.peTTM, model.metrics.value?[ParameterID.peTTM.rawValue]))
                    StatTile(title: "Revenue growth (YoY)", value: Fmt.param(.revenueGrowthYoY, model.metrics.value?[ParameterID.revenueGrowthYoY.rawValue]))
                    StatTile(title: "Operating margin", value: Fmt.param(.operatingMargin, model.metrics.value?[ParameterID.operatingMargin.rawValue]))
                    StatTile(title: "IPO", value: p.ipoDate ?? "–")
                }
            }
            profileFit
            LoadingOrError(state: model.metrics) { values in
                KeyStatsGrid(values: values, sector: model.profile.value?.sector)
            }
        }
    }

    private func fit(values: [String: Double]) -> (ThesisProfile, ScreenResult?) {
        let profile = state.profiles.first { $0.id == profileID } ?? state.profiles[0]
        let entry = UniverseEntry(ticker: model.ticker, name: model.profile.value?.name ?? model.ticker,
                                  sector: model.profile.value?.sector, values: values)
        let percentiles = SectorPercentiles(universe: state.universe + [entry], parameters: profile.criteria.map(\.parameter))
        var criteria = profile.criteria
        for i in criteria.indices { criteria[i].mustHave = false } // show every row, even failed must-haves
        return (profile, Screener.evaluate(entry, criteria: criteria, percentiles: percentiles))
    }

    @ViewBuilder
    private var profileFit: some View {
        if let values = model.metrics.value, !state.profiles.isEmpty {
            let computed = fit(values: values)
            let profile = computed.0
            let result = computed.1
            SectionCard(title: "Fit with thesis profile", subtitle: "How this company scores against one of your saved profiles") {
                HStack {
                    Picker("Profile", selection: Binding(get: { profile.id }, set: { profileID = $0 })) {
                        ForEach(state.profiles) { Text($0.name).tag($0.id) }
                    }
                    .frame(maxWidth: 280)
                    Spacer()
                    if let r = result {
                        Text(String(format: "Fit %.0f / 100", r.fitScore)).font(.title2.weight(.bold))
                            .foregroundStyle(r.fitScore >= 70 ? Color.green : (r.fitScore >= 45 ? Color.orange : Color.red))
                    }
                }
                if let r = result {
                    ForEach(r.details) { d in
                        FitRow(detail: d, criterion: profile.criteria.first { $0.parameter == d.parameter })
                    }
                }
            }
        }
    }
}

@MainActor
struct FitRow: View {
    let detail: CriterionResult
    let criterion: Criterion?

    var body: some View {
        HStack {
            Image(systemName: icon).foregroundStyle(color)
            Text(detail.parameter.definition.name)
            if criterion?.mustHave == true { Text("must-have").font(.caption2).foregroundStyle(.orange) }
            Spacer()
            Text(Fmt.param(detail.parameter, detail.rawValue)).monospacedDigit()
            Text("target \(criterion?.rangeDescription ?? "")").font(.caption).foregroundStyle(.secondary)
                .frame(width: 170, alignment: .trailing)
        }
    }

    private var icon: String {
        detail.comparedValue == nil ? "questionmark.circle" : (detail.passed ? "checkmark.circle.fill" : "xmark.circle")
    }

    private var color: Color {
        detail.comparedValue == nil ? .secondary : (detail.passed ? .green : .red)
    }
}

@MainActor
struct KeyStatsGrid: View {
    @Environment(AppState.self) private var state
    let values: [String: Double]
    let sector: String?

    var body: some View {
        let medians = SectorPercentiles(universe: state.universe, parameters: ParameterID.allCases)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], spacing: 14) {
            ForEach(ParameterGroup.allCases) { group in
                let rows = ParameterRegistry.all.filter { $0.group == group && values[$0.id.rawValue] != nil }
                if !rows.isEmpty {
                    SectionCard(title: group.rawValue) {
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                            ForEach(rows) { def in
                                GridRow {
                                    Text(def.name).help(def.help)
                                    Spacer()
                                    Text(def.unit.format(values[def.id.rawValue]!)).monospacedDigit().fontWeight(.medium)
                                    Text(medians.median(parameter: def.id, sector: sector).map { "sector \(def.unit.format($0))" } ?? "")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

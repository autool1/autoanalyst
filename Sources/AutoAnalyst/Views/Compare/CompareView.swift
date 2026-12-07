import AutoAnalystCore
import Charts
import SwiftUI

/// Data for side-by-side comparison, cached per ticker.
@MainActor
@Observable
final class CompareModel {
    static let maxCompanies = 6

    struct Company: Identifiable, Sendable {
        let ticker: String
        var name: String
        var sector: String?
        var price: Double?
        var values: [String: Double]
        var financials: [AnnualFinancials]
        var history: [PriceBar]
        var error: String?
        var id: String { ticker }
    }

    var companies: [String: Company] = [:]
    var loading: Set<String> = []

    func load(_ tickers: [String], state: AppState) async {
        let market = state.market, filings = state.filings, prices = state.prices
        let universe = state.universe
        await withTaskGroup(of: Company.self) { group in
            for t in tickers where companies[t] == nil && !loading.contains(t) {
                loading.insert(t)
                group.addTask {
                    await Self.fetch(t, market: market, filings: filings, prices: prices, universe: universe)
                }
            }
            for await c in group {
                companies[c.ticker] = c
                loading.remove(c.ticker)
            }
        }
    }

    nonisolated static func fetch(_ t: String, market: any MarketDataProvider, filings: any FilingsProvider,
                                  prices: any PriceHistoryProvider, universe: [UniverseEntry]) async -> Company {
        async let profile = attempt { try await market.profile(t) }
        async let quote = attempt { try await market.quote(t) }
        async let raw = attempt { try await market.rawMetrics(t) }
        async let fin = attempt { try await filings.annualFinancials(t) }
        async let bars = attempt { try await prices.history(t, from: Date().addingTimeInterval(-372 * 86_400), to: Date()) }
        let p = await profile, q = await quote
        var values = ParameterRegistry.normalize(finnhubMetrics: await raw ?? [:], price: q?.price)
        let years = await fin ?? []
        values.merge(FundamentalsCalculator.derivedValues(years, marketCapUSD: p?.marketCapMillions.map { $0 * 1e6 })) { a, _ in a }
        if let e = universe.first(where: { $0.ticker == t }) { values.merge(e.values) { a, _ in a } }
        return Company(ticker: t, name: p?.name ?? t, sector: p?.sector, price: q?.price, values: values,
                       financials: years, history: await bars ?? [],
                       error: p == nil && q == nil ? "Couldn't load \(t)." : nil)
    }

    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

@MainActor
struct CompareView: View {
    @Environment(AppState.self) private var state
    @State private var newTicker = ""
    @State private var groups: Set<ParameterGroup> = [.valuation, .profitability, .growthHistorical, .health]
    @State private var onlyDifferences = false

    private var model: CompareModel { state.compareModel }
    private var loaded: [CompareModel.Company] { state.compareTickers.compactMap { model.companies[$0] } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                tickerBar
                if state.compareTickers.isEmpty {
                    ContentUnavailableView("Compare companies", systemImage: "rectangle.split.3x1",
                                           description: Text("Add up to \(CompareModel.maxCompanies) tickers, or use “Compare” on a company page."))
                } else {
                    priceChart
                    metricsTable
                    financialsTable
                }
            }
            .padding(20)
        }
        .navigationTitle("Compare")
        .toolbar {
            ToolbarItem {
                Button {
                    ArchiveActions.saveText(CSV.comparison(loaded.map { ($0.ticker, $0.name, $0.values) }),
                                            suggestedName: "Comparison " + state.compareTickers.joined(separator: "-"), ext: "csv")
                } label: { Label("Export CSV", systemImage: "tablecells") }
                    .disabled(loaded.isEmpty)
            }
            ToolbarItem {
                Button {
                    let md = Report.comparison(loaded.map { ($0.ticker, $0.name, $0.values) })
                    ReportExporter.export(markdown: md, title: "Comparison", suggestedName: "Comparison " + state.compareTickers.joined(separator: "-"))
                } label: {
                    Label("Export comparison", systemImage: "square.and.arrow.up")
                }
                .disabled(loaded.isEmpty)
            }
        }
        .task(id: state.compareTickers) { await model.load(state.compareTickers, state: state) }
    }

    private var tickerBar: some View {
        HStack(spacing: 8) {
            ForEach(state.compareTickers, id: \.self) { t in
                HStack(spacing: 4) {
                    Button(t) { state.openCompany(t) }.buttonStyle(.plain).font(.callout.monospaced().weight(.semibold))
                    if model.loading.contains(t) { ProgressView().controlSize(.mini) }
                    Button {
                        state.compareTickers.removeAll { $0 == t }
                    } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.secondary.opacity(0.12), in: Capsule())
            }
            TextField("Add ticker", text: $newTicker)
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
                .onSubmit {
                    let t = newTicker.trimmingCharacters(in: .whitespaces).uppercased()
                    guard !t.isEmpty, !state.compareTickers.contains(t), state.compareTickers.count < CompareModel.maxCompanies else { return }
                    state.compareTickers.append(t)
                    newTicker = ""
                }
            if !state.watchlist.isEmpty {
                Menu("From watchlist") {
                    ForEach(state.watchlist, id: \.self) { t in
                        Button(t) {
                            if !state.compareTickers.contains(t), state.compareTickers.count < CompareModel.maxCompanies {
                                state.compareTickers.append(t)
                            }
                        }
                    }
                }
                .fixedSize()
            }
            Spacer()
        }
    }

    // MARK: Price chart (rebased to 100)

    private struct RebasedPoint: Identifiable {
        let id = UUID()
        let ticker: String
        let date: Date
        let value: Double
    }

    private var priceChart: some View {
        let points: [RebasedPoint] = loaded.flatMap { c -> [RebasedPoint] in
            let bars = c.history.sorted { $0.date < $1.date }
            guard let first = bars.first?.close, first > 0 else { return [] }
            // Weekly sampling keeps the chart light.
            return bars.enumerated().filter { $0.offset % 5 == 0 || $0.offset == bars.count - 1 }
                .map { RebasedPoint(ticker: c.ticker, date: $0.element.date, value: $0.element.close / first * 100) }
        }
        return SectionCard(title: "Price, last 12 months", subtitle: "Rebased to 100 at the start") {
            if points.isEmpty {
                Text("No price history yet.").foregroundStyle(.secondary)
            } else {
                Chart(points) { p in
                    LineMark(x: .value("Date", p.date), y: .value("Rebased", p.value))
                        .foregroundStyle(by: .value("Ticker", p.ticker))
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 220)
            }
        }
    }

    // MARK: Metrics

    private var metricsTable: some View {
        SectionCard(title: "Metrics", subtitle: "Best value in each row is highlighted where “better” is clear-cut.") {
            HStack {
                ForEach(ParameterGroup.allCases, id: \.self) { g in
                    Chip(text: g.rawValue, selected: groups.contains(g)) {
                        if groups.contains(g) { groups.remove(g) } else { groups.insert(g) }
                    }
                }
            }
            Toggle("Hide rows without data for every company", isOn: $onlyDifferences).font(.callout)
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 5) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(loaded) { c in
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(c.ticker).font(.callout.weight(.semibold))
                            Text(c.sector ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                ForEach(ParameterGroup.allCases.filter { groups.contains($0) }, id: \.self) { g in
                    GridRow {
                        Text(g.rawValue).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .gridCellColumns(loaded.count + 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    }
                    ForEach(rows(for: g), id: \.id) { d in
                        GridRow {
                            Text(d.name).font(.callout).frame(maxWidth: 230, alignment: .leading)
                            ForEach(loaded) { c in
                                let v = c.values[d.id.rawValue]
                                Text(v.map(d.unit.format) ?? "–")
                                    .font(.callout.monospacedDigit().weight(isBest(d, v) ? .bold : .regular))
                                    .foregroundStyle(isBest(d, v) ? Color.accentColor : Color.primary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func rows(for group: ParameterGroup) -> [ParameterDefinition] {
        ParameterRegistry.all.filter { d in
            guard d.group == group else { return false }
            let present = loaded.filter { $0.values[d.id.rawValue] != nil }.count
            return onlyDifferences ? present == loaded.count && present > 0 : present > 0
        }
    }

    private func isBest(_ d: ParameterDefinition, _ v: Double?) -> Bool {
        guard let v, let hib = d.higherIsBetter, loaded.count > 1 else { return false }
        let all = loaded.compactMap { $0.values[d.id.rawValue] }
        guard all.count > 1 else { return false }
        return hib ? v == all.max() : v == all.min()
    }

    // MARK: Financials

    private var financialsTable: some View {
        SectionCard(title: "Latest fiscal year (SEC filings)", subtitle: "USD") {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 5) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(loaded) { c in Text("\(c.ticker) FY\(c.financials.last.map { String($0.fiscalYear) } ?? "–")").font(.callout.weight(.semibold)) }
                }
                financialRow("Revenue") { $0.revenue }
                financialRow("Gross profit") { $0.grossProfit }
                financialRow("Operating income") { $0.operatingIncome }
                financialRow("Net income") { $0.netIncome }
                financialRow("Free cash flow") { $0.freeCashFlow }
                financialRow("Cash") { $0.cash }
                financialRow("Long-term debt") { $0.longTermDebt }
            }
        }
    }

    private func financialRow(_ label: String, _ value: @escaping (AnnualFinancials) -> Double?) -> some View {
        GridRow {
            Text(label).font(.callout)
            ForEach(loaded) { c in
                Text(c.financials.last.flatMap(value).map { FilingFormat.compact($0, unit: "USD") } ?? "–").font(.callout.monospacedDigit())
            }
        }
    }
}

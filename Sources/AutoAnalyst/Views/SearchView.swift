import AutoAnalystCore
import SwiftUI

@MainActor
struct SearchView: View {
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var results: [SymbolMatch] = []
    @State private var error: String?
    @State private var searching = false

    private func takePendingSearch() {
        guard let q = state.pendingSearch else { return }
        state.pendingSearch = nil
        query = q
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if query.isEmpty {
                emptyState
            } else if let error {
                ContentUnavailableView("Search failed", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if results.isEmpty && !searching {
                ContentUnavailableView.search(text: query)
            } else {
                List(results) { r in
                    NavigationLink(value: CompanyRoute(ticker: r.ticker)) {
                        HStack {
                            Text(r.ticker).font(.body.monospaced().weight(.semibold)).frame(width: 90, alignment: .leading)
                            Text(r.name)
                            Spacer()
                            if let t = r.type { Text(t).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, placement: .toolbar, prompt: "Ticker or company name")
        .onAppear { takePendingSearch() }
        .onChange(of: state.pendingSearch) { _, _ in takePendingSearch() }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { results = []; return }
            try? await Task.sleep(nanoseconds: 300_000_000) // debounce
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            do {
                results = try await state.market.search(q)
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Find a company").font(.largeTitle.weight(.bold))
                Text("Search US-listed stocks by ticker or name. Open a company for its full overview, analysts' views, filings and news, or send it to the Hypothesis Creator.")
                    .foregroundStyle(.secondary)
                if state.isDemo {
                    SectionCard(title: "Demo mode", subtitle: "Try one of these fictional companies") {
                        FlowLayout {
                            ForEach(DemoProvider.universe().prefix(12)) { e in
                                Chip(text: "\(e.ticker) · \(e.name)") { state.openCompany(e.ticker) }
                            }
                        }
                    }
                }
                if !state.watchlist.isEmpty {
                    SectionCard(title: "Watchlist") {
                        FlowLayout {
                            ForEach(state.watchlist, id: \.self) { t in
                                Chip(text: t) { state.openCompany(t) }
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 800, alignment: .leading)
        }
    }
}

@MainActor
struct WatchlistView: View {
    @Environment(AppState.self) private var state
    @State private var quotes: [String: Quote] = [:]
    @State private var metrics: [String: [String: Double]] = [:]
    @State private var showFactors = false

    var body: some View {
        VStack(spacing: 0) {
            list
            if showFactors, state.watchlist.count >= 2 {
                Divider()
                ScrollView {
                    FactorExposureCard(title: "Watchlist factor exposure",
                                       subtitle: "Equal-weighted, compared with the synced universe.",
                                       holdings: state.watchlist.map { t in
                                           FactorHolding(ticker: t, weight: 1,
                                                         values: (state.universe.first { $0.ticker == t }?.values ?? [:])
                                                             .merging(metrics[t] ?? [:]) { _, fresh in fresh })
                                       },
                                       universe: state.universe)
                        .padding(14)
                }
                .frame(minHeight: 220, idealHeight: 380)
            }
        }
        .task(id: showFactors ? state.watchlist : []) {
            guard showFactors else { return }
            // Companies outside the synced universe: fetch their metrics once.
            for t in state.watchlist where metrics[t] == nil && !state.universe.contains(where: { $0.ticker == t }) {
                if let raw = try? await state.market.rawMetrics(t) {
                    metrics[t] = ParameterRegistry.normalize(finnhubMetrics: raw, price: quotes[t]?.price)
                }
            }
        }
    }

    private var list: some View {
        Group {
            if state.watchlist.isEmpty {
                ContentUnavailableView("No companies yet", systemImage: "star",
                                       description: Text("Use the star on a company page to add it here."))
            } else {
                // Quotes live in the rows: a Table doesn't redraw cells for state outside them.
                Table(state.watchlist.map { WatchRow(ticker: $0, quote: quotes[$0]) }) {
                    TableColumn("Ticker") { r in
                        Button(r.ticker) { state.openCompany(r.ticker) }.buttonStyle(.link)
                    }.width(80)
                    TableColumn("Price") { r in Text(Fmt.price(r.quote?.price)).monospacedDigit() }
                    TableColumn("Change") { r in
                        Text(Fmt.percent(r.quote?.percentChange))
                            .foregroundStyle(Color.change(r.quote?.percentChange)).monospacedDigit()
                    }
                    TableColumn("") { r in
                        HStack(spacing: 8) {
                            Button { state.addToComparison(r.ticker) } label: { Image(systemName: "rectangle.split.3x1") }
                                .buttonStyle(.borderless).help("Compare")
                            Button { state.toggleWatchlist(r.ticker) } label: { Image(systemName: "star.slash") }
                                .buttonStyle(.borderless).help("Remove from watchlist")
                        }
                    }.width(60)
                }
            }
        }
        .navigationTitle("Watchlist")
        .toolbar {
            ToolbarItem {
                Toggle(isOn: $showFactors) { Label("Factor exposure", systemImage: "chart.bar.xaxis") }
                    .disabled(state.watchlist.count < 2)
                    .help("Show how the watchlist leans on value, momentum, quality, size, volatility and growth")
            }
            ToolbarItem {
                Button {
                    state.compareTickers = Array(state.watchlist.prefix(CompareModel.maxCompanies))
                    state.selection = .compare
                } label: {
                    Label("Compare watchlist", systemImage: "rectangle.split.3x1")
                }
                .disabled(state.watchlist.count < 2)
                .help("Open the first \(CompareModel.maxCompanies) watchlist companies in Compare")
            }
        }
        .task(id: state.watchlist) {
            for t in state.watchlist where quotes[t] == nil {
                quotes[t] = try? await state.market.quote(t)
            }
        }
    }

    struct WatchRow: Identifiable {
        let ticker: String
        let quote: Quote?
        var id: String { ticker }
    }
}

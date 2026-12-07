import AutoAnalystCore
import SwiftUI

@MainActor
struct SearchView: View {
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var results: [SymbolMatch] = []
    @State private var error: String?
    @State private var searching = false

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

    var body: some View {
        Group {
            if state.watchlist.isEmpty {
                ContentUnavailableView("No companies yet", systemImage: "star",
                                       description: Text("Use the star on a company page to add it here."))
            } else {
                Table(state.watchlist.map(WatchRow.init)) {
                    TableColumn("Ticker") { r in
                        Button(r.ticker) { state.openCompany(r.ticker) }.buttonStyle(.link)
                    }.width(80)
                    TableColumn("Price") { r in Text(Fmt.price(quotes[r.ticker]?.price)).monospacedDigit() }
                    TableColumn("Change") { r in
                        Text(Fmt.percent(quotes[r.ticker]?.percentChange))
                            .foregroundStyle(Color.change(quotes[r.ticker]?.percentChange)).monospacedDigit()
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
        var id: String { ticker }
    }
}

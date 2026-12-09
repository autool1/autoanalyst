import AutoAnalystCore
import SwiftUI

@MainActor
struct ContentView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            List(selection: $state.selection) {
                Section("Research") {
                    ForEach([SidebarItem.ask, .search, .screener, .hypothesis, .compare, .market, .macro, .situations]) { item in
                        Label(item.rawValue, systemImage: item.icon).tag(item)
                    }
                }
                Section("Library") {
                    ForEach([SidebarItem.hub, .journal, .notebook, .watchlist, .portfolio, .funds, .calendar, .brief]) { item in
                        Label(item.rawValue, systemImage: item.icon).tag(item)
                    }
                    Label(SidebarItem.alerts.rawValue, systemImage: SidebarItem.alerts.icon)
                        .badge(state.monitor.unreadCount)
                        .tag(SidebarItem.alerts)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    UpdateToast()
                    DataSourceBadge()
                }
                .padding(10)
            }
        } detail: {
            NavigationStack(path: $state.path) {
                detail
                    .navigationDestination(for: CompanyRoute.self) { route in
                        CompanyView(ticker: route.ticker)
                    }
            }
        }
        .sheet(isPresented: $state.showPalette) { CommandPalette() }
        .sheet(isPresented: $state.showOnboarding) { OnboardingView() }
    }

    @ViewBuilder
    private var detail: some View {
        switch state.selection ?? .search {
        case .ask: AgentView()
        case .search: SearchView()
        case .screener: ScreenerView()
        case .hypothesis: HypothesisView()
        case .compare: CompareView()
        case .calendar: CalendarView()
        case .macro: MacroDashboardView()
        case .market: MarketOverviewView()
        case .portfolio: PortfolioView()
        case .hub: ResearchHubView()
        case .journal: JournalView()
        case .watchlist: WatchlistView()
        case .alerts: AlertsView()
        case .funds: FundsView()
        case .notebook: NotebookView()
        case .brief: BriefView()
        case .situations: SpecialSituationsView()
        }
    }
}

/// Bottom-of-sidebar indicator: demo vs live data, with a link to Settings.
@MainActor
struct DataSourceBadge: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(state.isDemo ? Color.orange : Color.green).frame(width: 8, height: 8)
                Text(state.isDemo ? "Demo data" : "Live: \(state.market.name)").font(.caption.weight(.semibold))
            }
            if state.isDemo {
                Text("Fictional companies. Add a Finnhub key in Settings for real data.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let since = state.offlineSince {
                Label("Offline since \(since.formatted(date: .omitted, time: .shortened)): showing saved data", systemImage: "wifi.slash")
                    .font(.caption2).foregroundStyle(.orange)
            }
            SettingsLink { Text("Settings…").font(.caption) }
                .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .task {
            // The cache notices when it serves saved data because the network is down.
            while !Task.isCancelled {
                let since = await state.responseCache.offlineSince
                if since != state.offlineSince { state.offlineSince = since }
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }
}

/// Bottom-of-sidebar notice when a newer build is out (or a manual check has something to say).
@MainActor
struct UpdateToast: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let u = state.updater
        if let update = u.offered {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Label("AutoAnalyst \(update.version.description) is available", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button { u.dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help("Hide this version")
                        .disabled(u.phase != .idle)
                }
                if let current = u.currentVersion {
                    Text("You have \(current.description)\(u.channel == .nightly ? " (nightly)" : "").").font(.caption2).foregroundStyle(.secondary)
                }
                HStack {
                    Button(u.phase == .downloading ? "Downloading…" : u.phase == .installing ? "Installing…" : "Update & Relaunch") {
                        u.installAndRelaunch()
                    }
                    .controlSize(.small)
                    .disabled(u.phase != .idle)
                    Link("What's new", destination: update.pageURL).font(.caption)
                }
                if let e = u.error { Text(e).font(.caption2).foregroundStyle(.red) }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        } else if let m = u.message ?? u.error {
            HStack(alignment: .firstTextBaseline) {
                Text(m).font(.caption2).foregroundStyle(u.error != nil ? .red : .secondary)
                Spacer()
                Button { u.message = nil; u.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
            .padding(8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

import AppKit
import AutoAnalystCore
import Foundation
import Observation
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case ask = "Ask AutoAnalyst"
    case search = "Search"
    case screener = "Thesis Profiles"
    case hypothesis = "Hypothesis Creator"
    case compare = "Compare"
    case calendar = "Calendar"
    case macro = "Macro"
    case situations = "Special Situations"
    case market = "Market Overview"
    case portfolio = "Paper Portfolio"
    case hub = "Research Hub"
    case journal = "Thesis Journal"
    case watchlist = "Watchlist"
    case alerts = "Alerts"
    case funds = "Superinvestors"
    case notebook = "Notebook"
    case brief = "Daily Brief"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .ask: return "bubble.left.and.text.bubble.right"
        case .search: return "magnifyingglass"
        case .screener: return "slider.horizontal.3"
        case .hypothesis: return "wand.and.stars"
        case .compare: return "rectangle.split.3x1"
        case .calendar: return "calendar"
        case .situations: return "arrow.triangle.branch"
        case .macro: return "globe.americas"
        case .market: return "square.grid.3x3"
        case .portfolio: return "briefcase"
        case .hub: return "square.grid.2x2"
        case .journal: return "book.closed"
        case .watchlist: return "star"
        case .alerts: return "bell"
        case .funds: return "person.3"
        case .notebook: return "note.text"
        case .brief: return "newspaper"
        }
    }
}

struct CompanyRoute: Hashable {
    let ticker: String
}

@MainActor
@Observable
final class AppState {
    // MARK: Services
    /// Screenshot runs keep keys in memory, so they never read (or prompt for) the Keychain.
    let secrets: any SecretsStore = SnapshotMode.isActive ? MemorySecretsStore() : KeychainStore()
    let store = JSONStore()

    private(set) var market: any MarketDataProvider = DemoProvider()
    private(set) var prices: any PriceHistoryProvider = DemoProvider()
    private(set) var filings: any FilingsProvider = DemoProvider()
    private(set) var macro: any MacroProvider = DemoProvider()
    private(set) var earningsCalendar: any EarningsCalendarProvider = DemoProvider()
    private(set) var fundsProvider: any FundHoldingsProvider = DemoProvider()
    private(set) var historicalFundamentals: any HistoricalFundamentalsProvider = DemoProvider()
    private(set) var segmentProvider: any SegmentProvider = DemoProvider()
    private(set) var macroCalendar: any MacroCalendarProvider = DemoProvider()
    private(set) var situations: any SpecialSituationsProvider = DemoProvider()
    private(set) var isDemo = true
    private(set) var macroIsDemo = true

    // MARK: Settings (UserDefaults-backed)
    var secContact: String = UserDefaults.standard.string(forKey: "secContact") ?? "" {
        didSet { UserDefaults.standard.set(secContact, forKey: "secContact"); rebuildProviders() }
    }
    var claudeModel: String = UserDefaults.standard.string(forKey: "claudeModel") ?? AnthropicClient.defaultModel {
        didSet { UserDefaults.standard.set(claudeModel, forKey: "claudeModel") }
    }
    var claudeEffort: String = UserDefaults.standard.string(forKey: "claudeEffort") ?? "high" {
        didSet { UserDefaults.standard.set(claudeEffort, forKey: "claudeEffort") }
    }
    var universeSize: Int = UserDefaults.standard.object(forKey: "universeSize") as? Int ?? 500 {
        didSet { UserDefaults.standard.set(universeSize, forKey: "universeSize") }
    }
    /// "US" or "Global": whether search covers every exchange Finnhub lists.
    /// Non-US exchanges to include in universe syncs (Finnhub codes), and how many listings from each.
    var globalExchanges: [String] = UserDefaults.standard.stringArray(forKey: "globalExchanges") ?? [] {
        didSet { UserDefaults.standard.set(globalExchanges, forKey: "globalExchanges") }
    }
    var perExchangeLimit: Int = UserDefaults.standard.object(forKey: "perExchangeLimit") as? Int ?? 100 {
        didSet { UserDefaults.standard.set(perExchangeLimit, forKey: "perExchangeLimit") }
    }

    var globalSearch: Bool = UserDefaults.standard.bool(forKey: "globalSearch") {
        didSet { UserDefaults.standard.set(globalSearch, forKey: "globalSearch"); rebuildProviders() }
    }

    /// On-disk cache of data-provider responses (faster pages, fewer rate-limited calls, works offline).
    let responseCache = ResponseCache(directory: ResponseCache.defaultDirectory)
    /// Set while pages are being served from the cache because the network is unreachable.
    var offlineSince: Date?
    var useResponseCache: Bool = UserDefaults.standard.object(forKey: "useResponseCache") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useResponseCache, forKey: "useResponseCache"); rebuildProviders() }
    }

    var forceDemo: Bool = UserDefaults.standard.bool(forKey: "forceDemo") {
        didSet { UserDefaults.standard.set(forceDemo, forKey: "forceDemo"); rebuildProviders(); reloadUniverse() }
    }

    // MARK: Data
    var profiles: [ThesisProfile] = []
    var hypotheses: [SavedHypothesis] = []
    var watchlist: [String] = []
    /// Tickers in the Compare view (not persisted).
    var compareTickers: [String] = []
    let compareModel = CompareModel()
    let agentModel = AgentModel()
    let updater = Updater()
    let monitor = Monitor()
    let macroModel = MacroDashboardModel()
    let fundsModel = FundsModel()
    let portfolioModel = PortfolioModel()
    let hubModel = HubModel()
    /// Per-company research notes (ticker → markdown), persisted.
    var notes: [String: String] = [:]
    var noteDates: [String: Date] = [:]
    /// User-defined formula metrics for the screener.
    var customMetrics: [CustomMetric] = []
    var showPalette = false
    var showOnboarding = !SnapshotMode.isActive && !UserDefaults.standard.bool(forKey: "onboarded")

    func addToComparison(_ ticker: String) {
        let t = ticker.uppercased()
        if !compareTickers.contains(t) { compareTickers.append(t) }
        if compareTickers.count > CompareModel.maxCompanies { compareTickers.removeFirst() }
        selection = .compare
        path = NavigationPath()
    }
    /// The screening universe. Peer-relative values (value vs fundamentals) are recomputed whenever it changes.
    var universe: [UniverseEntry] = [] {
        didSet {
            guard !annotatingUniverse else { return }
            annotatingUniverse = true
            universe = RelativeValue.annotate(universe)
            annotatingUniverse = false
        }
    }
    @ObservationIgnored private var annotatingUniverse = false
    var syncProgress: SyncProgress?
    var syncError: String?
    private var syncTask: Task<Void, Never>?
    /// (done, total) requests of the running EDGAR deep sync.
    var edgarProgress: (Int, Int)?
    var edgarMessage: String?
    private var edgarTask: Task<Void, Never>?
    var ownershipPhase: OwnershipSync.Phase?
    var ownershipMessage: String?
    var ownershipInfo: OwnershipSyncInfo?
    private var ownershipTask: Task<Void, Never>?
    var insiderStatus: String?
    var insiderMessage: String?
    var insiderInfo: InsiderSyncInfo?
    private var insiderTask: Task<Void, Never>?
    var isInsiderSyncing: Bool { insiderTask != nil }
    var shortStatus: String?
    var shortMessage: String?
    var shortInfo: ShortInterestSyncInfo?
    private var shortTask: Task<Void, Never>?
    var isShortSyncing: Bool { shortTask != nil }
    var isOwnershipSyncing: Bool { ownershipTask != nil }

    // MARK: Navigation
    var selection: SidebarItem? = .search {
        didSet { if oldValue != selection { path = NavigationPath() } }
    }
    var path = NavigationPath()
    /// Lives here (not in the view) so a running projection survives switching sidebar sections.
    let hypothesisModel = HypothesisViewModel()

    init() {
        rebuildProviders()
    }

    // MARK: Providers

    func rebuildProviders() {
        let finnhubKey = secrets.get(.finnhub) ?? ""
        let fredKey = secrets.get(.fred) ?? ""
        let tiingoKey = secrets.get(.tiingo) ?? ""
        let cache = useResponseCache ? responseCache : nil

        if SnapshotMode.isActive || forceDemo || finnhubKey.isEmpty {
            let demo = DemoProvider()
            market = demo; prices = demo; filings = demo; earningsCalendar = demo; fundsProvider = demo; historicalFundamentals = demo; segmentProvider = demo
            situations = demo
            isDemo = true
        } else {
            let finnhub = FinnhubProvider(apiKey: finnhubKey, searchExchange: globalSearch ? nil : "US", cache: cache)
            market = finnhub
            earningsCalendar = finnhub
            var sources: [any PriceHistoryProvider] = []
            if !tiingoKey.isEmpty { sources.append(TiingoProvider(apiKey: tiingoKey, cache: cache)) }
            sources.append(StooqProvider(cache: cache))
            sources.append(finnhub)
            prices = FallbackPriceHistory(sources)
            let ua = "AutoAnalyst/0.1 (personal research) \(secContact)"
            let edgar = EdgarProvider(userAgent: ua, responseCache: cache)
            filings = edgar
            fundsProvider = edgar
            historicalFundamentals = edgar
            segmentProvider = edgar
            situations = edgar
            isDemo = false
        }
        if SnapshotMode.isActive || forceDemo || fredKey.isEmpty {
            macro = DemoProvider()
            macroCalendar = DemoProvider()
            macroIsDemo = true
        } else {
            let fred = FREDProvider(apiKey: fredKey, cache: cache)
            macro = fred
            macroCalendar = fred
            macroIsDemo = false
        }
    }

    func claudeEngine() -> HypothesisEngine {
        HypothesisEngine(client: AnthropicClient(apiKey: secrets.get(.anthropic) ?? "", model: claudeModel, effort: claudeEffort))
    }

    func researchAssistant() -> ResearchAssistant {
        ResearchAssistant(client: AnthropicClient(apiKey: secrets.get(.anthropic) ?? "", model: claudeModel, effort: claudeEffort))
    }

    func filingAnalyst() -> FilingAnalyst {
        FilingAnalyst(client: AnthropicClient(apiKey: secrets.get(.anthropic) ?? "", model: claudeModel, effort: claudeEffort))
    }

    var hasAnthropicKey: Bool { !(secrets.get(.anthropic) ?? "").isEmpty }

    // MARK: Persistence

    func load() async {
        profiles = await store.load([ThesisProfile].self, from: StoreFiles.profiles) ?? ThesisProfile.starterProfiles
        hypotheses = await store.load([SavedHypothesis].self, from: StoreFiles.hypotheses) ?? []
        watchlist = await store.load([String].self, from: StoreFiles.watchlist) ?? []
        notes = await store.load([String: String].self, from: StoreFiles.notes) ?? [:]
        noteDates = await store.load([String: Date].self, from: "note-dates.json") ?? [:]
        customMetrics = await store.load([CustomMetric].self, from: "custom-metrics.json") ?? []
        ownershipInfo = await store.load(OwnershipSyncInfo.self, from: StoreFiles.ownershipSync)
        insiderInfo = await store.load(InsiderSyncInfo.self, from: StoreFiles.insiderSync)
        shortInfo = await store.load(ShortInterestSyncInfo.self, from: StoreFiles.shortInterestSync)
        let cache = responseCache
        Task.detached(priority: .background) { await cache.prune() }
        reloadUniverse()
        await fundsModel.load()
        await portfolioModel.load()
        await monitor.load()
        if !SnapshotMode.isActive { monitor.start(self) }
    }

    /// Demo mode uses the built-in fictional universe; live mode loads the last synced universe from disk.
    func reloadUniverse() {
        if isDemo {
            universe = DemoProvider.universe()
        } else {
            let store = self.store
            Task { [weak self] in
                let saved = await store.load([UniverseEntry].self, from: StoreFiles.universe) ?? []
                self?.universe = saved
            }
        }
    }

    /// Adds (or refreshes) one company in the screening universe, e.g. a non-US listing found via search.
    func addToUniverse(_ entry: UniverseEntry) {
        universe.removeAll { $0.ticker == entry.ticker }
        universe.append(entry)
        guard !isDemo else { return }
        let snapshot = universe
        Task { try? await store.save(snapshot, to: StoreFiles.universe) }
    }

    func saveProfiles() {
        let snapshot = profiles
        Task { try? await store.save(snapshot, to: StoreFiles.profiles) }
    }

    func saveNotes() {
        let snapshot = notes.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, dates = noteDates
        Task {
            try? await store.save(snapshot, to: StoreFiles.notes)
            try? await store.save(dates, to: "note-dates.json")
        }
    }

    func saveCustomMetrics() {
        let snapshot = customMetrics
        Task { try? await store.save(snapshot, to: "custom-metrics.json") }
    }

    func setNote(_ ticker: String, _ text: String) {
        notes[ticker] = text
        noteDates[ticker] = Date()
        saveNotes()
    }

    func saveHypotheses() {
        let snapshot = hypotheses
        Task { try? await store.save(snapshot, to: StoreFiles.hypotheses) }
    }

    func toggleWatchlist(_ ticker: String) {
        if let i = watchlist.firstIndex(of: ticker) { watchlist.remove(at: i) } else { watchlist.append(ticker) }
        let snapshot = watchlist
        Task { try? await store.save(snapshot, to: StoreFiles.watchlist) }
    }

    func upsert(_ h: SavedHypothesis) {
        if let i = hypotheses.firstIndex(where: { $0.id == h.id }) { hypotheses[i] = h } else { hypotheses.insert(h, at: 0) }
        saveHypotheses()
    }

    // MARK: Universe sync

    var isSyncing: Bool { syncTask != nil }

    func startUniverseSync() {
        guard syncTask == nil else { return }
        if isDemo { reloadUniverse(); return }
        syncError = nil
        let market = self.market, filings = self.filings, store = self.store
        let size = universeSize, existing = universe
        let exchanges = globalExchanges, perExchange = perExchangeLimit
        syncProgress = SyncProgress(total: size + exchanges.count * perExchange)
        syncTask = Task { [weak self] in
            do {
                var extra: [ListedCompany] = []
                if let lister = market as? any ExchangeListingProvider {
                    for code in exchanges {
                        // Finnhub doesn't rank these by size; the first N common stocks are taken.
                        if let list = try? await lister.listedSymbols(exchange: code) { extra += list.prefix(perExchange) }
                    }
                }
                let sync = await UniverseSync(market: market, listing: filings, store: store)
                let result = try await sync.run(size: size, existing: existing, extra: extra) { [weak self] progress, snapshot in
                    Task { @MainActor [weak self] in
                        guard let self, self.isSyncing else { return } // ignore updates that arrive after the end
                        self.syncProgress = progress
                        if !snapshot.isEmpty { self.universe = snapshot }
                    }
                }
                self?.universe = result
                if let self, (self.filings as? EdgarProvider)?.isConfigured == true {
                    self.syncTask = nil
                    self.syncProgress = nil
                    self.startEdgarDeepSync()
                    return
                }
            } catch let e where e is CancellationError || Task.isCancelled {
                // stopped by the user; partial results were saved
            } catch {
                self?.syncError = error.localizedDescription
            }
            self?.syncTask = nil
            self?.syncProgress = nil
        }
    }

    func stopUniverseSync() {
        syncTask?.cancel()
        edgarTask?.cancel()
        ownershipTask?.cancel()
        insiderTask?.cancel()
        shortTask?.cancel()
    }

    /// Short interest % of float for every universe company from FINRA's latest report (no key needed).
    func startShortInterestSync() {
        guard shortTask == nil, !universe.isEmpty, !isDemo else { return }
        let store = self.store, market = self.market
        shortMessage = nil
        shortStatus = "Short interest: finding FINRA's latest report…"
        shortTask = Task { [weak self] in
            do {
                let finra = FINRAShortInterest()
                guard let date = try await finra.settlementDates().first else { throw ProviderError.notFound("FINRA short interest dates") }
                let records = try await finra.records(settlementDate: date) { [weak self] n in
                    Task { @MainActor [weak self] in
                        guard let self, self.isShortSyncing else { return }
                        self.shortStatus = "Short interest: \(n.formatted()) records (\(date))…"
                    }
                }
                // Read the universe now, so insider-ownership estimates from a Form 4 sync are used for float.
                guard let current = self?.universe else { return }
                let shares = try await Self.sharesOutstanding(for: current, store: store, market: market)
                let pct = ShortInterestCalculator.percentOfFloat(records, universe: current, sharesOutstanding: shares)
                guard let latest = self?.universe else { return }
                let signals = ShortInterestCalculator.signals(records, universe: latest)
                let (updated, count) = ShortInterestCalculator.apply(pct, signals: signals, to: latest)
                let info = ShortInterestSyncInfo(settlementDate: date, updated: count)
                try? await store.save(updated, to: StoreFiles.universe)
                try? await store.save(info, to: StoreFiles.shortInterestSync)
                self?.universe = updated
                self?.shortInfo = info
                self?.shortMessage = "Short interest for \(count) of \(updated.count) companies (FINRA, settled \(date))."
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self?.shortMessage = error.localizedDescription
            }
            self?.shortTask = nil
            self?.shortStatus = nil
        }
    }

    /// Shares outstanding per universe ticker: profiles saved by the universe sync, then Finnhub for the rest.
    nonisolated static func sharesOutstanding(for universe: [UniverseEntry], store: JSONStore,
                                              market: any MarketDataProvider) async throws -> [String: Double] {
        let profiles = await store.load([String: CompanyProfile].self, from: StoreFiles.profileCache) ?? [:]
        var shares: [String: Double] = [:]
        for (t, p) in profiles { if let m = p.sharesOutstandingMillions, m > 0 { shares[t] = m * 1_000_000 } }
        for e in universe where shares[e.ticker] == nil {
            try Task.checkCancellation()
            if let m = try? await market.profile(e.ticker).sharesOutstandingMillions, m > 0 { shares[e.ticker] = m * 1_000_000 }
        }
        return shares
    }

    /// Uses directors-and-officers ownership from extracted proxy statements in place of the Form 4 estimate.
    func applyProxyOwnership(_ saved: [SavedProxy]) {
        let overrides = ProxyOwnership.overrides(saved)
        guard !overrides.isEmpty, universe.contains(where: { overrides[$0.ticker] != nil }) else { return }
        universe = ProxyOwnership.apply(overrides, to: universe)
        if !isDemo {
            let snapshot = universe, store = self.store
            Task { try? await store.save(snapshot, to: StoreFiles.universe) }
        }
    }

    /// Estimates insider ownership for every universe company from eight quarters of the SEC's Form 3/4/5 data sets.
    func startInsiderSync() {
        guard insiderTask == nil, !universe.isEmpty else { return }
        guard let edgar = filings as? EdgarProvider, edgar.isConfigured else {
            insiderMessage = "Insider ownership needs live SEC data: add your contact e-mail in Settings."
            return
        }
        let snapshot = universe, store = self.store, market = self.market
        insiderMessage = nil
        insiderStatus = "Form 4: starting…"
        insiderTask = Task { [weak self] in
            do {
                let shares = try await Self.sharesOutstanding(for: snapshot, store: store, market: market)
                let listing = try await edgar.listedCompanies()
                var (updated, info) = try await InsiderOwnershipSync(edgar: edgar).run(universe: snapshot, sharesOutstanding: shares,
                                                                                       listing: listing) { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard let self, self.isInsiderSyncing else { return }
                        self.insiderStatus = status
                    }
                }
                // Companies whose proxy statement was read keep the proxy's own figure.
                let proxies = await store.load([String: SavedProxy].self, from: StoreFiles.proxies) ?? [:]
                updated = ProxyOwnership.apply(ProxyOwnership.overrides(Array(proxies.values)), to: updated)
                try? await store.save(updated, to: StoreFiles.universe)
                try? await store.save(info, to: StoreFiles.insiderSync)
                self?.universe = updated
                self?.insiderInfo = info
                self?.insiderMessage = "Insider ownership for \(info.updated) of \(updated.count) companies, from Form 3/4/5 filings \(info.quarters.last ?? "")–\(info.quarters.first ?? "")."
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self?.insiderMessage = error.localizedDescription
            }
            self?.insiderTask = nil
            self?.insiderStatus = nil
        }
    }

    /// Estimates institutional ownership for every universe company from the SEC's quarterly 13F data set
    /// (a ~100 MB download, read once per quarter).
    func startOwnershipSync() {
        guard ownershipTask == nil, !universe.isEmpty else { return }
        guard let edgar = filings as? EdgarProvider, edgar.isConfigured else {
            ownershipMessage = "Institutional ownership needs live SEC data: add your contact e-mail in Settings."
            return
        }
        let snapshot = universe, store = self.store, market = self.market
        ownershipMessage = nil
        ownershipPhase = .finding
        ownershipTask = Task { [weak self] in
            do {
                let shares = try await Self.sharesOutstanding(for: snapshot, store: store, market: market)
                let listing = try await edgar.listedCompanies()
                let history = await store.load(OwnershipHistory.self, from: StoreFiles.ownershipHistory) ?? [:]
                let (updated, info, newHistory) = try await OwnershipSync(edgar: edgar).run(universe: snapshot, sharesOutstanding: shares,
                                                                                            listing: listing, history: history) { [weak self] phase in
                    Task { @MainActor [weak self] in
                        guard let self, self.isOwnershipSyncing else { return }
                        self.ownershipPhase = phase
                    }
                }
                try? await store.save(updated, to: StoreFiles.universe)
                try? await store.save(info, to: StoreFiles.ownershipSync)
                try? await store.save(newHistory, to: StoreFiles.ownershipHistory)
                self?.universe = updated
                self?.ownershipInfo = info
                self?.ownershipMessage = "Institutional ownership for \(info.updated) of \(updated.count) companies, from \(info.filings) 13F reports (holdings as of \(info.period))."
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self?.ownershipMessage = error.localizedDescription
            }
            self?.ownershipTask = nil
            self?.ownershipPhase = nil
        }
    }

    var isEdgarSyncing: Bool { edgarTask != nil }

    /// Adds Altman Z, Piotroski F, dilution and R&D/SBC/capex ratios to every universe entry.
    func startEdgarDeepSync() {
        guard edgarTask == nil, !universe.isEmpty else { return }
        guard let edgar = filings as? EdgarProvider else {
            edgarMessage = "EDGAR deep sync is only needed with live data (demo data already includes these values)."
            return
        }
        let snapshot = universe, store = self.store
        edgarMessage = nil
        edgarProgress = (0, EdgarDeepSync.requestCount)
        edgarTask = Task { [weak self] in
            do {
                let listing = try await edgar.listedCompanies()
                let updated = try await EdgarDeepSync(edgar: edgar).run(universe: snapshot, listing: listing) { [weak self] done, total in
                    Task { @MainActor [weak self] in
                        guard let self, self.isEdgarSyncing else { return }
                        self.edgarProgress = (done, total)
                    }
                }
                try? await store.save(updated, to: StoreFiles.universe)
                let covered = updated.filter { $0.values[ParameterID.piotroskiF.rawValue] != nil }.count
                self?.universe = updated
                self?.edgarMessage = "EDGAR data added for \(covered) of \(updated.count) companies (FY\(EdgarDeepSync.latestCompleteYear()))."
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self?.edgarMessage = error.localizedDescription
            }
            self?.edgarTask = nil
            self?.edgarProgress = nil
        }
    }

    // MARK: Navigation helpers

    func openCompany(_ ticker: String) {
        path.append(CompanyRoute(ticker: ticker))
    }

    func openInHypothesisCreator(_ ticker: String) {
        if hypothesisModel.input.ticker != ticker {
            hypothesisModel.startNew(ticker: ticker)
        }
        selection = .hypothesis
    }

    func openSavedHypothesis(_ h: SavedHypothesis) {
        hypothesisModel.load(h)
        selection = .hypothesis
    }

    /// Search text handed over by a link or Shortcut; SearchView takes it on appear.
    var pendingSearch: String?
    /// Section to open on the next company page (CompanyView.Tab raw value) and filing reader mode.
    var companyTabRequest: String?
    var readerModeRequest: String?
    /// Ticker whose research report sheet should open (used by snapshots).
    var reportRequest: String?

    /// Runs an `autoanalyst://` link (from Shortcuts, Spotlight or another app).
    func handle(_ link: AppLink) {
        switch link {
        case .company(let t):
            selection = .search
            path = NavigationPath()
            openCompany(t)
        case .ask(let q):
            selection = .ask
            if hasAnthropicKey { agentModel.ask(q, state: self) }
        case .addToWatchlist(let t):
            if !watchlist.contains(t) { toggleWatchlist(t) }
            selection = .watchlist
        case .hypothesis(let id):
            selection = .journal
            if let h = hypotheses.first(where: { $0.id == id }) { openSavedHypothesis(h) }
        case .notes:
            selection = .notebook
        case .brief:
            selection = .brief
        case .search(let q):
            pendingSearch = q
            selection = .search
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

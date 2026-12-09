import AutoAnalystCore
import Foundation
import Observation
import UserNotifications

/// Runs alert checks every few minutes while the app is open, keeps a quote cache for the menu bar,
/// posts macOS notifications and writes the daily brief.
@MainActor
@Observable
final class Monitor {
    var rules: [AlertRule] = []
    var events: [AlertEvent] = []
    var state = AlertState()
    var briefs: [DailyBrief] = []
    var quotes: [String: Quote] = [:]
    /// Latest normalized parameter values for tickers with kill criteria.
    var metrics: [String: [String: Double]] = [:]
    var lastRun: Date?
    var running = false
    var lastError: String?
    var briefRunning = false
    var briefError: String?

    var intervalMinutes: Int = UserDefaults.standard.object(forKey: "monitorInterval") as? Int ?? 15 {
        didSet { UserDefaults.standard.set(intervalMinutes, forKey: "monitorInterval") }
    }
    var autoBrief: Bool = UserDefaults.standard.object(forKey: "autoBrief") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoBrief, forKey: "autoBrief") }
    }
    var briefHour: Int = UserDefaults.standard.object(forKey: "briefHour") as? Int ?? 8 {
        didSet { UserDefaults.standard.set(briefHour, forKey: "briefHour") }
    }
    var notificationsEnabled: Bool = UserDefaults.standard.object(forKey: "notifications") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "notifications") }
    }
    var autoCheckIns: Bool = UserDefaults.standard.object(forKey: "autoCheckIns") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoCheckIns, forKey: "autoCheckIns") }
    }
    var checkInEveryDays: Int = UserDefaults.standard.object(forKey: "checkInEveryDays") as? Int ?? 30 {
        didSet { UserDefaults.standard.set(checkInEveryDays, forKey: "checkInEveryDays") }
    }
    var checkInRunning = false

    var unreadCount: Int { events.filter { !$0.read }.count }

    private var loop: Task<Void, Never>?
    private let store = JSONStore()

    /// Notifications need a real app bundle (not `swift run`).
    static var canNotify: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    func load() async {
        rules = await store.load([AlertRule].self, from: StoreFiles.alerts) ?? AlertEngine.defaultRules
        state = await store.load(AlertState.self, from: StoreFiles.alertState) ?? AlertState()
        events = await store.load([AlertEvent].self, from: "alert-events.json") ?? []
        briefs = await store.load([DailyBrief].self, from: StoreFiles.briefs) ?? []
    }

    func save() {
        let r = rules, s = state, e = Array(events.prefix(300)), b = Array(briefs.prefix(60)), store = self.store
        Task {
            try? await store.save(r, to: StoreFiles.alerts)
            try? await store.save(s, to: StoreFiles.alertState)
            try? await store.save(e, to: "alert-events.json")
            try? await store.save(b, to: StoreFiles.briefs)
        }
    }

    func start(_ app: AppState) {
        guard loop == nil else { return }
        if Self.canNotify, notificationsEnabled {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
        loop = Task { [weak self] in
            // Small delay so launch isn't competing with the first screen's requests.
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                await self.runOnce(app)
                await self.maybeAutoBrief(app)
                await self.maybeAutoCheckIns(app)
                let minutes = max(5, self.intervalMinutes)
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    func runOnce(_ app: AppState) async {
        guard !running else { return }
        running = true
        lastError = nil
        defer { running = false }
        let market = app.market, filings = app.filings
        let watchlist = app.watchlist, hypotheses = app.hypotheses
        let needed = AlertEngine.tickers(for: rules, watchlist: watchlist, hypotheses: hypotheses)
        let killTickers = AlertEngine.killCriteriaTickers(hypotheses)
        let quoteTickers = needed.quotes.union(watchlist).union(killTickers)

        var snapshot = MonitorSnapshot(watchlist: watchlist)
        snapshot.hypotheses = hypotheses
        for t in quoteTickers.sorted() {
            if let q = try? await market.quote(t) { snapshot.quotes[t] = q }
        }
        for t in needed.filings.sorted() {
            if let f = try? await filings.filings(t, limit: 40) { snapshot.filings[t] = f }
        }
        for t in needed.insiders.sorted() {
            if let i = try? await market.insiderTransactions(t) { snapshot.insiders[t] = i }
        }
        if rules.contains(where: { $0.enabled && $0.kind == .specialSituation }) {
            snapshot.specialSituations = (try? await app.situations.specialSituations(days: 14)) ?? []
        }
        for r in rules where r.enabled && r.kind == .screenerChange {
            guard let pid = r.profileID, let profile = app.profiles.first(where: { $0.id == pid }) else { continue }
            snapshot.topByProfile[pid] = Screener.run(profile, universe: app.universe, customMetrics: app.customMetrics).prefix(r.topN).map(\.entry.ticker)
            snapshot.profileNames[pid] = profile.name
        }
        for t in killTickers.sorted() {
            snapshot.metrics[t] = await Self.currentMetrics(t, market: market, price: snapshot.quotes[t]?.price,
                                                            synced: app.universe.first { $0.ticker == t }?.values)
        }
        quotes.merge(snapshot.quotes) { _, new in new }
        metrics.merge(snapshot.metrics) { _, new in new }

        let (newEvents, newState) = AlertEngine.evaluate(rules: rules, snapshot: snapshot, state: state)
        state = newState
        recordKillCriteriaBreaks(app, snapshot: snapshot)
        if !newEvents.isEmpty {
            events.insert(contentsOf: newEvents, at: 0)
            notify(newEvents)
            deliver(newEvents, app: app)
        }
        lastRun = Date()
        save()
    }

    /// Remembers when each kill criterion first broke, for the thesis scorecard.
    private func recordKillCriteriaBreaks(_ app: AppState, snapshot: MonitorSnapshot) {
        var changed = false
        for i in app.hypotheses.indices where !app.hypotheses[i].killCriteria.isEmpty {
            let t = app.hypotheses[i].input.ticker
            let values = KillCriteria.values(metrics: snapshot.metrics[t] ?? [:], price: snapshot.quotes[t]?.price)
            for s in KillCriteria.evaluate(app.hypotheses[i].killCriteria, values: values) where s.state == .broken {
                guard let j = app.hypotheses[i].killCriteria.firstIndex(where: { $0.id == s.criterion.id }),
                      app.hypotheses[i].killCriteria[j].firstBrokenAt == nil else { continue }
                app.hypotheses[i].killCriteria[j].firstBrokenAt = Date()
                changed = true
            }
        }
        if changed { app.saveHypotheses() }
    }

    /// Phone / chat delivery settings.
    let channels = PhoneChannels()

    /// Sends new alerts to the phone/chat channels that are turned on (at most ten per check).
    private func deliver(_ events: [AlertEvent], app: AppState) {
        guard channels.anyEnabled, !SnapshotMode.isActive else { return }
        let secrets = app.secrets, channels = self.channels
        let messages = events.prefix(10).map { AlertMessage(title: $0.title, body: $0.body) }
        Task {
            for m in messages { await channels.sendToAll(m, secrets: secrets) }
        }
    }

    private func notify(_ events: [AlertEvent]) {
        guard Self.canNotify, notificationsEnabled else { return }
        let center = UNUserNotificationCenter.current()
        for e in events.prefix(5) {
            let content = UNMutableNotificationContent()
            content.title = e.title
            content.body = e.body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: e.id.uuidString, content: content, trigger: nil))
        }
    }

    func markAllRead() {
        for i in events.indices { events[i].read = true }
        save()
    }

    // MARK: Automatic thesis check-ins

    /// Reviews up to three overdue hypotheses per pass and raises an alert when one turns "at risk" or "invalidated".
    func maybeAutoCheckIns(_ app: AppState, limit: Int = 3) async {
        guard autoCheckIns, app.hasAnthropicKey, !checkInRunning else { return }
        let due = CheckInEngine.due(app.hypotheses, everyDays: max(7, checkInEveryDays)).prefix(limit)
        guard !due.isEmpty else { return }
        checkInRunning = true
        defer { checkInRunning = false }
        let client = AnthropicClient(apiKey: app.secrets.get(.anthropic) ?? "", model: app.claudeModel, effort: "medium")
        for h in due {
            let guidance = await GuidanceTrack.promptText(for: h.input.ticker, store: store)
            guard let checkIn = try? await CheckInEngine.review(h, client: client, market: app.market, filings: app.filings,
                                                                note: "Automatic review (every \(checkInEveryDays) days)",
                                                                guidance: guidance) else { continue }
            guard let i = app.hypotheses.firstIndex(where: { $0.id == h.id }) else { continue }
            let previous = app.hypotheses[i].checkIns.last { $0.review != nil }?.review?.status
            app.hypotheses[i].checkIns.append(checkIn)
            app.saveHypotheses()
            guard let status = checkIn.review?.status else { continue }
            let worsened = (status == "at risk" || status == "invalidated") && status != previous
            if worsened || (previous != nil && previous != status) {
                let event = AlertEvent(ruleID: nil, ticker: h.input.ticker,
                                       title: "\(h.input.ticker) thesis: \(status)" + (previous.map { " (was \($0))" } ?? ""),
                                       body: checkIn.review?.summary ?? h.title)
                events.insert(event, at: 0)
                notify([event])
                deliver([event], app: app)
            }
        }
        save()
    }

    // MARK: Daily brief

    private func maybeAutoBrief(_ app: AppState) async {
        guard autoBrief, app.hasAnthropicKey, !app.watchlist.isEmpty else { return }
        let cal = Calendar.current
        let now = Date()
        guard cal.component(.hour, from: now) >= briefHour else { return }
        if let last = briefs.first, cal.isDate(last.date, inSameDayAs: now) { return }
        await generateBrief(app)
    }

    func generateBrief(_ app: AppState) async {
        guard !briefRunning else { return }
        briefRunning = true
        briefError = nil
        defer { briefRunning = false }
        let market = app.market, filings = app.filings, macro = app.macro
        let since = briefs.first?.date ?? Date().addingTimeInterval(-86_400)
        var companies: [DailyBriefBuilder.CompanyDay] = []
        for t in app.watchlist.prefix(30) {
            async let quote = Self.attempt { try await market.quote(t) }
            async let news = Self.attempt { try await market.news(t, days: 2) }
            async let fl = Self.attempt { try await filings.filings(t, limit: 20) }
            async let ins = Self.attempt { try await market.insiderTransactions(t) }
            let name = app.universe.first { $0.ticker == t }?.name ?? t
            let recentFilings = (await fl ?? []).filter { $0.filedAt >= since.addingTimeInterval(-86_400) }
            let cutoff = DateFormats.ymd.string(from: Date().addingTimeInterval(-7 * 86_400))
            let buys = (await ins ?? []).filter { $0.code == "P" && $0.transactionDate >= cutoff }
            let headlines = (await news ?? []).prefix(6).map { "\($0.headline)" + ($0.source.map { " (\($0))" } ?? "") }
            companies.append(.init(ticker: t, name: name, quote: await quote, headlines: Array(headlines), filings: recentFilings, insiderBuys: buys))
        }
        var macroLines: [String] = []
        for series in [MacroSeries.treasury10Y, .treasury2Y, .fedFunds, .vix, .wtiOil, .highYieldSpread] {
            if let o = try? await macro.latest(series) { macroLines.append("\(series.rawValue): \(String(format: "%.2f", o.value)) (\(o.date))") }
        }
        let recentAlerts = events.filter { $0.date >= since }
        let prompt = DailyBriefBuilder.prompt(date: Date(), companies: companies, macro: macroLines, alerts: recentAlerts)
        let client = AnthropicClient(apiKey: app.secrets.get(.anthropic) ?? "", model: app.claudeModel, effort: "medium")
        do {
            var finalResponse: AnthropicClient.ClaudeResponse?
            for try await event in client.stream(system: DailyBriefBuilder.systemPrompt, messages: [.init(role: "user", content: prompt)],
                                                 maxTokens: 8_000) {
                if case .done(let r) = event { finalResponse = r }
            }
            guard let r = finalResponse else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
            let brief = DailyBrief(markdown: r.text, model: r.model)
            briefs.insert(brief, at: 0)
            save()
            if channels.includeBrief, channels.anyEnabled {
                let secrets = app.secrets, channels = self.channels
                Task { await channels.sendToAll(AlertMessage(title: "Daily brief", body: MarkdownPreview.plain(r.text, limit: 3_500)), secrets: secrets) }
            }
            if Self.canNotify, notificationsEnabled {
                let content = UNMutableNotificationContent()
                content.title = "Your daily brief is ready"
                content.body = String(r.text.replacingOccurrences(of: "#", with: "").prefix(140))
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: brief.id.uuidString, content: content, trigger: nil))
            }
        } catch {
            briefError = error.localizedDescription
        }
    }

    /// Today's parameter values for one ticker: fresh Finnhub metrics over the synced universe values
    /// (which add EDGAR-derived ones such as Altman Z and Piotroski F).
    nonisolated static func currentMetrics(_ ticker: String, market: any MarketDataProvider, price: Double?,
                                           synced: [String: Double]?) async -> [String: Double] {
        var values = synced ?? [:]
        if let raw = try? await market.rawMetrics(ticker) {
            values.merge(ParameterRegistry.normalize(finnhubMetrics: raw, price: price)) { _, fresh in fresh }
        }
        return values
    }

    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

/// Which phone/chat channels are on, plus their non-secret settings (secrets live in the Keychain).
@MainActor
@Observable
final class PhoneChannels {
    private var enabled: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "alertChannels") ?? []) {
        didSet { UserDefaults.standard.set(Array(enabled).sorted(), forKey: "alertChannels") }
    }
    var includeBrief: Bool = UserDefaults.standard.object(forKey: "alertChannelsBrief") as? Bool ?? true {
        didSet { UserDefaults.standard.set(includeBrief, forKey: "alertChannelsBrief") }
    }
    var ntfyServer: String = UserDefaults.standard.string(forKey: "ntfyServer") ?? "https://ntfy.sh" {
        didSet { UserDefaults.standard.set(ntfyServer, forKey: "ntfyServer") }
    }
    var telegramChatID: String = UserDefaults.standard.string(forKey: "telegramChatID") ?? "" {
        didSet { UserDefaults.standard.set(telegramChatID, forKey: "telegramChatID") }
    }

    var anyEnabled: Bool { !enabled.isEmpty }
    func isEnabled(_ c: AlertChannel) -> Bool { enabled.contains(c.rawValue) }
    func setEnabled(_ c: AlertChannel, _ on: Bool) { if on { enabled.insert(c.rawValue) } else { enabled.remove(c.rawValue) } }

    func send(_ m: AlertMessage, via c: AlertChannel, secrets: any SecretsStore) async throws {
        try await AlertDelivery().send(m, channel: c, secret: secrets.get(c.secretKey) ?? "", chatID: telegramChatID,
                                       server: ntfyServer.isEmpty ? "https://ntfy.sh" : ntfyServer)
    }

    /// Sends to every enabled channel; a failing channel doesn't stop the others.
    func sendToAll(_ m: AlertMessage, secrets: any SecretsStore) async {
        for c in AlertChannel.allCases where isEnabled(c) {
            try? await send(m, via: c, secrets: secrets)
        }
    }
}

import AppKit
import AutoAnalystCore
import SwiftUI

// MARK: - Thesis journal

@MainActor
struct JournalView: View {
    @Environment(AppState.self) private var state
    @State private var prices: [String: Double] = [:]
    @State private var selectedID: UUID?
    @State private var showScorecard = false

    var body: some View {
        Group {
            if state.hypotheses.isEmpty {
                ContentUnavailableView("No saved hypotheses", systemImage: "book.closed",
                                       description: Text("Every projection you generate is saved here with a snapshot of the data it used, so you can check later how it played out."))
            } else {
                HSplitView {
                    List(selection: $selectedID) {
                        ForEach(state.hypotheses) { h in
                            JournalRow(hypothesis: h, currentPrice: prices[h.input.ticker])
                                .tag(h.id)
                                .contextMenu {
                                    Button("Open in Hypothesis Creator") { open(h) }
                                    Button("Open company") { state.openCompany(h.input.ticker) }
                                    Button("Delete", role: .destructive) {
                                        state.hypotheses.removeAll { $0.id == h.id }
                                        state.saveHypotheses()
                                    }
                                }
                        }
                    }
                    .frame(minWidth: 360, idealWidth: 440, maxHeight: .infinity)

                    Group {
                        if let id = selectedID, let h = state.hypotheses.first(where: { $0.id == id }) {
                            JournalDetailView(hypothesisID: id, currentPrice: prices[h.input.ticker])
                        } else {
                            ContentUnavailableView("Select a hypothesis", systemImage: "text.book.closed",
                                                   description: Text("See how it is tracking, record check-ins and export a report."))
                        }
                    }
                    .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("Thesis Journal")
        .toolbar {
            ToolbarItem {
                Button { showScorecard = true } label: { Label("Scorecard", systemImage: "target") }
                    .disabled(state.hypotheses.isEmpty)
                    .help("How well your finished hypotheses were called")
            }
        }
        .sheet(isPresented: $showScorecard) { ScorecardView() }
        .task(id: state.hypotheses.count) {
            for t in Set(state.hypotheses.map(\.input.ticker)) where prices[t] == nil {
                prices[t] = (try? await state.market.quote(t))?.price
            }
        }
    }

    private func open(_ h: SavedHypothesis) {
        state.openSavedHypothesis(h)
    }
}

@MainActor
struct JournalRow: View {
    let hypothesis: SavedHypothesis
    let currentPrice: Double?

    var body: some View {
        let h = hypothesis
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(h.title).font(.headline).lineLimit(1)
                Text("\(Fmt.date(h.createdAt)) · \(h.input.horizon.rawValue) horizon · \(h.input.tags.map(\.name).joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let s = h.projection?.summary {
                    Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 2) {
                GridRow { Text("Then").foregroundStyle(.secondary); Text(Fmt.price(h.context.price)) }
                GridRow { Text("Expected").foregroundStyle(.secondary); Text(Fmt.price(h.projection?.expectedPrice)) }
                GridRow {
                    Text("Now").foregroundStyle(.secondary)
                    Text(Fmt.price(currentPrice))
                        .foregroundStyle(Color.change(currentPrice.map { $0 - h.context.price }))
                }
            }
            .font(.callout.monospacedDigit())
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Settings

@MainActor
struct SettingsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        TabView {
            DataSourcesSettings()
                .tabItem { Label("Data sources", systemImage: "externaldrive.connected.to.line.below") }
            ClaudeSettings()
                .tabItem { Label("Claude", systemImage: "wand.and.stars") }
            PhoneAlertsSettings()
                .tabItem { Label("Phone alerts", systemImage: "iphone.radiowaves.left.and.right") }
        }
        .frame(width: 600, height: 520)
    }
}

@MainActor
struct DataSourcesSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                SecretField(key: .finnhub)
                SecretField(key: .fred)
                SecretField(key: .tiingo)
            } header: {
                Text("API keys (stored in your macOS Keychain)")
            } footer: {
                Text("Finnhub powers search, profiles, metrics, news and analyst data. FRED supplies today's macro values. Tiingo is optional and gives the most reliable free price history.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                TextField("Your e-mail", text: $state.secContact, prompt: Text("you@example.com"))
            } header: {
                Text("SEC EDGAR contact")
            } footer: {
                Text("The SEC asks every automated client to identify itself with a contact e-mail. It's sent only to sec.gov, in the User-Agent header.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Screening universe") {
                Stepper("Sync the largest \(state.universeSize) companies", value: $state.universeSize, in: 100...3000, step: 100)
                DisclosureGroup("International exchanges (\(state.globalExchanges.count) selected)") {
                    ForEach(GlobalExchanges.all) { ex in
                        Toggle("\(ex.name) (.\(ex.code))", isOn: Binding(
                            get: { state.globalExchanges.contains(ex.code) },
                            set: { on in
                                if on { state.globalExchanges.append(ex.code) } else { state.globalExchanges.removeAll { $0 == ex.code } }
                            }))
                    }
                    Stepper("Up to \(state.perExchangeLimit) companies per exchange", value: $state.perExchangeLimit, in: 25...500, step: 25)
                    Text("Finnhub's free tier may not cover fundamentals for every international listing; those are skipped and counted as failures. Listings aren't ranked by size, so add specific companies from their page with 'Add to screening universe'.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(String(format: "About %.0f minutes on Finnhub's free tier for a first sync; later syncs are faster.",
                            Double(state.universeSize) / 28))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Use demo data even when keys are set", isOn: $state.forceDemo)
                Toggle("Search all exchanges (not just US)", isOn: $state.globalSearch)
                Text("International tickers use Finnhub suffixes, e.g. SAP.DE, VOD.L, 7203.T, CDR.WA. Prices come from Stooq where available; SEC filings exist only for companies that file with the SEC (incl. 20-F/40-F filers, whose IFRS numbers are shown in their own currency).")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Run setup assistant again…") { state.showOnboarding = true }
            }
            DataFolderSection()
            ResponseCacheSection()
            UpdatesSection()
        }
        .formStyle(.grouped)
    }
}

@MainActor
struct ClaudeSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                SecretField(key: .anthropic)
            } footer: {
                Text("Used only for the Hypothesis Creator. Requests go directly from this Mac to api.anthropic.com.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Model") {
                Picker("Model", selection: $state.claudeModel) {
                    Text("Claude Opus 5.5 (default)").tag("claude-opus-5-5")
                    Text("Claude Sonnet 5.5 (faster, cheaper)").tag("claude-sonnet-5-5")
                    Text("Claude Fable 5.2 (most capable)").tag("claude-fable-5-2")
                }
                Picker("Effort", selection: $state.claudeEffort) {
                    Text("Medium").tag("medium")
                    Text("High (default)").tag("high")
                    Text("Extra high").tag("xhigh")
                    Text("Max").tag("max")
                }
                Text("Higher effort thinks longer and costs more tokens. High is a good balance for projections.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
struct SecretField: View {
    @Environment(AppState.self) private var state
    let key: SecretKey
    @State private var value = ""
    @State private var saved = false
    @State private var check: KeyCheck?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SecureField(key.label, text: $value)
                Button(saved ? "Saved" : "Save") {
                    state.secrets.set(key, value.trimmingCharacters(in: .whitespacesAndNewlines))
                    state.rebuildProviders()
                    state.reloadUniverse()
                    saved = true
                }
                .disabled(value.isEmpty && state.secrets.get(key) == nil)
            }
            HStack {
                Button(checking ? "Testing…" : "Test") {
                    let v = value.trimmingCharacters(in: .whitespacesAndNewlines), k = key
                    checking = true
                    Task {
                        check = await SecretField.validate(k, v)
                        checking = false
                    }
                }
                .buttonStyle(.link).font(.caption)
                .disabled(value.isEmpty || checking)
                if let check {
                    Label(check.message, systemImage: check.isOK ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.caption).foregroundStyle(check.isOK ? Color.green : Color.red).lineLimit(1)
                }
                Spacer()
                Link("Get a key", destination: key.signupURL).font(.caption)
                if state.secrets.get(key) != nil {
                    Text("· key stored").font(.caption).foregroundStyle(.secondary)
                    Button("Remove") {
                        state.secrets.set(key, nil); value = ""; saved = false
                        state.rebuildProviders()
                        state.reloadUniverse()
                    }
                    .buttonStyle(.link).font(.caption)
                }
            }
        }
        .onAppear { value = state.secrets.get(key) ?? "" }
        .onChange(of: value) { saved = false; check = nil }
    }

    nonisolated static func validate(_ key: SecretKey, _ value: String) async -> KeyCheck {
        switch key {
        case .finnhub: return await KeyValidator.finnhub(value)
        case .fred: return await KeyValidator.fred(value)
        case .tiingo: return await KeyValidator.tiingo(value)
        case .anthropic: return await KeyValidator.anthropic(value)
        case .ntfyTopic, .telegramToken, .discordWebhook, .slackWebhook: return .ok("Saved. Use Send test to check it.")
        }
    }
}


/// Lets the user keep journal, profiles, notes and portfolio in another folder (e.g. iCloud Drive) to sync between Macs.
@MainActor
struct DataFolderSection: View {
    @State private var message: String?
    @State private var folder = JSONStore.configuredDirectory

    var body: some View {
        Section {
            LabeledContent("Folder") { Text(folder.path).font(.caption).lineLimit(2).truncationMode(.middle) }
            HStack {
                Button("Choose folder…") { choose() }
                if UserDefaults.standard.string(forKey: JSONStore.customFolderKey) != nil {
                    Button("Use default") {
                        UserDefaults.standard.removeObject(forKey: JSONStore.customFolderKey)
                        folder = JSONStore.defaultDirectory
                        message = "Restart AutoAnalyst to switch back to the default folder."
                    }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text("Data folder")
        } footer: {
            Text("Thesis profiles, journal, notes, watchlist, alerts and the paper portfolio are plain JSON files. Put them in iCloud Drive to share between your Macs (use one Mac at a time). API keys stay in the Keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use this folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let current = JSONStore.configuredDirectory
        do {
            let copied = try JSONStore.copyData(from: current, to: url)
            UserDefaults.standard.set(url.path, forKey: JSONStore.customFolderKey)
            folder = url
            message = "Copied \(copied) files. Restart AutoAnalyst to start using the new folder."
        } catch {
            message = "Couldn't copy your data: \(error.localizedDescription)"
        }
    }
}

/// Size of the provider-response cache, with an on/off switch and a button to clear it.
@MainActor
struct ResponseCacheSection: View {
    @Environment(AppState.self) private var state
    @State private var bytes: Int?

    var body: some View {
        @Bindable var state = state
        Section {
            Toggle("Keep downloaded data on this Mac", isOn: $state.useResponseCache)
            LabeledContent("Size") {
                Text(bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "…")
            }
            Button("Clear cache") {
                Task {
                    await state.responseCache.clear()
                    await refresh()
                }
            }
        } header: {
            Text("Offline cache")
        } footer: {
            Text("Quotes are kept for a minute, news for 30 minutes, fundamentals for hours and SEC filings for weeks. Cached pages open faster, use fewer of Finnhub's free calls, and still work without a connection (with the last saved data). Stored in ~/Library/Caches/AutoAnalyst, up to 300 MB.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { await refresh() }
    }

    private func refresh() async {
        bytes = await state.responseCache.totalBytes()
    }
}

@MainActor
struct UpdatesSection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let u = state.updater
        Section {
            if u.isSupported {
                LabeledContent("Version") {
                    Text("\(u.currentVersion?.description ?? "?") · \(u.channel == .nightly ? "nightly builds" : "stable releases")")
                }
                Toggle("Check for updates automatically", isOn: Binding(get: { u.autoCheck }, set: { u.autoCheck = $0 }))
                HStack {
                    Button("Check Now") { Task { await u.check(manual: true) } }
                        .disabled(u.phase != .idle)
                    if u.phase == .checking { ProgressView().controlSize(.small) }
                    if let m = u.message { Text(m).font(.caption).foregroundStyle(.secondary) }
                    if let e = u.error { Text(e).font(.caption).foregroundStyle(.red) }
                }
                if let d = u.lastChecked {
                    Text("Last checked \(d.formatted(date: .abbreviated, time: .shortened)).").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("This copy was built locally, so it doesn't update itself. Install with the command in the README to get automatic updates.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Updates come from GitHub Releases. Each download is checked against its published SHA-256 and its signature before it replaces the app.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Where alerts (and optionally the daily brief) are sent besides this Mac.
@MainActor
struct PhoneAlertsSettings: View {
    @Environment(AppState.self) private var state
    @State private var secrets: [AlertChannel: String] = [:]
    @State private var results: [AlertChannel: String] = [:]
    @State private var testing: AlertChannel?

    var body: some View {
        let channels = state.monitor.channels
        Form {
            Section {
                Text("Every alert is also sent to the channels turned on here, so you see them away from the Mac. Checks still run only while AutoAnalyst is open (the menu-bar icon is enough).")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Also send the daily brief", isOn: Binding(get: { channels.includeBrief }, set: { channels.includeBrief = $0 }))
            }
            ForEach(AlertChannel.allCases) { c in
                Section {
                    Toggle("Send alerts with \(c.rawValue)", isOn: Binding(get: { channels.isEnabled(c) }, set: { channels.setEnabled(c, $0) }))
                    if c == .ntfy {
                        TextField("Server", text: Binding(get: { channels.ntfyServer }, set: { channels.ntfyServer = $0 }))
                    }
                    SecureField(c.secretKey.label, text: Binding(get: { secrets[c] ?? "" }, set: { secrets[c] = $0 }))
                        .onSubmit { save(c) }
                    if c == .telegram {
                        TextField("Chat ID", text: Binding(get: { channels.telegramChatID }, set: { channels.telegramChatID = $0 }))
                    }
                    HStack {
                        Button("Save") { save(c) }
                        Button("Send test") { test(c) }.disabled(testing != nil || (secrets[c] ?? "").isEmpty)
                        if testing == c { ProgressView().controlSize(.small) }
                        if let r = results[c] { Text(r).font(.caption).foregroundStyle(r.hasPrefix("Sent") ? Color.green : Color.orange) }
                    }
                } header: {
                    Text(c.rawValue)
                } footer: {
                    Text(c.setupHelp).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            for c in AlertChannel.allCases { secrets[c] = state.secrets.get(c.secretKey) ?? "" }
        }
    }

    private func save(_ c: AlertChannel) {
        let v = (secrets[c] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        state.secrets.set(c.secretKey, v.isEmpty ? nil : v)
        results[c] = "Saved."
    }

    private func test(_ c: AlertChannel) {
        save(c)
        testing = c
        let message = AlertMessage(title: "AutoAnalyst test", body: "Alerts will arrive here. You can turn this off in Settings → Phone alerts.")
        let monitor = state.monitor, secrets = state.secrets
        Task {
            defer { testing = nil }
            do {
                try await monitor.channels.send(message, via: c, secrets: secrets)
                results[c] = "Sent. Check your phone."
            } catch {
                results[c] = error.localizedDescription
            }
        }
    }
}

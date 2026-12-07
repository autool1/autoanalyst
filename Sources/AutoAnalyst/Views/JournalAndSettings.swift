import AutoAnalystCore
import SwiftUI

// MARK: - Thesis journal

@MainActor
struct JournalView: View {
    @Environment(AppState.self) private var state
    @State private var prices: [String: Double] = [:]
    @State private var selectedID: UUID?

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
                    .frame(minWidth: 360, idealWidth: 440)

                    Group {
                        if let id = selectedID, state.hypotheses.contains(where: { $0.id == id }) {
                            JournalDetailView(hypothesisID: id, currentPrice: prices[state.hypotheses.first { $0.id == id }!.input.ticker])
                        } else {
                            ContentUnavailableView("Select a hypothesis", systemImage: "text.book.closed",
                                                   description: Text("See how it is tracking, record check-ins and export a report."))
                        }
                    }
                    .frame(minWidth: 480, maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Thesis Journal")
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
        }
        .frame(width: 560, height: 470)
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
                Text(String(format: "About %.0f minutes on Finnhub's free tier for a first sync; later syncs are faster.",
                            Double(state.universeSize) / 28))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Use demo data even when keys are set", isOn: $state.forceDemo)
            }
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
        .onChange(of: value) { saved = false }
    }
}

import AutoAnalystCore
import SwiftUI

/// First-run setup: what the app is, which free keys to get, a live test for each, and the first sync.
@MainActor
struct OnboardingView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var finnhub = ""
    @State private var fred = ""
    @State private var tiingo = ""
    @State private var anthropic = ""
    @State private var email = ""
    @State private var checks: [String: KeyCheck] = [:]
    @State private var checking: Set<String> = []

    private let steps = ["Welcome", "Market data", "SEC & macro", "Claude", "Ready"]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                ForEach(steps.indices, id: \.self) { i in
                    Capsule().fill(i <= step ? Color.accentColor : Color.secondary.opacity(0.25)).frame(height: 4)
                }
            }
            Text(steps[step]).font(.title2.weight(.semibold))
            Group {
                switch step {
                case 0: welcome
                case 1: marketData
                case 2: secAndMacro
                case 3: claude
                default: ready
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            HStack {
                Button("Skip setup") { finish() }.buttonStyle(.link)
                Spacer()
                if step > 0 { Button("Back") { step -= 1 } }
                Button(step == steps.count - 1 ? "Start researching" : "Continue") {
                    saveCurrentStep()
                    if step == steps.count - 1 { finish() } else { step += 1 }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 620, height: 520)
        .onAppear {
            finnhub = state.secrets.get(.finnhub) ?? ""
            fred = state.secrets.get(.fred) ?? ""
            tiingo = state.secrets.get(.tiingo) ?? ""
            anthropic = state.secrets.get(.anthropic) ?? ""
            email = state.secContact
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("AutoAnalyst helps you research listed companies: screen by your own thesis, read filings with explanations, value businesses, test macro hypotheses with Claude and keep a journal of how your ideas play out.")
            Text("Everything works right away with fictional demo data. To use real companies you need a few free keys — this takes about five minutes.")
                .foregroundStyle(.secondary)
            Label("Research and education only. No trading, no brokerage connection, no advice.", systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var marketData: some View {
        VStack(alignment: .leading, spacing: 14) {
            keyRow(id: "finnhub", title: "Finnhub (required for real data)", help: "Search, quotes, metrics, news, insiders. Free: 60 calls/minute.",
                   url: SecretKey.finnhub.signupURL, text: $finnhub) { await KeyValidator.finnhub($0) }
            keyRow(id: "tiingo", title: "Tiingo (optional)", help: "The most reliable free daily price history.",
                   url: SecretKey.tiingo.signupURL, text: $tiingo) { await KeyValidator.tiingo($0) }
        }
    }

    private var secAndMacro: some View {
        VStack(alignment: .leading, spacing: 14) {
            keyRow(id: "sec", title: "Your e-mail for SEC EDGAR", help: "The SEC asks automated tools to include a contact. Sent only to sec.gov.",
                   url: nil, text: $email, secure: false) { await KeyValidator.sec($0) }
            keyRow(id: "fred", title: "FRED (recommended)", help: "Live macro data from the St. Louis Fed: rates, inflation, jobs, credit spreads.",
                   url: SecretKey.fred.signupURL, text: $fred) { await KeyValidator.fred($0) }
        }
    }

    private var claude: some View {
        VStack(alignment: .leading, spacing: 14) {
            keyRow(id: "anthropic", title: "Anthropic API key", help: "Powers the Hypothesis Creator, filing explanations, Ask AutoAnalyst, debates and briefs. Billed per use by Anthropic.",
                   url: SecretKey.anthropic.signupURL, text: $anthropic) { await KeyValidator.anthropic($0) }
            Text("You can change the model and effort later in Settings → Claude.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 10) {
            let live = !finnhub.isEmpty
            Text(live ? "Next, build your screening universe: AutoAnalyst downloads metrics for the largest US companies (about 20 minutes for 500 on the free tier; it keeps going in the background)."
                      : "You're set up with demo data. Add a Finnhub key in Settings whenever you want real companies.")
            if live {
                Toggle("Start syncing the top \(state.universeSize) companies now", isOn: $startSync)
            }
            Text("Tips: ⌘K opens the command palette from anywhere; ⌘J asks AutoAnalyst a question.").font(.callout).foregroundStyle(.secondary)
        }
    }

    @State private var startSync = true

    private func keyRow(id: String, title: String, help: String, url: URL?, text: Binding<String>, secure: Bool = true,
                        test: @escaping @Sendable (String) async -> KeyCheck) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(help).font(.caption).foregroundStyle(.secondary)
            HStack {
                if secure { SecureField("Paste key", text: text).textFieldStyle(.roundedBorder) }
                else { TextField("you@example.com", text: text).textFieldStyle(.roundedBorder) }
                Button(checking.contains(id) ? "Testing…" : "Test") {
                    let value = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    checking.insert(id)
                    Task {
                        checks[id] = await test(value)
                        checking.remove(id)
                    }
                }
                .disabled(text.wrappedValue.isEmpty || checking.contains(id))
                if let url { Link("Get one", destination: url).font(.caption) }
            }
            if let c = checks[id] {
                Label(c.message, systemImage: c.isOK ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.caption).foregroundStyle(c.isOK ? Color.green : Color.red)
            }
        }
    }

    private func saveCurrentStep() {
        func store(_ key: SecretKey, _ v: String) {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            state.secrets.set(key, t.isEmpty ? nil : t)
        }
        switch step {
        case 1: store(.finnhub, finnhub); store(.tiingo, tiingo)
        case 2: state.secContact = email.trimmingCharacters(in: .whitespaces); store(.fred, fred)
        case 3: store(.anthropic, anthropic)
        default: return
        }
        state.rebuildProviders()
        state.reloadUniverse()
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: "onboarded")
        if step == steps.count - 1, startSync, !finnhub.isEmpty {
            state.selection = .screener
            state.startUniverseSync()
        }
        dismiss()
        state.showOnboarding = false
    }
}

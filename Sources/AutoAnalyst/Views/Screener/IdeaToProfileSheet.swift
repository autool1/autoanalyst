import AutoAnalystCore
import SwiftUI

/// "Describe your idea" → Claude proposes screener criteria → the user reviews and creates the profile.
@MainActor
struct IdeaToProfileSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let onCreate: (ThesisProfile) -> Void

    @State private var idea = ""
    @State private var running = false
    @State private var thinking = ""
    @State private var error: String?
    @State private var draft: ProfileDraft?
    @State private var profile: ThesisProfile?
    @State private var task: Task<Void, Never>?

    private let examples = [
        "Profitable small caps with little debt, growing revenue over 15% a year, and still cheap on earnings.",
        "Boring dividend payers: stable margins, payout under 70%, low volatility, at least 3% yield.",
        "Companies cheap for their industry with improving fundamentals (high Piotroski score) and buybacks.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Describe your idea").font(.title2.weight(.semibold))
            Text("Claude maps it onto the screener's parameters. You can adjust everything afterwards. Analyst ratings are never used as criteria.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $idea)
                .font(.body)
                .frame(minHeight: 90)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                Menu("Examples") {
                    ForEach(examples, id: \.self) { e in Button(e) { idea = e } }
                }
                .fixedSize()
                Spacer()
                if running {
                    ProgressView().controlSize(.small)
                    Button("Stop") { task?.cancel(); running = false }
                }
                Button("Draft sliders") { run() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || running || !state.hasAnthropicKey)
            }
            if !state.hasAnthropicKey {
                Label("Add an Anthropic API key in Settings first.", systemImage: "key").foregroundStyle(.secondary)
            }
            if running, !thinking.isEmpty {
                Text(thinking.suffix(300)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }

            if let draft, let profile {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(draft.name).font(.headline)
                        Text(draft.summary).font(.callout)
                        ForEach(profile.criteria) { c in
                            let why = draft.criteria.first { $0.parameter == c.parameter.rawValue }?.why ?? ""
                            HStack(alignment: .firstTextBaseline) {
                                Text(c.parameter.definition.name).frame(width: 190, alignment: .leading)
                                Text(c.rangeDescription).monospacedDigit().frame(width: 170, alignment: .leading)
                                Text("w\(c.weight)\(c.mustHave ? " · must" : "")").font(.caption).frame(width: 70, alignment: .leading)
                                Text(why).font(.caption).foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                        if !profile.filters.sectors.isEmpty {
                            Text("Sectors: " + profile.filters.sectors.sorted().joined(separator: ", ")).font(.callout)
                        }
                        if !profile.filters.countries.isEmpty {
                            Text("Countries: " + profile.filters.countries.sorted().joined(separator: ", ")).font(.callout)
                        }
                        if !draft.notScreenable.isEmpty {
                            Text("Can't be screened with the available data:").font(.caption.weight(.semibold)).padding(.top, 4)
                            ForEach(draft.notScreenable, id: \.self) { Text("• " + $0).font(.caption) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 160)
            }

            HStack {
                Spacer()
                Button("Cancel") { task?.cancel(); dismiss() }
                Button("Create profile") {
                    if let profile { onCreate(profile) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(profile == nil)
            }
        }
        .padding(20)
        .frame(width: 720)
        .frame(minHeight: 360)
    }

    @MainActor private func run() {
        let sectors = Array(Set(state.universe.compactMap(\.sector))).sorted()
        let countries = Array(Set(state.universe.compactMap(\.country))).sorted()
        let stream = state.researchAssistant().draftProfile(idea: idea, sectors: sectors, countries: countries)
        running = true
        error = nil
        thinking = ""
        task = Task {
            do {
                var finalResponse: AnthropicClient.ClaudeResponse?
                for try await event in stream {
                    switch event {
                    case .thinking(let t): thinking += t
                    case .text: break
                    case .done(let r): finalResponse = r
                    }
                }
                guard let r = finalResponse else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
                if r.stopReason == "refusal" { throw AnthropicClient.ClaudeError.refused(nil) }
                if r.stopReason == "max_tokens" { throw AnthropicClient.ClaudeError.truncated }
                let d = try ResearchAssistant.decode(ProfileDraft.self, from: r.text)
                draft = d
                profile = ProfileBuilder.profile(from: d, knownSectors: Set(sectors), knownCountries: Set(countries))
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self.error = error.localizedDescription
            }
            running = false
        }
    }
}

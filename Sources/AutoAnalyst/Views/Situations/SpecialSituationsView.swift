import AutoAnalystCore
import SwiftUI

/// Spin-offs, tender offers, buyback tenders, going-private deals, merger votes and new activist stakes
/// from SEC filings, with Claude summaries on request.
@MainActor
struct SpecialSituationsView: View {
    @Environment(AppState.self) private var state
    @State private var items: [SpecialSituation] = []
    @State private var loading = false
    @State private var error: String?
    @State private var days = 30
    @State private var kind: SpecialSituation.Kind?
    @State private var listedOnly = true
    @State private var mineOnly = false
    @State private var summaries: [String: SituationSummary] = [:]
    @State private var summarizing: String?
    @State private var summaryError: String?

    private var shown: [SpecialSituation] {
        let universe = Set(state.universe.map(\.ticker)), watch = Set(state.watchlist)
        return items.filter { s in
            (kind == nil || s.kind == kind)
                && (!listedOnly || s.ticker != nil)
                && (!mineOnly || s.ticker.map { watch.contains($0) || universe.contains($0) } == true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Picker("Kind", selection: $kind) {
                    Text("All kinds").tag(SpecialSituation.Kind?.none)
                    ForEach(SpecialSituation.Kind.allCases) { Text($0.rawValue).tag(Optional($0)) }
                }
                .frame(maxWidth: 220)
                Picker("Period", selection: $days) {
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                }
                .pickerStyle(.segmented).fixedSize()
                Toggle("Listed companies only", isOn: $listedOnly)
                Toggle("My watchlist & universe", isOn: $mineOnly)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Text("\(shown.count) shown").font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
            Divider()
            if let error {
                ContentUnavailableView("Couldn't load filings", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if shown.isEmpty && !loading {
                ContentUnavailableView("Nothing in this period", systemImage: "arrow.triangle.branch",
                                       description: Text("No matching filings. Widen the period or turn off a filter."))
            } else {
                List(shown) { s in row(s) }
                    .listStyle(.inset)
            }
        }
        .navigationTitle("Special Situations")
        .task(id: days) { await load() }
        .task { summaries = await JSONStore().load([String: SituationSummary].self, from: StoreFiles.situationSummaries) ?? [:] }
    }

    private func row(_ s: SpecialSituation) -> some View {
        let watch = s.ticker.map(state.watchlist.contains) ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(s.kind.rawValue.uppercased()).font(.caption2.weight(.bold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(color(s.kind).opacity(0.18), in: Capsule()).foregroundStyle(color(s.kind))
                if let t = s.ticker {
                    Button(t) { state.openCompany(t) }.buttonStyle(.link).font(.callout.monospaced().weight(.semibold))
                }
                Text(s.company).font(.callout.weight(.medium)).lineLimit(1)
                if watch { Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow).help("On your watchlist") }
                Spacer()
                Text(Fmt.date(s.lastFiled)).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Text(s.otherParties.isEmpty ? s.kind.explanation : "With " + s.otherParties.prefix(3).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text("\(s.latestForm) · \(s.filingCount) filing\(s.filingCount == 1 ? "" : "s") since \(Fmt.date(s.firstFiled))")
                    .font(.caption).foregroundStyle(.secondary)
                if let url = s.documentURL { Link("Filing", destination: url).font(.caption) }
                if summaries[s.latestAccession] == nil {
                    Button(summarizing == s.latestAccession ? "Summarizing…" : "Summarize") { summarize(s) }
                        .controlSize(.small)
                        .disabled(!state.hasAnthropicKey || summarizing != nil || s.documentURL == nil)
                        .help(state.hasAnthropicKey ? "Claude reads the filing and summarises the deal" : "Needs an Anthropic API key")
                }
            }
            if let sum = summaries[s.latestAccession] { summaryView(sum) }
            if summarizing == nil, let e = summaryError, e.hasPrefix(s.latestAccession) {
                Text(e.dropFirst(s.latestAccession.count + 1)).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
        .textSelection(.enabled)
    }

    private func summaryView(_ s: SituationSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(s.whatIsHappening).font(.callout)
            bullets("Terms", s.keyTerms)
            bullets("Timeline", s.timeline)
            bullets("Conditions", s.conditions)
            if !s.whyItMatters.isEmpty { Text(s.whyItMatters).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func bullets(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            Text(title).font(.caption.weight(.semibold))
            ForEach(items, id: \.self) { Text("• " + $0).font(.callout) }
        }
    }

    private func color(_ k: SpecialSituation.Kind) -> Color {
        switch k {
        case .spinOff: return .purple
        case .tenderOffer: return .green
        case .buybackTender: return .teal
        case .goingPrivate: return .orange
        case .mergerVote: return .blue
        case .activistStake: return .red
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do { items = try await state.situations.specialSituations(days: days) } catch { self.error = error.localizedDescription }
    }

    private func summarize(_ s: SpecialSituation) {
        summarizing = s.latestAccession
        summaryError = nil
        let filings = state.filings, analyst = state.filingAnalyst()
        Task {
            defer { summarizing = nil }
            do {
                let doc = try await filings.filingDocument(s.ticker ?? "", filing: s.filing)
                let summary = try await analyst.summarize(s, document: doc)
                summaries[s.latestAccession] = summary
                let store = JSONStore()
                var saved = await store.load([String: SituationSummary].self, from: StoreFiles.situationSummaries) ?? [:]
                saved[s.latestAccession] = summary
                try? await store.save(saved, to: StoreFiles.situationSummaries)
            } catch {
                summaryError = s.latestAccession + " " + error.localizedDescription
            }
        }
    }
}

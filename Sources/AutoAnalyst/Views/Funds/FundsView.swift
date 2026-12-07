import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
@Observable
final class FundsModel {
    var followed: [FollowedFund] = []
    var reports: [Int: Loadable<[FundReport]>] = [:]
    private let store = JSONStore()

    func load() async {
        followed = await store.load([FollowedFund].self, from: StoreFiles.funds) ?? []
    }

    func save() {
        let f = followed, store = self.store
        Task { try? await store.save(f, to: StoreFiles.funds) }
    }

    func follow(_ fund: FollowedFund) {
        guard !followed.contains(where: { $0.cik == fund.cik }) else { return }
        followed.append(fund)
        save()
    }

    func unfollow(_ cik: Int) {
        followed.removeAll { $0.cik == cik }
        reports[cik] = nil
        save()
    }

    func ensureLoaded(_ cik: Int, provider: any FundHoldingsProvider, force: Bool = false) async {
        if !force, let r = reports[cik] {
            switch r {
            case .loaded, .loading: return
            default: break
            }
        }
        reports[cik] = .loading
        do {
            let (name, list) = try await provider.fundReports(cik: cik, count: 2)
            if let i = followed.firstIndex(where: { $0.cik == cik }), followed[i].name != name {
                followed[i].name = name.capitalized
                save()
            }
            reports[cik] = list.isEmpty ? .failed("No 13F holdings reports found for this filer.") : .loaded(list)
        } catch {
            reports[cik] = .failed(error.localizedDescription)
        }
    }

    struct Holder: Identifiable {
        var id: Int { fund.cik }
        let fund: FollowedFund
        let holding: FundHolding
        let weight: Double
        let change: FundChange?
    }

    /// Followed funds whose latest report holds `ticker`.
    func holders(of ticker: String) -> [Holder] {
        followed.compactMap { f in
            guard case .loaded(let list)? = reports[f.cik], let latest = list.first,
                  let h = latest.holdings.first(where: { $0.ticker == ticker && $0.putCall == nil }) else { return nil }
            let change = Funds13F.changes(latest: latest, previous: list.dropFirst().first).first { $0.holding.id == h.id }
            return Holder(fund: f, holding: h, weight: h.value / max(latest.totalValue, 1) * 100, change: change)
        }
    }
}

@MainActor
struct FundsView: View {
    @Environment(AppState.self) private var state
    @State private var selectedCIK: Int?
    @State private var cikText = ""
    @State private var filter: FundChange.Kind?

    private var model: FundsModel { state.fundsModel }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 8) {
                List(selection: $selectedCIK) {
                    ForEach(model.followed) { f in
                        Text(f.name).tag(f.cik)
                            .contextMenu { Button("Unfollow", role: .destructive) { model.unfollow(f.cik) } }
                    }
                }
                HStack {
                    TextField("CIK", text: $cikText).textFieldStyle(.roundedBorder).frame(width: 110)
                        .onSubmit(addByCIK)
                    Button("Follow", action: addByCIK).disabled(Int(cikText.trimmingCharacters(in: .whitespaces)) == nil)
                }
                Menu("Suggestions") {
                    ForEach(FollowedFund.suggestions) { f in
                        Button(f.name) { model.follow(f); selectedCIK = f.cik }
                    }
                }
                Text("Find a manager's CIK on sec.gov (EDGAR company search). Holdings come from quarterly 13F filings, which are filed up to 45 days after quarter-end and only include US-listed long positions.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(minWidth: 240, idealWidth: 280)

            Group {
                if let cik = selectedCIK ?? model.followed.first?.cik {
                    detail(cik)
                } else {
                    ContentUnavailableView("Follow a fund", systemImage: "person.3",
                                           description: Text("Pick a suggestion or enter a CIK to see a manager's holdings and quarterly changes."))
                }
            }
            .frame(minWidth: 560)
        }
        .navigationTitle("Superinvestors")
    }

    private func addByCIK() {
        guard let cik = Int(cikText.trimmingCharacters(in: .whitespaces)) else { return }
        model.follow(FollowedFund(cik: cik, name: "CIK \(cik)"))
        selectedCIK = cik
        cikText = ""
    }

    @ViewBuilder private func detail(_ cik: Int) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch model.reports[cik] ?? .idle {
                case .idle, .loading:
                    ProgressView("Reading 13F filings from EDGAR…").frame(maxWidth: .infinity, minHeight: 120)
                case .failed(let m):
                    Label(m, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    Button("Retry") { Task { await model.ensureLoaded(cik, provider: state.fundsProvider, force: true) } }
                case .loaded(let list):
                    if let latest = list.first { report(latest, previous: list.dropFirst().first) }
                }
            }
            .padding(20)
        }
        .task(id: cik) { await model.ensureLoaded(cik, provider: state.fundsProvider) }
    }

    @ViewBuilder private func report(_ latest: FundReport, previous: FundReport?) -> some View {
        let changes = Funds13F.changes(latest: latest, previous: previous)
        Text(latest.fundName.capitalized).font(.title2.weight(.semibold))
        Text("13F for period \(latest.period ?? "?"), filed \(Fmt.date(latest.filedAt))" + (previous.map { " · compared with \($0.period ?? Fmt.date($0.filedAt))" } ?? ""))
            .foregroundStyle(.secondary)
        HStack(spacing: 12) {
            StatTile(title: "Reported value", value: FilingFormat.compact(latest.totalValue, unit: "USD"))
            StatTile(title: "Positions", value: "\(latest.holdings.count)")
            StatTile(title: "New", value: "\(changes.filter { $0.kind == .new }.count)", tint: .green)
            StatTile(title: "Exited", value: "\(changes.filter { $0.kind == .exited }.count)", tint: .red)
            StatTile(title: "Top 10 weight", value: String(format: "%.0f%%", changes.filter { $0.kind != .exited }.prefix(10).reduce(0) { $0 + $1.weight }))
        }
        SectionCard(title: "Top holdings") {
            Chart(changes.filter { $0.kind != .exited }.prefix(12)) { c in
                BarMark(x: .value("Weight", c.weight), y: .value("Holding", c.holding.ticker ?? String(c.holding.issuer.prefix(18))))
                    .foregroundStyle(Color.accentColor.opacity(0.75))
                    .annotation(position: .trailing) { Text(String(format: "%.1f%%", c.weight)).font(.caption2) }
            }
            .frame(height: 300)
        }
        SectionCard(title: "Changes this quarter") {
            Picker("Show", selection: $filter) {
                Text("All").tag(FundChange.Kind?.none)
                ForEach([FundChange.Kind.new, .added, .trimmed, .exited], id: \.self) { Text($0.rawValue).tag(FundChange.Kind?.some($0)) }
            }
            .pickerStyle(.segmented).frame(maxWidth: 420)
            Table(changes.filter { filter == nil || $0.kind == filter }) {
                TableColumn("Holding") { c in
                    HStack {
                        if let t = c.holding.ticker {
                            Button(t) { state.openCompany(t) }.buttonStyle(.link)
                        }
                        Text(c.holding.issuer.capitalized).lineLimit(1).foregroundStyle(c.holding.ticker == nil ? .primary : .secondary)
                        if let pc = c.holding.putCall { Text(pc).font(.caption2.weight(.bold)).foregroundStyle(.orange) }
                    }
                }
                TableColumn("Change") { c in
                    Text(c.kind.rawValue).foregroundStyle(color(c.kind))
                }
                .width(80)
                TableColumn("Shares Δ") { c in Text(c.shareChangePercent.map { String(format: "%+.0f%%", $0) } ?? "–").monospacedDigit() }.width(70)
                TableColumn("Value") { c in Text(FilingFormat.compact(c.holding.value, unit: "USD")).monospacedDigit() }.width(90)
                TableColumn("Weight") { c in Text(String(format: "%.2f%%", c.weight)).monospacedDigit() }.width(70)
            }
            .frame(minHeight: 320)
        }
        Text("Tickers are matched from issuer names and may occasionally be missing or wrong. Values as reported on Form 13F.")
            .font(.caption2).foregroundStyle(.tertiary)
    }

    private func color(_ k: FundChange.Kind) -> Color {
        switch k {
        case .new, .added: return .green
        case .exited, .trimmed: return .red
        case .unchanged: return .secondary
        }
    }
}

/// "Held by your followed funds" on a company page.
@MainActor
struct HeldByFundsCard: View {
    @Environment(AppState.self) private var state
    let ticker: String

    var body: some View {
        SectionCard(title: "Held by funds you follow", subtitle: "From their latest 13F filings.") {
            let holders = state.fundsModel.holders(of: ticker)
            if state.fundsModel.followed.isEmpty {
                Text("Follow managers in Superinvestors to see whether they own this company.").foregroundStyle(.secondary)
            } else if holders.isEmpty {
                Text("None of your followed funds reported a position.").foregroundStyle(.secondary)
            } else {
                ForEach(holders) { h in
                    HStack {
                        Text(h.fund.name).font(.callout.weight(.medium))
                        Spacer()
                        Text(FilingFormat.compact(h.holding.value, unit: "USD")).monospacedDigit()
                        Text(String(format: "%.2f%% of portfolio", h.weight)).font(.caption).foregroundStyle(.secondary)
                        if let c = h.change, c.kind != .unchanged {
                            Text(c.kind.rawValue + (c.shareChangePercent.map { String(format: " %+.0f%%", $0) } ?? ""))
                                .font(.caption.weight(.semibold)).foregroundStyle(c.kind == .trimmed ? Color.red : Color.green)
                        }
                    }
                }
            }
        }
        .task(id: ticker) {
            for f in state.fundsModel.followed { await state.fundsModel.ensureLoaded(f.cik, provider: state.fundsProvider) }
        }
    }
}

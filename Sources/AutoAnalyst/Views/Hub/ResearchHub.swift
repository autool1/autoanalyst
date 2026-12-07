import AutoAnalystCore
import SwiftUI

/// One page for the whole watchlist: what needs attention for each company.
@MainActor
@Observable
final class HubModel {
    struct Card: Identifiable {
        let ticker: String
        var name: String = ""
        var quote: Quote?
        var peCheapness: Double?          // 0–100, higher = cheaper vs own history
        var peNow: Double?
        var accountingFlags = 0
        var dividendSafety: Int?
        var nextEarnings: CalendarEvent?
        var loaded = false
        var id: String { ticker }
    }

    var cards: [String: Card] = [:]
    var loading = false
    var progress = ""
    var loadedAt: Date?

    func load(_ state: AppState, force: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false; progress = "" }
        let market = state.market, filings = state.filings, prices = state.prices, earnings = state.earningsCalendar
        let tickers = state.watchlist
        let now = Date()
        let upcoming = (try? await earnings.earningsCalendar(from: now, to: now.addingTimeInterval(60 * 86_400), ticker: nil)) ?? []
        for (i, t) in tickers.enumerated() {
            if !force, cards[t]?.loaded == true { continue }
            progress = "Updating \(i + 1)/\(tickers.count): \(t)"
            var card = cards[t] ?? Card(ticker: t)
            card.name = state.universe.first { $0.ticker == t }?.name ?? card.name
            async let quote = Self.attempt { try await market.quote(t) }
            async let profile = Self.attempt { try await market.profile(t) }
            async let fin = Self.attempt { try await filings.annualFinancials(t) }
            async let bars = Self.attempt { try await prices.history(t, from: now.addingTimeInterval(-3_660 * 86_400), to: now) }
            card.quote = await quote
            let fetchedProfile = await profile
            if let p = fetchedProfile { card.name = p.name }
            let years = await fin ?? []
            let history = await bars ?? []
            if let pe = ValuationHistory.compute(financials: years, bars: history).first(where: { $0.multiple == .pe }) {
                card.peCheapness = pe.cheapness
                card.peNow = pe.current
            }
            card.accountingFlags = AccountingQuality.analyze(years)?.flagCount ?? 0
            card.dividendSafety = DividendAnalyzer.analyze(financials: years, bars: history, currentPrice: card.quote?.price, interestCoverage: nil)?.safetyScore
            card.nextEarnings = upcoming.filter { $0.ticker == t }.min { $0.date < $1.date }
            card.loaded = true
            cards[t] = card
        }
        loadedAt = Date()
    }

    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

@MainActor
struct ResearchHubView: View {
    @Environment(AppState.self) private var state
    private var model: HubModel { state.hubModel }

    struct Row: Identifiable {
        let ticker: String
        let card: HubModel.Card?
        let hypothesis: SavedHypothesis?
        let status: String?
        let unreadAlerts: Int
        let attention: Int
        var id: String { ticker }
    }

    private var rows: [Row] {
        state.watchlist.map { t in
            let card = model.cards[t]
            let h = state.hypotheses.first { $0.input.ticker == t }
            let status = h?.checkIns.last?.review?.status
                ?? h.flatMap { hyp in card?.quote.flatMap { CheckInProgress(hypothesis: hyp, price: $0.price)?.nearestScenario.map { "tracking \($0)" } } }
            let alerts = state.monitor.events.filter { $0.ticker == t && !$0.read }.count
            var attention = alerts * 2 + (card?.accountingFlags ?? 0)
            if let s = status, s == "at risk" || s == "invalidated" || s == "tracking bear" { attention += 3 }
            if let e = card?.nextEarnings?.day, e.timeIntervalSinceNow < 7 * 86_400 { attention += 2 }
            return Row(ticker: t, card: card, hypothesis: h, status: status, unreadAlerts: alerts, attention: attention)
        }
        .sorted { $0.attention != $1.attention ? $0.attention > $1.attention : $0.ticker < $1.ticker }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if state.watchlist.isEmpty {
                    ContentUnavailableView("Your watchlist is empty", systemImage: "square.grid.2x2",
                                           description: Text("Add companies with the star on their page; the hub then shows what needs attention for each."))
                } else {
                    HStack {
                        Text("Sorted by what needs attention: unread alerts, thesis status, accounting flags and upcoming results.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if model.loading { ProgressView().controlSize(.small); Text(model.progress).font(.caption) }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12)], spacing: 12) {
                        ForEach(rows) { row in card(row) }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Research Hub")
        .toolbar {
            ToolbarItem {
                Button { Task { await model.load(state, force: true) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .disabled(model.loading)
            }
        }
        .task(id: state.watchlist) { await model.load(state) }
    }

    private func card(_ row: Row) -> some View {
        let c = row.card
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Button(row.ticker) { state.openCompany(row.ticker) }.buttonStyle(.link).font(.headline.monospaced())
                Text(c?.name ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let q = c?.quote {
                    Text(Fmt.price(q.price)).font(.callout.monospacedDigit())
                    Text(Fmt.percent(q.percentChange)).font(.caption.monospacedDigit()).foregroundStyle(Fmt.change(q.percentChange))
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    label("Thesis")
                    if let h = row.hypothesis {
                        Button(row.status.map { $0.capitalized } ?? "Saved") { state.openSavedHypothesis(h) }.buttonStyle(.link)
                            .foregroundStyle(statusColor(row.status))
                    } else {
                        Button("Create hypothesis") { state.openInHypothesisCreator(row.ticker) }.buttonStyle(.link)
                    }
                }
                GridRow {
                    label("Valuation")
                    if let ch = c?.peCheapness {
                        Text(valuationText(pe: c?.peNow, cheapness: ch))
                    } else {
                        Text(c?.loaded == true ? "No history" : "…").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    label("Accounting")
                    Text(c.map { $0.accountingFlags == 0 ? "No flags" : "\($0.accountingFlags) flag\($0.accountingFlags == 1 ? "" : "s")" } ?? "…")
                        .foregroundStyle((c?.accountingFlags ?? 0) > 0 ? Color.red : Color.primary)
                }
                if let safety = c?.dividendSafety {
                    GridRow { label("Dividend"); Text("Safety \(safety)/100") }
                }
                GridRow {
                    label("Next results")
                    Text(c?.nextEarnings.map { "\($0.date) · \($0.detail)" } ?? (c?.loaded == true ? "Not scheduled in 60 days" : "…"))
                }
                GridRow {
                    label("Alerts")
                    Text(row.unreadAlerts == 0 ? "None unread" : "\(row.unreadAlerts) unread").foregroundStyle(row.unreadAlerts > 0 ? Color.orange : Color.primary)
                }
            }
            .font(.callout)
            if let note = state.notes[row.ticker], !note.isEmpty {
                Text(note.replacingOccurrences(of: "\n", with: " ").prefix(140)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                Button("Filings & risk changes") { state.openCompany(row.ticker) }.buttonStyle(.link).font(.caption)
                Button("Compare") { state.addToComparison(row.ticker) }.buttonStyle(.link).font(.caption)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(row.attention >= 3 ? Color.orange.opacity(0.6) : Color.clear))
    }

    private func valuationText(pe: Double?, cheapness: Double) -> String {
        let reading = cheapness >= 60 ? "cheap vs own history" : (cheapness <= 40 ? "rich vs own history" : "mid-range")
        return (pe.map { String(format: "P/E %.1f · ", $0) } ?? "") + reading
    }

    private func label(_ s: String) -> some View { Text(s).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }

    private func statusColor(_ s: String?) -> Color {
        switch s {
        case "ahead", "on track", "tracking bull", "tracking base": return .green
        case "behind": return .orange
        case "at risk", "invalidated", "tracking bear": return .red
        default: return .accentColor
        }
    }
}

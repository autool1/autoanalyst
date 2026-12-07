import AutoAnalystCore
import SwiftUI

/// Next weeks' earnings for watchlist (and optionally universe) companies, plus key US macro releases.
@MainActor
struct CalendarView: View {
    @Environment(AppState.self) private var state
    @State private var events: Loadable<[CalendarEvent]> = .idle
    @State private var days = 30
    @State private var scope: Scope = .watchlist
    @State private var showMacro = true
    @State private var briefFor: CalendarEvent?

    enum Scope: String, CaseIterable, Identifiable {
        case watchlist = "Watchlist", universe = "Watchlist + top universe"
        var id: String { rawValue }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Picker("Companies", selection: $scope) { ForEach(Scope.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).frame(maxWidth: 360)
                    Toggle("Macro releases", isOn: $showMacro)
                    Picker("Range", selection: $days) {
                        Text("2 weeks").tag(14); Text("30 days").tag(30); Text("60 days").tag(60)
                    }
                    .frame(width: 140)
                    Spacer()
                }
                Text("Consensus EPS comes from analysts and is shown for reference only; it is never used in screening.")
                    .font(.caption).foregroundStyle(.secondary)
                LoadingOrError(state: events) { all in
                    let shown = all.filter { showMacro || $0.kind == .earnings }
                    if shown.isEmpty {
                        ContentUnavailableView("Nothing scheduled", systemImage: "calendar",
                                               description: Text(state.watchlist.isEmpty ? "Add companies to your watchlist to see their earnings dates." : "No events in this range."))
                    }
                    ForEach(groupedByDay(shown)) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(dayTitle(group.id)).font(.headline)
                            ForEach(group.items) { e in row(e) }
                        }
                        .padding(.bottom, 6)
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Calendar")
        .task(id: "\(scope.rawValue)|\(days)|\(state.watchlist.count)") { await load() }
        .sheet(item: $briefFor) { e in EarningsBriefSheet(event: e) }
    }

    private func row(_ e: CalendarEvent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: e.kind == .earnings ? "building.2" : "globe.americas")
                .foregroundStyle(e.kind == .earnings ? Color.accentColor : Color.purple)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                if let t = e.ticker {
                    Button(e.title) { state.openCompany(t) }.buttonStyle(.link).font(.callout.weight(.semibold))
                } else {
                    Text(e.title).font(.callout.weight(.semibold))
                }
                Text(e.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let est = e.epsEstimate {
                Text("Consensus EPS \(String(format: "%.2f", est))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if e.kind == .earnings {
                Button {
                    briefFor = e
                } label: { Label("Pre-earnings brief", systemImage: "sparkles") }
                    .font(.caption)
                    .disabled(!state.hasAnthropicKey)
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    struct DayGroup: Identifiable {
        let id: String          // yyyy-mm-dd
        let items: [CalendarEvent]
    }

    private func groupedByDay(_ items: [CalendarEvent]) -> [DayGroup] {
        let groups = Dictionary(grouping: items, by: \.date)
        return groups.keys.sorted().map { key in
            let sorted = groups[key]!.sorted { a, b in
                if a.kind != b.kind { return a.kind == .macro }
                return a.title < b.title
            }
            return DayGroup(id: key, items: sorted)
        }
    }

    private func dayTitle(_ ymd: String) -> String {
        guard let d = DateFormats.ymd.date(from: ymd) else { return ymd }
        if Calendar.current.isDateInToday(d) { return "Today" }
        if Calendar.current.isDateInTomorrow(d) { return "Tomorrow" }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func load() async {
        events = .loading
        let earnings = state.earningsCalendar, macro = state.macroCalendar
        let from = Calendar.current.startOfDay(for: Date()), to = from.addingTimeInterval(Double(days) * 86_400)
        var tickers = Set(state.watchlist)
        if scope == .universe {
            tickers.formUnion(state.universe.sorted { ($0.value(.marketCap) ?? 0) > ($1.value(.marketCap) ?? 0) }.prefix(100).map(\.ticker))
        }
        do {
            // One call for the whole range, filtered locally (cheaper than one call per ticker on the free tier).
            async let all = earnings.earningsCalendar(from: from, to: to, ticker: nil)
            async let releases = Self.attempt { try await macro.releaseCalendar(from: from, to: to) }
            let companyEvents = try await all.filter { tickers.contains($0.ticker ?? "") }
            events = .loaded(companyEvents + (await releases ?? []))
        } catch {
            events = .failed(error.localizedDescription)
        }
    }

    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

@MainActor
private struct EarningsBriefSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let event: CalendarEvent
    @State private var text = ""
    @State private var thinking = ""
    @State private var running = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Pre-earnings brief: \(event.ticker ?? "")").font(.title3.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }
            }
            Text("\(event.date) · \(event.detail)").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading) {
                    if running && text.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text(thinking.isEmpty ? "Gathering data…" : String(thinking.suffix(240))).font(.caption).foregroundStyle(.secondary) }
                    }
                    MarkdownText(text).textSelection(.enabled)
                    if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(width: 680, height: 560)
        .task { await run() }
    }

    private func run() async {
        guard let t = event.ticker else { return }
        running = true
        defer { running = false }
        do {
            let context = try await CompanyContext.fetch(market: state.market, filings: state.filings, ticker: t, includeAnalyst: false, newsDays: 14)
            // Earnings history (actual vs consensus) is analyst-adjacent data, used here only as context for what to watch.
            let surprises = (try? await state.market.analystSummary(t).earnings) ?? []
            let hypothesis = state.hypotheses.first { $0.input.ticker == t }
            let client = AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: "medium")
            for try await e in client.stream(system: EarningsBrief.systemPrompt,
                                             messages: [.init(role: "user", content: EarningsBrief.prompt(context: context, event: event, surprises: surprises, hypothesis: hypothesis))],
                                             maxTokens: 8_000) {
                switch e {
                case .thinking(let s): thinking += s
                case .text(let s): text += s
                case .done: break
                }
            }
        } catch let e where e is CancellationError || Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

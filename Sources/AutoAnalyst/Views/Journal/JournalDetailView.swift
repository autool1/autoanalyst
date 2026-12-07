import AutoAnalystCore
import Charts
import SwiftUI

/// One saved hypothesis: how it is tracking against its scenario paths, check-ins (manual and
/// Claude-reviewed), and export.
@MainActor
struct JournalDetailView: View {
    @Environment(AppState.self) private var state
    let hypothesisID: UUID
    let currentPrice: Double?

    @State private var note = ""
    @State private var reviewing = false
    @State private var status = ""
    @State private var thinking = ""
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    private var hypothesis: SavedHypothesis? { state.hypotheses.first { $0.id == hypothesisID } }

    var body: some View {
        if let h = hypothesis {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(h)
                    progressCard(h)
                    checkInCard(h)
                    if !h.checkIns.isEmpty { historyCard(h) }
                }
                .padding(20)
            }
            .toolbar {
                ToolbarItemGroup {
                    Button {
                        state.openSavedHypothesis(h)
                    } label: {
                        Label("Open in Hypothesis Creator", systemImage: "wand.and.stars")
                    }
                    Button {
                        ReportExporter.export(markdown: Report.hypothesis(h, currentPrice: currentPrice),
                                              title: h.title, suggestedName: "\(h.input.ticker) hypothesis \(DateFormats.ymd.string(from: h.createdAt))")
                    } label: {
                        Label("Export report", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .onDisappear { task?.cancel() }
        }
    }

    private func header(_ h: SavedHypothesis) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(h.title).font(.title2.weight(.semibold))
            Text("\(h.context.profile.name) · created \(Fmt.date(h.createdAt)) · \(h.input.horizon.rawValue) horizon")
                .foregroundStyle(.secondary)
            if let s = h.projection?.summary { Text(s).font(.callout).padding(.top, 4) }
        }
    }

    // MARK: Progress

    @ViewBuilder private func progressCard(_ h: SavedHypothesis) -> some View {
        SectionCard(title: "How it's tracking", subtitle: "Scenario paths interpolate from the starting price to each target over the horizon.") {
            if let price = currentPrice, let prog = CheckInProgress(hypothesis: h, price: price) {
                HStack(spacing: 12) {
                    StatTile(title: "Then", value: Fmt.price(h.context.price))
                    StatTile(title: "Now", value: Fmt.price(price))
                    StatTile(title: "Return so far", value: Fmt.percent(prog.returnSoFar), tint: Fmt.change(prog.returnSoFar))
                    StatTile(title: "Horizon elapsed", value: String(format: "%.0f%%", min(prog.elapsed, 9.99) * 100))
                    StatTile(title: "Closest path", value: prog.nearestScenario?.capitalized ?? "–")
                }
                if prog.elapsed >= 1 {
                    Label("The horizon has passed — a good moment for a final check-in.", systemImage: "flag.checkered")
                        .foregroundStyle(.orange)
                }
            } else {
                Text(h.projection == nil ? "This hypothesis has no projection." : "Waiting for today's price…").foregroundStyle(.secondary)
            }
            PathChart(hypothesis: h, currentPrice: currentPrice).frame(height: 220)
        }
    }

    // MARK: Check-ins

    private func checkInCard(_ h: SavedHypothesis) -> some View {
        SectionCard(title: "Check in", subtitle: "Record today's price with a note, or ask Claude to review the thesis against today's data and news.") {
            TextField("What have you noticed? (optional)", text: $note, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
            HStack {
                Button("Save check-in") { addCheckIn(review: nil, model: nil) }
                    .disabled(currentPrice == nil || reviewing)
                Button {
                    review(h)
                } label: {
                    Label("Review with Claude", systemImage: "sparkles")
                }
                .disabled(!state.hasAnthropicKey || reviewing)
                if reviewing {
                    ProgressView().controlSize(.small)
                    Text(status).font(.caption).foregroundStyle(.secondary)
                    Button("Stop") { task?.cancel(); reviewing = false }
                }
            }
            if reviewing, !thinking.isEmpty {
                Text(thinking.suffix(400)).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
    }

    private func historyCard(_ h: SavedHypothesis) -> some View {
        SectionCard(title: "Check-in history") {
            ForEach(h.checkIns.sorted { $0.date > $1.date }) { c in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(Fmt.date(c.date)).font(.callout.weight(.semibold))
                        Text(Fmt.price(c.price)).monospacedDigit()
                        Text(Fmt.percent((c.price / max(h.context.price, 0.0001) - 1) * 100))
                            .foregroundStyle(Fmt.change(c.price - h.context.price)).monospacedDigit()
                        if let r = c.review {
                            Text(r.status.uppercased()).font(.caption.weight(.bold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(statusColor(r.status).opacity(0.18), in: Capsule())
                                .foregroundStyle(statusColor(r.status))
                        }
                        Spacer()
                        Button(role: .destructive) { delete(c) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                    if !c.note.isEmpty { Text(c.note).font(.callout) }
                    if let r = c.review { ReviewView(review: r, original: h.projection) }
                }
                .textSelection(.enabled)
                Divider()
            }
        }
    }

    private func statusColor(_ s: String) -> Color {
        switch s {
        case "ahead", "on track": return .green
        case "behind": return .orange
        default: return .red
        }
    }

    private func addCheckIn(review: CheckInReview?, model: String?, price: Double? = nil) {
        guard let i = state.hypotheses.firstIndex(where: { $0.id == hypothesisID }),
              let p = price ?? currentPrice else { return }
        state.hypotheses[i].checkIns.append(CheckIn(price: p, note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    review: review, model: model))
        state.saveHypotheses()
        note = ""
    }

    private func delete(_ c: CheckIn) {
        guard let i = state.hypotheses.firstIndex(where: { $0.id == hypothesisID }) else { return }
        state.hypotheses[i].checkIns.removeAll { $0.id == c.id }
        state.saveHypotheses()
    }

    private func review(_ h: SavedHypothesis) {
        let market = state.market, filings = state.filings
        let client = AnthropicClient(apiKey: state.secrets.get(.anthropic) ?? "", model: state.claudeModel, effort: state.claudeEffort)
        reviewing = true
        error = nil
        thinking = ""
        status = "Fetching today's data…"
        task = Task {
            do {
                let today = try await CompanyContext.fetch(market: market, filings: filings, ticker: h.input.ticker,
                                                           includeAnalyst: false, newsDays: 60)
                let progress = CheckInProgress(hypothesis: h, price: today.price)
                status = "Claude is reviewing…"
                var finalResponse: AnthropicClient.ClaudeResponse?
                let stream = client.stream(system: CheckInEngine.systemPrompt,
                                           messages: [.init(role: "user", content: CheckInEngine.prompt(hypothesis: h, today: today, progress: progress))],
                                           schema: CheckInReview.jsonSchema, maxTokens: 16_000)
                for try await event in stream {
                    switch event {
                    case .thinking(let t): thinking += t
                    case .text: status = "Writing…"
                    case .done(let r): finalResponse = r
                    }
                }
                guard let r = finalResponse else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
                if r.stopReason == "refusal" { throw AnthropicClient.ClaudeError.refused(nil) }
                if r.stopReason == "max_tokens" { throw AnthropicClient.ClaudeError.truncated }
                let review = try ResearchAssistant.decode(CheckInReview.self, from: r.text)
                addCheckIn(review: review, model: r.model, price: today.price)
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self.error = error.localizedDescription
            }
            reviewing = false
        }
    }
}

@MainActor
private struct ReviewView: View {
    let review: CheckInReview
    let original: Projection?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(review.summary).font(.callout)
            bullets("What changed", review.whatChanged)
            bullets("Signposts seen", review.signpostsSeen)
            bullets("Invalidation signals seen", review.invalidationSignalsSeen)
            HStack(spacing: 16) {
                let oldBase = original?.scenario("base")?.priceTarget
                Text("Base target \(Fmt.price(review.updatedBaseTarget))" + (oldBase.map { " (was \(Fmt.price($0)))" } ?? ""))
                Text(String(format: "Bear %.0f%% · Base %.0f%% · Bull %.0f%%", review.updatedProbabilities.bear,
                            review.updatedProbabilities.base, review.updatedProbabilities.bull))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            bullets("Watch next", review.watchNext)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func bullets(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold))
                ForEach(items, id: \.self) { Text("• " + $0).font(.callout) }
            }
        }
    }
}

@MainActor
private struct PathChart: View {
    let hypothesis: SavedHypothesis
    let currentPrice: Double?

    private struct Point: Identifiable {
        let id = UUID()
        let series: String
        let date: Date
        let price: Double
    }

    var body: some View {
        let paths = CheckInProgress.paths(for: hypothesis).map { Point(series: $0.scenario, date: $0.date, price: $0.price) }
        let checkIns = hypothesis.checkIns.map { Point(series: "check-in", date: $0.date, price: $0.price) }
        Chart {
            ForEach(paths) { p in
                LineMark(x: .value("Date", p.date), y: .value("Price", p.price), series: .value("Scenario", p.series))
                    .foregroundStyle(by: .value("Scenario", p.series))
                    .lineStyle(StrokeStyle(lineWidth: p.series == "base" ? 2 : 1, dash: p.series == "base" ? [] : [4, 3]))
            }
            ForEach(checkIns) { p in
                PointMark(x: .value("Date", p.date), y: .value("Price", p.price))
                    .foregroundStyle(.primary)
                    .symbolSize(30)
            }
            if let price = currentPrice {
                PointMark(x: .value("Date", Date()), y: .value("Price", price))
                    .foregroundStyle(Color.accentColor)
                    .symbolSize(80)
                    .annotation(position: .top) { Text("now").font(.caption2) }
            }
        }
        .chartForegroundStyleScale(["bear": Color.red, "base": Color.blue, "bull": Color.green])
    }
}

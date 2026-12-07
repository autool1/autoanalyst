import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct BacktestSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let profile: ThesisProfile

    @State private var topN = 10
    @State private var universeSize = 150
    @State private var yearsBack = 5
    @State private var running = false
    @State private var status = ""
    @State private var progress: Double = 0
    @State private var result: BacktestResult?
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Backtest: \(profile.name)").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { task?.cancel(); dismiss() }
            }
            Text("Each April, rank companies with only the SEC data public at the time, hold the top picks for a year, and compare with the whole test universe.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Stepper("Top \(topN) picks", value: $topN, in: 3...30)
                Stepper("Universe: largest \(universeSize)", value: $universeSize, in: 50...400, step: 50)
                Stepper("\(yearsBack) years", value: $yearsBack, in: 2...8)
                Spacer()
                if running {
                    Button("Stop") { task?.cancel(); running = false }
                } else {
                    Button("Run backtest") { start() }.buttonStyle(.borderedProminent)
                        .disabled(state.universe.isEmpty)
                }
            }
            .font(.callout)
            if state.universe.isEmpty { Text("Sync the screening universe first.").foregroundStyle(.orange) }
            if running {
                ProgressView(value: progress) { Text(status).font(.caption) }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let r = result { resultView(r) }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(minWidth: 860, minHeight: 640)
    }

    @ViewBuilder private func resultView(_ r: BacktestResult) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    StatTile(title: "Picks, cumulative", value: String(format: "%+.0f%%", r.cumulativePicks), tint: Fmt.change(r.cumulativePicks))
                    StatTile(title: "Universe, cumulative", value: String(format: "%+.0f%%", r.cumulativeBenchmark), tint: Fmt.change(r.cumulativeBenchmark))
                    StatTile(title: "Picks CAGR", value: r.cagrPicks.map { String(format: "%.1f%%", $0) } ?? "–")
                    StatTile(title: "Universe CAGR", value: r.cagrBenchmark.map { String(format: "%.1f%%", $0) } ?? "–")
                    StatTile(title: "Years beating universe", value: String(format: "%.0f%%", r.hitRate))
                }
                if !r.droppedCriteria.isEmpty {
                    Text("Ignored (no historical data): " + r.droppedCriteria.map(\.definition.name).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.orange)
                }
                Chart {
                    ForEach(curve(r, picks: true) + curve(r, picks: false)) { p in
                        LineMark(x: .value("Date", p.date), y: .value("Growth of 100", p.value), series: .value("Series", p.series))
                            .foregroundStyle(by: .value("Series", p.series))
                    }
                }
                .chartForegroundStyleScale(["Picks": Color.accentColor, "Universe": Color.secondary])
                .frame(height: 220)
                Table(r.periods) {
                    TableColumn("Held from") { p in Text(Fmt.date(p.start)) }.width(110)
                    TableColumn("FY data") { p in Text(String(p.fiscalYear)) }.width(60)
                    TableColumn("Picks") { p in Text(String(format: "%+.1f%%", p.pickReturn)).foregroundStyle(Fmt.change(p.pickReturn)).monospacedDigit() }.width(70)
                    TableColumn("Universe") { p in Text(String(format: "%+.1f%%", p.benchmarkReturn)).monospacedDigit() }.width(70)
                    TableColumn("Companies picked") { p in Text(p.picks.joined(separator: ", ")).font(.caption).lineLimit(2) }
                }
                .frame(minHeight: 200)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Read this with care").font(.caption.weight(.semibold))
                    ForEach(BacktestEngine.caveats, id: \.self) { Text("• " + $0).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    struct CurvePoint: Identifiable {
        let series: String
        let date: Date
        let value: Double
        var id: String { "\(series)|\(date.timeIntervalSince1970)" }
    }

    private func curve(_ r: BacktestResult, picks: Bool) -> [CurvePoint] {
        let name = picks ? "Picks" : "Universe"
        var level = 100.0
        var out: [CurvePoint] = r.periods.first.map { [CurvePoint(series: name, date: $0.start, value: 100)] } ?? []
        for p in r.periods {
            level *= 1 + (picks ? p.pickReturn : p.benchmarkReturn) / 100
            out.append(CurvePoint(series: name, date: p.end, value: level))
        }
        return out
    }

    private func start() {
        let filingsProvider = state.filings, history = state.historicalFundamentals, prices = state.prices
        let universe = state.universe.sorted { ($0.value(.marketCap) ?? 0) > ($1.value(.marketCap) ?? 0) }.prefix(universeSize)
        let profile = self.profile, topN = self.topN, customMetrics = state.customMetrics
        let lastFY = EdgarDeepSync.latestCompleteYear()
        let fiscalYears = Array((lastFY - yearsBack + 1)...lastFY)
        running = true
        error = nil
        result = nil
        progress = 0
        task = Task {
            do {
                status = "Matching companies to SEC filers…"
                let listing = try await filingsProvider.listedCompanies()
                let cikByTicker = Dictionary(listing.map { ($0.ticker.uppercased(), $0.cik) }, uniquingKeysWith: { a, _ in a })
                let companies = universe.compactMap { e -> (ticker: String, cik: Int, sector: String?)? in
                    guard let cik = cikByTicker[e.ticker.uppercased().replacingOccurrences(of: ".", with: "-")] else { return nil }
                    return (e.ticker, cik, e.sector)
                }
                var frames: [Int: [Int: AnnualFinancials]] = [:]
                let years = [fiscalYears[0] - 1] + fiscalYears
                for (i, y) in years.enumerated() {
                    try Task.checkCancellation()
                    status = "Reading SEC annual data for \(y)…"
                    frames[y] = try await history.annualFrames(year: y)
                    progress = Double(i + 1) / Double(years.count) * 0.4
                }
                var bars: [String: [PriceBar]] = [:]
                let from = Calendar(identifier: .gregorian).date(from: DateComponents(year: fiscalYears[0] + 1, month: 3, day: 1)) ?? Date()
                for (i, c) in companies.enumerated() {
                    try Task.checkCancellation()
                    status = "Price history \(i + 1)/\(companies.count): \(c.ticker)"
                    bars[c.ticker] = (try? await prices.history(c.ticker, from: from, to: Date())) ?? []
                    progress = 0.4 + Double(i + 1) / Double(max(1, companies.count)) * 0.6
                }
                result = BacktestEngine.run(profile: profile, companies: companies, frames: frames, prices: bars,
                                            fiscalYears: fiscalYears, topN: topN, customMetrics: customMetrics)
                if result?.periods.isEmpty == true { error = "Not enough overlapping price and SEC data to run the test." }
            } catch let e where e is CancellationError || Task.isCancelled {
            } catch {
                self.error = error.localizedDescription
            }
            running = false
        }
    }
}

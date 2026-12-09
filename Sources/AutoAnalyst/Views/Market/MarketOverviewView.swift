import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct MarketOverviewView: View {
    @Environment(AppState.self) private var state
    @State private var metric: ParameterID = .return13W
    @State private var mapSector: String?
    @State private var mapX: ParameterID = .revenueGrowth3Y
    @State private var mapY: ParameterID = .evToSales

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if state.universe.isEmpty {
                    ContentUnavailableView("No universe yet", systemImage: "square.grid.3x3",
                                           description: Text("Sync the screening universe in Thesis Profiles to see the market overview."))
                } else {
                    Text(syncNote).font(.caption).foregroundStyle(.secondary)
                    breadthCard
                    heatmapCard
                    moversCard
                    relativeValueCard
                    insiderBuyingCard
                }
            }
            .padding(20)
        }
        .navigationTitle("Market Overview")
    }

    private var syncNote: String {
        let latest = state.universe.map(\.updatedAt).max()
        return "Based on your synced universe of \(state.universe.count) companies" + (latest.map { ", last updated \($0.formatted(date: .abbreviated, time: .shortened))." } ?? ".")
    }

    private var breadthCard: some View {
        let b = MarketOverview.breadth(state.universe)
        return SectionCard(title: "Breadth") {
            HStack(spacing: 12) {
                StatTile(title: "Up over 13 weeks", value: b.positive13W.map { String(format: "%.0f%%", $0) } ?? "–")
                StatTile(title: "Within 5% of 52-wk high", value: b.nearHigh.map { String(format: "%.0f%%", $0) } ?? "–", tint: .green)
                StatTile(title: "30%+ below 52-wk high", value: b.deepDrawdown.map { String(format: "%.0f%%", $0) } ?? "–", tint: .red)
                StatTile(title: "Median P/E", value: b.medianPE.map { String(format: "%.1f×", $0) } ?? "–")
                StatTile(title: "Median 52-wk return", value: Fmt.percent(b.medianReturn52W), tint: Fmt.change(b.medianReturn52W))
            }
        }
    }

    private var heatmapCard: some View {
        let cells = MarketOverview.heatmap(state.universe, metric: metric)
        let sectors = Array(Set(cells.map(\.sector))).sorted()
        let higherIsGreen = metric != .peTTM && metric != .pctFrom52WeekHigh
        return SectionCard(title: "Sector × size heatmap", subtitle: "Median value per cell (cells with fewer than 3 companies are hidden). Click a cell to screen it.") {
            Picker("Metric", selection: $metric) {
                ForEach(MarketOverview.heatMetrics, id: \.self) { Text($0.definition.name).tag($0) }
            }
            .frame(maxWidth: 320)
            // A plain grid rather than Swift Charts: RectangleMark cells rendered as thin bars on macOS 27.
            let values = cells.map { higherIsGreen ? $0.median : -$0.median }
            let lo = values.min() ?? 0, hi = values.max() ?? 1
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Text("")
                    ForEach(SizeBucket.allCases) { b in
                        Text(b.rawValue).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
                ForEach(sectors, id: \.self) { sector in
                    GridRow {
                        Text(sector).font(.caption).frame(width: 130, alignment: .leading)
                        ForEach(SizeBucket.allCases) { b in
                            if let c = cells.first(where: { $0.sector == sector && $0.bucket == b }) {
                                Button { openScreen(sector: sector, bucket: b) } label: {
                                    Text(metric.definition.unit.format(c.median))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.black)
                                        .frame(maxWidth: .infinity, minHeight: 24)
                                        .background(Self.heatColor(higherIsGreen ? c.median : -c.median, lo: lo, hi: hi),
                                                    in: RoundedRectangle(cornerRadius: 4))
                                }
                                .buttonStyle(.plain)
                                .help("\(c.count) companies · click to screen \(sector), \(b.rawValue)")
                            } else {
                                Color.secondary.opacity(0.06).frame(maxWidth: .infinity, minHeight: 24)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                }
            }
        }
    }

    private struct MapLine: Identifiable {
        let id = UUID()
        let x: Double
        let y: Double
    }

    /// A valuation multiple against a fundamental within a sector, with the fitted line.
    @ViewBuilder private var relativeValueCard: some View {
        let sectors = Array(Set(state.universe.compactMap(\.sector))).sorted()
        let result = RelativeValue.map(state.universe, sector: mapSector, x: mapX, y: mapY)
        SectionCard(title: "Relative value map",
                    subtitle: "Each dot is a company; the line is what its peers' pattern predicts. Below the line = cheaper than peers with similar fundamentals. Log scale.") {
            HStack {
                Picker("Sector", selection: $mapSector) {
                    Text("All sectors").tag(String?.none)
                    ForEach(sectors, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .frame(maxWidth: 240)
                Picker("Valuation", selection: $mapY) { ForEach(RelativeValue.yChoices, id: \.self) { Text($0.definition.name).tag($0) } }
                    .frame(maxWidth: 220)
                Picker("against", selection: $mapX) { ForEach(RelativeValue.xChoices, id: \.self) { Text($0.definition.name).tag($0) } }
                    .frame(maxWidth: 260)
            }
            if let (fit, points) = result, points.count >= 5 {
                let xs = points.map(\.x).sorted()
                let lo = xs[Int(Double(xs.count - 1) * 0.05)], hi = xs[Int(Double(xs.count - 1) * 0.95)]
                let line = stride(from: lo, through: hi, by: max((hi - lo) / 40, 1e-9)).map { MapLine(x: $0, y: fit.fitted($0)) }
                let ys = points.map(\.y).sorted()
                let yLo = max(ys[Int(Double(ys.count - 1) * 0.02)] * 0.8, 0.01), yHi = ys[Int(Double(ys.count - 1) * 0.98)] * 1.25
                Chart {
                    ForEach(points) { p in
                        PointMark(x: .value(mapX.definition.name, min(max(p.x, lo), hi)), y: .value(mapY.definition.name, min(max(p.y, yLo), yHi)))
                            .foregroundStyle(p.gapPercent < 0 ? Color.green.opacity(0.8) : Color.red.opacity(0.7))
                            .symbolSize(30)
                    }
                    ForEach(line) { l in
                        LineMark(x: .value(mapX.definition.name, l.x), y: .value("Fit", l.y))
                            .foregroundStyle(Color.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    }
                }
                .chartYScale(domain: yLo...yHi, type: .log)
                .chartXAxisLabel(mapX.definition.name)
                .chartYAxisLabel(mapY.definition.name)
                .frame(height: 280)
                Text(String(format: "%d companies · the line explains %.0f%% of the spread in log %@.", fit.count, fit.rSquared * 100, mapY.definition.name))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 24) {
                    gapList("Furthest below the line", points.sorted { $0.gapPercent < $1.gapPercent }.prefix(6))
                    gapList("Furthest above the line", points.sorted { $0.gapPercent > $1.gapPercent }.prefix(6))
                }
            } else {
                Text("Not enough companies with both figures here. Pick another sector or metric.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func gapList(_ title: String, _ points: ArraySlice<RelativeValue.Point>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(points)) { p in
                HStack {
                    Button(p.ticker) { state.openCompany(p.ticker) }.buttonStyle(.link).font(.callout.monospaced())
                    Text(p.name).font(.callout).lineLimit(1)
                    Spacer()
                    Text(String(format: "%+.0f%%", p.gapPercent)).font(.callout.monospacedDigit()).foregroundStyle(p.gapPercent < 0 ? Color.green : Color.red)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Companies where several insiders bought on the open market recently (from the Form 4 sync).
    @ViewBuilder private var insiderBuyingCard: some View {
        let buyers = ParameterID.insiderBuyers90D.rawValue, net = ParameterID.insiderNetBuying12M.rawValue
        let hasData = state.universe.contains { $0.values[buyers] != nil }
        let clusters = state.universe.filter { ($0.values[buyers] ?? 0) >= 2 }
            .sorted { ($0.values[buyers] ?? 0, $0.values[net] ?? 0) > ($1.values[buyers] ?? 0, $1.values[net] ?? 0) }
        SectionCard(title: "Insider buying",
                    subtitle: "Companies where two or more insiders bought shares on the open market in the last 90 days. Three or more is a cluster buy.") {
            if !hasData {
                Text("Run Thesis Profiles → SEC & FINRA data → Insider ownership (Form 4) to see insider buying across the universe.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if clusters.isEmpty {
                Text("No company in the universe had two or more insiders buying in the last 90 days.").font(.callout).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Company"); Text("Insiders buying").gridColumnAlignment(.trailing)
                        Text("Net buying, 12M (% of market cap)").gridColumnAlignment(.trailing); Text("Sector")
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(clusters.prefix(12)) { e in
                        GridRow {
                            HStack(spacing: 6) {
                                Button(e.ticker) { state.openCompany(e.ticker) }.buttonStyle(.link).font(.callout.monospaced())
                                Text(e.name).font(.callout).lineLimit(1)
                            }
                            Text("\(Int(e.values[buyers] ?? 0))").font(.callout.monospacedDigit())
                                .foregroundStyle((e.values[buyers] ?? 0) >= 3 ? Color.green : Color.primary)
                            Text(e.values[net].map { String(format: "%+.2f%%", $0) } ?? "–").font(.callout.monospacedDigit())
                                .foregroundStyle(Fmt.change(e.values[net]))
                            Text(e.sector ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var moversCard: some View {
        let m = MarketOverview.movers(state.universe, metric: metric)
        return HStack(alignment: .top, spacing: 14) {
            moverList("Leaders: \(metric.definition.name)", m.leaders)
            moverList("Laggards: \(metric.definition.name)", m.laggards)
        }
    }

    private func moverList(_ title: String, _ entries: [UniverseEntry]) -> some View {
        SectionCard(title: title) {
            ForEach(entries) { e in
                HStack {
                    Button(e.ticker) { state.openCompany(e.ticker) }.buttonStyle(.link).frame(width: 70, alignment: .leading)
                    Text(e.name).font(.callout).lineLimit(1)
                    Spacer()
                    Text(e.sector ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(e.value(metric).map(metric.definition.unit.format) ?? "–").font(.callout.monospacedDigit()).frame(width: 80, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Opens a new thesis profile filtered to the sector and size bucket.
    /// Red (worst) through light grey to green (best) across the cells shown.
    static func heatColor(_ v: Double, lo: Double, hi: Double) -> Color {
        let t = hi > lo ? min(max((v - lo) / (hi - lo), 0), 1) : 0.5
        let grey = (r: 0.88, g: 0.88, b: 0.88), red = (r: 0.93, g: 0.38, b: 0.36), green = (r: 0.40, g: 0.80, b: 0.45)
        let (a, b, k) = t < 0.5 ? (red, grey, t * 2) : (grey, green, (t - 0.5) * 2)
        return Color(red: a.r + (b.r - a.r) * k, green: a.g + (b.g - a.g) * k, blue: a.b + (b.b - a.b) * k)
    }

    private func openScreen(sector: String, bucket: SizeBucket?) {
        var profile = ThesisProfile(name: "\(sector) · \(bucket?.rawValue ?? "all sizes")")
        profile.filters.sectors = [sector]
        let range: ClosedRange<Double>? = {
            switch bucket {
            case .mega?: return 200_000...5_000_000
            case .large?: return 10_000...200_000
            case .mid?: return 2_000...10_000
            case .small?: return 0...2_000
            case nil: return nil
            }
        }()
        if let range {
            let b = ParameterID.marketCap.definition.bounds
            profile.criteria.append(Criterion(parameter: .marketCap, lower: max(range.lowerBound, b.lowerBound), upper: min(range.upperBound, b.upperBound),
                                              weight: 0, mustHave: true))
        }
        profile.criteria.append(Criterion(defaultFor: metric))
        state.profiles.append(profile)
        state.selection = .screener
    }
}

import AutoAnalystCore
import Charts
import SwiftUI

@MainActor
struct MarketOverviewView: View {
    @Environment(AppState.self) private var state
    @State private var metric: ParameterID = .return13W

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
            Chart(cells) { c in
                RectangleMark(x: .value("Size", c.bucket.rawValue), y: .value("Sector", c.sector))
                    .foregroundStyle(by: .value(metric.definition.name, higherIsGreen ? c.median : -c.median))
                    .annotation(position: .overlay) {
                        Text(metric.definition.unit.format(c.median)).font(.caption2.monospacedDigit())
                    }
            }
            .chartXScale(domain: SizeBucket.allCases.map(\.rawValue))
            .chartYScale(domain: sectors)
            .chartForegroundStyleScale(range: Gradient(colors: [.red, Color(white: 0.92), .green]))
            .chartLegend(.hidden)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let plot = proxy.plotFrame else { return }
                            let origin = geo[plot].origin
                            let p = CGPoint(x: location.x - origin.x, y: location.y - origin.y)
                            if let size: String = proxy.value(atX: p.x), let sector: String = proxy.value(atY: p.y) {
                                openScreen(sector: sector, bucket: SizeBucket(rawValue: size))
                            }
                        }
                }
            }
            .frame(height: max(220, CGFloat(sectors.count) * 26))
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

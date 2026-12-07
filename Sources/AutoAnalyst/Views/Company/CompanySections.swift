import AutoAnalystCore
import Charts
import SwiftUI

// MARK: - Financials

@MainActor
struct FinancialsSection: View {
    let model: CompanyViewModel

    var body: some View {
        SectionCard(title: "Annual financials",
                    subtitle: "As reported to the SEC (XBRL). " + ((model.financials.value?.last?.currency).map { "Amounts in \($0) (IFRS filer)." } ?? "USD.")) {
            LoadingOrError(state: model.financials) { years in
                if years.isEmpty {
                    Text("No XBRL financials found (common for foreign filers and very recent IPOs).").foregroundStyle(.secondary)
                } else {
                    revenueChart(years)
                    ScrollView(.horizontal) {
                        Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                            GridRow {
                                Text("").gridColumnAlignment(.leading)
                                ForEach(years) { Text(String($0.fiscalYear)).fontWeight(.semibold) }
                            }
                            Divider()
                            row("Revenue", years, \.revenue)
                            row("Gross profit", years, \.grossProfit)
                            row("Operating income", years, \.operatingIncome)
                            row("Net income", years, \.netIncome)
                            GridRow {
                                Text("EPS (diluted)")
                                ForEach(years) { y in Text(y.epsDiluted.map { String(format: "%.2f", $0) } ?? "–").monospacedDigit() }
                            }
                            Divider()
                            row("Operating cash flow", years, \.operatingCashFlow)
                            row("Capex", years, \.capex)
                            row("Free cash flow", years, \.freeCashFlow)
                            row("Dividends paid", years, \.dividendsPaid)
                            row("Buybacks", years, \.buybacks)
                            row("R&D", years, \.researchAndDevelopment)
                            row("Stock-based comp", years, \.stockBasedComp)
                            Divider()
                            row("Total assets", years, \.totalAssets)
                            row("Total liabilities", years, \.totalLiabilities)
                            row("Equity", years, \.equity)
                            row("Cash", years, \.cash)
                            row("Long-term debt", years, \.longTermDebt)
                            GridRow {
                                Text("Diluted shares")
                                ForEach(years) { y in Text(y.sharesOutstanding.map { ParameterUnit.number.format($0) } ?? "–").monospacedDigit() }
                            }
                        }
                        .font(.callout)
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ years: [AnnualFinancials], _ kp: KeyPath<AnnualFinancials, Double?>) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.leading)
            ForEach(years) { y in Text(Fmt.bigUSD(y[keyPath: kp])).monospacedDigit() }
        }
    }

    private func revenueChart(_ years: [AnnualFinancials]) -> some View {
        Chart {
            ForEach(years) { y in
                if let r = y.revenue {
                    BarMark(x: .value("Year", String(y.fiscalYear)), y: .value("USD bn", r / 1e9))
                        .foregroundStyle(by: .value("Line", "Revenue"))
                        .position(by: .value("Line", "Revenue"))
                }
                if let n = y.netIncome {
                    BarMark(x: .value("Year", String(y.fiscalYear)), y: .value("USD bn", n / 1e9))
                        .foregroundStyle(by: .value("Line", "Net income"))
                        .position(by: .value("Line", "Net income"))
                }
                if let f = y.freeCashFlow {
                    BarMark(x: .value("Year", String(y.fiscalYear)), y: .value("USD bn", f / 1e9))
                        .foregroundStyle(by: .value("Line", "Free cash flow"))
                        .position(by: .value("Line", "Free cash flow"))
                }
            }
        }
        .chartYAxisLabel("USD bn")
        .frame(height: 200)
    }
}

// MARK: - Analysts (display-only)

@MainActor
struct AnalystSection: View {
    let model: CompanyViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Shown for context only. Analyst opinions are never used as screening criteria.", systemImage: "eye")
                .font(.caption).foregroundStyle(.secondary)
            LoadingOrError(state: model.analysts) { a in
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        ratingCard(a)
                        targetCard(a)
                    }
                    if !a.trends.isEmpty { trendChart(a.trends) }
                    if !a.earnings.isEmpty { earningsCard(a.earnings) }
                    if !a.ratingChanges.isEmpty { changesCard(a.ratingChanges) }
                    ForEach(a.notes, id: \.self) { note in
                        Label(note, systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func ratingCard(_ a: AnalystSummary) -> some View {
        SectionCard(title: "Consensus rating", subtitle: a.trends.last.map { "As of \($0.period), \($0.total) analysts" }) {
            if let t = a.trends.last, let score = t.meanScore {
                Text(Self.label(score)).font(.title.weight(.bold)).foregroundStyle(score <= 2.5 ? Color.green : (score <= 3.5 ? Color.orange : Color.red))
                Text(String(format: "Mean score %.2f (1 = strong buy, 5 = strong sell)", score)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("No recommendation data.").foregroundStyle(.secondary)
            }
        }
    }

    private func targetCard(_ a: AnalystSummary) -> some View {
        SectionCard(title: "Price targets", subtitle: a.priceTarget?.lastUpdated.map { "Updated \($0)" }) {
            if let pt = a.priceTarget {
                HStack {
                    StatTile(title: "Low", value: Fmt.price(pt.low))
                    StatTile(title: "Mean", value: Fmt.price(pt.mean),
                             detail: upside(pt.mean), tint: .primary)
                    StatTile(title: "High", value: Fmt.price(pt.high))
                }
            } else {
                Text("Not available on the current data plan.").foregroundStyle(.secondary)
            }
        }
    }

    private func upside(_ target: Double?) -> String? {
        guard let target, let p = model.quote?.price, p > 0 else { return nil }
        return String(format: "%+.1f%% vs price", (target / p - 1) * 100)
    }

    private func trendChart(_ trends: [RecommendationTrend]) -> some View {
        SectionCard(title: "Recommendation trend") {
            Chart {
                ForEach(trends) { t in
                    ForEach(Self.buckets(t)) { bucket in
                        BarMark(x: .value("Period", t.period), y: .value("Analysts", bucket.count))
                            .foregroundStyle(by: .value("Rating", bucket.rating))
                    }
                }
            }
            .chartForegroundStyleScale(["Strong buy": Color.green, "Buy": Color.mint, "Hold": Color.gray,
                                        "Sell": Color.orange, "Strong sell": Color.red])
            .frame(height: 180)
        }
    }

    struct RatingBucket: Identifiable {
        let rating: String
        let count: Int
        var id: String { rating }
    }

    private static func buckets(_ t: RecommendationTrend) -> [RatingBucket] {
        [RatingBucket(rating: "Strong buy", count: t.strongBuy), RatingBucket(rating: "Buy", count: t.buy),
         RatingBucket(rating: "Hold", count: t.hold), RatingBucket(rating: "Sell", count: t.sell),
         RatingBucket(rating: "Strong sell", count: t.strongSell)]
    }

    private func earningsCard(_ e: [EarningsSurprise]) -> some View {
        SectionCard(title: "Earnings vs estimates", subtitle: "Reported EPS against consensus") {
            Chart {
                ForEach(e) { q in
                    if let est = q.estimate {
                        PointMark(x: .value("Quarter", q.period), y: .value("EPS", est))
                            .foregroundStyle(by: .value("Series", "Estimate")).symbol(.circle)
                    }
                    if let act = q.actual {
                        PointMark(x: .value("Quarter", q.period), y: .value("EPS", act))
                            .foregroundStyle(by: .value("Series", "Actual")).symbol(.diamond)
                    }
                }
            }
            .frame(height: 160)
            HStack {
                ForEach(e.suffix(4)) { q in
                    StatTile(title: q.period, value: Fmt.percent(q.surprisePercent), detail: "surprise",
                             tint: Color.change(q.surprisePercent))
                }
            }
        }
    }

    private func changesCard(_ changes: [RatingChange]) -> some View {
        SectionCard(title: "Upgrades & downgrades") {
            ForEach(changes.prefix(15)) { c in
                HStack {
                    Text(Fmt.date(c.date)).font(.caption).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                    Text(c.firm).fontWeight(.medium)
                    Spacer()
                    Text("\(c.fromGrade ?? "–") → \(c.toGrade ?? "–")")
                    if let action = c.action { Text(action).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    static func label(_ score: Double) -> String {
        switch score {
        case ..<1.5: return "Strong buy"
        case ..<2.5: return "Buy"
        case ..<3.5: return "Hold"
        case ..<4.5: return "Sell"
        default: return "Strong sell"
        }
    }
}

// MARK: - News

@MainActor
struct NewsSection: View {
    let model: CompanyViewModel

    var body: some View {
        SectionCard(title: "Company news", subtitle: "Last 30 days") {
            LoadingOrError(state: model.news) { items in
                if items.isEmpty { Text("No recent news.").foregroundStyle(.secondary) }
                ForEach(items.prefix(60)) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        if let url = item.url {
                            Link(item.headline, destination: url).font(.body.weight(.medium))
                        } else {
                            Text(item.headline).font(.body.weight(.medium))
                        }
                        HStack(spacing: 6) {
                            Text(item.source ?? "").fontWeight(.semibold)
                            Text(item.date.formatted(date: .abbreviated, time: .shortened))
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        if let s = item.summary, !s.isEmpty {
                            Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
            }
        }
    }
}

// MARK: - Filings & press releases

@MainActor
struct FilingsSection: View {
    let model: CompanyViewModel
    var onRead: ((Filing) -> Void)? = nil
    @State private var category: FilingCategory? = nil

    var body: some View {
        SectionCard(title: "SEC filings & press releases",
                    subtitle: "Press releases are filed as 8-K exhibits (EX-99.1). Item 2.02 = results, 7.01/8.01 = announcements.") {
            Picker("Category", selection: $category) {
                Text("All").tag(FilingCategory?.none)
                ForEach(FilingCategory.allCases, id: \.self) { Text($0.rawValue).tag(FilingCategory?.some($0)) }
            }
            .frame(maxWidth: 360)
            LoadingOrError(state: model.filings) { filings in
                let shown = filings.filter { category == nil || $0.category == category }
                if shown.isEmpty { Text("No filings in this category.").foregroundStyle(.secondary) }
                ForEach(shown.prefix(80)) { f in
                    HStack(alignment: .firstTextBaseline) {
                        Text(Fmt.date(f.filedAt)).font(.caption).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                        Text(f.form).font(.callout.monospaced().weight(.semibold)).frame(width: 90, alignment: .leading)
                        VStack(alignment: .leading) {
                            Text(f.description ?? f.category.rawValue)
                            if let items = f.items { Text("Items \(items)").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if let onRead, FilingReaderModel.isReadable(f) {
                            Button("Read & explain") { onRead(f) }.font(.caption).buttonStyle(.link)
                        }
                        if let url = f.indexURL { Link("Exhibits", destination: url).font(.caption) }
                        if let url = f.documentURL { Link("Open", destination: url).font(.caption) }
                    }
                    Divider()
                }
            }
        }
    }
}

// MARK: - Ownership

@MainActor
struct OwnershipSection: View {
    let model: CompanyViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(title: "Insider transactions", subtitle: "From Form 4 filings") {
                LoadingOrError(state: model.insiders) { txs in
                    let buys = txs.filter { $0.code == "P" }.reduce(0) { $0 + $1.change }
                    let sells = txs.filter { $0.code == "S" }.reduce(0) { $0 + $1.change }
                    HStack {
                        StatTile(title: "Open-market buys (shares)", value: ParameterUnit.number.format(buys), tint: .green)
                        StatTile(title: "Open-market sales (shares)", value: ParameterUnit.number.format(abs(sells)), tint: .red)
                    }
                    Table(Array(txs.prefix(100))) {
                        TableColumn("Date", value: \.transactionDate).width(90)
                        TableColumn("Insider", value: \.name)
                        TableColumn("Type") { t in Text(t.codeDescription) }
                        TableColumn("Shares") { t in
                            Text(ParameterUnit.number.format(t.change)).foregroundStyle(Color.change(t.change)).monospacedDigit()
                        }
                        TableColumn("Price") { t in Text(Fmt.price(t.price)).monospacedDigit() }
                        TableColumn("Held after") { t in Text(t.sharesAfter.map { ParameterUnit.number.format($0) } ?? "–").monospacedDigit() }
                    }
                    .frame(minHeight: 260)
                }
            }
            SectionCard(title: "Major holders (5%+)", subtitle: "Schedule 13D/13G filings about this company") {
                LoadingOrError(state: model.filings) { filings in
                    let holders = filings.filter { $0.category == .ownership }
                    if holders.isEmpty { Text("No 13D/13G filings in the recent list.").foregroundStyle(.secondary) }
                    ForEach(holders.prefix(20)) { f in
                        HStack {
                            Text(Fmt.date(f.filedAt)).font(.caption).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                            Text(f.form).font(.callout.monospaced())
                            Text(f.description ?? "")
                            Spacer()
                            if let url = f.indexURL { Link("Open", destination: url).font(.caption) }
                        }
                    }
                    Text("Full institutional (13F) holder tables need a premium data plan.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Peers

@MainActor
struct PeersSection: View {
    @Environment(AppState.self) private var state
    let model: CompanyViewModel
    private let columns: [ParameterID] = [.marketCap, .peTTM, .priceToSales, .evToEBITDA, .revenueGrowthYoY,
                                          .operatingMargin, .roe, .debtToEquity, .dividendYield, .return52W]

    var body: some View {
        SectionCard(title: "Peer comparison") {
            LoadingOrError(state: model.peers) { peers in
                let me = CompanyViewModel.PeerRow(ticker: model.ticker, name: model.profile.value?.name ?? model.ticker,
                                                  values: model.metrics.value ?? [:])
                ScrollView(.horizontal) {
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow {
                            Text("Company").gridColumnAlignment(.leading)
                            ForEach(columns) { Text($0.definition.name).font(.caption.weight(.semibold)) }
                        }
                        Divider()
                        ForEach([me] + peers) { p in
                            GridRow {
                                Button(p.ticker) { if p.ticker != model.ticker { state.openCompany(p.ticker) } }
                                    .buttonStyle(.link)
                                    .fontWeight(p.ticker == model.ticker ? .bold : .regular)
                                ForEach(columns) { c in Text(Fmt.param(c, p.values[c.rawValue])).monospacedDigit() }
                            }
                        }
                    }
                    .font(.callout)
                }
            }
        }
    }
}

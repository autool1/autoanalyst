import AutoAnalystCore
import Charts
import SwiftUI

/// DCF with reverse DCF and sensitivity, plus a Black–Scholes options calculator with strategy payoffs.
@MainActor
struct ValuationView: View {
    @Environment(AppState.self) private var state
    let company: CompanyViewModel

    private var v: ValuationModel { company.valuation }
    private var price: Double? { company.quote?.price }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DisclaimerBanner()
            HistoryCard(model: v)
            DCFCard(model: v, price: price)
            OptionsCard(model: v, spot: price)
        }
        .task(id: loadKey) { await v.prepare(company: company, state: state) }
    }

    /// Re-runs `prepare` when the company page finishes loading.
    private var loadKey: String {
        "\(company.financials.value?.count ?? -1)|\(company.metrics.value?.count ?? -1)|\(price ?? 0)"
    }
}

// MARK: - DCF

@MainActor
private struct DCFCard: View {
    @Bindable var model: ValuationModel
    let price: Double?

    var body: some View {
        SectionCard(title: "Discounted cash flow",
                    subtitle: "Two-stage free-cash-flow model. Defaults come from SEC filings and CAPM; every input is yours to change.") {
            if let inputs = model.dcf {
                HStack(alignment: .top, spacing: 24) {
                    inputsColumn(inputs).frame(width: 340)
                    resultsColumn(inputs)
                }
            } else {
                Text(model.dcfNote ?? "Loading company data…").foregroundStyle(.secondary)
            }
        }
    }

    private func binding(_ key: WritableKeyPath<DCFInputs, Double>) -> Binding<Double> {
        Binding(get: { model.dcf?[keyPath: key] ?? 0 }, set: { model.dcf?[keyPath: key] = $0 })
    }

    /// Edits a USD amount in millions.
    private func millions(_ key: WritableKeyPath<DCFInputs, Double>) -> Binding<Double> {
        Binding(get: { (model.dcf?[keyPath: key] ?? 0) / 1e6 }, set: { model.dcf?[keyPath: key] = $0 * 1e6 })
    }

    @ViewBuilder private func inputsColumn(_ i: DCFInputs) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Starting FCF ($M)") {
                TextField("", value: millions(\.baseFCF), format: .number.precision(.fractionLength(0...1))).frame(width: 110)
            }
            LabeledContent("Net cash ($M)") {
                TextField("", value: millions(\.netCash), format: .number.precision(.fractionLength(0...1))).frame(width: 110)
            }
            LabeledContent("Diluted shares (M)") {
                TextField("", value: millions(\.sharesOutstanding), format: .number.precision(.fractionLength(0...2))).frame(width: 110)
            }
            sliderRow("Growth, years 1–5", binding(\.growthStage1), -10...40, 0.5)
            sliderRow(i.fade ? "Fading to, year 10" : "Growth, years 6–10", binding(\.growthStage2), -5...20, 0.5)
            Toggle("Fade growth linearly in years 6–10", isOn: Binding(get: { model.dcf?.fade ?? true }, set: { model.dcf?.fade = $0 }))
                .font(.callout)
            sliderRow("Terminal growth", binding(\.terminalGrowth), 0...5, 0.25)
            sliderRow("Discount rate", binding(\.discountRate), 5...18, 0.25)
            if let rf = model.riskFree10Y {
                Text("CAPM hint: 10Y Treasury \(String(format: "%.2f", rf))% + beta × 5% equity risk premium.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let note = model.dcfNote { Text(note).font(.caption).foregroundStyle(.orange) }
            Button("Reset to defaults") { model.resetDCF() }
        }
    }

    private func sliderRow(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(String(format: "%.2f%%", value.wrappedValue)).monospacedDigit().font(.callout)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    @ViewBuilder private func resultsColumn(_ i: DCFInputs) -> some View {
        switch Result(catching: { try DCF.run(i) }) {
        case .failure(let e):
            Label(e.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .success(let r):
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    StatTile(title: "Value per share", value: Fmt.price(r.valuePerShare))
                    StatTile(title: "Price", value: Fmt.price(price))
                    StatTile(title: "Upside / downside", value: Fmt.percent(price.flatMap { r.upside(price: $0) }),
                             tint: Fmt.change(price.flatMap { r.upside(price: $0) }))
                    StatTile(title: "From terminal value", value: String(format: "%.0f%%", r.terminalShare * 100),
                             tint: r.terminalShare > 0.75 ? Color.orange : Color.primary)
                }
                reverseDCF(i)
                Chart(r.years) { y in
                    BarMark(x: .value("Year", y.year), y: .value("Present value", y.presentValue / 1e6))
                        .foregroundStyle(Color.accentColor.opacity(0.7))
                    LineMark(x: .value("Year", y.year), y: .value("FCF", y.fcf / 1e6))
                        .foregroundStyle(.secondary)
                        .symbol(.circle)
                }
                .chartYAxisLabel("$M (bars: present value · line: FCF)")
                .frame(height: 170)
                sensitivity(i)
            }
        }
    }

    @ViewBuilder private func reverseDCF(_ i: DCFInputs) -> some View {
        if let p = price {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reverse DCF — what today's price implies").font(.caption.weight(.semibold))
                if let g = DCF.impliedStage1Growth(i, price: p) {
                    Text("At a \(String(format: "%.2f", i.discountRate))% discount rate, \(Fmt.price(p)) implies FCF growth of **\(String(format: "%.1f", g))% a year** for five years, then fading to \(String(format: "%.1f", i.growthStage2))%.")
                        .font(.callout)
                } else {
                    Text("No growth rate between −50% and 100% justifies the current price with these other inputs.").font(.callout)
                }
                if let r = DCF.impliedDiscountRate(i, price: p) {
                    Text("With your growth path, buying at \(Fmt.price(p)) implies an annual return of **\(String(format: "%.1f", r))%**.")
                        .font(.callout)
                }
            }
        }
    }

    @ViewBuilder private func sensitivity(_ i: DCFInputs) -> some View {
        let rates = [-1.0, -0.5, 0, 0.5, 1].map { i.discountRate + $0 }
        let growths = [-1.0, -0.5, 0, 0.5, 1].map { max(0, i.terminalGrowth + $0) }
        let grid = DCF.sensitivity(i, discountRates: rates, terminalGrowths: growths)
        VStack(alignment: .leading, spacing: 4) {
            Text("Sensitivity: value per share (rows: discount rate · columns: terminal growth)").font(.caption.weight(.semibold))
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("")
                    ForEach(growths.indices, id: \.self) { c in
                        Text(String(format: "%.2f%%", growths[c])).font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(rates.indices, id: \.self) { rIdx in
                    GridRow {
                        Text(String(format: "%.2f%%", rates[rIdx])).font(.caption).foregroundStyle(.secondary)
                        ForEach(growths.indices, id: \.self) { c in
                            cell(grid[rIdx][c], highlight: rIdx == 2 && c == 2)
                        }
                    }
                }
            }
        }
    }

    private func cell(_ value: Double?, highlight: Bool) -> some View {
        let color: Color = {
            guard let value, let p = price, p > 0 else { return .primary }
            return value >= p ? .green : .red
        }()
        return Text(value.map { Fmt.price($0) } ?? "—")
            .font(.callout.monospacedDigit().weight(highlight ? .bold : .regular))
            .foregroundStyle(color)
    }
}

// MARK: - Options

@MainActor
private struct OptionsCard: View {
    @Bindable var model: ValuationModel
    let spot: Double?

    var body: some View {
        SectionCard(title: "Options calculator",
                    subtitle: "Black–Scholes with continuous dividend yield. Free data has no option chains: enter the contract, and optionally its market price to get implied volatility.") {
            if let s = spot, s > 0 {
                HStack(alignment: .top, spacing: 24) {
                    inputs(spot: s).frame(width: 340)
                    results(spot: s)
                }
                Divider()
                StrategySection(model: model, spot: s)
            } else {
                Text("Needs a current price.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func inputs(spot: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Type", selection: $model.optionKind) {
                ForEach(OptionKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            LabeledContent("Spot") { Text(Fmt.price(spot)).monospacedDigit() }
            LabeledContent("Strike") {
                TextField("", value: $model.strike, format: .number.precision(.fractionLength(0...2))).frame(width: 100)
            }
            row("Days to expiry", value: $model.daysToExpiry, range: 1...1_095, step: 1, format: "%.0f")
            row("Volatility (%)", value: $model.volatilityPct, range: 5...200, step: 0.5, format: "%.1f")
            if let hv = model.historicalVol {
                Text("Historical volatility (63 trading days): \(String(format: "%.1f", hv * 100))%")
                    .font(.caption).foregroundStyle(.secondary)
            }
            row("Risk-free rate (%)", value: $model.ratePct, range: 0...10, step: 0.05, format: "%.2f")
            if let source = model.shortRateSource {
                Text("Default: \(source).").font(.caption).foregroundStyle(.secondary)
            }
            row("Dividend yield (%)", value: $model.dividendPct, range: 0...10, step: 0.05, format: "%.2f")
        }
    }

    private func row(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(String(format: format, value.wrappedValue)).monospacedDigit().font(.callout)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    @ViewBuilder private func results(spot: Double) -> some View {
        let inputs = model.optionInputs(spot: spot)
        let g = BlackScholes.evaluate(model.optionKind, inputs)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                StatTile(title: "Model price", value: Fmt.price(g.price))
                StatTile(title: "Per contract (×100)", value: Fmt.price(g.price * 100))
                StatTile(title: "Prob. finishing ITM", value: String(format: "%.0f%%", g.probabilityITM * 100))
            }
            HStack(spacing: 12) {
                StatTile(title: "Delta", value: String(format: "%.3f", g.delta))
                StatTile(title: "Gamma", value: String(format: "%.4f", g.gamma))
                StatTile(title: "Vega (per 1 vol pt)", value: String(format: "%.3f", g.vega))
                StatTile(title: "Theta (per day)", value: String(format: "%.3f", g.theta))
                StatTile(title: "Rho (per 1 pt)", value: String(format: "%.3f", g.rho))
            }
            HStack {
                Text("Market premium")
                TextField("e.g. 4.35", text: $model.marketPremium).frame(width: 90)
                if let premium = Double(model.marketPremium.replacingOccurrences(of: ",", with: ".")) {
                    if let iv = BlackScholes.impliedVolatility(model.optionKind, premium: premium, inputs) {
                        Text("Implied volatility **\(String(format: "%.1f", iv * 100))%**")
                        if let hv = model.historicalVol {
                            Text(iv > hv ? "(above historical: options look rich)" : "(below historical: options look cheap)")
                                .foregroundStyle(.secondary)
                        }
                        Button("Use") { model.volatilityPct = (iv * 1000).rounded() / 10 }
                    } else {
                        Text("Outside no-arbitrage bounds").foregroundStyle(.orange)
                    }
                }
            }
            .font(.callout)
            Text("Risk-neutral probabilities assume the volatility above and no drift; they are not forecasts.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct StrategySection: View {
    @Bindable var model: ValuationModel
    let spot: Double

    var body: some View {
        let curve = Payoff.curve(model.legs, around: spot)
        let breakevens = Payoff.breakevens(curve)
        let net = Payoff.netDebit(model.legs)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Strategy payoff at expiry").font(.headline)
                Picker("", selection: $model.strategy) {
                    ForEach(OptionStrategy.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(width: 220)
                Button("Re-price legs") { model.rebuildStrategy(spot: spot) }
                Spacer()
            }
            .onChange(of: model.strategy) { _, _ in model.rebuildStrategy(spot: spot) }

            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach($model.legs) { $leg in
                        HStack {
                            Text(leg.quantity >= 0 ? "Long" : "Short").frame(width: 44, alignment: .leading)
                            TextField("Qty", value: $leg.quantity, format: .number).frame(width: 50)
                            Text(leg.instrument.rawValue).frame(width: 40, alignment: .leading)
                            if leg.instrument != .stock {
                                Text("K")
                                TextField("Strike", value: $leg.strike, format: .number.precision(.fractionLength(0...2))).frame(width: 70)
                            }
                            Text(leg.instrument == .stock ? "Entry" : "Premium")
                            TextField("Premium", value: $leg.premium, format: .number.precision(.fractionLength(2))).frame(width: 70)
                        }
                        .font(.callout)
                    }
                    Text("Option quantities are contracts (100 shares); stock quantity is shares. Premiums default to the model price.")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent(net >= 0 ? "Net debit" : "Net credit") { Text(Fmt.price(abs(net))).monospacedDigit() }
                    LabeledContent("Breakeven") {
                        Text(breakevens.isEmpty ? "—" : breakevens.map { Fmt.price($0) }.joined(separator: ", ")).monospacedDigit()
                    }
                    LabeledContent("Best in ±40% range") { Text(Fmt.price(curve.map(\.profit).max())).monospacedDigit() }
                    LabeledContent("Worst in ±40% range") { Text(Fmt.price(curve.map(\.profit).min())).monospacedDigit() }
                }
                .frame(width: 380)

                Chart {
                    ForEach(curve) { p in
                        LineMark(x: .value("Price at expiry", p.price), y: .value("Profit", p.profit))
                            .foregroundStyle(Color.accentColor)
                    }
                    RuleMark(y: .value("Zero", 0)).foregroundStyle(.secondary)
                    RuleMark(x: .value("Spot", spot))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top) { Text("spot").font(.caption2).foregroundStyle(.secondary) }
                }
                .chartXAxisLabel("Underlying price at expiry")
                .chartYAxisLabel("Profit / loss ($)")
                .frame(minWidth: 320, minHeight: 220)
            }
        }
    }
}

// MARK: - Valuation vs its own history

@MainActor
private struct HistoryCard: View {
    let model: ValuationModel
    @State private var selected: HistoricalMultiple = .pe

    var body: some View {
        SectionCard(title: "Valuation vs its own history",
                    subtitle: "Monthly multiples from SEC annual reports (assumed public ~75 days after a December year-end) and daily prices.") {
            switch model.multiples {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity, minHeight: 60)
            case .failed(let m):
                Label(m, systemImage: "info.circle").foregroundStyle(.secondary)
            case .loaded(let all):
                tiles(all)
                if let h = all.first(where: { $0.multiple == selected }) ?? all.first {
                    chart(h)
                    Text(h.multiple.help).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func tiles(_ all: [MultipleHistory]) -> some View {
        HStack(spacing: 10) {
            ForEach(all) { h in
                Button {
                    selected = h.multiple
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(h.multiple.rawValue).font(.caption.weight(.semibold))
                        Text(h.current.map(h.multiple.format) ?? "–").font(.title3.monospacedDigit())
                        Text("median \(h.multiple.format(h.median))").font(.caption2).foregroundStyle(.secondary)
                        if let c = h.cheapness {
                            Text(c >= 60 ? "cheap vs history" : (c <= 40 ? "rich vs history" : "mid-range"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(c >= 60 ? Color.green : (c <= 40 ? Color.orange : Color.secondary))
                        }
                    }
                    .padding(8)
                    .frame(minWidth: 96, alignment: .leading)
                    .background((h.multiple == selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.07)),
                                in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func chart(_ h: MultipleHistory) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let v = h.verdict { Text(v).font(.callout.weight(.medium)) }
            Chart {
                RectangleMark(xStart: .value("Start", h.points.first?.date ?? Date()), xEnd: .value("End", h.points.last?.date ?? Date()),
                              yStart: .value("p25", h.p25), yEnd: .value("p75", h.p75))
                    .foregroundStyle(Color.accentColor.opacity(0.08))
                RuleMark(y: .value("Median", h.median))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading) { Text("median").font(.caption2).foregroundStyle(.secondary) }
                ForEach(h.points) { p in
                    LineMark(x: .value("Date", p.date), y: .value(h.multiple.rawValue, Swift.min(p.value, h.max * 1.5)))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 200)
            Text("Shaded band: middle 50% of the history. Extreme values are clipped for readability.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

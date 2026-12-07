import AutoAnalystCore
import Foundation
import Observation

/// DCF / reverse-DCF and options calculator state for one company.
@MainActor
@Observable
final class ValuationModel {
    let ticker: String
    var dcf: DCFInputs?
    var dcfDefaults: DCFInputs?
    var dcfNote: String?
    var riskFree10Y: Double?
    var shortRate: Double?
    var shortRateSource: String?
    var historicalVol: Double?
    var multiples: Loadable<[MultipleHistory]> = .idle
    var prepared = false

    // Options
    var optionKind: OptionKind = .call
    var strike: Double = 0
    var daysToExpiry: Double = 45
    var volatilityPct: Double = 30
    var ratePct: Double = 4
    var dividendPct: Double = 0
    var marketPremium: String = ""
    var strategy: OptionStrategy = .longCall
    var legs: [OptionLeg] = []

    init(ticker: String) { self.ticker = ticker }

    /// Fills defaults once the company page has loaded financials and metrics.
    func prepare(company: CompanyViewModel, state: AppState) async {
        guard !prepared else { return }
        // Wait for the company page's own loads to settle.
        if case .loading = company.financials { return }
        if case .loading = company.metrics { return }
        if case .idle = company.financials { return }
        prepared = true
        let macro = state.macro, prices = state.prices, t = ticker
        async let ten = Self.attempt { try await macro.latest(.treasury10Y) }
        async let bill = Self.attempt { try await macro.latest(.treasury3M) }
        async let ff = Self.attempt { try await macro.latest(.fedFunds) }
        async let bars = Self.attempt { try await prices.history(t, from: Date().addingTimeInterval(-3_660 * 86_400), to: Date()) }
        riskFree10Y = (await ten)?.value
        let billRate = (await bill)?.value, fedFunds = (await ff)?.value
        shortRate = billRate ?? fedFunds
        shortRateSource = billRate != nil ? "3-month Treasury bill (FRED)" : (fedFunds != nil ? "effective fed funds rate (FRED)" : nil)
        let priceBars = await bars ?? []
        historicalVol = BlackScholes.historicalVolatility(priceBars, window: 63)
        let history = ValuationHistory.compute(financials: company.financials.value ?? [], bars: priceBars)
        multiples = history.isEmpty
            ? .failed("Not enough SEC annual data or price history to build valuation history.")
            : .loaded(history)

        let price = company.quote?.price
        let metrics = company.metrics.value ?? [:]
        let mc = company.profile.value?.marketCapMillions.map { $0 * 1e6 }
        if let fin = company.financials.value,
           let d = DCF.defaults(financials: fin, marketCapUSD: mc, price: price, metrics: metrics, riskFree: riskFree10Y) {
            dcf = d
            dcfDefaults = d
            dcfNote = d.baseFCF <= 0
                ? "Free cash flow is negative, so a cash-flow DCF says little here; try a normalised FCF you believe in."
                : nil
        } else {
            dcfNote = "No SEC cash-flow data for this company (common for foreign filers and funds). Enter inputs manually."
            if let mc, let price, price > 0 {
                let d = DCFInputs(baseFCF: mc * 0.04, growthStage1: 6, growthStage2: 3, sharesOutstanding: mc / price)
                dcf = d
                dcfDefaults = d
            }
        }

        if let p = price {
            strike = OptionStrategy.roundStrike(p)
        }
        if let hv = historicalVol { volatilityPct = (hv * 1000).rounded() / 10 }
        if let r = shortRate { ratePct = r }
        dividendPct = metrics[ParameterID.dividendYield.rawValue] ?? 0
        rebuildStrategy(spot: price)
    }

    func resetDCF() { dcf = dcfDefaults }

    func optionInputs(spot: Double) -> OptionInputs {
        OptionInputs(spot: spot, strike: strike, years: daysToExpiry / 365, volatility: volatilityPct / 100,
                     rate: log(1 + ratePct / 100), dividendYield: dividendPct / 100)
    }

    func rebuildStrategy(spot: Double?) {
        guard let s = spot, s > 0 else { legs = []; return }
        legs = strategy.legs(spot: s, years: daysToExpiry / 365, volatility: volatilityPct / 100,
                             rate: log(1 + ratePct / 100), dividendYield: dividendPct / 100)
    }

    nonisolated static func attempt<T>(_ work: @escaping @Sendable () async throws -> T) async -> T? {
        try? await work()
    }
}

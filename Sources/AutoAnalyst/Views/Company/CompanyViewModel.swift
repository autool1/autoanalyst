import AutoAnalystCore
import Foundation
import Observation

/// Loads every section of the company page independently so one failure (or a premium-only
/// endpoint) never blanks the whole page.
@MainActor
@Observable
final class CompanyViewModel {
    let ticker: String
    var profile: Loadable<CompanyProfile> = .idle
    var quote: Quote?
    var metrics: Loadable<[String: Double]> = .idle
    var history: Loadable<[PriceBar]> = .idle
    var chartRange: ChartRange = .oneYear
    var news: Loadable<[NewsItem]> = .idle
    var analysts: Loadable<AnalystSummary> = .idle
    var filings: Loadable<[Filing]> = .idle
    var financials: Loadable<[AnnualFinancials]> = .idle
    var insiders: Loadable<[InsiderTransaction]> = .idle
    var peers: Loadable<[PeerRow]> = .idle

    struct PeerRow: Identifiable, Hashable {
        let ticker: String
        let name: String
        let values: [String: Double]
        var id: String { ticker }
    }

    /// Lives here so the reader keeps its filing and conversation when switching tabs.
    let reader: FilingReaderModel
    let valuation: ValuationModel

    init(ticker: String) {
        self.ticker = ticker
        self.reader = FilingReaderModel(ticker: ticker)
        self.valuation = ValuationModel(ticker: ticker)
    }

    func loadAll(_ state: AppState) async {
        let market = state.market, filingsProvider = state.filings, t = ticker
        profile = .loading; metrics = .loading; news = .loading; analysts = .loading
        filings = .loading; financials = .loading; insiders = .loading; peers = .loading

        async let p = Self.capture { try await market.profile(t) }
        async let q = Self.capture { try await market.quote(t) }
        async let raw = Self.capture { try await market.rawMetrics(t) }
        async let n = Self.capture { try await market.news(t, days: 30) }
        async let a = Self.capture { try await market.analystSummary(t) }
        async let f = Self.capture { try await filingsProvider.filings(t, limit: 200) }
        async let fin = Self.capture { try await filingsProvider.annualFinancials(t) }
        async let ins = Self.capture { try await market.insiderTransactions(t) }

        profile = await p
        quote = (await q).value
        let rawResult = await raw
        let finResult = await fin
        financials = finResult
        switch rawResult {
        case .loaded(let rawValues):
            var values = ParameterRegistry.normalize(finnhubMetrics: rawValues, price: quote?.price)
            if let years = finResult.value {
                let mc = profile.value?.marketCapMillions.map { $0 * 1_000_000 }
                values.merge(FundamentalsCalculator.derivedValues(years, marketCapUSD: mc)) { current, _ in current }
            }
            // Values only the SEC syncs compute (13F institutional and Form 4 insider ownership).
            if let synced = state.universe.first(where: { $0.ticker == t })?.values {
                values.merge(synced.filter { ParameterID(rawValue: $0.key)?.definition.source.isFromSync == true }) { current, _ in current }
            }
            metrics = .loaded(values)
        case .failed(let message):
            metrics = .failed(message)
        default:
            break
        }
        news = await n
        analysts = await a
        filings = await f
        insiders = await ins
        await loadHistory(state)
        await loadPeers(state)
    }

    func loadHistory(_ state: AppState) async {
        history = .loading
        let prices = state.prices, start = chartRange.startDate(), t = ticker
        history = await Self.capture { try await prices.history(t, from: start, to: Date()) }
    }

    func loadPeers(_ state: AppState) async {
        let market = state.market, t = ticker
        guard case .loaded(let tickers) = await Self.capture({ try await market.peers(t) }) else {
            peers = .failed("Peers unavailable.")
            return
        }
        var rows: [PeerRow] = []
        for peer in tickers.prefix(6) {
            // Prefer the cached universe to save API calls.
            if let e = state.universe.first(where: { $0.ticker == peer }) {
                rows.append(PeerRow(ticker: peer, name: e.name, values: e.values))
            } else if let rawValues = try? await market.rawMetrics(peer) {
                let name = (try? await market.profile(peer))?.name ?? peer
                rows.append(PeerRow(ticker: peer, name: name,
                                    values: ParameterRegistry.normalize(finnhubMetrics: rawValues, price: nil)))
            }
        }
        peers = .loaded(rows)
    }

    nonisolated static func capture<T>(_ work: @escaping @Sendable () async throws -> T) async -> Loadable<T> {
        do { return .loaded(try await work()) } catch { return .failed(error.localizedDescription) }
    }
}

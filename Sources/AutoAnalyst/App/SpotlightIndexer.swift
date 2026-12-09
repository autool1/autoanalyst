import AutoAnalystCore
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Puts the watchlist, saved hypotheses and notes into Spotlight. Each item's identifier is an
/// `autoanalyst://` link, so choosing a result opens the right place in the app.
@MainActor
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()
    static let domain = "app.autoanalyst.research"
    private var pending: Task<Void, Never>?

    /// Re-indexes a moment after the last change (edits come in bursts).
    func schedule(_ state: AppState) {
        // Spotlight needs a real app bundle; `swift run` has none.
        guard !SnapshotMode.isActive, Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        pending?.cancel()
        let items = Self.items(watchlist: state.watchlist, universe: state.universe, hypotheses: state.hypotheses, notes: state.notes)
        pending = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            let index = CSSearchableIndex.default()
            try? await index.deleteSearchableItems(withDomainIdentifiers: [Self.domain])
            try? await index.indexSearchableItems(items)
        }
    }

    static func items(watchlist: [String], universe: [UniverseEntry], hypotheses: [SavedHypothesis], notes: [String: String]) -> [CSSearchableItem] {
        var out: [CSSearchableItem] = []
        func item(_ link: AppLink, title: String, description: String, keywords: [String]) -> CSSearchableItem {
            let a = CSSearchableItemAttributeSet(contentType: .text)
            a.title = title
            a.contentDescription = description
            a.keywords = keywords + ["AutoAnalyst"]
            return CSSearchableItem(uniqueIdentifier: link.url.absoluteString, domainIdentifier: domain, attributeSet: a)
        }
        let names = Dictionary(universe.map { ($0.ticker, $0) }, uniquingKeysWith: { a, _ in a })
        for t in Set(watchlist + hypotheses.map(\.input.ticker)).sorted() {
            let e = names[t]
            let name = e?.name ?? hypotheses.first { $0.input.ticker == t }?.context.profile.name ?? t
            out.append(item(.company(t), title: "\(t) — \(name)",
                            description: [e?.sector, watchlist.contains(t) ? "On your watchlist" : nil].compactMap { $0 }.joined(separator: " · "),
                            keywords: [t, name]))
        }
        for h in hypotheses {
            out.append(item(.hypothesis(h.id), title: "Hypothesis: \(h.title)",
                            description: h.projection?.summary ?? h.input.thesis, keywords: [h.input.ticker, "hypothesis", "thesis"]))
        }
        for (t, text) in notes where !text.isEmpty {
            out.append(item(.notes(t), title: "Notes: \(t)", description: String(text.prefix(300)), keywords: [t, "notes"]))
        }
        return out
    }
}

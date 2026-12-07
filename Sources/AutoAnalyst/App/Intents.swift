import AppIntents
import AppKit
import AutoAnalystCore
import Foundation

// Shortcuts actions. Each one that needs the app opens an `autoanalyst://` link, which the running
// app handles exactly like a Spotlight result or a link from elsewhere.

@MainActor
private func open(_ link: AppLink) {
    NSWorkspace.shared.open(link.url)
}

struct AskAutoAnalystIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask AutoAnalyst"
    static let description = IntentDescription("Asks AutoAnalyst's research assistant a question. The answer appears in the app.")
    static let openAppWhenRun = true

    @Parameter(title: "Question", inputOptions: String.IntentInputOptions(multiline: true))
    var question: String

    @MainActor
    func perform() async throws -> some IntentResult {
        open(.ask(question))
        return .result()
    }
}

struct OpenCompanyIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Company"
    static let description = IntentDescription("Opens a company's page in AutoAnalyst.")
    static let openAppWhenRun = true

    @Parameter(title: "Ticker")
    var ticker: String

    @MainActor
    func perform() async throws -> some IntentResult {
        open(.company(ticker.trimmingCharacters(in: .whitespaces).uppercased()))
        return .result()
    }
}

struct AddToWatchlistIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Watchlist"
    static let description = IntentDescription("Adds a ticker to your AutoAnalyst watchlist.")
    static let openAppWhenRun = true

    @Parameter(title: "Ticker")
    var ticker: String

    @MainActor
    func perform() async throws -> some IntentResult {
        open(.addToWatchlist(ticker.trimmingCharacters(in: .whitespaces).uppercased()))
        return .result()
    }
}

/// Returns the latest daily brief as text, without opening the app (e.g. to read it aloud or send it).
struct GetDailyBriefIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Today's Brief"
    static let description = IntentDescription("Returns AutoAnalyst's latest daily brief as text.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let briefs = await JSONStore().load([DailyBrief].self, from: StoreFiles.briefs) ?? []
        guard let latest = briefs.max(by: { $0.date < $1.date }) else {
            return .result(value: "No daily brief yet. AutoAnalyst writes one each morning when it's open and has a Claude key.")
        }
        return .result(value: "Brief from \(latest.date.formatted(date: .abbreviated, time: .shortened)):\n\n\(latest.markdown)")
    }
}

struct AutoAnalystShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GetDailyBriefIntent(), phrases: ["Get my \(.applicationName) brief", "\(.applicationName) brief"],
                    shortTitle: "Today's Brief", systemImageName: "sun.max")
        AppShortcut(intent: AskAutoAnalystIntent(), phrases: ["Ask \(.applicationName)"],
                    shortTitle: "Ask AutoAnalyst", systemImageName: "sparkles")
        AppShortcut(intent: OpenCompanyIntent(), phrases: ["Open a company in \(.applicationName)"],
                    shortTitle: "Open Company", systemImageName: "building.2")
        AppShortcut(intent: AddToWatchlistIntent(), phrases: ["Add to my \(.applicationName) watchlist"],
                    shortTitle: "Add to Watchlist", systemImageName: "star")
    }
}

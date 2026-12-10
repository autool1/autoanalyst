import AppKit
import AutoAnalystCore
import Foundation
import SwiftUI

/// Screenshot mode, for CI and for checking the UI without clicking through it:
///
///     AUTOANALYST_DATA_DIR=$(mktemp -d) AutoAnalyst.app/Contents/MacOS/AutoAnalyst --snapshots <folder>
///
/// Uses demo data seeded into the separate data folder, keeps API keys in memory (the Keychain is never
/// touched), starts no monitor, updater or Spotlight indexing, renders every screen in an invisible
/// window, writes one PNG per screen and quits. It refuses to run without AUTOANALYST_DATA_DIR, so it can
/// never read or change real data.
enum SnapshotMode {
    static let requested = ProcessInfo.processInfo.arguments.contains("--snapshots")

    static let outputDirectory: URL? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--snapshots"), i + 1 < args.count,
              let data = ProcessInfo.processInfo.environment["AUTOANALYST_DATA_DIR"], !data.isEmpty else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }()

    static var isActive: Bool { outputDirectory != nil }
}

@MainActor
enum SnapshotRunner {
    /// Seconds to let each screen load its (demo) data before capturing it.
    static let settle: UInt64 = 3

    static func run(_ state: AppState) async {
        guard let out = SnapshotMode.outputDirectory else { return }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let window = await mainWindow() else {
            let found = NSApplication.shared.windows.map { "\($0.identifier?.rawValue ?? "-") '\($0.title)'" }.joined(separator: ", ")
            FileHandle.standardError.write(Data("snapshots: no main window (windows: \(found))\n".utf8))
            exit(1)
        }
        // Dark mode, so screenshots look the same wherever they're made.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        // Invisible on someone's Mac; visible on a CI machine (nobody to disturb), where the translucent
        // sidebar otherwise renders blank because nothing is drawn behind an invisible window.
        window.alphaValue = ProcessInfo.processInfo.environment["CI"] == "true" ? 1 : 0
        window.ignoresMouseEvents = true
        window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 1000), display: true)

        var scenes: [(String, () -> Void)] = SidebarItem.allCases.enumerated().map { i, item in
            (String(format: "%02d-%@", i + 1, slug(item.rawValue)), { state.selection = item })
        }
        if let t = state.watchlist.first {
            scenes.append(("90-company-\(t.lowercased())", { state.selection = .search; state.openCompany(t) }))
            for (i, mode) in ["Guidance", "Dependencies & obligations", "Proxy"].enumerated() {
                scenes.append(("9\(i + 1)-company-\(slug(mode))", {
                    state.selection = .search
                    state.path = NavigationPath()
                    state.companyTabRequest = "Filing reader"
                    state.readerModeRequest = mode
                    state.openCompany(t)
                }))
            }
        }
        if let t = state.watchlist.first {
            // Last: it leaves a sheet open.
            scenes.append(("99-research-report", {
                state.selection = .search
                state.path = NavigationPath()
                state.reportRequest = t
                state.openCompany(t)
            }))
        }
        var written: [String] = []
        for (name, show) in scenes {
            // Company pages are long: a taller window shows the section below the price chart.
            let tall = name.hasPrefix("9") && name != scenes.first(where: { $0.0.hasPrefix("90") })?.0 && name != "99-research-report"
            window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: tall ? 2100 : 1000), display: true)
            show()
            try? await Task.sleep(nanoseconds: settle * 1_000_000_000)
            let file = out.appendingPathComponent(name + ".png")
            // A sheet is its own window: capture it when one is showing.
            if capture(window.attachedSheet ?? window, to: file) { written.append(file.lastPathComponent) }
            // Long pages: also the whole scrolled content (the window can't be taller than the screen).
            let full = out.appendingPathComponent(name + "-full.png")
            if window.attachedSheet == nil, captureScrollContent(window, to: full) { written.append(full.lastPathComponent) }
        }
        print("snapshots: \(scenes.count) screens, \(written.count) images in \(out.path)")
        fflush(stdout)
        // Exit directly: an open sheet would block a normal quit, and there's nothing to save.
        exit(0)
    }

    static func slug(_ s: String) -> String {
        s.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
    }

    static func mainWindow() async -> NSWindow? {
        for _ in 0..<50 {
            // The WindowGroup("…", id: "main") window; SwiftUI titles it after the current screen.
            if let w = NSApplication.shared.windows.first(where: { ($0.identifier?.rawValue ?? "").hasPrefix("main") && $0.contentView != nil }) {
                return w
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// Draws the main scroll view's entire document (not just the visible part) into a PNG.
    static func captureScrollContent(_ window: NSWindow, to url: URL) -> Bool {
        func scrollViews(_ v: NSView) -> [NSScrollView] {
            (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(scrollViews)
        }
        guard let root = window.contentView,
              let scroll = scrollViews(root).filter({ ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height + 10 })
                .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let doc = scroll.documentView else { return false }
        doc.layoutSubtreeIfNeeded()
        let bounds = doc.bounds
        guard bounds.height > 0, let rep = doc.bitmapImageRepForCachingDisplay(in: bounds) else { return false }
        doc.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }

    /// Draws the window's view hierarchy (title bar and toolbar included) into a PNG.
    static func capture(_ window: NSWindow, to url: URL) -> Bool {
        guard let view = window.contentView?.superview ?? window.contentView else { return false }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }

    // MARK: Sample data

    /// Fills the (separate) data folder with a small, realistic-looking research setup.
    static func seed() async {
        let store = JSONStore()
        let demo = DemoProvider()
        let universe = DemoProvider.universe()
        // One company from each of six sectors, so sector and factor charts have something to show.
        var seen = Set<String>()
        let tickers = Array(universe.filter { seen.insert($0.sector ?? "").inserted }.prefix(6).map(\.ticker))
        let now = Date()
        func daysAgo(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
        var prices: [String: Double] = [:]
        for t in tickers { prices[t] = (try? await demo.quote(t))?.price ?? 50 }

        try? await store.save(tickers, to: StoreFiles.watchlist)
        if let t = tickers.first {
            try? await store.save([t: "## Why I'm watching\n\nMargins have expanded three years running. Check whether pricing holds next quarter."],
                                  to: StoreFiles.notes)
        }

        // Paper portfolio: four positions held ~200 days, one added 60 days ago.
        var portfolio = PaperPortfolio(name: "Paper portfolio", cash: 5_000)
        for (i, t) in tickers.prefix(4).enumerated() {
            let p = prices[t] ?? 50
            portfolio.positions.append(PaperPosition(ticker: t, shares: (Double(10 * (i + 1)) * 100 / p).rounded(), cost: p * [0.8, 1.1, 0.95, 1.2][i % 4],
                                                     addedAt: daysAgo(200)))
        }
        portfolio.snapshots = PaperPortfolio.seed(positions: portfolio.positions, cash: portfolio.cash)
        if tickers.count > 4 {
            portfolio.positions.append(PaperPosition(ticker: tickers[4], shares: 25, cost: prices[tickers[4]], addedAt: daysAgo(60)))
            portfolio.snapshots.append(HoldingsSnapshot(date: daysAgo(60), shares: portfolio.currentHoldings, cash: portfolio.cash))
        }
        try? await store.save(portfolio, to: StoreFiles.portfolio)

        // Two hypotheses: one past its horizon (for the scorecard), one in progress with kill criteria.
        func hypothesis(_ t: String, created: Date, months: Int, killCriteria: [KillCriterion]) -> SavedHypothesis {
            let price = (prices[t] ?? 50) * 0.92
            let s = { (n: String, p: Double, k: Double) in
                Scenario(name: n, probability: p, priceTarget: price * k, revenueCAGR: 6, operatingMargin: 18, eps: price * k / 20,
                         valuationMultiple: 20, multipleType: "P/E", narrative: "\(n.capitalized) case: margins \(k > 1 ? "expand" : "compress").")
            }
            let projection = Projection(summary: "Pricing power lets margins expand while volumes hold.", currentPrice: price, horizonMonths: months,
                                        scenarios: [s("bear", 25, 0.8), s("base", 50, 1.15), s("bull", 25, 1.4)], expectedPrice: price * 1.125,
                                        sensitivities: [], keyDrivers: ["Pricing", "Input costs"], risks: ["Competition"],
                                        invalidationSignals: ["Gross margin falls"], signposts: ["Next quarter's margin"], dataGaps: [],
                                        confidence: "medium", confidenceRationale: "Three years of history")
            let entry = universe.first { $0.ticker == t }
            let context = CompanyContext(profile: CompanyProfile(ticker: t, name: entry?.name ?? t, sector: entry?.sector), price: price,
                                         asOf: created, metrics: entry?.values ?? [:], financials: [], headlines: [], analyst: nil)
            return SavedHypothesis(title: "\(t): margins keep expanding", createdAt: created,
                                   input: HypothesisInput(ticker: t, thesis: "Pricing power lets margins expand.", horizon: .oneYear),
                                   context: context, projection: projection, conversation: [], model: "sample",
                                   checkIns: [CheckIn(date: created.addingTimeInterval(90 * 86_400), price: price * 1.05, note: "Margins up again.")],
                                   killCriteria: killCriteria)
        }
        var hypotheses: [SavedHypothesis] = []
        if tickers.count > 1 {
            hypotheses.append(hypothesis(tickers[1], created: daysAgo(60), months: 12, killCriteria: [
                KillCriterion(metric: "grossMargin", comparison: .below, threshold: 30, note: "Pricing power gone"),
                KillCriterion(metric: KillCriterion.priceKey, comparison: .below, threshold: (prices[tickers[1]] ?? 50) * 0.7),
            ]))
            hypotheses.append(hypothesis(tickers[0], created: daysAgo(400), months: 12, killCriteria: []))
        }
        try? await store.save(hypotheses, to: StoreFiles.hypotheses)

        try? await store.save([
            AlertEvent(date: daysAgo(0.1), ruleID: nil, ticker: tickers.first, title: "\(tickers.first ?? "") up 6.2% today", body: "Price \(String(format: "%.2f", prices[tickers.first ?? ""] ?? 0))."),
            AlertEvent(date: daysAgo(1), ruleID: nil, ticker: tickers.last, title: "\(tickers.last ?? "") filed a 10-Q", body: "Quarterly report", read: true),
        ], to: "alert-events.json")
        try? await store.save([DailyBrief(date: daysAgo(0.2), markdown: """
        ## Today
        - **\(tickers.first ?? "")** rose 6% after raising its outlook; margins were the story.
        - Two watchlist companies report this week.

        ## Watch
        - Ten-year yields edged up; rate-sensitive names lagged.
        """, model: "sample")], to: StoreFiles.briefs)
        try? await store.save(Array(FollowedFund.suggestions.prefix(2)), to: StoreFiles.funds)
        if let t = tickers.first {
            await seedFilingExtractions(t, store: store)
            let name = universe.first { $0.ticker == t }?.name ?? t
            try? await store.save([SavedResearchReport(ticker: t, date: daysAgo(1), markdown: ResearchReportBrief.markdown(
                title: "\(name) (\(t)): research report",
                body: """
                ## Summary
                - Revenue has grown about 9% a year for five years, with operating margin up from 21% to 25% [S1].
                - The shares trade at 18× earnings against a sector median of 23× [S2], below their own five-year average [S1].
                - The DCF implies roughly 7% annual free-cash-flow growth is priced in [S3].
                - Customer concentration is rising: the largest customer is now 18% of revenue (saved annual-report extraction).

                ## Valuation
                At $27.52 the price implies about 7% FCF growth for five years [S3], close to the recent trend [S1].

                ## Risks
                - A single foundry supplies the main processor (saved annual-report extraction).
                - Full-year revenue guidance was trimmed in the last release (saved guidance history).
                """,
                sources: [AgentSource(number: 1, label: "\(t): market data and metrics", url: nil),
                          AgentSource(number: 2, label: "Your synced screening universe (144 companies)", url: nil),
                          AgentSource(number: 3, label: "\(t): DCF calculated by AutoAnalyst from SEC cash flows", url: URL(string: "https://www.sec.gov"))],
                model: "claude-opus-5-5", date: daysAgo(1)))], to: StoreFiles.researchReports)
        }
    }

    /// Sample Claude extractions for the first company's results releases and annual reports.
    static func seedFilingExtractions(_ t: String, store: JSONStore) async {
        let filings = (try? await DemoProvider().filings(t, limit: 100)) ?? []
        let releases = filings.filter(GuidanceReport.isResultsRelease).sorted { $0.filedAt < $1.filedAt }.suffix(3)
        var guidance: [String: SavedGuidance] = [:]
        let rev = { (p: String, v: Double) in GuidanceReport.Result(metric: "revenue", label: "Revenue", period: p, value: v, unit: "usd_millions") }
        let guide = { (p: String, lo: Double, hi: Double, change: String) in
            GuidanceReport.Guide(metric: "revenue", label: "Revenue", period: p, low: lo, high: hi, unit: "usd_millions", statedChange: change,
                                 quote: "we now expect revenue of $\(Int(lo))–\(Int(hi)) million")
        }
        let margin = { (p: String, lo: Double, hi: Double) in
            GuidanceReport.Guide(metric: "gross_margin", label: "Gross margin", period: p, low: lo, high: hi, unit: "percent", statedChange: "maintained", quote: "")
        }
        let samples: [GuidanceReport] = [
            GuidanceReport(periodReported: "FY2026-Q1", summary: "Solid start; full-year outlook initiated.", results: [rev("FY2026-Q1", 2_410)],
                           guidance: [guide("FY2026-Q2", 2_450, 2_550, "initiated"), guide("FY2026", 10_000, 10_400, "initiated"), margin("FY2026", 48, 50)]),
            GuidanceReport(periodReported: "FY2026-Q2", summary: "Beat on revenue; full-year range raised.", results: [rev("FY2026-Q2", 2_590)],
                           guidance: [guide("FY2026-Q3", 2_600, 2_700, "initiated"), guide("FY2026", 10_300, 10_600, "raised"), margin("FY2026", 48, 50)]),
            GuidanceReport(periodReported: "FY2026-Q3", summary: "Revenue inside the range; margin pressure flagged, outlook trimmed.",
                           results: [rev("FY2026-Q3", 2_640), GuidanceReport.Result(metric: "gross_margin", label: "Gross margin", period: "FY2026-Q3", value: 47.2, unit: "percent")],
                           guidance: [guide("FY2026", 10_200, 10_400, "lowered"), margin("FY2026", 47, 48)]),
        ]
        for (f, report) in zip(releases, samples) {
            guidance[f.accessionNumber] = SavedGuidance(ticker: t, filedAt: f.filedAt, report: report)
        }
        try? await store.save(guidance, to: StoreFiles.guidance)

        let annual = filings.filter { $0.form.uppercased() == "10-K" }.sorted { $0.filedAt > $1.filedAt }.prefix(2)
        var deps: [String: DependencyReport] = [:]
        for (i, f) in annual.enumerated() {
            deps[f.accessionNumber] = DependencyReport(
                fiscalYear: i == 0 ? "FY2025" : "FY2024",
                summary: i == 0 ? "Customer concentration rose: the largest customer is now 18% of revenue. Debt maturities are spread out; one patent case is pending."
                    : "Moderate customer concentration; no material litigation.",
                customers: [.init(name: "Northwind Retail", revenueSharePercent: i == 0 ? 18 : 14, detail: "Largest distribution partner",
                                  quote: "Northwind accounted for \(i == 0 ? 18 : 14)% of net revenue")] +
                    (i == 0 ? [.init(name: "Contoso Health", revenueSharePercent: -1, detail: "Multi-year supply agreement signed in 2025", quote: "a multi-year agreement with Contoso")] : []),
                suppliers: [.init(name: "Fabrikam Foundry", dependency: "Sole source for the main processor", quote: "we rely on a single foundry")],
                debtMaturities: [.init(year: 2026, amountMillions: 500, detail: "Term loan"), .init(year: 2028, amountMillions: 750, detail: "Senior notes"),
                                 .init(year: 0, amountMillions: 1_200, detail: "Thereafter")],
                lawsuits: i == 0 ? [.init(matter: "Patent infringement claim (Litware v. company)", status: "Discovery", exposure: "not estimable",
                                          quote: "we intend to defend vigorously")] : [],
                otherConcentrations: ["Most assembly at one facility in Penang"])
        }
        try? await store.save(deps, to: StoreFiles.dependencies)

        if let proxyFiling = filings.filter(ProxyReport.isProxy).max(by: { $0.filedAt < $1.filedAt }) {
            let report = ProxyReport(
                fiscalYear: "FY2025",
                summary: "CEO pay rose sharply on a large stock award while shareholder returns slipped; the CEO also chairs the board.",
                ceo: .init(name: "Dana Whitfield", totalPay: 18.4, priorTotalPay: 12.9, salary: 1.2, bonus: 0, stockAwards: 13.1,
                           optionAwards: 1.8, nonEquityIncentive: 2.1, other: 0.2),
                payRatio: 212,
                payVersusPerformance: [.init(year: 2021, ceoCompensationActuallyPaid: 9.8, tsrValueOf100: 118, netIncome: 610),
                                       .init(year: 2022, ceoCompensationActuallyPaid: 6.1, tsrValueOf100: 97, netIncome: 540),
                                       .init(year: 2023, ceoCompensationActuallyPaid: 14.2, tsrValueOf100: 131, netIncome: 702),
                                       .init(year: 2024, ceoCompensationActuallyPaid: 16.0, tsrValueOf100: 152, netIncome: 815),
                                       .init(year: 2025, ceoCompensationActuallyPaid: 21.5, tsrValueOf100: 144, netIncome: 790)],
                board: .init(directors: 11, independent: 9, ceoIsChair: true, leadIndependentDirector: false),
                ownership: .init(directorsAndOfficersPercent: 6.4, asOf: "March 2, 2026",
                                 majorHolders: [.init(name: "Vanguard Group", percent: 8.9), .init(name: "BlackRock", percent: 7.2),
                                                .init(name: "Whitfield Family Trust", percent: 5.1)]),
                relatedParties: [.init(counterparty: "Whitfield Aviation LLC", description: "Charter flights for executives, owned by the CEO's brother", amount: 1.4)],
                sayOnPaySupport: 68,
                shareholderProposals: ["Separate the roles of chair and CEO (the board recommends against)"])
            try? await store.save([proxyFiling.accessionNumber: SavedProxy(ticker: t, filedAt: proxyFiling.filedAt, report: report)],
                                  to: StoreFiles.proxies)
        }
    }
}

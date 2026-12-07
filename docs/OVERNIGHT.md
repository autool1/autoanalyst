# Overnight summary

Good morning! Everything is built, committed and pushed to `claude/gallant-faraday-3cumdl`: the first night's list, then the 16 features you picked in the second round, then the extra queue (onboarding, quarterly results, market overview, import/export, global coverage, network tests).

## ⚠️ First: build it

**None of this code has been compiled yet.** This container has no Swift toolchain, and your Mac didn't show up in Remote Control. To limit the damage I:

- parsed every Swift file with a Swift grammar parser (all 89 files parse cleanly, but that checks syntax, not types),
- went back through every new file looking for the usual type-checker traps (optional tuple patterns, `try?` in `async let`, mixed-type ternaries, main-actor isolation, `final` as an identifier),
- wrote 100+ unit tests for the core logic, with expected values worked out by hand (e.g. Black–Scholes against Hull's textbook example), plus network tests that mock HTTP and Claude streaming (including the agent's tool loop).

Expect a handful of compile errors anyway. To get going:

```bash
git fetch origin claude/gallant-faraday-3cumdl
```

```bash
git checkout claude/gallant-faraday-3cumdl
```

```bash
swift build
```

```bash
swift test
```

Then either open `Package.swift` in Xcode and press Run, or build the app bundle with `scripts/build-app.sh --install`. The quickest way to fix whatever errors turn up is a Claude Code session running **on the Mac** in the project folder: it can compile, read the errors and fix them in a loop. Alternatively, paste the errors here.

About Remote Control: all four of your folders (including "klaudiusz kodiusz") are listed, but the Mac reports them as not offered to cloud sessions. Check **Claude desktop app → Settings → Claude Code → Remote Control**, update the app, and make sure the folder isn't inside a hidden folder or ~/Library. Also, a Mac can't attach to this session while my scheduled wake-ups are still pending (06:22, 11:22 and 16:22 Warsaw time); they're one-shot and disappear once they fire. If you want to connect the Mac sooner, tell me to delete them.

## What was built tonight

| # | Feature | Where to find it |
|---|---|---|
| 1 | **Code review fixes** to the scaffold (retry logic, key-path/tuple issues, actor isolation, persistent Hypothesis model, Keychain caching) | throughout |
| 2 | **EDGAR deep sync**: Altman Z, Piotroski F, 1-year dilution, R&D/SBC/capex-to-revenue become screenable for the whole universe, via SEC XBRL *frames* (about 32 requests in total). Runs automatically after "Sync top N". | Thesis Profiles → sync bar |
| 3 | **Filing reader**: pick any 10-K/10-Q/8-K. Each line item shows its value, YoY change, history chart, sector median and percentile (from your synced universe), and a locally computed "story of the number" (trend, highs and lows, CAGR, acceleration, restatements). Cash-flow lines fall back to year-to-date figures (10-Qs usually only report those). The text is split into Items (MD&A, Risk Factors…), and 8-K press-release exhibits are fetched. **Explain with Claude** on any number (with history, sector context and the relevant MD&A passages), section Q&A with follow-ups (the filing is prompt-cached), and a structured **summary** (headline, key numbers, outlook, new risks, red flags, questions). | Company page → **Filing reader** tab, or **Read & explain** in Filings & Releases |
| 4 | **DCF + reverse DCF**: two-stage FCF model with fade; defaults come from SEC cash flows (3-year normalised) and CAPM with the live 10Y yield. Reverse DCF shows the growth and the annual return that today's price implies. Discount-rate × terminal-growth sensitivity grid. **Options calculator**: Black–Scholes with dividends, all Greeks, probability ITM, implied vol from a premium you type, 63-day historical vol, FRED short rate, and 9 strategy payoff diagrams with editable legs and breakevens. | Company page → **Valuation** tab |
| 5 | **Idea → sliders**: describe an idea in plain English and Claude builds a thesis profile. The schema only allows screenable parameter ids (analyst data is excluded by construction); values are clamped to slider bounds, and anything that can't be screened is listed in the profile notes. **8 macro presets** (soft landing, recession, stagflation, reflation, rate-cut cycle, oil shock, credit crunch, strong dollar & tariffs), applied relative to today's FRED values. **Run across watchlist**: one Claude call ranks up to 25 watchlist companies under the current scenario (exposure, bear/base/bull, key driver). | Thesis Profiles → **From an idea…**; Hypothesis Creator → **Scenario presets** menu and **Run across watchlist** |
| 6 | **Compare**: up to 6 companies, a rebased 12-month price chart, every metric with the best value highlighted, and latest-FY financials. **Journal check-ins**: scenario paths vs the actual price, return so far, horizon elapsed, manual check-ins, and **Review with Claude** (status, what changed, which signposts or invalidation signals appeared, updated probabilities). Older journal files still load. **Export**: company, hypothesis and comparison reports as PDF (paginated), Markdown or HTML. | Sidebar → **Compare**; **Thesis Journal** (select an entry); Export buttons in each toolbar |
| 7 | **Packaging**: `scripts/build-app.sh` (release build, .app bundle, icon, ad-hoc signing, `--install`, `--universal`), Info.plist, app icon, README. | repo root |

## Second round (your 16 picks) and the extra queue

| Feature | Where to find it |
|---|---|
| **Ask AutoAnalyst**: research agent with 14 tools over the app's data (screen, sector stats, snapshots, compare, prices, news, insiders, filings, DCF, macro, your watchlist/journal/notes). Parallel tool calls, validated inputs, follow-ups, export. | Sidebar (top), ⌘J |
| **Risk-factor diff** between the last two 10-Ks (added / removed / reworded with word-level diff) + Claude review of what matters | Filing reader → *Risk-factor changes* |
| **Valuation vs its own history**: monthly multiples over 10 years using only data public at the time | Valuation tab (top) |
| **Alerts** (price levels, big moves, new filings, insider buying, screener changes, hypothesis targets), **menu-bar extra**, **daily brief** | Sidebar → Alerts / Daily Brief; menu bar |
| **Calendar**: watchlist earnings + key US macro releases, pre-earnings brief | Sidebar → Calendar |
| **Bull vs bear** debate with rebuttals and a moderator's cruxes | Company toolbar |
| **Similar companies** (metric nearest neighbours + optional Claude re-rank) | Peers tab |
| **Macro dashboard**: FRED history, yield curve, Sahm rule & other indicators, regime read | Sidebar → Macro |
| **Dividend analyzer**: history, streak, coverage, safety checklist, yield vs history | Financials tab |
| **Superinvestors**: follow funds' 13F holdings and quarterly changes; "held by funds you follow" | Sidebar → Superinvestors; Ownership tab |
| **Paper portfolio**: exposures, risk, correlations, macro stress test | Sidebar → Paper Portfolio |
| **Screener backtest** on point-in-time SEC data (caveats shown) | Thesis Profiles → Backtest |
| **Notebook** + **⌘K command palette** | Company toolbar → Notes; Sidebar → Notebook; ⌘K |
| **Onboarding** with live key tests; data folder (iCloud) | First launch; Settings |
| **Quarterly results** with derived Q4s and a "what changed" digest | Financials tab (top) |
| **Market overview**: sector × size heatmap, breadth, leaders/laggards | Sidebar → Market Overview |
| **Import/export**: research archive, shareable profiles, CSV | File menu; profile menu; toolbars |
| **Global coverage**: all-exchange search, international prices (Stooq), IFRS 20-F filers, add any company to the universe | Settings → Data sources; company toolbar |

## Third round

| Feature | Where to find it |
|---|---|
| **Accounting quality**: Beneish M-score (with components), accruals, cash conversion, receivables/inventory vs sales, SBC, goodwill, tax rate | Financials tab |
| **Capital allocation**: ROIC and incremental ROIC, uses of operating cash, buyback-weighted P/E vs median, dilution and SBC offset | Financials tab |
| **Earnings reactions**: two-day moves around each 8-K 2.02 results release, net of SPY; drift after day 2 | Filings & Releases tab |
| **Research Hub**: watchlist sorted by what needs attention | Sidebar → Research Hub |
| **Automatic thesis check-ins**: monthly Claude reviews, alert when a thesis turns at risk | Alerts → settings |
| **Custom metrics**: formula language for your own screener parameters | Thesis Profiles → Custom metrics |
| **Segment & geography revenue** from each filing's XBRL instance | Filing reader |
| **Global universe sync**: add London, XETRA, Paris, Tokyo, Warsaw… to the screening universe | Settings → Data sources |

## Decisions I made on your behalf

- **Sector context** in the filing reader comes from your locally synced universe (the free tier has no industry-average endpoint). When a quarter is compared with peers' TTM figures, the app says so instead of hiding it.
- **Explain-a-number** sends only the relevant passages, not the whole filing, to keep it fast and cheap. **Ask** and **Summarise** send the filing (capped at about 350k characters, with MD&A, risk factors and press releases first) and mark it for prompt caching.
- **Options rate** defaults to the 3-month Treasury bill yield from FRED (falling back to fed funds); you can type your own.
- **Watchlist scenario** is capped at 25 companies per call to keep answers detailed.
- **Check-in reviews** never include analyst opinions, for the same independence as projections.
- All SwiftUI views are now `@MainActor` to avoid isolation errors on macOS 14's SDK.
- **The agent** never sees analyst ratings (same rule as the screener). Its tool results are capped at ~14k characters and it stops after 16 tool rounds.
- **Alerts** only run while the app is open; closing the window keeps it running in the menu bar. Notifications need the `.app` bundle (not `swift run`).
- **Daily brief** uses medium effort to keep it cheap; it's written once a day after the hour you choose, if you have a watchlist and a key.
- **Backtest** uses the largest N companies of your synced universe (default 150) to keep price downloads reasonable.
- **Funds**: suggested managers are well-known CIKs; the name shown is always re-read from EDGAR, so a wrong CIK is obvious.

## Suggested first test run (demo mode works without any keys)

1. Search for a demo ticker (they contain a digit) → **Valuation** tab: move the sliders and watch the reverse DCF; try a straddle.
2. Open the **Filing reader** tab on the 10-Q: expand Revenue to see the story and sector context.
3. Hypothesis Creator → **Scenario presets → Stagflation** to see the sliders move.
4. Add a few companies to the watchlist → Watchlist → **Compare watchlist**.
5. With an Anthropic key: **Ask AutoAnalyst** (try a suggestion), **Explain with Claude**, **Bull vs bear**, **From an idea…**, **Run across watchlist**, a journal **Review with Claude**.
6. ⌘K → type a ticker; Market Overview and Macro tabs; Paper Portfolio → add watchlist → stress test.
7. Export a company report as PDF.

## What I'd do next

- Compile and fix (see top) — with ~80 files written blind, this is the priority.
- Segment data (revenue by segment/geography) from inline XBRL in the filing reader.
- 13F aggregation across many filers to estimate institutional ownership (would enable the ownership parameters).
- Global universe sync (per-exchange symbol lists) now that search, prices and IFRS financials work internationally.

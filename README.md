# AutoAnalyst

A native macOS app (SwiftUI) for researching listed companies. It brings together screening by thesis profile, company deep-dives, SEC filings explained in plain English, valuation tools, and a Claude-powered **Hypothesis Creator** that turns your macro view into scenario price projections.

> **Research and education only — not financial advice.** There is no trading, no brokerage connection and no buy/sell recommendations. Projections are hypothetical and can be wrong.

## What it does

| Area | Highlights |
|---|---|
| **Search & company pages** | Profile, quote, price chart (1M–max), ~68 key stats, annual financials from SEC XBRL, news, peers, insider transactions (Form 4), major holders (13D/13G), press releases (8-K). |
| **Analyst views** | Shown *only* as a separate section on the company page: consensus trend, price targets, earnings surprises. Deliberately **never** a screener criterion. |
| **Thesis Profiles (screener)** | Range sliders on valuation, growth, profitability, health, efficiency, capital allocation, momentum and size, each with a weight 0–5 and an optional must-have. Absolute or *sector-percentile* mode. Filters by sector, country and exchange. Starter profiles: quality compounder, deep value, GARP, dividend grower. **From an idea…** lets you describe the idea in plain English and Claude sets the sliders. |
| **EDGAR deep sync** | Altman Z, Piotroski F, dilution, R&D/SBC/capex ratios for the whole universe, via SEC's XBRL frames API (about 32 requests in total). |
| **Filing reader** | Pick any 10-K / 10-Q / 8-K. Every reported line comes with year-on-year change, its history, a sector median and percentile, and a plain-language "story of the number". Read the filing by section (MD&A, risk factors, press-release exhibits). **Explain with Claude** for any number, Q&A on a section, and a structured **summary** (key numbers, outlook, new risks, red flags, open questions). |
| **Valuation** | Two-stage DCF (defaults from SEC cash flows and CAPM with the live 10-year yield), **reverse DCF** (the growth and return today's price implies), sensitivity grid. **Options calculator**: Black–Scholes price, Greeks, probability ITM, implied vol from a premium you enter, historical vol, strategy payoff diagrams (spreads, straddles, condor, covered call…). |
| **Hypothesis Creator** | Write a thesis, set 17 macro sliders (rates, curve, inflation, jobs, GDP, spending, dollar, credit, VIX, oil, gas, copper, gold, tax, tariffs), use **scenario presets** (soft landing, recession, stagflation, reflation, rate cuts, oil shock, credit crunch, dollar & tariffs), and add event tags and company overrides. Claude returns bear/base/bull scenarios with the arithmetic shown, sensitivities, signposts and invalidation signals. Then ask follow-ups or re-run. **Run across watchlist** ranks every watchlist company under the same scenario. |
| **Compare** | Up to six companies side by side: rebased price chart, every metric with the best value highlighted, latest fiscal year. |
| **Thesis Journal** | Every projection is saved with its data snapshot. See how it is tracking against the scenario paths, add check-ins, or have Claude **review** it against today's data and news (status, what changed, updated probabilities). |
| **Export** | Company, hypothesis and comparison reports as **PDF, Markdown or HTML**. |

Without a Finnhub key the app runs in **demo mode** with a fictional universe (tickers contain a digit), so you can try everything offline.

## Build and run

Requirements: macOS 14 (Sonoma) or later, Xcode 15+ (Swift 5.9+).

**Option A: Xcode.** Open `Package.swift`, choose the **AutoAnalyst** scheme and press Run.

**Option B: build a `.app`.**

```bash
scripts/build-app.sh --install
```

This builds a release binary, assembles `build/AutoAnalyst.app` with its icon, signs it ad hoc and copies it to /Applications. Use `--universal` for an Apple-silicon + Intel build.

**Option C: from the terminal.**

```bash
swift run AutoAnalyst
```

Run the tests with:

```bash
swift test
```

## Set up data sources

Open **Settings** (⌘,). Keys are stored in your macOS Keychain.

| Source | What for | Cost |
|---|---|---|
| [Finnhub](https://finnhub.io/register) | Search, profiles, quotes, metrics, news, peers, insiders, analyst data | Free tier (60 calls/min) |
| SEC EDGAR | Filings, financial statements, the listed-company universe | Free; the SEC requires a contact e-mail, which is sent only to sec.gov in the User-Agent header |
| [FRED](https://fred.stlouisfed.org/docs/api/api_key.html) | Today's macro values (Hypothesis Creator baselines, risk-free rates) | Free |
| [Tiingo](https://www.tiingo.com/account/api/token) *(optional)* | Most reliable free daily price history; otherwise Stooq, then Finnhub | Free tier |
| [Anthropic API](https://platform.claude.com/settings/keys) | Hypothesis Creator, filing explanations and summaries, idea → sliders, check-in reviews, watchlist scenarios | Pay per use |

Then go to **Thesis Profiles → Sync top N** to build the screening universe, which also chains into the EDGAR deep sync. Syncing 500 companies takes about 20 minutes on Finnhub's free tier, and progress is saved as it goes.

### Claude settings

Choose the model and effort in **Settings → Claude**. Opus 5.5 at *high* effort is the default. Sonnet 5.5 is faster and cheaper; Fable 5.2 is the most capable. Long filings are cached in the conversation, so follow-up questions about the same filing cost less.

## Free-data limitations, handled honestly

- **Forward estimates** (projected growth, long-term growth), **institutional/insider ownership %** and **short interest** need paid data. These parameters are visible but disabled in the screener, with an explanation.
- **Press releases** come from 8-K filings and their EX-99 exhibits.
- **Major holders** come from 13D/13G filings, not 13F aggregation.
- There are **no free option chains**, so options are a calculator: you enter the contract (and optionally its market price), volatility defaults to historical, and the rate comes from FRED.
- Price targets and rating changes are premium endpoints on Finnhub; when unavailable, the analyst section says so.

## Where things are stored

- `~/Library/Application Support/AutoAnalyst/`: thesis profiles, journal, watchlist, synced universe (JSON).
- macOS Keychain: API keys.
- No analytics and no other servers. The app talks only to the data providers above.

## Project layout

```
Package.swift
Sources/
  AutoAnalystCore/            # platform-independent logic (unit-tested)
    Models/ Parameters/       # data types, the 68-parameter registry
    Screener/                 # scoring, sector percentiles, universe + EDGAR deep sync
    Providers/                # Finnhub, SEC EDGAR, FRED, Tiingo/Stooq, demo data
    Filings/                  # XBRL line items, HTML → text, section splitting, Claude prompts
    Valuation/                # DCF / reverse DCF, Black–Scholes, strategies
    AI/                       # Claude client (streaming, structured outputs), hypothesis engine,
                              # idea → profile, macro presets, watchlist scenarios, check-ins
    Reports/                  # Markdown reports + HTML conversion
    Storage/                  # JSON store, Keychain
  AutoAnalyst/                # SwiftUI app
Tests/AutoAnalystCoreTests/
Packaging/                    # Info.plist, app icon
scripts/build-app.sh
docs/PLAN.md                  # product plan
```

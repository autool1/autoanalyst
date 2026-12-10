# AutoAnalyst

A native macOS app (SwiftUI) for researching listed companies. It brings together screening by thesis profile, company deep-dives, SEC filings explained in plain English, valuation tools, and a Claude-powered **Hypothesis Creator** that turns your macro view into scenario price projections.

> **Research and education only — not financial advice.** There is no trading, no brokerage connection and no buy/sell recommendations. Projections are hypothetical and can be wrong.

## Screenshots

Demo data (fictional companies), rendered by the app itself; `scripts/release.sh` refreshes them with each release.

| | |
|---|---|
| <img src="docs/screenshots/screener.jpg" alt="Thesis Profiles screener" width="420"><br>**Thesis Profiles**: weighted criteria and ranked matches | <img src="docs/screenshots/company.jpg" alt="Company page" width="420"><br>**Company page**: price, key stats and thesis fit |
| <img src="docs/screenshots/guidance.jpg" alt="Guidance tracker" width="420"><br>**Guidance tracker**: results against the company's own guidance | <img src="docs/screenshots/proxy.jpg" alt="Proxy statement analysis" width="420"><br>**Proxy statement**: CEO pay, board and flags |
| <img src="docs/screenshots/research-report.jpg" alt="Research report" width="420"><br>**Research report**: written by Claude with cited sources | <img src="docs/screenshots/market-overview.jpg" alt="Market overview" width="420"><br>**Market overview**: breadth and sector × size heatmap |
| <img src="docs/screenshots/special-situations.jpg" alt="Special situations" width="420"><br>**Special situations**: spin-offs, tenders, mergers, activists | <img src="docs/screenshots/portfolio.jpg" alt="Paper portfolio" width="420"><br>**Paper portfolio**: risk, correlations and factors |
| <img src="docs/screenshots/research-hub.jpg" alt="Research hub" width="420"><br>**Research hub**: your watchlist by what needs attention | <img src="docs/screenshots/macro.jpg" alt="Macro dashboard" width="420"><br>**Macro**: regime read, yield curve and FRED series |

## What it does

| Area | Highlights |
|---|---|
| **Ask AutoAnalyst** | A research agent: Claude answers open questions by calling the app's own tools: screen the universe, sector statistics, company snapshots, comparisons, prices, news, insiders, filings, DCF, macro, and your watchlist, journal and notes. Answers cite numbered **sources** (linked to the SEC filing, news story or data source) and can include **charts**. ⌘J. |
| **Search & company pages** | Profile, quote, chart, ~68 key stats, SEC financials (incl. IFRS filers), quarterly results with derived Q4s, dividends (safety checklist, yield vs history), news, peers + **similar companies**, insiders, major holders, **funds you follow that own it**, press releases (8-K). **Bull vs bear** debate, research **notes** inspector, export report, and a one-click **research report**: Claude writes an initiation-style report with the app's data tools and your saved research (cited sources, charts; PDF/Markdown export; five versions kept). |
| **Analyst views** | Shown *only* as a separate section on the company page. Deliberately **never** a screener criterion, and not available to the agent. |
| **Thesis Profiles (screener)** | Range sliders with weights and must-haves, absolute or sector-percentile, filters, starter profiles, **From an idea…** (Claude sets the sliders), **Backtest** on point-in-time SEC data, CSV export, shareable profiles. |
| **EDGAR deep sync** | Altman Z, Piotroski F, dilution and R&D/SBC/capex ratios for the whole universe via SEC XBRL frames. |
| **Ownership** | **Institutional** (every manager's 13F filing) and **insider** (Forms 3/4/5) ownership and **short interest** (FINRA) estimated for the whole universe from SEC and FINRA data, plus **ownership signals**: insiders buying in the last 90 days (cluster buys), insider net buying over 12 months (10b5-1 plan sales excluded), days to cover, change in short interest, and the quarter-on-quarter change in institutional ownership; screenable, shown on company pages, usable in kill criteria. |
| **Filing reader** | Any 10-K/10-Q/8-K: every number with YoY, history, sector percentile and its "story" (incl. restatements, YTD cash flows); text by section; Claude explain/ask/summarise; **risk-factor changes** between the last two 10-Ks; **dependencies & obligations** (major customers and their revenue share, key suppliers, debt maturities, lawsuits) extracted by Claude with supporting quotes and compared year to year; **guidance tracker**: Claude reads the last six quarterly results releases, and the app shows how each guided figure was raised or cut and whether results landed inside the company's own range (also given to Claude's thesis reviews); **proxy statement analysis**: CEO pay and its parts, pay versus shareholder returns, pay ratio, board independence, ownership, related parties and say-on-pay, with flags worked out from the figures. The proxy's directors-and-officers ownership replaces the Form 4 estimate for that company. |
| **Valuation** | **Valuation vs its own history** (P/E, P/S, P/FCF, EV/EBIT, P/B, FCF yield bands), two-stage DCF + reverse DCF + sensitivity, Black–Scholes options calculator with strategy payoffs. |
| **Hypothesis Creator** | Thesis + 17 macro sliders + scenario presets + events + overrides → bear/base/bull projections with the arithmetic shown; follow-ups; **run across watchlist**. |
| **Special situations** | Spin-offs, tender offers, buyback tenders, going-private deals, merger votes and new activist stakes from SEC filings (full-text search), grouped per company; Claude summarises a deal's terms, timeline and conditions on request; an alert rule flags them for watchlist companies. |
| **Market & macro** | **Market overview** (sector × size heatmap, breadth, leaders/laggards, **relative value map**: a multiple against growth or margins per sector with the fitted line, plus the *Value vs fundamentals* screener parameter: EV/Sales against what growth and margin predict among sector peers) and **macro dashboard** (FRED history, yield curve, Sahm rule and other recession indicators, regime read). |
| **Compare** | Up to six companies side by side; CSV/PDF export. |
| **Thesis Journal** | Every projection saved with its data; scenario paths vs actual price; check-ins and Claude reviews; **kill criteria** ("I'm wrong if gross margin < 40%") checked on every monitoring pass, with an alert when one breaks; a **scorecard** of finished hypotheses (calibration, Brier score vs even odds, range and direction hits, by sector and stated confidence, whether kill criteria warned before bear outcomes). |
| **Paper portfolio** | Hypothetical positions: exposures, earnings-weighted P/E, beta, volatility, drawdown, correlations, **factor exposure** (value, momentum, quality, size, low volatility, growth vs the synced universe; also for the watchlist), **performance over time** (time-weighted return vs the S&P 500, drawdown, and what each change has done since), and a **macro stress test** under any preset. No trading. |
| **Superinvestors** | Follow funds' 13F filings: holdings, weights and new/added/trimmed/exited positions each quarter. |
| **Monitoring** | **Alerts** (price levels, big moves, new filings, insider buying, screener changes, hypothesis targets) with macOS notifications and **on your phone** (ntfy push, a Telegram bot, or a Discord/Slack webhook; optionally the daily brief too), **automatic monthly thesis reviews**, a **menu-bar extra**, a Claude **daily brief**, and an **earnings & macro calendar** with pre-earnings briefs. |
| **Research Hub** | One page for the watchlist sorted by what needs attention: thesis status, valuation vs history, accounting flags, dividend safety, next results, unread alerts, notes. |
| **Deeper fundamentals** | **Accounting quality** (Beneish M-score, accruals, cash conversion, receivables/inventory vs sales), **capital allocation** (ROIC, uses of cash, buyback timing, dilution), **earnings reactions** (moves around results releases, net of the market), **segment & geography revenue** from XBRL detail. |
| **Custom metrics** | Define screener parameters with formulas (e.g. `fcfYield - dividendYield`) and use them in any profile. |
| **Notebook & palette** | Markdown notes per company (with metric snapshots), a Notebook view, and a ⌘K **command palette** for everything. |
| **Shortcuts & Spotlight** | Shortcuts actions *Ask AutoAnalyst*, *Open Company*, *Add to Watchlist* and *Get Today's Brief* (returns the text, without opening the app); watchlist companies, hypotheses and notes in Spotlight; `autoanalyst://` links (`company/AAPL`, `ask?q=…`, `watchlist/add/AAPL`, `brief`, `search?q=…`) for any automation. |
| **Data** | Export/import a research archive (`.autoanalyst`), CSV tables, PDF/Markdown/HTML reports; optional data folder in iCloud Drive; an **offline cache** of provider responses (faster pages, fewer rate-limited calls, last saved data when there's no connection). |

Without a Finnhub key the app runs in **demo mode** with a fictional universe (tickers contain a digit), so you can try everything offline.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/autool1/autoanalyst/main/install.sh | bash
```

This downloads the latest release (one build for Apple silicon and Intel Macs, macOS 14 or later), checks it against its published SHA-256, quits AutoAnalyst if it's running, puts it in `/Applications` and opens it. After that the app **updates itself**: it checks GitHub Releases at launch, every 6 hours and after the Mac wakes, on the channel it was installed from (stable releases, or nightly builds with `--nightly`). A notice at the bottom of the sidebar offers **Update & Relaunch**, which downloads the new build, checks its SHA-256 against the digest GitHub publishes and its signature, swaps it in and restarts. *AutoAnalyst › Check for Updates…* and *Settings › Updates* check on demand; automatic checks can be turned off there. Builds made locally don't update themselves. Running the install command again also updates. Your data (`~/Library/Application Support/AutoAnalyst`) and API keys (Keychain) are kept. [`install.sh`](install.sh) is short if you want to read it first.

Options: `… | bash -s -- --nightly` installs the rolling nightly build of `main`; `… | bash -s -- --version v0.1.62` installs a specific release; `AUTOANALYST_DIR=~/Applications` installs elsewhere; `AUTOANALYST_NO_LAUNCH=1` skips opening it (set these before `bash`, e.g. `… | AUTOANALYST_NO_LAUNCH=1 bash`).

The app is signed ad hoc, not notarized by Apple. The installer clears the quarantine flag so it opens normally. If you download the zip from [Releases](../../releases/latest) in a browser instead, right-click `AutoAnalyst.app` → **Open** the first time. Releases are signed with AutoAnalyst's own (self-signed) certificate when the repository has it configured (`SIGNING_P12_BASE64` and `SIGNING_P12_PASSWORD` secrets), so every update has the same identity: macOS remembers *Always Allow* for the saved keys, and the in-app updater only accepts updates signed with that same certificate. Without it, builds are signed ad hoc and macOS may ask about the saved keys after each update.

## Build and run

Requirements: macOS 14 (Sonoma) or later, Xcode 15+ (Swift 5.9+).

**Option A: Xcode.** Open `Package.swift`, choose the **AutoAnalyst** scheme and press Run.

**Option B: build a `.app`.**

```bash
scripts/build-app.sh --install
```

This builds a release binary, assembles `build/AutoAnalyst.app` with its icon, signs it ad hoc and copies it to /Applications. With Xcode installed it also generates the App Intents metadata that Shortcuts needs; with only the Command Line Tools the app builds without Shortcuts actions (links and Spotlight still work). Use `--universal` for an Apple-silicon + Intel build.

**Option C: from the terminal.**

```bash
swift run AutoAnalyst
```

Releases are built by GitHub Actions ([`build.yml`](.github/workflows/build.yml)): every push to `main` runs the tests, builds a universal app and updates the rolling **nightly** pre-release; `scripts/release.sh` tags the current `main` commit (`v0.1.<commit count>`) and the workflow publishes it as the latest stable release, which the install command and the in-app updater pick up.

`scripts/snapshots.sh` renders every screen with demo data to `build/snapshots/`, in English whatever the Mac's region, with a throwaway data folder and in-memory keys (your own data and Keychain are never touched); `scripts/readme-screenshots.sh` picks the README images from them. CI renders the screens on every build too and attaches them to the workflow run for layout checks; GitHub's virtual machines draw the translucent sidebar blank, so the README images are made on a Mac by `scripts/release.sh`.

Run the tests with:

```bash
swift test
```

## Set up data sources

On first launch a setup assistant walks you through the free keys and tests each one live. You can also open **Settings** (⌘,) at any time. Keys are stored in your macOS Keychain.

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

- **Forward estimates** (projected growth, long-term growth) need paid data. These parameters are visible but disabled in the screener, with an explanation.
- **Institutional ownership** is estimated from the SEC's quarterly 13F data set (Thesis Profiles → *SEC & FINRA data* → *Institutional ownership (13F)*, a ~100 MB download): the latest quarter's original 13F-HR reports, share positions only, with rows whose implied price is more than 3× off the median dropped as filing errors. Issuers are matched to tickers by name, so some companies (mostly foreign ADRs) get no value; amendments are ignored. Holdings are as of the last quarter-end.
- **Insider ownership** is estimated from eight quarters of the SEC's Form 3/4/5 data sets (Thesis Profiles → *SEC & FINRA data* → *Insider ownership (Form 4)*, ~70 MB): each insider's latest reported holding, common stock plus founders' convertible class shares, with joint filers grouped and duplicate descriptions counted once. Insiders who haven't filed for ~15 months are dropped, so long-term holders who rarely file can be missed (Walmart's Walton family, for example), and complex fund structures can be over-counted. Treat it as an estimate. Reading a company's proxy statement (Filing reader → Proxy) replaces the estimate with the company's own figure.
- **Short interest** comes from FINRA's free twice-monthly report (Thesis Profiles → *SEC & FINRA data* → *Short interest (FINRA)*, no key). Float is estimated as shares outstanding minus the Form 4 insider estimate (shares outstanding if there is none), so run the Form 4 sync first.
- **Press releases** come from 8-K filings and their EX-99 exhibits.
- **Major holders** come from 13D/13G filings, not 13F aggregation.
- There are **no free option chains**, so options are a calculator: you enter the contract (and optionally its market price), volatility defaults to historical, and the rate comes from FRED.
- Price targets and rating changes are premium endpoints on Finnhub; when unavailable, the analyst section says so.
- **Backtests** use today's company list (survivorship bias), price-only returns and December fiscal years; the results screen says so.
- **13F** data covers US-listed long positions only and is filed up to 45 days after quarter-end; tickers are matched from issuer names.

## Where things are stored

- `~/Library/Application Support/AutoAnalyst/` (or a folder you choose, e.g. in iCloud Drive): thesis profiles, journal, notes, watchlist, alerts, paper portfolio, followed funds, synced universe (JSON).
- `~/Library/Caches/AutoAnalyst/http/`: cached provider responses (up to 300 MB; clear or turn off in Settings).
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
    Valuation/                # DCF / reverse DCF, valuation history, dividends, Black–Scholes, strategies
    AI/                       # Claude client (streaming, structured outputs, tool use), research agent,
                              # hypothesis engine, idea → profile, presets, scenarios, check-ins, debate
    Monitoring/ Calendar/     # alert engine, daily brief, earnings & macro calendar
    Macro/ Market/            # regime indicators, market overview
    Portfolio/                # paper portfolio analytics
    Reports/                  # Markdown reports + HTML conversion
    Storage/                  # JSON store, Keychain
  AutoAnalyst/                # SwiftUI app
Tests/AutoAnalystCoreTests/
Packaging/                    # Info.plist, app icon
scripts/build-app.sh
docs/PLAN.md                  # product plan
```

# AutoAnalyst — Product & Build Plan

> Personal research tool. Not financial advice, not for trading automation.

## 1. What the app does (five areas)

| Area | Purpose |
|---|---|
| **Search** | Fast fuzzy search by ticker, name, ISIN, across exchanges. Recent + watchlist. |
| **Thesis Profiles (Screener)** | Build a "company profile" from sliders (ranges, weights, must-have vs nice-to-have). Results ranked by a *fit score*. Save profiles ("Quality compounder", "Deep value", "GARP"…). |
| **Company Overview** | Everything about one company: chart, key stats, financials, news, press releases, filings, shareholders, insiders, peers, **Analyst section (display-only)**, and "how well does it fit my profile" breakdown. |
| **Hypothesis Creator** | Free-text thesis + macro sliders + event tags → Claude produces bear/base/bull price scenarios with the math shown, then supports follow-up "what if" chat. |
| **Thesis Journal** | Every hypothesis is saved with a dated snapshot of the data it used, so you can revisit it later and compare to what actually happened. |

## 2. Screening parameters

Every numeric parameter can be used as an **absolute range** or as a **sector-relative percentile**. For example, "P/E in the cheapest 30% of its sector" matters because a P/E of 30 means different things for software and for utilities.

Each criterion has: range slider · importance weight (0–5) · *must-have* toggle (hard filter) vs *nice-to-have* (adds to fit score).

### Classification (pickers/chips, not sliders)
Exchange · Country · Region · Sector · Industry · Reporting currency · Index membership (S&P 500, Nasdaq-100, STOXX 600, …) · ADR / primary listing · Years since IPO · Exclude ETFs/funds/SPACs

### Size & liquidity
Market cap · Enterprise value · Revenue (TTM) · Employees · Avg daily $ volume · Free float % · Shares outstanding

### Valuation
P/E (TTM) · Forward P/E · PEG · Forward PEG · P/S · Forward P/S · P/B · P/Tangible book · P/FCF · EV/EBITDA · Forward EV/EBITDA · EV/EBIT · EV/Sales · Earnings yield · FCF yield · Dividend yield · Shareholder yield (div + net buybacks) · Discount to Graham number

### Growth: historical
Revenue growth YoY / 3Y CAGR / 5Y CAGR · EPS growth YoY / 3Y / 5Y · FCF growth 3Y · Book value growth 5Y · Dividend growth 5Y

### Growth: projected (consensus *estimates* are allowed as criteria)
Projected revenue growth next FY / FY+2 · Projected EPS growth next FY / FY+2 · Long-term EPS growth estimate · Estimate revision trend (30/90d)

> Distinction: **numeric consensus estimates** (projected growth) are screenable because you asked for "projected growth". **Opinions** (buy/hold/sell ratings, price targets, upgrades/downgrades) are *never* screenable. They appear only in the Analyst section.

### Profitability
Gross margin · Operating margin · EBITDA margin · Net margin · FCF margin · ROE · ROA · ROIC · ROCE · Margin trend (3Y expanding / stable / contracting)

### Financial health
Debt/Equity · Net debt/EBITDA · Current ratio · Quick ratio · Interest coverage · Cash as % of market cap · Altman Z-score · Piotroski F-score

### Efficiency & earnings quality
Asset turnover · Inventory turnover · Days sales outstanding · Cash conversion cycle · Revenue per employee · FCF / net income conversion · Accruals ratio

### Capital allocation
Payout ratio · Buyback yield · Share count change 1Y / 3Y (dilution) · Capex / revenue · R&D / revenue · Stock-based comp / revenue · Consecutive years of dividend growth

### Price, momentum & risk
Price · Position in 52-week range · % from 52w high · Performance 1M / 3M / 6M / YTD / 1Y / 3Y · Relative strength vs benchmark · Beta · Volatility (30d / 1Y) · Max drawdown 1Y · RSI(14) · Price vs 50/200-day SMA

### Ownership & positioning (factual, not opinion)
Insider ownership % · Net insider buying (6M) · Institutional ownership % · Institutional ownership change QoQ · Short interest % float · Days to cover

### Optional
ESG score · Controversy level · Earnings date within N days (include/exclude)

## 3. Company Overview layout

1. **Header**: name, ticker, exchange, price, day change, market cap, watchlist toggle, profile-fit badge
2. **Chart**: 1D…Max, volume, SMA overlays, earnings/dividend markers, comparison vs index/peers
3. **Key stats**: the parameters above, grouped, each shown vs sector median
4. **Profile fit**: per-criterion pass/fail against the active thesis profile
5. **Financials**: income statement, balance sheet, cash flow; annual and quarterly; 10Y; segments where available
6. **Analyst section (display-only)**: rating distribution and its history, price-target high/mean/low vs price, upgrade/downgrade feed by firm, estimates table (Rev/EPS by year, high/low/#analysts), estimate revisions, earnings-surprise history
7. **News**: company news feed with source, date, link
8. **Press releases**: issuer releases, kept separate from news
9. **Filings**: SEC EDGAR 10-K/10-Q/8-K/DEF 14A/S-1 (US) with direct links
10. **Shareholders**: top institutional holders (13F), fund holders, insider transactions (Form 4), ownership breakdown
11. **Peers**: side-by-side key metrics
12. **Earnings**: calendar, history, transcripts (if provider supports)
13. **"Open in Hypothesis Creator"** button

## 4. Hypothesis Creator

**Inputs**
- **Thesis text** (primary): e.g. *"Rates fall 150bp by end of 2027, AI capex keeps growing, but tariffs squeeze hardware margins…"*
- **Horizon**: 6M · 1Y · 2Y · 3Y · 5Y
- **Macro sliders**: each shows today's value from FRED as a baseline tick
  - Fed funds rate · 10Y Treasury yield · 2s10s curve · CPI inflation · Unemployment rate · Monthly payrolls · Real GDP growth · Consumer spending growth · USD index change · High-yield credit spread · VIX (risk appetite)
  - Commodities: WTI oil · Natural gas · Copper · Gold
  - Policy: corporate tax rate change · tariff level
- **Event tags**: preset chips plus custom ones, each with optional probability and timing. Presets: Recession · Soft landing · Stagflation · Fed cut cycle · Fed hike cycle · Tariff escalation · Trade deal · China stimulus · AI capex boom · AI capex bust · Oil supply shock · Banking stress · Election outcome · Major product launch · M&A target · Activist stake · Regulatory approval/denial · Litigation outcome · CEO change
- **Company-specific overrides** (optional): revenue growth, margin, multiple, buyback rate
- **Toggle**: include analyst consensus in Claude's context (default **off**, so the projection stays independent of analyst opinion)

**Context sent to Claude**: fundamentals snapshot, 5Y financial history, price summary, recent news/press-release headlines, FRED macro baseline, your sliders, tags and text.

**Output** (structured JSON, rendered as UI):
- Bear / Base / Bull scenarios: price, probability, assumed revenue, margin, EPS, multiple, so the math is visible (price = EPS × multiple)
- Probability-weighted expected price and a fan chart
- Sensitivity table: how each macro variable moves the base case
- Key drivers, key risks, *what would invalidate this thesis*, and signposts to watch
- Follow-up chat: "what if rates stay at 5%?" re-runs the projection against the same snapshot

**Model**: Claude Opus 5.5 (`claude-opus-5-5`), adaptive thinking, streaming, structured outputs, with the server-side refusal fallback enabled. The optional web-search tool fetches the latest news.

## 5. Data sources (adapter architecture: swap providers without touching UI)

| Need | Primary | Free / fallback |
|---|---|---|
| Fundamentals, ratios, estimates, screener universe | Financial Modeling Prep (FMP), paid tier | Finnhub free tier |
| Prices (EOD + intraday) | FMP | Finnhub / Polygon |
| Company news | FMP / Finnhub | — |
| Press releases | FMP | Finnhub |
| Analyst ratings, price targets, up/downgrades | FMP | Finnhub (recommendation trends) |
| Institutional holders (13F), insider trades (Form 4), filings | SEC EDGAR (free, official) | FMP |
| Macro baseline (rates, CPI, jobs, GDP, commodities) | FRED (free key) | — |
| Projections | Anthropic API | — |

Screening runs **locally**: a nightly/on-demand job pulls bulk fundamentals for your chosen exchanges into a local SQLite cache. Dozens of sliders then filter thousands of companies instantly, with no API call per slider move.

API keys live in the **macOS Keychain**, never in files.

## 6. Build phases

| Phase | Deliverable |
|---|---|
| 0. Foundation | App shell, sidebar nav, settings + Keychain keys, provider interface, **mock provider with fixtures** (app fully usable without keys), SQLite cache |
| 1. Search + Overview | Search, company page with all sections, real FMP/EDGAR/FRED adapters |
| 2. Thesis Profiles | Parameter registry, slider UI, weights/must-haves, fit score, sector percentiles, saved profiles, universe sync |
| 3. Hypothesis Creator | Thesis input, macro sliders with FRED baselines, tags, Claude streaming projection, scenario cards, fan chart, follow-up chat |
| 4. Journal & polish | Thesis journal with snapshots, watchlists, export (Markdown/PDF), keyboard shortcuts, .dmg packaging + signing |

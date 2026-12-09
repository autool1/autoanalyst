import Foundation

// MARK: - Rules and events

public struct AlertRule: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case priceAbove = "Price rises above"
        case priceBelow = "Price falls below"
        case dailyMove = "Daily move larger than"
        case newFiling = "New SEC filing"
        case insiderBuying = "Insider open-market purchase"
        case screenerChange = "Screener top list changes"
        case journalTargets = "Hypothesis hits a target or its horizon"
        case specialSituation = "Spin-off, tender offer, merger vote or activist stake"

        public var id: String { rawValue }
        public var needsTicker: Bool { self == .priceAbove || self == .priceBelow }
        public var allowsWatchlist: Bool { self == .dailyMove || self == .newFiling || self == .insiderBuying || self == .specialSituation }
        public var needsLevel: Bool { self == .priceAbove || self == .priceBelow || self == .dailyMove }
    }

    public var id: UUID
    public var kind: Kind
    /// nil = every watchlist company (for kinds that allow it).
    public var ticker: String?
    /// Price level, or percent move for `dailyMove`.
    public var level: Double?
    /// For `newFiling`: forms to watch (empty = 8-K, 10-Q, 10-K).
    public var forms: [String]
    /// For `screenerChange`.
    public var profileID: UUID?
    public var topN: Int
    public var enabled: Bool

    public init(id: UUID = UUID(), kind: Kind, ticker: String? = nil, level: Double? = nil, forms: [String] = [],
                profileID: UUID? = nil, topN: Int = 10, enabled: Bool = true) {
        self.id = id
        self.kind = kind
        self.ticker = ticker
        self.level = level
        self.forms = forms
        self.profileID = profileID
        self.topN = topN
        self.enabled = enabled
    }

    public var watchedForms: Set<String> { forms.isEmpty ? ["8-K", "10-Q", "10-K"] : Set(forms.map { $0.uppercased() }) }

    public var summary: String {
        switch kind {
        case .priceAbove, .priceBelow: return "\(ticker ?? "?") \(kind.rawValue.lowercased()) \(level.map { String(format: "%.2f", $0) } ?? "?")"
        case .dailyMove: return "\(ticker ?? "Watchlist"): daily move larger than \(level.map { String(format: "%.1f%%", $0) } ?? "?")"
        case .newFiling: return "\(ticker ?? "Watchlist"): new \(watchedForms.sorted().joined(separator: "/"))"
        case .insiderBuying: return "\(ticker ?? "Watchlist"): insider open-market purchase"
        case .screenerChange: return "Screener top \(topN) changes"
        case .journalTargets: return "Saved hypotheses: bear/bull target crossed or horizon reached"
        case .specialSituation: return "\(ticker ?? "Watchlist"): spin-off, tender offer, going private, merger vote or activist stake"
        }
    }
}

public struct AlertEvent: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var ruleID: UUID?
    public var ticker: String?
    public var title: String
    public var body: String
    public var read: Bool

    public init(id: UUID = UUID(), date: Date = Date(), ruleID: UUID?, ticker: String?, title: String, body: String, read: Bool = false) {
        self.id = id
        self.date = date
        self.ruleID = ruleID
        self.ticker = ticker
        self.title = title
        self.body = body
        self.read = read
    }
}

/// What the engine remembers between runs so each alert fires once.
public struct AlertState: Codable, Hashable, Sendable {
    /// Price rules fire when the condition becomes true and re-arm when it becomes false again.
    public var conditionWasTrue: [UUID: Bool] = [:]
    public var seenFilings: [String: Set<String>] = [:]
    public var seenInsider: [String: Set<String>] = [:]
    public var lastTop: [UUID: [String]] = [:]
    /// "ticker|yyyy-mm-dd" for daily-move alerts already sent.
    public var dailyMoveSent: Set<String> = []
    /// "hypothesisID|bear" etc.
    public var journalSent: Set<String> = []
    /// Accession numbers of special-situation filings already seen (nil until the first check).
    public var seenSituations: Set<String>?

    public init() {}
}

/// Everything the engine needs from one monitoring pass.
public struct MonitorSnapshot: Sendable {
    public var quotes: [String: Quote]
    public var filings: [String: [Filing]]
    public var insiders: [String: [InsiderTransaction]]
    public var topByProfile: [UUID: [String]]
    public var profileNames: [UUID: String]
    public var hypotheses: [SavedHypothesis]
    public var watchlist: [String]
    /// Normalized parameter values per ticker, for hypotheses' kill criteria.
    public var metrics: [String: [String: Double]]
    /// Recent special situations (fetched only when a rule needs them).
    public var specialSituations: [SpecialSituation] = []

    public init(quotes: [String: Quote] = [:], filings: [String: [Filing]] = [:], insiders: [String: [InsiderTransaction]] = [:],
                topByProfile: [UUID: [String]] = [:], profileNames: [UUID: String] = [:], hypotheses: [SavedHypothesis] = [],
                watchlist: [String] = [], metrics: [String: [String: Double]] = [:]) {
        self.metrics = metrics
        self.quotes = quotes
        self.filings = filings
        self.insiders = insiders
        self.topByProfile = topByProfile
        self.profileNames = profileNames
        self.hypotheses = hypotheses
        self.watchlist = watchlist
    }
}

public enum AlertEngine {
    /// Tickers whose hypotheses have kill criteria (they need a quote and metrics on every pass).
    public static func killCriteriaTickers(_ hypotheses: [SavedHypothesis]) -> Set<String> {
        Set(hypotheses.filter { !$0.killCriteria.isEmpty }.map(\.input.ticker))
    }

    /// Tickers the rules need quotes / filings / insider data for.
    public static func tickers(for rules: [AlertRule], watchlist: [String], hypotheses: [SavedHypothesis])
        -> (quotes: Set<String>, filings: Set<String>, insiders: Set<String>) {
        var q = Set<String>(), f = Set<String>(), i = Set<String>()
        for r in rules where r.enabled {
            let targets = r.ticker.map { [$0] } ?? watchlist
            switch r.kind {
            case .priceAbove, .priceBelow, .dailyMove: q.formUnion(targets)
            case .newFiling: f.formUnion(targets)
            case .insiderBuying: i.formUnion(targets)
            case .journalTargets: q.formUnion(hypotheses.map(\.input.ticker))
            case .screenerChange, .specialSituation: break
            }
        }
        return (q, f, i)
    }

    public static func evaluate(rules: [AlertRule], snapshot s: MonitorSnapshot, state: AlertState,
                                now: Date = Date()) -> (events: [AlertEvent], state: AlertState) {
        var st = state
        var events: [AlertEvent] = []
        let today = DateFormats.ymd.string(from: now)

        for r in rules where r.enabled {
            switch r.kind {
            case .priceAbove, .priceBelow:
                guard let t = r.ticker, let level = r.level, let q = s.quotes[t] else { continue }
                let condition = r.kind == .priceAbove ? q.price > level : q.price < level
                let was = st.conditionWasTrue[r.id]
                st.conditionWasTrue[r.id] = condition
                // First evaluation only arms the rule; it never fires on stale conditions.
                if condition, was == false {
                    events.append(AlertEvent(ruleID: r.id, ticker: t, title: "\(t) \(r.kind == .priceAbove ? "above" : "below") \(String(format: "%.2f", level))",
                                             body: "Now \(String(format: "%.2f", q.price))."))
                }

            case .dailyMove:
                guard let threshold = r.level else { continue }
                for t in r.ticker.map({ [$0] }) ?? s.watchlist {
                    guard let pct = s.quotes[t]?.percentChange, abs(pct) >= threshold else { continue }
                    let key = "\(t)|\(today)"
                    guard !st.dailyMoveSent.contains(key) else { continue }
                    st.dailyMoveSent.insert(key)
                    events.append(AlertEvent(ruleID: r.id, ticker: t, title: "\(t) \(pct >= 0 ? "up" : "down") \(String(format: "%.1f", abs(pct)))% today",
                                             body: "Price \(String(format: "%.2f", s.quotes[t]?.price ?? 0))."))
                }

            case .newFiling:
                for t in r.ticker.map({ [$0] }) ?? s.watchlist {
                    guard let filings = s.filings[t] else { continue }
                    let relevant = filings.filter { r.watchedForms.contains($0.form.uppercased()) }
                    let ids = Set(relevant.map(\.accessionNumber))
                    if let seen = st.seenFilings[t] {
                        for f in relevant where !seen.contains(f.accessionNumber) {
                            events.append(AlertEvent(ruleID: r.id, ticker: t, title: "\(t) filed a \(f.form)",
                                                     body: (f.description ?? "") + (f.items.map { " (items \($0))" } ?? "")))
                        }
                        st.seenFilings[t] = seen.union(ids)
                    } else {
                        st.seenFilings[t] = ids          // first run: remember, don't alert
                    }
                }

            case .insiderBuying:
                for t in r.ticker.map({ [$0] }) ?? s.watchlist {
                    guard let txs = s.insiders[t] else { continue }
                    let buys = txs.filter { $0.code == "P" }
                    let ids = Set(buys.map(\.id))
                    if let seen = st.seenInsider[t] {
                        let fresh = buys.filter { !seen.contains($0.id) }
                        if !fresh.isEmpty {
                            let names = Set(fresh.map(\.name))
                            let shares = fresh.reduce(0) { $0 + $1.change }
                            events.append(AlertEvent(ruleID: r.id, ticker: t,
                                                     title: "\(t): insider buying (\(names.count) insider\(names.count == 1 ? "" : "s"))",
                                                     body: "\(names.sorted().joined(separator: ", ")) bought \(Int(shares)) shares on the open market."))
                        }
                        st.seenInsider[t] = seen.union(ids)
                    } else {
                        st.seenInsider[t] = ids
                    }
                }

            case .screenerChange:
                guard let pid = r.profileID, let top = s.topByProfile[pid] else { continue }
                let current = Array(top.prefix(r.topN))
                if let previous = st.lastTop[pid] {
                    let entered = current.filter { !previous.contains($0) }
                    let left = previous.filter { !current.contains($0) }
                    if !entered.isEmpty || !left.isEmpty {
                        var body = ""
                        if !entered.isEmpty { body += "Entered: \(entered.joined(separator: ", ")). " }
                        if !left.isEmpty { body += "Left: \(left.joined(separator: ", "))." }
                        events.append(AlertEvent(ruleID: r.id, ticker: nil,
                                                 title: "\(s.profileNames[pid] ?? "Profile"): top \(r.topN) changed", body: body))
                    }
                }
                st.lastTop[pid] = current

            case .specialSituation:
                let watch = Set(r.ticker.map { [$0] } ?? s.watchlist)
                let relevant = s.specialSituations.filter { ($0.ticker.map(watch.contains) ?? false) }
                if let seen = st.seenSituations {
                    for x in relevant where !seen.contains(x.latestAccession) {
                        events.append(AlertEvent(ruleID: r.id, ticker: x.ticker, title: "\(x.ticker ?? x.company): \(x.kind.rawValue.lowercased())",
                                                 body: "\(x.latestForm) filed \(DateFormats.ymd.string(from: x.lastFiled))"
                                                     + (x.otherParties.isEmpty ? "" : " · \(x.otherParties.prefix(2).joined(separator: ", "))")
                                                     + ". \(x.kind.explanation)"))
                    }
                    st.seenSituations = seen.union(relevant.map(\.latestAccession))
                } else {
                    st.seenSituations = Set(relevant.map(\.latestAccession))       // first check: remember, don't alert
                }

            case .journalTargets:
                for h in s.hypotheses {
                    guard let p = h.projection, let q = s.quotes[h.input.ticker] else { continue }
                    let hid = h.id.uuidString
                    if let bear = p.scenario("bear"), q.price <= bear.priceTarget, st.journalSent.insert("\(hid)|bear").inserted {
                        events.append(AlertEvent(ruleID: r.id, ticker: h.input.ticker, title: "\(h.input.ticker) reached its bear-case target",
                                                 body: "\(h.title): \(String(format: "%.2f", q.price)) vs bear \(String(format: "%.2f", bear.priceTarget)). Time for a check-in."))
                    }
                    if let bull = p.scenario("bull"), q.price >= bull.priceTarget, st.journalSent.insert("\(hid)|bull").inserted {
                        events.append(AlertEvent(ruleID: r.id, ticker: h.input.ticker, title: "\(h.input.ticker) reached its bull-case target",
                                                 body: "\(h.title): \(String(format: "%.2f", q.price)) vs bull \(String(format: "%.2f", bull.priceTarget))."))
                    }
                    let horizonEnd = h.createdAt.addingTimeInterval(Double(p.horizonMonths) * 30.4375 * 86_400)
                    if now >= horizonEnd, st.journalSent.insert("\(hid)|horizon").inserted {
                        events.append(AlertEvent(ruleID: r.id, ticker: h.input.ticker, title: "Horizon reached: \(h.title)",
                                                 body: "Expected \(String(format: "%.2f", p.expectedPrice)); now \(String(format: "%.2f", q.price))."))
                    }
                }
            }
        }
        // Kill criteria are always checked: writing one is the opt-in. Alert once when a criterion breaks;
        // it re-arms if the value recovers. No data → no change.
        for h in s.hypotheses where !h.killCriteria.isEmpty {
            let t = h.input.ticker
            let values = KillCriteria.values(metrics: s.metrics[t] ?? [:], price: s.quotes[t]?.price)
            for status in KillCriteria.evaluate(h.killCriteria, values: values) {
                let key = "\(h.id.uuidString)|kill|\(status.criterion.id.uuidString)"
                switch status.state {
                case .broken:
                    guard st.journalSent.insert(key).inserted, let v = status.value else { continue }
                    let c = status.criterion
                    events.append(AlertEvent(ruleID: nil, ticker: t, title: "\(t) thesis kill criterion broken",
                                             body: "\(h.title): \(c.summary) (now \(c.format(v)))." + (c.note.isEmpty ? "" : " \(c.note)")))
                case .holding:
                    st.journalSent.remove(key)
                case .noData:
                    break
                }
            }
        }
        // Keep the daily-move memory small.
        st.dailyMoveSent = st.dailyMoveSent.filter { $0.hasSuffix(today) }
        return (events, st)
    }

    public static let defaultRules: [AlertRule] = [
        AlertRule(kind: .dailyMove, level: 5),
        AlertRule(kind: .newFiling, forms: ["8-K", "10-Q", "10-K"]),
        AlertRule(kind: .insiderBuying),
        AlertRule(kind: .journalTargets),
        AlertRule(kind: .specialSituation),
    ]
}

// MARK: - Daily brief

public struct DailyBrief: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var markdown: String
    public var model: String

    public init(id: UUID = UUID(), date: Date = Date(), markdown: String, model: String) {
        self.id = id
        self.date = date
        self.markdown = markdown
        self.model = model
    }
}

public enum DailyBriefBuilder {
    public static let systemPrompt = """
    You write a short morning research brief for one person's watchlist, for a personal research app. \
    Research and education only: no buy/sell advice. Lead with the two or three things that actually \
    matter today (big moves with a reason, material filings, insider buying, macro data that touches \
    these companies), then a compact line per company that had news, then anything to watch. Skip \
    companies with nothing new. Use only the data provided; say when a move has no visible explanation. \
    Markdown, under 400 words.
    """

    public struct CompanyDay: Sendable {
        public let ticker: String
        public let name: String
        public let quote: Quote?
        public let headlines: [String]
        public let filings: [Filing]
        public let insiderBuys: [InsiderTransaction]
        public init(ticker: String, name: String, quote: Quote?, headlines: [String], filings: [Filing], insiderBuys: [InsiderTransaction]) {
            self.ticker = ticker
            self.name = name
            self.quote = quote
            self.headlines = headlines
            self.filings = filings
            self.insiderBuys = insiderBuys
        }
    }

    public static func prompt(date: Date, companies: [CompanyDay], macro: [String], alerts: [AlertEvent]) -> String {
        var s = "# Date\n\(DateFormats.ymd.string(from: date))\n\n# Macro (latest readings)\n" + macro.joined(separator: "\n") + "\n"
        if !alerts.isEmpty {
            s += "\n# Alerts since the last brief\n" + alerts.map { "- \($0.title): \($0.body)" }.joined(separator: "\n") + "\n"
        }
        s += "\n# Watchlist\n"
        for c in companies {
            s += "\n## \(c.ticker) — \(c.name)\n"
            if let q = c.quote {
                s += "Price \(String(format: "%.2f", q.price))" + (q.percentChange.map { String(format: " (%+.2f%% on the day)", $0) } ?? "") + "\n"
            }
            if !c.filings.isEmpty {
                s += "New filings: " + c.filings.map { "\($0.form) \(DateFormats.ymd.string(from: $0.filedAt))" + ($0.items.map { " items \($0)" } ?? "") + ($0.description.map { " — \($0)" } ?? "") }
                    .joined(separator: "; ") + "\n"
            }
            if !c.insiderBuys.isEmpty {
                s += "Insider purchases: " + c.insiderBuys.map { "\($0.name) \(Int($0.change)) sh on \($0.transactionDate)" }.joined(separator: "; ") + "\n"
            }
            if !c.headlines.isEmpty { s += c.headlines.prefix(6).map { "- \($0)" }.joined(separator: "\n") + "\n" }
        }
        s += "\nWrite today's brief."
        return s
    }
}

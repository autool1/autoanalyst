import Foundation

/// Corporate events found through SEC filings: spin-offs, tender offers, buyback tenders, going-private
/// deals, merger votes and new activist stakes. One entry per company and kind, however many amendments.
public struct SpecialSituation: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case spinOff = "Spin-off"
        case tenderOffer = "Tender offer"
        case buybackTender = "Buyback tender"
        case goingPrivate = "Going private"
        case mergerVote = "Merger vote"
        case activistStake = "Activist stake"

        public var id: String { rawValue }

        /// SEC forms (root forms, amendments included) that signal this kind.
        public var forms: [String] {
            switch self {
            case .spinOff: return ["10-12B"]
            case .tenderOffer: return ["SC TO-T", "SC 14D9"]
            case .buybackTender: return ["SC TO-I"]
            case .goingPrivate: return ["SC 13E3"]
            case .mergerVote: return ["DEFM14A", "PREM14A"]
            case .activistStake: return ["SCHEDULE 13D", "SC 13D"]
            }
        }

        /// New activist stakes only: their many amendments are mostly small updates.
        var initialFilingsOnly: Bool { self == .activistStake }

        public var explanation: String {
            switch self {
            case .spinOff: return "A business is being separated into its own listed company (Form 10)."
            case .tenderOffer: return "Someone is offering to buy the company's shares directly from shareholders."
            case .buybackTender: return "The company is offering to buy back its own shares, usually at a premium."
            case .goingPrivate: return "Insiders or a controlling holder are taking the company private (Schedule 13E-3)."
            case .mergerVote: return "Shareholders vote on a merger (definitive or preliminary merger proxy)."
            case .activistStake: return "An investor has disclosed a stake of 5% or more with intent to influence (Schedule 13D)."
            }
        }
    }

    public var id: String { kind.rawValue + "|" + (cik ?? company) }
    public let kind: Kind
    public let company: String
    public let ticker: String?
    public let cik: String?
    /// Other names on the filings (bidder, activist, parent…).
    public let otherParties: [String]
    public let firstFiled: Date
    public let lastFiled: Date
    public let filingCount: Int
    public let latestForm: String
    public let latestAccession: String
    public let documentURL: URL?

    public init(kind: Kind, company: String, ticker: String?, cik: String?, otherParties: [String], firstFiled: Date, lastFiled: Date,
                filingCount: Int, latestForm: String, latestAccession: String, documentURL: URL?) {
        self.kind = kind
        self.company = company
        self.ticker = ticker
        self.cik = cik
        self.otherParties = otherParties
        self.firstFiled = firstFiled
        self.lastFiled = lastFiled
        self.filingCount = filingCount
        self.latestForm = latestForm
        self.latestAccession = latestAccession
        self.documentURL = documentURL
    }

    /// As a Filing, to read its document with the filings provider.
    public var filing: Filing {
        Filing(accessionNumber: latestAccession, form: latestForm, filedAt: lastFiled, reportDate: nil, description: kind.rawValue,
               items: nil, documentURL: documentURL, indexURL: documentURL?.deletingLastPathComponent())
    }
}

public protocol SpecialSituationsProvider: Sendable {
    /// Situations with a filing in the last `days` days, newest first.
    func specialSituations(days: Int) async throws -> [SpecialSituation]
}

public enum SpecialSituationsSearch {
    struct Hit: Hashable, Sendable {
        let form: String
        let date: Date
        let accession: String
        let fileName: String
        let names: [String]
        let ciks: [String]
    }

    /// "RAPID MICRO BIOSYSTEMS, INC.  (RPID)  (CIK 0001380106)" → name, ticker, CIK.
    static func parseDisplayName(_ s: String) -> (name: String, ticker: String?, cik: String?) {
        var name = s
        var cik: String?
        var ticker: String?
        if let r = name.range(of: #"\s*\(CIK (\d+)\)\s*$"#, options: .regularExpression) {
            cik = String(name[r]).filter(\.isNumber)
            name.removeSubrange(r)
        }
        if let r = name.range(of: #"\s*\(([A-Z0-9.\-, ]+)\)\s*$"#, options: .regularExpression) {
            let inside = name[r].trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
            ticker = inside.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
            name.removeSubrange(r)
        }
        return (name.trimmingCharacters(in: .whitespaces), ticker?.isEmpty == false ? ticker : nil, cik)
    }

    static func parse(_ data: Data) -> (hits: [Hit], total: Int) {
        struct Response: Decodable {
            struct Hits: Decodable {
                struct Total: Decodable { let value: Int }
                struct Item: Decodable {
                    struct Source: Decodable {
                        let form: String?
                        let file_date: String?
                        let adsh: String?
                        let display_names: [String]?
                        let ciks: [String]?
                    }
                    let _id: String
                    let _source: Source
                }
                let total: Total
                let hits: [Item]
            }
            let hits: Hits
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return ([], 0) }
        let hits = r.hits.hits.compactMap { item -> Hit? in
            let s = item._source
            guard let form = s.form, let ds = s.file_date, let date = DateFormats.ymd.date(from: ds), let adsh = s.adsh else { return nil }
            let file = item._id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
            return Hit(form: form, date: date, accession: adsh, fileName: file, names: s.display_names ?? [], ciks: s.ciks ?? [])
        }
        return (hits, r.hits.total.value)
    }

    /// One situation per kind and subject company: the first name on the filing, preferring one with a ticker.
    static func group(_ hits: [Hit], kind: SpecialSituation.Kind) -> [SpecialSituation] {
        var byKey: [String: [Hit]] = [:]
        for h in hits {
            if kind.initialFilingsOnly && h.form.hasSuffix("/A") { continue }
            let parsed = h.names.map(parseDisplayName)
            guard let subject = parsed.first(where: { $0.ticker != nil }) ?? parsed.first else { continue }
            byKey[subject.cik ?? subject.name, default: []].append(h)
        }
        return byKey.compactMap { _, hs in
            let sorted = hs.sorted { $0.date < $1.date }
            guard let first = sorted.first, let last = sorted.last else { return nil }
            let parsed = last.names.map(parseDisplayName)
            guard let subject = parsed.first(where: { $0.ticker != nil }) ?? parsed.first else { return nil }
            let others = Array(Set(sorted.flatMap { $0.names.map(parseDisplayName) }.map(\.name)).subtracting([subject.name])).sorted()
            let folderCIK = last.ciks.first.flatMap { Int($0) }
            let url = folderCIK.flatMap { cik in
                URL(string: "https://www.sec.gov/Archives/edgar/data/\(cik)/\(last.accession.replacingOccurrences(of: "-", with: ""))/\(last.fileName)")
            }
            return SpecialSituation(kind: kind, company: subject.name, ticker: subject.ticker, cik: subject.cik, otherParties: others,
                                    firstFiled: first.date, lastFiled: last.date, filingCount: sorted.count, latestForm: last.form,
                                    latestAccession: last.accession, documentURL: url)
        }
    }

    static func url(forms: [String], from: Date, to: Date, offset: Int) -> URL {
        var c = URLComponents(string: "https://efts.sec.gov/LATEST/search-index")!
        c.queryItems = [URLQueryItem(name: "forms", value: forms.joined(separator: ",")),
                        URLQueryItem(name: "dateRange", value: "custom"),
                        URLQueryItem(name: "startdt", value: DateFormats.ymd.string(from: from)),
                        URLQueryItem(name: "enddt", value: DateFormats.ymd.string(from: to))]
        if offset > 0 { c.queryItems?.append(URLQueryItem(name: "from", value: String(offset))) }
        return c.url!
    }
}

extension EdgarProvider: SpecialSituationsProvider {
    /// Uses the SEC's full-text search (up to 300 filings per kind).
    public func specialSituations(days: Int) async throws -> [SpecialSituation] {
        guard isConfigured else { throw ProviderError.missingConfiguration("SEC contact e-mail (required by the SEC for EDGAR access)") }
        let to = Date(), from = to.addingTimeInterval(-Double(days) * 86_400)
        var out: [SpecialSituation] = []
        for kind in SpecialSituation.Kind.allCases {
            var hits: [SpecialSituationsSearch.Hit] = []
            var offset = 0
            repeat {
                let page = SpecialSituationsSearch.parse(try await httpClient.get(SpecialSituationsSearch.url(forms: kind.forms, from: from, to: to, offset: offset)))
                hits += page.hits
                offset += page.hits.count
                if page.hits.isEmpty || offset >= page.total { break }
            } while offset < 300
            out += SpecialSituationsSearch.group(hits, kind: kind)
        }
        return out.sorted { $0.lastFiled > $1.lastFiled }
    }
}

// MARK: - Claude summary

public struct SituationSummary: Codable, Hashable, Sendable {
    public let whatIsHappening: String
    public let keyTerms: [String]
    public let timeline: [String]
    public let conditions: [String]
    public let whyItMatters: String

    public init(whatIsHappening: String, keyTerms: [String], timeline: [String], conditions: [String], whyItMatters: String) {
        self.whatIsHappening = whatIsHappening
        self.keyTerms = keyTerms
        self.timeline = timeline
        self.conditions = conditions
        self.whyItMatters = whyItMatters
    }

    public static var jsonSchema: [String: Any] {
        let list: [String: Any] = ["type": "array", "items": ["type": "string"]]
        return ["type": "object", "additionalProperties": false,
                "properties": ["whatIsHappening": ["type": "string"], "keyTerms": list, "timeline": list, "conditions": list,
                               "whyItMatters": ["type": "string"]],
                "required": ["conditions", "keyTerms", "timeline", "whatIsHappening", "whyItMatters"]]
    }

    public static let systemPrompt = """
    You summarise an SEC filing about a corporate event (spin-off, tender offer, buyback tender, going-private \
    deal, merger vote or activist stake) for a research app. Research and education only: no buy/sell advice. \
    Use only the filing. whatIsHappening: two sentences in plain English. keyTerms: price per share, premium, \
    exchange ratio, consideration, stake size, financing, as stated. timeline: dated steps (expiration, record \
    date, vote, expected closing). conditions: what must happen first (minimum tender, approvals, financing). \
    whyItMatters: one or two sentences on what it could mean for shareholders of the company concerned.
    """

    public static func prompt(_ s: SpecialSituation, document: FilingDocument) -> String {
        "Event type: \(s.kind.rawValue)\nCompany: \(s.company)\(s.ticker.map { " (\($0))" } ?? "")\nOther parties: \(s.otherParties.joined(separator: "; "))\n"
            + "Filing: \(s.latestForm) filed \(DateFormats.ymd.string(from: s.lastFiled))\n\n"
            + String(document.fullText.prefix(120_000)) + "\n\nSummarise the event."
    }
}

public extension FilingAnalyst {
    func summarize(_ s: SpecialSituation, document: FilingDocument) async throws -> SituationSummary {
        var final: AnthropicClient.ClaudeResponse?
        for try await event in client.stream(system: SituationSummary.systemPrompt,
                                             messages: [.init(role: "user", content: SituationSummary.prompt(s, document: document))],
                                             schema: SituationSummary.jsonSchema, maxTokens: 8_000) {
            if case .done(let r) = event { final = r }
        }
        guard let r = final else { throw AnthropicClient.ClaudeError.api("Stream ended early.") }
        return try ResearchAssistant.decode(SituationSummary.self, from: r.text)
    }
}

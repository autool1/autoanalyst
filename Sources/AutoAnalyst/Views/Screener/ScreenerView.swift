import AutoAnalystCore
import SwiftUI

@MainActor
struct ScreenerView: View {
    @Environment(AppState.self) private var state
    @State private var selectedID: UUID?
    @State private var renaming = false
    @State private var newName = ""
    @State private var showingIdea = false
    @State private var showingBacktest = false

    private var index: Int? {
        guard !state.profiles.isEmpty else { return nil }
        if let id = selectedID, let i = state.profiles.firstIndex(where: { $0.id == id }) { return i }
        return 0
    }

    var body: some View {
        @Bindable var state = state
        HSplitView {
            VStack(spacing: 0) {
                profileBar
                Divider()
                if let i = index {
                    ProfileEditor(profile: $state.profiles[i])
                } else {
                    ContentUnavailableView("No profiles", systemImage: "slider.horizontal.3")
                }
            }
            .frame(minWidth: 420, idealWidth: 470, maxWidth: 620)

            VStack(spacing: 0) {
                syncBar
                Divider()
                if let i = index {
                    ResultsList(profile: state.profiles[i])
                }
            }
            .frame(minWidth: 480)
        }
        .navigationTitle("Thesis Profiles")
        .onChange(of: state.profiles) { state.saveProfiles() }
        .sheet(isPresented: $showingBacktest) {
            if let i = index { BacktestSheet(profile: state.profiles[i]) }
        }
        .sheet(isPresented: $showingIdea) {
            IdeaToProfileSheet { profile in
                state.profiles.append(profile)
                selectedID = profile.id
            }
        }
        .alert("Rename profile", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { if let i = index, !newName.isEmpty { state.profiles[i].name = newName } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var profileBar: some View {
        HStack {
            Picker("Profile", selection: Binding(get: { index.map { state.profiles[$0].id } }, set: { selectedID = $0 })) {
                ForEach(state.profiles) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden()
            Button {
                showingIdea = true
            } label: {
                Label("From an idea…", systemImage: "sparkles")
            }
            .help("Describe what you're looking for in plain English and Claude sets up the sliders.")
            Button {
                showingBacktest = true
            } label: {
                Label("Backtest", systemImage: "clock.arrow.circlepath")
            }
            .disabled(index == nil)
            .help("How this profile's top picks would have done in past years, using point-in-time SEC data.")
            Menu {
                Button("New empty profile") {
                    let p = ThesisProfile(name: "New profile")
                    state.profiles.append(p); selectedID = p.id
                }
                Button("Duplicate") {
                    guard let i = index else { return }
                    var p = state.profiles[i]
                    p.id = UUID(); p.name += " copy"; p.createdAt = Date()
                    state.profiles.append(p); selectedID = p.id
                }
                Button("Rename…") { if let i = index { newName = state.profiles[i].name; renaming = true } }
                Button("Export profile…") { if let i = index { ArchiveActions.exportProfile(state.profiles[i]) } }
                Button("Import profile…") { ArchiveActions.importArchive(state) }
                Button("Export results as CSV…") {
                    if let i = index {
                        let p = state.profiles[i]
                        ArchiveActions.saveText(CSV.screenResults(Screener.run(p, universe: state.universe, customMetrics: state.customMetrics), profile: p), suggestedName: p.name, ext: "csv")
                    }
                }
                Divider()
                Button("Add starter profiles") { state.profiles.append(contentsOf: ThesisProfile.starterProfiles) }
                Button("Delete", role: .destructive) {
                    guard let i = index, state.profiles.count > 1 else { return }
                    state.profiles.remove(at: i); selectedID = state.profiles.first?.id
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(10)
    }

    private static func describe(_ phase: OwnershipSync.Phase) -> String {
        switch phase {
        case .finding: return "13F: finding the latest SEC data set…"
        case .downloading: return "13F: downloading the data set (~100 MB)…"
        case .reading(let rows): return "13F: reading holdings (\(rows.formatted()) rows)…"
        case .matching: return "13F: matching issuers to tickers…"
        case .previousQuarter: return "13F: also reading the previous quarter, for the change…"
        }
    }

    private var syncBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(state.universe.count) companies in universe").font(.callout.weight(.medium))
                if let p = state.syncProgress {
                    ProgressView(value: p.fraction) {
                        Text("Syncing \(p.current ?? "")… \(p.done)/\(p.total)" + (p.failures > 0 ? " · \(p.failures) failed" : ""))
                            .font(.caption)
                    }
                    .frame(maxWidth: 320)
                } else if let p = state.edgarProgress {
                    ProgressView(value: Double(p.0), total: Double(max(p.1, 1))) {
                        Text("EDGAR deep sync: \(p.0)/\(p.1) SEC data sets").font(.caption)
                    }
                    .frame(maxWidth: 320)
                } else if let phase = state.ownershipPhase {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(Self.describe(phase)).font(.caption)
                    }
                } else if let s = state.shortStatus {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(s).font(.caption)
                    }
                } else if let s = state.insiderStatus {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(s).font(.caption)
                    }
                } else if let err = state.syncError {
                    Text(err).font(.caption).foregroundStyle(.red)
                } else if state.isDemo {
                    Text("Demo universe of fictional companies").font(.caption).foregroundStyle(.secondary)
                } else if state.universe.isEmpty {
                    Text("Sync to download metrics for the largest US companies (free tier: ~30 companies/min).")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let m = state.shortMessage {
                    Text(m).font(.caption).foregroundStyle(.secondary)
                } else if let m = state.insiderMessage {
                    Text(m).font(.caption).foregroundStyle(.secondary)
                } else if let m = state.ownershipMessage {
                    Text(m).font(.caption).foregroundStyle(.secondary)
                } else if let m = state.edgarMessage {
                    Text(m).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if state.isSyncing || state.isEdgarSyncing || state.isOwnershipSyncing || state.isInsiderSyncing || state.isShortSyncing {
                Button("Stop") { state.stopUniverseSync() }
            } else if !state.isDemo {
                Menu {
                    Button("EDGAR deep sync") { state.startEdgarDeepSync() }
                        .help("Adds Altman Z, Piotroski F, dilution and R&D / stock-comp / capex ratios from SEC filings (about 30 requests).")
                    Button("Institutional ownership (13F)") { state.startOwnershipSync() }
                        .help("Downloads the SEC's quarterly 13F data set (~100 MB) and estimates the share of each company held by institutions.")
                    Button("Insider ownership (Form 4)") { state.startInsiderSync() }
                        .help("Downloads eight quarters of the SEC's Form 3/4/5 data sets (~70 MB) and estimates the share held by insiders.")
                    Button("Short interest (FINRA)") { state.startShortInterestSync() }
                        .help("Downloads FINRA's latest twice-monthly short interest report (no key needed). Run the Form 4 sync first for a better float estimate.")
                    Divider()
                    Text(state.ownershipInfo.map { "13F: holdings as of \($0.period), \($0.updated) companies" } ?? "13F: not run yet")
                    Text(state.insiderInfo.map { "Form 4: \($0.quarters.last ?? "")–\($0.quarters.first ?? ""), \($0.updated) companies" } ?? "Form 4: not run yet")
                    Text(state.shortInfo.map { "Short interest: settled \($0.settlementDate), \($0.updated) companies" } ?? "Short interest: not run yet")
                } label: {
                    Label("SEC & FINRA data", systemImage: "building.columns")
                }
                .fixedSize()
                .disabled(state.universe.isEmpty)
                Button {
                    state.startUniverseSync()
                } label: {
                    Label("Sync top \(state.universeSize)", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        }
        .padding(10)
    }
}

// MARK: - Editor

@MainActor
struct ProfileEditor: View {
    @Environment(AppState.self) private var state
    @Binding var profile: ThesisProfile

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Notes: what is this thesis looking for?", text: $profile.notes, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)

                FiltersEditor(filters: $profile.filters, universe: state.universe)

                HStack {
                    Text("Criteria").font(.headline)
                    Spacer()
                    AddCriterionMenu(existing: Set(profile.criteria.map(\.parameter))) { id in
                        profile.criteria.append(Criterion(defaultFor: id))
                    }
                }
                if profile.criteria.isEmpty {
                    Text("Add parameters to describe the companies you want: valuation, growth, profitability, balance sheet, momentum…")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach($profile.criteria) { $criterion in
                    CriterionRow(criterion: $criterion) {
                        profile.criteria.removeAll { $0.parameter == criterion.parameter }
                    }
                }
                CustomCriteriaEditor(profile: $profile)
            }
            .padding(12)
        }
    }
}

@MainActor
struct AddCriterionMenu: View {
    let existing: Set<ParameterID>
    let add: (ParameterID) -> Void

    var body: some View {
        Menu {
            ForEach(ParameterGroup.allCases) { group in
                Menu(group.rawValue) {
                    ForEach(ParameterRegistry.all.filter { $0.group == group }) { def in
                        if def.source.isScreenableNow {
                            Button(Self.label(def)) { add(def.id) }
                                .disabled(existing.contains(def.id))
                        } else {
                            Button("\(def.name) (\(Self.lockReason(def.source)))") {}.disabled(true)
                        }
                    }
                }
            }
        } label: {
            Label("Add parameter", systemImage: "plus")
        }
        .fixedSize()
    }

    /// Menu label, naming where computed parameters come from.
    static func label(_ def: ParameterDefinition) -> String {
        switch def.source {
        case .edgar, .thirteenF, .form4: return "\(def.name) (SEC data)"
        case .finra: return "\(def.name) (FINRA)"
        case .peers: return "\(def.name) (vs peers)"
        default: return def.name
        }
    }

    static func lockReason(_ s: ParameterSource) -> String {
        switch s {
        case .premium: return "premium data"
        case .edgar: return "needs EDGAR deep sync"
        case .thirteenF: return "needs 13F ownership sync"
        case .form4: return "needs Form 4 ownership sync"
        case .finra: return "needs FINRA short interest sync"
        default: return ""
        }
    }
}

@MainActor
struct CriterionRow: View {
    @Binding var criterion: Criterion
    let remove: () -> Void

    var body: some View {
        let def = criterion.parameter.definition
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(def.name).font(.callout.weight(.semibold)).help([def.help, def.source.availabilityNote ?? ""].joined(separator: " "))
                if let hib = def.higherIsBetter {
                    Image(systemName: hib ? "arrow.up" : "arrow.down").font(.caption2).foregroundStyle(.secondary)
                        .help(hib ? "Higher is generally better" : "Lower is generally better")
                }
                Spacer()
                Text(criterion.rangeDescription).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            RangeSlider(lower: $criterion.lower, upper: $criterion.upper, bounds: criterion.bounds)
            HStack(spacing: 10) {
                Picker("", selection: $criterion.mode) {
                    ForEach(CriterionMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 150)
                .onChange(of: criterion.mode) {
                    // Reset the range to the new scale.
                    if criterion.mode == .sectorPercentile {
                        criterion.lower = def.higherIsBetter == false ? 0 : 50
                        criterion.upper = def.higherIsBetter == false ? 50 : 100
                    } else {
                        criterion.lower = def.defaultRange.lowerBound
                        criterion.upper = def.defaultRange.upperBound
                    }
                }
                Spacer()
                Text("Weight").font(.caption).foregroundStyle(.secondary)
                Picker("Weight", selection: $criterion.weight) {
                    ForEach(0...5, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 150)
                Toggle("Must-have", isOn: $criterion.mustHave)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Hard filter: companies outside the range (or without data) are excluded.")
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
    }
}

@MainActor
struct FiltersEditor: View {
    @Binding var filters: CategoricalFilters
    let universe: [UniverseEntry]
    @State private var expanded = false

    var body: some View {
        let sectors = Array(Set(universe.compactMap(\.sector))).sorted()
        let exchanges = Array(Set(universe.compactMap(\.exchange))).sorted()
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sectors").font(.caption.weight(.semibold))
                FlowLayout {
                    ForEach(sectors, id: \.self) { s in
                        Chip(text: s, selected: filters.sectors.contains(s)) { toggle(&filters.sectors, s) }
                    }
                }
                if exchanges.count > 1 {
                    Text("Exchanges").font(.caption.weight(.semibold))
                    FlowLayout {
                        ForEach(exchanges, id: \.self) { e in
                            Chip(text: e, selected: filters.exchanges.contains(e)) { toggle(&filters.exchanges, e) }
                        }
                    }
                }
                if !filters.excludedTickers.isEmpty {
                    Text("Excluded: \(filters.excludedTickers.sorted().joined(separator: ", "))").font(.caption)
                    Button("Clear exclusions") { filters.excludedTickers = [] }.font(.caption)
                }
            }
            .padding(.top, 6)
        } label: {
            HStack {
                Text("Filters").font(.headline)
                let n = filters.sectors.count + filters.exchanges.count
                if n > 0 { Text("\(n) active").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func toggle(_ set: inout Set<String>, _ v: String) {
        if set.contains(v) { set.remove(v) } else { set.insert(v) }
    }
}

// MARK: - Results

@MainActor
struct ResultsList: View {
    @Environment(AppState.self) private var state
    let profile: ThesisProfile

    var body: some View {
        GeometryReader { geo in content(width: geo.size.width) }
    }

    /// Rank (28) + fit (90) + company (≥160) + padding take ~300 pt; each criterion column ~90.
    static func criteriaColumns(width: CGFloat, available: Int) -> Int {
        max(0, min(available, 5, Int((width - 300) / 90)))
    }

    private func content(width: CGFloat) -> some View {
        let results = Screener.run(profile, universe: state.universe, customMetrics: state.customMetrics)
        let shownCriteria = Array(profile.criteria.prefix(Self.criteriaColumns(width: width, available: profile.criteria.count)))
        return VStack(spacing: 0) {
            HStack {
                Text("\(results.count) matches").font(.callout.weight(.semibold))
                Text("of \(state.universe.count)").font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 6)

            HStack(spacing: 8) {
                Text("#").frame(width: 28, alignment: .trailing)
                Text("Company").frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                Text("Fit").frame(width: 90, alignment: .leading)
                ForEach(shownCriteria) { c in
                    Text(c.parameter.definition.name).lineLimit(1).frame(width: 82, alignment: .trailing)
                }
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.bottom, 4)
            Divider()

            if results.isEmpty {
                ContentUnavailableView(state.universe.isEmpty ? "Universe is empty" : "No matches",
                                       systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text(state.universe.isEmpty
                                                         ? "Sync the universe to start screening."
                                                         : "Loosen a must-have criterion or widen a range."))
            } else {
                List(Array(results.prefix(300).enumerated()), id: \.element.id) { i, r in
                    ResultRow(rank: i + 1, result: r, shownCriteria: shownCriteria)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { state.openCompany(r.entry.ticker) }
                        .contextMenu {
                            Button("Open company") { state.openCompany(r.entry.ticker) }
                            Button("Open in Hypothesis Creator") { state.openInHypothesisCreator(r.entry.ticker) }
                            Button(state.watchlist.contains(r.entry.ticker) ? "Remove from watchlist" : "Add to watchlist") {
                                state.toggleWatchlist(r.entry.ticker)
                            }
                            Button("Exclude from this profile") { exclude(r.entry.ticker) }
                        }
                }
                .listStyle(.plain)
            }
        }
    }

    private func exclude(_ ticker: String) {
        guard let i = state.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        state.profiles[i].filters.excludedTickers.insert(ticker)
    }
}

@MainActor
struct ResultRow: View {
    let rank: Int
    let result: ScreenResult
    let shownCriteria: [Criterion]

    var body: some View {
        HStack(spacing: 8) {
            Text("\(rank)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(result.entry.ticker).font(.callout.monospaced().weight(.semibold))
                    Text(result.entry.name).lineLimit(1)
                }
                Text([result.entry.sector, result.entry.value(.marketCap).map(ParameterUnit.millions.format)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            FitBar(score: result.fitScore, coverage: result.coverage).frame(width: 90)
            ForEach(shownCriteria) { c in
                let d = result.details.first { $0.parameter == c.parameter }
                Text(Fmt.param(c.parameter, d?.rawValue))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(d?.rawValue == nil ? Color.secondary : (d?.passed == true ? Color.primary : Color.orange))
                    .frame(width: 82, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
    }
}

@MainActor
struct FitBar: View {
    let score: Double
    let coverage: Double

    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule().fill(color).frame(width: g.size.width * score / 100)
                }
            }
            .frame(height: 6)
            Text(String(format: "%.0f", score)).font(.caption.monospacedDigit()).frame(width: 24, alignment: .trailing)
        }
        .help(String(format: "Fit %.0f/100 · data coverage %.0f%%", score, coverage * 100))
        .opacity(coverage < 0.6 ? 0.55 : 1)
    }

    private var color: Color { score >= 75 ? .green : (score >= 50 ? .orange : .red) }
}

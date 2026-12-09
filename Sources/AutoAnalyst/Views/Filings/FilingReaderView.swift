import AutoAnalystCore
import Charts
import SwiftUI

/// Reads a 10-K / 10-Q / 8-K: the reported numbers with their history and sector context, the
/// document text by section, and Claude explanations, Q&A and a summary.
@MainActor
struct FilingReaderView: View {
    @Environment(AppState.self) private var state
    let company: CompanyViewModel
    @State private var question = ""
    @State private var mode: Mode = .read

    enum Mode: String, CaseIterable, Identifiable {
        case read = "Read a filing", risks = "Risk-factor changes", dependencies = "Dependencies & obligations", guidance = "Guidance", proxy = "Proxy"
        var id: String { rawValue }
    }

    private var reader: FilingReaderModel { company.reader }

    private var companyName: String { company.profile.value?.name ?? company.ticker }
    private var sector: String? {
        state.universe.first { $0.ticker == company.ticker }?.sector ?? company.profile.value?.sector
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 820)
            if mode == .risks {
                RiskDiffSection(reader: reader, company: companyName)
            } else if mode == .dependencies {
                DependenciesSection(reader: reader, company: companyName)
            } else if mode == .guidance {
                GuidanceSection(reader: reader, company: companyName)
            } else if mode == .proxy {
                ProxySection(reader: reader, company: companyName)
            } else {
                readMode
            }
        }
        .onAppear { selectDefault(); takeModeRequest() }
        .onChange(of: state.readerModeRequest) { _, _ in takeModeRequest() }
        .onChange(of: company.filings.value?.count) { _, _ in selectDefault() }
    }

    private var readMode: some View {
        VStack(alignment: .leading, spacing: 14) {
            LoadingOrError(state: company.filings) { filings in
                let readable = filings.filter(FilingReaderModel.isReadable)
                if readable.isEmpty {
                    Text("No 10-K, 10-Q or 8-K filings found.").foregroundStyle(.secondary)
                } else {
                    picker(readable)
                    if reader.selected != nil {
                        claudePanel
                        numbersCard
                        SegmentsCard(segments: reader.segments)
                        documentCard
                    }
                }
            }
        }
    }

    private func takeModeRequest() {
        guard let raw = state.readerModeRequest, let m = Mode(rawValue: raw) else { return }
        state.readerModeRequest = nil
        mode = m
    }

    private func selectDefault() {
        guard reader.selected == nil, let filings = company.filings.value,
              let f = FilingReaderModel.defaultFiling(filings) else { return }
        reader.select(f, state: state, sector: sector)
    }

    // MARK: Picker

    private func picker(_ filings: [Filing]) -> some View {
        HStack {
            Picker("Filing", selection: Binding(
                get: { reader.selected },
                set: { if let f = $0 { reader.select(f, state: state, sector: sector) } })) {
                ForEach(filings.prefix(60)) { f in
                    Text("\(f.form) · \(Fmt.date(f.filedAt))\(f.reportDate.map { " · period \($0)" } ?? "")")
                        .tag(Filing?.some(f))
                }
            }
            .frame(maxWidth: 420)
            Spacer()
            if let url = reader.selected?.documentURL { Link("Open on SEC.gov", destination: url).font(.callout) }
        }
    }

    // MARK: Claude panel (summary + conversation)

    private var claudePanel: some View {
        SectionCard(title: "Claude on this filing",
                    subtitle: "Explanations use the filing's own text and figures. Research only — not investment advice.") {
            if !state.hasAnthropicKey {
                Label("Add an Anthropic API key in Settings to use explanations and summaries.", systemImage: "key")
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Button {
                        reader.summarize(state: state, company: companyName)
                    } label: {
                        Label(reader.summary == nil ? "Summarise filing" : "Summarise again", systemImage: "text.badge.star")
                    }
                    .disabled(reader.document.value == nil || reader.summaryRunning || reader.asking)
                    if reader.summaryRunning || reader.asking {
                        ProgressView().controlSize(.small)
                        Button("Stop") { reader.cancelClaude() }
                    }
                    Spacer()
                    if let usage = reader.usage { Text(usage).font(.caption2).foregroundStyle(.tertiary) }
                }
                if let e = reader.summaryError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if reader.summaryRunning, !reader.thinkingText.isEmpty {
                    Text(reader.thinkingText.suffix(400)).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                }
                if let s = reader.summary { SummaryView(summary: s) }

                if !reader.entries.isEmpty || reader.asking {
                    Divider()
                    conversation
                }
                HStack {
                    TextField(reader.entries.isEmpty ? "Ask about this filing or the selected section…" : "Follow-up question…",
                              text: $question, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .onSubmit(send)
                    Button("Ask", action: send)
                        .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || reader.asking || reader.document.value == nil)
                    if !reader.entries.isEmpty {
                        Button("New conversation") { reader.resetConversation() }
                    }
                }
            }
        }
    }

    private func send() {
        guard !reader.asking else { return }
        reader.ask(question, state: state, company: companyName)
        question = ""
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(reader.entries) { e in
                if e.role == "user" {
                    Text(e.text).font(.callout.weight(.semibold))
                } else {
                    MarkdownText(e.text)
                }
            }
            if reader.asking {
                if reader.streamingText.isEmpty {
                    Text(reader.thinkingText.isEmpty ? "Reading the filing…" : String(reader.thinkingText.suffix(500)))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(6)
                } else {
                    MarkdownText(reader.streamingText)
                }
            }
            if let e = reader.askError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
        .textSelection(.enabled)
    }

    // MARK: Numbers

    private var numbersCard: some View {
        SectionCard(title: "The numbers",
                    subtitle: "From the filing's XBRL data. Click a line for its history, sector context and an explanation.") {
            LoadingOrError(state: reader.numbers) { n in
                Text("Period ending \(n.periodEnd) · \(n.periodLabel)").font(.caption).foregroundStyle(.secondary)
                ForEach(n.items) { item in
                    NumberRow(item: item, context: reader.contexts[item.spec.key],
                              expanded: reader.expandedItem == item.spec.key,
                              canExplain: state.hasAnthropicKey && !reader.asking,
                              toggle: { reader.expandedItem = reader.expandedItem == item.spec.key ? nil : item.spec.key },
                              explain: { reader.explain(item, state: state, company: companyName) })
                    Divider()
                }
            }
        }
    }

    // MARK: Document

    private var documentCard: some View {
        SectionCard(title: "Read the filing", subtitle: "Sections are detected automatically; open on SEC.gov for exact layout and tables.") {
            LoadingOrError(state: reader.document) { doc in
                Picker("Section", selection: Binding(get: { reader.sectionKey ?? "" }, set: { reader.sectionKey = $0 })) {
                    ForEach(doc.sections) { s in Text(s.title).tag(s.key) }
                }
                .frame(maxWidth: 420)
                if let s = doc.section(reader.sectionKey ?? "") {
                    SectionTextView(section: s)
                }
            }
        }
    }
}

// MARK: - Pieces

@MainActor
private struct NumberRow: View {
    let item: FilingLineItem
    let context: NumberContext?
    let expanded: Bool
    let canExplain: Bool
    let toggle: () -> Void
    let explain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.secondary)
                    Text(item.displayLabel)
                    Spacer()
                    if let c = context, let p = c.sectorPercentile, c.sectorCount >= 5 {
                        Text("\(c.metric) \(c.format(c.companyValue)) · P\(Int(p.rounded()))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(FilingFormat.compact(item.current.value, unit: item.spec.unit)).monospacedDigit().frame(width: 110, alignment: .trailing)
                    Text(Fmt.percent(item.yoyPercent)).monospacedDigit().foregroundStyle(Fmt.change(item.yoyPercent))
                        .frame(width: 80, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                HStack(alignment: .top, spacing: 16) {
                    HistoryChart(item: item).frame(width: 320, height: 140)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("The story").font(.caption.weight(.semibold))
                        ForEach(NumberStory.describe(item), id: \.self) { Text("• " + $0).font(.callout) }
                        if let c = context {
                            Text("Industry context").font(.caption.weight(.semibold)).padding(.top, 4)
                            Text("\(c.metric): \(c.format(c.companyValue)) vs sector median \(c.format(c.sectorMedian))")
                                .font(.callout)
                            if let v = c.verdict { Text(v).font(.callout) }
                            else { Text("Sync the screener universe for sector comparisons.").font(.caption).foregroundStyle(.secondary) }
                            if let n = c.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                        }
                        Button {
                            explain()
                        } label: {
                            Label("Explain with Claude", systemImage: "sparkles")
                        }
                        .disabled(!canExplain)
                        .padding(.top, 4)
                    }
                }
                .padding(.leading, 20)
            }
        }
        .padding(.vertical, 2)
    }
}

@MainActor
private struct HistoryChart: View {
    let item: FilingLineItem

    var body: some View {
        Chart(item.history) { p in
            BarMark(x: .value("Period", p.end), y: .value(item.spec.label, p.value))
                .foregroundStyle(p.end == item.current.end ? Color.accentColor : Color.secondary.opacity(0.5))
        }
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel { if let s = value.as(String.self) { Text(String(s.prefix(7))).font(.caption2) } }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let v = value.as(Double.self) { Text(FilingFormat.compact(v, unit: item.spec.unit)).font(.caption2) } }
            }
        }
    }
}

@MainActor
private struct SectionTextView: View {
    let section: FilingSection
    @State private var showAll = false
    private let preview = 12_000

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(showAll || section.text.count <= preview ? section.text : String(section.text.prefix(preview)) + "…")
                .font(.system(.callout, design: .serif))
                .textSelection(.enabled)
                .frame(maxWidth: 820, alignment: .leading)
            if section.text.count > preview {
                Button(showAll ? "Show less" : "Show full section (\(section.text.count / 1_000)k characters)") { showAll.toggle() }
            }
        }
        .id(section.key)
    }
}

@MainActor
private struct SummaryView: View {
    let summary: FilingSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary.headline).font(.title3.weight(.semibold))
            bullets("What happened", summary.whatHappened)
            if !summary.keyNumbers.isEmpty {
                Text("Key numbers").font(.caption.weight(.semibold))
                ForEach(summary.keyNumbers, id: \.self) { k in
                    HStack(alignment: .firstTextBaseline) {
                        Text(k.label).frame(width: 180, alignment: .leading)
                        Text(k.value).monospacedDigit().frame(width: 110, alignment: .trailing)
                        Text(k.comment).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            labelled("Guidance & outlook", summary.guidanceAndOutlook)
            labelled("Management tone", summary.managementTone)
            bullets("New or changed risks", summary.newOrChangedRisks)
            bullets("Red flags", summary.redFlags)
            bullets("Questions to investigate", summary.questionsToInvestigate)
        }
        .textSelection(.enabled)
        .padding(12)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func bullets(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold))
                ForEach(items, id: \.self) { Text("• " + $0).font(.callout) }
            }
        }
    }

    @ViewBuilder private func labelled(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold))
                Text(text).font(.callout)
            }
        }
    }
}

/// Renders Claude's markdown paragraph by paragraph (inline styles via AttributedString).
@MainActor
struct MarkdownText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    EmptyView()
                } else if trimmed.hasPrefix("#") {
                    Text(inline(String(trimmed.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces))).font(.headline)
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    Text(inline("• " + String(trimmed.dropFirst(2))))
                } else if trimmed.hasPrefix("> ") {
                    Text(inline(String(trimmed.dropFirst(2)))).italic().foregroundStyle(.secondary)
                } else {
                    Text(inline(trimmed))
                }
            }
        }
        .font(.callout)
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

// MARK: - Risk-factor changes

@MainActor
private struct RiskDiffSection: View {
    @Environment(AppState.self) private var state
    let reader: FilingReaderModel
    let company: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch reader.riskDiff {
            case .idle:
                SectionCard(title: "Risk-factor changes", subtitle: "Compares Item 1A of the two most recent 10-Ks paragraph by paragraph.") {
                    Button("Compare the last two annual reports") { reader.loadRiskDiff(state: state) }
                }
            case .loading:
                ProgressView("Fetching both annual reports…").frame(maxWidth: .infinity, minHeight: 80)
            case .failed(let m):
                Label(m, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                Button("Try again") { reader.riskDiff = .idle; reader.loadRiskDiff(state: state) }
            case .loaded(let diff):
                summary(diff)
                reviewCard(diff)
                if !diff.added.isEmpty {
                    SectionCard(title: "New paragraphs (\(diff.added.count))") {
                        ForEach(diff.added, id: \.self) { p in
                            Text(p).font(.callout).padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                if !diff.modified.isEmpty {
                    SectionCard(title: "Reworded paragraphs (\(diff.modified.count))", subtitle: "Most changed first. Green = added words, red = removed.") {
                        ForEach(diff.modified.prefix(60)) { m in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(String(format: "%.0f%% similar", m.similarity * 100)).font(.caption2).foregroundStyle(.secondary)
                                Text(Self.render(m.words)).font(.callout)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                if !diff.removed.isEmpty {
                    SectionCard(title: "Removed paragraphs (\(diff.removed.count))") {
                        ForEach(diff.removed, id: \.self) { p in
                            Text(p).font(.callout).strikethrough(color: .red.opacity(0.6)).foregroundStyle(.secondary).padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func summary(_ diff: RiskDiff) -> some View {
        SectionCard(title: "Risk factors: \(Fmt.date(diff.oldFiling.filedAt)) → \(Fmt.date(diff.newFiling.filedAt))",
                    subtitle: "Paragraph-level comparison of Item 1A. Most edits are boilerplate; the review below picks out what matters.") {
            HStack(spacing: 12) {
                StatTile(title: "New", value: "\(diff.added.count)", tint: .green)
                StatTile(title: "Removed", value: "\(diff.removed.count)", tint: .red)
                StatTile(title: "Reworded", value: "\(diff.modified.count)", tint: .orange)
                StatTile(title: "Unchanged", value: "\(diff.unchangedCount)")
                StatTile(title: "Length (words)", value: "\(diff.oldWordCount) → \(diff.newWordCount)")
            }
        }
    }

    @ViewBuilder private func reviewCard(_ diff: RiskDiff) -> some View {
        SectionCard(title: "What changed, and does it matter?") {
            if let r = reader.riskReview {
                Text(r.summary).font(.callout)
                Text("Overall: \(r.overallDirection)").font(.caption.weight(.semibold))
                ForEach(r.mostSignificant, id: \.self) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(c.kind.uppercased()).font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                                .background(kindColor(c.kind).opacity(0.18), in: Capsule()).foregroundStyle(kindColor(c.kind))
                            Text(c.category).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(c.change).font(.callout.weight(.medium))
                        Text(c.whyItMatters).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                }
                if !r.boilerplateNote.isEmpty { Text(r.boilerplateNote).font(.caption).foregroundStyle(.secondary) }
            } else if reader.riskReviewing {
                HStack { ProgressView().controlSize(.small); Text("Claude is reading the changes…").font(.callout) }
            } else {
                Button {
                    reader.reviewRiskDiff(state: state, company: company)
                } label: { Label("Review with Claude", systemImage: "sparkles") }
                    .disabled(!state.hasAnthropicKey || (diff.added.isEmpty && diff.removed.isEmpty && diff.modified.isEmpty))
                if !state.hasAnthropicKey { Text("Add an Anthropic API key in Settings.").font(.caption).foregroundStyle(.secondary) }
            }
            if let e = reader.riskError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
    }

    private func kindColor(_ kind: String) -> Color {
        switch kind {
        case "new", "expanded": return .orange
        case "softened": return .blue
        default: return .secondary
        }
    }

    static func render(_ words: [RiskDiff.WordChange]) -> AttributedString {
        var out = AttributedString()
        for w in words {
            var piece: AttributedString
            switch w {
            case .same(let s):
                piece = AttributedString(s + " ")
            case .added(let s):
                piece = AttributedString(s + " ")
                piece.swiftUI.foregroundColor = Color.green
                piece.swiftUI.backgroundColor = Color.green.opacity(0.12)
            case .removed(let s):
                piece = AttributedString(s + " ")
                piece.swiftUI.foregroundColor = Color.red
                piece.swiftUI.strikethroughStyle = Text.LineStyle(pattern: .solid, color: .red)
            }
            out += piece
        }
        return out
    }
}

// MARK: - Segments

@MainActor
struct SegmentsCard: View {
    let segments: Loadable<[SegmentBreakdown]>
    @State private var axis: String?

    var body: some View {
        switch segments {
        case .loaded(let all) where !all.isEmpty:
            let current = all.first { $0.axis == axis } ?? all[0]
            SectionCard(title: "Revenue breakdown", subtitle: "From the filing's XBRL detail (period ending \(current.periodEnd)). Growth is vs the same period a year earlier.") {
                if all.count > 1 {
                    Picker("Breakdown", selection: Binding(get: { current.axis }, set: { axis = $0 })) {
                        ForEach(all) { Text($0.title).tag($0.axis) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
                }
                HStack(alignment: .top, spacing: 18) {
                    Chart(current.rows) { r in
                        SectorMark(angle: .value("Revenue", r.value), innerRadius: .ratio(0.55), angularInset: 1)
                            .foregroundStyle(by: .value("Segment", r.label))
                    }
                    .frame(width: 200, height: 200)
                    Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                        GridRow {
                            Text(current.title).gridColumnAlignment(.leading)
                            Text("Revenue"); Text("Share"); Text("YoY"); Text("Op. margin")
                        }
                        .font(.caption.weight(.semibold))
                        ForEach(current.rows) { r in
                            GridRow {
                                Text(r.label)
                                Text(FilingFormat.compact(r.value, unit: "USD")).monospacedDigit()
                                Text(String(format: "%.0f%%", current.share(r))).monospacedDigit()
                                Text(r.growth.map { String(format: "%+.1f%%", $0) } ?? "–").monospacedDigit().foregroundStyle(Fmt.change(r.growth))
                                Text(r.operatingIncome.map { String(format: "%.1f%%", $0 / r.value * 100) } ?? "–").monospacedDigit()
                            }
                            .font(.callout)
                        }
                    }
                }
                Text("Segments can overlap with eliminations or 'corporate' lines, so shares are of the listed rows.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - Dependencies & obligations

@MainActor
private struct DependenciesSection: View {
    @Environment(AppState.self) private var state
    let reader: FilingReaderModel
    let company: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(title: "Customers, suppliers, debt and lawsuits",
                        subtitle: "Claude reads the two latest annual reports and lists what they disclose, each with a quote you can check. Results are saved, so each report is only read once.") {
                HStack {
                    Button {
                        reader.loadDependencies(state: state, company: company, extract: true)
                    } label: {
                        Label(reader.dependencyReports.count >= 2 ? "Re-check for a newer report" : "Extract with Claude", systemImage: "sparkles")
                    }
                    .disabled(!state.hasAnthropicKey || reader.dependencyStatus != nil)
                    if let s = reader.dependencyStatus {
                        ProgressView().controlSize(.small)
                        Text(s).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !state.hasAnthropicKey { Text("Needs an Anthropic API key (Settings → Claude).").font(.caption).foregroundStyle(.secondary) }
                if let e = reader.dependencyError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            if let newest = reader.dependencyReports.first {
                if reader.dependencyReports.count >= 2 {
                    changesCard(DependencyChanges.compare(older: reader.dependencyReports[1].report, newer: newest.report),
                                from: reader.dependencyReports[1].report.fiscalYear, to: newest.report.fiscalYear)
                }
                reportCards(newest.report, filing: newest.filing)
            }
        }
        .textSelection(.enabled)
        .task { reader.loadDependencies(state: state, company: company, extract: false) }
    }

    @ViewBuilder private func changesCard(_ c: DependencyChanges, from: String, to: String) -> some View {
        SectionCard(title: "What changed, \(from) → \(to)") {
            if c.isEmpty {
                Text("No changes in named customers, suppliers, lawsuits or scheduled debt.").font(.callout)
            }
            bullets("New customers", c.newCustomers, .orange)
            bullets("Customers no longer named", c.droppedCustomers, .secondary)
            ForEach(c.customerShareChanges) { s in
                Text("• \(s.name): \(String(format: "%.0f%% → %.0f%%", s.before, s.after)) of revenue").font(.callout)
                    .foregroundStyle(s.after > s.before ? Color.orange : Color.primary)
            }
            bullets("New suppliers / dependencies", c.newSuppliers, .orange)
            bullets("Suppliers no longer named", c.droppedSuppliers, .secondary)
            bullets("New lawsuits or actions", c.newLawsuits, .red)
            bullets("Lawsuits no longer listed (resolved or dropped)", c.resolvedOrDroppedLawsuits, .green)
            if abs(c.debtAfter - c.debtBefore) >= 1 {
                Text("Scheduled debt repayments: \(FilingFormat.compact(c.debtBefore * 1e6, unit: "USD")) → \(FilingFormat.compact(c.debtAfter * 1e6, unit: "USD"))")
                    .font(.callout)
            }
        }
    }

    @ViewBuilder private func bullets(_ title: String, _ items: [String], _ color: Color) -> some View {
        if !items.isEmpty {
            Text(title).font(.caption.weight(.semibold))
            ForEach(items, id: \.self) { Text("• " + $0).font(.callout).foregroundStyle(color) }
        }
    }

    @ViewBuilder private func reportCards(_ r: DependencyReport, filing: Filing) -> some View {
        SectionCard(title: "\(r.fiscalYear) (\(filing.form) filed \(Fmt.date(filing.filedAt)))") {
            Text(r.summary).font(.callout)
        }
        if !r.customers.isEmpty {
            SectionCard(title: "Major customers") {
                ForEach(r.customers) { c in
                    item(c.name + (c.share.map { String(format: " · %.0f%% of revenue", $0) } ?? ""), c.detail, c.quote)
                }
            }
        }
        if !r.suppliers.isEmpty {
            SectionCard(title: "Key suppliers and dependencies") {
                ForEach(r.suppliers) { s in item(s.name, s.dependency, s.quote) }
            }
        }
        if !r.debtMaturities.isEmpty {
            SectionCard(title: "Debt maturities", subtitle: "Scheduled principal repayments as disclosed.") {
                Chart(r.debtMaturities) { m in
                    BarMark(x: .value("Year", m.year == 0 ? "Later" : String(m.year)), y: .value("Amount", m.amountMillions))
                        .foregroundStyle(Color.accentColor.opacity(0.75))
                }
                .chartYAxisLabel("USD millions")
                .frame(height: 180)
            }
        }
        if !r.lawsuits.isEmpty {
            SectionCard(title: "Legal proceedings") {
                ForEach(r.lawsuits) { l in item(l.matter, "\(l.status) · exposure: \(l.exposure)", l.quote) }
            }
        }
        if !r.otherConcentrations.isEmpty {
            SectionCard(title: "Other concentrations") {
                ForEach(r.otherConcentrations, id: \.self) { Text("• " + $0).font(.callout) }
            }
        }
    }

    private func item(_ title: String, _ detail: String, _ quote: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.semibold))
            if !detail.isEmpty { Text(detail).font(.callout) }
            if !quote.isEmpty { Text("“\(quote)”").font(.caption).italic().foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Guidance

@MainActor
private struct GuidanceSection: View {
    @Environment(AppState.self) private var state
    let reader: FilingReaderModel
    let company: String

    var body: some View {
        let track = GuidanceTrack.build(reader.guidance)
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(title: "Management guidance",
                        subtitle: "Claude reads the last six quarterly results releases and records what was reported and guided. The comparisons below are worked out from those figures, not by Claude.") {
                HStack {
                    Button {
                        reader.loadGuidance(state: state, company: company, extract: true)
                    } label: {
                        Label(reader.guidance.isEmpty ? "Read results releases with Claude"
                              : reader.guidancePending > 0 ? "Read \(reader.guidancePending) newer release\(reader.guidancePending == 1 ? "" : "s")" : "Check for a newer release",
                              systemImage: "sparkles")
                    }
                    .disabled(!state.hasAnthropicKey || reader.guidanceStatus != nil)
                    if let s = reader.guidanceStatus {
                        ProgressView().controlSize(.small)
                        Text(s).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !state.hasAnthropicKey { Text("Needs an Anthropic API key (Settings → Claude).").font(.caption).foregroundStyle(.secondary) }
                if let e = reader.guidanceError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let latest = track.latestSummary, !latest.isEmpty { Text(latest).font(.callout) }
            }
            if !track.outcomes.isEmpty {
                SectionCard(title: "Results against the company's own guidance") {
                    ForEach(track.outcomes) { o in
                        HStack {
                            Text("\(o.label) · \(o.period)").font(.callout.weight(.medium))
                            Spacer()
                            Text("guided \(GuidanceTrack.range(o.low, o.high, unit: o.unit)), came in at \(GuidanceTrack.format(o.actual, unit: o.unit))")
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            Text(o.verdict.uppercased()).font(.caption.weight(.bold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(color(o.verdict).opacity(0.18), in: Capsule()).foregroundStyle(color(o.verdict))
                        }
                    }
                }
            }
            if !track.revisions.isEmpty {
                SectionCard(title: "How guidance moved", subtitle: "Each figure's range at every release that gave it, oldest first.") {
                    ForEach(track.revisions) { r in
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(r.label) · \(r.period)").font(.callout.weight(.medium)).frame(width: 260, alignment: .leading)
                            Text(r.points.map { GuidanceTrack.range($0.low, $0.high, unit: r.unit) }.joined(separator: "  →  "))
                                .font(.callout.monospacedDigit())
                            Spacer()
                            if let c = r.lastChange {
                                Text(c).font(.caption.weight(.semibold)).foregroundStyle(c == "raised" ? Color.green : c == "lowered" ? Color.red : Color.secondary)
                            }
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
        .task { reader.loadGuidance(state: state, company: company, extract: false) }
    }

    private func color(_ verdict: String) -> Color {
        verdict == "above" ? .green : verdict == "below" ? .red : .blue
    }
}

// MARK: - Proxy statement

@MainActor
private struct ProxySection: View {
    @Environment(AppState.self) private var state
    let reader: FilingReaderModel
    let company: String

    private struct Line: Identifiable {
        let id = UUID()
        let year: Int
        let value: Double
        let series: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionCard(title: "Proxy statement",
                        subtitle: "Claude reads the latest proxy (DEF 14A): pay, pay versus performance, the board, ownership and related parties. The flags are worked out from those figures.") {
                HStack {
                    Button {
                        reader.loadProxy(state: state, company: company, extract: true)
                    } label: {
                        Label(reader.proxy == nil ? "Read the proxy statement with Claude" : "Check for a newer proxy", systemImage: "sparkles")
                    }
                    .disabled(!state.hasAnthropicKey || reader.proxyStatus != nil)
                    if let s = reader.proxyStatus {
                        ProgressView().controlSize(.small)
                        Text(s).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !state.hasAnthropicKey { Text("Needs an Anthropic API key (Settings → Claude).").font(.caption).foregroundStyle(.secondary) }
                if let e = reader.proxyError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let p = reader.proxy {
                    Text("\(p.report.fiscalYear) proxy, filed \(Fmt.date(p.filedAt)). \(p.report.summary)").font(.callout)
                }
            }
            if let p = reader.proxy { cards(p.report, ProxyAnalysis(p.report)) }
        }
        .textSelection(.enabled)
        .task { reader.loadProxy(state: state, company: company, extract: false) }
    }

    @ViewBuilder private func cards(_ r: ProxyReport, _ a: ProxyAnalysis) -> some View {
        if !a.flags.isEmpty {
            SectionCard(title: "Worth a look") {
                ForEach(a.flags, id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange) }
            }
        }
        SectionCard(title: "CEO pay: \(r.ceo.name)", subtitle: "Summary Compensation Table, latest year.") {
            HStack(spacing: 10) {
                StatTile(title: "Total pay", value: money(r.ceo.totalPay))
                StatTile(title: "Change on prior year", value: a.payChangePercent.map { Fmt.percent($0) } ?? "–")
                StatTile(title: "Pay ratio", value: r.payRatio > 0 ? String(format: "%.0f : 1", r.payRatio) : "–", detail: "vs median employee")
                StatTile(title: "Say-on-pay support", value: r.sayOnPaySupport >= 0 ? String(format: "%.0f%%", r.sayOnPaySupport) : "–",
                         tint: r.sayOnPaySupport >= 0 && r.sayOnPaySupport < 70 ? .orange : .primary)
            }
            let parts: [(String, Double)] = [("Salary", r.ceo.salary), ("Bonus", r.ceo.bonus), ("Stock awards", r.ceo.stockAwards),
                                             ("Option awards", r.ceo.optionAwards), ("Cash incentive", r.ceo.nonEquityIncentive), ("Other", r.ceo.other)]
                .filter { $0.1 > 0 }
            if !parts.isEmpty {
                Chart(parts, id: \.0) { part in
                    BarMark(x: .value("USD millions", part.1), y: .value("Component", part.0))
                        .foregroundStyle(Color.accentColor.opacity(0.75))
                        .annotation(position: .trailing) { Text(money(part.1)).font(.caption2) }
                }
                .frame(height: CGFloat(parts.count) * 26 + 20)
            }
        }
        if r.payVersusPerformance.count >= 2 {
            let rows = r.payVersusPerformance.sorted { $0.year < $1.year }
            let firstPay = rows.first?.ceoCompensationActuallyPaid ?? 1
            let lines = rows.flatMap { row in
                [Line(year: row.year, value: firstPay != 0 ? row.ceoCompensationActuallyPaid / firstPay * 100 : 0, series: "CEO pay actually paid"),
                 Line(year: row.year, value: row.tsrValueOf100, series: "Shareholder return ($100 invested)")]
            }
            SectionCard(title: "Pay versus performance",
                        subtitle: "CEO pay actually paid (first year = 100) against the value of $100 invested in the shares. Moved together in \(a.alignedYears) of \(a.comparedYears) years.") {
                Chart(lines) { l in
                    LineMark(x: .value("Year", String(l.year)), y: .value("Index", l.value), series: .value("Series", l.series))
                        .foregroundStyle(by: .value("Series", l.series))
                        .symbol(by: .value("Series", l.series))
                }
                .frame(height: 200)
            }
        }
        HStack(alignment: .top, spacing: 14) {
            SectionCard(title: "Board") {
                HStack(spacing: 10) {
                    StatTile(title: "Directors", value: "\(r.board.directors)")
                    StatTile(title: "Independent", value: a.independencePercent.map { String(format: "%.0f%%", $0) } ?? "–")
                }
                Text(r.board.ceoIsChair ? (r.board.leadIndependentDirector ? "The CEO chairs the board; there is a lead independent director." : "The CEO chairs the board.")
                     : "The chair is not the CEO.").font(.callout)
            }
            .frame(maxWidth: .infinity)
            SectionCard(title: "Ownership", subtitle: r.ownership.asOf.isEmpty ? nil : "As of \(r.ownership.asOf)") {
                if r.ownership.directorsAndOfficersPercent >= 0 {
                    Text(String(format: "Directors and executive officers as a group: %.1f%%", r.ownership.directorsAndOfficersPercent))
                        .font(.callout.weight(.medium))
                    Text("Used as this company's insider ownership in the screener.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(r.ownership.majorHolders) { h in
                    HStack { Text(h.name).font(.callout); Spacer(); Text(String(format: "%.1f%%", h.percent)).font(.callout.monospacedDigit()) }
                }
            }
            .frame(maxWidth: .infinity)
        }
        if !r.relatedParties.isEmpty || !r.shareholderProposals.isEmpty {
            SectionCard(title: "Related parties and proposals") {
                ForEach(r.relatedParties) { rp in
                    Text("• \(rp.counterparty): \(rp.description)" + (rp.amount >= 0 ? " (\(money(rp.amount)))" : "")).font(.callout)
                }
                ForEach(r.shareholderProposals, id: \.self) { Text("• Proposal: \($0)").font(.callout) }
            }
        }
    }

    private func money(_ millions: Double) -> String {
        millions < 0 ? "–" : FilingFormat.compact(millions * 1_000_000, unit: "USD")
    }
}

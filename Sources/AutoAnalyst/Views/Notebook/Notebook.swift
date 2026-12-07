import AutoAnalystCore
import SwiftUI

/// Markdown notes for one company, linked to its journal entries.
@MainActor
struct NoteEditor: View {
    @Environment(AppState.self) private var state
    let ticker: String
    var company: CompanyViewModel?
    @State private var text = ""
    @State private var preview = false
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Notes · \(ticker)").font(.headline)
                Spacer()
                Picker("", selection: $preview) { Text("Edit").tag(false); Text("Preview").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 140)
            }
            if preview {
                ScrollView { MarkdownText(text.isEmpty ? "_No notes yet._" : text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
            } else {
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Button("Insert snapshot") { insertSnapshot() }
                    .help("Appends today's date, price and key metrics so you can see later what you knew when you wrote this.")
                Spacer()
                if let d = state.noteDates[ticker] { Text("Edited \(d.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(.secondary) }
            }
            .font(.caption)
            let linked = state.hypotheses.filter { $0.input.ticker == ticker }
            if !linked.isEmpty {
                Divider()
                Text("Journal entries").font(.caption.weight(.semibold))
                ForEach(linked) { h in
                    Button {
                        state.selection = .journal
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(h.title).font(.caption).lineLimit(1)
                            Text("\(Fmt.date(h.createdAt)) · \(h.checkIns.count) check-in\(h.checkIns.count == 1 ? "" : "s")").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("Notes are included as context when you use Ask AutoAnalyst.").font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(12)
        .onAppear { text = state.notes[ticker] ?? "" }
        .onChange(of: ticker) { _, t in text = state.notes[t] ?? "" }
        .onChange(of: text) { _, newValue in
            // Debounced autosave.
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled, newValue != (state.notes[ticker] ?? "") else { return }
                state.setNote(ticker, newValue)
            }
        }
        .onDisappear {
            if text != (state.notes[ticker] ?? "") { state.setNote(ticker, text) }
        }
    }

    private func insertSnapshot() {
        var s = "\n\n---\n**\(DateFormats.ymd.string(from: Date()))**"
        if let p = company?.quote?.price { s += String(format: " · price %.2f", p) }
        if let m = company?.metrics.value {
            let picks: [ParameterID] = [.peTTM, .evToEBITDA, .fcfYield, .revenueGrowthYoY, .operatingMargin, .roe, .debtToEquity]
            let parts = picks.compactMap { p in m[p.rawValue].map { "\(p.definition.name) \(p.definition.unit.format($0))" } }
            if !parts.isEmpty { s += "\n" + parts.joined(separator: " · ") }
        }
        text += s + "\n\n"
    }
}

@MainActor
struct NotebookView: View {
    @Environment(AppState.self) private var state
    @State private var selected: String?
    @State private var query = ""
    @State private var newTicker = ""

    private var tickers: [String] {
        state.notes.filter { !$0.value.isEmpty }.keys
            .filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) || (state.notes[$0] ?? "").localizedCaseInsensitiveContains(query) }
            .sorted { (state.noteDates[$0] ?? .distantPast) > (state.noteDates[$1] ?? .distantPast) }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 6) {
                TextField("Search notes", text: $query).textFieldStyle(.roundedBorder)
                List(selection: $selected) {
                    ForEach(tickers, id: \.self) { t in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t).font(.callout.monospaced().weight(.semibold))
                            Text((state.notes[t] ?? "").replacingOccurrences(of: "\n", with: " ").prefix(80)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .tag(t)
                    }
                }
                HStack {
                    TextField("New note for ticker", text: $newTicker).textFieldStyle(.roundedBorder)
                        .onSubmit(create)
                    Button("Add", action: create).disabled(newTicker.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(10)
            .frame(minWidth: 240, idealWidth: 280)

            Group {
                if let t = selected ?? tickers.first {
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            Button("Open \(t)") { state.openCompany(t) }.buttonStyle(.link)
                        }
                        .padding(.horizontal, 12).padding(.top, 8)
                        NoteEditor(ticker: t)
                    }
                } else {
                    ContentUnavailableView("No notes yet", systemImage: "note.text",
                                           description: Text("Write notes from any company page (Notes in the toolbar), or add one here."))
                }
            }
            .frame(minWidth: 480)
        }
        .navigationTitle("Notebook")
    }

    private func create() {
        let t = newTicker.trimmingCharacters(in: .whitespaces).uppercased()
        guard !t.isEmpty else { return }
        if (state.notes[t] ?? "").isEmpty { state.setNote(t, "# \(t)\n\n") }
        selected = t
        newTicker = ""
    }
}

// MARK: - Command palette

@MainActor
struct CommandPalette: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlighted = 0
    @State private var remote: [SymbolMatch] = []
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let action: @MainActor () -> Void
    }

    private var items: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [Item] = []
        if !q.isEmpty {
            out.append(Item(id: "ask", title: "Ask AutoAnalyst: “\(q)”", subtitle: "Research agent", icon: "bubble.left.and.text.bubble.right") {
                state.selection = .ask
                state.agentModel.ask(q, state: state)
            })
        }
        // Companies: watchlist, then universe, then remote search.
        var seen = Set<String>()
        func company(_ t: String, _ name: String, _ hint: String) {
            guard seen.insert(t).inserted else { return }
            out.append(Item(id: "co-\(t)", title: "\(t) — \(name)", subtitle: hint, icon: "building.2") { state.openCompany(t) })
        }
        let lq = q.lowercased()
        for t in state.watchlist where q.isEmpty || t.lowercased().hasPrefix(lq) {
            company(t, state.universe.first { $0.ticker == t }?.name ?? "", "Watchlist")
        }
        if !q.isEmpty {
            let matches = state.universe.filter { $0.ticker.lowercased().hasPrefix(lq) || $0.name.lowercased().contains(lq) }
                .sorted { a, b in
                    let exactA = a.ticker.lowercased() == lq, exactB = b.ticker.lowercased() == lq
                    if exactA != exactB { return exactA }
                    return (a.value(.marketCap) ?? 0) > (b.value(.marketCap) ?? 0)
                }
            for e in matches.prefix(6) { company(e.ticker, e.name, e.sector ?? "Company") }
            for m in remote.prefix(5) { company(m.ticker, m.name, "Search") }
        }
        // Destinations and actions.
        for item in SidebarItem.allCases where q.isEmpty || item.rawValue.lowercased().contains(lq) {
            out.append(Item(id: "nav-\(item.rawValue)", title: item.rawValue, subtitle: "Go to", icon: item.icon) { state.selection = item })
        }
        let actions: [(String, String, @MainActor () -> Void)] = [
            ("New hypothesis", "wand.and.stars", { state.hypothesisModel.startNew(ticker: ""); state.selection = .hypothesis }),
            ("Check alerts now", "bell", { Task { await state.monitor.runOnce(state) } }),
            ("Write today's brief", "newspaper", { state.selection = .brief; Task { await state.monitor.generateBrief(state) } }),
        ]
        for (title, icon, action) in actions where q.isEmpty || title.lowercased().contains(lq) {
            out.append(Item(id: "act-\(title)", title: title, subtitle: "Action", icon: icon, action: action))
        }
        for h in state.hypotheses.prefix(30) where !q.isEmpty && h.title.lowercased().contains(lq) {
            out.append(Item(id: "hyp-\(h.id)", title: h.title, subtitle: "Hypothesis", icon: "book.closed") { state.openSavedHypothesis(h) })
        }
        return Array(out.prefix(14))
    }

    var body: some View {
        let list = items
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search companies, views, actions — or ask a question", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { run(list) }
            }
            .padding(14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                            Button { highlighted = i; run(list) } label: {
                                HStack {
                                    Image(systemName: item.icon).frame(width: 22).foregroundStyle(.secondary)
                                    Text(item.title).lineLimit(1)
                                    Spacer()
                                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(i == highlighted ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(i)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: highlighted) { _, i in proxy.scrollTo(i) }
            }
            .frame(height: 380)
        }
        .frame(width: 620)
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in highlighted = 0 }
        .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(0, list.count - 1)); return .handled }
        .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { remote = []; return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            remote = (try? await state.market.search(q)) ?? []
        }
    }

    private func run(_ list: [Item]) {
        guard list.indices.contains(highlighted) else { return }
        let item = list[highlighted]
        dismiss()
        item.action()
    }
}

import AppKit
import AutoAnalystCore
import SwiftUI

// MARK: - Alerts

@MainActor
struct AlertsView: View {
    @Environment(AppState.self) private var state
    @State private var editing: AlertRule?

    private var monitor: Monitor { state.monitor }

    var body: some View {
        HSplitView {
            rulesPane.frame(minWidth: 380, idealWidth: 420)
            historyPane.frame(minWidth: 420)
        }
        .navigationTitle("Alerts")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    Task { await monitor.runOnce(state) }
                } label: { Label("Check now", systemImage: "arrow.clockwise") }
                    .disabled(monitor.running)
                Button { monitor.markAllRead() } label: { Label("Mark all read", systemImage: "checkmark.circle") }
                    .disabled(monitor.unreadCount == 0)
            }
        }
        .sheet(item: $editing) { rule in
            AlertRuleEditor(rule: rule) { updated in
                if let i = monitor.rules.firstIndex(where: { $0.id == updated.id }) { monitor.rules[i] = updated } else { monitor.rules.append(updated) }
                monitor.save()
            }
        }
    }

    private var rulesPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Rules").font(.headline)
                Spacer()
                Menu {
                    ForEach(AlertRule.Kind.allCases) { kind in
                        Button(kind.rawValue) {
                            editing = AlertRule(kind: kind, ticker: kind.needsTicker ? state.watchlist.first : nil,
                                                level: kind == .dailyMove ? 5 : nil, profileID: state.profiles.first?.id)
                        }
                    }
                } label: { Label("Add rule", systemImage: "plus") }
                    .fixedSize()
            }
            List {
                ForEach(monitor.rules) { rule in
                    HStack {
                        Toggle("", isOn: Binding(get: { rule.enabled }, set: { v in
                            if let i = monitor.rules.firstIndex(where: { $0.id == rule.id }) { monitor.rules[i].enabled = v; monitor.save() }
                        })).labelsHidden()
                        VStack(alignment: .leading) {
                            Text(rule.summary).font(.callout)
                            if rule.kind == .screenerChange, let pid = rule.profileID {
                                Text(state.profiles.first { $0.id == pid }?.name ?? "Missing profile").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button { editing = rule } label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                        Button {
                            monitor.rules.removeAll { $0.id == rule.id }
                            monitor.save()
                        } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }
            Divider()
            settings
        }
        .padding(12)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 6) {
            Stepper("Check every \(monitor.intervalMinutes) minutes",
                    value: Binding(get: { monitor.intervalMinutes }, set: { monitor.intervalMinutes = $0 }), in: 5...240, step: 5)
            Toggle("macOS notifications", isOn: Binding(get: { monitor.notificationsEnabled }, set: { monitor.notificationsEnabled = $0 }))
                .disabled(!Monitor.canNotify)
            Toggle("Review saved hypotheses with Claude automatically", isOn: Binding(get: { monitor.autoCheckIns }, set: { monitor.autoCheckIns = $0 }))
            if monitor.autoCheckIns {
                Stepper("…every \(monitor.checkInEveryDays) days", value: Binding(get: { monitor.checkInEveryDays }, set: { monitor.checkInEveryDays = $0 }),
                        in: 7...90, step: 7)
                Text("Up to three reviews per check; you're alerted when a thesis turns at risk or its status changes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !Monitor.canNotify {
                Text("Notifications need the app bundle (scripts/build-app.sh). Alerts still appear here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let last = monitor.lastRun {
                Text("Last check: \(last.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
            }
            Text("Checks run while AutoAnalyst is open (including when only the menu-bar extra is visible).")
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private var historyPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("History").font(.headline)
            if monitor.events.isEmpty {
                ContentUnavailableView("No alerts yet", systemImage: "bell",
                                       description: Text("New filings, insider buying, big moves and hypothesis targets for your watchlist will show up here."))
            } else {
                List(monitor.events) { e in
                    HStack(alignment: .top) {
                        Circle().fill(e.read ? Color.clear : Color.accentColor).frame(width: 8, height: 8).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.title).font(.callout.weight(e.read ? .regular : .semibold))
                            if !e.body.isEmpty { Text(e.body).font(.caption).foregroundStyle(.secondary) }
                            Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        if let t = e.ticker {
                            Button("Open \(t)") {
                                if let i = monitor.events.firstIndex(where: { $0.id == e.id }) { monitor.events[i].read = true; monitor.save() }
                                state.openCompany(t)
                            }
                            .buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }
        }
        .padding(12)
    }
}

@MainActor
private struct AlertRuleEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State var rule: AlertRule
    let onSave: (AlertRule) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(rule.kind.rawValue).font(.title3.weight(.semibold))
            Form {
                if rule.kind.needsTicker || rule.kind.allowsWatchlist {
                    TextField(rule.kind.allowsWatchlist ? "Ticker (empty = whole watchlist)" : "Ticker",
                              text: Binding(get: { rule.ticker ?? "" }, set: { rule.ticker = $0.isEmpty ? nil : $0.uppercased() }))
                }
                if rule.kind.needsLevel {
                    TextField(rule.kind == .dailyMove ? "Move (%)" : "Price", value: Binding(get: { rule.level ?? 0 }, set: { rule.level = $0 }),
                              format: .number.precision(.fractionLength(0...2)))
                }
                if rule.kind == .newFiling {
                    TextField("Forms (comma-separated)", text: Binding(get: { rule.forms.joined(separator: ", ") }, set: {
                        rule.forms = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty }
                    }))
                }
                if rule.kind == .screenerChange {
                    Picker("Profile", selection: $rule.profileID) {
                        ForEach(state.profiles) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Stepper("Top \(rule.topN)", value: $rule.topN, in: 3...50)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { onSave(rule); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .disabled(rule.kind.needsTicker && (rule.ticker ?? "").isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Daily brief

@MainActor
struct BriefView: View {
    @Environment(AppState.self) private var state
    @State private var selectedID: UUID?

    private var monitor: Monitor { state.monitor }

    var body: some View {
        @Bindable var monitor = monitor
        HSplitView {
            List(selection: $selectedID) {
                ForEach(monitor.briefs) { b in
                    VStack(alignment: .leading) {
                        Text(b.date.formatted(date: .complete, time: .omitted)).font(.callout.weight(.semibold))
                        Text(b.markdown.replacingOccurrences(of: "#", with: "").prefix(90)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .tag(b.id)
                }
            }
            .frame(minWidth: 240, idealWidth: 280)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Button {
                            Task { await monitor.generateBrief(state) }
                        } label: { Label("Write today's brief", systemImage: "sparkles") }
                            .disabled(monitor.briefRunning || !state.hasAnthropicKey || state.watchlist.isEmpty)
                        if monitor.briefRunning { ProgressView().controlSize(.small); Text("Gathering news, filings and prices…").font(.caption) }
                        Spacer()
                        Toggle("Write automatically after", isOn: $monitor.autoBrief).font(.callout)
                        Picker("", selection: $monitor.briefHour) {
                            ForEach(5..<13) { Text(String(format: "%02d:00", $0)).tag($0) }
                        }
                        .labelsHidden().frame(width: 80)
                    }
                    if state.watchlist.isEmpty { Text("Add companies to your watchlist first.").foregroundStyle(.secondary) }
                    if let e = monitor.briefError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    if let b = monitor.briefs.first(where: { $0.id == selectedID }) ?? monitor.briefs.first {
                        Text(b.date.formatted(date: .complete, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        MarkdownText(b.markdown).textSelection(.enabled)
                        Text("Written by \(b.model). Research only, not advice.").font(.caption2).foregroundStyle(.tertiary)
                    } else {
                        ContentUnavailableView("No briefs yet", systemImage: "newspaper",
                                               description: Text("A one-page morning summary of what happened across your watchlist."))
                    }
                }
                .padding(20)
                .frame(maxWidth: 820, alignment: .leading)
            }
        }
        .navigationTitle("Daily Brief")
    }
}

// MARK: - Menu bar

@MainActor
struct MenuBarContent: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    private var monitor: Monitor { state.monitor }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Watchlist").font(.headline)
                Spacer()
                if monitor.running { ProgressView().controlSize(.mini) }
                Button { Task { await monitor.runOnce(state) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
            }
            if state.watchlist.isEmpty {
                Text("No companies yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(state.watchlist.prefix(15), id: \.self) { t in
                Button {
                    activate()
                    state.openCompany(t)
                } label: {
                    HStack {
                        Text(t).font(.callout.monospaced().weight(.semibold))
                        Spacer()
                        Text(Fmt.price(monitor.quotes[t]?.price)).font(.callout.monospacedDigit())
                        Text(Fmt.percent(monitor.quotes[t]?.percentChange)).font(.caption.monospacedDigit())
                            .foregroundStyle(Color.change(monitor.quotes[t]?.percentChange))
                            .frame(width: 64, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Divider()
            HStack {
                Text("Alerts").font(.headline)
                if monitor.unreadCount > 0 {
                    Text("\(monitor.unreadCount) new").font(.caption).foregroundStyle(.orange)
                }
            }
            ForEach(monitor.events.prefix(5)) { e in
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).font(.caption.weight(e.read ? .regular : .semibold)).lineLimit(1)
                    Text(e.date.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if monitor.events.isEmpty { Text("Nothing yet.").font(.caption).foregroundStyle(.secondary) }
            Divider()
            HStack {
                Button("Open AutoAnalyst") { activate() }
                Button("Daily brief") { activate(); state.selection = .brief }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .font(.caption)
        }
        .padding(12)
        .frame(width: 320)
    }

    private func activate() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if NSApplication.shared.windows.first(where: { $0.isVisible && $0.canBecomeMain }) == nil {
            openWindow(id: "main")
        }
    }
}

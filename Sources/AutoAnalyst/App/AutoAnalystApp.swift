import AppKit
import AutoAnalystCore
import CoreSpotlight
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if SnapshotMode.requested {
            guard SnapshotMode.isActive else {
                FileHandle.standardError.write(Data("--snapshots <folder> needs AUTOANALYST_DATA_DIR set to a separate data folder.\n".utf8))
                exit(2)
            }
            // No Dock icon, no focus: the window stays invisible while screens are captured.
            NSApplication.shared.setActivationPolicy(.accessory)
            return
        }
        // Needed when launched from `swift run` / an SPM executable so the app gets a Dock icon and focus.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    /// Keep running with only the menu-bar extra so alerts and the daily brief keep working.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct AutoAnalystApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup("AutoAnalyst", id: "main") {
            ContentView()
                .environment(state)
                .frame(minWidth: 1100, minHeight: 720)
                .task {
                    if SnapshotMode.isActive {
                        await SnapshotRunner.seed()
                        await state.load()
                        await SnapshotRunner.run(state)
                        return
                    }
                    await state.load()
                    SpotlightIndexer.shared.schedule(state)
                    state.updater.start()
                }
                .onOpenURL { url in if let link = AppLink(url: url) { state.handle(link) } }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                       let url = URL(string: id), let link = AppLink(url: url) {
                        state.handle(link)
                    }
                }
                .onChange(of: state.watchlist) { _, _ in SpotlightIndexer.shared.schedule(state) }
                .onChange(of: state.hypotheses) { _, _ in SpotlightIndexer.shared.schedule(state) }
                .onChange(of: state.notes) { _, _ in SpotlightIndexer.shared.schedule(state) }
        }
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    state.selection = state.selection ?? .search
                    Task { await state.updater.check(manual: true) }
                }
                .disabled(!state.updater.isSupported)
            }
            CommandGroup(after: .newItem) {
                Button("Search…") { state.selection = .search }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("New Hypothesis") { state.selection = .hypothesis }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Command Palette…") { state.showPalette.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("Ask AutoAnalyst") { state.selection = .ask }
                    .keyboardShortcut("j", modifiers: .command)
                Divider()
                Button("Export Research Archive…") { ArchiveActions.exportArchive(state) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Import Research Archive or Profile…") { ArchiveActions.importArchive(state) }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(state)
        } label: {
            Image(systemName: state.monitor.unreadCount > 0 ? "chart.line.uptrend.xyaxis.circle.fill" : "chart.line.uptrend.xyaxis")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(state)
        }
    }
}

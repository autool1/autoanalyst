import AppKit
import AutoAnalystCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched from `swift run` / an SPM executable so the app gets a Dock icon and focus.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct AutoAnalystApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup("AutoAnalyst") {
            ContentView()
                .environment(state)
                .frame(minWidth: 1100, minHeight: 720)
                .task { await state.load() }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Search…") { state.selection = .search }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("New Hypothesis") { state.selection = .hypothesis }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(state)
        }
    }
}

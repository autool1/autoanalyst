import AppKit
import AutoAnalystCore
import Foundation
import Observation

/// Keeps a CI-built copy of AutoAnalyst up to date from GitHub Releases, on the channel it was built for
/// (Info.plist `AAUpdateChannel`). Checks at launch, every 6 hours and after the Mac wakes; offers the
/// update in the sidebar; installs it by verifying the download's SHA-256 and signature, swapping the
/// app bundle in place and relaunching. Local builds have no channel and never update themselves.
@MainActor
@Observable
final class Updater {
    enum Phase: Equatable {
        case idle, checking, downloading, installing
    }

    let channel: UpdateChannel?
    let repository: String?
    let currentVersion: AppVersion?

    var available: AvailableUpdate?
    var phase: Phase = .idle
    var lastChecked: Date?
    var error: String?
    /// "You're up to date" after a manual check.
    var message: String?

    var autoCheck: Bool = UserDefaults.standard.object(forKey: "updatesAutoCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoCheck, forKey: "updatesAutoCheck") }
    }
    private var dismissedVersion: String? = UserDefaults.standard.string(forKey: "updatesDismissedVersion") {
        didSet { UserDefaults.standard.set(dismissedVersion, forKey: "updatesDismissedVersion") }
    }

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        let isApp = bundle.bundleURL.pathExtension == "app"
        channel = isApp && !SnapshotMode.isActive ? (info["AAUpdateChannel"] as? String).flatMap(UpdateChannel.init(rawValue:)) : nil
        repository = info["AAUpdateRepository"] as? String
        currentVersion = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
    }

    var isSupported: Bool { channel != nil && repository != nil && currentVersion != nil }

    /// The update to show in the sidebar (not dismissed).
    var offered: AvailableUpdate? {
        guard let a = available, let current = currentVersion,
              UpdateChecker.shouldOffer(a, current: current, dismissed: dismissedVersion) else { return nil }
        return a
    }

    func start() {
        guard isSupported, timer == nil else { return }
        Task { try? await Task.sleep(nanoseconds: 10_000_000_000); await self.check(manual: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.check(manual: false) }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000_000)   // let the network come back first
                await self?.check(manual: false)
            }
        }
    }

    func check(manual: Bool) async {
        guard let channel, let repository, let current = currentVersion, phase == .idle else { return }
        guard manual || autoCheck else { return }
        phase = .checking
        error = nil
        message = nil
        defer { if phase == .checking { phase = .idle } }
        do {
            let latest = try await UpdateChecker(repository: repository).latest(channel)
            available = latest
            lastChecked = Date()
            if manual {
                if latest.version > current {
                    dismissedVersion = nil    // a manual check shows a dismissed version again
                } else {
                    message = "You're up to date (\(current))."
                }
            }
        } catch {
            if manual { self.error = error.localizedDescription }
        }
    }

    func dismiss() {
        dismissedVersion = available?.version.description
    }

    // MARK: Installing

    func installAndRelaunch() {
        guard let update = available, let repository, phase == .idle else { return }
        error = nil
        phase = .downloading
        Task {
            do {
                let work = FileManager.default.temporaryDirectory.appendingPathComponent("autoanalyst-update-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let zip = try await UpdateChecker(repository: repository).download(update, into: work)
                phase = .installing
                let newApp = try UpdateInstaller.unpackAndVerify(zip, in: work, expecting: update.version,
                                                                 bundleIdentifier: Bundle.main.bundleIdentifier ?? "",
                                                                 requirement: UpdateInstaller.designatedRequirement(of: Bundle.main.bundleURL))
                let target = Bundle.main.bundleURL
                try UpdateInstaller.replace(target, with: newApp)
                try? FileManager.default.removeItem(at: work)
                Self.relaunch(target)
            } catch {
                self.error = error.localizedDescription
                phase = .idle
            }
        }
    }

    /// Quits, and reopens the (new) app once this process has exited.
    static func relaunch(_ app: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"", app.path]
        try? p.run()
        // A moment for pending saves to land.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApplication.shared.terminate(nil) }
    }

}

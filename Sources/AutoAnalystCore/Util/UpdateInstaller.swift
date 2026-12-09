import Foundation

/// The file work of installing an update: unpack and check the download, then swap it in for the
/// installed app. (Relaunching is the app's job.)
public enum UpdateInstaller {
    /// Unzips the download and checks it's a correctly signed AutoAnalyst at the expected version.
    /// The app's designated code requirement ("identifier … and certificate root = H…"), if it has one.
    public static func designatedRequirement(of app: URL) -> String? {
        guard let out = try? run("/usr/bin/codesign", ["-d", "-r-", app.path]) else { return nil }
        return parseDesignatedRequirement(out)
    }

    static func parseDesignatedRequirement(_ codesignOutput: String) -> String? {
        for line in codesignOutput.components(separatedBy: .newlines) {
            if let r = line.range(of: "designated => ") { return String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    /// Only certificate-based requirements identify a publisher; ad-hoc ones ("cdhash …") change every build.
    static func isCertificateRequirement(_ r: String?) -> Bool { r?.contains("certificate") == true }

    public static func unpackAndVerify(_ zip: URL, in work: URL, expecting version: AppVersion, bundleIdentifier: String,
                                       requirement: String? = nil) throws -> URL {
        let out = work.appendingPathComponent("unpacked")
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path])
        let app = out.appendingPathComponent("AutoAnalyst.app")
        guard let bundle = Bundle(url: app) else { throw UpdateError.notAnUpdate("no AutoAnalyst.app in the download") }
        guard bundle.bundleIdentifier == bundleIdentifier else { throw UpdateError.notAnUpdate("different bundle identifier") }
        let v = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
        guard v == version else { throw UpdateError.notAnUpdate("version \(v?.description ?? "?") instead of \(version)") }
        do { try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) } catch {
            throw UpdateError.notAnUpdate("its signature doesn't verify")
        }
        // An installed app signed with the AutoAnalyst certificate only accepts updates signed with it too.
        if let requirement, isCertificateRequirement(requirement) {
            do { try run("/usr/bin/codesign", ["--verify", "-R=" + requirement, app.path]) } catch {
                throw UpdateError.notAnUpdate("it isn't signed with the same certificate as the installed app")
            }
        }
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    /// Swaps the new bundle in for the running one. Asks for an administrator password only when the
    /// app's folder isn't writable, and then hands the app to the user so later updates don't ask.
    public static func replace(_ target: URL, with newApp: URL) throws {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        if fm.isWritableFile(atPath: folder.path), fm.isWritableFile(atPath: target.path) {
            // Stage next to the target (same volume), then swap atomically.
            let staged = folder.appendingPathComponent(".AutoAnalyst-update-\(UUID().uuidString).app")
            try run("/usr/bin/ditto", [newApp.path, staged.path])
            do {
                _ = try fm.replaceItemAt(target, withItemAt: staged)
            } catch {
                try? fm.removeItem(at: staged)
                throw UpdateError.installFailed(error.localizedDescription)
            }
        } else {
            func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            let shell = "rm -rf \(q(target.path)) && /usr/bin/ditto \(q(newApp.path)) \(q(target.path)) && "
                + "/usr/bin/xattr -dr com.apple.quarantine \(q(target.path)); /usr/sbin/chown -R \(getuid()) \(q(target.path))"
            let script = "do shell script \"\(shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
            do { try run("/usr/bin/osascript", ["-e", script]) } catch {
                throw UpdateError.installFailed("an administrator password is needed to write to \(folder.path)")
            }
        }
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw UpdateError.installFailed("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(out.prefix(300))")
        }
        return out
    }
}

@testable import AutoAnalystCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest

final class UpdateTests: XCTestCase {
    var session: URLSession!
    var dir: URL!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("upd-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        MockURLProtocol.reset()
        super.tearDown()
    }

    func release(tag: String, name: String, digest: String?, draft: Bool = false, withZip: Bool = true) -> String {
        var assets: [[String: Any]] = []
        if withZip {
            var zip: [String: Any] = ["name": "AutoAnalyst-macos-universal.zip",
                                      "browser_download_url": "https://github.com/o/r/releases/download/\(tag)/AutoAnalyst-macos-universal.zip"]
            if let digest { zip["digest"] = "sha256:\(digest)" }
            assets.append(zip)
        }
        assets.append(["name": "AutoAnalyst-macos-universal.zip.sha256",
                       "browser_download_url": "https://github.com/o/r/releases/download/\(tag)/AutoAnalyst-macos-universal.zip.sha256"])
        let obj: [String: Any] = ["tag_name": tag, "name": name, "body": "notes", "draft": draft,
                                  "html_url": "https://github.com/o/r/releases/tag/\(tag)", "assets": assets]
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    func testVersionsParseAndCompare() throws {
        XCTAssertEqual(AppVersion("v0.1.62")?.description, "0.1.62")
        XCTAssertEqual(AppVersion("AutoAnalyst 0.1.65 (nightly)")?.description, "0.1.65")
        XCTAssertNil(AppVersion("nightly"))
        let a = try XCTUnwrap(AppVersion("0.1.9")), b = try XCTUnwrap(AppVersion("0.1.10")), c = try XCTUnwrap(AppVersion("0.2"))
        XCTAssertLessThan(a, b)
        XCTAssertLessThan(b, c)
        XCTAssertEqual(AppVersion("1.0"), AppVersion("1.0.0"))
        XCTAssertEqual(Set([AppVersion("1.0")!, AppVersion("1.0.0")!]).count, 1)
    }

    func testStableAndNightlyReleasesAreRead() async throws {
        MockURLProtocol.route("releases/latest", [NetworkTests.json(release(tag: "v0.1.70", name: "AutoAnalyst 0.1.70", digest: String(repeating: "a", count: 64)))])
        MockURLProtocol.route("releases/tags/nightly", [NetworkTests.json(release(tag: "nightly", name: "AutoAnalyst 0.1.75 (nightly)", digest: nil))])
        let checker = UpdateChecker(repository: "o/r", session: session)
        let stable = try await checker.latest(.stable)
        XCTAssertEqual(stable.version.description, "0.1.70")
        XCTAssertEqual(stable.digest, String(repeating: "a", count: 64))
        let nightly = try await checker.latest(.nightly)
        XCTAssertEqual(nightly.version.description, "0.1.75")     // from the title: the tag is just "nightly"
        XCTAssertNil(nightly.digest)
        XCTAssertNotNil(nightly.checksumURL)

        XCTAssertNil(UpdateChecker.parse(Data(release(tag: "v1.0", name: "x", digest: nil, draft: true).utf8)))
        XCTAssertNil(UpdateChecker.parse(Data(release(tag: "v1.0", name: "x", digest: nil, withZip: false).utf8)))
        XCTAssertNil(UpdateChecker.parse(Data(release(tag: "nightly", name: "Nightly build", digest: nil).utf8)))
    }

    func testOfferOnlyNewerAndNotDismissed() throws {
        let u = try XCTUnwrap(UpdateChecker.parse(Data(release(tag: "v0.1.70", name: "", digest: nil).utf8)))
        XCTAssertTrue(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.62")!, dismissed: nil))
        XCTAssertFalse(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.70")!, dismissed: nil))
        XCTAssertFalse(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.80")!, dismissed: nil))
        XCTAssertFalse(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.62")!, dismissed: "0.1.70"))
        XCTAssertTrue(UpdateChecker.shouldOffer(u, current: AppVersion("0.1.62")!, dismissed: "0.1.65"))
    }

    func testDownloadIsVerifiedAgainstDigestOrChecksumFile() async throws {
        let payload = Data("pretend zip".utf8)
        let file = dir.appendingPathComponent("p")
        try payload.write(to: file)
        let good = try UpdateChecker.sha256(of: file)
        XCTAssertEqual(good, "80dc3ec4b78904c051e55f986109aa4626fbb3b79bad2943fb5bcb1fab4f182a")   // = shasum -a 256
        let checker = UpdateChecker(repository: "o/r", session: session)
        let zipRoute = "releases/download/v0.1.70/AutoAnalyst-macos-universal.zip"

        // GitHub's digest matches.
        MockURLProtocol.route(zipRoute, [.init(status: 200, body: payload, contentType: "application/zip")])
        let ok = try XCTUnwrap(UpdateChecker.parse(Data(release(tag: "v0.1.70", name: "", digest: good).utf8)))
        let path = try await checker.download(ok, into: dir)
        XCTAssertEqual(try Data(contentsOf: path), payload)

        // Wrong digest: refused and removed.
        let bad = try XCTUnwrap(UpdateChecker.parse(Data(release(tag: "v0.1.70", name: "", digest: String(repeating: "0", count: 64)).utf8)))
        do { _ = try await checker.download(bad, into: dir); XCTFail("expected a mismatch") } catch let e as UpdateError {
            if case .checksumMismatch = e {} else { XCTFail("\(e)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("AutoAnalyst-macos-universal.zip").path))

        // No digest: falls back to the .sha256 file.
        MockURLProtocol.reset()
        MockURLProtocol.route(zipRoute + ".sha256", [.init(status: 200, body: Data("\(good)  AutoAnalyst-macos-universal.zip\n".utf8), contentType: "text/plain")])
        MockURLProtocol.route(zipRoute, [.init(status: 200, body: payload, contentType: "application/zip")])
        let viaFile = try XCTUnwrap(UpdateChecker.parse(Data(release(tag: "v0.1.70", name: "", digest: nil).utf8)))
        _ = try await checker.download(viaFile, into: dir)
    }
}

final class UpdateInstallerTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("inst-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// A minimal signed AutoAnalyst.app (the executable is a copy of /usr/bin/true).
    func makeApp(in folder: URL, id: String = "app.autoanalyst.AutoAnalyst", version: String) throws -> URL {
        let app = folder.appendingPathComponent("AutoAnalyst.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent("AutoAnalyst"))
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "AutoAnalyst", "CFBundlePackageType": "APPL",
                                    "CFBundleShortVersionString": version, "CFBundleVersion": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try UpdateInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        return app
    }

    func zip(_ app: URL, to name: String) throws -> URL {
        let z = dir.appendingPathComponent(name)
        try UpdateInstaller.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, z.path])
        return z
    }

    func folder(_ name: String) throws -> URL {
        let f = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    func testAcceptsAMatchingSignedUpdateAndRefusesOthers() throws {
        let id = "app.autoanalyst.AutoAnalyst"
        let good = try zip(try makeApp(in: try folder("src1"), version: "0.1.70"), to: "good.zip")
        let app = try UpdateInstaller.unpackAndVerify(good, in: try folder("w1"), expecting: AppVersion("0.1.70")!, bundleIdentifier: id)
        XCTAssertEqual(app.lastPathComponent, "AutoAnalyst.app")

        XCTAssertThrowsError(try UpdateInstaller.unpackAndVerify(good, in: try folder("w2"), expecting: AppVersion("0.1.71")!, bundleIdentifier: id))
        XCTAssertThrowsError(try UpdateInstaller.unpackAndVerify(good, in: try folder("w3"), expecting: AppVersion("0.1.70")!, bundleIdentifier: "other.app"))

        // Modified after signing: the signature no longer verifies.
        let tamperedApp = try makeApp(in: try folder("src2"), version: "0.1.70")
        try Data("#!/bin/sh\n".utf8).write(to: tamperedApp.appendingPathComponent("Contents/MacOS/AutoAnalyst"))
        let tampered = try zip(tamperedApp, to: "tampered.zip")
        XCTAssertThrowsError(try UpdateInstaller.unpackAndVerify(tampered, in: try folder("w4"), expecting: AppVersion("0.1.70")!, bundleIdentifier: id)) { e in
            XCTAssertEqual(e as? UpdateError, .notAnUpdate("its signature doesn't verify"))
        }
    }

    func testReplaceSwapsTheInstalledAppAndLeavesNoStagingCopy() throws {
        let installedFolder = try folder("Applications")
        let installed = try makeApp(in: installedFolder, version: "0.1.62")
        let newApp = try makeApp(in: try folder("new"), version: "0.1.70")
        try UpdateInstaller.replace(installed, with: newApp)
        let version = Bundle(url: installed).flatMap { _ in
            NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
        }
        XCTAssertEqual(version, "0.1.70")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: installedFolder.path)
        XCTAssertEqual(leftovers, ["AutoAnalyst.app"])
        XCTAssertNoThrow(try UpdateInstaller.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", installed.path]))
    }
}

extension UpdateInstallerTests {
    func testDesignatedRequirementParsingAndCertificateCheck() throws {
        let out = "Executable=/A.app/Contents/MacOS/A\ndesignated => identifier \"app.autoanalyst.AutoAnalyst\" and certificate root = H\"4b6c\"\n"
        XCTAssertEqual(UpdateInstaller.parseDesignatedRequirement(out), "identifier \"app.autoanalyst.AutoAnalyst\" and certificate root = H\"4b6c\"")
        XCTAssertNil(UpdateInstaller.parseDesignatedRequirement("Executable=/x"))
        XCTAssertTrue(UpdateInstaller.isCertificateRequirement("identifier \"x\" and certificate root = H\"1\""))
        XCTAssertFalse(UpdateInstaller.isCertificateRequirement("cdhash H\"abc\""))
        XCTAssertFalse(UpdateInstaller.isCertificateRequirement(nil))

        // An ad-hoc signed bundle has a cdhash requirement.
        let adHoc = try makeApp(in: try folder("adhoc"), version: "0.1.70")
        XCTAssertFalse(UpdateInstaller.isCertificateRequirement(UpdateInstaller.designatedRequirement(of: adHoc)))
    }

    func testRequirementIsEnforcedWhenTheInstalledAppHasACertificate() throws {
        let zip = try zip(try makeApp(in: try folder("src"), version: "0.1.70"), to: "u.zip")
        let id = "app.autoanalyst.AutoAnalyst"
        // A requirement the (ad-hoc) download can't meet is refused…
        XCTAssertThrowsError(try UpdateInstaller.unpackAndVerify(zip, in: try folder("w1"), expecting: AppVersion("0.1.70")!, bundleIdentifier: id,
                                                                 requirement: "identifier \"\(id)\" and certificate root = H\"0000000000000000000000000000000000000000\"")) { e in
            XCTAssertEqual(e as? UpdateError, .notAnUpdate("it isn't signed with the same certificate as the installed app"))
        }
        // …an ad-hoc installed app (no certificate) doesn't impose one.
        XCTAssertNoThrow(try UpdateInstaller.unpackAndVerify(zip, in: try folder("w2"), expecting: AppVersion("0.1.70")!, bundleIdentifier: id,
                                                             requirement: "cdhash H\"abc\""))
    }
}

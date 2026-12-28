import Foundation
import Testing
@testable import Coco

struct UpdaterTests {
    @Test func appVersionParsesAndComparesSemVer() throws {
        let v100 = try #require(AppVersion("1.0.0"))
        let v10 = try #require(AppVersion("1.0"))
        let v101 = try #require(AppVersion("v1.0.1"))
        let v120 = try #require(AppVersion("V1.2.0"))
        let v1100 = try #require(AppVersion("v1.10.0"))
        let v200 = try #require(AppVersion("2.0.0"))

        #expect(v10 == v100)
        #expect(v100.description == "1.0.0")
        #expect(v100 < v101)
        #expect(v101 < v120)
        #expect(v120 < v1100)
        #expect(v1100 < v200)

        // Pre-releases and malformed tags are rejected.
        #expect(AppVersion("v1.1.0-beta.1") == nil)
        #expect(AppVersion("1") == nil)
        #expect(AppVersion("not-a-version") == nil)
        #expect(AppVersion("") == nil)
    }

    @Test func releasePayloadParsesCocoZipAndSha256Digest() throws {
        let digest = String(repeating: "a", count: 64)
        let json = """
        {
          "tag_name": "v1.1.0",
          "body": "Window perching and automatic updates.",
          "html_url": "https://github.com/paologiua/coco/releases/tag/v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "checksums.txt",
              "browser_download_url": "https://github.com/paologiua/coco/releases/download/v1.1.0/checksums.txt"
            },
            {
              "name": "Coco-1.1.0.zip",
              "browser_download_url": "https://github.com/paologiua/coco/releases/download/v1.1.0/Coco-1.1.0.zip",
              "digest": "sha256:\(digest)"
            }
          ]
        }
        """
        let release = try ReleaseInfo.parse(githubReleaseJSON: Data(json.utf8))
        #expect(release.version == AppVersion(major: 1, minor: 1, patch: 0))
        #expect(release.assetName == "Coco-1.1.0.zip")
        #expect(release.downloadURL.lastPathComponent == "Coco-1.1.0.zip")
        #expect(release.sha256Digest == digest)
        #expect(release.notes == "Window perching and automatic updates.")
    }

    @Test func releasePayloadRejectsDraftPrereleaseAndMissingZip() throws {
        let noZip = """
        {
          "tag_name": "v1.1.0",
          "html_url": "https://github.com/paologiua/coco/releases/tag/v1.1.0",
          "assets": []
        }
        """
        #expect(throws: UpdateError.self) {
            _ = try ReleaseInfo.parse(githubReleaseJSON: Data(noZip.utf8))
        }

        let prerelease = """
        {
          "tag_name": "v1.1.0",
          "html_url": "https://github.com/paologiua/coco/releases/tag/v1.1.0",
          "prerelease": true,
          "assets": [
            {
              "name": "Coco-1.1.0.zip",
              "browser_download_url": "https://github.com/paologiua/coco/releases/download/v1.1.0/Coco-1.1.0.zip"
            }
          ]
        }
        """
        #expect(throws: UpdateError.self) {
            _ = try ReleaseInfo.parse(githubReleaseJSON: Data(prerelease.utf8))
        }
    }

    @Test func savedStateDefaultsUpdateModeToAutomaticForOlderFiles() throws {
        // Legacy state JSON written before `updateMode` existed.
        let legacyJSON = """
        {
          "firstLaunchDone": true,
          "hidden": false,
          "lastUpdate": "2026-09-14T10:00:00Z",
          "launchAtLogin": false,
          "needs": { "affection": 80, "energy": 90, "hunger": 70 },
          "pettingGivenInWindow": 0,
          "pettingWindowStart": "2026-09-14T10:00:00Z",
          "sleep": "awake"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(SavedState.self, from: Data(legacyJSON.utf8))
        #expect(decoded.updateMode == nil)
        #expect(decoded.effectiveUpdateMode == .automatic)

        // Fresh state and explicit modes persist cleanly.
        let sim = Simulation(state: .fresh())
        #expect(sim.state.effectiveUpdateMode == .automatic)
        sim.setUpdateMode(.askBeforeUpdating)
        #expect(sim.state.effectiveUpdateMode == .askBeforeUpdating)
        sim.setUpdateMode(.manual)
        #expect(sim.state.effectiveUpdateMode == .manual)
    }

    @Test func sha256HexMatchesKnownVector() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("coco-sha-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("hello".utf8).write(to: tmp)
        let hash = try AppUpdater.sha256Hex(of: tmp)
        #expect(hash == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
    }

    @Test func onlyOurOwnSignatureIsAccepted() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
        #expect(script.contains("SIGNER=\"\(AppUpdater.signer)\""), "a release nobody could install")

        // Intact, but signed by nobody in particular.
        let tool = FileManager.default.temporaryDirectory.appendingPathComponent("coco-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tool) }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: tool)
        func codesign(_ arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            process.arguments = arguments + [tool.path]
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        #expect(try codesign(["--force", "--sign", "-"]) == 0)
        #expect(try codesign(["--verify", "--strict"]) == 0)
        #expect(!AppUpdater.isSignedByUs(tool))
    }

    @Test func aBundleWhoseVersionIsNotItsTagIsRejected() throws {
        let tag = AppVersion(major: 1, minor: 1, patch: 0)
        try AppUpdater.verifyVersion("1.1.0", matches: tag)
        #expect(throws: UpdateError.self) { try AppUpdater.verifyVersion("1.0.2", matches: tag) }
        #expect(throws: UpdateError.self) { try AppUpdater.verifyVersion(nil, matches: tag) }
    }

    @Test func theFailedVersionIsReadFromTheRelaunchArguments() {
        #expect(AppUpdater.failedVersion(in: ["Coco", "--update-failed", "1.1.0"])
                == AppVersion(major: 1, minor: 1, patch: 0))
        #expect(AppUpdater.failedVersion(in: ["Coco", "--update-failed"]) == nil)
        #expect(AppUpdater.failedVersion(in: ["Coco"]) == nil)
    }

    /// Runs the real swap script on scratch folders, with `open` replaced by a stub that
    /// records how it was called.
    private func runSwap(prepare: (_ apps: URL, _ staging: URL) throws -> Void)
        throws -> (apps: URL, opened: String, cleanUp: () -> Void) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("coco-swap-\(UUID().uuidString)")
        let apps = root.appendingPathComponent("apps"), staging = root.appendingPathComponent("staging")
        let bin = root.appendingPathComponent("bin"), log = root.appendingPathComponent("opened")
        for dir in [apps.appendingPathComponent("Coco.app"), staging, bin] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("old".utf8).write(to: apps.appendingPathComponent("Coco.app/version"))
        let stub = bin.appendingPathComponent("open")
        try Data("#!/bin/sh\necho \"$@\" >> '\(log.path)'\n".utf8).write(to: stub)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        try prepare(apps, staging)

        // A process that has already exited, standing in for the Coco being replaced.
        let gone = Process()
        gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try gone.run()
        gone.waitUntilExit()

        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", AppUpdater.swapScript, "coco-updater", String(gone.processIdentifier),
                        apps.appendingPathComponent("Coco.app").path,
                        staging.appendingPathComponent("Coco.app").path, staging.path, "1.1.0"]
        sh.environment = ["PATH": "\(bin.path):/usr/bin:/bin"]
        sh.standardError = FileHandle.nullDevice
        try sh.run()
        sh.waitUntilExit()
        let opened = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return (apps, opened, {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: apps.path)
            try? fm.removeItem(at: root)
        })
    }

    private func installedVersion(in apps: URL) -> String? {
        try? String(contentsOf: apps.appendingPathComponent("Coco.app/version"), encoding: .utf8)
    }

    @Test func aSuccessfulSwapOpensTheNewBundle() throws {
        let run = try runSwap { _, staging in
            let app = staging.appendingPathComponent("Coco.app")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try Data("new".utf8).write(to: app.appendingPathComponent("version"))
        }
        defer { run.cleanUp() }
        #expect(installedVersion(in: run.apps) == "new")
        #expect(run.opened.contains("-n"))
        #expect(!run.opened.contains(AppUpdater.failedUpdateFlag))
    }

    @Test func aFailedSwapReopensTheOldBundle() throws {
        // The new bundle is missing, so the swap fails halfway and is rolled back.
        let rolledBack = try runSwap { _, _ in }
        defer { rolledBack.cleanUp() }
        #expect(installedVersion(in: rolledBack.apps) == "old")
        #expect(rolledBack.opened.contains("--update-failed 1.1.0"))

        // The old bundle cannot even be moved aside.
        let denied = try runSwap { apps, _ in
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: apps.path)
        }
        defer { denied.cleanUp() }
        #expect(installedVersion(in: denied.apps) == "old")
        #expect(denied.opened.contains("--update-failed 1.1.0"))
    }
}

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
    ///
    /// `newOneStarts` is whether the stub says, as the new Coco would, that she has started.
    /// `old` stands in for the Coco being replaced: one that has already quit, if not given.
    private func runSwap(newOneStarts: Bool = true, openFails: Bool = false, old: Process? = nil,
                         prepare: (_ apps: URL, _ staging: URL) throws -> Void)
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
        try Data("""
        #!/bin/sh
        echo "$@" >> '\(log.path)'
        [ "$1" = -n ] || exit 0
        \(openFails ? "exit 1" : "")
        \(newOneStarts ? "touch \"$5\"" : "")
        """.utf8).write(to: stub)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        try prepare(apps, staging)

        let gone = old ?? Process()
        if old == nil {
            gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try gone.run()
            gone.waitUntilExit()
        }

        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", AppUpdater.swapScript, "coco-updater", String(gone.processIdentifier),
                        apps.appendingPathComponent("Coco.app").path,
                        staging.appendingPathComponent("Coco.app").path, staging.path, "1.1.0", "3", "5"]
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

    private func stageNewBundle(in staging: URL) throws {
        let app = staging.appendingPathComponent("Coco.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: app.appendingPathComponent("version"))
    }

    private func contents(of apps: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: apps.path).sorted()
    }

    @Test func aNewCocoThatDoesNotStartGivesWayToTheOldOne() throws {
        for openFails in [true, false] {
            let run = try runSwap(newOneStarts: false, openFails: openFails) { _, staging in
                try stageNewBundle(in: staging)
            }
            defer { run.cleanUp() }
            #expect(installedVersion(in: run.apps) == "old")
            #expect(run.opened.contains("--update-failed 1.1.0"))
            #expect(try contents(of: run.apps) == ["Coco.app"])
        }
    }

    @Test func aCocoThatWillNotQuitIsKilledAndReplaced() throws {
        let stubborn = Process()
        stubborn.executableURL = URL(fileURLWithPath: "/bin/sh")
        stubborn.arguments = ["-c", "trap '' TERM; while :; do sleep 0.1; done"]
        try stubborn.run()
        defer { if stubborn.isRunning { kill(stubborn.processIdentifier, SIGKILL) } }
        let run = try runSwap(old: stubborn) { _, staging in try stageNewBundle(in: staging) }
        defer { run.cleanUp() }
        stubborn.waitUntilExit()
        #expect(stubborn.terminationStatus == SIGKILL)
        #expect(installedVersion(in: run.apps) == "new")
    }

    @Test func aLeftoverThatCannotBeDeletedDoesNotBlockTheUpdate() throws {
        let fm = FileManager.default
        var stuck: [URL] = []
        let run = try runSwap { apps, staging in
            try stageNewBundle(in: staging)
            for name in ["Coco.app.old", ".Coco.app.old-1-1"] {
                let folder = apps.appendingPathComponent(name)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data().write(to: folder.appendingPathComponent("file"))
                try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
                stuck.append(folder)
            }
        }
        defer {
            for folder in stuck { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            run.cleanUp()
        }
        #expect(installedVersion(in: run.apps) == "new")
        #expect(!run.opened.contains(AppUpdater.failedUpdateFlag))
    }

    @MainActor
    @Test func theNewCocoSaysThatSheHasStarted() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("coco-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let updater = AppUpdater(arguments: ["Coco", AppUpdater.startedFlag, file.path])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        updater.confirmStarted()
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aReleaseThisMacCannotRunIsRejected() throws {
        let mac = OperatingSystemVersion(majorVersion: 26, minorVersion: 3, patchVersion: 0)
        for fine in [nil, "14.0", "26", "26.0", "26.3", "26.3.0"] {
            try AppUpdater.verifyMinimumSystem(fine, running: mac)
        }
        for tooNew in ["26.3.1", "26.4", "27", "27.0"] {
            #expect(throws: UpdateError.self) { try AppUpdater.verifyMinimumSystem(tooNew, running: mac) }
        }
    }

    @Test func whereCocoCannotBeReplacedIsKnownBeforeDownloading() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("coco-place-\(UUID().uuidString)")
        let app = folder.appendingPathComponent("Coco.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? fm.removeItem(at: folder)
        }
        func problem(_ url: URL) -> String? { AppUpdater.locationProblem(of: url)?.errorDescription }
        #expect(problem(app) == nil)
        #expect(problem(folder.appendingPathComponent("Gone.app")) == UpdateError.movedWhileOpen.errorDescription)
        #expect(problem(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Coco.app"))
                == UpdateError.mustMoveToApplications.errorDescription)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        #expect(problem(app) == UpdateError.mustMoveToApplications.errorDescription)
    }

    @Test func aCheckIsDueUntilOneSucceedsAndAgainTwelveHoursLater() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(AppUpdater.isCheckDue(last: nil, now: now))
        #expect(!AppUpdater.isCheckDue(last: now - 3600, now: now))
        #expect(AppUpdater.isCheckDue(last: now - 12 * 3600, now: now))
        #expect(AppUpdater.isCheckDue(last: now + 3600, now: now), "the clock was set back")
    }

    @Test func aFailedUpdateIsRememberedUntilItIsSettled() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let failed = AppVersion(major: 1, minor: 2, patch: 0), newer = AppVersion(major: 1, minor: 2, patch: 1)
        let problem = UpdateProblem(version: failed, error: UpdateError.checksumMismatch, now: now)
        #expect(problem.holdsBack(failed, now: now + 3600))
        #expect(!problem.holdsBack(failed, now: now + 13 * 3600))
        #expect(!problem.holdsBack(newer, now: now), "a newer release may well work")
        #expect(!problem.isSettled(by: AppVersion(major: 1, minor: 1, patch: 0)))
        #expect(problem.isSettled(by: failed) && problem.isSettled(by: newer))
        let dropped = UpdateProblem(version: failed, error: URLError(.networkConnectionLost), now: now)
        #expect(!dropped.holdsBack(failed, now: now))

        var state = SavedState.fresh(now: now)
        state.updateProblem = problem
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(SavedState.self, from: encoder.encode(state)).updateProblem == problem)
    }

    @Test func aSuccessfulSwapOpensTheNewBundle() throws {
        let run = try runSwap { _, staging in try stageNewBundle(in: staging) }
        defer { run.cleanUp() }
        #expect(try contents(of: run.apps) == ["Coco.app"])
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

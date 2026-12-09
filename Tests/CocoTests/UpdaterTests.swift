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
}

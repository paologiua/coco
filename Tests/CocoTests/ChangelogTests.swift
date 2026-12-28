import Foundation
import Testing
@testable import Coco

struct ChangelogTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("coco-\(UUID().uuidString)")
    }

    @Test func whoUpdatesFromBeforeTheChangelogSeesItOnce() throws {
        let store = Store(directory: directory())
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        var old = SavedState.fresh()
        old.firstLaunchDone = true
        store.save(old)
        #expect(try !String(contentsOf: store.url, encoding: .utf8).contains("changelogSeen"))

        let sim = Simulation(state: store.load())
        #expect(Changelog.isNews(for: sim.state))
        sim.markChangelogSeen()
        store.save(sim.state)
        #expect(!Changelog.isNews(for: store.load()))
    }

    @Test func aNewCocoHasNothingToTell() {
        let sim = Simulation(state: .fresh())
        #expect(!Changelog.isNews(for: sim.state))
        // As at launch, before the egg is opened.
        sim.markChangelogSeen()
        sim.markFirstLaunchDone()
        #expect(!Changelog.isNews(for: sim.state))
    }

    @Test func aLaterEditionIsNewsAgain() {
        var state = SavedState.fresh()
        state.firstLaunchDone = true
        state.changelogSeen = Changelog.edition - 1
        #expect(Changelog.isNews(for: state))
    }
}

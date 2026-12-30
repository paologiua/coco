import AppKit
import Foundation
import Testing
@testable import Coco

struct HatTests {
    let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CocoTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    // MARK: - Seasonal & Birthday Schedule

    @Test func christmasWindowActivatesSantaHatDec23ThroughDec30() {
        let bday = DateComponents(month: 9, day: 14)

        #expect(HatSchedule.automaticHat(on: date(2026, 12, 22), birthday: bday, calendar: calendar) == nil)
        #expect(HatSchedule.automaticHat(on: date(2026, 12, 23), birthday: bday, calendar: calendar)
                == .init(hat: .santa, eventKey: "christmas-2026"))
        #expect(HatSchedule.automaticHat(on: date(2026, 12, 26), birthday: bday, calendar: calendar)
                == .init(hat: .santa, eventKey: "christmas-2026"))
        #expect(HatSchedule.automaticHat(on: date(2026, 12, 30), birthday: bday, calendar: calendar)
                == .init(hat: .santa, eventKey: "christmas-2026"))
    }

    @Test func newYearActivatesPartyHatDec31AndJan1WithSharedEventKey() {
        let bday = DateComponents(month: 9, day: 14)

        let dec31 = HatSchedule.automaticHat(on: date(2026, 12, 31), birthday: bday, calendar: calendar)
        let jan1  = HatSchedule.automaticHat(on: date(2027, 1, 1), birthday: bday, calendar: calendar)
        let jan2  = HatSchedule.automaticHat(on: date(2027, 1, 2), birthday: bday, calendar: calendar)

        #expect(dec31 == .init(hat: .party, eventKey: "newyear-2026"))
        #expect(jan1 == .init(hat: .party, eventKey: "newyear-2026"))
        #expect(jan2 == nil)
    }

    @Test func birthdayActivatesPartyHatAndTakesPrecedenceOverChristmas() {
        let normalBday = DateComponents(month: 9, day: 14)
        #expect(HatSchedule.automaticHat(on: date(2026, 9, 14), birthday: normalBday, calendar: calendar)
                == .init(hat: .party, eventKey: "birthday-2026"))

        let dec25Bday = DateComponents(month: 12, day: 25)
        #expect(HatSchedule.automaticHat(on: date(2026, 12, 25), birthday: dec25Bday, calendar: calendar)
                == .init(hat: .party, eventKey: "birthday-2026"))
    }

    // MARK: - Manual Override, Dismissal & Persistence

    @Test func dismissingAutoHatStaysOffForThatHolidayOnly() {
        let sim = Simulation(state: .fresh(now: date(2026, 12, 26)))

        // Automatically wearing Santa Hat on Dec 26.
        #expect(sim.activeHat(on: date(2026, 12, 26), calendar: calendar) == .santa)
        #expect(sim.isWearingAutomaticHat(on: date(2026, 12, 26), calendar: calendar))

        // User chooses "None" from the menu on Dec 26.
        sim.selectHat(nil, at: date(2026, 12, 26), calendar: calendar)
        #expect(sim.activeHat(on: date(2026, 12, 26), calendar: calendar) == nil)
        #expect(sim.activeHat(on: date(2026, 12, 30), calendar: calendar) == nil)

        // New Year's Eve (Dec 31) still auto-activates Party Hat!
        #expect(sim.activeHat(on: date(2026, 12, 31), calendar: calendar) == .party)
        #expect(sim.isWearingAutomaticHat(on: date(2026, 12, 31), calendar: calendar))

        // Dismissing on Dec 31 keeps it off on Jan 1 too.
        sim.selectHat(nil, at: date(2026, 12, 31), calendar: calendar)
        #expect(sim.activeHat(on: date(2026, 12, 31), calendar: calendar) == nil)
        #expect(sim.activeHat(on: date(2027, 1, 1), calendar: calendar) == nil)
    }

    @Test func reEnablingActiveHolidayHatDoesNotStickPastHoliday() {
        let sim = Simulation(state: .fresh(now: date(2026, 12, 26)))
        sim.selectHat(nil, at: date(2026, 12, 26), calendar: calendar)
        #expect(sim.activeHat(on: date(2026, 12, 26), calendar: calendar) == nil)

        // User re-selects Santa Hat on Dec 26 -> wears it now, still hands over to Party on Dec 31 and None on Jan 2.
        sim.selectHat(.santa, at: date(2026, 12, 26), calendar: calendar)
        #expect(sim.activeHat(on: date(2026, 12, 26), calendar: calendar) == .santa)
        #expect(sim.activeHat(on: date(2026, 12, 31), calendar: calendar) == .party)
        #expect(sim.activeHat(on: date(2027, 1, 2), calendar: calendar) == nil)
    }

    @Test func manualHatPersistsAcrossStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("coco-hat-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = Store(directory: dir)
        let sim = Simulation(state: .fresh(now: date(2026, 5, 10)))
        sim.selectHat(.crown, at: date(2026, 5, 10), calendar: calendar)
        store.save(sim.state)

        let reloaded = Simulation(state: store.load(now: date(2026, 5, 11)))
        #expect(reloaded.activeHat(on: date(2026, 5, 11), calendar: calendar) == .crown)
        #expect(!reloaded.isWearingAutomaticHat(on: date(2026, 5, 11), calendar: calendar))
    }

    // MARK: - Real Anchors & Runtime Compositing

    @Test func bundledHatAnchorsDecodeAll89FramesAndCompositeUpright() throws {
        let root = repoRoot()
        let anchorsURL = root.appendingPathComponent("Assets/Hats/hat-anchors.json")
        let data = try Data(contentsOf: anchorsURL)
        let decoded = try JSONDecoder().decode(HatAnchorsFile.self, from: data)
        #expect(decoded.frames.count == 89)
        #expect(decoded.frames["idle"] != nil)
        #expect(decoded.frames["peck_3"] != nil)
        #expect(decoded.frames["fall_7"] != nil)
        for i in 0..<6 {
            #expect(decoded.frames["tired_\(i)"] != nil, "missing hat anchor for tired_\(i)")
            #expect(decoded.frames["full_\(i)"] != nil, "missing hat anchor for full_\(i)")
        }

        let idleURL = root.appendingPathComponent("Assets/Sprites/idle.png")
        let partyURL = root.appendingPathComponent("Assets/Hats/party.png")
        let idleImg = try #require(NSImage(contentsOf: idleURL))
        let partyImg = try #require(NSImage(contentsOf: partyURL))
        let baseSprite = try #require(Sprite(name: "idle", source: idleImg))
        let wardrobe = HatWardrobe(anchors: decoded.frames, images: [.party: partyImg])

        let hatted = wardrobe.sprite(for: baseSprite, wearing: .party)
        #expect(hatted.name == "idle_hat_party")
        // The party hat extends above Coco's unhatted crown (idle minY is 74).
        #expect(hatted.drawnBounds.minY < baseSprite.drawnBounds.minY - 12)
        // Verify upright orientation: the red pompom sits near the TOP of the hat (y < 64),
        // well above the pivot at y = 78.
        let cg = try #require(hatted.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        var raw = [UInt8](repeating: 0, count: Canvas.width * Canvas.height * 4)
        raw.withUnsafeMutableBytes { buf in
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(data: buf.baseAddress, width: Canvas.width, height: Canvas.height,
                                bitsPerComponent: 8, bytesPerRow: Canvas.width * 4, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: Canvas.width, height: Canvas.height))
        }
        var redYs: [Int] = []
        for y in 0..<Canvas.height {
            for x in 0..<Canvas.width {
                let off = (y * Canvas.width + x) * 4
                let r = Int(raw[off]), g = Int(raw[off + 1]), b = Int(raw[off + 2]), a = Int(raw[off + 3])
                if a > 200 && r > 180 && g < 110 && b < 110 {
                    redYs.append(y)
                }
            }
        }
        #expect(!redYs.isEmpty, "expected red pompom pixels on composited party hat")
        if let minRedY = redYs.min(), let maxRedY = redYs.max() {
            #expect(minRedY >= 50 && maxRedY <= 66, "pompom should be upright at top of hat, got y=\(minRedY)..\(maxRedY)")
        }
    }

    @Test func allHatKindsHaveAssetsMenuIconsAndCompositeOnIdle() throws {
        let root = repoRoot()
        let anchorsURL = root.appendingPathComponent("Assets/Hats/hat-anchors.json")
        let data = try Data(contentsOf: anchorsURL)
        let decoded = try JSONDecoder().decode(HatAnchorsFile.self, from: data)

        let idleURL = root.appendingPathComponent("Assets/Sprites/idle.png")
        let idleImg = try #require(NSImage(contentsOf: idleURL))
        let baseSprite = try #require(Sprite(name: "idle", source: idleImg))

        var images: [HatKind: NSImage] = [:]
        for kind in HatKind.allCases {
            let url = root.appendingPathComponent("Assets/Hats/\(kind.rawValue).png")
            let img = try #require(NSImage(contentsOf: url), "missing PNG asset for hat \(kind.rawValue)")
            let cg = try #require(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
            #expect(cg.width % 2 == 0 && cg.height % 2 == 0, "\(kind.rawValue) should align to 2x art grid")
            images[kind] = img
        }

        let wardrobe = HatWardrobe(anchors: decoded.frames, images: images)
        for kind in HatKind.allCases {
            #expect(wardrobe.menuIcon(for: kind) != nil, "missing menu icon for \(kind.rawValue)")
            let hatted = wardrobe.sprite(for: baseSprite, wearing: kind)
            #expect(hatted.name == "idle_hat_\(kind.rawValue)")
            #expect(hatted.drawnBounds.minY < baseSprite.drawnBounds.minY - 6,
                    "\(kind.rawValue) should extend above Coco's unhatted crown")
        }

        // Verify all new refusal sprites exist on disk and composite a hat cleanly above the crown.
        for stem in ["tired", "full"] {
            for i in 0..<6 {
                let name = "\(stem)_\(i)"
                let url = root.appendingPathComponent("Assets/Sprites/\(name).png")
                let img = try #require(NSImage(contentsOf: url), "missing PNG asset for \(name)")
                let sprite = try #require(Sprite(name: name, source: img))
                let hatted = wardrobe.sprite(for: sprite, wearing: .party)
                #expect(hatted.name == "\(name)_hat_party")
                #expect(hatted.drawnBounds.minY < sprite.drawnBounds.minY - 10,
                        "party hat should sit upright above crown on \(name)")
            }
        }
    }
}

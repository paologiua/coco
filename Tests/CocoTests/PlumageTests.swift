import AppKit
import Foundation
import Testing
@testable import Coco

struct PlumageTests {
    private let assets = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Assets")

    private func image(_ path: String) throws -> NSImage {
        try #require(NSImage(contentsOf: assets.appendingPathComponent(path)))
    }

    /// RGBA, row by row.
    private func pixels(_ image: NSImage) throws -> [[UInt8]] {
        let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        var raw = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        raw.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: cg.width, height: cg.height,
                                bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        return stride(from: 0, to: raw.count, by: 4).map { Array(raw[$0..<$0 + 4]) }
    }

    /// Not turquoise, which is a glint beside her eye in one frame and not a feather.
    private func isVividGreen(_ p: [UInt8]) -> Bool {
        p[3] > 0 && Int(p[1]) > Int(p[0]) + 40 && Int(p[1]) > Int(p[2]) + 60
    }

    // MARK: - Who gets which

    @Test func anUpdatedCocoStaysGreen() throws {
        var old = SavedState.fresh()
        old.plumage = nil
        let data = try JSONEncoder().encode(old)
        #expect(!String(decoding: data, as: UTF8.self).contains("plumage"))
        let state = try JSONDecoder().decode(SavedState.self, from: data)
        #expect(state.effectivePlumage == .green)
    }

    @Test func aNewCocoCanBeAnyColourAndKeepsIt() throws {
        let drawn = (0..<500).compactMap { _ in SavedState.fresh().plumage }
        #expect(drawn.count == 500)
        #expect(Set(drawn) == Set(Plumage.allCases))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        for plumage in Plumage.allCases {
            var state = SavedState.fresh()
            state.plumage = plumage
            store.save(state)
            #expect(store.load().effectivePlumage == plumage)
        }
    }

    // MARK: - Dyeing

    @Test func noFrameKeepsGreenFeathersOrChangesShape() throws {
        let files = try FileManager.default
            .contentsOfDirectory(atPath: assets.appendingPathComponent("Sprites").path)
            .filter { $0.hasSuffix(".png") && !$0.contains("_hat") }.map { "Sprites/" + $0 }
            + (0..<12).map { String(format: "Hatch/hatch%02d.png", $0) }
        for file in files {
            let art = try image(file)
            let before = try pixels(art)
            for plumage in Plumage.allCases where plumage != .green {
                let after = try pixels(plumage.dyed(art))
                // Compared outside the macro, which would print every pixel on failure.
                let sameShape = zip(after, before).allSatisfy { $0[3] == $1[3] }
                let stillGreen = after.contains(where: isVividGreen)
                #expect(sameShape, "\(file) in \(plumage)")
                #expect(!stillGreen, "\(file) in \(plumage)")
            }
        }
    }

    @Test func beakFeetCheeksOutlineAndEggshellAreLeftAlone() throws {
        for plumage in Plumage.allCases {
            for (r, g, b) in [(0.95, 0.65, 0.25), (0.2, 0.4, 0.85), (0.03, 0.03, 0.04), (0.988, 0.965, 0.886)] {
                #expect(plumage.dyed(red: r, green: g, blue: b) == (r, g, b))
            }
        }
        let egg = try image("Hatch/hatch00.png")
        #expect(try pixels(Plumage.violet.dyed(egg)) == pixels(egg))
    }

    @Test func theSparklesInTheMenuBarStayYellow() throws {
        let art = try image("Menubar/mood_happy.png")
        func yellows(_ image: NSImage) throws -> Int {
            try pixels(image).filter { $0[3] == 255 && $0[0] > 220 && $0[1] > 200 && $0[2] < 80 }.count
        }
        #expect(try yellows(Plumage.blue.dyed(art)) == 0)
        #expect(try yellows(Plumage.blue.dyed(art, sparingSpecks: true)) > 0)
    }

    @Test func changingColourRedrawsHerWithAndWithoutAHat() throws {
        let idle = try #require(Sprite(name: "idle", source: image("Sprites/idle.png")))
        let anchors = try JSONDecoder().decode(
            HatAnchorsFile.self, from: Data(contentsOf: assets.appendingPathComponent("Hats/hat-anchors.json")))
        let wardrobe = HatWardrobe(anchors: anchors.frames, images: [.crown: try image("Hats/crown.png")])
        let dyed = DyedSprites()
        var bare = Set<[[UInt8]]>(), hatted = Set<[[UInt8]]>()
        for plumage in Plumage.allCases {
            let sprite = dyed.sprite(for: idle, in: plumage)
            #expect(sprite.name == "idle")
            bare.insert(try pixels(sprite.image))
            hatted.insert(try pixels(wardrobe.sprite(for: sprite, wearing: .crown, plumage: plumage).image))
        }
        #expect(bare.count == Plumage.allCases.count)
        #expect(hatted.count == Plumage.allCases.count)
    }
}

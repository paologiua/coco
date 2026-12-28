import AppKit

/// Files Coco is looking after. Only where they are: while she has them nothing is copied, moved
/// or opened, and letting go of the packet leaves them exactly where they were.
struct Packet: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        /// Finds the file again after it has been renamed or moved.
        let bookmark: Data?
        /// Where it was when she took it, for when there is no bookmark or it fails.
        let path: String

        init(url: URL) {
            bookmark = try? url.bookmarkData()
            path = url.standardizedFileURL.path
        }

        var name: String { (path as NSString).lastPathComponent }

        /// Where the file is now, or `nil` if it is gone.
        ///
        /// Only ever asked when the human reaches for the packet. At launch it could raise a
        /// question from macOS about a protected folder, out of nowhere.
        func locate() -> URL? {
            var stale = false
            if let bookmark,
               let url = try? URL(resolvingBookmarkData: bookmark,
                                  options: [.withoutUI, .withoutMounting],
                                  bookmarkDataIsStale: &stale),
               FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
    }

    private(set) var items: [Item]

    /// `nil` unless there is at least one file in it.
    init?(files: [URL]) {
        items = []
        add(files)
        if items.isEmpty { return nil }
    }

    /// The same file twice is one file.
    mutating func add(_ files: [URL]) {
        for file in files where file.isFileURL {
            let item = Item(url: file)
            if !items.contains(where: { $0.path == item.path }) { items.append(item) }
        }
    }

    func locate() -> [URL] { items.compactMap { $0.locate() } }
}

/// How the packet looks, and where it hangs from her beak.
enum PacketArt {
    /// One character is one art pixel, two canvas pixels a side, like the rest of her.
    static let rows = ["...kk.kk...",
                       "..krrkrrk..",
                       "...kkrkk...",
                       ".kkkkrkkkk.",
                       "kbbbbrbbbdk",
                       "kbbbbrbbbdk",
                       "krrrrrrrrrk",
                       "kbbbbrbbbdk",
                       "kddddrddddk",
                       ".kkkkkkkkk."]
    static let cell = 2.0
    static let size = CGSize(width: Double(rows[0].count) * cell, height: Double(rows.count) * cell)

    static let colours: [Character: NSColor] = [
        "k": NSColor(srgbRed: 0.20, green: 0.12, blue: 0.08, alpha: 1),
        "b": NSColor(srgbRed: 0.85, green: 0.66, blue: 0.42, alpha: 1),
        "d": NSColor(srgbRed: 0.70, green: 0.50, blue: 0.29, alpha: 1),
        "r": NSColor(srgbRed: 0.86, green: 0.24, blue: 0.22, alpha: 1),
    ]

    /// Tip of the beak from the base of the hat, along and across her head as it is tilted in
    /// `idle`. The hat's anchors already say where her head is in every frame, so the packet
    /// needs none of its own.
    private static let beak = CGPoint(x: 13, y: 23)
    private static let usualHatScale = 0.68

    /// The box the packet fills, in canvas pixels, facing right, origin top-left.
    ///
    /// `onGround` is beside her feet: she puts it down to eat and to sleep.
    static func rect(hat: HatTransform?, drawn: CGRect, onGround: Bool) -> CGRect {
        let floor = Double(Canvas.height - Canvas.floorMargin)
        if onGround { return CGRect(origin: CGPoint(x: 152, y: floor - size.height), size: size) }
        let tip: CGPoint
        if let hat {
            let angle = hat.rotation * .pi / 180, grown = hat.scaleX / usualHatScale
            let x = beak.x * grown, y = beak.y * grown
            tip = CGPoint(x: hat.x + x * cos(angle) - y * sin(angle),
                          y: hat.y + x * sin(angle) + y * cos(angle))
        } else {
            tip = CGPoint(x: drawn.maxX, y: drawn.minY + drawn.height * 0.3)
        }
        // On her own grid of art pixels, and never through the ground.
        func snap(_ value: Double) -> Double { (value / cell).rounded() * cell }
        return CGRect(x: snap(tip.x - size.width / 2),
                      y: min(snap(tip.y - cell), floor - size.height),
                      width: size.width, height: size.height)
    }

    /// Frames in which her head is at the ground.
    static func isEating(_ frame: String) -> Bool { frame.hasPrefix("peck_") }
}

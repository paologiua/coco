import AppKit

/// Which file it is, whatever it is called and wherever on its volume it has gone.
struct FileIdentity: Codable, Hashable, Sendable {
    let volume: String
    let number: UInt64

    /// `nil` where the number may later belong to another file, as on some USB disks and shares.
    init?(path: String) {
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.volumeUUIDStringKey, .volumeSupportsPersistentIDsKey])
        var info = stat()
        guard let volume = values?.volumeUUIDString, values?.volumeSupportsPersistentIDs == true,
              lstat(path, &info) == 0 else { return nil }
        self.volume = volume
        number = info.st_ino
    }

    /// Thrown away by the human, though still on the disk.
    static func isTrashed(_ path: String) -> Bool {
        path.contains("/.Trash/") || path.contains("/.Trashes/")
    }

    /// Where the file is now, on the volume that holds `neighbour`. Not if it is in the Trash.
    func path(onVolumeOf neighbour: String) -> String? {
        var disk = statfs()
        guard statfs(neighbour, &disk) == 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard fsgetpath(&buffer, buffer.count, &disk.f_fsid, number) > 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return !Self.isTrashed(path) && FileIdentity(path: path) == self ? path : nil
    }
}

/// Files Coco is looking after. Only where they are: while she has them nothing is copied, moved
/// or opened, and letting go of the packet leaves them exactly where they were.
struct Packet: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        /// Finds the file again after it has been renamed or moved.
        let bookmark: Data?
        /// Where it was when she took it, for when there is no bookmark or it fails.
        let path: String
        /// Tells it from another file that has taken its old name. A bookmark does not: it goes
        /// by the path first. `nil` in packets saved before there was one.
        let identity: FileIdentity?

        init(url: URL) {
            bookmark = try? url.bookmarkData()
            path = url.standardizedFileURL.path
            identity = FileIdentity(path: path)
        }

        var name: String { (path as NSString).lastPathComponent }

        /// Where the file is now, or `nil` if it is gone.
        ///
        /// Only ever asked when the human reaches for the packet. At launch it could raise a
        /// question from macOS about a protected folder, out of nowhere.
        func locate() -> URL? {
            guard let found = resolve() else { return nil }
            guard let identity, let other = FileIdentity(path: found.path), other != identity,
                  other.volume == identity.volume,
                  let own = identity.path(onVolumeOf: found.path)
            // Many applications save by putting a new file in the old one's place. Then the
            // old one is gone, and what stands at its path is still the human's file.
            else { return found }
            return URL(fileURLWithPath: own)
        }

        /// Whether the file is really gone, rather than on a disk that is not connected now.
        var isGone: Bool {
            var info = stat()
            guard locate() == nil, lstat(path, &info) != 0,
                  // Any other error is a disk or a server that does not answer.
                  errno == ENOENT || errno == ENOTDIR else { return false }
            return isVolumeMounted
        }

        private var isVolumeMounted: Bool {
            let mounted = FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: [.volumeUUIDStringKey]) ?? []
            // By its UUID where there is one: another disk may have taken the name.
            if let identity {
                return mounted.contains {
                    (try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString == identity.volume
                }
            }
            let known = bookmark.flatMap {
                URL.resourceValues(forKeys: [.volumeURLKey], fromBookmarkData: $0)?.volume
            }
            let parts = (path as NSString).pathComponents
            let volume: String
            if let known {
                volume = known.standardizedFileURL.path
            } else if parts.count > 2, parts[1] == "Volumes" {
                volume = "/Volumes/" + parts[2]
            } else {
                volume = "/"
            }
            return mounted.contains { $0.standardizedFileURL.path == volume }
        }

        private func resolve() -> URL? {
            var stale = false
            if let bookmark,
               let url = try? URL(resolvingBookmarkData: bookmark,
                                  options: [.withoutUI, .withoutMounting],
                                  bookmarkDataIsStale: &stale),
               !FileIdentity.isTrashed(url.path),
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
        // Each file is looked for on the disk once, however many there are.
        var held = Held()
        for item in items {
            if let here = item.locate() { held.insert(path: here.path, identity: FileIdentity(path: here.path)) }
        }
        for file in files where file.isFileURL {
            let item = Item(url: file)
            if held.insert(path: item.path, identity: item.identity) { items.append(item) }
        }
    }

    /// The files in the packet as they are now, told apart by identity, or by path if either of
    /// the two has none.
    private struct Held {
        private var identities: Set<FileIdentity> = []
        private var paths: Set<String> = []
        private var pathsWithoutIdentity: Set<String> = []

        /// Returns false if the file is already there.
        @discardableResult
        mutating func insert(path: String, identity: FileIdentity?) -> Bool {
            let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if let identity {
                guard !identities.contains(identity), !pathsWithoutIdentity.contains(path) else { return false }
                identities.insert(identity)
            } else {
                guard !paths.contains(path) else { return false }
                pathsWithoutIdentity.insert(path)
            }
            paths.insert(path)
            return true
        }
    }

    /// Takes out what has been handed over. `nil` once there is nothing left.
    func removing(_ gone: [Item]) -> Packet? {
        var rest = self
        rest.items.removeAll { gone.contains($0) }
        return rest.items.isEmpty ? nil : rest
    }

    struct Found: Equatable {
        let item: Item
        let url: URL
    }

    /// The files that are still there, each with the item it was found from.
    func find() -> [Found] {
        items.compactMap { item in item.locate().map { Found(item: item, url: $0) } }
    }

    func locate() -> [URL] { find().map(\.url) }

    /// No file in it can ever be handed over again.
    var isGone: Bool { items.allSatisfy(\.isGone) }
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

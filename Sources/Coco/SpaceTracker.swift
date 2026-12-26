import AppKit
import CoreGraphics

/// Tracks active macOS Spaces per display in left-to-right Mission Control order so Coco
/// can fly in from the exact edge the departing desktop slid toward.
///
/// Uses read-only dynamic lookup of `CGSMainConnectionID` / `CGSCopyManagedDisplaySpaces`
/// (requires zero TCC permissions) and degrades cleanly to `nil` if the private symbols
/// are ever unavailable on a future macOS release.
@MainActor
final class SpaceTracker {
    struct DisplaySpaces: Equatable, Sendable {
        let displayID: String
        let currentSpaceID: Int
        /// Managed Space IDs in left-to-right Mission Control order.
        let orderedSpaceIDs: [Int]
    }

    private struct Snapshot {
        let spaceID: Int
        let index: Int
    }

    private let snapshotProvider: @MainActor () -> [DisplaySpaces]
    private var lastKnown: [String: Snapshot] = [:]

    init(snapshotProvider: @escaping @MainActor () -> [DisplaySpaces] = SpaceTracker.querySystemSpaces) {
        self.snapshotProvider = snapshotProvider
    }

    /// Capture initial Space positions (call on launch and after hidden/paused transitions).
    func prime() {
        for entry in snapshotProvider() {
            if let index = entry.orderedSpaceIDs.firstIndex(of: entry.currentSpaceID) {
                lastKnown[entry.displayID] = Snapshot(spaceID: entry.currentSpaceID, index: index)
            }
        }
    }

    /// Update Space state after a transition and return the screen edge Coco should enter
    /// from: `.left` when moving right (old desktop slid away to the left), `.right` when
    /// moving left (old desktop slid away to the right), or `nil` if direction is unknown.
    func entryEdge(for screen: NSScreen) -> Perches.Edge? {
        entryEdge(forDisplayUUID: Self.displayUUID(for: screen))
    }

    /// Pure testable core: updates per-display snapshots and infers entry edge for `uuid`.
    func entryEdge(forDisplayUUID uuid: String?) -> Perches.Edge? {
        let displays = snapshotProvider()
        guard !displays.isEmpty else { return nil }

        let matched: DisplaySpaces? =
            (uuid.flatMap { id in displays.first(where: { $0.displayID == id }) })
            ?? displays.first(where: { $0.displayID == "Main" })
            ?? (displays.count == 1 ? displays[0] : nil)

        var result: Perches.Edge?
        for entry in displays {
            guard let newIndex = entry.orderedSpaceIDs.firstIndex(of: entry.currentSpaceID) else {
                continue
            }
            if entry.displayID == matched?.displayID, let prev = lastKnown[entry.displayID] {
                if prev.spaceID != entry.currentSpaceID {
                    // Prefer the previous Space's live index (handles Mission Control
                    // reordering), falling back to its stored index if that Space was
                    // closed (e.g. exiting a temporary full-screen Space).
                    let prevIndex = entry.orderedSpaceIDs.firstIndex(of: prev.spaceID) ?? prev.index
                    if newIndex > prevIndex {
                        result = .left
                    } else if newIndex < prevIndex {
                        result = .right
                    }
                }
            }
            lastKnown[entry.displayID] = Snapshot(spaceID: entry.currentSpaceID, index: newIndex)
        }
        return result
    }

    static func displayUUID(for screen: NSScreen) -> String? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let displayID = CGDirectDisplayID(num.uint32Value)
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias CopySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let symbols: (mainConn: MainConnFn, copySpaces: CopySpacesFn)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let connSym = dlsym(handle, "CGSMainConnectionID"),
              let spacesSym = dlsym(handle, "CGSCopyManagedDisplaySpaces") else {
            return nil
        }
        return (unsafeBitCast(connSym, to: MainConnFn.self),
                unsafeBitCast(spacesSym, to: CopySpacesFn.self))
    }()

    static func querySystemSpaces() -> [DisplaySpaces] {
        guard let syms = symbols else { return [] }
        let cid = syms.mainConn()
        guard let raw = syms.copySpaces(cid)?.takeRetainedValue() as? [[String: Any]] else {
            return []
        }
        return raw.compactMap { dict in
            guard let displayID = dict["Display Identifier"] as? String,
                  let currentDict = dict["Current Space"] as? [String: Any],
                  let currentID = currentDict["ManagedSpaceID"] as? Int,
                  let spacesArray = dict["Spaces"] as? [[String: Any]] else {
                return nil
            }
            let ordered = spacesArray.compactMap { $0["ManagedSpaceID"] as? Int }
            guard !ordered.isEmpty else { return nil }
            return DisplaySpaces(displayID: displayID,
                                 currentSpaceID: currentID,
                                 orderedSpaceIDs: ordered)
        }
    }
}

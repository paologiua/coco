import AppKit

/// Where the Dock's bar really is, read without any permission.
///
/// The Dock's own window cannot answer that: it covers the whole display whatever the bar
/// measures. What its presence in the window list does say is whether the Dock is showing:
/// it goes away in full-screen Spaces and while an auto-hiding Dock is tucked away. The bar
/// itself comes from `CoreDockGetRect`, private and resolved at runtime; without it the
/// strip macOS keeps clear of windows stands in, which spans the whole display.
@MainActor
enum DockGeometry {
    enum Reading: Equatable {
        /// Mission Control and friends: the Dock is busy drawing something else.
        case unchanged
        case hidden
        /// The bar, down to the screen's bottom edge, in AppKit coordinates.
        case shown(CGRect)
    }

    /// The Dock is one of a kind, so its perch keeps one identity.
    static let perchID = UInt32.max
    /// The bar is drawn this far inside the rectangle the Dock reports.
    private static let topInset = 1.0
    /// Rounded ends: her feet stay on the flat part. Less on a very short Dock.
    private static let cornerInset = 40.0

    private typealias GetRectFn = @convention(c) (UnsafeMutablePointer<CGRect>) -> Void

    private static let getRect: GetRectFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
                                  RTLD_LAZY),
              let symbol = dlsym(handle, "CoreDockGetRect") else { return nil }
        return unsafeBitCast(symbol, to: GetRectFn.self)
    }()

    private typealias GetTileSizeFn = @convention(c) () -> Float

    private static let getTileSize: GetTileSizeFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
                                  RTLD_LAZY),
              let symbol = dlsym(handle, "CoreDockGetTileSize") else { return nil }
        return unsafeBitCast(symbol, to: GetTileSizeFn.self)
    }()

    /// An auto-hiding Dock reports a height of zero even while it is showing, so its height is
    /// worked out from the last one seen and the size of the icons then and now. This is the
    /// one measured on a real Dock.
    private static var lastSeen = (height: 90.0, tile: 64.0)

    /// Icon size in points. The Dock gives it as a fraction of its 16...128 pt range.
    static func tileSize(fraction: Double) -> Double? {
        (0...1).contains(fraction) ? 16 + fraction * 112 : nil
    }

    static func barHeight(lastSeen: (height: Double, tile: Double), tile: Double?) -> Double {
        guard let tile else { return lastSeen.height }
        return (lastSeen.height * tile / lastSeen.tile).rounded()
    }

    static var processID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }

    /// By its process: the owner's name is in the system's language.
    static func isDock(_ window: [String: Any], processID: pid_t?) -> Bool {
        guard let processID else { return window[kCGWindowOwnerName as String] as? String == "Dock" }
        return window[kCGWindowOwnerPID as String] as? Int == Int(processID)
    }

    static func read() -> Reading {
        let screens = NSScreen.screens
        guard let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]]
        else { return .unchanged }

        var quartz = CGRect.zero
        getRect?(&quartz)
        let tile = getTileSize.flatMap { tileSize(fraction: Double($0())) }
        let reading = interpret(
            windows: windows,
            dockID: processID,
            reported: getRect == nil ? nil : quartz,
            primaryHeight: primary.frame.height,
            screens: screens.map { (frame: $0.frame, visible: $0.visibleFrame) },
            lastHeight: barHeight(lastSeen: lastSeen, tile: tile))
        // Only a height the Dock itself reported is worth learning from.
        if case .shown(let bar) = reading, getRect != nil, quartz.height >= 1, let tile {
            lastSeen = (bar.height + topInset, tile)
        }
        return reading
    }

    /// The decision on its own, so it can be tested without a Dock.
    static func interpret(windows: [[String: Any]], dockID: pid_t?, reported: CGRect?, primaryHeight: Double,
                          screens: [(frame: CGRect, visible: CGRect)],
                          lastHeight: Double) -> Reading {
        var hosts: [CGRect] = []
        for info in windows where isDock(info, processID: dockID) {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer >= 20,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }
            let window = toAppKit(rect, primaryHeight: primaryHeight)
            if layer == 20 {
                hosts.append(window)
            } else if screens.contains(where: {
                abs(window.width - $0.frame.width) <= 4 && abs(window.height - $0.frame.height) <= 4
            }) {
                return .unchanged
            }
        }
        guard !hosts.isEmpty else { return .hidden }

        guard let reported else {
            guard let screen = screens.first(where: { $0.visible.minY > $0.frame.minY + 4 })
            else { return .hidden }
            return .shown(CGRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width,
                                 height: screen.visible.minY - screen.frame.minY))
        }
        var bar = toAppKit(reported, primaryHeight: primaryHeight)
        if bar.height < 1 { bar.size.height = lastHeight }
        // A Dock on the side takes its strip out of `visibleFrame`, and is no ledge.
        guard bar.width > bar.height,
              hosts.contains(where: { $0.contains(CGPoint(x: bar.midX, y: bar.midY)) }),
              let screen = screens.first(where: { $0.frame.contains(CGPoint(x: bar.midX, y: bar.midY)) }),
              bar.minY - screen.frame.minY < 30
        else { return .hidden }
        return .shown(CGRect(x: bar.minX, y: screen.frame.minY, width: bar.width,
                             height: bar.maxY - topInset - screen.frame.minY))
    }

    static func perch(for bar: CGRect) -> Perch {
        let inset = min(cornerInset, bar.width / 4)
        let lo = Double(bar.minX) + inset, hi = Double(bar.maxX) - inset
        return Perch(id: perchID, frame: bar,
                     exposedTopSpans: [lo...hi],
                     isApplicationWindow: false)
    }

    private static func toAppKit(_ rect: CGRect, primaryHeight: Double) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

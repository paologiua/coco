import AppKit

/// A desktop surface Coco can perch on: a normal application window's top border, or the Dock's.
struct Perch: Equatable, Sendable {
    let id: UInt32
    let ownerPID: pid_t
    /// Window rectangle in AppKit global coordinates (points, origin bottom-left of primary screen).
    let frame: CGRect
    /// Unoccluded horizontal intervals along `frame.maxY` where Coco's feet can safely stand,
    /// already clear of the macOS traffic-light buttons, corners, screen bounds, and any
    /// front-to-back occluding windows above this one.
    let exposedTopSpans: [ClosedRange<Double>]
    /// Full unoccluded horizontal intervals along `frame.maxY` (clipped to the display and
    /// minus higher z-order occluding windows, without the landing-only traffic-light/corner
    /// insets). Used to verify continuous walking paths and corner reach when nibbling corners.
    let unoccludedTopSpans: [ClosedRange<Double>]
    /// True for normal regular-application windows (`layer == 0`); false for the Dock, which
    /// she stands on like a window but must never be in front of.
    let isApplicationWindow: Bool

    init(id: UInt32,
         frame: CGRect,
         ownerPID: pid_t = 0,
         exposedTopSpans: [ClosedRange<Double>]? = nil,
         unoccludedTopSpans: [ClosedRange<Double>]? = nil,
         isApplicationWindow: Bool = true) {
        self.id = id
        self.ownerPID = ownerPID
        self.frame = frame
        let full = [Double(frame.minX)...Double(frame.maxX)]
        self.exposedTopSpans = exposedTopSpans ?? full
        self.unoccludedTopSpans = unoccludedTopSpans ?? full
        self.isApplicationWindow = isApplicationWindow
    }

    /// True when `footX` rests on a supported top-edge interval (with standard 12 pt stance slack).
    func supportsFoot(_ footX: Double, allowFullTopEdge: Bool = false) -> Bool {
        let spans = allowFullTopEdge ? unoccludedTopSpans : exposedTopSpans
        return spans.contains { span in
            footX >= span.lowerBound - 12 && footX <= span.upperBound + 12
        }
    }

    /// True when one continuous unoccluded top-edge interval connects `x1` and `x2`.
    func isTopPathUnoccluded(from x1: Double, to x2: Double, tolerance: Double = 6.0) -> Bool {
        let lo = min(x1, x2)
        let hi = max(x1, x2)
        return unoccludedTopSpans.contains { span in
            lo >= span.lowerBound - tolerance && hi <= span.upperBound + tolerance
        }
    }
}

/// Window geometry discovery on macOS 26+.
///
/// Deliberately uses `CGWindowListCopyWindowInfo` (non-deprecated on macOS 26+) rather than
/// `SCShareableContent` or `AXUIElement`:
/// - Requires ZERO TCC permissions (no Screen Recording, no Accessibility).
/// - Works both inside and outside App Sandbox.
/// - Returns windows in front-to-back z-order, enabling exact top-edge occlusion calculation.
/// - Window titles (`kCGWindowName`) are redacted without Screen Recording and never read.
enum Perches {
    /// Minimum size for an application window to be considered a natural perching ledge.
    static let minAppWindowWidth = 220.0
    static let minAppWindowHeight = 120.0
    /// Minimum unoccluded horizontal span wide enough for Coco's perched stance.
    static let minExposedSpanWidth = 70.0
    /// Keep Coco off the top-left traffic lights (~76 pt) and tight window corners.
    static let leftSafeInset = 92.0
    static let rightSafeInset = 36.0
    /// Minimum vertical headroom above a window's top edge so Coco is not clipped off-screen
    /// or overlapping the menu bar.
    static let requiredHeadroom = 84.0

    /// Known non-user system window owners that occasionally surface `layer == 0` helper windows.
    private static let excludedOwners: Set<String> = [
        "Window Server",
        "SystemUIServer",
        "Control Center",
        "Notification Center",
        "Spotlight",
        "Dock",
        "Wallpaper",
        "WindowManager",
        "loginwindow",
        "ScreenSaverEngine",
        "UniversalControl",
        "OSDUIHelper",
        "CoreServicesUIAgent",
        "TextInputMenuAgent",
        "AutoFill",
    ]

    /// Snapshot of the application windows (the Dock is `DockGeometry`'s) in front-to-back z-order across all displays.
    @MainActor
    static func visible() -> [Perch] {
        let screens = NSScreen.screens
        guard let primaryHeight = (screens.first(where: { $0.frame.origin == .zero }) ?? screens.first)?.frame.height,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]]
        else { return [] }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let screenGeometries = screens.map { (frame: $0.frame, visible: $0.visibleFrame) }

        // Detect Mission Control / Exposé: Dock displays a full-screen overlay ABOVE the
        // persistent Dock container (`layer == 20` is always present full-screen on macOS 26+).
        let dockID = DockGeometry.processID
        for info in windows {
            if DockGeometry.isDock(info, processID: dockID),
               let layer = info[kCGWindowLayer as String] as? Int,
               layer > 20,
               let bounds = info[kCGWindowBounds as String] as? [String: Any],
               let qRect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
               screenGeometries.contains(where: {
                   abs(qRect.width - $0.frame.width) <= 4 && abs(qRect.height - $0.frame.height) <= 4
               }) {
                return []
            }
        }

        // Cache per-PID eligibility checks so NSRunningApplication is queried once per process.
        var regularAppCache: [pid_t: Bool] = [:]
        func isRegularVisibleApp(pid: pid_t) -> Bool {
            if let cached = regularAppCache[pid] { return cached }
            let eligible: Bool
            if let app = NSRunningApplication(processIdentifier: pid) {
                eligible = app.activationPolicy == .regular && !app.isHidden && !app.isTerminated
            } else {
                eligible = false
            }
            regularAppCache[pid] = eligible
            return eligible
        }

        var occluders: [CGRect] = []
        var result: [Perch] = []

        for info in windows {
            guard let rawPID = info[kCGWindowOwnerPID as String] as? Int,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let id = info[kCGWindowNumber as String] as? UInt32,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let qRect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }

            let pid = pid_t(rawPID)
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true
            guard isOnscreen, alpha > 0.05 else { continue }

            // Exact Quartz (top-left of primary, y-down) -> AppKit (bottom-left of primary, y-up).
            // Works for arbitrary multi-monitor arrangements including negative X/Y coordinates.
            let appKitRect = CGRect(x: qRect.minX,
                                    y: primaryHeight - qRect.maxY,
                                    width: qRect.width,
                                    height: qRect.height)

            // Coco's own windows are never perches and never occlude other windows for her.
            if pid == ownPID { continue }

            let owner = info[kCGWindowOwnerName as String] as? String ?? ""

            // Record opaque front-to-back occluders (real app windows and floating panels/sheets,
            // never full-screen system containers like Dock or Window Server).
            defer {
                let isSystemContainer = excludedOwners.contains(owner)
                if !isSystemContainer, layer >= 0, layer <= 20, alpha >= 0.5,
                   appKitRect.width >= 20, appKitRect.height >= 20,
                   isRegularVisibleApp(pid: pid) {
                    occluders.append(appKitRect)
                }
            }

            // Awake window perches: normal layer, opaque, regular non-hidden app, reasonable size.
            guard layer == 0,
                  alpha >= 0.9,
                  !excludedOwners.contains(owner),
                  appKitRect.width >= minAppWindowWidth,
                  appKitRect.height >= minAppWindowHeight,
                  isRegularVisibleApp(pid: pid)
            else { continue }

            // Find the display whose bounds contain the window's top edge midpoint.
            let topMid = CGPoint(x: appKitRect.midX, y: appKitRect.maxY - 1)
            guard let display = screenGeometries.first(where: { $0.frame.contains(topMid) })
                    ?? screenGeometries.first(where: { $0.frame.intersects(appKitRect) })
            else { continue }

            // Exclude full-screen windows and windows with no headroom below the menu bar/top edge.
            let coversScreen = abs(appKitRect.width - display.frame.width) <= 4
                && abs(appKitRect.height - display.frame.height) <= 4
            guard !coversScreen,
                  appKitRect.maxY >= display.visible.minY + 40,
                  appKitRect.maxY + requiredHeadroom <= display.visible.maxY
            else { continue }

            // Safe landing span on the top border (clear of traffic lights, corners, and display edges).
            let rawMinX = max(appKitRect.minX + leftSafeInset, display.visible.minX + 24)
            let rawMaxX = min(appKitRect.maxX - rightSafeInset, display.visible.maxX - 24)
            guard rawMaxX - rawMinX >= minExposedSpanWidth else { continue }

            let exposed = subtractOccluders(from: rawMinX...rawMaxX,
                                            edgeY: appKitRect.maxY,
                                            occluders: occluders)
            guard !exposed.isEmpty else { continue }

            let fullMinX = max(Double(appKitRect.minX), Double(display.visible.minX))
            let fullMaxX = min(Double(appKitRect.maxX), Double(display.visible.maxX))
            let unoccluded = fullMaxX > fullMinX
                ? subtractOccluders(from: fullMinX...fullMaxX,
                                    edgeY: appKitRect.maxY,
                                    occluders: occluders,
                                    minSpanWidth: 20.0)
                : []

            result.append(Perch(id: id,
                                frame: appKitRect,
                                ownerPID: pid,
                                exposedTopSpans: exposed,
                                unoccludedTopSpans: unoccluded,
                                isApplicationWindow: true))
        }

        return result
    }

    /// Subtract X-intervals of higher z-order windows that overlap the vertical clearance band
    /// around `edgeY`, returning only exposed spans wide enough for Coco to perch safely.
    static func subtractOccluders(from initial: ClosedRange<Double>,
                                  edgeY: Double,
                                  occluders: [CGRect],
                                  minSpanWidth: Double = minExposedSpanWidth) -> [ClosedRange<Double>] {
        var spans: [ClosedRange<Double>] = [initial]
        // Vertical band from just below the rim up into Coco's body clearance above the rim.
        let bandMinY = edgeY - 8
        let bandMaxY = edgeY + 52

        for occ in occluders {
            guard occ.maxY > bandMinY, occ.minY < bandMaxY else { continue }
            // Small horizontal padding so Coco does not clip into an adjacent overlapping window.
            let cutLo = occ.minX - 18
            let cutHi = occ.maxX + 18
            var next: [ClosedRange<Double>] = []
            for span in spans {
                if cutHi <= span.lowerBound || cutLo >= span.upperBound {
                    next.append(span)
                } else {
                    if cutLo > span.lowerBound {
                        next.append(span.lowerBound...cutLo)
                    }
                    if cutHi < span.upperBound {
                        next.append(cutHi...span.upperBound)
                    }
                }
            }
            spans = next
            if spans.isEmpty { break }
        }

        return spans.filter { ($0.upperBound - $0.lowerBound) >= minSpanWidth }
    }

    /// Horizontal window edge/corner side (left or right).
    enum Edge: CaseIterable {
        case left
        case right
    }

    /// How far a window's side may shift before it counts as moved.
    static let edgeTolerance = 4.0

    /// Validate whether a perch at `(perchID, footX, expectedTopY)` is still present, unmoved
    /// (both vertically and horizontally), and unoccluded at `footX`.
    ///
    /// If `expectedMinX` and `expectedMaxX` are supplied, translating the entire window
    /// horizontally (both edges shifted by > 4 pt) invalidates the perch so Coco slips off
    /// immediately rather than sliding along a moving titlebar, whereas resizing a single
    /// distant edge leaves her peacefully perched (unless `pinnedEdge` pins that edge).
    ///
    /// The Dock is exempt from both: it is centred, so every application opened or closed
    /// moves both its ends, and she only minds losing what is under her feet.
    static func validate(perchID: UInt32,
                         footX: Double,
                         expectedTopY: Double,
                         expectedMinX: Double? = nil,
                         expectedMaxX: Double? = nil,
                         pinnedEdge: Edge? = nil,
                         allowFullTopEdge: Bool = false,
                         in perches: [Perch]) -> Perch? {
        guard let current = perches.first(where: { $0.id == perchID }),
              abs(current.frame.maxY - expectedTopY) <= 2.5
        else { return nil }
        if current.isApplicationWindow, let minX = expectedMinX, let maxX = expectedMaxX {
            let leftMoved = abs(Double(current.frame.minX) - minX) > edgeTolerance
            let rightMoved = abs(Double(current.frame.maxX) - maxX) > edgeTolerance
            if leftMoved && rightMoved { return nil }
            if pinnedEdge == .left && leftMoved { return nil }
            if pinnedEdge == .right && rightMoved { return nil }
        }
        return current.supportsFoot(footX, allowFullTopEdge: allowFullTopEdge) ? current : nil
    }
}

/// Event-driven + adaptive window geometry observer.
///
/// Combines `NSWorkspace` and `NSScreen` notifications for instant invalidation on Space switches,
/// app activation/hide/termination, and display changes with a lightweight adaptive refresh that
/// polls only while Coco is actively approaching or perched on a window (catching live drags and
/// resizes without requiring Accessibility permissions).
@MainActor
final class WindowObserver {
    enum Mode: Equatable {
        /// Hidden, dragged, or in an active interaction — zero polling.
        case paused
        /// Awake on the floor — refreshed on workspace events or at a slow cadence.
        case idle
        /// Approaching, perched, or sleeping on a window — fast enough (~4 Hz) to react
        /// naturally within ~250 ms if the user moves, resizes, closes, or covers the window.
        case activePerch
    }

    private static let idleRefreshInterval = 3.5
    private static let activePerchRefreshInterval = 0.15
    /// The Dock can grow over her wherever she stands, so it is watched even while idle.
    private static let dockRefreshInterval = 0.25

    private var windows: [Perch] = []
    private var dock: Perch?
    private var cached: [Perch] { windows + (dock.map { [$0] } ?? []) }
    private var lastRefresh: Date = .distantPast
    private var lastDockRefresh: Date = .distantPast
    private var invalidated = true
    private nonisolated(unsafe) var workspaceTokens: [NSObjectProtocol] = []
    private nonisolated(unsafe) var defaultTokens: [NSObjectProtocol] = []

    /// Incremented whenever the active Space or screen arrangement changes, so the caller can
    /// react immediately if needed.
    private(set) var environmentGeneration = 0

    func start() {
        guard workspaceTokens.isEmpty, defaultTokens.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let wsNames: [NSNotification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ]
        for name in wsNames {
            let token = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.markDirty(environmentChanged: name == NSWorkspace.activeSpaceDidChangeNotification)
                }
            }
            workspaceTokens.append(token)
        }

        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.markDirty(environmentChanged: true)
            }
        }
        defaultTokens.append(screenToken)
    }

    func stop() {
        let ws = NSWorkspace.shared.notificationCenter
        workspaceTokens.forEach { ws.removeObserver($0) }
        workspaceTokens.removeAll()
        defaultTokens.forEach { NotificationCenter.default.removeObserver($0) }
        defaultTokens.removeAll()
    }

    deinit {
        let ws = NSWorkspace.shared.notificationCenter
        workspaceTokens.forEach { ws.removeObserver($0) }
        defaultTokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func markDirty(environmentChanged: Bool = false) {
        invalidated = true
        if environmentChanged { environmentGeneration += 1 }
    }

    func refreshIfNeeded(now: Date, mode: Mode) -> [Perch] {
        guard mode != .paused else { return cached }
        let interval = mode == .activePerch
            ? Self.activePerchRefreshInterval
            : Self.idleRefreshInterval
        if invalidated || now.timeIntervalSince(lastDockRefresh) >= min(interval, Self.dockRefreshInterval) {
            switch DockGeometry.read() {
            case .unchanged:      break
            case .hidden:         dock = nil
            case .shown(let bar): dock = DockGeometry.perch(for: bar)
            }
            lastDockRefresh = now
        }
        if invalidated || now.timeIntervalSince(lastRefresh) >= interval {
            windows = Perches.visible()
            lastRefresh = now
            invalidated = false
        }
        return cached
    }
}

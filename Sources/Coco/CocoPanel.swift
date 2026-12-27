import AppKit

/// The window Coco lives in: borderless, transparent, above everything, and
/// incapable of taking focus from whatever the human is actually doing.
final class CocoPanel: NSPanel {
    /// Points per canvas pixel.
    let scale: CGFloat

    init(scale: CGFloat) {
        self.scale = scale
        let width = (CGFloat(Canvas.width) * scale).rounded()
        let height = (CGFloat(Canvas.stageHeight) * scale).rounded()
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)

        // Order matters. Setting isFloatingPanel forces the level back to 3, which is
        // BELOW the Dock (level 20) — so it is set first and left false deliberately.
        // See .scratch/coco-v1/issues/03-floating-panel-behaviour.md.
        isFloatingPanel = false
        level = .statusBar

        collectionBehavior = Self.spaceBound
        colorSpace = .sRGB
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
    }

    /// True when the active Space (e.g. a full-screen app Space) refused single-Space
    /// attachment and we temporarily fell back to `.canJoinAllSpaces`.
    private(set) var usingAllSpacesFallback = false

    /// Shared private overlay Space used when the human selects "Stay fixed on screen".
    private var overlaySpace: SkyLightOverlaySpace { .shared }

    /// True while Coco is actively pinned in the SkyLight overlay Space.
    var isPinnedInOverlaySpace: Bool { overlaySpace.isActive }

    /// Bind Coco to the active Space rather than joining all Spaces at once.
    ///
    /// Without `.canJoinAllSpaces`, she rides out cleanly with the departing desktop
    /// during a Space swipe instead of WindowServer sliding her away and abruptly popping
    /// her back onto the new one. `AppDelegate` then brings her onto the new Space
    /// deliberately (flying in from the edge, or fading in quietly when asleep/focusing).
    static let spaceBound: NSWindow.CollectionBehavior =
        [.moveToActiveSpace, .stationary, .fullScreenAuxiliary, .ignoresCycle]

    /// Collection behaviour used while `SkyLightOverlaySpace` manages Space membership.
    static let pinnedOverlay: NSWindow.CollectionBehavior =
        [.stationary, .fullScreenAuxiliary, .ignoresCycle]

    /// Fallback behaviour if a Space (such as a full-screen app) refuses single-Space
    /// attachment without `.canJoinAllSpaces`, or if SkyLight overlay attachment fails.
    static let everywhere: NSWindow.CollectionBehavior =
        [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

    /// Attach Coco to whichever Space is currently active, optionally fading her in.
    func showOnActiveSpace(fadeInDuration: TimeInterval? = nil) {
        if overlaySpace.isActive {
            overlaySpace.detach(self)
            orderOut(nil)
        }
        setAlpha(fadeInDuration != nil ? 0 : 1)
        collectionBehavior = Self.spaceBound
        orderFrontRegardless()
        if isOnActiveSpace {
            usingAllSpacesFallback = false
        } else {
            collectionBehavior = Self.everywhere
            orderFrontRegardless()
            usingAllSpacesFallback = true
        }
        if let duration = fadeInDuration {
            fadeIn(duration: duration)
        }
    }

    /// Pin Coco in a fixed overlay Space above desktop swipe transitions so she stays
    /// still on screen while desktops slide underneath. Falls back cleanly to `.everywhere`
    /// if the private SkyLight symbols are unavailable.
    func showPinnedOverlay() {
        setAlpha(1)
        collectionBehavior = Self.pinnedOverlay
        orderFrontRegardless()
        if overlaySpace.attach(self) {
            usingAllSpacesFallback = false
        } else {
            collectionBehavior = Self.everywhere
            orderFrontRegardless()
            usingAllSpacesFallback = true
        }
    }

    /// Detach from any SkyLight overlay Space (call on hide, mode switch, and app quit).
    func detachFromOverlay() {
        overlaySpace.detach(self)
    }

    private func setAlpha(_ value: CGFloat) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            animator().alphaValue = value
        }
    }

    private func fadeIn(duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    // Never clamp off-screen origins back onto the display: Coco intentionally starts
    // just past the monitor bezel when flying into a newly activated Space.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    // A panel that can never become key cannot hold a text insertion point. That is the
    // point: clicking Coco must not steal the caret from the app in front. It also means
    // settings must live in a separate ordinary window.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

import AppKit


/// Follows one press of the mouse button, from the button going down to it coming up, and
/// works out whether it is a file on its way to Coco.
struct FileDragSensor: Equatable {
    enum Phase: Equatable {
        /// No button down.
        case idle
        /// Pressed, but not moved: a click.
        case pressed(at: CGPoint)
        /// Something is being dragged. It may be a window or a selection.
        case moving
        case file
        /// Not a file, or not one for her. Nothing more to do until the button comes up.
        case dismissed
    }

    private(set) var phase = Phase.idle
    private static let threshold = 4.0

    /// `mine` is a press Coco is already answering: she is being carried, or handing over.
    mutating func update(buttonDown: Bool, mouse: CGPoint, mine: Bool) {
        guard buttonDown else { phase = .idle; return }
        if mine { phase = .dismissed; return }
        switch phase {
        case .idle:
            phase = .pressed(at: mouse)
        case .pressed(let start) where hypot(mouse.x - start.x, mouse.y - start.y) > Self.threshold:
            phase = .moving
        default:
            break
        }
    }

    /// A drag has come over the catcher, which says what it carries.
    mutating func sawDrag(ofFiles: Bool) {
        if phase != .dismissed { phase = ofFiles ? .file : .dismissed }
    }
}

/// Takes the files dropped on Coco, in place of her own window.
///
/// Hers cannot. While she is pinned over every Space she lives in a private overlay Space, and
/// macOS never offers a drag to a window in there. So an ordinary invisible window lies over
/// her whenever a file is coming.
///
/// It is also how a file is noticed at all: the drag pasteboard's change count does not move
/// from one drag to the next. While something is being dragged near her, a small patch of this
/// window follows the pointer; if it is a drag, macOS says so and says what it carries. The
/// rest of the time the window ignores the mouse, and a click never meets it.
@MainActor
final class FileCatcher {
    private(set) var sensor = FileDragSensor()
    private let panel: NSPanel
    private let view = CatcherView()
    private static let patch = 40.0
    /// The box a file can be dropped in, as of the last update.
    private var bird = CGRect.zero

    /// Whether she would take files now.
    var canTake: (() -> Bool)?
    var onFiles: (([URL]) -> Void)?
    /// The packet was dragged out of her beak and dropped back on her.
    var onReturn: (() -> Void)?
    /// Her own packet is being dragged. She always takes it back: without this window over her
    /// the drop would go to whatever lies underneath, and Finder would move the file there.
    private(set) var isReturning = false

    var isFileComing: Bool { sensor.phase == .file }
    /// Something is being dragged, so Coco's own window must let the pointer through to this one.
    var isWatching: Bool { sensor.phase == .file || sensor.phase == .moving }

    init() {
        panel = CatcherPanel(contentRect: NSRect(x: 0, y: 0, width: Self.patch, height: Self.patch),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = CocoPanel.everywhere
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.contentView = view
        view.registerForDraggedTypes([.fileURL])
        view.offer = { [weak self] info in self?.offer(info) ?? [] }
        view.drop = { [weak self] info in self?.drop(info) ?? false }
        // The next tick would be soon enough for her, but not for a quick click in the same place.
        _ = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.buttonCameUp() }
        }
    }

    /// The patch goes at once. A file being dropped on her still needs the window.
    func buttonCameUp() {
        guard !isFileComing, !isReturning else { return }
        panel.ignoresMouseEvents = true
    }

    /// `bird` is the box a file can be dropped in; `reach` how far from it a drag is looked at.
    func update(buttonDown: Bool, mouse: CGPoint, bird: CGRect, reach: Double, mine: Bool,
                returning: Bool = false) {
        if !panel.isVisible { panel.orderFrontRegardless() }
        sensor.update(buttonDown: buttonDown, mouse: mouse, mine: mine)
        isReturning = returning
        self.bird = bird
        if returning { place(bird); return }
        switch sensor.phase {
        case .file:
            place(bird)
        case .moving where bird.insetBy(dx: -reach, dy: -reach).contains(mouse) && canTake?() == true:
            place(CGRect(x: mouse.x - Self.patch / 2, y: mouse.y - Self.patch / 2,
                         width: Self.patch, height: Self.patch))
        default:
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
        }
    }

    func hide() {
        sensor = FileDragSensor()
        isReturning = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
    }

    private func place(_ frame: CGRect) {
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if panel.ignoresMouseEvents { panel.ignoresMouseEvents = false }
    }

    private func offer(_ info: NSDraggingInfo) -> NSDragOperation {
        if isReturning { return Self.operation(allowedBy: info.draggingSourceOperationMask) }
        return answer(ofFiles: info.draggingPasteboard.canReadObject(
                          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]),
                      at: panel.convertPoint(toScreen: info.draggingLocation),
                      allowed: info.draggingSourceOperationMask)
    }

    /// Only what is over her is for her. Until the window has moved there it is still the patch
    /// under the pointer, over whatever the file is really meant for.
    func answer(ofFiles: Bool, at pointer: CGPoint, allowed: NSDragOperation) -> NSDragOperation {
        let wasFile = isFileComing
        sensor.sawDrag(ofFiles: ofFiles)
        if isFileComing, !wasFile {
            // Not from inside the drag's own call, and not as late as the next tick.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isFileComing else { return }
                self.place(self.bird)
            }
        }
        guard isFileComing, bird.contains(pointer), canTake?() == true else { return [] }
        return Self.operation(allowedBy: allowed)
    }

    /// Copy first, for the plus it puts on the pointer: that is how the human knows she will
    /// take the file. Nothing is copied. Never a move, which some applications answer by
    /// deleting their own copy.
    static func operation(allowedBy mask: NSDragOperation) -> NSDragOperation {
        [.copy, .generic, .link].first { mask.contains($0) } ?? []
    }

    private func drop(_ info: NSDraggingInfo) -> Bool {
        if isReturning { onReturn?(); return true }
        guard offer(info) != [],
              let files = info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !files.isEmpty
        else { return false }
        onFiles?(files)
        return true
    }
}

private final class CatcherPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class CatcherView: NSView {
    var offer: ((NSDraggingInfo) -> NSDragOperation)?
    var drop: ((NSDraggingInfo) -> Bool)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { offer?(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { offer?(sender) ?? [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { drop?(sender) ?? false }
}

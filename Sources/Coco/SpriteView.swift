import AppKit

/// Draws the stage: Coco on its floor, and the particles rising through the rows above
/// her. There is no second layer for the party hat — it is baked into her frames. The packet
/// she carries is one, because it can be taken from her.
final class SpriteView: NSView {
    var sprite: Sprite? { didSet { needsDisplay = true } }
    /// Coco is drawn facing right and mirrored to face left, so no frame is drawn twice.
    var facingRight = true {
        didSet { if facingRight != oldValue { needsDisplay = true } }
    }
    /// The packet in her beak, in canvas pixels facing right, or `nil` if she has none.
    var packetRect: CGRect? {
        didSet { if packetRect != oldValue { needsDisplay = true } }
    }
    /// Rising marks, in stage pixels. Never mirrored: a flipped heart is still a heart,
    /// but a flipped Z is a mistake.
    var particles: [ParticleField.Particle] = []
    /// Points per stage pixel.
    var scale: CGFloat = 3

    /// The mouse went down on Coco's drawn pixels.
    var onPress: (() -> Void)?
    /// The mouse moved while held down, reported as an absolute screen location.
    /// Absolute, not a delta: a dropped event must not become permanent drift.
    var onDragTo: ((NSPoint) -> Void)?
    /// The gesture ended. `wasClick` is true if it was short and the pointer never really moved.
    var onRelease: ((_ wasClick: Bool) -> Void)?

    /// The files to hand over when the packet is dragged out of her beak.
    var filesToHandOver: (() -> [Packet.Found])?
    /// The packet was clicked rather than dragged.
    var onPacketClick: (() -> Void)?
    /// The packet was double-clicked or right-clicked: she is to forget about it.
    var onPacketDismissed: (() -> Void)?
    /// A click that waits to see whether it is the first half of a double one.
    private var pendingClick: DispatchWorkItem?
    /// The packet left her beak and was let go. `taken` is what that drag carried, or nothing
    /// if nobody accepted it.
    var onHandedOver: ((_ taken: [Packet.Item]) -> Void)?
    /// What each drag carries. More than one while an answer is late.
    private var carried: [(session: NSDraggingSession, items: [Packet.Item])] = []
    var isHandingOver: Bool { handingOver != nil }
    private var handingOver: NSDraggingSession?
    /// Dropped back on her: whatever the drag says of itself, nobody has taken it.
    var cameBack = false
    private var secondsWithoutAnswer = 0.0
    /// How long after letting go an answer may take before she stops waiting for it.
    private static let answerTimeout = 2.0

    private var pressedPacket = false
    private var pressedAt: NSPoint?
    private var hasMoved = false
    /// Turns a press that lasts into a drag, though the pointer is still.
    private var pendingHold: DispatchWorkItem?
    /// Longer than an unhurried click, short enough that she answers the hand.
    static let holdDelay = 0.3
    /// Below this, a wobble during a click is not a drag.
    private static let dragThreshold: CGFloat = 3

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // .default blurs exactly as much as .high — nearest is never the default
        // anywhere in the stack and has to be asked for explicitly.
        NSGraphicsContext.current?.imageInterpolation = .none
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Sprites sit on the stage floor; the rows above them belong to particles.
        let spriteRect = NSRect(x: 0,
                                y: CGFloat(Canvas.particleHeadroom) * scale,
                                width: CGFloat(Canvas.width) * scale,
                                height: CGFloat(Canvas.height) * scale)

        ctx.saveGState()
        if !facingRight {
            ctx.translateBy(x: bounds.width, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        sprite?.image.draw(in: spriteRect,
                           from: .zero,
                           operation: .sourceOver,
                           fraction: 1.0,
                           respectFlipped: true,
                           hints: [.interpolation: NSImageInterpolation.none.rawValue])
        if let packetRect, !isHandingOver { drawPacket(in: packetRect, ctx: ctx) }
        ctx.restoreGState()

        drawParticles(in: ctx)
    }

    private func drawPacket(in rect: CGRect, ctx: CGContext) {
        ctx.setShouldAntialias(false)
        let cell = PacketArt.cell * scale
        for (row, line) in PacketArt.rows.enumerated() {
            for (column, character) in line.enumerated() {
                guard let colour = PacketArt.colours[character] else { continue }
                colour.setFill()
                ctx.fill(CGRect(x: rect.minX * scale + Double(column) * cell,
                                y: (rect.minY + Double(Canvas.particleHeadroom)) * scale + Double(row) * cell,
                                width: cell, height: cell))
            }
        }
    }

    /// Whether `point`, in the view's own coordinates, is on the packet. A little slack: it is
    /// small, and she may be moving.
    func isOnPacket(_ point: NSPoint) -> Bool {
        guard let packetRect, !isHandingOver else { return false }
        let x = point.x / scale
        let canvas = CGPoint(x: facingRight ? x : Double(Canvas.width) - x,
                             y: point.y / scale - Double(Canvas.particleHeadroom))
        return packetRect.insetBy(dx: -3, dy: -3).contains(canvas)
    }

    private func drawParticles(in ctx: CGContext) {
        for particle in particles {
            let rows = ParticleField.matrix(for: particle.kind)
            particle.tint.withAlphaComponent(particle.fade).setFill()
            // One cell of the matrix is `pip` points across, so the next one starts
            // `pip` points along. Stepping by anything else stacks them: the cells were
            // laid out a point apart while being drawn five points wide, so a Z came out
            // as a solid square and the sleeping marks stopped reading as letters.
            // A particle's position is the CENTRE of its mark, not the top-left corner
            // of its matrix. As a corner it was off by half a mark in both directions,
            // which at fifteen points across is most of the distance between sitting on
            // her head and floating beside it.
            let pip = CGFloat(ParticleField.pip)
            let originX = particle.position.x * scale - CGFloat(rows[0].count) * pip / 2
            let originY = particle.position.y * scale - CGFloat(rows.count) * pip / 2
            for (row, line) in rows.enumerated() {
                for (column, character) in line.enumerated() where character == "#" {
                    let rect = NSRect(x: originX + CGFloat(column) * pip,
                                      y: originY + CGFloat(row) * pip,
                                      width: pip, height: pip)
                    ctx.fill(rect)
                }
            }
        }
    }

    // MARK: - Gestures

    override func mouseDown(with event: NSEvent) {
        pendingHold?.cancel()
        pressedAt = NSEvent.mouseLocation
        hasMoved = false
        pressedPacket = isOnPacket(convert(event.locationInWindow, from: nil))
        // The packet is taken from her; anywhere else, she is picked up herself.
        if pressedPacket {
            pendingClick?.cancel()
            if event.modifierFlags.contains(.control) {
                pressedPacket = false
                pressedAt = nil
                onPacketDismissed?()
            }
            return
        }
        onPress?()
        let hold = DispatchWorkItem { [weak self] in
            guard let self, self.pressedAt != nil, !self.hasMoved else { return }
            self.hasMoved = true
            self.onDragTo?(NSEvent.mouseLocation)
        }
        pendingHold = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: hold)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isOnPacket(convert(event.locationInWindow, from: nil)) else {
            super.rightMouseDown(with: event)
            return
        }
        pendingClick?.cancel()
        onPacketDismissed?()
    }

    private func clickedPacket(times: Int) {
        pendingClick?.cancel()
        if times > 1 { onPacketDismissed?(); return }
        let click = DispatchWorkItem { [weak self] in self?.onPacketClick?() }
        pendingClick = click
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: click)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressedAt else { return }
        let now = NSEvent.mouseLocation
        if !hasMoved, hypot(now.x - start.x, now.y - start.y) > Self.dragThreshold {
            hasMoved = true
        }
        guard hasMoved else { return }
        if pressedPacket { handOver(with: event) } else { onDragTo?(now) }
    }

    override func mouseUp(with event: NSEvent) {
        pendingHold?.cancel()
        // A short press that never really moved is a pet, not a drag.
        if pressedPacket {
            if !hasMoved { clickedPacket(times: event.clickCount) }
        } else if pressedAt != nil {
            onRelease?(!hasMoved)
        }
        pressedPacket = false
        pressedAt = nil
        hasMoved = false
    }

    /// The button came up where nobody could tell her: on the lock screen, say. Returns whether
    /// she had been picked up.
    func abandonPress() -> Bool {
        pendingHold?.cancel()
        defer {
            pressedAt = nil
            hasMoved = false
        }
        return hasMoved
    }

    // MARK: - Files

    private func handOver(with event: NSEvent) {
        guard !isHandingOver else { return }
        // The drag session takes the mouse from here: there will be no `mouseUp`.
        pressedPacket = false
        pressedAt = nil
        hasMoved = false
        let files = filesToHandOver?() ?? []
        guard !files.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        let items = files.map(\.url).enumerated().map { index, file in
            let item = NSDraggingItem(pasteboardWriter: Self.pasteboardItem(for: file))
            let step = Double(min(index, 4)) * 4
            item.setDraggingFrame(NSRect(x: point.x - 24 + step, y: point.y - 24 + step, width: 48, height: 48),
                                  contents: NSWorkspace.shared.icon(forFile: file.path))
            return item
        }
        secondsWithoutAnswer = 0
        cameBack = false
        let session = beginDraggingSession(with: items, event: event, source: self)
        handingOver = session
        carry(files.map(\.item), in: session)
        needsDisplay = true
    }

    func carry(_ items: [Packet.Item], in session: NSDraggingSession) {
        carried.append((session, items))
    }

    /// The file, and the mark Finder puts on its own drags. With it, a file dropped back in the
    /// folder it came from stays as it is; without it Finder makes a duplicate there.
    static func pasteboardItem(for file: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        // By way of CFURL: bridged to URL, the reference turns back into a path.
        if let reference = CFURLCreateFileReferenceURL(nil, file as CFURL, nil)?.takeRetainedValue(),
           let text = CFURLGetString(reference) {
            item.setData(Data((text as String).utf8), forType: finderNode)
        }
        return item
    }
    static let finderNode = NSPasteboard.PasteboardType("com.apple.finder.node")

    /// The end of a drag is reported by whoever it was dropped on, and an application that is
    /// stuck never does. She must not stand waiting for it for good: the packet goes back in
    /// her beak, and leaves it if the answer comes after all.
    func waitForAnswer(dt: Double, buttonDown: Bool) {
        guard isHandingOver else { return }
        secondsWithoutAnswer = buttonDown ? 0 : secondsWithoutAnswer + dt
        guard secondsWithoutAnswer >= Self.answerTimeout else { return }
        handingOver = nil
        needsDisplay = true
    }
}

extension SpriteView: NSDraggingSource {
    /// The same as dragging the file from a Finder window: Finder moves it on the same disk and
    /// copies it to another, or with Option held. Whoever receives it does the moving, never
    /// Coco. No link: Finder would prefer it, and leave an alias where a file was expected.
    /// Within Coco it can only go back to her.
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .generic] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        if handingOver === session { handingOver = nil }
        needsDisplay = true
        let items = carried.first { $0.session === session }?.items ?? []
        carried.removeAll { $0.session === session }
        onHandedOver?(!operation.isEmpty && !cameBack ? items : [])
    }
}

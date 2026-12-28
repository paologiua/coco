import AppKit

/// The card Coco shows once, after an update that has something to tell.
///
/// The card is a picture, `Assets/Changelog/changelog.png`, drawn from the page beside it by
/// `scripts/render-changelog.swift`.
@MainActor
final class Changelog {
    /// Counts the cards, not the versions: raise it when the picture is replaced. A release
    /// that leaves it alone shows nothing, except to who skipped the release that had the card.
    nonisolated static let edition = 1

    /// Whether this Coco still has to show the card. One who has not hatched yet is new, not updated.
    nonisolated static func isNews(for state: SavedState) -> Bool {
        state.firstLaunchDone && (state.changelogSeen ?? 0) < edition
    }

    private static let screenMargin = 24.0
    private var panel: NSPanel?

    var isOnScreen: Bool { panel != nil }

    /// Stays until it is closed: who updates automatically may not be at the Mac.
    /// Returns false if the picture is missing.
    @discardableResult
    func show(on screen: NSRect, onClose: @escaping () -> Void) -> Bool {
        guard panel == nil else { return true }
        guard let url = Bundle.main.url(forResource: "changelog", withExtension: "png",
                                        subdirectory: "Changelog"),
              let image = NSImage(contentsOf: url) else { return false }

        let k = min(1, (screen.width - Self.screenMargin * 2) / ChangelogCard.size.width,
                    (screen.height - Self.screenMargin * 2) / ChangelogCard.size.height)
        let size = CGSize(width: (ChangelogCard.size.width * k).rounded(),
                          height: (ChangelogCard.size.height * k).rounded())
        let origin = CGPoint(x: (screen.midX - size.width / 2).rounded(),
                             y: (screen.midY - size.height / 2).rounded())
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        // Above the windows, below Coco, the menus and the alerts.
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = ChangelogCard(image: image, scale: k) { [weak self] in
            self?.hide()
            onClose()
        }
        panel.orderFrontRegardless()
        self.panel = panel
        return true
    }

    /// Takes the card away without counting it as read.
    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

/// The picture, with a real button over the close box drawn in it.
private final class ChangelogCard: NSView {
    /// In points; the picture has two pixels for each.
    static let size = CGSize(width: 980, height: 807)
    /// Measured from the top left, as printed by `scripts/render-changelog.swift`.
    private static let closeBox = NSRect(x: 21, y: 21, width: 34, height: 34)

    private let image: NSImage
    private let onClose: () -> Void

    init(image: NSImage, scale: CGFloat, onClose: @escaping () -> Void) {
        self.image = image
        self.onClose = onClose
        super.init(frame: NSRect(x: 0, y: 0, width: (Self.size.width * scale).rounded(),
                                 height: (Self.size.height * scale).rounded()))
        let box = Self.closeBox
        let button = CloseButton(frame: NSRect(x: box.minX * scale, y: box.minY * scale,
                                               width: box.width * scale, height: box.height * scale))
        button.isTransparent = true
        button.target = self
        button.action = #selector(close)
        button.setAccessibilityLabel("Chiudi")
        addSubview(button)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Self.text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true, hints: nil)
    }

    @objc private func close() { onClose() }

    /// What the picture says, for VoiceOver.
    private static let text = """
    Ho fatto la muta! Piuu! Ho rinnovato il mio piumaggio, pixel dopo pixel. Ci è voluto un po', \
    ma adesso guarda che stile! Sono sempre io, solo con un look tutto nuovo.
    Nel frattempo, ho imparato qualche nuovo trucchetto!
    Ti porto i file nel becco. Trascinameli addosso e li tengo io. Quando ti servono, riprendili \
    dal becco. Giuro: niente morsi.
    Ormai passeggio dove mi pare. Ho scoperto quanto sia comodo stare sul Dock e sulle finestre. \
    Ormai ogni angolino dello schermo è un buon posto per riposarmi!
    Ballo con la tua musica. Da quando ho scoperto la musica, non riesco più a stare ferma! \
    Appena parte una canzone, mi viene subito voglia di ballare.
    In videochiamata sto buona. Quando la videocamera è accesa mi metto in posa e cerco di non \
    svolazzare davanti a tutti. Sono una cocorita educata, io!
    Prendo le bacche al volo. Scegli Toss Berry dal menu e lanciami una bacca! Se finisce a terra \
    non preoccuparti, ci penso io a raccoglierla.
    Ti tengo compagnia se lavori. Avvia Focus dal menu e fai partire il timer! Me ne sto \
    tranquilla in un angolino, muovendomi ogni tanto senza distrarti.
    P.S. Ho ampliato il mio guardaroba! Dai un'occhiata sotto Hat nel menu e aiutami a scegliere \
    il mio prossimo look!
    """
}

/// Invisible over the close box in the picture, until the mouse is on it: then it is red.
private final class CloseButton: NSButton {
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    /// Coco never activates, so the first click would otherwise be swallowed.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // Always, because Coco is never the active application.
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        NSColor(srgbRed: 0.83, green: 0.16, blue: 0.15, alpha: 1).setFill()
        bounds.fill()
        // The X of the picture: seven steps of 3 points, in the middle of a box of 34.
        NSColor(srgbRed: 1, green: 0.97, blue: 0.86, alpha: 1).setFill()
        let point = bounds.width / 34
        for step in 0..<7 {
            let x = 6.5 + 3 * CGFloat(step)
            for y in [x, 24.5 - (x - 6.5)] {
                NSRect(x: x * point, y: y * point, width: 3 * point, height: 3 * point).fill()
            }
        }
    }
}

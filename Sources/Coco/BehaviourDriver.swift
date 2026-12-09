import AppKit

/// What Coco is doing right now. Exactly one at a time.
enum Behaviour {
    case resting
    case walking
    case flying
    /// Flying along a natural arc toward a desktop window's top edge and braking into a landing.
    case perchingApproach
    /// Sitting on a desktop window's top edge (idle, micro-movements, preening, or observing mouse).
    case perched
    /// Pushing off from a window edge back into flight.
    case perchTakeoff
    /// Slipping and tumbling after a perched window is moved, closed, or occluded, before catching air.
    case falling
    case sleeping
    case dragged
    /// A short pose that plays out and hands control back: petted, eating, playing, refusing.
    case reacting
}

/// Chooses what Coco does and where she goes, and hands the view a sprite and a
/// position each tick. Owns no windows — the caller applies what it is given.
@MainActor
final class BehaviourDriver {
    // Points per second.
    private static let walkSpeed = 34.0
    /// Startled and on foot. Fast enough to read as alarm, slow enough to follow.
    private static let runSpeed = 105.0
    private static let flySpeed = 150.0
    /// How close the cursor may come before she startles, and — the same distance,
    /// deliberately — how near the offered food may be before she stops chasing it and
    /// waits. A click outside it does not feed her, so holding further out than this
    /// would leave a band where she looks reachable and silently is not.
    static let personalSpace = 110.0
    /// A bird that crosses the text you are typing gets the app closed on day two, so
    /// she keeps to the outer thirds of the screen unless dropped elsewhere.
    private static let edgeBias = 0.72

    private let sim: Simulation
    private let animator: Animator
    let sprites: SpriteSet
    private let canvasSize: CGSize
    /// Points per stage pixel — needed to find her body's centre, which is not the
    /// window's centre: the window is taller than she is, to leave room for particles.
    private let scale: Double

    private(set) var behaviour: Behaviour = .resting
    /// Accumulated fractionally and rounded only at display: NSWindow snaps origins to
    /// whole points, so a slow walk stored as Int would never move at all.
    private(set) var position: CGPoint
    private(set) var facingRight = true

    /// True whenever Coco is spending wingbeat effort in the air.
    var isAirborne: Bool {
        behaviour == .flying || behaviour == .perchingApproach
            || behaviour == .perchTakeoff || behaviour == .falling
    }

    /// True while window geometry should be monitored closely (~4 Hz) so Coco reacts
    /// promptly if her window moves, resizes, closes, or gets covered.
    var needsLivePerchTracking: Bool {
        behaviour == .perchingApproach
            || behaviour == .perched
            || behaviour == .perchTakeoff
            || sleepingPerch != nil
            || sim.sleep != .awake
    }

    /// What she should do with `interactionTarget`. Food is somewhere to go and then
    /// wait beside; the hoop is a moving target she chases for as long as it is up.
    enum InteractionStyle { case waitBeside, chase }

    private var target: CGPoint?
    var interactionStyle: InteractionStyle = .waitBeside
    var interactionTarget: CGPoint? {
        didSet { if interactionTarget == nil { hasArrivedBeside = false } }
    }
    /// Set once she has stopped beside the food, and the reason she then stays put.
    private var hasArrivedBeside = false
    private var sleepLanding: CGPoint?
    private var sleepingPerch: Perch?
    var availablePerches: [Perch] = []
    private var startledUntil = Date.distantPast
    private var cursorIsWelcome = false
    private var restUntil: Date = .distantPast
    private var facingBeforeReaction: Bool?
    /// Set while she is escaping on foot: a scurry, not a stroll.
    private var running = false
    /// The mood the resting clip was built for. Mood changes while she is already
    /// resting have to be picked up, or she keeps the face she had when she sat down.
    private var restingMood: Mood?

    // MARK: - Window Perching State

    private struct PerchFlight {
        let perchID: UInt32
        let footX: Double
        let windowMinX: Double
        let windowMaxX: Double
        let start: CGPoint
        let control: CGPoint
        let landing: CGPoint
        let duration: Double
        var elapsed: Double
        var brakingStarted: Bool
    }

    private struct ActivePerch {
        let id: UInt32
        let footX: Double
        let topY: Double
        let windowMinX: Double
        let windowMaxX: Double
        var leaveAt: Date
        var nextMicroActionAt: Date
        var microGaze: GazeDirection?
        var microGazeUntil: Date?
        var inMicroPreen: Bool
    }

    private struct PerchDeparture {
        let destination: CGPoint
        let startPosition: CGPoint
        let liftHeight: Double
        let duration: Double
        var elapsed: Double
        let startled: Bool
    }

    private struct PerchFall {
        enum Phase {
            case slip
            case dropping
            case recovering
        }
        var phase: Phase
        var elapsedInPhase: Double
        var velocityY: Double
        var horizontalDrift: Double
        let startY: Double
        let targetDropDistance: Double
    }

    private var perchFlight: PerchFlight?
    private var activePerch: ActivePerch?
    private var perchDeparture: PerchDeparture?
    private var perchFall: PerchFall?
    /// Saved across `beginDrag()` so a quick petting click on a perched bird returns her
    /// to her window edge instead of stranding her in mid-air.
    private var perchBeforeDrag: ActivePerch?
    /// Cooldown between awake window-perching visits so Coco mixes floor and window life naturally.
    private var nextPerchAllowedAt: Date = Date().addingTimeInterval(Double.random(in: 12...26))

    // MARK: - Mouse Awareness State

    private var curiosity = MouseCuriosity()
    private var activeGazeOverride: GazeDirection?
    /// Periodic blink timer while holding a profile gaze pose so she stays alive.
    private var gazeBlinkElapsed = 0.0
    private var nextGazeBlinkAt = Double.random(in: 2.8...5.2)

    struct SpriteSet {
        let idle, sad: Sprite
        /// Open, closing, shut, opening. Drawn now rather than derived by editing the
        /// eye, so the whole blink is real animation.
        let blink: [Sprite]
        let petted: [Sprite]
        /// A drawn step cycle. Walking used to be the resting pose slid sideways with
        /// a one-pixel bob standing in for legs.
        let walk: [Sprite]
        /// Flight is anchored on the HEAD, so her body sits a little differently in the
        /// air than at rest — about eight points, against a hoop two hundred tall.
        /// Tracking that was tried and is not worth it: a body centre that changes when
        /// she lands moves the target out from under her at the moment she arrives, so
        /// she takes off again, and the hoop game spends its time landing and
        /// relaunching instead of flying through anything.
        let fly: [Sprite]
        /// Eight frames: head down, beak to the ground, the seed taken, and back up.
        let peck: [Sprite]
        /// Held in the hand: eight frames of twisting to get out of it. Drawn rather
        /// than borrowed from flight, which is what being dragged used to show — a
        /// bird flying along under the cursor reads as going somewhere, not as being
        /// carried. Anchored on the head like flight, so she is the same size in the
        /// hand as out of it.
        let struggle: [Sprite]
        /// Dedicated window-perching poses & transitions (optional with graceful fallbacks).
        let perchIdle: Sprite?
        let perchBlink: [Sprite]
        let perchLand: [Sprite]
        let perchPreen: [Sprite]
        let perchTakeoff: [Sprite]
        /// Slipping & tumbling when a perched window moves out from under her, then catching air.
        let fall: [Sprite]
        /// Dedicated pixel-art gaze orientations for mouse awareness (drawn facing right;
        /// mirrored horizontally for left, never arbitrarily rotated).
        let lookUp: Sprite?
        let lookDown: Sprite?
        let lookFront: Sprite?
        let lookFrontTilt: Sprite?
        /// The same poses with the party hat drawn in, keyed by the plain sprite's
        /// name. The hat is part of the art now, so nothing is positioned at runtime.
        let hatted: [String: Sprite]

        init(idle: Sprite,
             sad: Sprite,
             blink: [Sprite],
             petted: [Sprite],
             walk: [Sprite],
             fly: [Sprite],
             peck: [Sprite],
             struggle: [Sprite],
             perchIdle: Sprite? = nil,
             perchBlink: [Sprite] = [],
             perchLand: [Sprite] = [],
             perchPreen: [Sprite] = [],
             perchTakeoff: [Sprite] = [],
             fall: [Sprite] = [],
             lookUp: Sprite? = nil,
             lookDown: Sprite? = nil,
             lookFront: Sprite? = nil,
             lookFrontTilt: Sprite? = nil,
             hatted: [String: Sprite]) {
            self.idle = idle
            self.sad = sad
            self.blink = blink
            self.petted = petted
            self.walk = walk
            self.fly = fly
            self.peck = peck
            self.struggle = struggle
            self.perchIdle = perchIdle
            self.perchBlink = perchBlink
            self.perchLand = perchLand
            self.perchPreen = perchPreen
            self.perchTakeoff = perchTakeoff
            self.fall = fall
            self.lookUp = lookUp
            self.lookDown = lookDown
            self.lookFront = lookFront
            self.lookFrontTilt = lookFrontTilt
            self.hatted = hatted
        }
    }

    init(sim: Simulation, sprites: SpriteSet, canvasSize: CGSize, scale: Int, start: CGPoint) {
        self.sim = sim
        self.sprites = sprites
        self.canvasSize = canvasSize
        self.scale = Double(scale)
        self.position = start
        // Built from the mood she loads with, not from a hardcoded happy idle: at
        // launch she never passes through a transition, so nothing else would set it.
        let face = sim.mood == .sad ? sprites.sad : sprites.idle
        self.animator = Animator(clip: .breathing(face, blink: sprites.blink))
        self.restingMood = sim.mood
    }

    // MARK: - Output

    var frame: Sprite {
        let base: Sprite
        if (behaviour == .resting || behaviour == .perched),
           let gaze = activeGazeOverride {
            base = sprite(for: gaze, perched: behaviour == .perched)
        } else {
            base = animator.frame
        }
        // She keeps the hat on while she sleeps. It used to come off — a party hat on a
        // sleeping bird can read as forgotten rather than festive — but on the one day
        // it exists, taking it off means that dozing off ends the birthday early.
        //
        // A pose with no hatted twin simply goes bare-headed, which is what lets a new
        // animation ship before its hat has been drawn.
        guard sim.isBirthday(on: Date()),
              let hatted = sprites.hatted[base.name] else { return base }
        return hatted
    }

    private func sprite(for gaze: GazeDirection, perched: Bool) -> Sprite {
        let isBlinking = gazeBlinkElapsed >= nextGazeBlinkAt
            && gazeBlinkElapsed < nextGazeBlinkAt + 0.16
        let neutral = perched ? (sprites.perchIdle ?? sprites.idle) : sprites.idle
        let closedEye: Sprite? = perched
            ? (sprites.perchBlink.first ?? sprites.blink.dropFirst().first)
            : sprites.blink.dropFirst().first

        switch gaze {
        case .left, .right:
            if isBlinking, let closedEye { return closedEye }
            return neutral
        case .upLeft, .upRight:
            return sprites.lookUp ?? neutral
        case .downLeft, .downRight:
            return sprites.lookDown ?? neutral
        case .front:
            return sprites.lookFront ?? neutral
        case .frontTiltLeft, .frontTiltRight:
            return sprites.lookFrontTilt ?? sprites.lookFront ?? neutral
        }
    }

    private func applyGazeFacing(_ gaze: GazeDirection) {
        switch gaze {
        case .left, .upLeft, .downLeft, .frontTiltLeft:
            facingRight = false
        case .right, .upRight, .downRight, .front, .frontTiltRight:
            facingRight = true
        }
    }

    /// Where she actually is on screen.
    ///
    /// Taken from the RESTING pose, not the frame being drawn. Reading the current
    /// frame sounds more correct and is much worse: in flight it moves with every
    /// wingbeat, and the food and the hoop are aimed at this point, so the target
    /// jittered under her, she never arrived inside the tolerance, and she hung in the
    /// air flapping until the interaction timed out.
    ///
    /// The canvas keeps a margin below her feet for wingtips, so the floor of the
    /// drawing is not the level she stands on; forgetting that aimed everything 26
    /// points low and she flew under the hoop.
    var bodyCentre: CGPoint {
        let centre = sprites.idle.drawnCentre
        let x = facingRight ? centre.x : Double(Canvas.width) - centre.x
        return CGPoint(x: position.x + x * scale,
                       y: position.y - Double(Canvas.floorMargin)
                          + (Double(Canvas.height) - centre.y) * scale)
    }

    /// How far below `bodyCentre` to aim so that her FLYING silhouette is centred.
    var flightAimOffset: Double {
        guard let first = sprites.fly.first else { return 0 }
        var lo = first.drawnBounds.minY, hi = first.drawnBounds.maxY
        for frame in sprites.fly.dropFirst() {
            lo = min(lo, frame.drawnBounds.minY)
            hi = max(hi, frame.drawnBounds.maxY)
        }
        return (sprites.idle.drawnCentre.y - (lo + hi) / 2) * scale
    }

    /// Window positions that keep her DRAWING on screen, rather than her window.
    func originBounds(in screen: NSRect) -> (x: ClosedRange<Double>, y: ClosedRange<Double>) {
        let box = sprites.idle.drawnBounds
        let stage = Double(Canvas.stageHeight)
        let sky = Double(Canvas.particleHeadroom)
        // Distance from the window's bottom edge up to her head and to her feet.
        let toHead = (stage - sky - box.minY) * scale
        let toFeet = (stage - sky - box.maxY) * scale
        let loX = screen.minX - box.minX * scale
        let hiX = max(loX, screen.maxX - box.maxX * scale)
        let loY = screen.minY - toFeet
        let hiY = max(loY, screen.maxY - toHead)
        return (loX...hiX, loY...hiY)
    }

    /// Beside her head, in stage pixels, for particles to rise from.
    var emissionPoint: CGPoint {
        let box = sprites.idle.drawnBounds
        let head = box.maxX - box.width * 0.17
        let x = facingRight ? head : Double(Canvas.width) - head
        return CGPoint(x: x, y: Double(Canvas.particleHeadroom) + box.minY + 3)
    }

    /// The band above her head that birthday confetti falls from, in stage pixels.
    var confettiSource: CGRect {
        let box = sprites.idle.drawnBounds
        let clearance = Double(ParticleField.pip) * 4
        let top = Double(Canvas.particleHeadroom) + box.minY - clearance
        return CGRect(x: box.minX, y: top, width: box.width, height: clearance / 2)
    }

    /// The band her body centre can actually be moved into on this screen.
    func reachableCentreX(in screen: NSRect) -> ClosedRange<Double> {
        let offset = bodyCentre.x - position.x
        let bounds = originBounds(in: screen).x
        return (bounds.lowerBound + offset)...(bounds.upperBound + offset)
    }

    /// Where to actually put the window: simply where she is.
    var displayPosition: CGPoint {
        CGPoint(x: position.x.rounded(),
                y: (position.y - Double(Canvas.floorMargin)).rounded())
    }

    // MARK: - Tick

    func tick(dt: Double,
              now: Date,
              cursor: CGPoint,
              screen: NSRect,
              mouseStimulus: MouseStimulus? = nil) {
        animator.advance(by: dt)

        // Priority 1: Dragged by the human.
        if behaviour == .dragged { return }

        // Priority 2: Startled escape recovery.
        if now < startledUntil {
            clearCuriosity(now: now)
            advanceTowardsTarget(dt: dt, speed: Self.flySpeed)
            return
        }

        // Sleeping perch vanished underneath her.
        if let perch = sleepingPerch,
           Perches.validate(perchID: perch.id,
                            footX: bodyCentre.x,
                            expectedTopY: perch.frame.maxY,
                            in: availablePerches) == nil {
            sleepingPerch = nil
            sleepLanding = nil
            startledUntil = now.addingTimeInterval(1.2)
            let limit = originBounds(in: screen)
            flyTo(CGPoint(x: min(max(position.x + 100, limit.x.lowerBound), limit.x.upperBound),
                          y: min(position.y + 100, limit.y.upperBound)))
            return
        }

        // Priority 3: Sleep (deep sleep or idle nap).
        if sim.sleep != .awake {
            clearCuriosity(now: now)
            perchFlight = nil
            perchDeparture = nil
            perchFall = nil

            // If she is already perched on a still-valid window edge, doze off right there!
            if let current = activePerch,
               let valid = Perches.validate(perchID: current.id,
                                            footX: current.footX,
                                            expectedTopY: current.topY,
                                            expectedMinX: current.windowMinX,
                                            expectedMaxX: current.windowMaxX,
                                            in: availablePerches) {
                sleepingPerch = valid
                sleepLanding = position
                activePerch = nil
            } else {
                activePerch = nil
            }

            if sleepLanding == nil {
                let limit = originBounds(in: screen).x
                sleepLanding = CGPoint(x: min(max(position.x, limit.lowerBound), limit.upperBound),
                                       y: screen.minY)
                let centre = bodyCentre.x
                if let perch = availablePerches.first(where: {
                    $0.frame.minX <= centre && centre <= $0.frame.maxX &&
                    $0.frame.maxY <= position.y + 5 && $0.frame.maxY >= screen.minY &&
                    $0.frame.maxY + sprites.idle.drawnBounds.height * scale <= screen.maxY
                }) {
                    sleepingPerch = perch
                    sleepLanding?.y = perch.frame.maxY
                }
            }
            if let landing = sleepLanding {
                let distance = hypot(position.x - landing.x, position.y - landing.y)
                if distance > 1 {
                    target = landing
                    if behaviour != .flying { enter(.flying) }
                    advanceTowardsTarget(dt: dt, speed: Self.flySpeed)
                } else if behaviour != .sleeping {
                    position = landing
                    target = nil
                    enter(.sleeping)
                }
            }
            return
        }
        sleepLanding = nil
        sleepingPerch = nil
        if behaviour == .sleeping { enter(.resting) }

        // Priority 4: Active user interaction (Food or Hoop).
        if let point = interactionTarget {
            clearCuriosity(now: now)
            clearPerchingState()
            let offset = CGPoint(x: bodyCentre.x - position.x, y: bodyCentre.y - position.y)
            let limit = originBounds(in: screen)
            let desired = CGPoint(
                x: min(max(point.x - offset.x, limit.x.lowerBound), limit.x.upperBound),
                y: min(max(point.y - offset.y, limit.y.lowerBound), limit.y.upperBound))
            if hasArrivedBeside {
                if hypot(bodyCentre.x - cursor.x, bodyCentre.y - cursor.y) <= Self.personalSpace {
                    return
                }
                hasArrivedBeside = false
            }
            if hypot(position.x - desired.x, position.y - desired.y) > 3 {
                target = desired
                if behaviour != .flying { enter(.flying) }
                advanceTowardsTarget(dt: dt, speed: Self.flySpeed)
            } else {
                if interactionStyle == .waitBeside { hasArrivedBeside = true }
                stay(for: 1)
            }
            return
        }

        // Priority 5: Short reaction clip (eating, petted, celebrating, refusing).
        if behaviour == .reacting {
            clearCuriosity(now: now)
            if animator.isFinished {
                if let restore = facingBeforeReaction { facingRight = restore }
                facingBeforeReaction = nil
                if let saved = activePerch,
                   Perches.validate(perchID: saved.id,
                                    footX: saved.footX,
                                    expectedTopY: saved.topY,
                                    expectedMinX: saved.windowMinX,
                                    expectedMaxX: saved.windowMaxX,
                                    in: availablePerches) != nil {
                    enter(.perched)
                } else {
                    activePerch = nil
                    enter(.resting)
                }
            }
            return
        }

        // Priority 6: Cursor personal space & startle.
        if cursorIsWelcome,
           hypot(bodyCentre.x - cursor.x, bodyCentre.y - cursor.y) > Self.personalSpace {
            cursorIsWelcome = false
        }
        if !cursorIsWelcome, startled(by: cursor, now: now, in: screen) { return }

        let stimulus = mouseStimulus ?? .stationary(at: cursor)

        // Priorities 7, 8, 9: Perching lifecycle, autonomous movement, and stationary idle + curiosity.
        switch behaviour {
        case .perchingApproach:
            clearCuriosity(now: now)
            advancePerchApproach(dt: dt, now: now, screen: screen)

        case .perched:
            tickPerched(dt: dt, now: now, stimulus: stimulus, screen: screen)

        case .perchTakeoff:
            clearCuriosity(now: now)
            advancePerchTakeoff(dt: dt, now: now)

        case .falling:
            clearCuriosity(now: now)
            advancePerchFall(dt: dt, now: now, screen: screen)

        case .walking, .flying:
            clearCuriosity(now: now)
            let base = behaviour == .flying ? Self.flySpeed
                                            : (running ? Self.runSpeed : Self.walkSpeed)
            advanceTowardsTarget(dt: dt, speed: sim.mood == .sad ? base * 0.65 : base)

        case .resting:
            if restingMood != sim.mood { enter(.resting) }
            tickMouseCuriosity(dt: dt, now: now, stimulus: stimulus, screen: screen)
            if !curiosity.isEngaged, now >= restUntil {
                decide(now: now, cursor: cursor, in: screen)
            }

        default:
            break
        }
    }

    // MARK: - Window Perching Lifecycle

    private func choosePerch(cursor: CGPoint, in screen: NSRect) -> (perch: Perch, footX: Double, landing: CGPoint)? {
        let candidates = availablePerches.filter { perch in
            guard perch.isApplicationWindow else { return false }
            // Window top edge must lie on Coco's current screen with headroom above it.
            guard perch.frame.maxY >= screen.minY + 40,
                  perch.frame.maxY + Perches.requiredHeadroom <= screen.maxY
            else { return false }
            let overlapsScreenX = perch.frame.maxX > screen.minX + 80
                && perch.frame.minX < screen.maxX - 80
            return overlapsScreenX && !perch.exposedTopSpans.isEmpty
        }
        guard !candidates.isEmpty else { return nil }

        // Slight natural bias toward frontmost windows while still visiting others.
        let pool = Array(candidates.prefix(4))
        guard let chosen = pool.randomElement() else { return nil }

        // Pick an exposed span wide enough for Coco, weighting slightly toward longer spans.
        let validSpans = chosen.exposedTopSpans.compactMap { span -> ClosedRange<Double>? in
            let lo = max(span.lowerBound, screen.minX + 48)
            let hi = min(span.upperBound, screen.maxX - 48)
            return (hi - lo) >= Perches.minExposedSpanWidth ? lo...hi : nil
        }
        guard let span = validSpans.randomElement() else { return nil }

        // Avoid landing right at the very edge of an exposed span.
        let inset = min(24.0, (span.upperBound - span.lowerBound) * 0.25)
        let footX = Double.random(in: (span.lowerBound + inset)...(span.upperBound - inset))
        let landingY = chosen.frame.maxY

        // Don't fly right into the user's hand or pick a perch practically identical to current spot.
        if hypot(footX - cursor.x, landingY + 40 - cursor.y) < Self.personalSpace + 30 {
            return nil
        }
        if hypot(footX - bodyCentre.x, landingY - position.y) < 75 {
            return nil
        }

        let approachRight = footX >= bodyCentre.x
        let centreX = approachRight
            ? sprites.idle.drawnCentre.x
            : Double(Canvas.width) - sprites.idle.drawnCentre.x
        let limit = originBounds(in: screen)
        let landingX = min(max(footX - centreX * scale, limit.x.lowerBound), limit.x.upperBound)
        let clampedY = min(max(landingY, limit.y.lowerBound), limit.y.upperBound)
        return (chosen, footX, CGPoint(x: landingX, y: clampedY))
    }

    private func startPerchApproach(to choice: (perch: Perch, footX: Double, landing: CGPoint),
                                    in screen: NSRect) {
        let start = position
        let landing = choice.landing
        let distance = hypot(landing.x - start.x, landing.y - start.y)
        let arcLift = min(90.0, max(38.0, distance * 0.16))
        let limit = originBounds(in: screen)
        let apexY = min(max(start.y, landing.y) + arcLift, limit.y.upperBound)
        let control = CGPoint(x: start.x + (landing.x - start.x) * 0.55, y: apexY)
        let duration = max(0.58, (distance / Self.flySpeed) * 1.18)

        facingRight = landing.x >= start.x
        target = nil
        activePerch = nil
        perchDeparture = nil
        perchFall = nil
        perchFlight = PerchFlight(perchID: choice.perch.id,
                                  footX: choice.footX,
                                  windowMinX: Double(choice.perch.frame.minX),
                                  windowMaxX: Double(choice.perch.frame.maxX),
                                  start: start,
                                  control: control,
                                  landing: landing,
                                  duration: duration,
                                  elapsed: 0,
                                  brakingStarted: false)
        enter(.perchingApproach)
    }

    private func advancePerchApproach(dt: Double, now: Date, screen: NSRect) {
        guard var flight = perchFlight else {
            flyTo(safeFloorTarget(in: screen))
            return
        }

        // Verify the destination window is still there and unoccluded while flying to it.
        if Perches.validate(perchID: flight.perchID,
                            footX: flight.footX,
                            expectedTopY: flight.landing.y,
                            in: availablePerches) == nil {
            perchFlight = nil
            nextPerchAllowedAt = now.addingTimeInterval(Double.random(in: 12...24))
            flyTo(safeFloorTarget(in: screen))
            return
        }

        flight.elapsed += dt
        let rawT = min(1.0, flight.elapsed / flight.duration)
        // Smooth ease-in-out: accelerates on launch, cruises smoothly, decelerates onto the edge.
        let t = rawT * rawT * (3.0 - 2.0 * rawT)
        let u = 1.0 - t

        position = CGPoint(
            x: u * u * flight.start.x + 2 * u * t * flight.control.x + t * t * flight.landing.x,
            y: u * u * flight.start.y + 2 * u * t * flight.control.y + t * t * flight.landing.y
        )

        // Trigger braking/landing wing-flare frames during the final approach stretch.
        if !flight.brakingStarted, rawT >= 0.72 {
            flight.brakingStarted = true
            if !sprites.perchLand.isEmpty {
                animator.play(Clip(frames: sprites.perchLand, fps: 9.5, loops: false))
            }
        }

        perchFlight = flight

        if rawT >= 1.0 {
            position = flight.landing
            let landingFinished = !flight.brakingStarted
                || sprites.perchLand.isEmpty
                || animator.isFinished
            if landingFinished {
                let staySeconds = sim.mood == .sad
                    ? Double.random(in: 20...48)
                    : Double.random(in: 14...40)
                activePerch = ActivePerch(
                    id: flight.perchID,
                    footX: flight.footX,
                    topY: flight.landing.y,
                    windowMinX: flight.windowMinX,
                    windowMaxX: flight.windowMaxX,
                    leaveAt: now.addingTimeInterval(staySeconds),
                    nextMicroActionAt: now.addingTimeInterval(Double.random(in: 3.2...7.5)),
                    microGaze: nil,
                    microGazeUntil: nil,
                    inMicroPreen: false
                )
                perchFlight = nil
                enter(.perched)
            }
        }
    }

    private func tickPerched(dt: Double, now: Date, stimulus: MouseStimulus, screen: NSRect) {
        guard var perch = activePerch else {
            enter(.resting)
            return
        }

        // Dynamic window monitoring: horizontal/vertical move, close, minimize, Space switch, or occlusion.
        if Perches.validate(perchID: perch.id,
                            footX: perch.footX,
                            expectedTopY: perch.topY,
                            expectedMinX: perch.windowMinX,
                            expectedMaxX: perch.windowMaxX,
                            in: availablePerches) == nil {
            startPerchFall(now: now, in: screen)
            return
        }

        if restingMood != sim.mood, !perch.inMicroPreen {
            playPerchedIdleClip()
        }

        // Handle in-progress preening clip.
        if perch.inMicroPreen {
            activeGazeOverride = nil
            if animator.isFinished {
                perch.inMicroPreen = false
                perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 4.5...9.5))
                activePerch = perch
                playPerchedIdleClip()
            } else {
                activePerch = perch
            }
            return
        }

        // Voluntary departure once perch stay has elapsed (wait cleanly if finishing a curious glance).
        if now >= perch.leaveAt, !curiosity.isEngaged {
            startPerchTakeoff(startled: false, now: now, in: screen)
            return
        }

        // Mouse Awareness works naturally while perched (e.g. peering down at cursor inside window).
        tickMouseCuriosity(dt: dt, now: now, stimulus: stimulus, screen: screen)
        if curiosity.isEngaged {
            perch.microGaze = nil
            perch.microGazeUntil = nil
            activePerch = perch
            return
        }

        // Handle active spontaneous head glance while perched.
        if let end = perch.microGazeUntil {
            if now >= end {
                perch.microGaze = nil
                perch.microGazeUntil = nil
                activeGazeOverride = nil
                perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 3.5...8.5))
                activePerch = perch
                playPerchedIdleClip()
            } else if let gaze = perch.microGaze {
                activeGazeOverride = gaze
                applyGazeFacing(gaze)
                activePerch = perch
            }
            return
        }

        // Schedule occasional organic micro-movements while perched.
        if now >= perch.nextMicroActionAt {
            let roll = Double.random(in: 0...1)
            if roll < 0.34, !sprites.perchPreen.isEmpty {
                perch.inMicroPreen = true
                activeGazeOverride = nil
                activePerch = perch
                animator.play(Clip(frames: sprites.perchPreen, fps: 5.5, loops: false))
            } else if roll < 0.74 {
                let choices: [GazeDirection] = [
                    .front, .frontTiltRight, .frontTiltLeft,
                    .upRight, .upLeft, .downRight, .downLeft,
                    facingRight ? .left : .right
                ]
                let picked = choices.randomElement() ?? .front
                perch.microGaze = picked
                perch.microGazeUntil = now.addingTimeInterval(Double.random(in: 1.4...3.2))
                activeGazeOverride = picked
                applyGazeFacing(picked)
                activePerch = perch
            } else {
                // Calm still pause before next micro-movement.
                perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 3.5...7.5))
                activePerch = perch
            }
        }
    }

    private func startPerchTakeoff(startled: Bool, now: Date, in screen: NSRect) {
        clearCuriosity(now: now)
        activePerch = nil
        perchFlight = nil
        nextPerchAllowedAt = now.addingTimeInterval(Double.random(in: 25...65))

        let destination: CGPoint
        if startled {
            let limit = originBounds(in: screen)
            let awayX = facingRight
                ? min(position.x + Double.random(in: 120...260), limit.x.upperBound)
                : max(position.x - Double.random(in: 120...260), limit.x.lowerBound)
            let climbY = min(position.y + Double.random(in: 55...115), limit.y.upperBound)
            destination = CGPoint(x: awayX, y: climbY)
        } else {
            destination = safeFloorTarget(in: screen)
        }

        facingRight = destination.x >= position.x
        let duration = startled ? 0.24 : 0.34
        perchDeparture = PerchDeparture(destination: destination,
                                        startPosition: position,
                                        liftHeight: startled ? 26.0 : 18.0,
                                        duration: duration,
                                        elapsed: 0,
                                        startled: startled)
        enter(.perchTakeoff)
        if !sprites.perchTakeoff.isEmpty {
            let fps = Double(sprites.perchTakeoff.count) / duration
            animator.play(Clip(frames: sprites.perchTakeoff, fps: fps, loops: false))
        }
    }

    private func advancePerchTakeoff(dt: Double, now: Date) {
        guard var departure = perchDeparture else {
            enter(.resting)
            return
        }
        departure.elapsed += dt
        let t = min(1.0, departure.elapsed / departure.duration)
        // Ease-out upward spring off the rim during push-off.
        let eased = 1.0 - (1.0 - t) * (1.0 - t)
        let horizontalNudge = (departure.destination.x >= departure.startPosition.x ? 1.0 : -1.0) * 14.0 * eased
        position = CGPoint(x: departure.startPosition.x + horizontalNudge,
                           y: departure.startPosition.y + departure.liftHeight * eased)
        perchDeparture = departure

        if t >= 1.0 {
            let dest = departure.destination
            let wasStartled = departure.startled
            perchDeparture = nil
            if wasStartled {
                startledUntil = now.addingTimeInterval(0.9)
            }
            flyTo(dest)
        }
    }

    private func startPerchFall(now: Date, in screen: NSRect) {
        clearCuriosity(now: now)
        activePerch = nil
        perchFlight = nil
        perchDeparture = nil
        nextPerchAllowedAt = now.addingTimeInterval(Double.random(in: 22...55))

        let limit = originBounds(in: screen)
        let floorY = max(screen.minY, limit.y.lowerBound)
        let room = max(0.0, position.y - floorY)
        let desiredDrop = Double.random(in: 140...220)
        let targetDrop = min(desiredDrop, max(45.0, room - 65.0))
        // Slight backward tumble drift as the ledge slips out from under her feet.
        let drift = (facingRight ? -1.0 : 1.0) * Double.random(in: 14...26)

        perchFall = PerchFall(phase: .slip,
                              elapsedInPhase: 0,
                              velocityY: -22.0,
                              horizontalDrift: drift,
                              startY: position.y,
                              targetDropDistance: targetDrop)
        enter(.falling)
    }

    private func advancePerchFall(dt: Double, now: Date, screen: NSRect) {
        guard var fall = perchFall else {
            enter(.resting)
            return
        }
        let limit = originBounds(in: screen)
        let floorY = max(screen.minY, limit.y.lowerBound)

        switch fall.phase {
        case .slip:
            fall.elapsedInPhase += dt
            position.x = min(max(position.x + fall.horizontalDrift * 0.45 * dt,
                                 limit.x.lowerBound), limit.x.upperBound)
            position.y = max(floorY, position.y + fall.velocityY * dt)
            if fall.elapsedInPhase >= 0.18 {
                fall.phase = .dropping
                fall.elapsedInPhase = 0
                if sprites.fall.count >= 3 {
                    animator.play(Clip(frames: [sprites.fall[1], sprites.fall[2]], fps: 12, loops: true))
                } else if !sprites.struggle.isEmpty {
                    animator.play(Clip(frames: sprites.struggle, fps: 14, loops: true))
                }
            }
            perchFall = fall

        case .dropping:
            fall.elapsedInPhase += dt
            fall.velocityY = max(-360.0, fall.velocityY - 720.0 * dt)
            position.x = min(max(position.x + fall.horizontalDrift * dt,
                                 limit.x.lowerBound), limit.x.upperBound)
            position.y = max(floorY, position.y + fall.velocityY * dt)

            let dropped = fall.startY - position.y
            let nearFloor = (position.y - floorY) <= 68.0
            if position.y <= floorY + 1.5 {
                position.y = floorY
                perchFall = nil
                if sprites.perchLand.count >= 2 {
                    react(with: Clip(frames: Array(sprites.perchLand.dropFirst()), fps: 8, loops: false))
                } else {
                    rest(for: Double.random(in: 2.5...5.0))
                }
                return
            }

            if dropped >= fall.targetDropDistance || nearFloor || fall.elapsedInPhase >= 0.72 {
                fall.phase = .recovering
                fall.elapsedInPhase = 0
                if let catchFrame = sprites.fall.last {
                    animator.play(.still(catchFrame))
                } else {
                    animator.play(Clip(frames: sprites.fly, fps: 12, loops: true))
                }
            }
            perchFall = fall

        case .recovering:
            fall.elapsedInPhase += dt
            // Wings flare open and scoop air underneath, smoothly braking descent into a gentle swoop.
            fall.velocityY = min(42.0, fall.velocityY + 1400.0 * dt)
            let forwardX = (facingRight ? 1.0 : -1.0) * 58.0 * dt
            position.x = min(max(position.x + forwardX, limit.x.lowerBound), limit.x.upperBound)
            position.y = max(floorY, position.y + fall.velocityY * dt)
            perchFall = fall

            if position.y <= floorY + 2.0 {
                position.y = floorY
                perchFall = nil
                rest(for: Double.random(in: 2.5...5.0))
                return
            }
            if fall.elapsedInPhase >= 0.24 {
                perchFall = nil
                startledUntil = now.addingTimeInterval(0.55)
                flyTo(safeFloorTarget(in: screen))
            }
        }
    }

    private func safeFloorTarget(in screen: NSRect) -> CGPoint {
        CGPoint(x: edgeBiasedX(in: screen),
                y: screen.minY + Double.random(in: 0...min(45, screen.height * 0.12)))
    }

    private func clearPerchingState() {
        perchFlight = nil
        activePerch = nil
        perchDeparture = nil
        perchFall = nil
    }

    // MARK: - Mouse Awareness

    private func tickMouseCuriosity(dt: Double, now: Date, stimulus: MouseStimulus, screen: NSRect) {
        let gaze = curiosity.tick(now: now,
                                  birdCentre: bodyCentre,
                                  facingRight: facingRight,
                                  stimulus: stimulus,
                                  screen: screen,
                                  mood: sim.mood)
        if let gaze {
            if activeGazeOverride != gaze {
                activeGazeOverride = gaze
                applyGazeFacing(gaze)
            }
            gazeBlinkElapsed += dt
            if gazeBlinkElapsed >= nextGazeBlinkAt + 0.16 {
                gazeBlinkElapsed = 0
                nextGazeBlinkAt = Double.random(in: 2.6...5.4)
            }
        } else if activeGazeOverride != nil {
            activeGazeOverride = nil
            gazeBlinkElapsed = 0
        }
    }

    private func clearCuriosity(now: Date) {
        if activeGazeOverride != nil || curiosity.isEngaged {
            curiosity.reset(now: now, shortCooldown: false)
            activeGazeOverride = nil
            gazeBlinkElapsed = 0
        }
    }

    // MARK: - Flee & Autonomous Decisions

    /// Off she goes, whatever she happened to be doing.
    func flee(from point: CGPoint, in screen: NSRect) {
        interactionTarget = nil
        cursorIsWelcome = false
        clearCuriosity(now: Date())
        if behaviour == .perched {
            startPerchTakeoff(startled: true, now: Date(), in: screen)
            return
        }
        clearPerchingState()
        escape(from: point, in: screen)
    }

    /// She takes off away from the cursor rather than merely stopping — a pet that
    /// freezes reads as broken, one that flees reads as alive.
    private func startled(by cursor: CGPoint, now: Date, in screen: NSRect) -> Bool {
        guard behaviour == .resting || behaviour == .walking || behaviour == .perched else {
            return false
        }
        let centre = bodyCentre
        guard hypot(centre.x - cursor.x, centre.y - cursor.y) < Self.personalSpace else { return false }
        clearCuriosity(now: now)
        if behaviour == .perched {
            startPerchTakeoff(startled: true, now: now, in: screen)
            return true
        }
        escape(from: cursor, in: screen)
        return true
    }

    private func escape(from cursor: CGPoint, in screen: NSRect) {
        let centre = bodyCentre
        let limit = originBounds(in: screen).x
        let leftEdge = limit.lowerBound + 20
        let rightEdge = max(leftEdge, limit.upperBound - 20)
        var away = cursor.x > centre.x ? leftEdge : rightEdge
        if abs(away - position.x) < Self.personalSpace {
            away = cursor.x > centre.x ? rightEdge : leftEdge
        }
        if Double.random(in: 0...1) < 0.4 {
            running = true
            walkTo(x: min(max(away, limit.lowerBound), limit.upperBound))
        } else {
            flyTo(CGPoint(x: away, y: screen.minY + Double.random(in: 0...(screen.height * 0.30))))
        }
    }

    private func decide(now: Date, cursor: CGPoint, in screen: NSRect) {
        // Occasionally fly up and perch on a visible desktop window edge.
        if now >= nextPerchAllowedAt {
            let perchChance = sim.mood == .sad ? 0.10 : 0.28
            if Double.random(in: 0...1) < perchChance,
               let chosen = choosePerch(cursor: cursor, in: screen) {
                startPerchApproach(to: chosen, in: screen)
                return
            }
        }

        let roll = Double.random(in: 0...1)
        // Sad, she mostly stays put rather than flying about.
        if sim.mood == .sad, roll < 0.55 {
            rest(for: Double.random(in: 6...14))
            return
        }
        if roll < 0.55 {
            walkTo(x: nearbyX(in: screen))
        } else if roll < 0.8 {
            flyTo(CGPoint(x: edgeBiasedX(in: screen),
                          y: screen.minY + Double.random(in: 0...(screen.height * 0.45))))
        } else {
            rest(for: Double.random(in: 2...6))
        }
    }

    private func nearbyX(in screen: NSRect) -> Double {
        let drift = Double.random(in: -220...220)
        let limit = originBounds(in: screen).x
        return min(max(position.x + drift, limit.lowerBound), limit.upperBound)
    }

    private func edgeBiasedX(in screen: NSRect) -> Double {
        let limit = originBounds(in: screen).x
        let t = Double.random(in: 0...1) < Self.edgeBias
            ? (Bool.random() ? Double.random(in: 0...0.28) : Double.random(in: 0.72...1))
            : Double.random(in: 0.28...0.72)
        return limit.lowerBound + (limit.upperBound - limit.lowerBound) * t
    }

    private func advanceTowardsTarget(dt: Double, speed: Double) {
        guard let target else { enter(.resting); return }
        let dx = target.x - position.x, dy = target.y - position.y
        let distance = hypot(dx, dy)
        if distance < speed * dt {
            position = target
            self.target = nil
            rest(for: Double.random(in: 2...7))
            return
        }
        facingRight = dx >= 0
        position.x += dx / distance * speed * dt
        position.y += dy / distance * speed * dt
    }

    // MARK: - Transitions

    private func enter(_ next: Behaviour) {
        if next != .walking { running = false }
        if next != .resting && next != .perched { activeGazeOverride = nil }
        behaviour = next
        switch next {
        case .resting:
            playRestingClip()
            rest(for: sim.mood == .sad ? Double.random(in: 6...14) : Double.random(in: 2...6))
        case .walking:
            animator.play(Clip(frames: Array(sprites.walk.prefix(3)), fps: 8, loops: true))
        case .flying, .perchingApproach:
            animator.play(Clip(frames: sprites.fly, fps: 12, loops: true))
        case .perched:
            playPerchedIdleClip()
        case .perchTakeoff:
            if !sprites.perchTakeoff.isEmpty {
                animator.play(Clip(frames: sprites.perchTakeoff, fps: 9, loops: false))
            } else {
                animator.play(Clip(frames: sprites.fly, fps: 12, loops: true))
            }
        case .falling:
            if let slipFrame = sprites.fall.first {
                animator.play(.still(slipFrame))
            } else {
                animator.play(Clip(frames: sprites.struggle, fps: 14, loops: true))
            }
        case .dragged:
            animator.play(Clip(frames: sprites.struggle, fps: 14, loops: true))
        case .sleeping:
            animator.play(.still(sprites.blink[2]))    // side-on, eyes shut, feet on the perch
        case .reacting:
            break
        }
    }

    private func playRestingClip() {
        let calm = sim.mood == .sad ? sprites.sad : sprites.idle
        let cadence = Double.random(in: 3.4...5.2)
        animator.play(.breathing(calm, blink: sprites.blink, seconds: cadence))
        restingMood = sim.mood
    }

    private func playPerchedIdleClip() {
        let calm: Sprite = sim.mood == .sad
            ? sprites.sad
            : (sprites.perchIdle ?? sprites.idle)
        let blinkSeq = (sim.mood != .sad && !sprites.perchBlink.isEmpty)
            ? sprites.perchBlink
            : sprites.blink
        let cadence = Double.random(in: 3.2...5.8)
        animator.play(.breathing(calm, blink: blinkSeq, seconds: cadence))
        restingMood = sim.mood
    }

    /// Stop, and stand there.
    private func rest(for seconds: Double) {
        running = false
        if behaviour != .resting { playRestingClip() }
        behaviour = .resting
        restUntil = Date().addingTimeInterval(seconds)
    }

    private func walkTo(x: Double) {
        target = CGPoint(x: x, y: position.y)
        enter(.walking)
    }

    private func flyTo(_ point: CGPoint) {
        target = point
        enter(.flying)
    }

    // MARK: - Driven from outside

    func beginDrag() {
        // Remember if she was perched so a simple petting click leaves her on her ledge.
        perchBeforeDrag = activePerch
        target = nil
        sleepLanding = nil
        sleepingPerch = nil
        clearPerchingState()
        clearCuriosity(now: Date())
        startledUntil = .distantPast
        interactionTarget = nil
        enter(.dragged)
    }

    /// Moved by the hand.
    func dragged(to point: CGPoint) {
        perchBeforeDrag = nil
        if sim.sleep != .awake { sim.wakeByDragging() }
        position = point
    }

    func moveTo(_ point: CGPoint) { position = point }

    /// Put her down so that her drawn pixels land exactly on `bird`, a box in screen
    /// coordinates.
    func land(on bird: CGRect) {
        position = CGPoint(
            x: bird.midX - sprites.idle.drawnCentre.x * scale,
            y: bird.minY + Double(Canvas.floorMargin) - sprites.idle.drawnBounds.minY * scale)
    }

    /// Let go, she leaves — she is a bird, not something you put down.
    func endDrag(screen: NSRect) {
        perchBeforeDrag = nil
        let limit = originBounds(in: screen)
        let leftEdge = limit.x.lowerBound + 20
        let rightEdge = max(leftEdge, limit.x.upperBound - 20)
        let away = abs(position.x - leftEdge) > abs(position.x - rightEdge) ? leftEdge : rightEdge
        let climb = min(max(position.y + Double.random(in: 40...120), limit.y.lowerBound),
                        limit.y.upperBound)
        flyTo(CGPoint(x: away, y: climb))
    }

    /// A short clip that plays once and hands control back.
    func react(with clip: Clip) {
        activeGazeOverride = nil
        behaviour = .reacting
        animator.play(clip)
    }

    /// A single pose held for a moment.
    func react(with sprite: Sprite, seconds: Double = 1.2) {
        react(with: Clip(frames: [sprite], fps: 1 / seconds, loops: false))
    }

    /// Eating: the drawn peck cycle, head down to the ground and back up with the seed.
    func eat() {
        perchBeforeDrag = nil
        react(with: Clip(frames: sprites.peck, fps: 7, loops: false))
    }

    /// Being petted: eyes closing and scrunching, twice, then opening.
    func acceptPetting() {
        // Restore perch context if she was petted while sitting on a window edge.
        if let saved = perchBeforeDrag {
            activePerch = saved
            perchBeforeDrag = nil
        }
        react(with: Clip(frames: sprites.petted + sprites.petted.reversed(),
                         fps: 7, loops: false))
    }

    /// Refusing is something Coco DOES: she turns her back for a moment.
    func refuse() {
        facingBeforeReaction = facingRight
        facingRight.toggle()
        react(with: sim.mood == .sad ? sprites.sad : sprites.idle, seconds: 1.1)
    }

    /// Stand still.
    func stay(for seconds: Double) {
        target = nil
        clearPerchingState()
        enter(.resting)
        rest(for: seconds)
    }

    /// Put down whatever she was doing and come back to the floor (or stay perched if
    /// she was simply clicked on a still-valid window edge).
    func settle(screen: NSRect) {
        interactionTarget = nil
        if let saved = perchBeforeDrag,
           Perches.validate(perchID: saved.id,
                            footX: saved.footX,
                            expectedTopY: saved.topY,
                            in: availablePerches) != nil {
            activePerch = saved
            perchBeforeDrag = nil
            enter(.perched)
            return
        }
        perchBeforeDrag = nil
        clearPerchingState()
        if position.y > screen.minY + 40 {
            flyTo(CGPoint(x: position.x, y: screen.minY + Double.random(in: 0...30)))
        } else {
            stay(for: 1)
        }
    }

    /// Arrive from off screen. Used once, on the very first launch.
    func flyIn(from origin: CGPoint, to destination: CGPoint) {
        position = origin
        flyTo(destination)
    }

    /// True once she has arrived and settled.
    var hasLanded: Bool { behaviour == .resting && target == nil }

    /// Pleased with herself — after a game she has just finished.
    func celebrate() {
        perchBeforeDrag = nil
        react(with: Clip(frames: sprites.petted + [sprites.idle], fps: 6, loops: false))
    }

    /// The hand that has just fed her is welcome.
    func welcomeCursor() { cursorIsWelcome = true }
}

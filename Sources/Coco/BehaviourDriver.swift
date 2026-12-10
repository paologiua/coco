import AppKit

/// What Coco is doing right now. Exactly one at a time.
enum Behaviour {
    case resting
    case walking
    case flying
    /// Flying along a natural arc toward a desktop window's top edge and braking into a landing.
    case perchingApproach
    /// Sitting on a desktop window's top edge (idle, micro-movements, preening).
    case perched
    /// Pushing off from a window edge back into flight.
    case perchTakeoff
    /// Slipping and tumbling after a perched window is moved, closed, or occluded, before catching air.
    case falling
    /// Tense and worried when the cursor looms nearby, right before deciding to flee.
    case wary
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
    /// Outer proximity band where Coco gets visibly worried about the approaching cursor
    /// before bolting at `personalSpace` (or after lingering too long).
    static let waryDistance = 210.0
    /// Hysteresis threshold so backing the cursor away calmly relaxes her without flickering.
    static let waryCalmDistance = 225.0
    /// Energy threshold below which awake Coco shows pre-sleep drowsiness (heavy blinks,
    /// sporadic Zzz, calmer wandering) before Deep Sleep triggers at `Simulation.deepSleepBelow`.
    static let drowsyBelow = 30.0
    /// How close to a window's top edge Coco can be released after a drag to glide onto it.
    static let dropPerchAboveDistance = 110.0
    static let dropPerchBelowDistance = 55.0
    static let dropPerchHorizontalSlack = 48.0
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

    /// True while Coco is still awake but running low on energy (or freshly dragged awake
    /// from sleep), signalling heavy blinks and occasional pre-sleep Zzz marks.
    var isDrowsy: Bool {
        sim.sleep == .awake && sim.needs.energy < Self.drowsyBelow
    }

    /// True while window geometry should be monitored closely (~4 Hz) so Coco reacts
    /// promptly if her window moves, resizes, closes, or gets covered.
    var needsLivePerchTracking: Bool {
        behaviour == .perchingApproach
            || behaviour == .perched
            || behaviour == .perchTakeoff
            || (behaviour == .wary && activePerch != nil)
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
    /// Whether the current resting/perched idle clip was built for drowsiness.
    private var restingDrowsy: Bool?

    private enum IdleMicroAction {
        case preening
        case chirping
        case fluffing
    }

    /// Short autonomous flourish played while resting on the floor (interruptible by cursor).
    private var restingMicroAction: IdleMicroAction?
    private var nextGroundPreenAt: Date = .distantPast
    private var nextChirpAt: Date = .distantPast
    private var nextFluffAt: Date = .distantPast
    private var nextDrowsyZzzAt: Date?
    /// Set after a drag release or tumble recovery so Coco shakes her feathers on touchdown.
    private var pendingFluffOnLanding = false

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
        let placedByHuman: Bool
    }

    private struct ActivePerch {
        let id: UInt32
        let footX: Double
        let topY: Double
        let windowMinX: Double
        let windowMaxX: Double
        var leaveAt: Date
        var nextMicroActionAt: Date
        var microAction: IdleMicroAction?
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

    // MARK: - Wary State

    /// How long Coco tolerates a cursor lingering inside the wary zone before bolting.
    private var waryUntil = Date.distantPast
    /// Cooldown for the `!` alert callback so hovering on the boundary never spams particles.
    private var lastWaryAlertAt = Date.distantPast
    /// Fires once when Coco notices a nearby cursor and enters `.wary`.
    var onWaryAlert: (() -> Void)?
    /// Fires when happy Coco lets out a spontaneous cheerful chirp.
    var onChirp: (() -> Void)?
    /// Fires sporadically while awake Coco is drowsy before Deep Sleep.
    var onDrowsyZzz: (() -> Void)?
    /// Fires when Coco puffs up and shakes her feathers (spawns 2–3 floating feathers).
    var onFluff: (() -> Void)?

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
        /// Worried / tense loop shown when the cursor approaches too close before she flees.
        let wary: [Sprite]
        /// Classic budgerigar animations: wake-up stretch, fluff & shake, happy head-bob dance.
        let stretch: [Sprite]
        let fluff: [Sprite]
        let headbob: [Sprite]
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
             wary: [Sprite] = [],
             stretch: [Sprite] = [],
             fluff: [Sprite] = [],
             headbob: [Sprite] = [],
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
            self.wary = wary
            self.stretch = stretch
            self.fluff = fluff
            self.headbob = headbob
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
        let drowsy = sim.sleep == .awake && sim.needs.energy < Self.drowsyBelow
        self.animator = Animator(clip: Self.makeIdleClip(open: face, blink: sprites.blink,
                                                         drowsy: drowsy,
                                                         drowsySeconds: 3.2, normalSeconds: 4.0))
        self.restingMood = sim.mood
        self.restingDrowsy = drowsy
    }

    // MARK: - Output

    var frame: Sprite {
        let base = animator.frame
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

    /// Foot-anchored `position` bounds that keep her DRAWING on screen, rather than her window.
    /// `displayPosition.y` subtracts `Canvas.floorMargin`, so adding it back here converts
    /// window-origin bounds into `position.y` bounds.
    func originBounds(in screen: NSRect) -> (x: ClosedRange<Double>, y: ClosedRange<Double>) {
        let box = sprites.idle.drawnBounds
        let stage = Double(Canvas.stageHeight)
        let sky = Double(Canvas.particleHeadroom)
        let floor = Double(Canvas.floorMargin)
        // Distance from the window's bottom edge up to her head and to her feet.
        let toHead = (stage - sky - box.minY) * scale
        let toFeet = (stage - sky - box.maxY) * scale
        let loX = screen.minX - box.minX * scale
        let hiX = max(loX, screen.maxX - box.maxX * scale)
        let loY = screen.minY - toFeet + floor
        let hiY = max(loY, screen.maxY - toHead + floor)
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

    /// The band around her upper body where loose feathers puff out during a fluff & shake.
    var fluffSource: CGRect {
        let box = sprites.idle.drawnBounds
        return CGRect(x: box.minX + box.width * 0.15,
                      y: Double(Canvas.particleHeadroom) + box.minY + 4,
                      width: box.width * 0.7,
                      height: box.height * 0.35)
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

    func tick(dt: Double, now: Date, cursor: CGPoint, screen: NSRect) {
        animator.advance(by: dt)

        // Priority 1: Dragged by the human.
        if behaviour == .dragged { return }

        // Priority 2: Startled escape recovery.
        if now < startledUntil {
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
            restingMicroAction = nil
            pendingFluffOnLanding = false
            nextDrowsyZzzAt = nil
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
        let wokePerch = sleepingPerch
        sleepingPerch = nil
        if behaviour == .sleeping {
            if let perch = wokePerch, perch.isApplicationWindow,
               Perches.validate(perchID: perch.id,
                                footX: bodyCentre.x,
                                expectedTopY: perch.frame.maxY,
                                in: availablePerches) != nil {
                activePerch = ActivePerch(
                    id: perch.id,
                    footX: bodyCentre.x,
                    topY: Double(perch.frame.maxY),
                    windowMinX: Double(perch.frame.minX),
                    windowMaxX: Double(perch.frame.maxX),
                    leaveAt: now.addingTimeInterval(Double.random(in: 14...36)),
                    nextMicroActionAt: now.addingTimeInterval(Double.random(in: 3.5...7.5)),
                    microAction: nil
                )
            }
            if !sprites.stretch.isEmpty {
                playWakeStretch()
            } else if activePerch != nil {
                enter(.perched)
            } else {
                enter(.resting)
            }
        }

        // Priority 4: Active user interaction (Food or Hoop).
        if let point = interactionTarget {
            pendingFluffOnLanding = false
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

        // Priority 6: Cursor proximity — immediate startle (< personalSpace) or worried
        // anticipation (personalSpace ..< waryDistance) before bolting.
        if cursorIsWelcome,
           hypot(bodyCentre.x - cursor.x, bodyCentre.y - cursor.y) > Self.waryCalmDistance {
            cursorIsWelcome = false
        }
        if !cursorIsWelcome {
            if startled(by: cursor, now: now, in: screen) { return }
            if becomeWary(by: cursor, now: now) { return }
        }

        // Priorities 7, 8: Perching lifecycle, wary tension, autonomous locomotion, and resting.
        switch behaviour {
        case .perchingApproach:
            advancePerchApproach(dt: dt, now: now, screen: screen)

        case .perched:
            tickPerched(now: now, screen: screen)

        case .perchTakeoff:
            advancePerchTakeoff(dt: dt, now: now)

        case .falling:
            advancePerchFall(dt: dt, now: now, screen: screen)

        case .wary:
            tickWary(now: now, cursor: cursor, screen: screen)

        case .walking, .flying:
            let base = behaviour == .flying ? Self.flySpeed
                                            : (running ? Self.runSpeed : Self.walkSpeed)
            let speedFactor: Double
            if running {
                speedFactor = 1.0
            } else if sim.mood == .sad {
                speedFactor = 0.65
            } else if isDrowsy {
                speedFactor = 0.75
            } else {
                speedFactor = 1.0
            }
            advanceTowardsTarget(dt: dt, speed: base * speedFactor)

        case .resting:
            if restingMicroAction != nil {
                if animator.isFinished {
                    restingMicroAction = nil
                    playRestingClip()
                    restUntil = now.addingTimeInterval(Double.random(in: 2.5...5.5))
                }
                return
            }
            if restingMood != sim.mood || restingDrowsy != isDrowsy {
                playRestingClip()
            }
            tickDrowsyZzz(now: now)
            if now >= restUntil {
                decide(now: now, cursor: cursor, in: screen)
            }

        default:
            break
        }
    }

    // MARK: - Window Perching Lifecycle

    private struct PerchTarget {
        let perch: Perch
        let footX: Double
        let landing: CGPoint
    }

    /// Exposed top-edge intervals of `perch` that lie on `screen` with headroom above
    /// and enough horizontal room for Coco to stand safely.
    private func usableTopSpans(for perch: Perch, in screen: NSRect) -> [ClosedRange<Double>] {
        guard perch.isApplicationWindow else { return [] }
        let edgeY = Double(perch.frame.maxY)
        guard edgeY >= screen.minY + 40,
              edgeY + Perches.requiredHeadroom <= screen.maxY,
              edgeY <= originBounds(in: screen).y.upperBound
        else { return [] }
        return perch.exposedTopSpans.compactMap { span -> ClosedRange<Double>? in
            let lo = max(span.lowerBound, screen.minX + 48)
            let hi = min(span.upperBound, screen.maxX - 48)
            return (hi - lo) >= Perches.minExposedSpanWidth ? lo...hi : nil
        }
    }

    private func choosePerch(cursor: CGPoint, in screen: NSRect) -> PerchTarget? {
        let candidates = availablePerches.compactMap { perch -> (perch: Perch, spans: [ClosedRange<Double>])? in
            let overlapsScreenX = perch.frame.maxX > screen.minX + 80
                && perch.frame.minX < screen.maxX - 80
            guard overlapsScreenX else { return nil }
            let spans = usableTopSpans(for: perch, in: screen)
            return spans.isEmpty ? nil : (perch, spans)
        }
        guard !candidates.isEmpty else { return nil }

        // Slight natural bias toward frontmost windows while still visiting others.
        let pool = Array(candidates.prefix(4))
        guard let chosen = pool.randomElement(),
              let span = chosen.spans.randomElement()
        else { return nil }

        // Avoid landing right at the very edge of an exposed span.
        let inset = min(24.0, (span.upperBound - span.lowerBound) * 0.25)
        let footX = Double.random(in: (span.lowerBound + inset)...(span.upperBound - inset))
        let landingY = Double(chosen.perch.frame.maxY)

        // Don't fly right into the user's hand or pick a perch practically identical to current spot.
        if hypot(footX - cursor.x, landingY + 40 - cursor.y) < Self.personalSpace + 30 {
            return nil
        }
        if hypot(footX - bodyCentre.x, landingY - position.y) < 75 {
            return nil
        }

        let approachRight = footX >= bodyCentre.x
        let landing = perchLandingPoint(footX: footX, topY: landingY,
                                        approachRight: approachRight, in: screen)
        return PerchTarget(perch: chosen.perch, footX: footX, landing: landing)
    }

    /// Finds the nearest valid window top edge close enough to Coco's release point after a drag.
    private func findDropPerch(in screen: NSRect) -> PerchTarget? {
        var best: (target: PerchTarget, distance: Double)?
        let centreX = bodyCentre.x

        for perch in availablePerches {
            let spans = usableTopSpans(for: perch, in: screen)
            guard !spans.isEmpty else { continue }

            let edgeY = Double(perch.frame.maxY)
            let dy = position.y - edgeY
            guard dy >= -Self.dropPerchBelowDistance, dy <= Self.dropPerchAboveDistance else { continue }

            for span in spans {
                guard centreX >= span.lowerBound - Self.dropPerchHorizontalSlack,
                      centreX <= span.upperBound + Self.dropPerchHorizontalSlack
                else { continue }

                let inset = min(20.0, (span.upperBound - span.lowerBound) * 0.2)
                let footX = min(max(centreX, span.lowerBound + inset), span.upperBound - inset)
                let distance = hypot(footX - centreX, edgeY - position.y)
                if best == nil || distance < best!.distance {
                    let approachRight = abs(footX - centreX) >= 6 ? (footX >= centreX) : facingRight
                    let landing = perchLandingPoint(footX: footX, topY: edgeY,
                                                    approachRight: approachRight, in: screen)
                    best = (PerchTarget(perch: perch, footX: footX, landing: landing), distance)
                }
            }
        }

        return best?.target
    }

    private func perchLandingPoint(footX: Double, topY: Double,
                                   approachRight: Bool, in screen: NSRect) -> CGPoint {
        let centreX = approachRight
            ? sprites.idle.drawnCentre.x
            : Double(Canvas.width) - sprites.idle.drawnCentre.x
        let limit = originBounds(in: screen)
        let landingX = min(max(footX - centreX * scale, limit.x.lowerBound), limit.x.upperBound)
        let clampedY = min(max(topY, limit.y.lowerBound), limit.y.upperBound)
        return CGPoint(x: landingX, y: clampedY)
    }

    private func startPerchApproach(to choice: PerchTarget,
                                    in screen: NSRect,
                                    placedByHuman: Bool = false) {
        let start = position
        let landing = choice.landing
        let distance = hypot(landing.x - start.x, landing.y - start.y)
        let arcLift = placedByHuman
            ? min(52.0, max(20.0, distance * 0.32))
            : min(90.0, max(38.0, distance * 0.16))
        let limit = originBounds(in: screen)
        let apexY = min(max(start.y, landing.y) + arcLift, limit.y.upperBound)
        let control = CGPoint(x: start.x + (landing.x - start.x) * 0.55, y: apexY)
        let duration = placedByHuman
            ? max(0.36, min(0.75, (distance / Self.flySpeed) * 1.15))
            : max(0.58, (distance / Self.flySpeed) * 1.18)

        if !placedByHuman || abs(landing.x - start.x) >= 6 {
            facingRight = landing.x >= start.x
        }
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
                                  brakingStarted: false,
                                  placedByHuman: placedByHuman)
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
            let wasHumanDrop = flight.placedByHuman
            perchFlight = nil
            nextPerchAllowedAt = now.addingTimeInterval(Double.random(in: 12...24))
            if wasHumanDrop { pendingFluffOnLanding = true }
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
        let brakingStart = flight.placedByHuman ? 0.55 : 0.72
        if !flight.brakingStarted, rawT >= brakingStart {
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
                let staySeconds: Double
                if flight.placedByHuman {
                    staySeconds = Double.random(in: 45...90)
                } else {
                    staySeconds = sim.mood == .sad
                        ? Double.random(in: 20...48)
                        : Double.random(in: 14...40)
                }
                activePerch = ActivePerch(
                    id: flight.perchID,
                    footX: flight.footX,
                    topY: flight.landing.y,
                    windowMinX: flight.windowMinX,
                    windowMaxX: flight.windowMaxX,
                    leaveAt: now.addingTimeInterval(staySeconds),
                    nextMicroActionAt: now.addingTimeInterval(Double.random(in: 3.2...7.5)),
                    microAction: nil
                )
                let wasHumanDrop = flight.placedByHuman
                perchFlight = nil
                enter(.perched)
                if wasHumanDrop, !sprites.fluff.isEmpty {
                    activePerch?.microAction = .fluffing
                    playFluffClip(now: now)
                }
            }
        }
    }

    private func tickPerched(now: Date, screen: NSRect) {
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

        if (restingMood != sim.mood || restingDrowsy != isDrowsy), perch.microAction == nil {
            playPerchedIdleClip()
        }

        // Handle in-progress perched micro-action (preening or happy chirping).
        if perch.microAction != nil {
            if animator.isFinished {
                perch.microAction = nil
                perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 4.5...9.5))
                activePerch = perch
                playPerchedIdleClip()
            } else {
                activePerch = perch
            }
            return
        }

        tickDrowsyZzz(now: now)

        // Voluntary departure once perch stay has elapsed.
        if now >= perch.leaveAt {
            startPerchTakeoff(startled: false, now: now, in: screen)
            return
        }

        // Schedule occasional organic micro-movements while perched (preening, chirping, or turning).
        if now >= perch.nextMicroActionAt {
            if isDrowsy {
                perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 4.5...8.5))
                activePerch = perch
                return
            }
            let roll = Double.random(in: 0...1)
            if roll < 0.34, !sprites.perchPreen.isEmpty {
                perch.microAction = .preening
                activePerch = perch
                playPreenClip()
            } else if roll >= 0.34, roll < 0.54, sim.mood == .happy, now >= nextChirpAt {
                perch.microAction = .chirping
                activePerch = perch
                startHappyFlourish(perched: true, now: now)
            } else if roll >= 0.54, roll < 0.66, sim.mood != .sad,
                      !sprites.fluff.isEmpty, now >= nextFluffAt {
                perch.microAction = .fluffing
                activePerch = perch
                playFluffClip(now: now)
            } else if roll >= 0.66, roll < 0.84 {
                facingRight.toggle()
                perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 3.2...7.5))
                activePerch = perch
            } else {
                perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 3.5...7.5))
                activePerch = perch
            }
        }
    }

    private func startPerchTakeoff(startled: Bool, now: Date, in screen: NSRect) {
        activePerch = nil
        perchFlight = nil
        perchFall = nil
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
                finishFallOnFloor(floorY: floorY, allowLandFallback: true)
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
                finishFallOnFloor(floorY: floorY, allowLandFallback: false)
                return
            }
            if fall.elapsedInPhase >= 0.24 {
                perchFall = nil
                startledUntil = now.addingTimeInterval(0.55)
                pendingFluffOnLanding = true
                flyTo(safeFloorTarget(in: screen))
            }
        }
    }

    private func finishFallOnFloor(floorY: Double, allowLandFallback: Bool) {
        position.y = floorY
        perchFall = nil
        if !sprites.fluff.isEmpty {
            playFluffReaction()
        } else if allowLandFallback, sprites.perchLand.count >= 2 {
            react(with: Clip(frames: Array(sprites.perchLand.dropFirst()), fps: 8, loops: false))
        } else {
            rest(for: Double.random(in: 2.5...5.0))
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

    // MARK: - Wary / Pre-Flee Tension

    private func becomeWary(by cursor: CGPoint, now: Date) -> Bool {
        let canBeWary = behaviour == .resting
            || behaviour == .perched
            || (behaviour == .walking && !running)
        guard canBeWary else { return false }
        let centre = bodyCentre
        let distance = hypot(centre.x - cursor.x, centre.y - cursor.y)
        guard distance >= Self.personalSpace, distance < Self.waryDistance else { return false }

        target = nil
        facingRight = cursor.x >= centre.x
        waryUntil = now.addingTimeInterval(Double.random(in: 1.2...2.2))
        enter(.wary)
        if now.timeIntervalSince(lastWaryAlertAt) >= 3.0 {
            lastWaryAlertAt = now
            onWaryAlert?()
        }
        return true
    }

    private func tickWary(now: Date, cursor: CGPoint, screen: NSRect) {
        // Keep watching the window underneath if she got worried while perched!
        if let perch = activePerch,
           Perches.validate(perchID: perch.id,
                            footX: perch.footX,
                            expectedTopY: perch.topY,
                            expectedMinX: perch.windowMinX,
                            expectedMaxX: perch.windowMaxX,
                            in: availablePerches) == nil {
            startPerchFall(now: now, in: screen)
            return
        }

        let centre = bodyCentre
        facingRight = cursor.x >= centre.x
        let distance = hypot(centre.x - cursor.x, centre.y - cursor.y)

        if distance > Self.waryCalmDistance {
            if activePerch != nil {
                enter(.perched)
            } else {
                enter(.resting)
            }
            return
        }

        if now >= waryUntil {
            if activePerch != nil {
                startPerchTakeoff(startled: true, now: now, in: screen)
            } else {
                escape(from: cursor, in: screen)
            }
        }
    }

    // MARK: - Flee & Autonomous Decisions

    /// Off she goes, whatever she happened to be doing.
    func flee(from point: CGPoint, in screen: NSRect) {
        interactionTarget = nil
        cursorIsWelcome = false
        pendingFluffOnLanding = false
        if behaviour == .perched || (behaviour == .wary && activePerch != nil) {
            startPerchTakeoff(startled: true, now: Date(), in: screen)
            return
        }
        clearPerchingState()
        escape(from: point, in: screen)
    }

    /// She takes off away from the cursor rather than merely stopping — a pet that
    /// freezes reads as broken, one that flees reads as alive.
    private func startled(by cursor: CGPoint, now: Date, in screen: NSRect) -> Bool {
        guard behaviour == .resting || behaviour == .walking
                || behaviour == .perched || behaviour == .wary else {
            return false
        }
        let centre = bodyCentre
        guard hypot(centre.x - cursor.x, centre.y - cursor.y) < Self.personalSpace else { return false }
        if behaviour == .perched || (behaviour == .wary && activePerch != nil) {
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
        // Drowsy before Deep Sleep: mostly stays put nodding off instead of fluttering about.
        if isDrowsy {
            let roll = Double.random(in: 0...1)
            if roll < 0.72 {
                rest(for: Double.random(in: 5...10), from: now)
                return
            }
            walkTo(x: nearbyX(in: screen))
            return
        }

        // Occasionally fly up and perch on a visible desktop window edge.
        if now >= nextPerchAllowedAt {
            let perchChance = sim.mood == .sad ? 0.10 : 0.28
            if Double.random(in: 0...1) < perchChance,
               let chosen = choosePerch(cursor: cursor, in: screen) {
                startPerchApproach(to: chosen, in: screen)
                return
            }
        }

        // Occasional ground preening (reuses perch_preen sprites, which share the floor anchor).
        if sim.mood != .sad, !sprites.perchPreen.isEmpty, now >= nextGroundPreenAt,
           Double.random(in: 0...1) < 0.20 {
            restingMicroAction = .preening
            nextGroundPreenAt = now.addingTimeInterval(Double.random(in: 18...40))
            playPreenClip()
            return
        }

        // Occasional spontaneous cheerful chirp or happy head-bob dance when happy.
        if sim.mood == .happy, now >= nextChirpAt, Double.random(in: 0...1) < 0.20 {
            restingMicroAction = .chirping
            startHappyFlourish(perched: false, now: now)
            return
        }

        // Occasional spontaneous feather fluff & shake on the floor.
        if sim.mood != .sad, !sprites.fluff.isEmpty, now >= nextFluffAt,
           Double.random(in: 0...1) < 0.14 {
            restingMicroAction = .fluffing
            playFluffClip(now: now)
            return
        }

        let roll = Double.random(in: 0...1)
        // Sad, she mostly stays put rather than flying about.
        if sim.mood == .sad, roll < 0.55 {
            rest(for: Double.random(in: 6...14), from: now)
            return
        }
        if roll < 0.55 {
            walkTo(x: nearbyX(in: screen))
        } else if roll < 0.8 {
            flyTo(CGPoint(x: edgeBiasedX(in: screen),
                          y: screen.minY + Double.random(in: 0...(screen.height * 0.45))))
        } else {
            rest(for: Double.random(in: 2...6), from: now)
        }
    }

    private func tickDrowsyZzz(now: Date) {
        guard isDrowsy else {
            nextDrowsyZzzAt = nil
            return
        }
        if let scheduled = nextDrowsyZzzAt {
            if now >= scheduled {
                nextDrowsyZzzAt = now.addingTimeInterval(Double.random(in: 6.5...12.5))
                onDrowsyZzz?()
            }
        } else {
            nextDrowsyZzzAt = now.addingTimeInterval(Double.random(in: 3.5...7.5))
        }
    }

    private func playPreenClip() {
        animator.play(Clip(frames: sprites.perchPreen, fps: 5.5, loops: false))
    }

    private func playWakeStretch() {
        let frames: [Sprite]
        if sprites.stretch.count >= 4 {
            // Hold the peak wing-and-leg stretch beat briefly before tucking back in.
            frames = [sprites.stretch[0], sprites.stretch[1],
                      sprites.stretch[2], sprites.stretch[2], sprites.stretch[2],
                      sprites.stretch[3]]
        } else {
            frames = sprites.stretch
        }
        react(with: Clip(frames: frames, fps: 5.5, loops: false))
    }

    private func makeFluffClip() -> Clip {
        let frames: [Sprite]
        if sprites.fluff.count >= 4 {
            // Puff up, alternate the two ruffled shake beats twice, then settle sleekly.
            frames = [sprites.fluff[0], sprites.fluff[1], sprites.fluff[2],
                      sprites.fluff[1], sprites.fluff[2], sprites.fluff[3]]
        } else {
            frames = sprites.fluff
        }
        return Clip(frames: frames, fps: 9.0, loops: false)
    }

    private func playFluffClip(now: Date) {
        nextFluffAt = now.addingTimeInterval(Double.random(in: 30...65))
        animator.play(makeFluffClip())
        onFluff?()
    }

    private func playFluffReaction() {
        react(with: makeFluffClip())
        onFluff?()
    }

    private func makeHeadbobClip(cycles: Int, perched: Bool) -> Clip {
        let rest = perched ? (sprites.perchIdle ?? sprites.idle) : sprites.idle
        let repeated = Array(repeating: sprites.headbob, count: max(1, cycles)).flatMap { $0 }
        return Clip(frames: repeated + [rest], fps: 10.0, loops: false)
    }

    private func startHappyFlourish(perched: Bool, now: Date) {
        nextChirpAt = now.addingTimeInterval(Double.random(in: 22...45))
        if !sprites.headbob.isEmpty, Double.random(in: 0...1) < 0.55 {
            animator.play(makeHeadbobClip(cycles: 2, perched: perched))
        } else {
            animator.play(makeChirpClip(perched: perched))
        }
        onChirp?()
    }

    private func makeChirpClip(perched: Bool) -> Clip {
        let rest = perched ? (sprites.perchIdle ?? sprites.idle) : sprites.idle
        guard sprites.petted.count >= 3 else {
            return Clip(frames: sprites.petted + [rest], fps: 8, loops: false)
        }
        return Clip(frames: [sprites.petted[0], sprites.petted[1], sprites.petted[2],
                             sprites.petted[1], rest],
                    fps: 8, loops: false)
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
            startledUntil = .distantPast
            if pendingFluffOnLanding {
                pendingFluffOnLanding = false
                if !sprites.fluff.isEmpty {
                    playFluffReaction()
                    return
                }
            }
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
        if next != .resting { restingMicroAction = nil }
        behaviour = next
        switch next {
        case .resting:
            playRestingClip()
            let restDuration = sim.mood == .sad
                ? Double.random(in: 6...14)
                : (isDrowsy ? Double.random(in: 5...10) : Double.random(in: 2...6))
            rest(for: restDuration)
        case .walking:
            animator.play(Clip(frames: Array(sprites.walk.prefix(3)), fps: 8, loops: true))
        case .flying, .perchingApproach:
            animator.play(Clip(frames: sprites.fly, fps: 12, loops: true))
        case .perched:
            activePerch?.microAction = nil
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
        case .wary:
            activePerch?.microAction = nil
            if !sprites.wary.isEmpty {
                animator.play(Clip(frames: sprites.wary, fps: 8, loops: true))
            } else {
                animator.play(.still(sprites.sad))
            }
        case .dragged:
            animator.play(Clip(frames: sprites.struggle, fps: 14, loops: true))
        case .sleeping:
            animator.play(.still(sprites.blink[2]))    // side-on, eyes shut, feet on the perch
        case .reacting:
            break
        }
    }

    private static func makeIdleClip(open: Sprite, blink: [Sprite], drowsy: Bool,
                                     drowsySeconds: Double, normalSeconds: Double) -> Clip {
        drowsy
            ? .drowsyBreathing(open, blink: blink, seconds: drowsySeconds)
            : .breathing(open, blink: blink, seconds: normalSeconds)
    }

    private func playIdleClip(open: Sprite, blink: [Sprite],
                              drowsyCadence: ClosedRange<Double>,
                              normalCadence: ClosedRange<Double>) {
        let drowsy = isDrowsy
        animator.play(Self.makeIdleClip(open: open, blink: blink, drowsy: drowsy,
                                        drowsySeconds: Double.random(in: drowsyCadence),
                                        normalSeconds: Double.random(in: normalCadence)))
        restingMood = sim.mood
        restingDrowsy = drowsy
    }

    private func playRestingClip() {
        let calm = sim.mood == .sad ? sprites.sad : sprites.idle
        playIdleClip(open: calm, blink: sprites.blink,
                     drowsyCadence: 2.8...4.0, normalCadence: 3.4...5.2)
    }

    private func playPerchedIdleClip() {
        let calm: Sprite = sim.mood == .sad
            ? sprites.sad
            : (sprites.perchIdle ?? sprites.idle)
        let blinkSeq = (sim.mood != .sad && !sprites.perchBlink.isEmpty)
            ? sprites.perchBlink
            : sprites.blink
        playIdleClip(open: calm, blink: blinkSeq,
                     drowsyCadence: 2.8...4.2, normalCadence: 3.2...5.8)
    }

    /// Stop, and stand there.
    private func rest(for seconds: Double, from now: Date = Date()) {
        running = false
        restingMicroAction = nil
        if behaviour != .resting { playRestingClip() }
        behaviour = .resting
        restUntil = now.addingTimeInterval(seconds)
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
        startledUntil = .distantPast
        interactionTarget = nil
        pendingFluffOnLanding = false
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

    /// Let go: if released near a visible window's top edge, glide onto it and keep the
    /// human company there; otherwise fly off into open air.
    func endDrag(screen: NSRect) {
        perchBeforeDrag = nil
        if let dropPerch = findDropPerch(in: screen) {
            // Welcome the hand that just placed her so she does not immediately bolt from
            // the cursor resting right where the drag ended.
            welcomeCursor()
            startPerchApproach(to: dropPerch, in: screen, placedByHuman: true)
            return
        }
        let limit = originBounds(in: screen)
        let leftEdge = limit.x.lowerBound + 20
        let rightEdge = max(leftEdge, limit.x.upperBound - 20)
        let away = abs(position.x - leftEdge) > abs(position.x - rightEdge) ? leftEdge : rightEdge
        let climb = min(max(position.y + Double.random(in: 40...120), limit.y.lowerBound),
                        limit.y.upperBound)
        pendingFluffOnLanding = true
        flyTo(CGPoint(x: away, y: climb))
    }

    /// A short clip that plays once and hands control back.
    func react(with clip: Clip) {
        restingMicroAction = nil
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
        if !sprites.headbob.isEmpty {
            react(with: makeHeadbobClip(cycles: 2, perched: false))
        } else {
            react(with: Clip(frames: sprites.petted + [sprites.idle], fps: 6, loops: false))
        }
    }

    /// The hand that has just fed her is welcome.
    func welcomeCursor() { cursorIsWelcome = true }
}

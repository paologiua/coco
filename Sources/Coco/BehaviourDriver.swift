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
    /// Fast mischievous scurry along a window's top edge toward a corner to gnaw on it.
    private static let perchRunSpeed = 95.0
    /// Casual brisk trot back inward onto the safe ledge after nibbling a corner.
    private static let perchReturnSpeed = 48.0
    /// Slight inward offset from the window corner bounding box so Coco's beak bites
    /// directly onto the rounded macOS window corner instead of empty air.
    private static let cornerBeakInset = 4.0
    /// Startled and on foot. Fast enough to read as alarm, slow enough to follow.
    private static let runSpeed = 105.0
    /// Walk-cycle cadence while running; see `enter(.walking)`.
    static let runFps = 16.0
    /// Chance that an autonomous floor stroll turns into a playful mini-hop when Coco is happy.
    static let happyHopChance = 0.30
    /// Vertical lift (in canvas pixels = 1 art pixel) applied on the walk cycle's two up-beats
    /// (`walk_2` and `walk_1`) during a happy mini-hop so her feet clear the floor cleanly.
    static let hopLiftPixels = 2.0
    private static let flySpeed = 150.0
    /// Agile burst speed used when darting after a tossed seed in mid-air.
    private static let fastFlySpeed = SeedCatchGame.chaseSpeed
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
            || airCatchFlourish != nil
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
    /// wait beside; the hoop is a moving target she chases; tossed seeds use an agile burst.
    enum InteractionStyle { case waitBeside, chase, chaseFast }

    private var target: CGPoint?
    var interactionStyle: InteractionStyle = .waitBeside
    var interactionTarget: CGPoint? {
        didSet { if interactionTarget == nil { hasArrivedBeside = false } }
    }
    /// True while a Seed Catch session is active and waiting for the human to toss a seed.
    /// Keeps Coco grounded, attentive to the cursor, and unstartled by the aiming hand.
    var isWatchingForToss = false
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
    /// Set during an occasional cheerful happy stroll: lifts the whole sprite on the
    /// walk cycle's two up-beats (`walk_2`, `walk_1`) for a playful mini-hop.
    private(set) var isHopping = false
    /// The mood the resting clip was built for. Mood changes while she is already
    /// resting have to be picked up, or she keeps the face she had when she sat down.
    private var restingMood: Mood?
    /// Whether the current resting/perched idle clip was built for drowsiness.
    private var restingDrowsy: Bool?

    private enum IdleMicroAction {
        case preening
        case chirping
        case fluffing
        case stretching
    }

    /// Short autonomous flourish played while resting on the floor (interruptible by cursor).
    private var restingMicroAction: IdleMicroAction?
    private var nextGroundPreenAt: Date = .distantPast
    private var nextChirpAt: Date = .distantPast
    private var nextFluffAt: Date = .distantPast
    private var nextFocusMicroActionAt: Date = .distantPast
    private var nextDrowsyZzzAt: Date?
    /// Set after a drag release or tumble recovery so Coco shakes her feathers on touchdown.
    private var pendingFluffOnLanding = false
    /// True while Coco is flying into view to celebrate the end of a Focus session.
    private var pendingFocusCelebration = false
    private var isFocusing: Bool { sim.isFocusing }

    // MARK: - Window Perching State

    private struct PerchFlight {
        enum Phase {
            case cruising
            case flaring
            case touchingDown
        }
        let perchID: UInt32
        let footX: Double
        let windowMinX: Double
        let windowMaxX: Double
        let start: CGPoint
        let control: CGPoint
        let landing: CGPoint
        let duration: Double
        var elapsed: Double
        var phase: Phase
        let placedByHuman: Bool
    }

    private struct CornerTarget {
        let edge: Perches.Edge
        let originX: Double
        let edgeX: Double
    }

    private enum CornerNibble {
        case walkingToCorner(CornerTarget)
        case nibbling(CornerTarget, elapsed: Double, nextChipAt: Double)
        case returning(returnOriginX: Double)

        var activeTarget: CornerTarget? {
            switch self {
            case .walkingToCorner(let target),
                 .nibbling(let target, _, _):
                return target
            case .returning:
                return nil
            }
        }
    }

    private struct ActivePerch {
        let id: UInt32
        var footX: Double
        let topY: Double
        var windowMinX: Double
        var windowMaxX: Double
        var leaveAt: Date
        var nextMicroActionAt: Date
        var microAction: IdleMicroAction?
        var cornerNibble: CornerNibble? = nil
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

    private struct AirCatchFlourish {
        let startPosition: CGPoint
        let forwardDrift: Double
        let liftHeight: Double
        let duration: Double
        var elapsed: Double
    }

    private var perchFlight: PerchFlight?
    private var activePerch: ActivePerch?
    private var perchDeparture: PerchDeparture?
    private var perchFall: PerchFall?
    private var airCatchFlourish: AirCatchFlourish?
    /// Saved across `beginDrag()` so a quick petting click on a perched bird returns her
    /// to her window edge instead of stranding her in mid-air.
    private var perchBeforeDrag: ActivePerch?
    /// Cooldown between awake window-perching visits so Coco mixes floor and window life naturally.
    private var nextPerchAllowedAt: Date = Date().addingTimeInterval(Double.random(in: 12...26))
    /// Cooldown between window-corner nibbling episodes while perched.
    private var nextCornerNibbleAt: Date = .distantPast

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
    /// Fires repeatedly while Coco furiously gnaws on a window corner (spawns flying chips).
    var onNibble: (() -> Void)?
    /// Fires when Coco arrives in view to celebrate the end of a Focus session (spawns `.note`).
    var onFocusCelebration: (() -> Void)?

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
        let perchNibble: [Sprite]
        let perchTakeoff: [Sprite]
        /// Slipping & tumbling when a perched window moves out from under her, then catching air.
        let fall: [Sprite]
        /// Worried / tense loop shown when the cursor approaches too close before she flees.
        let wary: [Sprite]
        /// Classic budgerigar animations: wake-up stretch, fluff & shake, happy head-bob dance.
        let stretch: [Sprite]
        let fluff: [Sprite]
        let headbob: [Sprite]
        /// Mid-air berry snap and happy chew frames (optional with aerial flare fallback).
        let airCatch: [Sprite]
        /// Legacy baked party-hat frames, kept as fallback when dynamic `hats` wardrobe is absent.
        let hatted: [String: Sprite]
        /// Dynamic hat wardrobe (`hat-anchors.json` + hat PNGs) composited over any pose.
        let hats: HatWardrobe?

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
             perchNibble: [Sprite] = [],
             perchTakeoff: [Sprite] = [],
             fall: [Sprite] = [],
             wary: [Sprite] = [],
             stretch: [Sprite] = [],
             fluff: [Sprite] = [],
             headbob: [Sprite] = [],
             airCatch: [Sprite] = [],
             hatted: [String: Sprite] = [:],
             hats: HatWardrobe? = nil) {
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
            self.perchNibble = perchNibble
            self.perchTakeoff = perchTakeoff
            self.fall = fall
            self.wary = wary
            self.stretch = stretch
            self.fluff = fluff
            self.headbob = headbob
            self.airCatch = airCatch
            self.hatted = hatted
            self.hats = hats
        }
    }

    init(sim: Simulation, sprites: SpriteSet, canvasSize: CGSize, scale: Double, start: CGPoint) {
        self.sim = sim
        self.sprites = sprites
        self.canvasSize = canvasSize
        self.scale = scale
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
        // She keeps her hat on while she sleeps (both automatic holiday hats and hats
        // selected from the menu). Dynamic compositing from `HatWardrobe` places any hat
        // using `hat-anchors.json`; legacy baked `_hat` twins stay as a fallback.
        guard let activeHat = sim.activeHat(on: Date()) else { return base }
        if let hats = sprites.hats {
            return hats.sprite(for: base, wearing: activeHat)
        }
        if activeHat == .party, let hatted = sprites.hatted[base.name] {
            return hatted
        }
        return base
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
    private func centreX(forOriginX originX: Double, facingRight: Bool) -> Double {
        let x = facingRight ? sprites.idle.drawnCentre.x : Double(Canvas.width) - sprites.idle.drawnCentre.x
        return originX + x * scale
    }

    /// Points from the window's bottom edge up to the line her feet stand on.
    var floorOffset: Double { Double(Canvas.floorMargin) * scale }

    var bodyCentre: CGPoint {
        let centre = sprites.idle.drawnCentre
        return CGPoint(x: centreX(forOriginX: position.x, facingRight: facingRight),
                       y: position.y - floorOffset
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
        let floor = floorOffset
        // Distance from the window's bottom edge up to her head and to her feet.
        let toHead = (stage - sky - box.minY) * scale
        let toFeet = (stage - sky - box.maxY) * scale
        let loX = screen.minX - box.minX * scale
        let hiX = max(loX, screen.maxX - box.maxX * scale)
        let loY = screen.minY - toFeet + floor
        let hiY = max(loY, screen.maxY - toHead + floor)
        return (loX...hiX, loY...hiY)
    }

    /// Just above her head, in stage pixels, for particles to rise from.
    /// A few pixels clear of the crown rather than level with it: once the alpha mask
    /// (and so `drawnBounds`) stopped being flipped, starting level with the crown put
    /// the marks over her face instead of above it.
    var emissionPoint: CGPoint {
        let box = sprites.idle.drawnBounds
        let head = box.maxX - box.width * 0.17
        let x = facingRight ? head : Double(Canvas.width) - head
        return CGPoint(x: x, y: Double(Canvas.particleHeadroom) + box.minY - 6)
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

    /// Right at Coco's beak while leaning over a window corner, in stage pixels.
    var nibbleSource: CGPoint {
        let beakX = nibbleBeakCanvasX
        let x = facingRight ? beakX : Double(Canvas.width) - beakX
        let y = Double(Canvas.particleHeadroom) + Double(Canvas.height - Canvas.floorMargin - 4)
        return CGPoint(x: x, y: y)
    }

    /// The band her body centre can actually be moved into on this screen.
    func reachableCentreX(in screen: NSRect) -> ClosedRange<Double> {
        let offset = bodyCentre.x - position.x
        let bounds = originBounds(in: screen).x
        return (bounds.lowerBound + offset)...(bounds.upperBound + offset)
    }

    /// Foot-anchored `position.y` when standing on the floor of `screen`.
    func floorY(in screen: NSRect) -> Double {
        max(Double(screen.minY), originBounds(in: screen).y.lowerBound)
    }

    /// Extra vertical lift applied to `displayPosition` during a happy mini-hop, synced
    /// to the walk cycle's two up-beats (`walk_2` and `walk_1`).
    var hopOffset: Double {
        guard behaviour == .walking, isHopping, sprites.walk.count == 4 else { return 0 }
        let name = animator.frame.name
        let isUpBeat = name == sprites.walk[2].name || name == sprites.walk[1].name
        return isUpBeat ? Self.hopLiftPixels * scale : 0
    }

    /// Where to actually put the window: simply where she is (plus any happy hop lift).
    var displayPosition: CGPoint {
        CGPoint(x: position.x.rounded(),
                y: (position.y - floorOffset + hopOffset).rounded())
    }

    // MARK: - Tick

    func tick(dt: Double, now: Date, cursor: CGPoint, screen: NSRect) {
        animator.advance(by: dt)

        // Priority 1: Dragged by the human.
        if behaviour == .dragged { return }

        // Priority 2: Startled escape recovery.
        if now < startledUntil {
            advanceTowardsTarget(dt: dt, speed: Self.flySpeed, screen: screen)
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
            pendingFocusCelebration = false
            nextDrowsyZzzAt = nil
            perchFlight = nil
            perchDeparture = nil
            perchFall = nil
            airCatchFlourish = nil

            // If she is already perched on a still-valid window edge, doze off right there!
            if let current = activePerch,
               let valid = Perches.validate(perchID: current.id,
                                            footX: current.footX,
                                            expectedTopY: current.topY,
                                            expectedMinX: current.windowMinX,
                                            expectedMaxX: current.windowMaxX,
                                            in: availablePerches) {
                snapToPerchRim(current)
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
                    $0.supportsFoot(centre, allowFullTopEdge: false) &&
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
                    advanceTowardsTarget(dt: dt, speed: Self.flySpeed, screen: screen)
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
            if isFocusing {
                nextFocusMicroActionAt = now.addingTimeInterval(Double.random(in: 30...65))
            }
            if !sprites.stretch.isEmpty {
                playWakeStretch()
            } else if activePerch != nil {
                enter(.perched)
            } else {
                enter(.resting)
            }
        }

        // Priority 4: Active user interaction (Food, Hoop, or Seed Catch).
        if let point = interactionTarget {
            pendingFluffOnLanding = false
            airCatchFlourish = nil
            clearPerchingState()
            let offset = CGPoint(x: bodyCentre.x - position.x, y: bodyCentre.y - position.y)
            let limit = originBounds(in: screen)
            // Keep feet on or above the visible floor (above the Dock) even when
            // `originBounds.y.lowerBound` dips below `screen.minY`.
            let minY = floorY(in: screen)
            let desired = CGPoint(
                x: min(max(point.x - offset.x, limit.x.lowerBound), limit.x.upperBound),
                y: min(max(point.y - offset.y, minY), max(minY, limit.y.upperBound)))
            if hasArrivedBeside {
                if hypot(bodyCentre.x - cursor.x, bodyCentre.y - cursor.y) <= Self.personalSpace {
                    return
                }
                hasArrivedBeside = false
            }
            if hypot(position.x - desired.x, position.y - desired.y) > 3 {
                target = desired
                if behaviour != .flying { enter(.flying) }
                let speed = interactionStyle == .chaseFast ? Self.fastFlySpeed : Self.flySpeed
                advanceTowardsTarget(dt: dt, speed: speed, screen: screen)
            } else {
                if interactionStyle == .waitBeside { hasArrivedBeside = true }
                stay(for: 1)
            }
            return
        }

        // Priority 5: Short reaction clip (eating, petted, celebrating, refusing, air catch).
        if behaviour == .reacting {
            if var flourish = airCatchFlourish {
                flourish.elapsed += dt
                let t = min(1.0, flourish.elapsed / flourish.duration)
                // Snappy upward victory swoop with slight forward coast, settling near the apex.
                let lift = sin(t * .pi * 0.72) * flourish.liftHeight
                let drift = (1.0 - (1.0 - t) * (1.0 - t)) * flourish.forwardDrift
                let limit = originBounds(in: screen)
                let minY = floorY(in: screen)
                position = CGPoint(
                    x: min(max(flourish.startPosition.x + drift, limit.x.lowerBound), limit.x.upperBound),
                    y: min(max(flourish.startPosition.y + lift, minY), max(minY, limit.y.upperBound)))
                airCatchFlourish = flourish
            }
            if animator.isFinished {
                airCatchFlourish = nil
                if let restore = facingBeforeReaction { facingRight = restore }
                facingBeforeReaction = nil
                if startPendingFocusCelebrationIfNeeded(in: screen) { return }
                if activePerch != nil {
                    resumePerchedAfterInterruption(now: now, in: screen, fallIfLost: false)
                } else {
                    enter(.resting)
                }
            }
            return
        }

        // Priority 5b: Attentive stance while waiting for the human to toss the next seed.
        if isWatchingForToss {
            pendingFluffOnLanding = false
            clearPerchingState()
            let limit = originBounds(in: screen)
            let floorY = max(Double(screen.minY), limit.y.lowerBound)
            if position.y > floorY + 6 {
                let landing = CGPoint(x: min(max(position.x, limit.x.lowerBound), limit.x.upperBound),
                                      y: floorY)
                target = landing
                if behaviour != .flying { enter(.flying) }
                advanceTowardsTarget(dt: dt, speed: Self.flySpeed, screen: screen)
            } else {
                position.y = floorY
                target = nil
                facingRight = Double(cursor.x) >= bodyCentre.x
                if behaviour != .resting { enter(.resting) }
                restUntil = now.addingTimeInterval(1)
            }
            return
        }

        // Priority 6: Cursor proximity — immediate startle (< personalSpace) or worried
        // anticipation (personalSpace ..< waryDistance) before bolting.
        // During Focus she still gets visibly startled/wary in place when the cursor comes
        // close, but stays loyally at her post instead of bolting across the screen.
        if cursorIsWelcome,
           hypot(bodyCentre.x - cursor.x, bodyCentre.y - cursor.y) > Self.waryCalmDistance {
            cursorIsWelcome = false
        }
        if !cursorIsWelcome, !pendingFocusCelebration {
            if isFocusing {
                if becomeWary(by: cursor, now: now, includePersonalSpace: true) { return }
            } else {
                if startled(by: cursor, now: now, in: screen) { return }
                if becomeWary(by: cursor, now: now) { return }
            }
        }

        // Priorities 7, 8: Perching lifecycle, wary tension, autonomous locomotion, and resting.
        switch behaviour {
        case .perchingApproach:
            advancePerchApproach(dt: dt, now: now, screen: screen)

        case .perched:
            tickPerched(dt: dt, now: now, screen: screen)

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
            advanceTowardsTarget(dt: dt, speed: base * speedFactor, screen: screen)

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
            if isFocusing {
                if !isAtFocusCorner(in: screen) {
                    settleForFocus(in: screen)
                } else if now >= nextFocusMicroActionAt,
                          let action = pickFocusMicroAction(now: now) {
                    restingMicroAction = action
                    playFocusMicroAction(action, now: now)
                }
                return
            }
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

    private func usablePerchCandidates(in screen: NSRect) -> [(perch: Perch, spans: [ClosedRange<Double>])] {
        availablePerches.compactMap { perch in
            let overlapsScreenX = perch.frame.maxX > screen.minX + 80
                && perch.frame.minX < screen.maxX - 80
            guard overlapsScreenX else { return nil }
            let spans = usableTopSpans(for: perch, in: screen)
            return spans.isEmpty ? nil : (perch, spans)
        }
    }

    private func choosePerch(cursor: CGPoint, in screen: NSRect) -> PerchTarget? {
        let candidates = usablePerchCandidates(in: screen)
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
            ? min(48.0, max(20.0, distance * 0.30))
            : min(92.0, max(42.0, distance * 0.18))
        let limit = originBounds(in: screen)
        let apexY = min(max(start.y, landing.y) + arcLift, limit.y.upperBound)
        // Bias the apex closer to the landing X so Coco arrives above the rim and drops
        // cleanly onto it instead of skimming horizontally across the titlebar.
        let control = CGPoint(x: start.x + (landing.x - start.x) * 0.72, y: apexY)
        let duration = placedByHuman
            ? max(0.36, min(0.72, distance / Self.flySpeed))
            : max(0.50, distance / (Self.flySpeed * 1.08))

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
                                  phase: .cruising,
                                  placedByHuman: placedByHuman)
        enter(.perchingApproach)
    }

    private static let perchFlareDuration = 0.22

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
            if isFocusing {
                settleForFocus(in: screen)
                return
            }
            if wasHumanDrop { pendingFluffOnLanding = true }
            flyTo(safeFloorTarget(in: screen))
            return
        }

        switch flight.phase {
        case .cruising, .flaring:
            flight.elapsed += dt
            let rawT = min(1.0, flight.elapsed / flight.duration)
            // Smooth ease-in-out during flight so she launches and brakes crisply onto the rim.
            let t = rawT * rawT * (3.0 - 2.0 * rawT)
            let u = 1.0 - t

            position = CGPoint(
                x: u * u * flight.start.x + 2 * u * t * flight.control.x + t * t * flight.landing.x,
                y: u * u * flight.start.y + 2 * u * t * flight.control.y + t * t * flight.landing.y
            )

            // Hold `fly` wingbeats until the final ~0.22s before touchdown, then flare wings
            // (`perch_land_0`) while dropping onto the exact rim point.
            let remaining = max(0, flight.duration - flight.elapsed)
            if flight.phase == .cruising, remaining <= Self.perchFlareDuration {
                flight.phase = .flaring
                if let flare = sprites.perchLand.first {
                    animator.play(.still(flare))
                }
            }

            if rawT >= 1.0 {
                position = flight.landing
                let settleFrames = Array(sprites.perchLand.dropFirst())
                if !settleFrames.isEmpty {
                    // Plant feet dead-stop on the rim: play the grounded settle frames without sliding.
                    flight.phase = .touchingDown
                    perchFlight = flight
                    animator.play(Clip(frames: settleFrames, fps: 10.0, loops: false))
                } else {
                    finishPerchLanding(flight: flight, now: now)
                }
            } else {
                perchFlight = flight
            }

        case .touchingDown:
            position = flight.landing
            if animator.isFinished {
                finishPerchLanding(flight: flight, now: now)
            }
        }
    }

    private func finishPerchLanding(flight: PerchFlight, now: Date) {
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

    /// Canvas X coordinate (facing right) of Coco's beak tip in the leaned-down nibble frames.
    /// In `perch_nibble_1..3` the forehead reaches `drawnBounds.maxX` while the beak tip sits
    /// ~8 px further back underneath it, so subtracting 8 aligns the beak right on the rounded corner.
    private var nibbleBeakCanvasX: Double {
        let activeFrames = sprites.perchNibble.count >= 2
            ? Array(sprites.perchNibble.dropFirst())
            : sprites.perchNibble
        if let maxX = activeFrames.map({ Double($0.drawnBounds.maxX) }).max() {
            return maxX - 8.0
        }
        return Double(sprites.idle.drawnBounds.maxX) - 8.0
    }

    /// Restores Coco cleanly onto the window top rim (cancelling any mid-nibble shake offset).
    private func snapToPerchRim(_ perch: ActivePerch) {
        if case .nibbling(let target, _, _) = perch.cornerNibble {
            position.x = target.originX
        }
        position.y = perch.topY
    }

    private func startCornerReturn(perch: inout ActivePerch, returnX: Double) {
        perch.microAction = nil
        perch.cornerNibble = .returning(returnOriginX: returnX)
        activePerch = perch
        behaviour = .perched
        facingRight = returnX >= position.x
        playWalkClip(fps: 9.0)
    }

    private func validateActivePerch(_ perch: ActivePerch, allowCornerEdge: Bool) -> Perch? {
        let activeTarget = perch.cornerNibble?.activeTarget
        guard let valid = Perches.validate(perchID: perch.id,
                                           footX: perch.footX,
                                           expectedTopY: perch.topY,
                                           expectedMinX: perch.windowMinX,
                                           expectedMaxX: perch.windowMaxX,
                                           pinnedEdge: activeTarget?.edge,
                                           allowFullTopEdge: allowCornerEdge,
                                           in: availablePerches) else {
            return nil
        }
        // While walking toward or nibbling a corner, ensure the path to the targeted corner
        // edge itself remains continuously unoccluded (an overlapping window moving onto the
        // corner invalidates the perch instead of letting Coco walk or bite behind it).
        if let target = activeTarget,
           !valid.isTopPathUnoccluded(from: perch.footX, to: target.edgeX) {
            return nil
        }
        return valid
    }

    private func resumePerchedAfterInterruption(now: Date = Date(), in screen: NSRect, fallIfLost: Bool) {
        guard var perch = activePerch else {
            enter(.resting)
            return
        }
        let hadCornerContext = perch.cornerNibble != nil
        guard let valid = validateActivePerch(perch, allowCornerEdge: hadCornerContext) else {
            if fallIfLost {
                startPerchFall(now: now, in: screen)
            } else {
                activePerch = nil
                enter(.resting)
            }
            return
        }
        snapToPerchRim(perch)
        if !hadCornerContext || valid.supportsFoot(perch.footX, allowFullTopEdge: false) {
            perch.cornerNibble = nil
            activePerch = perch
            enter(.perched)
            return
        }
        // Interrupted while near a corner outside the safe landing span: calmly walk back inward.
        let corner: Perches.Edge = perch.cornerNibble?.activeTarget?.edge
            ?? (perch.footX <= Double(valid.frame.midX) ? .left : .right)
        let returnX = safeReturnOriginX(for: valid, fromCorner: corner, in: screen)
        startCornerReturn(perch: &perch, returnX: returnX)
    }

    private func chooseNibbleCorner(for window: Perch,
                                    currentPerch: ActivePerch,
                                    in screen: NSRect) -> CornerTarget? {
        guard window.isApplicationWindow else { return nil }
        let boundsX = originBounds(in: screen).x
        let beakX = nibbleBeakCanvasX
        var candidates: [CornerTarget] = []

        for edge in Perches.Edge.allCases {
            let cornerEdgeX: Double
            let cornerOriginX: Double
            switch edge {
            case .right:
                cornerEdgeX = Double(window.frame.maxX) - Self.cornerBeakInset
                cornerOriginX = cornerEdgeX - beakX * scale
            case .left:
                cornerEdgeX = Double(window.frame.minX) + Self.cornerBeakInset
                cornerOriginX = cornerEdgeX - (Double(Canvas.width) - beakX) * scale
            }
            let cornerFootX = centreX(forOriginX: cornerOriginX, facingRight: edge == .right)

            // Keep Coco completely on screen without clamping her off the corner.
            guard boundsX.contains(cornerOriginX) else { continue }

            // Require one continuous unoccluded top-edge span from Coco's current spot to the corner.
            let spanStart = min(currentPerch.footX, min(cornerFootX, cornerEdgeX))
            let spanEnd = max(currentPerch.footX, max(cornerFootX, cornerEdgeX))
            guard window.isTopPathUnoccluded(from: spanStart, to: spanEnd) else { continue }

            guard abs(cornerOriginX - position.x) >= 12.0 else { continue }

            candidates.append(CornerTarget(edge: edge, originX: cornerOriginX, edgeX: cornerEdgeX))
        }

        return candidates.randomElement()
    }

    private func safeReturnOriginX(for window: Perch,
                                   fromCorner corner: Perches.Edge,
                                   in screen: NSRect) -> Double {
        let spans = usableTopSpans(for: window, in: screen)
        let activeSpans = spans.isEmpty ? window.exposedTopSpans : spans
        let targetFootX: Double
        if corner == .left, let span = activeSpans.min(by: { $0.lowerBound < $1.lowerBound }) {
            let inset = min(Double.random(in: 20...56), (span.upperBound - span.lowerBound) * 0.4)
            targetFootX = span.lowerBound + inset
        } else if corner == .right, let span = activeSpans.max(by: { $0.upperBound < $1.upperBound }) {
            let inset = min(Double.random(in: 20...56), (span.upperBound - span.lowerBound) * 0.4)
            targetFootX = span.upperBound - inset
        } else {
            targetFootX = Double(window.frame.midX)
        }
        let walkRight = corner == .left
        return perchLandingPoint(footX: targetFootX,
                                 topY: Double(window.frame.maxY),
                                 approachRight: walkRight,
                                 in: screen).x
    }

    private func makeCornerNibbleClip() -> Clip {
        let frames: [Sprite]
        if sprites.perchNibble.count >= 4 {
            // Lean down (0 -> 1), rapidly peck/gnaw the corner (2 <-> 3 for 5–8 cycles),
            // then lift cleanly back up (1 -> 0).
            let cycles = Int.random(in: 5...8)
            let chew = [sprites.perchNibble[2], sprites.perchNibble[3]]
            let repeated = Array(repeating: chew, count: cycles).flatMap { $0 }
            frames = [sprites.perchNibble[0], sprites.perchNibble[1]]
                + repeated
                + [sprites.perchNibble[1], sprites.perchNibble[0]]
        } else {
            frames = sprites.perchNibble
        }
        return Clip(frames: frames, fps: 10.0, loops: false)
    }

    /// Advances Coco one tick horizontally along the window's top rim toward `targetX`,
    /// returning `true` once she arrives.
    private func stepAlongPerchRim(to targetX: Double,
                                   speed: Double,
                                   perch: inout ActivePerch,
                                   dt: Double) -> Bool {
        let step = speed * dt
        let dx = targetX - position.x
        position.y = perch.topY
        if abs(dx) <= step {
            position.x = targetX
            perch.footX = bodyCentre.x
            return true
        }
        facingRight = dx >= 0
        position.x += (dx >= 0 ? 1.0 : -1.0) * step
        perch.footX = bodyCentre.x
        return false
    }

    private func finishCornerNibble(perch: inout ActivePerch, now: Date) {
        perch.cornerNibble = nil
        perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 4.5...9.5))
        nextCornerNibbleAt = now.addingTimeInterval(Double.random(in: 22...45))
        activePerch = perch
        playPerchedIdleClip()
    }

    private func advanceCornerNibble(perch: inout ActivePerch,
                                     window: Perch,
                                     dt: Double,
                                     now: Date,
                                     screen: NSRect) {
        guard let nibble = perch.cornerNibble else { return }

        switch nibble {
        case .walkingToCorner(let target):
            if stepAlongPerchRim(to: target.originX, speed: Self.perchRunSpeed, perch: &perch, dt: dt) {
                facingRight = (target.edge == .right)
                perch.footX = bodyCentre.x
                perch.cornerNibble = .nibbling(target, elapsed: 0, nextChipAt: 0.12)
                activePerch = perch
                animator.play(makeCornerNibbleClip())
            } else {
                activePerch = perch
            }

        case .nibbling(let target, let elapsed, let nextChipAt):
            let nextElapsed = elapsed + dt
            facingRight = (target.edge == .right)
            perch.footX = centreX(forOriginX: target.originX, facingRight: facingRight)

            if animator.isFinished {
                position.x = target.originX
                position.y = perch.topY
                let returnX = safeReturnOriginX(for: window, fromCorner: target.edge, in: screen)
                let onSafeSpan = window.supportsFoot(perch.footX, allowFullTopEdge: false)
                if !onSafeSpan || abs(returnX - position.x) > 8.0 {
                    startCornerReturn(perch: &perch, returnX: returnX)
                } else {
                    finishCornerNibble(perch: &perch, now: now)
                }
            } else {
                // Vigorous 2-3 px biting tug/shake while furiously gnawing the corner (clamped to screen).
                let boundsX = originBounds(in: screen).x
                let shakeX = sin(nextElapsed * 50.0) * 2.5
                let shakeY = -abs(sin(nextElapsed * 25.0)) * 2.0
                position.x = min(max(target.originX + shakeX, boundsX.lowerBound), boundsX.upperBound)
                position.y = perch.topY + shakeY
                var scheduledChip = nextChipAt
                if nextElapsed >= scheduledChip {
                    scheduledChip = nextElapsed + 0.22
                    onNibble?()
                }
                perch.cornerNibble = .nibbling(target, elapsed: nextElapsed, nextChipAt: scheduledChip)
                activePerch = perch
            }

        case .returning(let returnOriginX):
            if stepAlongPerchRim(to: returnOriginX, speed: Self.perchReturnSpeed, perch: &perch, dt: dt) {
                finishCornerNibble(perch: &perch, now: now)
            } else {
                activePerch = perch
            }
        }
    }

    private func tickPerched(dt: Double, now: Date, screen: NSRect) {
        guard var perch = activePerch else {
            enter(.resting)
            return
        }

        // Dynamic window monitoring: horizontal/vertical move, close, minimize, Space switch, or occlusion.
        guard let currentWindow = validateActivePerch(perch, allowCornerEdge: perch.cornerNibble != nil) else {
            startPerchFall(now: now, in: screen)
            return
        }

        // Handle in-progress walk-to-corner / corner-nibble / return sequence.
        if perch.cornerNibble != nil {
            advanceCornerNibble(perch: &perch, window: currentWindow, dt: dt, now: now, screen: screen)
            return
        }

        if (restingMood != sim.mood || restingDrowsy != isDrowsy), perch.microAction == nil {
            playPerchedIdleClip()
        }

        // Handle in-progress perched micro-action (preening, happy chirping, or fluffing).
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

        // During Focus, stay quietly perched with calm blinking and occasional cozy
        // in-place micro-actions (preen, stretch, fluff) — never departing, nibbling,
        // chirping, or randomly flipping direction.
        if isFocusing {
            if now >= nextFocusMicroActionAt, let action = pickFocusMicroAction(now: now) {
                perch.microAction = action
                activePerch = perch
                playFocusMicroAction(action, now: now)
            }
            return
        }

        // Voluntary departure once perch stay has elapsed.
        if now >= perch.leaveAt {
            startPerchTakeoff(startled: false, now: now, in: screen)
            return
        }

        // Schedule occasional organic micro-movements while perched (corner nibbling, preening,
        // chirping, fluffing, or turning).
        if now >= perch.nextMicroActionAt {
            if isDrowsy {
                perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 4.5...8.5))
                activePerch = perch
                return
            }
            // Occasionally sprint over to a clear window corner and gnaw on it (even — and
            // especially — when grumpy or sad, out of spite or restlessness!).
            let nibbleChance = (sim.mood == .sad || sim.mood == .meh) ? 0.55 : 0.45
            if !sprites.perchNibble.isEmpty,
               now >= nextCornerNibbleAt,
               perch.leaveAt.timeIntervalSince(now) >= 4.0,
               Double.random(in: 0...1) < nibbleChance,
               let cornerTarget = chooseNibbleCorner(for: currentWindow, currentPerch: perch, in: screen) {
                nextCornerNibbleAt = now.addingTimeInterval(Double.random(in: 22...45))
                // Refresh window edge snapshot at commit time so a prior single-edge resize
                // does not trigger a false fall when pinning this corner edge.
                perch.windowMinX = Double(currentWindow.frame.minX)
                perch.windowMaxX = Double(currentWindow.frame.maxX)
                perch.cornerNibble = .walkingToCorner(cornerTarget)
                activePerch = perch
                facingRight = cornerTarget.originX >= position.x
                playWalkClip(fps: 14.0)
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

    private func startPerchTakeoff(startled: Bool, now: Date, in screen: NSRect,
                                   destination customDestination: CGPoint? = nil) {
        activePerch = nil
        perchFlight = nil
        perchFall = nil
        nextPerchAllowedAt = now.addingTimeInterval(Double.random(in: 25...65))

        let destination: CGPoint
        if let customDestination {
            destination = customDestination
        } else if startled {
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
                if sprites.fall.count >= 8 {
                    let dropFrames = Array(sprites.fall[1...5])
                    animator.play(Clip(frames: dropFrames, fps: 10, loops: true))
                } else if sprites.fall.count >= 3 {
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
                if sprites.fall.count >= 8 {
                    let catchFrames = [sprites.fall[6], sprites.fall[7]]
                    animator.play(Clip(frames: catchFrames, fps: 8.5, loops: false))
                } else if let catchFrame = sprites.fall.last {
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
                if isFocusing {
                    settleForFocus(in: screen)
                } else {
                    startledUntil = now.addingTimeInterval(0.55)
                    pendingFluffOnLanding = true
                    flyTo(safeFloorTarget(in: screen))
                }
            }
        }
    }

    private func finishFallOnFloor(floorY: Double, allowLandFallback: Bool) {
        position.y = floorY
        perchFall = nil
        if isFocusing {
            enter(.resting)
        } else if !sprites.fluff.isEmpty {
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

    private func becomeWary(by cursor: CGPoint, now: Date,
                            includePersonalSpace: Bool = false) -> Bool {
        let canBeWary = behaviour == .resting
            || behaviour == .perched
            || (behaviour == .walking && !running)
        guard canBeWary else { return false }
        let centre = bodyCentre
        let distance = hypot(centre.x - cursor.x, centre.y - cursor.y)
        let lowerBound = includePersonalSpace ? 0.0 : Self.personalSpace
        guard distance >= lowerBound, distance < Self.waryDistance else { return false }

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
           validateActivePerch(perch, allowCornerEdge: perch.cornerNibble != nil) == nil {
            startPerchFall(now: now, in: screen)
            return
        }

        let centre = bodyCentre
        facingRight = cursor.x >= centre.x
        let distance = hypot(centre.x - cursor.x, centre.y - cursor.y)

        if distance > Self.waryCalmDistance {
            if activePerch != nil {
                resumePerchedAfterInterruption(now: now, in: screen, fallIfLost: true)
            } else {
                enter(.resting)
            }
            return
        }

        if now >= waryUntil {
            // In Focus mode Coco stays tense at her post when startled instead of bolting.
            guard !isFocusing else { return }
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
        isWatchingForToss = false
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
            let hop = sim.mood == .happy && !isDrowsy && !isFocusing
                && Double.random(in: 0...1) < Self.happyHopChance
            walkTo(x: nearbyX(in: screen), hopping: hop)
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
        let frames: [Sprite]
        if sprites.perchPreen.count >= 4 {
            frames = [sprites.perchPreen[0], sprites.perchPreen[1],
                      sprites.perchPreen[2], sprites.perchPreen[1],
                      sprites.perchPreen[2], sprites.perchPreen[1],
                      sprites.perchPreen[0], sprites.perchPreen[3]]
        } else {
            frames = sprites.perchPreen
        }
        animator.play(Clip(frames: frames, fps: 6.5, loops: false))
    }

    private func makeStretchClip() -> Clip {
        let frames: [Sprite]
        if sprites.stretch.count >= 4 {
            // Hold the peak wing-and-leg stretch beat briefly before tucking back in.
            frames = [sprites.stretch[0], sprites.stretch[1],
                      sprites.stretch[2], sprites.stretch[2], sprites.stretch[2],
                      sprites.stretch[3]]
        } else {
            frames = sprites.stretch
        }
        return Clip(frames: frames, fps: 5.5, loops: false)
    }

    private func playWakeStretch() {
        react(with: makeStretchClip())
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

    private func advanceTowardsTarget(dt: Double, speed: Double, screen: NSRect) {
        guard let target else { enter(.resting); return }
        let dx = target.x - position.x, dy = target.y - position.y
        let distance = hypot(dx, dy)
        if distance < speed * dt {
            position = target
            self.target = nil
            startledUntil = .distantPast
            if pendingFocusCelebration {
                pendingFocusCelebration = false
                facingRight = bodyCentre.x < screen.midX
                celebrateFocus()
                return
            }
            if isFocusing, interactionTarget == nil, sim.sleep == .awake {
                facingRight = position.x < screen.midX
                enter(.resting)
                return
            }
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
        if next != .walking {
            running = false
            isHopping = false
        }
        if next != .resting { restingMicroAction = nil }
        if next != .reacting { airCatchFlourish = nil }
        behaviour = next
        switch next {
        case .resting:
            playRestingClip()
            let restDuration = sim.mood == .sad
                ? Double.random(in: 6...14)
                : (isDrowsy ? Double.random(in: 5...10) : Double.random(in: 2...6))
            rest(for: restDuration)
        case .walking:
            // Running covers three times the ground of a walk (105 vs 34 pt/s); at the
            // walking cadence her feet skated. Double-time legs read as a scamper
            // without turning four frames into a blur.
            playWalkClip(fps: running ? Self.runFps : 8.0)
        case .flying, .perchingApproach:
            animator.play(Clip(frames: sprites.fly, fps: 12, loops: true))
        case .perched:
            activePerch?.microAction = nil
            activePerch?.cornerNibble = nil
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
            if let perch = activePerch { snapToPerchRim(perch) }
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

    /// All four frames, in the order 0-2-3-1: feet planted, back foot peeling off,
    /// front foot lifting, front foot reaching forward, then planted again. Every frame
    /// differs from the one before it; 1 and 3 are both "front foot up", so any order
    /// that puts them side by side reads as a repeated frame.
    /// The old art closed its cycle on a fourth frame that rocked her backwards, so
    /// only three were played; with the new art that dropped a step from the stride.
    static let walkOrder = [0, 2, 3, 1]

    private func playWalkClip(fps: Double = 8.0) {
        let frames = sprites.walk.count == 4
            ? Self.walkOrder.map { sprites.walk[$0] }
            : sprites.walk
        animator.play(Clip(frames: frames, fps: fps, loops: true))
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
        isHopping = false
        restingMicroAction = nil
        if behaviour != .resting { playRestingClip() }
        behaviour = .resting
        restUntil = now.addingTimeInterval(seconds)
    }

    private func walkTo(x: Double, hopping: Bool = false) {
        isHopping = hopping && !running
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
        isWatchingForToss = false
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
            // drawnBounds runs top-down, so the gap under her feet is height - maxY.
            y: bird.minY + floorOffset
               - (Double(Canvas.height) - sprites.idle.drawnBounds.maxY) * scale)
    }

    /// Let go: if released near a visible window's top edge, glide onto it and keep the
    /// human company there; otherwise fly off into open air (or to a quiet corner during Focus).
    func endDrag(screen: NSRect) {
        perchBeforeDrag = nil
        if startPendingFocusCelebrationIfNeeded(in: screen) { return }
        if let dropPerch = findDropPerch(in: screen) {
            // Welcome the hand that just placed her so she does not immediately bolt from
            // the cursor resting right where the drag ended.
            welcomeCursor()
            startPerchApproach(to: dropPerch, in: screen, placedByHuman: true)
            return
        }
        if isFocusing {
            flyTo(focusCornerTarget(in: screen))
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
        airCatchFlourish = nil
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

    /// Triumphant mid-air catch flourish: snaps the berry with open beak on an upward
    /// swoop, chews twice with happy squinted eyes, and glides down for the next toss.
    func celebrateAirCatch() {
        perchBeforeDrag = nil
        let duration: Double
        let frames: [Sprite]
        if sprites.airCatch.count >= 4 {
            duration = 0.68
            frames = [sprites.airCatch[0], sprites.airCatch[0],
                      sprites.airCatch[1],
                      sprites.airCatch[2], sprites.airCatch[3],
                      sprites.airCatch[2], sprites.airCatch[3]]
        } else if let flare = sprites.perchLand.first, sprites.fly.count >= 4 {
            duration = 0.48
            frames = [flare, flare,
                      sprites.fly[2], sprites.fly[3], sprites.fly[0],
                      sprites.fly[2], sprites.fly[3], sprites.fly[1]]
        } else {
            duration = 0.48
            frames = sprites.fly + sprites.fly
        }
        react(with: Clip(frames: frames,
                         fps: Double(frames.count) / duration,
                         loops: false))
        airCatchFlourish = AirCatchFlourish(startPosition: position,
                                            forwardDrift: (facingRight ? 1.0 : -1.0) * 16.0,
                                            liftHeight: 28.0,
                                            duration: duration,
                                            elapsed: 0)
    }

    /// Being petted: eyes closing and scrunching, twice, then opening.
    func acceptPetting() {
        // Restore perch context if she was petted while sitting on a window edge.
        if let saved = perchBeforeDrag {
            snapToPerchRim(saved)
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
        isWatchingForToss = false
        if startPendingFocusCelebrationIfNeeded(in: screen) {
            perchBeforeDrag = nil
            return
        }
        if let saved = perchBeforeDrag,
           validateActivePerch(saved, allowCornerEdge: saved.cornerNibble != nil) != nil {
            activePerch = saved
            perchBeforeDrag = nil
            resumePerchedAfterInterruption(in: screen, fallIfLost: false)
            return
        }
        perchBeforeDrag = nil
        if isFocusing {
            settleForFocus(in: screen)
            return
        }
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

    /// Pleased with herself — after a game or Focus session she has just finished.
    func celebrate(cycles: Int = 2) {
        perchBeforeDrag = nil
        if !sprites.headbob.isEmpty {
            react(with: makeHeadbobClip(cycles: cycles, perched: false))
        } else {
            react(with: Clip(frames: sprites.petted + [sprites.idle], fps: 6, loops: false))
        }
    }

    // MARK: - Focus Companion

    /// Settle Coco quietly onto a window edge or bottom screen corner for a Focus session.
    func beginFocus(now: Date, in screen: NSRect) {
        pendingFocusCelebration = false
        interactionTarget = nil
        isWatchingForToss = false
        startledUntil = .distantPast
        pendingFluffOnLanding = false
        nextFocusMicroActionAt = now.addingTimeInterval(Double.random(in: 25...55))
        if behaviour == .dragged || sim.sleep != .awake { return }

        if let perch = activePerch,
           validateActivePerch(perch, allowCornerEdge: perch.cornerNibble != nil) != nil {
            resumePerchedAfterInterruption(now: now, in: screen, fallIfLost: false)
            return
        }
        if behaviour == .perchingApproach, let flight = perchFlight,
           Perches.validate(perchID: flight.perchID,
                            footX: flight.footX,
                            expectedTopY: flight.landing.y,
                            in: availablePerches) != nil {
            return
        }
        settleForFocus(in: screen)
    }

    /// Resume normal autonomous behaviour after Focus is stopped early.
    func cancelFocus(now: Date = Date()) {
        pendingFocusCelebration = false
        if var perch = activePerch {
            perch.leaveAt = now.addingTimeInterval(Double.random(in: 10...28))
            perch.nextMicroActionAt = now.addingTimeInterval(Double.random(in: 3.2...7.5))
            activePerch = perch
        } else if behaviour == .resting {
            restUntil = now.addingTimeInterval(Double.random(in: 2...5))
        }
    }

    /// Fly into view and celebrate with musical notes to signal a Focus break without popups.
    func completeFocus(now: Date, in screen: NSRect) {
        guard sim.sleep == .awake else {
            pendingFocusCelebration = false
            return
        }
        pendingFocusCelebration = true
        interactionTarget = nil
        isWatchingForToss = false
        startledUntil = .distantPast
        pendingFluffOnLanding = false
        if behaviour == .dragged { return }

        let destination = focusCelebrationTarget(in: screen)
        if behaviour == .perched || (behaviour == .wary && activePerch != nil) {
            startPerchTakeoff(startled: false, now: now, in: screen, destination: destination)
        } else {
            clearPerchingState()
            flyTo(destination)
        }
    }

    private func startPendingFocusCelebrationIfNeeded(in screen: NSRect) -> Bool {
        guard pendingFocusCelebration else { return false }
        clearPerchingState()
        flyTo(focusCelebrationTarget(in: screen))
        return true
    }

    private func settleForFocus(in screen: NSRect) {
        clearPerchingState()
        if let choice = chooseFocusPerch(in: screen) {
            startPerchApproach(to: choice, in: screen, placedByHuman: false)
            return
        }
        let corner = focusCornerTarget(in: screen)
        if hypot(position.x - corner.x, position.y - corner.y) <= 18 {
            position = corner
            facingRight = position.x < screen.midX
            enter(.resting)
        } else if abs(position.y - corner.y) <= 10, abs(position.x - corner.x) < 260 {
            walkTo(x: corner.x)
        } else {
            flyTo(corner)
        }
    }

    private func chooseFocusPerch(in screen: NSRect) -> PerchTarget? {
        let candidates = usablePerchCandidates(in: screen)
        guard !candidates.isEmpty else { return nil }

        // Prefer the frontmost usable window and perch near the outer edge of its widest
        // exposed span so Coco stays out of the central work area.
        let chosen = candidates[0]
        guard let span = chosen.spans.max(by: {
            ($0.upperBound - $0.lowerBound) < ($1.upperBound - $1.lowerBound)
        }) else { return nil }

        let inset = min(28.0, (span.upperBound - span.lowerBound) * 0.25)
        let leftSpot = span.lowerBound + inset
        let rightSpot = span.upperBound - inset
        let footX = abs(leftSpot - screen.midX) >= abs(rightSpot - screen.midX) ? leftSpot : rightSpot
        let landingY = Double(chosen.perch.frame.maxY)
        let approachRight = footX >= bodyCentre.x
        let landing = perchLandingPoint(footX: footX, topY: landingY,
                                        approachRight: approachRight, in: screen)
        return PerchTarget(perch: chosen.perch, footX: footX, landing: landing)
    }

    private func focusCornerPositions(in screen: NSRect) -> (left: CGPoint, right: CGPoint) {
        let limit = originBounds(in: screen)
        let floorY = max(screen.minY, limit.y.lowerBound)
        let leftX = min(limit.x.lowerBound + 12, limit.x.upperBound)
        let rightX = max(limit.x.upperBound - 12, limit.x.lowerBound)
        return (CGPoint(x: leftX, y: floorY), CGPoint(x: rightX, y: floorY))
    }

    private func focusCornerTarget(in screen: NSRect) -> CGPoint {
        let corners = focusCornerPositions(in: screen)
        let distLeft = abs(position.x - corners.left.x)
        let distRight = abs(position.x - corners.right.x)
        return distLeft <= distRight ? corners.left : corners.right
    }

    private func isAtFocusCorner(in screen: NSRect) -> Bool {
        let corners = focusCornerPositions(in: screen)
        let nearLeft = hypot(position.x - corners.left.x, position.y - corners.left.y) <= 24
        let nearRight = hypot(position.x - corners.right.x, position.y - corners.right.y) <= 24
        return nearLeft || nearRight
    }

    private func focusCelebrationTarget(in screen: NSRect) -> CGPoint {
        let limit = originBounds(in: screen)
        let floorY = max(screen.minY + 12, limit.y.lowerBound)
        let centreOffset = bodyCentre.x - position.x
        let midOriginX = screen.midX - centreOffset
        var destX = min(max(midOriginX + Double.random(in: -65...65), limit.x.lowerBound), limit.x.upperBound)
        // Ensure a noticeable flight into view even if she was already near bottom-centre.
        if hypot(destX - position.x, floorY - position.y) < 85 {
            let midpoint = (limit.x.lowerBound + limit.x.upperBound) / 2
            let shift = position.x < midpoint ? 150.0 : -150.0
            destX = min(max(position.x + shift, limit.x.lowerBound), limit.x.upperBound)
        }
        return CGPoint(x: destX, y: floorY)
    }

    private func pickFocusMicroAction(now: Date) -> IdleMicroAction? {
        nextFocusMicroActionAt = now.addingTimeInterval(Double.random(in: 35...75))
        guard !isDrowsy else { return nil }
        var pool: [(action: IdleMicroAction, weight: Double)] = []
        if !sprites.perchPreen.isEmpty { pool.append((.preening, 0.45)) }
        if !sprites.stretch.isEmpty { pool.append((.stretching, 0.35)) }
        if !sprites.fluff.isEmpty, sim.mood != .sad, now >= nextFluffAt { pool.append((.fluffing, 0.20)) }
        let total = pool.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var roll = Double.random(in: 0..<total)
        for entry in pool {
            if roll < entry.weight { return entry.action }
            roll -= entry.weight
        }
        return pool.last?.action
    }

    private func playFocusMicroAction(_ action: IdleMicroAction, now: Date) {
        switch action {
        case .preening:
            playPreenClip()
        case .stretching:
            animator.play(makeStretchClip())
        case .fluffing:
            playFluffClip(now: now)
        case .chirping:
            break
        }
    }

    private func celebrateFocus() {
        celebrate(cycles: 3)
        onFocusCelebration?()
    }

    /// Orient Coco horizontally toward a screen x-coordinate (e.g. a fallen berry to peck).
    func face(toward x: Double) { facingRight = x >= bodyCentre.x }

    /// Snap Coco's feet squarely onto the visible floor before playing a grounded reaction.
    func snapToFloor(in screen: NSRect) { position.y = floorY(in: screen) }

    /// The hand that has just fed her is welcome.
    func welcomeCursor() { cursorIsWelcome = true }
}

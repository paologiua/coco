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
    private static let dockBeakInset = 14.0
    /// Startled and on foot. Fast enough to read as alarm, slow enough to follow.
    private static let runSpeed = 105.0
    /// Walk-cycle cadence while running; see `transition(to:)`.
    static let runFps = 16.0
    /// Chance that a stroll turns into a playful mini-hop when Coco is happy.
    static let happyHopChance = 0.30
    /// Vertical lift (in canvas pixels = 1 art pixel) applied on the walk cycle's two up-beats
    /// (`walk_2` and `walk_1`) during a happy mini-hop so her feet clear the floor cleanly.
    static let hopLiftPixels = 2.0
    /// Startled, how often she runs for it rather than flying, if there is room.
    private static let runChance = 0.4
    /// How often she strolls along a ledge when she looks for something to do there.
    private static let rimStrollChance = 0.35
    private static let flySpeed = 150.0
    /// Brisk swoop speed used when flying in from off-screen to catch up after a Space switch.
    private static let spaceEntrySpeed = 235.0
    /// Agile burst speed used when darting after a tossed seed in mid-air.
    private static let fastFlySpeed = SeedCatchGame.chaseSpeed
    /// How close the cursor may come before she startles, and — the same distance,
    /// deliberately — how near the offered food may be before she stops chasing it and
    /// waits. A click outside it does not feed her, so holding further out than this
    /// would leave a band where she looks reachable and silently is not.
    static let personalSpace = 110.0
    /// Reduced personal space when Coco craves affection so she tolerates closer approach.
    static let affectionatePersonalSpace = 75.0
    /// Outer proximity band where Coco gets visibly worried about the approaching cursor
    /// before bolting at `personalSpace` (or after lingering too long).
    static let waryDistance = 210.0
    static let affectionateWaryDistance = 155.0
    /// Hysteresis threshold so backing the cursor away calmly relaxes her without flickering.
    static let waryCalmDistance = 225.0
    static let affectionateWaryCalmDistance = 170.0
    /// Energy threshold below which awake Coco shows pre-sleep drowsiness (heavy blinks,
    /// sporadic Zzz, calmer wandering) before Deep Sleep triggers at `Simulation.deepSleepBelow`.
    static let drowsyBelow = 30.0
    /// How long she stays on a ledge she chose herself.
    static let perchStay = 16.0...38.0
    /// And on the ground. Shorter, because she finishes what she is doing there before leaving.
    static let groundStay = 13.0...30.0
    /// How long she pauses in mid-air.
    static let hoverStay = 14.0...26.0
    /// Lowest above the ground, or the Dock, that she may pause in mid-air. Any lower and it
    /// reads as failing to reach the ground.
    static let hoverHeight = 120.0
    /// Where she goes next: this often a ledge or the ground, otherwise up in the air. With the
    /// two stays above, it is also about how her time divides.
    static let standingShare = 0.6
    /// Of those, how often it is down at the bottom, on the Dock or the ground, rather than on
    /// a window. Always, if there is no window.
    static let bottomShare = 0.35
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
    private let dyed = DyedSprites()
    private let canvasSize: CGSize
    /// Points per stage pixel — needed to find her body's centre, which is not the
    /// window's centre: the window is taller than she is, to leave room for particles.
    private let scale: Double

    /// Monotonic simulation clock (seconds of live ticked time). Drives every timer and
    /// cooldown inside the behaviour FSM so pausing the loop during standby, screen lock,
    /// or hiding automatically freezes every behaviour timer without wall-clock jumps.
    private(set) var simTime: Double = 0

    /// Accumulated fractionally and rounded only at display: NSWindow snaps origins to
    /// whole points, so a slow walk stored as Int would never move at all.
    private(set) var position: CGPoint
    private(set) var facingRight = true

    // MARK: - Typed Internal FSM

    private enum WalkMode {
        case stroll
        case hop
        case run
    }

    private enum IdleMicroAction {
        case preening
        case chirping
        case fluffing
        case stretching
        case foraging
        case dancing
    }

    private struct RestingContext {
        var restUntil: Double
        var microAction: IdleMicroAction?
        var mood: Mood
        var drowsy: Bool
    }

    private struct WalkingContext {
        var target: CGPoint
        var mode: WalkMode
    }

    private struct FlyingContext {
        var target: CGPoint
        var startledUntil: Double?
        var forFocusCelebration: Bool
    }

    private struct PerchFlight {
        enum Phase {
            case cruising
            case flaring
            case touchingDown
        }
        let perchID: UInt32
        let footX: Double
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

    /// What takes her along the top edge she is perched on.
    private enum RimAction {
        case walking(toOriginX: Double, mode: WalkMode)
        case walkingToCorner(CornerTarget)
        case nibbling(CornerTarget, elapsed: Double, nextChipAt: Double)
        case returning(returnOriginX: Double)

        var activeTarget: CornerTarget? {
            switch self {
            case .walkingToCorner(let target),
                 .nibbling(let target, _, _):
                return target
            case .returning, .walking:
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
        var leaveAt: Double
        var nextMicroActionAt: Double
        var microAction: IdleMicroAction?
        var rimAction: RimAction? = nil
        var mood: Mood
        var drowsy: Bool
    }

    private struct PerchDeparture {
        let destination: CGPoint
        let startPosition: CGPoint
        let liftHeight: Double
        let duration: Double
        var elapsed: Double
        let startled: Bool
        let forFocusCelebration: Bool
        /// Another ledge to go straight to.
        let nextLedge: PerchTarget?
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

    private struct WaryContext {
        var waryUntil: Double
        var perch: ActivePerch?
    }

    private struct SleepingContext {
        var landing: CGPoint?
        var perch: Perch?
        var arrived: Bool
    }

    private struct DraggedContext {
        /// Saved across `beginDrag()` so a quick petting click on a perched bird returns her
        /// to her window edge instead of stranding her in mid-air.
        var perchBeforeDrag: ActivePerch?
        /// Likewise for a click on her while she sleeps: she goes on sleeping where she was.
        var sleepBeforeDrag: SleepingContext?
        /// The hand has moved her, or has held her long enough. Until then the press may still be a pet.
        var isCarried = false
    }

    private struct AirCatchFlourish {
        let startPosition: CGPoint
        let forwardDrift: Double
        let liftHeight: Double
        let duration: Double
        var elapsed: Double
    }

    private struct ReactingContext {
        var restoreFacing: Bool?
        var perch: ActivePerch?
        var airCatch: AirCatchFlourish?
    }

    private struct SpaceEntryPerch {
        let id: UInt32
        let footX: Double
    }

    private struct SpaceEntryFlight {
        enum Phase {
            case gliding
            case flaring
            case touchingDown
        }
        let start: CGPoint
        let control: CGPoint
        let landing: CGPoint
        let duration: Double
        var elapsed: Double
        var phase: Phase
        let targetPerch: SpaceEntryPerch?
    }

    private enum State {
        case resting(RestingContext)
        case walking(WalkingContext)
        case flying(FlyingContext)
        case spaceEntry(SpaceEntryFlight)
        case perchingApproach(PerchFlight)
        case perched(ActivePerch)
        case perchTakeoff(PerchDeparture)
        case falling(PerchFall)
        case wary(WaryContext)
        case sleeping(SleepingContext)
        case dragged(DraggedContext)
        case reacting(ReactingContext)
    }

    private var state: State

    /// Public coarse behaviour derived directly from the typed internal state machine.
    var behaviour: Behaviour {
        switch state {
        case .resting:             return .resting
        case .walking:             return .walking
        case .flying:              return .flying
        case .spaceEntry(let f):   return f.targetPerch != nil ? .perchingApproach : .flying
        case .perchingApproach:    return .perchingApproach
        case .perched:             return .perched
        case .perchTakeoff:        return .perchTakeoff
        case .falling:             return .falling
        case .wary:                return .wary
        case .sleeping(let ctx):   return ctx.arrived ? .sleeping : .flying
        case .dragged:             return .dragged
        case .reacting:            return .reacting
        }
    }

    /// True whenever Coco is spending wingbeat effort in the air.
    var isAirborne: Bool {
        switch state {
        case .flying, .perchingApproach, .perchTakeoff, .falling:
            return true
        case .spaceEntry(let flight):
            return flight.phase != .touchingDown
        case .sleeping(let ctx):
            return !ctx.arrived
        case .reacting(let ctx):
            return ctx.airCatch != nil
        default:
            return false
        }
    }

    /// True during an occasional cheerful happy stroll that lifts the sprite on walk up-beats.
    var isHopping: Bool {
        switch state {
        case .walking(let ctx): return ctx.mode == .hop
        case .perched(let perch):
            if case .walking(_, .hop) = perch.rimAction { return true }
            return false
        default: return false
        }
    }

    /// Scurrying to a corner to gnaw on it, which looks like a stroll but is pinned to that corner.
    var isHeadedForCorner: Bool {
        if case .perched(let perch) = state, case .walkingToCorner = perch.rimAction { return true }
        return false
    }

    /// True while Coco is still awake but running low on energy (or freshly dragged awake
    /// from sleep), signalling heavy blinks, quiet perching, and occasional pre-sleep Zzz.
    var isDrowsy: Bool {
        sim.sleep == .awake && sim.needs.energy < Self.drowsyBelow
    }

    /// True while window geometry should be monitored closely (~4 Hz) so Coco reacts
    /// promptly if her window moves, resizes, closes, or gets covered.
    var needsLivePerchTracking: Bool {
        if sim.sleep != .awake { return true }
        switch state {
        case .perchingApproach, .perched, .perchTakeoff:
            return true
        case .spaceEntry(let flight):
            return flight.targetPerch != nil
        case .wary(let ctx):
            return ctx.perch != nil
        case .sleeping(let ctx):
            return ctx.perch != nil
        case .reacting(let ctx):
            return ctx.perch != nil
        default:
            return false
        }
    }

    /// Cursor proximity thresholds adapt to Affection: a lonely Coco tolerates a closer hand.
    var effectivePersonalSpace: Double {
        sim.cravesAffection ? Self.affectionatePersonalSpace : Self.personalSpace
    }

    var effectiveWaryDistance: Double {
        sim.cravesAffection ? Self.affectionateWaryDistance : Self.waryDistance
    }

    var effectiveWaryCalmDistance: Double {
        sim.cravesAffection ? Self.affectionateWaryCalmDistance : Self.waryCalmDistance
    }

    /// What she should do with `interactionTarget`. Food is somewhere to go and then
    /// wait beside; the hoop is a moving target she chases; tossed seeds use an agile burst.
    enum InteractionStyle { case waitBeside, chase, chaseFast }

    var interactionStyle: InteractionStyle = .waitBeside
    var interactionTarget: CGPoint? {
        didSet { if interactionTarget == nil { hasArrivedBeside = false } }
    }
    /// True while a Seed Catch session is active and waiting for the human to toss a seed.
    /// Keeps Coco grounded, attentive to the cursor, and unstartled by the aiming hand.
    var isWatchingForToss = false
    /// Set once she has stopped beside the food, and the reason she then stays put.
    private var hasArrivedBeside = false
    var availablePerches: [Perch] = []
    private var cursorIsWelcome = false

    // Cross-state cooldowns (all in `simTime` seconds).
    private var nextGroundPreenAt: Double = 0
    private var nextForageAt: Double = 0
    private var nextChirpAt: Double = 0
    private var nextFluffAt: Double = 0
    private var nextFocusMicroActionAt: Double = 0
    private var nextDrowsyZzzAt: Double?
    private var nextPerchAllowedAt: Double = Double.random(in: 5...15)
    /// When she has had enough of the ground, set each time she comes down to it.
    private var leaveGroundAt: Double = Double.random(in: 10...25)
    private var nextCornerNibbleAt: Double = 0
    private var lastWaryAlertAt: Double = -.infinity

    /// Set after a drag release or tumble recovery so Coco shakes her feathers on touchdown.
    private var pendingFluffOnLanding = false
    /// True while Coco is queued or flying into view to celebrate the end of a Focus session.
    private var pendingFocusCelebration = false
    /// During Focus and during a video call she stays put and calm.
    private var keepsQuiet: Bool { sim.isFocusing || isOnCall }
    /// A camera is on. Set by `beginCall` and `endCall`.
    private(set) var isOnCall = false

    /// Something is playing on the Mac: she dances to it in bouts, whenever she is standing still.
    var isMusicPlaying = false {
        didSet { if isMusicPlaying, !oldValue { nextDanceAt = simTime } }
    }
    private var nextDanceAt: Double = 0
    private var danceUntil: Double = 0

    /// Fires once when Coco notices a nearby cursor and enters `.wary`.
    var onWaryAlert: (() -> Void)?
    /// Fires when happy Coco lets out a spontaneous cheerful chirp.
    var onChirp: (() -> Void)?
    /// Fires every couple of seconds while she dances to what is playing.
    var onDance: (() -> Void)?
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
        let fly: [Sprite]
        /// Eight frames: head down, beak to the ground, the seed taken, and back up.
        let peck: [Sprite]
        /// Held in the hand: eight frames of twisting to get out of it.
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
        /// Expressive refusal poses: yawning & slumping when too tired to play, and turning
        /// her head away with a puffed belly & hiccup when already full.
        let tired: [Sprite]
        let full: [Sprite]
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
             tired: [Sprite] = [],
             full: [Sprite] = [],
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
            self.tired = tired
            self.full = full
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
        self.state = .resting(RestingContext(restUntil: 0, microAction: nil,
                                             mood: sim.mood, drowsy: drowsy))
    }

    // MARK: - Mood-Scaled Tuning

    private var moodRestRange: ClosedRange<Double> {
        switch sim.mood {
        case .happy:   return 2.0...5.0
        case .content: return 3.0...6.5
        case .meh:     return 4.0...8.5
        case .sad:     return sim.isHungry ? 4.5...10.0 : 6.0...14.0
        }
    }

    /// How long she stays put. Sad, she moves less, wherever she is, so her time still divides
    /// the same way.
    private func stayLength(_ range: ClosedRange<Double>) -> Double {
        Double.random(in: range) * (sim.mood == .sad ? 1.6 : 1.0)
    }

    private var moodSpeedFactor: Double {
        let base: Double
        switch sim.mood {
        case .happy:   base = 1.05
        case .content: base = 1.0
        case .meh:     base = 0.85
        case .sad:     base = 0.65
        }
        return isDrowsy ? min(base, 0.75) : base
    }

    private var moodCornerNibbleChance: Double {
        switch sim.mood {
        case .happy:   return 0.38
        case .content: return 0.42
        case .meh:     return 0.52
        case .sad:     return 0.58
        }
    }

    // MARK: - Output

    /// Where the packet goes in the frame on show, in canvas pixels, facing right.
    var packetRect: CGRect? {
        guard isCarrying else { return nil }
        let base = animator.frame
        return PacketArt.rect(hat: sprites.hats?.anchors[base.name], drawn: base.drawnBounds,
                              onGround: behaviour == .sleeping || PacketArt.isEating(base.name))
    }

    var frame: Sprite {
        let plumage = sim.state.effectivePlumage
        // Dyed before the hat goes on, so that the hat keeps its own colours.
        let base = dyed.sprite(for: animator.frame, in: plumage)
        // She keeps her hat on while she sleeps (both automatic holiday hats and hats
        // selected from the menu). Dynamic compositing from `HatWardrobe` places any hat
        // using `hat-anchors.json`; legacy baked `_hat` twins stay as a fallback.
        guard let activeHat = sim.activeHat(on: Date()) else { return base }
        if let hats = sprites.hats {
            return hats.sprite(for: base, wearing: activeHat, plumage: plumage)
        }
        if activeHat == .party, let hatted = sprites.hatted[base.name] {
            return dyed.sprite(for: hatted, in: plumage)
        }
        return base
    }

    /// Where she actually is on screen (taken from the resting pose so flight wingbeats
    /// never jitter interaction targets).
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

    /// Screen point used to identify which display Coco belongs to. During an off-screen
    /// Space-entry flight, returns her on-screen landing destination so multi-monitor
    /// screen lookup stays locked to the target display while she starts outside its bezel.
    var screenAnchorPoint: CGPoint {
        if case .spaceEntry(let flight) = state {
            let centre = sprites.idle.drawnCentre
            return CGPoint(x: centreX(forOriginX: flight.landing.x, facingRight: facingRight),
                           y: flight.landing.y - floorOffset
                              + (Double(Canvas.height) - centre.y) * scale)
        }
        return bodyCentre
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
    func originBounds(in screen: NSRect) -> (x: ClosedRange<Double>, y: ClosedRange<Double>) {
        let box = sprites.idle.drawnBounds
        let stage = Double(Canvas.stageHeight)
        let sky = Double(Canvas.particleHeadroom)
        let floor = floorOffset
        let toHead = (stage - sky - box.minY) * scale
        let toFeet = (stage - sky - box.maxY) * scale
        let loX = screen.minX - box.minX * scale
        let hiX = max(loX, screen.maxX - box.maxX * scale)
        let loY = screen.minY - toFeet + floor
        let hiY = max(loY, screen.maxY - toHead + floor)
        return (loX...hiX, loY...hiY)
    }

    /// Just above her head, in stage pixels, for particles to rise from.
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

    // MARK: - Ground and Dock

    /// The Dock on this screen. While it is there it stands in for the ground: she sits along
    /// its top, and nowhere lower, not even beside it.
    private func dock(in screen: NSRect) -> Perch? {
        availablePerches.first { !$0.isApplicationWindow && $0.frame.intersects(screen) }
    }

    /// The lowest she may stop: the top of the Dock, or the bottom edge of the screen.
    private func lowestFloor(in screen: NSRect) -> Double {
        max(floorY(in: screen), dock(in: screen).map { Double($0.frame.maxY) } ?? -.infinity)
    }

    private func isBelowDock(_ point: CGPoint, in screen: NSRect) -> Bool {
        guard let dock = dock(in: screen) else { return false }
        return point.y < dock.frame.maxY - 3
    }

    /// The nearest place to stand to `x` down there. On the Dock that means the flat part of
    /// its top: on the rounded ends she has no footing.
    private func bottomPoint(nearX x: Double, in screen: NSRect) -> CGPoint {
        let limit = originBounds(in: screen).x
        let middle = Double(Canvas.width) / 2 * scale
        let ledge = dock(in: screen)?.exposedTopSpans.first
        let inset = min(8, ledge.map { ($0.upperBound - $0.lowerBound) / 2 } ?? 8)
        let lo = max(limit.lowerBound, (ledge?.lowerBound ?? -.infinity) - middle + inset)
        let hi = max(lo, min(limit.upperBound, (ledge?.upperBound ?? .infinity) - middle - inset))
        return CGPoint(x: min(max(x, lo), hi), y: lowestFloor(in: screen))
    }

    /// The ground only exists where there is no Dock.
    private func isOnGround(in screen: NSRect) -> Bool {
        dock(in: screen) == nil && abs(position.y - floorY(in: screen)) <= 1.5
    }

    /// Standing on the Dock without having flown there as a perch: make it one.
    private func adoptDockPerch(in screen: NSRect) -> Bool {
        guard let dock = dock(in: screen), abs(position.y - dock.frame.maxY) <= 1.5,
              dock.supportsFoot(bodyCentre.x)
        else { return false }
        position.y = dock.frame.maxY
        transition(to: .perched(ActivePerch(
            id: dock.id, footX: bodyCentre.x, topY: Double(dock.frame.maxY),
            windowMinX: Double(dock.frame.minX), windowMaxX: Double(dock.frame.maxX),
            leaveAt: simTime + stayLength(Self.perchStay),
            nextMicroActionAt: simTime + Double.random(in: 3.2...7.5),
            microAction: nil, mood: sim.mood, drowsy: isDrowsy)))
        return true
    }

    /// High enough for a pause in mid-air, which she takes now and then on a flight of her own.
    private func canHover(in screen: NSRect) -> Bool {
        !keepsQuiet && position.y >= lowestFloor(in: screen) + Self.hoverHeight
    }

    /// Down to the ground, or the Dock, if there is nothing under her. Returns false when she
    /// is already standing on the ground.
    private func landIfUnsupported(in screen: NSRect) -> Bool {
        if isOnGround(in: screen) { return false }
        if adoptDockPerch(in: screen) { return true }
        flyTo(bottomPoint(nearX: position.x, in: screen))
        return true
    }

    /// The Dock came up where she was standing, or grew taller than it.
    private func leaveCoveredSpot(in screen: NSRect) -> Bool {
        switch state {
        // A walk notices for itself, and a reaction is over soon enough.
        case .resting, .perched, .wary: break
        default: return false
        }
        guard isBelowDock(position, in: screen) else { return false }
        nextPerchAllowedAt = max(nextPerchAllowedAt, simTime + Double.random(in: 6...14))
        let refuge = keepsQuiet ? focusCornerTarget(in: screen) : airTarget(in: screen)
        transition(to: .flying(FlyingContext(target: refuge,
                                             startledUntil: simTime + 0.9,
                                             forFocusCelebration: false)))
        return true
    }

    /// Extra vertical lift applied to `displayPosition` during a happy mini-hop, synced
    /// to the walk cycle's two up-beats (`walk_2` and `walk_1`).
    var hopOffset: Double {
        guard isHopping, sprites.walk.count == 4 else { return 0 }
        let name = animator.frame.name
        let isUpBeat = name == sprites.walk[2].name || name == sprites.walk[1].name
        return isUpBeat ? Self.hopLiftPixels * scale : 0
    }

    /// Where to actually put the window: simply where she is (plus any happy hop lift).
    var displayPosition: CGPoint {
        CGPoint(x: position.x.rounded(),
                y: (position.y - floorOffset + hopOffset).rounded())
    }

    /// True once she has arrived and settled.
    var hasLanded: Bool {
        if case .resting = state { return true }
        return false
    }

    // MARK: - Tick

    func tick(dt: Double, now: Date, cursor: CGPoint, screen: NSRect) {
        let stepDt = max(0, dt)
        simTime += stepDt
        animator.advance(by: stepDt)

        // Priority 1: Dragged by the human.
        if case .dragged = state { return }

        // Priority 2: Startled escape recovery (uninterruptible flight burst).
        if case .flying(let ctx) = state, let until = ctx.startledUntil, simTime < until {
            advanceFlight(ctx, dt: stepDt, speed: Self.flySpeed, screen: screen)
            return
        }

        // Priority 3: Sleep (deep sleep or idle nap) and waking from sleep.
        if sim.sleep != .awake {
            tickSleeping(dt: stepDt, screen: screen)
            return
        }
        if case .sleeping(let sleepCtx) = state {
            handleWakeFromSleep(sleepCtx, screen: screen)
            return
        }

        // Priority 4: Active user interaction (Food, Hoop, or Seed Catch).
        if let point = interactionTarget {
            tickInteraction(point: point, dt: stepDt, cursor: cursor, screen: screen)
            return
        }

        // Priority 4b: Nowhere below the Dock's top is somewhere to stop.
        if !isWatchingForToss, leaveCoveredSpot(in: screen) { return }

        // Priority 5: Short reaction clip (eating, petted, celebrating, refusing, air catch).
        if case .reacting(let reactCtx) = state {
            tickReacting(reactCtx, dt: stepDt, screen: screen)
            return
        }

        // Priority 5b: Attentive stance while waiting for the human to toss the next seed.
        if isWatchingForToss {
            tickWatchingForToss(dt: stepDt, cursor: cursor, screen: screen)
            return
        }

        // Priority 5c: A file held out to her, or a hand coming for the one she has.
        if let attentionPoint {
            cursorIsWelcome = true
            if attend(to: attentionPoint, in: screen) { return }
        }

        // Priority 6: Cursor proximity — immediate startle or worried anticipation.
        // During Focus she still gets visibly startled/wary in place when the cursor comes
        // close, but stays loyally at her post instead of bolting across the screen.
        if cursorIsWelcome,
           hypot(bodyCentre.x - cursor.x, bodyCentre.y - cursor.y) > effectiveWaryCalmDistance {
            cursorIsWelcome = false
        }
        if !cursorIsWelcome, !pendingFocusCelebration {
            if keepsQuiet {
                if becomeWary(by: cursor, includePersonalSpace: true) { return }
            } else {
                if startled(by: cursor, in: screen) { return }
                if becomeWary(by: cursor) { return }
            }
        }

        // Priorities 7 & 8: Perching lifecycle, wary tension, locomotion, and resting.
        switch state {
        case .spaceEntry(let flight):
            advanceSpaceEntry(flight, dt: stepDt, screen: screen)

        case .perchingApproach(let flight):
            advancePerchApproach(flight, dt: stepDt, screen: screen)

        case .perched(let perch):
            tickPerched(perch, dt: stepDt, cursor: cursor, screen: screen)

        case .perchTakeoff(let departure):
            advancePerchTakeoff(departure, dt: stepDt, screen: screen)

        case .falling(let fall):
            advancePerchFall(fall, dt: stepDt, screen: screen)

        case .wary(let waryCtx):
            tickWary(waryCtx, cursor: cursor, screen: screen)

        case .walking(let walkCtx):
            let speed = walkCtx.mode == .run ? Self.runSpeed : Self.walkSpeed * moodSpeedFactor
            advanceWalk(walkCtx, dt: stepDt, speed: speed, screen: screen)

        case .flying(let flyCtx):
            let speed = flyCtx.startledUntil != nil ? Self.flySpeed : Self.flySpeed * moodSpeedFactor
            advanceFlight(flyCtx, dt: stepDt, speed: speed, screen: screen)

        case .resting(let restCtx):
            tickResting(restCtx, cursor: cursor, screen: screen)

        case .sleeping, .dragged, .reacting:
            break
        }
    }

    // MARK: - Priority Sub-Handlers

    private func tickSleeping(dt: Double, screen: NSRect) {
        pendingFluffOnLanding = false
        pendingFocusCelebration = false
        nextDrowsyZzzAt = nil

        var sleepCtx: SleepingContext
        if case .sleeping(let existing) = state {
            // Sleeping perch vanished underneath her, or the Dock came up over her: startle upward!
            // Judged where she is going to lie, since she may still be on her way there.
            let bed = existing.landing ?? position
            let lostPerch = existing.perch.map {
                Perches.validate(perchID: $0.id,
                                 footX: centreX(forOriginX: bed.x, facingRight: facingRight),
                                 expectedTopY: $0.frame.maxY,
                                 in: availablePerches) == nil
            } ?? false
            if lostPerch || isBelowDock(bed, in: screen) {
                let limit = originBounds(in: screen)
                let escapeDest = CGPoint(
                    x: min(max(position.x + 100, limit.x.lowerBound), limit.x.upperBound),
                    y: min(max(position.y + 100, limit.y.lowerBound), limit.y.upperBound)
                )
                transition(to: .flying(FlyingContext(target: escapeDest,
                                                     startledUntil: simTime + 1.2,
                                                     forFocusCelebration: false)))
                return
            }
            sleepCtx = existing
        } else {
            // Entering sleep from an awake state. If already perched on a still-valid window
            // edge, doze off right there!
            let currentPerch = currentActivePerch()
            if let current = currentPerch,
               let valid = Perches.validate(perchID: current.id,
                                            footX: current.footX,
                                            expectedTopY: current.topY,
                                            expectedMinX: current.windowMinX,
                                            expectedMaxX: current.windowMaxX,
                                            in: availablePerches) {
                snapToPerchRim(current)
                sleepCtx = SleepingContext(landing: position, perch: valid, arrived: false)
            } else {
                var landing = bottomPoint(nearX: position.x, in: screen)
                var chosenPerch = dock(in: screen)
                let centre = bodyCentre.x
                if let perch = availablePerches.first(where: {
                    $0.supportsFoot(centre, allowFullTopEdge: false) &&
                    $0.frame.maxY <= position.y + 5 && $0.frame.maxY >= lowestFloor(in: screen) &&
                    $0.frame.maxY + sprites.idle.drawnBounds.height * scale <= screen.maxY
                }) {
                    chosenPerch = perch
                    landing = CGPoint(x: position.x, y: perch.frame.maxY)
                }
                sleepCtx = SleepingContext(landing: landing, perch: chosenPerch, arrived: false)
            }
            transition(to: .sleeping(sleepCtx))
        }

        guard let landing = sleepCtx.landing else { return }
        let distance = hypot(position.x - landing.x, position.y - landing.y)
        if distance > 1 {
            if sleepCtx.arrived {
                sleepCtx.arrived = false
                transition(to: .sleeping(sleepCtx))
            }
            _ = stepTowards(landing, dt: dt, speed: Self.flySpeed)
        } else if !sleepCtx.arrived {
            position = landing
            sleepCtx.arrived = true
            transition(to: .sleeping(sleepCtx))
        }
    }

    /// The ledge she slept on, as it is now: it may have been moved along under her feet, which
    /// she sleeps through.
    private func perchToWakeOn(from sleepCtx: SleepingContext) -> ActivePerch? {
        guard sleepCtx.arrived, let bed = sleepCtx.perch,
              let perch = Perches.validate(perchID: bed.id,
                                           footX: bodyCentre.x,
                                           expectedTopY: bed.frame.maxY,
                                           in: availablePerches) else { return nil }
        return ActivePerch(
            id: perch.id,
            footX: bodyCentre.x,
            topY: Double(perch.frame.maxY),
            windowMinX: Double(perch.frame.minX),
            windowMaxX: Double(perch.frame.maxX),
            leaveAt: simTime + stayLength(Self.perchStay),
            nextMicroActionAt: simTime + Double.random(in: 3.5...7.5),
            microAction: nil,
            mood: sim.mood,
            drowsy: isDrowsy
        )
    }

    private func handleWakeFromSleep(_ sleepCtx: SleepingContext, screen: NSRect) {
        let restoredPerch = perchToWakeOn(from: sleepCtx)
        if keepsQuiet {
            nextFocusMicroActionAt = simTime + Double.random(in: 30...65)
        }
        if sleepCtx.arrived, !sprites.stretch.isEmpty {
            playWakeStretch(perch: restoredPerch)
        } else if let perch = restoredPerch {
            transition(to: .perched(perch))
        } else if keepsQuiet {
            settleForFocus(in: screen)
        } else {
            transitionToResting()
        }
    }

    private func tickInteraction(point: CGPoint, dt: Double, cursor: CGPoint, screen: NSRect) {
        pendingFluffOnLanding = false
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
            let speed = interactionStyle == .chaseFast ? Self.fastFlySpeed : Self.flySpeed
            let flyCtx = FlyingContext(target: desired, startledUntil: nil, forFocusCelebration: false)
            if case .flying = state {
                state = .flying(flyCtx)
            } else {
                transition(to: .flying(flyCtx))
            }
            advanceFlight(flyCtx, dt: dt, speed: speed, screen: screen)
        } else {
            if interactionStyle == .waitBeside { hasArrivedBeside = true }
            stay(for: 1)
        }
    }

    private func tickReacting(_ reactCtx: ReactingContext, dt: Double, screen: NSRect) {
        var ctx = reactCtx
        if var flourish = ctx.airCatch {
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
            ctx.airCatch = flourish
            state = .reacting(ctx)
        }
        if animator.isFinished {
            if let restore = ctx.restoreFacing { facingRight = restore }
            if startPendingFocusCelebrationIfNeeded(in: screen) { return }
            if let perch = ctx.perch {
                resumePerchedAfterInterruption(perch, in: screen, fallIfLost: false)
            } else {
                transitionToResting()
            }
        }
    }

    private func tickWatchingForToss(dt: Double, cursor: CGPoint, screen: NSRect) {
        pendingFluffOnLanding = false
        let limit = originBounds(in: screen)
        let floor = max(Double(screen.minY), limit.y.lowerBound)
        // Above it, or below: she may have been on the ground beside the Dock, and the game
        // is played on top of it.
        if abs(position.y - floor) > 6 {
            let landing = CGPoint(x: min(max(position.x, limit.x.lowerBound), limit.x.upperBound),
                                  y: floor)
            let flyCtx = FlyingContext(target: landing, startledUntil: nil, forFocusCelebration: false)
            if case .flying = state {
                state = .flying(flyCtx)
            } else {
                transition(to: .flying(flyCtx))
            }
            advanceFlight(flyCtx, dt: dt, speed: Self.flySpeed, screen: screen)
        } else {
            position.y = floor
            facingRight = Double(cursor.x) >= bodyCentre.x
            if case .resting(var restCtx) = state {
                restCtx.restUntil = simTime + 1
                state = .resting(restCtx)
            } else {
                transitionToResting(duration: 1)
            }
        }
    }

    private func tickResting(_ restCtx: RestingContext, cursor: CGPoint, screen: NSRect) {
        if !canHover(in: screen), landIfUnsupported(in: screen) { return }
        var ctx = restCtx
        if ctx.microAction == .dancing, keepDancing() { return }
        if let action = ctx.microAction {
            if animator.isFinished || action == .dancing {
                ctx.microAction = nil
                ctx.restUntil = simTime + Double.random(in: 2.5...5.5)
                ctx.mood = sim.mood
                ctx.drowsy = isDrowsy
                state = .resting(ctx)
                playRestingClip()
            }
            return
        }
        if ctx.mood != sim.mood || ctx.drowsy != isDrowsy {
            ctx.mood = sim.mood
            ctx.drowsy = isDrowsy
            state = .resting(ctx)
            playRestingClip()
        }
        tickDrowsyZzz()
        if keepsQuiet {
            if !isAtFocusCorner(in: screen) {
                settleForFocus(in: screen)
            } else if simTime >= nextFocusMicroActionAt,
                      let action = pickFocusMicroAction() {
                ctx.microAction = action
                state = .resting(ctx)
                playFocusMicroAction(action)
            }
            return
        }
        if wantsToDance {
            startRestingMicroAction(.dancing)
            return
        }
        if simTime >= ctx.restUntil {
            decide(cursor: cursor, in: screen)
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
        let edgeY = Double(perch.frame.maxY)
        // The Dock can belong to another display; on this one it is always wide enough.
        let isDock = !perch.isApplicationWindow
        guard isDock ? perch.frame.intersects(screen) : edgeY >= lowestFloor(in: screen) + 40,
              edgeY + Perches.requiredHeadroom <= screen.maxY,
              edgeY <= originBounds(in: screen).y.upperBound
        else { return [] }
        return perch.exposedTopSpans.compactMap { span -> ClosedRange<Double>? in
            let lo = max(span.lowerBound, screen.minX + 48)
            let hi = min(span.upperBound, screen.maxX - 48)
            return (hi - lo) >= (isDock ? 0 : Perches.minExposedSpanWidth) ? lo...hi : nil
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

    private func choosePerch(cursor: CGPoint, in screen: NSRect,
                             preferFrontmost: Bool = false,
                             leaving: UInt32? = nil) -> PerchTarget? {
        let all = usablePerchCandidates(in: screen).filter { $0.perch.id != leaving }
        let docks = all.filter { !$0.perch.isApplicationWindow }
        let windows = all.filter { $0.perch.isApplicationWindow }
        let wantsWindow = preferFrontmost || sim.cravesAffection
        let picksDock = windows.isEmpty
            || (!docks.isEmpty && !wantsWindow && Double.random(in: 0...1) < Self.bottomShare)
        let candidates = picksDock ? docks : windows
        guard !candidates.isEmpty else { return nil }

        // When craving affection (or explicitly preferring the active window), bias straight
        // onto the frontmost window the human is working in; otherwise sample top 4.
        let chosen: (perch: Perch, spans: [ClosedRange<Double>])
        if wantsWindow {
            chosen = candidates[0]
        } else {
            let pool = Array(candidates.prefix(4))
            guard let picked = pool.randomElement() else { return nil }
            chosen = picked
        }
        guard let span = chosen.spans.randomElement() else { return nil }

        // Avoid landing right at the very edge of an exposed span.
        let inset = min(24.0, (span.upperBound - span.lowerBound) * 0.25)
        let footX = Double.random(in: (span.lowerBound + inset)...(span.upperBound - inset))
        let landingY = Double(chosen.perch.frame.maxY)

        // Don't fly right into the user's hand or pick a perch practically identical to current spot.
        if hypot(footX - cursor.x, landingY + 40 - cursor.y) < effectivePersonalSpace + 30 {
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

    private enum Place {
        case ledge(PerchTarget)
        case ground
        case air(CGPoint)
        /// Where she already is, for another stay.
        case here
    }

    /// The one decision about where to be, taken each time she is done with where she was.
    /// She never flies from a ledge straight back to the same one, `leaving`: with no other
    /// to go to she stays on it, which keeps her time divided as `standingShare` says.
    private func nextPlace(cursor: CGPoint, in screen: NSRect, leaving: UInt32? = nil) -> Place {
        guard isDrowsy || Double.random(in: 0...1) < Self.standingShare else {
            return .air(airTarget(in: screen))
        }
        let ledges = usablePerchCandidates(in: screen).filter { $0.perch.id != leaving }
        if dock(in: screen) == nil {
            let hasWindow = ledges.contains { $0.perch.isApplicationWindow }
            let wantsWindow = isDrowsy || sim.cravesAffection
            if !hasWindow || (!wantsWindow && Double.random(in: 0...1) < Self.bottomShare) {
                return .ground
            }
        }
        if leaving != nil, ledges.isEmpty { return .here }
        if simTime >= nextPerchAllowedAt {
            // A spot can be turned down for being under the cursor or where she already is.
            for _ in 0..<6 {
                if let ledge = choosePerch(cursor: cursor, in: screen, preferFrontmost: isDrowsy,
                                           leaving: leaving) {
                    return .ledge(ledge)
                }
            }
        }
        return .air(airTarget(in: screen))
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
        let flight = PerchFlight(perchID: choice.perch.id,
                                 footX: choice.footX,
                                 start: start,
                                 control: control,
                                 landing: landing,
                                 duration: duration,
                                 elapsed: 0,
                                 phase: .cruising,
                                 placedByHuman: placedByHuman)
        transition(to: .perchingApproach(flight))
    }

    private static let perchFlareDuration = 0.22

    private func advancePerchApproach(_ initialFlight: PerchFlight, dt: Double, screen: NSRect) {
        var flight = initialFlight

        // Verify the destination window is still there and unoccluded while flying to it.
        guard let window = Perches.validate(perchID: flight.perchID,
                                            footX: flight.footX,
                                            expectedTopY: flight.landing.y,
                                            in: availablePerches) else {
            let wasHumanDrop = flight.placedByHuman
            nextPerchAllowedAt = simTime + Double.random(in: 12...24)
            if keepsQuiet {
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
                    state = .perchingApproach(flight)
                    animator.play(Clip(frames: settleFrames, fps: 10.0, loops: false))
                } else {
                    finishPerchLanding(flight: flight, on: window)
                }
            } else {
                state = .perchingApproach(flight)
            }

        case .touchingDown:
            position = flight.landing
            if animator.isFinished {
                finishPerchLanding(flight: flight, on: window)
            }
        }
    }

    private func finishPerchLanding(flight: PerchFlight, on window: Perch) {
        let staySeconds: Double
        if flight.placedByHuman {
            staySeconds = Double.random(in: 45...90)
        } else if isDrowsy {
            staySeconds = Double.random(in: 30...60)
        } else {
            staySeconds = stayLength(Self.perchStay)
        }
        var perch = ActivePerch(
            id: flight.perchID,
            footX: flight.footX,
            topY: flight.landing.y,
            windowMinX: Double(window.frame.minX),
            windowMaxX: Double(window.frame.maxX),
            leaveAt: simTime + staySeconds,
            nextMicroActionAt: simTime + Double.random(in: 3.2...7.5),
            microAction: nil,
            mood: sim.mood,
            drowsy: isDrowsy
        )
        if flight.placedByHuman, !sprites.fluff.isEmpty {
            perch.microAction = .fluffing
            state = .perched(perch)
            playFluffClip()
        } else {
            transition(to: .perched(perch))
        }
    }

    /// Canvas X coordinate (facing right) of Coco's beak tip in the leaned-down nibble frames.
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
        if case .nibbling(let target, _, _) = perch.rimAction {
            position.x = target.originX
        }
        position.y = perch.topY
    }

    private func startCornerReturn(perch: inout ActivePerch, returnX: Double) {
        perch.microAction = nil
        perch.rimAction = .returning(returnOriginX: returnX)
        state = .perched(perch)
        facingRight = returnX >= position.x
        playWalkClip(fps: 9.0)
    }

    private func validateActivePerch(_ perch: ActivePerch, allowCornerEdge: Bool) -> Perch? {
        let activeTarget = perch.rimAction?.activeTarget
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
        if let target = activeTarget,
           !valid.isTopPathUnoccluded(from: perch.footX, to: target.edgeX) {
            return nil
        }
        return valid
    }

    private func resumePerchedAfterInterruption(_ savedPerch: ActivePerch,
                                                in screen: NSRect,
                                                fallIfLost: Bool) {
        var perch = savedPerch
        let hadCornerContext = perch.rimAction != nil
        guard let valid = validateActivePerch(perch, allowCornerEdge: hadCornerContext) else {
            if fallIfLost {
                losePerch(perch, in: screen)
            } else {
                transitionToResting()
            }
            return
        }
        snapToPerchRim(perch)
        if !hadCornerContext || valid.supportsFoot(perch.footX, allowFullTopEdge: false) {
            perch.rimAction = nil
            perch.microAction = nil
            transition(to: .perched(perch))
            return
        }
        // Interrupted while near a corner outside the safe landing span: calmly walk back inward.
        let corner: Perches.Edge = perch.rimAction?.activeTarget?.edge
            ?? (perch.footX <= Double(valid.frame.midX) ? .left : .right)
        let returnX = safeReturnOriginX(for: valid, fromCorner: corner, in: screen)
        startCornerReturn(perch: &perch, returnX: returnX)
    }

    private func chooseNibbleCorner(for window: Perch,
                                    currentPerch: ActivePerch,
                                    in screen: NSRect) -> CornerTarget? {
        // The Dock's ends are far rounder than a window's corners.
        let bite = window.isApplicationWindow ? Self.cornerBeakInset : Self.dockBeakInset
        let boundsX = originBounds(in: screen).x
        let beakX = nibbleBeakCanvasX
        var candidates: [CornerTarget] = []

        for edge in Perches.Edge.allCases {
            let cornerEdgeX: Double
            let cornerOriginX: Double
            switch edge {
            case .right:
                cornerEdgeX = Double(window.frame.maxX) - bite
                cornerOriginX = cornerEdgeX - beakX * scale
            case .left:
                cornerEdgeX = Double(window.frame.minX) + bite
                cornerOriginX = cornerEdgeX - (Double(Canvas.width) - beakX) * scale
            }
            let cornerFootX = centreX(forOriginX: cornerOriginX, facingRight: edge == .right)

            guard boundsX.contains(cornerOriginX) else { continue }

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

    /// The stretch of its top edge she can walk without leaving the safe part.
    private func rimSpan(under perch: ActivePerch, in screen: NSRect) -> (ledge: Perch, span: ClosedRange<Double>)? {
        guard let ledge = validateActivePerch(perch, allowCornerEdge: perch.rimAction != nil),
              let span = usableTopSpans(for: ledge, in: screen).first(where: {
                  perch.footX >= $0.lowerBound - 12 && perch.footX <= $0.upperBound + 12
              })
        else { return nil }
        return (ledge, span)
    }

    private func startRimWalk(_ perch: ActivePerch, on ledge: Perch, toFootX footX: Double,
                              mode: WalkMode, in screen: NSRect) {
        let targetX = perchLandingPoint(footX: footX, topY: perch.topY,
                                        approachRight: footX >= perch.footX, in: screen).x
        var perch = perch
        perch.microAction = nil
        perch.windowMinX = Double(ledge.frame.minX)
        perch.windowMaxX = Double(ledge.frame.maxX)
        perch.rimAction = .walking(toOriginX: targetX, mode: mode)
        state = .perched(perch)
        facingRight = targetX >= position.x
        playWalkClip(fps: mode == .run ? Self.runFps : 8.0)
    }

    /// A stroll along the ledge, as she takes on the ground, or a few hops if she is happy.
    private func strollAlongRim(_ perch: ActivePerch, in screen: NSRect) -> Bool {
        guard let (ledge, span) = rimSpan(under: perch, in: screen) else { return false }
        let inset = min(20.0, (span.upperBound - span.lowerBound) * 0.2)
        let footX = min(max(perch.footX + Double.random(in: -220...220), span.lowerBound + inset),
                        span.upperBound - inset)
        guard abs(footX - perch.footX) >= 30 else { return false }
        let hop = sim.mood == .happy && Double.random(in: 0...1) < Self.happyHopChance
        startRimWalk(perch, on: ledge, toFootX: footX, mode: hop ? .hop : .stroll, in: screen)
        return true
    }

    /// Now and then she runs from the cursor instead of flying, if the ledge goes on far enough.
    private func runAlongRim(_ perch: ActivePerch, awayFrom cursor: CGPoint, in screen: NSRect) -> Bool {
        guard Double.random(in: 0...1) < Self.runChance,
              let (ledge, span) = rimSpan(under: perch, in: screen) else { return false }
        let inset = min(20.0, (span.upperBound - span.lowerBound) * 0.2)
        let footX = cursor.x > bodyCentre.x ? span.lowerBound + inset : span.upperBound - inset
        let room = cursor.x > bodyCentre.x ? perch.footX - footX : footX - perch.footX
        guard room >= Self.personalSpace else { return false }
        startRimWalk(perch, on: ledge, toFootX: footX, mode: .run, in: screen)
        return true
    }

    private func finishRimWalk(perch: inout ActivePerch) {
        perch.rimAction = nil
        perch.nextMicroActionAt = simTime + Double.random(in: 3.5...7.5)
        perch.mood = sim.mood
        perch.drowsy = isDrowsy
        state = .perched(perch)
        playPerchedIdleClip()
    }

    private func finishCornerNibble(perch: inout ActivePerch) {
        perch.rimAction = nil
        perch.nextMicroActionAt = simTime + Double.random(in: 4.5...9.5)
        perch.mood = sim.mood
        perch.drowsy = isDrowsy
        nextCornerNibbleAt = simTime + Double.random(in: 22...45)
        state = .perched(perch)
        playPerchedIdleClip()
    }

    private func advanceRimAction(perch: inout ActivePerch,
                                     window: Perch,
                                     dt: Double,
                                     screen: NSRect) {
        guard let nibble = perch.rimAction else { return }

        switch nibble {
        case .walking(let targetX, let mode):
            // A window came to the front across her way: she stops short of it.
            let ahead = perch.footX + (targetX >= position.x ? 16.0 : -16.0)
            let blocked = abs(targetX - position.x) > 16
                && !window.isTopPathUnoccluded(from: perch.footX, to: ahead)
            let speed = mode == .run ? Self.runSpeed : Self.walkSpeed * moodSpeedFactor
            if blocked || stepAlongPerchRim(to: targetX, speed: speed, perch: &perch, dt: dt) {
                if window.supportsFoot(perch.footX) {
                    finishRimWalk(perch: &perch)
                } else {
                    // Back onto the safe part, which has shrunk under her.
                    let corner: Perches.Edge = targetX >= position.x ? .right : .left
                    startCornerReturn(perch: &perch,
                                      returnX: safeReturnOriginX(for: window, fromCorner: corner, in: screen))
                }
            } else {
                state = .perched(perch)
            }

        case .walkingToCorner(let target):
            if stepAlongPerchRim(to: target.originX, speed: Self.perchRunSpeed, perch: &perch, dt: dt) {
                facingRight = (target.edge == .right)
                perch.footX = bodyCentre.x
                perch.rimAction = .nibbling(target, elapsed: 0, nextChipAt: 0.12)
                state = .perched(perch)
                animator.play(makeCornerNibbleClip())
            } else {
                state = .perched(perch)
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
                    finishCornerNibble(perch: &perch)
                }
            } else {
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
                perch.rimAction = .nibbling(target, elapsed: nextElapsed, nextChipAt: scheduledChip)
                state = .perched(perch)
            }

        case .returning(let returnOriginX):
            if stepAlongPerchRim(to: returnOriginX, speed: Self.perchReturnSpeed, perch: &perch, dt: dt) {
                finishCornerNibble(perch: &perch)
            } else {
                state = .perched(perch)
            }
        }
    }

    private func tickPerched(_ initialPerch: ActivePerch, dt: Double, cursor: CGPoint, screen: NSRect) {
        var perch = initialPerch

        // Dynamic window monitoring: horizontal/vertical move, close, minimize, Space switch, or occlusion.
        guard let currentWindow = validateActivePerch(perch, allowCornerEdge: perch.rimAction != nil) else {
            losePerch(perch, in: screen)
            return
        }

        // One edge has moved: the window was resized. Remember it, or resizing it from the other
        // side later would look like both had moved. Not for less than the tolerance, or a window
        // dragged slowly would take her along.
        let leftMoved = abs(Double(currentWindow.frame.minX) - perch.windowMinX) > Perches.edgeTolerance
        let rightMoved = abs(Double(currentWindow.frame.maxX) - perch.windowMaxX) > Perches.edgeTolerance
        if leftMoved != rightMoved {
            if leftMoved { perch.windowMinX = Double(currentWindow.frame.minX) }
            if rightMoved { perch.windowMaxX = Double(currentWindow.frame.maxX) }
            state = .perched(perch)
        }

        // Handle a walk along the edge, or the walk-to-corner / corner-nibble / return sequence.
        if perch.rimAction != nil {
            advanceRimAction(perch: &perch, window: currentWindow, dt: dt, screen: screen)
            return
        }

        if (perch.mood != sim.mood || perch.drowsy != isDrowsy), perch.microAction == nil {
            perch.mood = sim.mood
            perch.drowsy = isDrowsy
            state = .perched(perch)
            playPerchedIdleClip()
        }

        if perch.microAction == .dancing, keepDancing() { return }

        // Handle in-progress perched micro-action (preening, happy chirping, or fluffing).
        if let action = perch.microAction {
            if animator.isFinished || action == .dancing {
                perch.microAction = nil
                perch.nextMicroActionAt = simTime + Double.random(in: 4.5...9.5)
                perch.mood = sim.mood
                perch.drowsy = isDrowsy
                state = .perched(perch)
                playPerchedIdleClip()
            } else {
                state = .perched(perch)
            }
            return
        }

        tickDrowsyZzz()

        // During Focus, stay quietly perched with calm blinking and occasional cozy
        // in-place micro-actions (preen, stretch, fluff) — never departing, nibbling,
        // chirping, or randomly flipping direction.
        if keepsQuiet {
            if simTime >= nextFocusMicroActionAt, let action = pickFocusMicroAction() {
                perch.microAction = action
                state = .perched(perch)
                playFocusMicroAction(action)
            }
            return
        }

        // Drowsy Coco stays cozily perched instead of taking off right before Deep Sleep.
        if isDrowsy {
            if simTime >= perch.leaveAt {
                perch.leaveAt = simTime + Double.random(in: 15...30)
                state = .perched(perch)
            }
            return
        }

        if wantsToDance {
            perch.microAction = .dancing
            state = .perched(perch)
            startDancing()
            return
        }

        // Voluntary departure once perch stay has elapsed.
        if simTime >= perch.leaveAt {
            switch nextPlace(cursor: cursor, in: screen, leaving: perch.id) {
            case .ledge(let ledge):
                startPerchTakeoff(startled: false, in: screen, destination: ledge.landing, nextLedge: ledge)
            case .ground:
                startPerchTakeoff(startled: false, in: screen)
            case .air(let point):
                startPerchTakeoff(startled: false, in: screen, destination: point)
            case .here:
                perch.leaveAt = simTime + stayLength(Self.perchStay)
                state = .perched(perch)
            }
            return
        }

        // Schedule occasional organic micro-movements while perched.
        if simTime >= perch.nextMicroActionAt {
            if !isCarrying, !sprites.perchNibble.isEmpty,
               simTime >= nextCornerNibbleAt,
               perch.leaveAt - simTime >= 4.0,
               Double.random(in: 0...1) < moodCornerNibbleChance,
               let cornerTarget = chooseNibbleCorner(for: currentWindow, currentPerch: perch, in: screen) {
                nextCornerNibbleAt = simTime + Double.random(in: 22...45)
                // Refresh window edge snapshot at commit time so a prior single-edge resize
                // does not trigger a false fall when pinning this corner edge.
                perch.windowMinX = Double(currentWindow.frame.minX)
                perch.windowMaxX = Double(currentWindow.frame.maxX)
                perch.rimAction = .walkingToCorner(cornerTarget)
                state = .perched(perch)
                facingRight = cornerTarget.originX >= position.x
                playWalkClip(fps: 14.0)
                return
            }
            // Hungry, she looks for crumbs wherever she is standing.
            if !isCarrying, sim.isHungry, !sprites.peck.isEmpty, simTime >= nextForageAt,
               Double.random(in: 0...1) < 0.24 {
                nextForageAt = simTime + Double.random(in: 16...32)
                perch.microAction = .foraging
                state = .perched(perch)
                animator.play(Clip(frames: sprites.peck, fps: 7, loops: false))
                return
            }
            if Double.random(in: 0...1) < Self.rimStrollChance * (sim.mood == .sad ? 0.5 : 1),
               strollAlongRim(perch, in: screen) {
                return
            }
            let roll = Double.random(in: 0...1)
            if roll < 0.34, !isCarrying, !sprites.perchPreen.isEmpty {
                perch.microAction = .preening
                state = .perched(perch)
                playPreenClip()
            } else if roll >= 0.34, roll < 0.54, sim.mood == .happy, simTime >= nextChirpAt {
                perch.microAction = .chirping
                state = .perched(perch)
                startHappyFlourish(perched: true)
            } else if roll >= 0.54, roll < 0.66, sim.mood != .sad,
                      !sprites.fluff.isEmpty, simTime >= nextFluffAt {
                perch.microAction = .fluffing
                state = .perched(perch)
                playFluffClip()
            } else if roll >= 0.66, roll < 0.84 {
                facingRight.toggle()
                perch.nextMicroActionAt = simTime + Double.random(in: 3.2...7.5)
                state = .perched(perch)
            } else {
                perch.nextMicroActionAt = simTime + Double.random(in: 3.5...7.5)
                state = .perched(perch)
            }
        }
    }

    private func startPerchTakeoff(startled: Bool, awayFrom cursor: CGPoint? = nil, in screen: NSRect,
                                   destination customDestination: CGPoint? = nil,
                                   nextLedge: PerchTarget? = nil,
                                   forFocusCelebration: Bool = false) {
        if startled { nextPerchAllowedAt = simTime + Double.random(in: 15...30) }

        let destination: CGPoint
        if let customDestination {
            destination = customDestination
        } else if startled {
            let limit = originBounds(in: screen)
            // Worried, she has turned to face the cursor, so which way she faces says nothing.
            var goesRight = cursor.map { $0.x <= bodyCentre.x } ?? facingRight
            let room = goesRight ? limit.x.upperBound - position.x : position.x - limit.x.lowerBound
            if room < Self.personalSpace { goesRight.toggle() }
            let awayX = goesRight
                ? min(position.x + Double.random(in: 120...260), limit.x.upperBound)
                : max(position.x - Double.random(in: 120...260), limit.x.lowerBound)
            // High enough to stay up there, rather than come straight back down beside it.
            let climbY = min(max(position.y + Double.random(in: 55...115),
                                 lowestFloor(in: screen) + Self.hoverHeight + 5),
                             limit.y.upperBound)
            destination = CGPoint(x: awayX, y: climbY)
        } else {
            destination = safeFloorTarget(in: screen)
        }

        facingRight = destination.x >= position.x
        let duration = startled ? 0.24 : 0.34
        let departure = PerchDeparture(destination: destination,
                                       startPosition: position,
                                       liftHeight: startled ? 26.0 : 18.0,
                                       duration: duration,
                                       elapsed: 0,
                                       startled: startled,
                                       forFocusCelebration: forFocusCelebration,
                                       nextLedge: nextLedge)
        transition(to: .perchTakeoff(departure))
    }

    private func advancePerchTakeoff(_ initialDeparture: PerchDeparture, dt: Double, screen: NSRect) {
        var departure = initialDeparture
        departure.elapsed += dt
        let t = min(1.0, departure.elapsed / departure.duration)
        let eased = 1.0 - (1.0 - t) * (1.0 - t)
        let horizontalNudge = (departure.destination.x >= departure.startPosition.x ? 1.0 : -1.0) * 14.0 * eased
        position = CGPoint(x: departure.startPosition.x + horizontalNudge,
                           y: departure.startPosition.y + departure.liftHeight * eased)
        state = .perchTakeoff(departure)

        if t >= 1.0 {
            if let ledge = departure.nextLedge {
                startPerchApproach(to: ledge, in: screen)
                return
            }
            let startledUntil = departure.startled ? simTime + 0.9 : nil
            transition(to: .flying(FlyingContext(target: departure.destination,
                                                 startledUntil: startledUntil,
                                                 forFocusCelebration: departure.forFocusCelebration)))
        }
    }

    /// Off a window she tumbles. Off the Dock there is nowhere to tumble but through it,
    /// so she takes off instead.
    private func losePerch(_ perch: ActivePerch, in screen: NSRect) {
        if perch.id == DockGeometry.perchID {
            startPerchTakeoff(startled: true, in: screen)
        } else {
            startPerchFall(in: screen)
        }
    }

    private func startPerchFall(in screen: NSRect) {
        nextPerchAllowedAt = simTime + Double.random(in: 12...30)

        let floor = lowestFloor(in: screen)
        let room = max(0.0, position.y - floor)
        let desiredDrop = Double.random(in: 140...220)
        let targetDrop = min(desiredDrop, max(45.0, room - 65.0))
        let drift = (facingRight ? -1.0 : 1.0) * Double.random(in: 14...26)

        let fall = PerchFall(phase: .slip,
                             elapsedInPhase: 0,
                             velocityY: -22.0,
                             horizontalDrift: drift,
                             startY: position.y,
                             targetDropDistance: targetDrop)
        transition(to: .falling(fall))
    }

    private func advancePerchFall(_ initialFall: PerchFall, dt: Double, screen: NSRect) {
        var fall = initialFall
        let limit = originBounds(in: screen)
        let floor = lowestFloor(in: screen)
        func drifted(_ dx: Double) -> Double {
            min(max(position.x + dx, limit.x.lowerBound), limit.x.upperBound)
        }

        switch fall.phase {
        case .slip:
            fall.elapsedInPhase += dt
            position.x = drifted(fall.horizontalDrift * 0.45 * dt)
            position.y = max(floor, position.y + fall.velocityY * dt)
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
            state = .falling(fall)

        case .dropping:
            fall.elapsedInPhase += dt
            fall.velocityY = max(-360.0, fall.velocityY - 720.0 * dt)
            position.x = drifted(fall.horizontalDrift * dt)
            position.y = max(floor, position.y + fall.velocityY * dt)

            let dropped = fall.startY - position.y
            let nearFloor = (position.y - floor) <= 68.0
            if position.y <= floor + 1.5 {
                finishFallOnFloor(floorY: floor, allowLandFallback: true, screen: screen)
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
            state = .falling(fall)

        case .recovering:
            fall.elapsedInPhase += dt
            fall.velocityY = min(42.0, fall.velocityY + 1400.0 * dt)
            let forwardX = (facingRight ? 1.0 : -1.0) * 58.0 * dt
            position.x = drifted(forwardX)
            position.y = max(floor, position.y + fall.velocityY * dt)
            state = .falling(fall)

            if position.y <= floor + 2.0 {
                finishFallOnFloor(floorY: floor, allowLandFallback: false, screen: screen)
                return
            }
            if fall.elapsedInPhase >= 0.24 {
                if keepsQuiet {
                    settleForFocus(in: screen)
                } else {
                    pendingFluffOnLanding = true
                    transition(to: .flying(FlyingContext(target: safeFloorTarget(in: screen),
                                                         startledUntil: simTime + 0.55,
                                                         forFocusCelebration: false)))
                }
            }
        }
    }

    private func finishFallOnFloor(floorY: Double, allowLandFallback: Bool, screen: NSRect) {
        position.y = floorY
        // Past the end of the Dock there is nothing there to land on.
        if dock(in: screen) != nil, landIfUnsupported(in: screen) { return }
        if keepsQuiet {
            transitionToResting()
        } else if !sprites.fluff.isEmpty {
            playFluffReaction()
        } else if allowLandFallback, sprites.perchLand.count >= 2 {
            react(with: Clip(frames: Array(sprites.perchLand.dropFirst()), fps: 8, loops: false))
        } else {
            transitionToResting(duration: Double.random(in: 2.5...5.0))
        }
    }

    /// Somewhere up in the air to pause, always high enough that she really does.
    private func airTarget(in screen: NSRect) -> CGPoint {
        let lowest = lowestFloor(in: screen) + Self.hoverHeight + 5
        let highest = min(screen.minY + screen.height * 0.65, originBounds(in: screen).y.upperBound)
        return CGPoint(x: edgeBiasedX(in: screen),
                       y: Double.random(in: lowest...max(lowest, highest)))
    }

    private func safeFloorTarget(in screen: NSRect) -> CGPoint {
        bottomPoint(nearX: edgeBiasedX(in: screen), in: screen)
    }

    private func currentActivePerch() -> ActivePerch? {
        switch state {
        case .perched(let perch):
            return perch
        case .wary(let ctx):
            return ctx.perch
        case .reacting(let ctx):
            return ctx.perch
        case .dragged(let ctx):
            // Still set only if she was clicked rather than carried off.
            return ctx.perchBeforeDrag
        default:
            return nil
        }
    }

    // MARK: - Wary / Pre-Flee Tension

    private func becomeWary(by cursor: CGPoint,
                            includePersonalSpace: Bool = false) -> Bool {
        let perchedContext: ActivePerch?
        switch state {
        case .resting:
            perchedContext = nil
        case .perched(let perch):
            if case .walking(_, .run) = perch.rimAction { return false }
            perchedContext = perch
        case .walking(let walk) where walk.mode != .run:
            perchedContext = nil
        default:
            return false
        }

        let centre = bodyCentre
        let distance = hypot(centre.x - cursor.x, centre.y - cursor.y)
        let lowerBound = includePersonalSpace ? 0.0 : effectivePersonalSpace
        guard distance >= lowerBound, distance < effectiveWaryDistance else { return false }

        facingRight = cursor.x >= centre.x
        let waryUntil = simTime + Double.random(in: 1.2...2.2)
        transition(to: .wary(WaryContext(waryUntil: waryUntil, perch: perchedContext)))
        if simTime - lastWaryAlertAt >= 3.0 {
            lastWaryAlertAt = simTime
            onWaryAlert?()
        }
        return true
    }

    private func tickWary(_ waryCtx: WaryContext, cursor: CGPoint, screen: NSRect) {
        // Keep watching the window underneath if she got worried while perched!
        if let perch = waryCtx.perch,
           validateActivePerch(perch, allowCornerEdge: perch.rimAction != nil) == nil {
            losePerch(perch, in: screen)
            return
        }

        let centre = bodyCentre
        facingRight = cursor.x >= centre.x
        let distance = hypot(centre.x - cursor.x, centre.y - cursor.y)

        if distance > effectiveWaryCalmDistance {
            if let perch = waryCtx.perch {
                resumePerchedAfterInterruption(perch, in: screen, fallIfLost: true)
            } else {
                transitionToResting()
            }
            return
        }

        if simTime >= waryCtx.waryUntil {
            // In Focus mode Coco stays tense at her post when startled instead of bolting.
            guard !keepsQuiet else { return }
            if let perch = waryCtx.perch {
                if runAlongRim(perch, awayFrom: cursor, in: screen) { return }
                startPerchTakeoff(startled: true, awayFrom: cursor, in: screen)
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
        if currentActivePerch() != nil {
            startPerchTakeoff(startled: true, awayFrom: point, in: screen)
            return
        }
        escape(from: point, in: screen)
    }

    /// She takes off away from the cursor rather than merely stopping — a pet that
    /// freezes reads as broken, one that flees reads as alive.
    private func startled(by cursor: CGPoint, in screen: NSRect) -> Bool {
        let perch: ActivePerch?
        switch state {
        // Already running: asked again on every tick, she would soon choose to fly instead.
        case .walking(let walk) where walk.mode == .run:
            return false
        case .resting, .walking:
            perch = nil
        case .perched(let current):
            // On a ledge, unless the cursor has got ahead of her.
            if case .walking(let targetX, .run) = current.rimAction,
               (targetX >= position.x) == (cursor.x <= bodyCentre.x) { return false }
            perch = current
        case .wary(let ctx):
            perch = ctx.perch
        default:
            return false
        }
        let centre = bodyCentre
        guard hypot(centre.x - cursor.x, centre.y - cursor.y) < effectivePersonalSpace else {
            return false
        }
        if let perch {
            if runAlongRim(perch, awayFrom: cursor, in: screen) { return true }
            startPerchTakeoff(startled: true, awayFrom: cursor, in: screen)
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
        // On foot only if there is ground under her feet.
        if isOnGround(in: screen), Double.random(in: 0...1) < Self.runChance {
            walkTo(x: min(max(away, limit.lowerBound), limit.upperBound), mode: .run)
        } else {
            flyTo(CGPoint(x: away, y: airTarget(in: screen).y))
        }
    }

    private func decide(cursor: CGPoint, in screen: NSRect) {
        // Done with this spot. Everything below is what she does while she stays on the ground.
        if !isOnGround(in: screen) || (!isDrowsy && simTime >= leaveGroundAt) {
            switch nextPlace(cursor: cursor, in: screen) {
            case .ledge(let ledge):
                startPerchApproach(to: ledge, in: screen)
            case .ground where isOnGround(in: screen):
                leaveGroundAt = simTime + stayLength(Self.groundStay)
                walkTo(x: nearbyX(in: screen), mode: .stroll)
            case .ground:
                flyTo(safeFloorTarget(in: screen))
            case .air(let point):
                flyTo(point)
            case .here:
                transitionToResting()
            }
            return
        }

        // Drowsy before Deep Sleep: gently seeks a quiet perch to settle down on, or
        // mostly stays put nodding off instead of fluttering about.
        if isDrowsy {
            if simTime >= nextPerchAllowedAt,
               Double.random(in: 0...1) < 0.5,
               let chosen = choosePerch(cursor: cursor, in: screen, preferFrontmost: true) {
                startPerchApproach(to: chosen, in: screen)
                return
            }
            if Double.random(in: 0...1) < 0.72 {
                transitionToResting(duration: Double.random(in: 5...10))
                return
            }
            walkTo(x: nearbyX(in: screen), mode: .stroll)
            return
        }

        // Hungry foraging peck on the floor: visibly looks for crumbs when hunger is low.
        if !isCarrying, sim.isHungry, !sprites.peck.isEmpty, simTime >= nextForageAt,
           Double.random(in: 0...1) < 0.24 {
            nextForageAt = simTime + Double.random(in: 16...32)
            startRestingMicroAction(.foraging)
            return
        }

        // Occasional ground preening (reuses perch_preen sprites, which share the floor anchor).
        if !isCarrying, sim.mood != .sad, !sprites.perchPreen.isEmpty, simTime >= nextGroundPreenAt,
           Double.random(in: 0...1) < 0.20 {
            nextGroundPreenAt = simTime + Double.random(in: 18...40)
            startRestingMicroAction(.preening)
            return
        }

        // Occasional spontaneous cheerful chirp or happy head-bob dance when happy.
        if sim.mood == .happy, simTime >= nextChirpAt, Double.random(in: 0...1) < 0.20 {
            startRestingMicroAction(.chirping)
            return
        }

        // Occasional spontaneous feather fluff & shake on the floor.
        if sim.mood != .sad, !sprites.fluff.isEmpty, simTime >= nextFluffAt,
           Double.random(in: 0...1) < 0.14 {
            startRestingMicroAction(.fluffing)
            return
        }

        let roll = Double.random(in: 0...1)
        // Sad, she mostly stays put (slightly more restless if actually hungry).
        if sim.mood == .sad {
            let stayChance = sim.isHungry ? 0.40 : 0.55
            if roll < stayChance {
                transitionToResting(duration: Double.random(in: moodRestRange))
                return
            }
        }
        if roll < (sim.isHungry ? 0.78 : 0.68) {
            let hop = sim.mood == .happy && !isDrowsy && !keepsQuiet
                && Double.random(in: 0...1) < Self.happyHopChance
            walkTo(x: nearbyX(in: screen), mode: hop ? .hop : .stroll)
        } else {
            transitionToResting(duration: Double.random(in: moodRestRange))
        }
    }

    private func startRestingMicroAction(_ action: IdleMicroAction) {
        let ctx = RestingContext(restUntil: simTime, microAction: action,
                                 mood: sim.mood, drowsy: isDrowsy)
        state = .resting(ctx)
        switch action {
        case .preening:
            playPreenClip()
        case .chirping:
            startHappyFlourish(perched: false)
        case .fluffing:
            playFluffClip()
        case .stretching:
            animator.play(makeStretchClip())
        case .foraging:
            animator.play(Clip(frames: sprites.peck, fps: 7, loops: false))
        case .dancing:
            startDancing()
        }
    }

    private func tickDrowsyZzz() {
        guard isDrowsy else {
            nextDrowsyZzzAt = nil
            return
        }
        if let scheduled = nextDrowsyZzzAt {
            if simTime >= scheduled {
                nextDrowsyZzzAt = simTime + Double.random(in: 6.5...12.5)
                onDrowsyZzz?()
            }
        } else {
            nextDrowsyZzzAt = simTime + Double.random(in: 3.5...7.5)
        }
    }

    // MARK: - Clips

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
            frames = [sprites.stretch[0], sprites.stretch[1],
                      sprites.stretch[2], sprites.stretch[2], sprites.stretch[2],
                      sprites.stretch[3]]
        } else {
            frames = sprites.stretch
        }
        return Clip(frames: frames, fps: 5.5, loops: false)
    }

    private func playWakeStretch(perch: ActivePerch?) {
        transitionToReacting(clip: makeStretchClip(), perch: perch)
    }

    private func makeFluffClip() -> Clip {
        let frames: [Sprite]
        if sprites.fluff.count >= 4 {
            frames = [sprites.fluff[0], sprites.fluff[1], sprites.fluff[2],
                      sprites.fluff[1], sprites.fluff[2], sprites.fluff[3]]
        } else {
            frames = sprites.fluff
        }
        return Clip(frames: frames, fps: 9.0, loops: false)
    }

    private func playFluffClip() {
        nextFluffAt = simTime + Double.random(in: 30...65)
        animator.play(makeFluffClip())
        onFluff?()
    }

    private func playFluffReaction() {
        transitionToReacting(clip: makeFluffClip())
        onFluff?()
    }

    private func makeHeadbobClip(cycles: Int, perched: Bool) -> Clip {
        let rest = perched ? (sprites.perchIdle ?? sprites.idle) : sprites.idle
        let repeated = Array(repeating: sprites.headbob, count: max(1, cycles)).flatMap { $0 }
        return Clip(frames: repeated + [rest], fps: 10.0, loops: false)
    }

    // MARK: - Dancing

    private var canDance: Bool {
        isMusicPlaying && !keepsQuiet && !isDrowsy && sim.mood != .sad
            && attentionPoint == nil && !sprites.headbob.isEmpty
    }

    private var wantsToDance: Bool { canDance && simTime >= nextDanceAt }

    private func startDancing() {
        danceUntil = simTime + Double.random(in: 4...8)
        nextDanceAt = danceUntil + Double.random(in: 16...32)
        playDanceSteps()
    }

    private func playDanceSteps() {
        let steps = Array(repeating: sprites.headbob, count: 4).flatMap { $0 }
        animator.play(Clip(frames: steps, fps: 9, loops: false))
        onDance?()
    }

    /// False once the bout is over, or at once when the music stops. The caller then puts
    /// her back to what she was doing.
    private func keepDancing() -> Bool {
        guard canDance else { return false }
        if animator.isFinished {
            guard simTime < danceUntil else { return false }
            playDanceSteps()
        }
        return true
    }

    private func startHappyFlourish(perched: Bool) {
        nextChirpAt = simTime + Double.random(in: 22...45)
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

    // MARK: - Locomotion Stepping

    private func stepTowards(_ dest: CGPoint, dt: Double, speed: Double) -> Bool {
        let dx = dest.x - position.x
        let dy = dest.y - position.y
        let distance = hypot(dx, dy)
        if distance < speed * dt {
            position = dest
            return true
        }
        // Straight up or down she keeps facing the way she was.
        if abs(dx) > 0.001 { facingRight = dx > 0 }
        position.x += dx / distance * speed * dt
        position.y += dy / distance * speed * dt
        return false
    }

    private func advanceWalk(_ ctx: WalkingContext, dt: Double, speed: Double, screen: NSRect) {
        // The Dock came up: there is no ground to walk on any more.
        if isBelowDock(position, in: screen) {
            flyTo(airTarget(in: screen))
            return
        }
        if stepTowards(ctx.target, dt: dt, speed: speed) {
            onArrival(forFocusCelebration: false, screen: screen)
        }
    }

    private func advanceFlight(_ ctx: FlyingContext, dt: Double, speed: Double, screen: NSRect) {
        // The Dock may have come up over where she was going.
        let target = isBelowDock(ctx.target, in: screen)
            ? bottomPoint(nearX: ctx.target.x, in: screen) : ctx.target
        if stepTowards(target, dt: dt, speed: speed) {
            if isOnGround(in: screen) { leaveGroundAt = simTime + stayLength(Self.groundStay) }
            onArrival(forFocusCelebration: ctx.forFocusCelebration, screen: screen)
        }
    }

    private func onArrival(forFocusCelebration: Bool, screen: NSRect) {
        if forFocusCelebration || pendingFocusCelebration {
            pendingFocusCelebration = false
            facingRight = bodyCentre.x < screen.midX
            celebrateFocus()
            return
        }
        if isOnGround(in: screen) { position.y = floorY(in: screen) }
        // Mid-game she stops wherever the game is. Otherwise a flight ends on something, or in
        // a pause well up in the air, but never just short of the ground.
        if interactionTarget == nil, !isWatchingForToss, !isOnGround(in: screen), !canHover(in: screen) {
            let fluffs = pendingFluffOnLanding
            if adoptDockPerch(in: screen) {
                pendingFluffOnLanding = false
                if fluffs, !sprites.fluff.isEmpty, case .perched(var perch) = state {
                    perch.microAction = .fluffing
                    state = .perched(perch)
                    playFluffClip()
                }
            } else {
                flyTo(bottomPoint(nearX: position.x, in: screen))
            }
            return
        }
        if keepsQuiet, interactionTarget == nil, sim.sleep == .awake {
            facingRight = position.x < screen.midX
            transitionToResting()
            return
        }
        if pendingFluffOnLanding {
            pendingFluffOnLanding = false
            if !sprites.fluff.isEmpty {
                playFluffReaction()
                return
            }
        }
        // Longer up there than on the ground.
        transitionToResting(duration: isOnGround(in: screen)
            ? Double.random(in: 2...7) : stayLength(Self.hoverStay))
    }

    // MARK: - Centralized Transitions

    private func transition(to next: State) {
        let wasAirborne = isAirborne
        state = next
        switch next {
        case .resting:
            playRestingClip()

        case .walking(let ctx):
            playWalkClip(fps: ctx.mode == .run ? Self.runFps : 8.0)

        case .flying:
            keepWingsBeating()

        case .spaceEntry:
            animator.play(Clip(frames: sprites.fly, fps: 12, loops: true))

        case .perchingApproach:
            animator.play(Clip(frames: sprites.fly, fps: 12, loops: true))

        case .perched(var perch):
            perch.microAction = nil
            perch.rimAction = nil
            perch.mood = sim.mood
            perch.drowsy = isDrowsy
            state = .perched(perch)
            playPerchedIdleClip()

        case .perchTakeoff(let departure):
            if !sprites.perchTakeoff.isEmpty {
                let fps = Double(sprites.perchTakeoff.count) / max(0.05, departure.duration)
                animator.play(Clip(frames: sprites.perchTakeoff, fps: fps, loops: false))
            } else {
                animator.play(Clip(frames: sprites.fly, fps: 12, loops: true))
            }

        case .falling:
            if let slipFrame = sprites.fall.first {
                animator.play(.still(slipFrame))
            } else {
                animator.play(Clip(frames: sprites.struggle, fps: 14, loops: true))
            }

        case .wary(var ctx):
            if let perch = ctx.perch {
                snapToPerchRim(perch)
                ctx.perch?.microAction = nil
                state = .wary(ctx)
            }
            if !sprites.wary.isEmpty {
                animator.play(Clip(frames: sprites.wary, fps: 8, loops: true))
            } else {
                animator.play(.still(sprites.sad))
            }

        case .dragged:
            // She struggles once she is carried, not at the press: see `dragged(to:)`.
            // Until then her wings keep beating in the air, and on her feet she holds still.
            if !wasAirborne { animator.play(.still(animator.frame)) }

        case .sleeping(let ctx):
            if ctx.arrived {
                animator.play(.still(sprites.blink[2]))
            } else {
                keepWingsBeating()
            }

        case .reacting:
            break
        }
    }

    /// Without starting the wingbeat over if it is already going. Asked of the clip and not of
    /// the state she comes from: a landing cut short leaves her in the air in a still pose.
    private func keepWingsBeating() {
        // All of the frames: held still on the first one, she would glide down without moving.
        let isBeating = animator.clip.loops && animator.clip.frames.map(\.name) == sprites.fly.map(\.name)
        if !isBeating { animator.play(Clip(frames: sprites.fly, fps: 12, loops: true)) }
    }

    private func transitionToResting(duration: Double? = nil) {
        let restDuration = duration ?? (isDrowsy
            ? Double.random(in: 5...10)
            : Double.random(in: moodRestRange))
        transition(to: .resting(RestingContext(restUntil: simTime + restDuration,
                                               microAction: nil,
                                               mood: sim.mood,
                                               drowsy: isDrowsy)))
    }

    private func transitionToReacting(clip: Clip,
                                      restoreFacing: Bool? = nil,
                                      perch: ActivePerch? = nil,
                                      airCatch: AirCatchFlourish? = nil) {
        state = .reacting(ReactingContext(restoreFacing: restoreFacing,
                                          perch: perch,
                                          airCatch: airCatch))
        animator.play(clip)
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
        animator.play(Self.makeIdleClip(open: open, blink: blink, drowsy: isDrowsy,
                                        drowsySeconds: Double.random(in: drowsyCadence),
                                        normalSeconds: Double.random(in: normalCadence)))
    }

    /// All four frames, in the order 0-2-3-1: feet planted, back foot peeling off,
    /// front foot lifting, front foot reaching forward, then planted again.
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

    private func walkTo(x: Double, mode: WalkMode = .stroll) {
        transition(to: .walking(WalkingContext(target: CGPoint(x: x, y: position.y), mode: mode)))
    }

    private func flyTo(_ point: CGPoint, forFocusCelebration: Bool = false) {
        transition(to: .flying(FlyingContext(target: point,
                                             startledUntil: nil,
                                             forFocusCelebration: forFocusCelebration)))
    }

    // MARK: - Driven from outside

    func beginDrag() {
        let savedPerch = currentActivePerch()
        interactionTarget = nil
        isWatchingForToss = false
        pendingFluffOnLanding = false
        var savedSleep: SleepingContext?
        switch state {
        case .sleeping(let ctx): savedSleep = ctx
        case .dragged(let ctx): savedSleep = ctx.sleepBeforeDrag
        default: break
        }
        transition(to: .dragged(DraggedContext(perchBeforeDrag: savedPerch, sleepBeforeDrag: savedSleep)))
    }

    /// Moved by the hand.
    func dragged(to point: CGPoint) {
        if case .dragged(var ctx) = state {
            if !ctx.isCarried {
                animator.play(Clip(frames: sprites.struggle, fps: 14, loops: true))
            }
            ctx.isCarried = true
            ctx.perchBeforeDrag = nil
            ctx.sleepBeforeDrag = nil
            state = .dragged(ctx)
        }
        if sim.sleep != .awake { sim.wakeByDragging() }
        position = point
    }

    func moveTo(_ point: CGPoint) { position = point }

    /// Put her down so that her drawn pixels land exactly on `bird`, a box in screen
    /// coordinates.
    func land(on bird: CGRect) {
        position = CGPoint(
            x: bird.midX - sprites.idle.drawnCentre.x * scale,
            y: bird.minY + floorOffset
               - (Double(Canvas.height) - sprites.idle.drawnBounds.maxY) * scale)
    }

    /// Let go: if released near a visible window's top edge, glide onto it and keep the
    /// human company there; otherwise fly off into open air (or to a quiet corner during Focus).
    func endDrag(screen: NSRect) {
        if startPendingFocusCelebrationIfNeeded(in: screen) { return }
        if let dropPerch = findDropPerch(in: screen) {
            welcomeCursor()
            startPerchApproach(to: dropPerch, in: screen, placedByHuman: true)
            return
        }
        if keepsQuiet {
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
        transitionToReacting(clip: clip)
    }

    /// A single pose held for a moment.
    func react(with sprite: Sprite, seconds: Double = 1.2) {
        react(with: Clip(frames: [sprite], fps: 1 / seconds, loops: false))
    }

    /// Eating: the drawn peck cycle, head down to the ground and back up with the seed.
    func eat() {
        transitionToReacting(clip: Clip(frames: sprites.peck, fps: 7, loops: false))
    }

    /// Triumphant mid-air catch flourish: snaps the berry with open beak on an upward
    /// swoop, chews twice with happy squinted eyes, and glides down for the next toss.
    func celebrateAirCatch() {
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
        let flourish = AirCatchFlourish(startPosition: position,
                                        forwardDrift: (facingRight ? 1.0 : -1.0) * 16.0,
                                        liftHeight: 28.0,
                                        duration: duration,
                                        elapsed: 0)
        transitionToReacting(clip: Clip(frames: frames,
                                        fps: Double(frames.count) / duration,
                                        loops: false),
                             airCatch: flourish)
    }

    /// Being petted: eyes closing and scrunching, twice, then opening. The hand that did
    /// it is welcome to stay; flying off is how she says she has had enough.
    func acceptPetting() {
        welcomeCursor()
        let savedPerch: ActivePerch?
        if case .dragged(let ctx) = state, let saved = ctx.perchBeforeDrag {
            snapToPerchRim(saved)
            savedPerch = saved
        } else if case .dragged(let ctx) = state, let sleep = ctx.sleepBeforeDrag {
            // The hand on the mouse ended her nap between the press and the release.
            savedPerch = perchToWakeOn(from: sleep)
        } else {
            savedPerch = currentActivePerch()
        }
        transitionToReacting(clip: Clip(frames: sprites.petted + sprites.petted.reversed(),
                                        fps: 7, loops: false),
                             perch: savedPerch)
    }

    /// Refusing is something Coco DOES: she yawns and slumps when too tired to play,
    /// turns her head away with a puffed belly and hiccup when already full, or turns
    /// her back briefly as a fallback when no specific refusal clip is available.
    func refuse(_ reason: ActionOutcome.Refusal? = nil) {
        let perch = currentActivePerch()
        if reason == .tooTired, !sprites.tired.isEmpty {
            let t = sprites.tired
            let frames = t.count >= 6 ? [t[0], t[1], t[1], t[2], t[3], t[4], t[4], t[5]] : t
            transitionToReacting(clip: Clip(frames: frames, fps: 4.0, loops: false),
                                 perch: perch)
            return
        }
        if reason == .notHungry, !sprites.full.isEmpty {
            let f = sprites.full
            let frames = f.count >= 6 ? [f[0], f[1], f[2], f[3], f[3], f[4], f[4], f[5]] : f
            transitionToReacting(clip: Clip(frames: frames, fps: 4.2, loops: false),
                                 perch: perch)
            return
        }
        let previousFacing = facingRight
        facingRight.toggle()
        transitionToReacting(clip: Clip(frames: [sim.mood == .sad ? sprites.sad : sprites.idle],
                                        fps: 1 / 1.1, loops: false),
                             restoreFacing: previousFacing,
                             perch: perch)
    }

    /// Stand still.
    func stay(for seconds: Double) {
        if case .resting(var ctx) = state, ctx.microAction == nil {
            ctx.restUntil = simTime + seconds
            state = .resting(ctx)
        } else {
            transitionToResting(duration: seconds)
        }
    }

    /// Put down whatever she was doing and come back to the floor (or stay perched if
    /// she was simply clicked on a still-valid window edge).
    func settle(screen: NSRect) {
        interactionTarget = nil
        isWatchingForToss = false
        if startPendingFocusCelebrationIfNeeded(in: screen) { return }
        if case .dragged(let ctx) = state, let sleep = ctx.sleepBeforeDrag {
            transition(to: .sleeping(sleep))
            return
        }
        if case .dragged(let ctx) = state,
           let saved = ctx.perchBeforeDrag,
           validateActivePerch(saved, allowCornerEdge: saved.rimAction != nil) != nil {
            resumePerchedAfterInterruption(saved, in: screen, fallIfLost: false)
            return
        }
        if keepsQuiet {
            settleForFocus(in: screen)
            return
        }
        if !landIfUnsupported(in: screen) { stay(for: 1) }
    }

    /// Arrive from off screen. Used once, on the very first launch.
    func flyIn(from origin: CGPoint, to destination: CGPoint) {
        position = origin
        flyTo(destination)
    }

    /// Pleased with herself — after a game or Focus session she has just finished.
    func celebrate(cycles: Int = 2) {
        if !sprites.headbob.isEmpty {
            transitionToReacting(clip: makeHeadbobClip(cycles: cycles, perched: false))
        } else {
            transitionToReacting(clip: Clip(frames: sprites.petted + [sprites.idle],
                                            fps: 6, loops: false))
        }
    }

    // MARK: - Focus Companion

    /// Settle Coco quietly onto a window edge or bottom screen corner for a Focus session.
    func beginFocus(now: Date = Date(), in screen: NSRect) {
        _ = now
        pendingFocusCelebration = false
        interactionTarget = nil
        isWatchingForToss = false
        pendingFluffOnLanding = false
        nextFocusMicroActionAt = simTime + Double.random(in: 25...55)
        if case .dragged = state { return }
        if sim.sleep != .awake { return }

        if let perch = currentActivePerch(),
           validateActivePerch(perch, allowCornerEdge: perch.rimAction != nil) != nil {
            resumePerchedAfterInterruption(perch, in: screen, fallIfLost: false)
            return
        }
        if case .perchingApproach(let flight) = state,
           Perches.validate(perchID: flight.perchID,
                            footX: flight.footX,
                            expectedTopY: flight.landing.y,
                            in: availablePerches) != nil {
            return
        }
        settleForFocus(in: screen)
    }

    /// Keep out of the way while a camera is on, just as during Focus. In the middle of a
    /// game she only takes note, and settles when it ends.
    func beginCall(in screen: NSRect, midGame: Bool = false) {
        guard !isOnCall else { return }
        let wasQuiet = keepsQuiet
        isOnCall = true
        if !wasQuiet, !midGame { beginFocus(in: screen) }
    }

    func endCall() {
        guard isOnCall else { return }
        isOnCall = false
        if !keepsQuiet { cancelFocus() }
    }

    /// Resume normal autonomous behaviour after Focus is stopped early.
    func cancelFocus(now: Date = Date()) {
        _ = now
        pendingFocusCelebration = false
        switch state {
        case .perched(var perch):
            perch.leaveAt = simTime + Double.random(in: 10...28)
            perch.nextMicroActionAt = simTime + Double.random(in: 3.2...7.5)
            state = .perched(perch)
        case .resting(var ctx):
            ctx.restUntil = simTime + Double.random(in: 2...5)
            state = .resting(ctx)
        default:
            break
        }
    }

    /// Fly into view and celebrate with musical notes to signal a Focus break without popups.
    func completeFocus(now: Date = Date(), in screen: NSRect) {
        _ = now
        // Nor does she fly across the screen in the middle of a call.
        guard sim.sleep == .awake, !isOnCall else {
            pendingFocusCelebration = false
            return
        }
        pendingFocusCelebration = true
        interactionTarget = nil
        isWatchingForToss = false
        pendingFluffOnLanding = false
        if case .dragged = state { return }

        let destination = focusCelebrationTarget(in: screen)
        if currentActivePerch() != nil {
            startPerchTakeoff(startled: false, in: screen,
                              destination: destination, forFocusCelebration: true)
        } else {
            flyTo(destination, forFocusCelebration: true)
        }
    }

    private func startPendingFocusCelebrationIfNeeded(in screen: NSRect) -> Bool {
        guard pendingFocusCelebration else { return false }
        flyTo(focusCelebrationTarget(in: screen), forFocusCelebration: true)
        return true
    }

    private func settleForFocus(in screen: NSRect) {
        if let choice = chooseFocusPerch(in: screen) {
            startPerchApproach(to: choice, in: screen, placedByHuman: false)
            return
        }
        let corner = focusCornerTarget(in: screen)
        if hypot(position.x - corner.x, position.y - corner.y) <= 18 {
            position = corner
            facingRight = position.x < screen.midX
            transitionToResting()
        } else if abs(position.y - corner.y) <= 10, abs(position.x - corner.x) < 260,
                  isOnGround(in: screen) {
            walkTo(x: corner.x, mode: .stroll)
        } else {
            flyTo(corner)
        }
    }

    private func chooseFocusPerch(in screen: NSRect) -> PerchTarget? {
        // Front to back, so the Dock comes last: only for want of a window.
        let candidates = usablePerchCandidates(in: screen)
        guard !candidates.isEmpty else { return nil }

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
        let limit = originBounds(in: screen).x
        return (bottomPoint(nearX: limit.lowerBound + 12, in: screen),
                bottomPoint(nearX: limit.upperBound - 12, in: screen))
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
        let floor = lowestFloor(in: screen)
        let centreOffset = bodyCentre.x - position.x
        let midOriginX = screen.midX - centreOffset
        var destX = min(max(midOriginX + Double.random(in: -65...65), limit.x.lowerBound), limit.x.upperBound)
        if hypot(destX - position.x, floor - position.y) < 85 {
            let midpoint = (limit.x.lowerBound + limit.x.upperBound) / 2
            let shift = position.x < midpoint ? 150.0 : -150.0
            destX = min(max(position.x + shift, limit.x.lowerBound), limit.x.upperBound)
        }
        return CGPoint(x: destX, y: lowestFloor(in: screen))
    }

    private func pickFocusMicroAction() -> IdleMicroAction? {
        nextFocusMicroActionAt = simTime + Double.random(in: 35...75)
        guard !isDrowsy else { return nil }
        var pool: [(action: IdleMicroAction, weight: Double)] = []
        if !isCarrying, !sprites.perchPreen.isEmpty { pool.append((.preening, 0.45)) }
        if !sprites.stretch.isEmpty { pool.append((.stretching, 0.35)) }
        if !sprites.fluff.isEmpty, sim.mood != .sad, simTime >= nextFluffAt { pool.append((.fluffing, 0.20)) }
        let total = pool.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var roll = Double.random(in: 0..<total)
        for entry in pool {
            if roll < entry.weight { return entry.action }
            roll -= entry.weight
        }
        return pool.last?.action
    }

    private func playFocusMicroAction(_ action: IdleMicroAction) {
        switch action {
        case .preening:
            playPreenClip()
        case .stretching:
            animator.play(makeStretchClip())
        case .fluffing:
            playFluffClip()
        case .chirping, .foraging, .dancing:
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

    /// She has a packet in her beak: nothing that needs it, or that turns her head away.
    var isCarrying = false
    /// Someone is holding a file out to her, or reaching for the packet: she keeps still and
    /// watches, instead of taking fright.
    var attentionPoint: CGPoint?

    /// False if she is in the middle of something that has to finish by itself.
    private func attend(to point: CGPoint, in screen: NSRect) -> Bool {
        switch state {
        case .resting(var ctx):
            if ctx.microAction != nil { return false }
            if !canHover(in: screen), landIfUnsupported(in: screen) { return true }
            ctx.restUntil = simTime + 1
            state = .resting(ctx)
        case .walking:
            transitionToResting(duration: 1)
        case .flying(let ctx) where ctx.startledUntil == nil && !ctx.forFocusCelebration && canHover(in: screen):
            transitionToResting(duration: 1)
        case .wary(let ctx):
            if let perch = ctx.perch {
                resumePerchedAfterInterruption(perch, in: screen, fallIfLost: true)
                return true
            }
            transitionToResting(duration: 1)
        case .perched(var perch):
            guard perch.microAction == nil,
                  validateActivePerch(perch, allowCornerEdge: perch.rimAction != nil) != nil
            else { return false }
            if perch.rimAction != nil {
                guard case .walking = perch.rimAction else { return false }
                resumePerchedAfterInterruption(perch, in: screen, fallIfLost: true)
                return true
            }
            perch.leaveAt = max(perch.leaveAt, simTime + 2)
            perch.nextMicroActionAt = max(perch.nextMicroActionAt, simTime + 1)
            state = .perched(perch)
        default:
            return false
        }
        // Not when it is right over her: she would turn back and forth.
        if abs(point.x - bodyCentre.x) > 12 { face(toward: point.x) }
        return true
    }

    /// The hand that has just fed or petted her is welcome.
    func welcomeCursor() { cursorIsWelcome = true }

    // MARK: - Space Switch Arrival

    /// How `AppDelegate` should present `CocoPanel` on the newly activated Space.
    enum SpaceArrival: Equatable {
        /// Coco starts off-screen and flies onto the new Space. `needsEdgeFade` is true
        /// when the chosen display edge borders another monitor, so a short alpha fade
        /// hides her off-screen spawn from the adjacent screen.
        case flyIn(fromEdge: Perches.Edge, needsEdgeFade: Bool)
        /// Calm, non-distracting fade-in used while sleeping or in Focus mode.
        case fadeIn
        /// Immediate re-attachment (e.g. mid-drag).
        case instant
    }

    private static let spaceEntryFlareDuration = 0.18

    /// Prepare Coco to appear on a newly activated macOS Space.
    ///
    /// Awake, she starts just beyond the nearest outer monitor bezel and swoops onto the
    /// new Space (landing on a window perch if a good one sits on that side, otherwise on
    /// the outer floor third). Asleep or in Focus mode, she settles quietly on a valid
    /// surface on the new Space and asks the caller for a soft fade-in instead of flying.
    @discardableResult
    func arriveOnNewSpace(visibleScreen: NSRect,
                          fullScreen: NSRect,
                          entryEdge: Perches.Edge? = nil,
                          openEdges: Set<Perches.Edge> = [.left, .right],
                          cursor: CGPoint) -> SpaceArrival {
        if case .dragged = state { return .instant }

        interactionTarget = nil
        isWatchingForToss = false
        pendingFluffOnLanding = false

        if sim.sleep != .awake {
            settleSleepingOnNewSpace(in: visibleScreen)
            return .fadeIn
        }

        if keepsQuiet {
            settleFocusSilentlyOnNewSpace(in: visibleScreen)
            return .fadeIn
        }

        let wasPerched: Bool
        switch state {
        case .perched, .perchingApproach, .perchTakeoff:
            wasPerched = true
        case .spaceEntry(let existing):
            wasPerched = existing.targetPerch != nil
        case .wary(let ctx):
            wasPerched = ctx.perch != nil
        case .reacting(let ctx):
            wasPerched = ctx.perch != nil
        default:
            wasPerched = false
        }

        let edge: Perches.Edge
        let needsEdgeFade: Bool
        if let forcedEdge = entryEdge {
            edge = forcedEdge
            needsEdgeFade = !openEdges.contains(forcedEdge)
        } else {
            let preferredEdge: Perches.Edge = screenAnchorPoint.x <= visibleScreen.midX ? .left : .right
            if openEdges.contains(preferredEdge) {
                edge = preferredEdge
                needsEdgeFade = false
            } else if let alternate = openEdges.first {
                edge = alternate
                needsEdgeFade = false
            } else {
                edge = preferredEdge
                needsEdgeFade = true
            }
        }

        let startX = offScreenStartX(for: edge, fullScreen: fullScreen)
        let limit = originBounds(in: visibleScreen)

        let chosenPerch: PerchTarget? = (wasPerched || Double.random(in: 0...1) < 0.45)
            ? chooseSpaceEntryPerch(enteringFrom: edge,
                                    allowOppositeHalf: wasPerched,
                                    cursor: cursor,
                                    in: visibleScreen)
            : nil

        let landing: CGPoint
        let startY: Double
        let targetPerch: SpaceEntryPerch?
        if let perchChoice = chosenPerch {
            landing = perchChoice.landing
            startY = min(max(landing.y + Double.random(in: 35...85), limit.y.lowerBound),
                         limit.y.upperBound)
            targetPerch = SpaceEntryPerch(id: perchChoice.perch.id,
                                          footX: perchChoice.footX)
        } else {
            landing = chooseSpaceEntryFloorTarget(enteringFrom: edge,
                                                  cursor: cursor,
                                                  in: visibleScreen)
            startY = min(max(landing.y + Double.random(in: 85...155), limit.y.lowerBound),
                         limit.y.upperBound)
            targetPerch = nil
        }

        let start = CGPoint(x: startX, y: startY)
        let distance = hypot(landing.x - start.x, landing.y - start.y)
        let duration = max(0.55, min(1.05, distance / Self.spaceEntrySpeed))
        let apexY = min(max(start.y, landing.y) + 28.0, limit.y.upperBound)
        let control = CGPoint(x: start.x + (landing.x - start.x) * 0.60, y: apexY)

        position = start
        facingRight = (edge == .left)

        let flight = SpaceEntryFlight(start: start,
                                      control: control,
                                      landing: landing,
                                      duration: duration,
                                      elapsed: 0,
                                      phase: .gliding,
                                      targetPerch: targetPerch)
        transition(to: .spaceEntry(flight))
        return .flyIn(fromEdge: edge, needsEdgeFade: needsEdgeFade)
    }

    /// How far outside the screen's bounds she may be before she counts as lost. Covers
    /// the few points by which resting on the floor and `originBounds` disagree.
    private static let offScreenTolerance = 24.0

    /// Bring her back when the displays changed and left her, or wherever she was headed,
    /// outside `screen`. Returns whether she had to be moved.
    @discardableResult
    func returnToScreen(_ screen: NSRect) -> Bool {
        var spots = [position]
        switch state {
        case .dragged:                       return false
        case .walking(let ctx):              spots.append(ctx.target)
        case .flying(let ctx):               spots.append(ctx.target)
        case .perchTakeoff(let departure):   spots.append(departure.destination)
        case .perchingApproach(let flight):  spots.append(flight.landing)
        // Starts beyond the bezel on purpose: only where she lands matters.
        case .spaceEntry(let flight):        spots = [flight.landing]
        case .sleeping(let ctx):             if let landing = ctx.landing { spots.append(landing) }
        default:                             break
        }
        let limit = originBounds(in: screen)
        let slack = Self.offScreenTolerance
        let isInside = spots.allSatisfy {
            $0.x >= limit.x.lowerBound - slack && $0.x <= limit.x.upperBound + slack
                && $0.y >= limit.y.lowerBound - slack && $0.y <= limit.y.upperBound + slack
        }
        if isInside { return false }

        if sim.sleep != .awake {
            settleSleepingOnNewSpace(in: screen)
        } else if keepsQuiet {
            settleFocusSilentlyOnNewSpace(in: screen)
        } else {
            position = bottomPoint(nearX: position.x, in: screen)
            transitionToResting()
        }
        return true
    }

    private func settleSleepingOnNewSpace(in screen: NSRect) {
        let limit = originBounds(in: screen)
        let clampedX = min(max(position.x, limit.x.lowerBound), limit.x.upperBound)
        let footX = centreX(forOriginX: clampedX, facingRight: facingRight)
        var landing = bottomPoint(nearX: clampedX, in: screen)
        var chosenPerch = dock(in: screen)

        if case .sleeping(let existing) = state,
           let existingPerch = existing.perch,
           let valid = Perches.validate(perchID: existingPerch.id,
                                        footX: footX,
                                        expectedTopY: existingPerch.frame.maxY,
                                        in: availablePerches) {
            chosenPerch = valid
            landing = CGPoint(x: clampedX, y: Double(valid.frame.maxY))
        } else if let perch = availablePerches.first(where: {
            $0.supportsFoot(footX, allowFullTopEdge: false) &&
            $0.frame.maxY >= lowestFloor(in: screen) &&
            $0.frame.maxY + sprites.idle.drawnBounds.height * scale <= screen.maxY
        }) {
            chosenPerch = perch
            landing = CGPoint(x: clampedX, y: Double(perch.frame.maxY))
        }

        position = landing
        transition(to: .sleeping(SleepingContext(landing: landing, perch: chosenPerch, arrived: true)))
    }

    private func settleFocusSilentlyOnNewSpace(in screen: NSRect) {
        nextFocusMicroActionAt = simTime + Double.random(in: 30...65)
        if let choice = chooseFocusPerch(in: screen) {
            position = choice.landing
            facingRight = bodyCentre.x < screen.midX
            let perch = ActivePerch(
                id: choice.perch.id,
                footX: choice.footX,
                topY: choice.landing.y,
                windowMinX: Double(choice.perch.frame.minX),
                windowMaxX: Double(choice.perch.frame.maxX),
                leaveAt: simTime + Double.random(in: 45...90),
                nextMicroActionAt: simTime + Double.random(in: 30...65),
                microAction: nil,
                mood: sim.mood,
                drowsy: isDrowsy
            )
            transition(to: .perched(perch))
            return
        }
        let corner = focusCornerTarget(in: screen)
        position = corner
        facingRight = position.x < screen.midX
        transitionToResting()
    }

    private func offScreenStartX(for edge: Perches.Edge, fullScreen: NSRect) -> Double {
        let flightFrames = sprites.fly.isEmpty ? [sprites.idle] : sprites.fly
        let maxDrawnX = flightFrames.map { Double($0.drawnBounds.maxX) }.max()
            ?? Double(sprites.idle.drawnBounds.maxX)
        let pad = 8.0
        switch edge {
        case .left:
            return Double(fullScreen.minX) - maxDrawnX * scale - pad
        case .right:
            return Double(fullScreen.maxX) - (Double(Canvas.width) - maxDrawnX) * scale + pad
        }
    }

    private func chooseSpaceEntryPerch(enteringFrom edge: Perches.Edge,
                                       allowOppositeHalf: Bool,
                                       cursor: CGPoint,
                                       in screen: NSRect) -> PerchTarget? {
        let candidates = usablePerchCandidates(in: screen)
        guard !candidates.isEmpty else { return nil }

        let preferLeft = (edge == .left)
        let approachRight = preferLeft

        func pickSpot(from candidate: (perch: Perch, spans: [ClosedRange<Double>]),
                      restrictToEnteringHalf: Bool) -> PerchTarget? {
            let edgeY = Double(candidate.perch.frame.maxY)
            for span in candidate.spans {
                let inset = min(26.0, (span.upperBound - span.lowerBound) * 0.25)
                let lo = span.lowerBound + inset
                let hi = span.upperBound - inset
                guard lo <= hi else { continue }
                let clampedFoot: Double
                if restrictToEnteringHalf {
                    let halfLo = preferLeft ? lo : max(lo, Double(screen.midX))
                    let halfHi = preferLeft ? min(hi, Double(screen.midX)) : hi
                    guard halfLo <= halfHi else { continue }
                    clampedFoot = preferLeft
                        ? min(halfHi, halfLo + Double.random(in: 0...min(60, halfHi - halfLo)))
                        : max(halfLo, halfHi - Double.random(in: 0...min(60, halfHi - halfLo)))
                } else {
                    clampedFoot = preferLeft ? lo : hi
                }
                if hypot(clampedFoot - cursor.x, edgeY + 40 - cursor.y) < effectivePersonalSpace + 30 {
                    continue
                }
                let landing = perchLandingPoint(footX: clampedFoot,
                                                topY: edgeY,
                                                approachRight: approachRight,
                                                in: screen)
                return PerchTarget(perch: candidate.perch, footX: clampedFoot, landing: landing)
            }
            return nil
        }

        for candidate in candidates.prefix(4) {
            if let hit = pickSpot(from: candidate, restrictToEnteringHalf: true) {
                return hit
            }
        }
        if allowOppositeHalf {
            for candidate in candidates.prefix(4) {
                if let hit = pickSpot(from: candidate, restrictToEnteringHalf: false) {
                    return hit
                }
            }
        }
        return nil
    }

    private func chooseSpaceEntryFloorTarget(enteringFrom edge: Perches.Edge,
                                             cursor: CGPoint,
                                             in screen: NSRect) -> CGPoint {
        let limit = originBounds(in: screen).x
        let entersLeft = edge == .left
        // The Dock may hold her to a narrower stretch than the screen, so what counts is how far
        // the cursor is from where she would really land.
        func landing(_ fraction: Double) -> (point: CGPoint, distance: Double) {
            let along = entersLeft ? fraction : 1 - fraction
            let point = bottomPoint(nearX: limit.lowerBound + (limit.upperBound - limit.lowerBound) * along,
                                    in: screen)
            let centre = centreX(forOriginX: point.x, facingRight: entersLeft)
            return (point, hypot(centre - cursor.x, point.y + 40 - cursor.y))
        }
        // Near the side she comes in from, if the cursor leaves her room there.
        let options = [Double.random(in: 0.06...0.24), 0.28, 0.05, 0.5, 0.75].map(landing)
        let clear = options.first { $0.distance >= effectivePersonalSpace + 30 }
        return (clear ?? options.max { $0.distance < $1.distance }!).point
    }

    private func advanceSpaceEntry(_ initialFlight: SpaceEntryFlight, dt: Double, screen: NSRect) {
        var flight = initialFlight

        if let perch = flight.targetPerch,
           Perches.validate(perchID: perch.id,
                            footX: perch.footX,
                            expectedTopY: flight.landing.y,
                            in: availablePerches) == nil {
            flyTo(safeFloorTarget(in: screen))
            return
        }
        // The Dock came up over where she was going to land.
        if flight.targetPerch == nil, isBelowDock(flight.landing, in: screen) {
            flyTo(bottomPoint(nearX: flight.landing.x, in: screen))
            return
        }

        switch flight.phase {
        case .gliding, .flaring:
            flight.elapsed += dt
            let rawT = min(1.0, flight.elapsed / flight.duration)
            // Quadratic ease-out: Coco crosses the bezel already at cruising speed and
            // brakes smoothly as she reaches her landing spot.
            let t = rawT * (2.0 - rawT)
            let u = 1.0 - t

            position = CGPoint(
                x: u * u * flight.start.x + 2 * u * t * flight.control.x + t * t * flight.landing.x,
                y: u * u * flight.start.y + 2 * u * t * flight.control.y + t * t * flight.landing.y
            )

            let remaining = max(0, flight.duration - flight.elapsed)
            if flight.phase == .gliding, remaining <= Self.spaceEntryFlareDuration {
                flight.phase = .flaring
                if let flare = sprites.perchLand.first {
                    animator.play(.still(flare))
                }
            }

            if rawT >= 1.0 {
                position = flight.landing
                let settleFrames = Array(sprites.perchLand.dropFirst())
                if !settleFrames.isEmpty {
                    flight.phase = .touchingDown
                    state = .spaceEntry(flight)
                    animator.play(Clip(frames: settleFrames, fps: 10.0, loops: false))
                } else {
                    finishSpaceEntry(flight: flight, screen: screen)
                }
            } else {
                state = .spaceEntry(flight)
            }

        case .touchingDown:
            position = flight.landing
            if animator.isFinished {
                finishSpaceEntry(flight: flight, screen: screen)
            }
        }
    }

    private func finishSpaceEntry(flight: SpaceEntryFlight, screen: NSRect) {
        if pendingFocusCelebration {
            pendingFocusCelebration = false
            facingRight = bodyCentre.x < screen.midX
            celebrateFocus()
            return
        }
        if let target = flight.targetPerch,
           let window = Perches.validate(perchID: target.id,
                                         footX: target.footX,
                                         expectedTopY: flight.landing.y,
                                         in: availablePerches) {
            let staySeconds = isDrowsy
                ? Double.random(in: 30...60)
                : stayLength(Self.perchStay)
            let perch = ActivePerch(
                id: target.id,
                footX: target.footX,
                topY: flight.landing.y,
                windowMinX: Double(window.frame.minX),
                windowMaxX: Double(window.frame.maxX),
                leaveAt: simTime + staySeconds,
                nextMicroActionAt: simTime + Double.random(in: 3.2...7.5),
                microAction: nil,
                mood: sim.mood,
                drowsy: isDrowsy
            )
            transition(to: .perched(perch))
            return
        }
        transitionToResting()
    }
}

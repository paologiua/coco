import AppKit
import Testing
@testable import Coco

@MainActor
struct BehaviourTests {
    /// Fixed, and not her birthday: on that day she is happy whatever a test starves her of.
    let now = Date(timeIntervalSince1970: 1_757_000_000)
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    /// Named rather than interchangeable, so a test can tell which clip is playing.
    ///
    /// `inset` shifts where the sprite is drawn inside the canvas. The flight frames
    /// use it so that they do NOT all share a drawn centre: with one shape for every
    /// frame, anything reading the current frame's geometry looks stable in a test and
    /// swings with the wingbeat in the app.
    func fixture(_ name: String, inset: CGFloat = 0, lift: CGFloat = 0) throws -> Sprite {
        let key = "\(name) \(inset) \(lift)"
        if let made = Self.fixtures[key] { return made }
        let image = NSImage(size: Canvas.size)
        image.lockFocus()
        NSColor.green.setFill()
        // Shaped like the real thing rather than filling the canvas: she occupies about
        // 105 by 82 of a 208 by 168 canvas, sitting on the floor margin with sky above
        // her head. A fixture that fills the canvas hides every bug about the gap
        // between her drawing and her window — which is most of the geometry here.
        //
        // `inset` is anchored left so a bigger one moves the drawn CENTRE right, and
        // `lift` does the same vertically: the real flight frames' centres differ by
        // about ten points across a wingbeat, and a fixture where they do not differ
        // proves nothing about the code that has to cope with it.
        NSRect(x: 51 + inset, y: 27 + lift, width: 105 - inset, height: 81 - lift).fill()
        image.unlockFocus()
        let sprite = try #require(Sprite(name: name, source: image))
        Self.fixtures[key] = sprite
        return sprite
    }

    /// Drawing them is most of what a test costs, and they never change.
    @MainActor private static var fixtures: [String: Sprite] = [:]

    func makeDriver(_ sim: Simulation, withPerchPreen: Bool = false,
                    withPerchLand: Bool = false,
                    withPerchNibble: Bool = false,
                    withBudgieAnims: Bool = false,
                    withAirCatch: Bool = false,
                    withRefusalAnims: Bool = false) throws -> BehaviourDriver {
        func many(_ stem: String, _ count: Int) throws -> [Sprite] {
            try (0..<count).map { try fixture("\(stem)_\($0)") }
        }
        let sprite = try fixture("idle")
        let set = BehaviourDriver.SpriteSet(idle: sprite, sad: try fixture("sad"),
                                           blink: try many("blink", 4),
                                           petted: try many("petted", 4),
                                           walk: try many("walk", 4),
                                           fly: try (0..<4).map {
                                               try fixture("fly_\($0)", inset: CGFloat($0) * 12,
                                                           lift: CGFloat($0) * 9)
                                           },
                                           peck: try many("peck", 8),
                                           struggle: try many("struggle", 8),
                                           perchLand: withPerchLand ? try many("perch_land", 4) : [],
                                           perchPreen: withPerchPreen ? try many("perch_preen", 4) : [],
                                           perchNibble: withPerchNibble ? try many("perch_nibble", 4) : [],
                                           stretch: withBudgieAnims ? try many("stretch", 4) : [],
                                           fluff: withBudgieAnims ? try many("fluff", 4) : [],
                                           headbob: withBudgieAnims ? try many("headbob", 4) : [],
                                           airCatch: withAirCatch ? try many("air_catch", 4) : [],
                                           tired: withRefusalAnims ? try many("tired", 6) : [],
                                           full: withRefusalAnims ? try many("full", 6) : [],
                                           hatted: [:])
        return BehaviourDriver(sim: sim, sprites: set,
                               canvasSize: CGSize(width: Double(Canvas.width),
                                                  height: Double(Canvas.stageHeight)), scale: 1,
                               start: CGPoint(x: 300, y: 400))
    }

    @Test func sheReachesOfferedFoodInsteadOfHangingInTheAir() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        // The food is aimed at her body. Reading that from the frame being drawn made
        // it move with every wingbeat, so the target slid out from under her on each
        // tick, she never landed inside the tolerance, and she hung there flapping.
        driver.interactionTarget = CGPoint(x: 600, y: 300)

        var arrived = false
        for i in 0..<400 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -9000, y: -9000), screen: screen)
            if driver.behaviour != .flying { arrived = true; break }
        }
        #expect(arrived, "still flying after 20 seconds of chasing a fixed point")
    }

    @Test func offeredFoodSheSettlesBesideItRatherThanCirclingIt() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.needs.hunger = 40
            return state
        }())
        let driver = try makeDriver(sim)
        driver.interactionStyle = .waitBeside
        let mouse = CGPoint(x: 700, y: 300)

        // Exactly what the app does every tick while food is out: re-aim at a point
        // beside the hand, on whichever side of it she currently is.
        var settled = 0
        for i in 0..<600 {
            let side = driver.bodyCentre.x < mouse.x ? -1.0 : 1.0
            driver.interactionTarget = CGPoint(x: mouse.x + side * 65, y: mouse.y)
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: mouse, screen: screen)
            settled = driver.behaviour == .flying ? 0 : settled + 1
            if settled > 20 { break }
        }
        #expect(settled > 20,
                "never settled: still \(driver.behaviour) at \(Int(driver.position.x))")
    }

    @Test func theHoopIsPlayableInTheMiddleOfTheScreen() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        var game = HoopGame()
        driver.interactionStyle = .chase
        var scored = false
        for i in 0..<1200 {
            driver.interactionTarget = game.target(bird: driver.bodyCentre, hoop: CGPoint(x: 500, y: 400),
                                                   opening: AppDelegate.hoopOpening,
                                                   reach: driver.reachableCentreX(in: screen))
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -9000, y: -9000), screen: screen)
            if game.passes >= 1 { scored = true; break }
        }
        #expect(scored, "non ha mai attraversato l'anello in 60 secondi")
    }

    @Test func theAimCentresHerFlyingSilhouetteRatherThanHerWings() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)

        // She only ever enters the hoop in flight, so what has to sit in the middle of
        // it is the band of canvas her wingbeat sweeps — the union of the flight
        // frames, top of the highest to bottom of the lowest.
        func screenY(canvas: Double) -> Double {
            driver.position.y - Double(Canvas.floorMargin) + (Double(Canvas.height) - canvas)
        }
        let lo = driver.sprites.fly.map(\.drawnBounds.minY).min()!
        let hi = driver.sprites.fly.map(\.drawnBounds.maxY).max()!
        let silhouetteCentre = (screenY(canvas: lo) + screenY(canvas: hi)) / 2

        // Where the ring ends up, given the driver is asked to put bodyCentre one
        // offset below it.
        let ringCentre = driver.bodyCentre.y + driver.flightAimOffset

        #expect(abs(ringCentre - silhouetteCentre) < 1,
                "la sagoma di volo non e' centrata nell'anello: scarto \(silhouetteCentre - ringCentre)")

        // And it is NOT the average of the frames' own centres, which is the mistake
        // this replaced: those centres swing with the wings while the bird holds still.
        let meanOfCentres = driver.sprites.fly.map(\.drawnCentre.y)
            .reduce(0, +) / Double(driver.sprites.fly.count)
        let wingAim = (driver.sprites.idle.drawnCentre.y - meanOfCentres) * 1
        if abs(wingAim - driver.flightAimOffset) < 0.001 {
            Issue.record("l'obiettivo coincide con la media dei centri: il fixture non distingue i due casi")
        }
    }

    @Test func theHoopIsPlayableHighOnTheScreen() throws {
        // Her window is 209 points tall and she fills 82 of them, so clamping the
        // WINDOW to the screen walled her body out of the top 168 points of it. Held up
        // there the hoop was somewhere she could not go: she stopped a hundred points
        // short, gave up, and hung in the air well below the ring — reported as
        // stopping as soon as she reached it and never centring on it.
        // Not right against the top: she is 82 points tall, so a ring centred within
        // about 66 of the edge would need her head off the screen, and that is a real
        // limit rather than a bug. These two sit inside it, and both were out of reach
        // when the window rather than the bird was being kept on screen.
        for y in [screen.maxY - 200, screen.maxY - 130] {
            let sim = Simulation(state: .fresh(now: now))
            let driver = try makeDriver(sim)
            var game = HoopGame()
            let hoop = CGPoint(x: 500, y: y)
            driver.interactionStyle = .chase
            var closest = Double.infinity
            for i in 0..<1200 {
                driver.interactionTarget = game.target(bird: driver.bodyCentre, hoop: hoop,
                                                       opening: AppDelegate.hoopOpening,
                                                       reach: driver.reachableCentreX(in: screen))
                driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                            cursor: CGPoint(x: -9000, y: -9000), screen: screen)
                closest = min(closest, abs(driver.bodyCentre.y - hoop.y))
                if game.passes >= 1 { break }
            }
            #expect(game.passes >= 1,
                    "anello a y=\(Int(y)): mai attraversato, si e' fermata a \(Int(closest)) punti")
        }
    }

    @Test func anImpossibleHoopLeavesHerOnTheFloorNotInTheAir() throws {
        // Held against an edge, the run-up is somewhere she cannot stand and the pass
        // cannot be made at all. What must not happen is her being abandoned mid-air
        // when the game gives up.
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        var game = HoopGame()
        driver.interactionStyle = .chase
        for i in 0..<400 {
            driver.interactionTarget = game.target(bird: driver.bodyCentre, hoop: CGPoint(x: 60, y: 400),
                                                   opening: AppDelegate.hoopOpening,
                                                   reach: driver.reachableCentreX(in: screen))
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -9000, y: -9000), screen: screen)
        }
        let strandedAt = driver.position.y
        driver.settle(screen: screen)
        // Does she come DOWN — not where she happens to be twenty seconds later, by
        // which time she may perfectly well have chosen to fly again.
        var lowest = driver.position.y
        for i in 0..<200 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(20 + Double(i) * 0.05),
                        cursor: CGPoint(x: -9000, y: -9000), screen: screen)
            lowest = min(lowest, driver.position.y)
        }
        #expect(strandedAt > screen.minY + 60, "il caso non riproduce l'abbandono a mezz'aria")
        #expect(lowest < screen.minY + 60,
                "non e' mai tornata a terra: piu' in basso y=\(Int(lowest))")
    }

    @Test func arrivingSomewhereSheStopsWorkingHerLegs() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)

        // Walk somewhere and get there. Arriving calls `rest` directly rather than
        // going through `enter`, so the walk cycle used to keep playing while she
        // stood still — invisible while walking was the resting pose slid sideways.
        var walked = false
        for i in 0..<20000 {
            driver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .walking { walked = true }
            if walked && driver.behaviour == .resting { break }
        }

        #expect(walked, "she never walked, so the test proved nothing")
        #expect(driver.behaviour == .resting)
        #expect(!driver.frame.name.hasPrefix("walk"),
                "still on \(driver.frame.name) after stopping")
    }

    @Test func walkStepsOnBothFeet() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        driver.moveTo(CGPoint(x: 400, y: screen.minY))
        var seen: Set<String> = []
        for i in 0..<20000 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .walking { seen.insert(driver.frame.name) }
        }
        #expect(seen.isSuperset(of: ["walk_0", "walk_1", "walk_2", "walk_3"]),
                "both steps of the cycle are played, saw \(seen.sorted())")
    }

    @Test func corneredAgainstAnEdgeSheFleesPastTheHand() throws {
        // Cornered, "away from the hand" is a move of a few points into the wall: she
        // arrives at once, lands still inside your reach, is startled again, and beats
        // her wings against the edge. The fix is that she goes PAST you instead, so
        // that — her ending up on the far side of the hand — is what this asserts.
        //
        // It used to count ticks, which was the wrong measure twice over: it described
        // the symptom rather than the fix, and once she began sometimes escaping on
        // foot, which is slower than flying, the threshold started failing on the runs
        // where she ran.
        for trial in 0..<12 {
            let sim = Simulation(state: .fresh(now: now))
            let driver = try makeDriver(sim)
            let wall = screen.maxX - Double(Canvas.width)
            driver.moveTo(CGPoint(x: wall, y: screen.minY))
            driver.stay(for: 30)
            let hand = CGPoint(x: driver.bodyCentre.x - 80, y: driver.bodyCentre.y)

            var escaped = false
            for i in 0..<400 {
                driver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                            cursor: hand, screen: screen)
                if hypot(driver.bodyCentre.x - hand.x, driver.bodyCentre.y - hand.y)
                    > BehaviourDriver.personalSpace {
                    escaped = true
                    break
                }
            }
            #expect(escaped, "prova \(trial): non si e' mai liberata dalla mano")
            #expect(driver.bodyCentre.x < hand.x,
                    "prova \(trial): e' rimasta dal lato del muro invece di passare oltre la mano")
        }
    }

    @Test func releasedSheFliesOffInsteadOfDropping() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 500, y: 400))
        // Dragged, she is wrestling with the hand, not flying along under it.
        #expect(driver.frame.name.hasPrefix("struggle"))

        driver.endDrag(screen: screen)
        #expect(driver.behaviour == .flying)
        let start = driver.position
        for _ in 0..<10 { driver.tick(dt: 0.1, now: now, cursor: .zero, screen: screen) }
        // Away and upward. Flying straight down to the floor under the hand is what
        // this replaced: with the wings beating it read as falling.
        #expect(driver.position.y > start.y, "e' caduta invece di volare via")
        #expect(abs(driver.position.x - start.x) > 100, "e' rimasta dove l'hanno lasciata")
    }

    @Test func sleepFliesDownBeforeClosingEyes() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        sim.putToSleep(at: now)
        driver.tick(dt: 0.1, now: now, cursor: .zero, screen: screen)
        #expect(driver.behaviour == .flying)
        #expect(driver.position.y < 400)
        for _ in 0..<40 { driver.tick(dt: 0.1, now: now, cursor: .zero, screen: screen) }
        #expect(driver.behaviour == .sleeping)
        #expect(driver.position.y == 0)
    }

    @Test func movingPerchStartlesInsteadOfFollowingWindow() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        let perch = Perch(id: 7, frame: CGRect(x: 100, y: 0, width: 500, height: 300))
        driver.availablePerches = [perch]
        sim.putToSleep(at: now)
        for _ in 0..<15 { driver.tick(dt: 0.1, now: now, cursor: .zero, screen: screen) }
        #expect(driver.behaviour == .sleeping)
        #expect(driver.position.y == 300)
        driver.availablePerches = []
        driver.tick(dt: 0.1, now: now, cursor: .zero, screen: screen)
        #expect(driver.behaviour == .flying)
        driver.tick(dt: 0.1, now: now, cursor: .zero, screen: screen)
        #expect(driver.position.y > 300)
    }

    @Test func interactionApproachesInsteadOfFleeingCursor() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        driver.interactionTarget = CGPoint(x: 500, y: 464)
        driver.tick(dt: 0.1, now: now, cursor: driver.bodyCentre, screen: screen)
        #expect(driver.position.x > 300)
        #expect(driver.behaviour == .flying)
        driver.beginDrag()
        #expect(driver.interactionTarget == nil)
    }

    /// The birthday shower was aimed with constants measured on the old 64-wide
    /// canvas. On a 208-wide one they put all fourteen pieces in one stack, low and
    /// well to the side of the bird they were meant to fall on.
    @Test func birthdayConfettiFallsOverTheBirdAndNotInOneStack() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        let box = driver.sprites.idle.drawnBounds
        let band = driver.confettiSource

        // Across her, so the shower covers the bird instead of piling on a point.
        #expect(band.minX >= box.minX && band.maxX <= box.maxX)
        #expect(band.width > box.width / 2)
        // And above her head. Stage y grows downward, and her head is the top of the
        // drawing once the particles' headroom is added.
        let head = Double(Canvas.particleHeadroom) + box.minY
        #expect(band.maxY < head)
        #expect(band.minY >= 0)
    }

    @Test func feedingDoesNotTurnTheWaitingHandIntoAThreat() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.needs.hunger = 50
            return state
        }())
        let driver = try makeDriver(sim)
        // On the ground, so that nothing but the hand could make her fly.
        driver.moveTo(CGPoint(x: 300, y: driver.floorY(in: screen)))
        let hand = driver.bodyCentre

        #expect(sim.feed() == .done)
        driver.interactionTarget = nil
        driver.eat()
        driver.welcomeCursor()
        driver.tick(dt: 1.3, now: now.addingTimeInterval(1.3), cursor: hand, screen: screen)
        driver.tick(dt: 0.1, now: now.addingTimeInterval(1.4), cursor: hand, screen: screen)

        #expect(sim.needs.hunger == 60)
        #expect(driver.behaviour != .flying)

        // The hand has not moved since it fed her, so it is still not a threat: this
        // used to expire on a three-second timer and she flew off from the person who
        // had just fed her.
        //
        // Park her first. `rest` schedules against the wall clock while `tick` takes an
        // injected date, so left alone she may decide to wander mid-test and the flight
        // she chooses is indistinguishable from a startle. Resting still startles.
        driver.stay(for: 60)
        driver.tick(dt: 0.1, now: now.addingTimeInterval(3.1), cursor: hand, screen: screen)
        driver.tick(dt: 0.1, now: now.addingTimeInterval(9.0), cursor: hand, screen: screen)
        #expect(driver.behaviour != .flying)

        // Withdrawing ends the welcome, and coming back is an ordinary approach.
        let away = CGPoint(x: hand.x + 400, y: hand.y)
        driver.tick(dt: 0.1, now: now.addingTimeInterval(9.1), cursor: away, screen: screen)
        driver.tick(dt: 0.1, now: now.addingTimeInterval(9.2), cursor: hand, screen: screen)
        // She leaves — on the wing or on foot, which she now chooses between. The point
        // is that a fresh approach startles her again, not how she answers it.
        #expect(driver.behaviour == .flying || driver.behaviour == .walking)
    }

    @Test func offeredFoodBroughtCloserDoesNotPushHerAway() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.needs.hunger = 50
            return state
        }())
        let driver = try makeDriver(sim)
        driver.interactionStyle = .waitBeside

        // Fly her over to the food, which sits 65 points to her right.
        var hand = CGPoint(x: driver.bodyCentre.x + 300, y: driver.bodyCentre.y)
        for step in 0..<200 {
            driver.interactionTarget = CGPoint(x: hand.x - 65, y: hand.y)
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(step) * 0.05),
                        cursor: hand, screen: screen)
        }
        let waiting = driver.bodyCentre
        #expect(driver.behaviour != .flying)
        #expect(abs(waiting.x - (hand.x - 65)) < 4)

        // Now bring the food to her, which is what a person actually does. She must
        // hold still: a standoff maintained against an approaching cursor retreats as
        // fast as the hand advances, so she could never be fed and read as fleeing.
        for step in 0..<15 {
            hand.x -= 4
            driver.interactionTarget = CGPoint(x: hand.x - 65, y: hand.y)
            driver.tick(dt: 0.05, now: now.addingTimeInterval(10 + Double(step) * 0.05),
                        cursor: hand, screen: screen)
        }
        #expect(driver.behaviour != .flying)
        #expect(abs(driver.bodyCentre.x - waiting.x) < 1)
        // And she is still inside the radius a click needs to feed her.
        #expect(hypot(driver.bodyCentre.x - hand.x,
                      driver.bodyCentre.y - hand.y) < BehaviourDriver.personalSpace)
    }

    @Test func foodCarriedOutOfReachIsWorthFollowing() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        driver.interactionStyle = .waitBeside

        var hand = CGPoint(x: driver.bodyCentre.x + 65, y: driver.bodyCentre.y)
        for step in 0..<40 {
            driver.interactionTarget = CGPoint(x: hand.x - 65, y: hand.y)
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(step) * 0.05),
                        cursor: hand, screen: screen)
        }
        #expect(driver.behaviour != .flying)

        hand.x += 400
        driver.interactionTarget = CGPoint(x: hand.x - 65, y: hand.y)
        driver.tick(dt: 0.05, now: now.addingTimeInterval(5), cursor: hand, screen: screen)
        #expect(driver.behaviour == .flying)
    }

    @Test func birdCanCompleteThreeHoopPassesBeforeTimeout() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        var game = HoopGame()
        let hoop = CGPoint(x: 500, y: 300)
        for tick in 0..<200 {
            // The scale the app actually ships, not a convenient one: the run-up, the
            // scoring band and the ring's size all derive from it.
            driver.interactionTarget = game.target(bird: driver.bodyCentre, hoop: hoop,
                                                   opening: AppDelegate.hoopOpening,
                                                   reach: driver.reachableCentreX(in: screen))
            driver.tick(dt: 0.1, now: now.addingTimeInterval(Double(tick) / 10),
                        cursor: hoop, screen: screen)
            if game.passes == 3 { break }
        }
        #expect(game.passes == 3)
    }

    // MARK: - Coming out of the egg

    /// The birthday bounce lifts her window a few points, and these tests are about
    /// points. Pinned off it rather than mocked, so they read the same in September.
    func notHerBirthday() -> SavedState {
        var state = SavedState.fresh(now: now)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now
        let parts = Calendar.current.dateComponents([.month, .day], from: tomorrow)
        state.birthdayMonth = parts.month
        state.birthdayDay = parts.day
        return state
    }

    /// The handover out of the hatching. Her window is 208x168 and the hatch sheet is
    /// 147x133, and she sits in a different place inside each, so handing over a window
    /// corner put her 45 points to the right of the egg she had just climbed out of.
    /// Landing is therefore expressed in drawn pixels, and this is the test that says so.
    @Test func sheLandsWithHerDrawnPixelsOnTheBoxSheIsGiven() throws {
        let sim = Simulation(state: notHerBirthday())
        let driver = try makeDriver(sim)

        // Where the last frame of the hatching drew her — nothing to do with a window.
        let bird = CGRect(x: 700, y: 64, width: 92, height: 83)
        driver.land(on: bird)

        // Where her drawn pixels now sit on screen. The canvas is bottom-aligned in the
        // taller stage, and `drawnBounds` runs top-down from the canvas ceiling, so the
        // gap under her feet is the canvas height minus the box's bottom edge.
        let origin = driver.displayPosition
        let box = driver.sprites.idle.drawnBounds
        let landed = CGRect(x: origin.x + box.minX,
                            y: origin.y + Double(Canvas.height) - box.maxY,
                            width: box.width, height: box.height)

        #expect(abs(landed.midX - bird.midX) <= 1)
        #expect(abs(landed.minY - bird.minY) <= 1)
    }

    /// What is handed over is the bird, not the frame around her. Most of a hatch frame
    /// is empty air, and measuring the frame is what made her jump.
    @Test func theHandoverBoxIsTheDrawnBirdAndNotTheFrameAroundHer() throws {
        let image = NSImage(size: NSSize(width: 147, height: 133))
        image.lockFocus()
        NSColor.green.setFill()
        // Shaped like the last real frame: low in the frame and off to one side.
        NSRect(x: 12, y: 4, width: 92, height: 83).fill()
        image.unlockFocus()

        let rect = Hatching.drawnRect(of: image, inPanelAt: CGPoint(x: 700, y: 60))
        #expect(rect == CGRect(x: 712, y: 64, width: 92, height: 83))

        let scaled = Hatching.drawnRect(of: image, inPanelAt: CGPoint(x: 700, y: 60),
                                        scale: Canvas.pointsPerPixel)
        #expect(scaled == CGRect(x: 700 + 12 * Canvas.pointsPerPixel,
                                 y: 60 + 4 * Canvas.pointsPerPixel,
                                 width: 92 * Canvas.pointsPerPixel,
                                 height: 83 * Canvas.pointsPerPixel))
    }

    /// No art, no measurement — but she still has to arrive somewhere sane rather than
    /// at the origin of the screen.
    @Test func aFrameWithNothingDrawnInItLandsHerWhereItWasRatherThanNowhere() throws {
        let blank = NSImage(size: NSSize(width: 147, height: 133))
        let rect = Hatching.drawnRect(of: blank, inPanelAt: CGPoint(x: 700, y: 60))
        #expect(rect.origin == CGPoint(x: 700, y: 60))
        #expect(rect.size == CGSize(width: 0, height: 0))
    }

    // MARK: - Expressive micro-behaviours

    @Test func drowsyBreathingHoldsEyesClosedLongerThanNormalBreathing() throws {
        let idle = try fixture("idle")
        let blink = try (0..<4).map { try fixture("blink_\($0)") }

        let normal = Clip.breathing(idle, blink: blink, seconds: 4, fps: 10)
        let drowsy = Clip.drowsyBreathing(idle, blink: blink, seconds: 3.2, fps: 8)

        let normalShutDuration = Double(normal.frames.filter { $0.name == "blink_2" }.count) / normal.fps
        let drowsyShutDuration = Double(drowsy.frames.filter { $0.name == "blink_2" }.count) / drowsy.fps

        #expect(drowsyShutDuration >= 0.8)
        #expect(drowsyShutDuration > normalShutDuration * 5)
    }

    @Test func drowsyCocoShowsHeavyBlinksAndEmitsSporadicZzz() throws {
        var state = SavedState.fresh(now: now)
        state.needs.energy = 25
        let sim = Simulation(state: state)
        let driver = try makeDriver(sim)

        #expect(driver.isDrowsy)

        var drowsyZzzCount = 0
        driver.onDrowsyZzz = { drowsyZzzCount += 1 }

        var consecutiveClosed = 0
        var maxConsecutiveClosed = 0
        let farCursor = CGPoint(x: -5000, y: -5000)

        for i in 0..<250 {
            driver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                        cursor: farCursor, screen: screen)
            if driver.frame.name == "blink_2" {
                consecutiveClosed += 1
                maxConsecutiveClosed = max(maxConsecutiveClosed, consecutiveClosed)
            } else {
                consecutiveClosed = 0
            }
        }

        #expect(maxConsecutiveClosed >= 6,
                "expected heavy closed-eye hold while drowsy, saw max \(maxConsecutiveClosed) ticks")
        #expect(drowsyZzzCount >= 1, "expected sporadic pre-sleep Zzz while drowsy")
    }

    @Test func groundPreeningPlaysOnFloorAndInterruptsOnCursorApproach() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchPreen: true)
        let farCursor = CGPoint(x: -5000, y: -5000)

        var sawGroundPreen = false
        var returnedToIdleAfterPreen = false

        for i in 0..<20000 {
            let t = now.addingTimeInterval(Double(i) * 0.1)
            driver.tick(dt: 0.1, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .resting && driver.frame.name.hasPrefix("perch_preen") {
                sawGroundPreen = true
            } else if sawGroundPreen && driver.behaviour == .resting && driver.frame.name == "idle" {
                returnedToIdleAfterPreen = true
                break
            }
        }

        #expect(sawGroundPreen, "expected Coco to preen on the floor while resting")
        #expect(returnedToIdleAfterPreen, "expected Coco to return to idle after ground preening")

        // Verify cursor proximity still interrupts ground preening immediately.
        var interrupted = false
        for i in 0..<20000 {
            let t = now.addingTimeInterval(300 + Double(i) * 0.1)
            driver.tick(dt: 0.1, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .resting && driver.frame.name.hasPrefix("perch_preen") {
                driver.tick(dt: 0.1, now: t.addingTimeInterval(0.1),
                            cursor: driver.bodyCentre, screen: screen)
                interrupted = driver.behaviour == .flying || driver.behaviour == .walking
                break
            }
        }
        #expect(interrupted, "ground preening should be interruptible by a close cursor")
    }

    @Test func happyCocoChirpsSpontaneouslyAndSadOrDrowsyCocoDoesNot() throws {
        let farCursor = CGPoint(x: -5000, y: -5000)

        // Happy, rested Coco chirps spontaneously and shows a joyful reaction frame.
        let happySim = Simulation(state: .fresh(now: now))
        let happyDriver = try makeDriver(happySim)
        var happyChirps = 0
        var sawChirpFrame = false
        happyDriver.onChirp = { happyChirps += 1 }
        // Long enough that never feeling like it is out of the question; it stops at the first.
        for i in 0..<9000 {
            happyDriver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                             cursor: farCursor, screen: screen)
            if happyDriver.behaviour == .resting && happyDriver.frame.name.hasPrefix("petted") {
                sawChirpFrame = true
            }
            if happyChirps >= 1 && sawChirpFrame { break }
        }
        #expect(happyChirps >= 1, "expected happy Coco to chirp spontaneously")
        #expect(sawChirpFrame, "expected chirp clip frames during spontaneous chirp")

        // Sad Coco never chirps spontaneously.
        var sadState = SavedState.fresh(now: now)
        sadState.needs.affection = 10
        let sadSim = Simulation(state: sadState)
        let sadDriver = try makeDriver(sadSim)
        var sadChirps = 0
        sadDriver.onChirp = { sadChirps += 1 }
        for i in 0..<600 {
            sadDriver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                           cursor: farCursor, screen: screen)
        }
        #expect(sadChirps == 0)

        // Drowsy Coco never chirps spontaneously even when happy.
        var drowsyState = SavedState.fresh(now: now)
        drowsyState.needs.energy = 24
        let drowsySim = Simulation(state: drowsyState)
        let drowsyDriver = try makeDriver(drowsySim)
        var drowsyChirps = 0
        drowsyDriver.onChirp = { drowsyChirps += 1 }
        for i in 0..<600 {
            drowsyDriver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                              cursor: farCursor, screen: screen)
        }
        #expect(drowsyChirps == 0)
    }

    // MARK: - Drag & drop window perching

    @Test func releasedNearWindowEdgeGlidesOntoItAndStaysDespiteDropCursor() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        let window = Perch(id: 42,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           isApplicationWindow: true)
        driver.availablePerches = [window]

        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 360, y: 445))
        let dropCursor = driver.bodyCentre
        driver.endDrag(screen: screen)

        #expect(driver.behaviour == .perchingApproach)

        var sawPerchLand = false
        for i in 0..<30 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: dropCursor, screen: screen)
            if driver.frame.name.hasPrefix("perch_land") { sawPerchLand = true }
            if driver.behaviour == .perched { break }
        }

        #expect(sawPerchLand, "expected perch_land wing-flare frames during drop glide")
        #expect(driver.behaviour == .perched)
        #expect(abs(driver.position.y - 400) < 1)

        // Leaving the cursor right where the drag ended must not immediately startle her off.
        for i in 0..<10 {
            driver.tick(dt: 0.1, now: now.addingTimeInterval(2 + Double(i) * 0.1),
                        cursor: dropCursor, screen: screen)
        }
        #expect(driver.behaviour == .perched)

        // Once the cursor moves far away and comes back, normal startle resumes.
        let away = CGPoint(x: dropCursor.x + 350, y: dropCursor.y)
        driver.tick(dt: 0.1, now: now.addingTimeInterval(3.5), cursor: away, screen: screen)
        driver.tick(dt: 0.1, now: now.addingTimeInterval(3.6), cursor: driver.bodyCentre, screen: screen)
        // Off she goes, into the air or on foot along the edge.
        #expect(driver.behaviour == .perchTakeoff || driver.frame.name.hasPrefix("walk"))
    }

    private func window(_ id: UInt32, x: ClosedRange<Double>, top: Double) -> Perch {
        Perch(id: id, frame: CGRect(x: x.lowerBound, y: 100, width: x.upperBound - x.lowerBound, height: top - 100),
              exposedTopSpans: [(x.lowerBound + 20)...(x.upperBound - 20)], isApplicationWindow: true)
    }

    /// Dropped onto the window, and settled there.
    private func perchedDriver(_ sim: Simulation, on ledge: Perch, withPerchLand: Bool = false) throws -> BehaviourDriver {
        let driver = try makeDriver(sim, withPerchLand: withPerchLand)
        driver.availablePerches = [ledge]
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 360, y: ledge.frame.maxY + 40))
        driver.endDrag(screen: screen)
        for _ in 0..<60 where driver.behaviour != .perched { tick(driver) }
        try #require(driver.behaviour == .perched)
        return driver
    }

    private func tick(_ driver: BehaviourDriver, times: Int = 1) {
        for _ in 0..<times {
            driver.tick(dt: 0.05, now: now, cursor: CGPoint(x: -9000, y: -9000), screen: screen)
        }
    }

    private func sleeper() -> Simulation {
        var state = SavedState.fresh(now: now)
        state.sleep = .deep
        state.needs.energy = 5
        return Simulation(state: state)
    }

    @Test func aLandingCutShortSetsHerWingsBeatingAgain() throws {
        let driver = try makeDriver(Simulation(state: .fresh(now: now)), withPerchLand: true)
        driver.availablePerches = [window(42, x: 200...700, top: 400)]
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 360, y: 445))
        driver.endDrag(screen: screen)
        for _ in 0..<60 where !driver.frame.name.hasPrefix("perch_land") { tick(driver) }
        try #require(driver.frame.name.hasPrefix("perch_land"))
        driver.availablePerches = []
        tick(driver)
        #expect(driver.behaviour == .flying)
        #expect(driver.frame.name.hasPrefix("fly"))
    }

    /// The release of the first press never arrived, and the second one holds her on the frame
    /// she was on.
    @Test func pressedTwiceInFlightSheStillBeatsHerWingsOnTheWayDown() throws {
        let driver = try makeDriver(Simulation(state: .fresh(now: now)))
        driver.flyIn(from: CGPoint(x: 300, y: 600), to: CGPoint(x: 300, y: 0))
        try #require(driver.frame.name == "fly_0")
        driver.beginDrag()
        driver.beginDrag()
        driver.settle(screen: screen)
        var seen: Set<String> = []
        for _ in 0..<20 {
            tick(driver)
            seen.insert(driver.frame.name)
        }
        #expect(driver.behaviour == .flying && driver.position.y < 600)
        #expect(seen.count == 4, "gliding down on \(seen)")
    }

    @Test func aWindowResizedFromOneSideAndThenTheOtherKeepsHer() throws {
        let driver = try perchedDriver(Simulation(state: .fresh(now: now)), on: window(42, x: 200...700, top: 400))
        driver.availablePerches = [window(42, x: 200...760, top: 400)]
        tick(driver)
        driver.availablePerches = [window(42, x: 150...760, top: 400)]
        tick(driver)
        #expect(driver.behaviour == .perched)
        // Moved as a whole it still slips from under her.
        driver.availablePerches = [window(42, x: 180...790, top: 400)]
        tick(driver)
        #expect(driver.behaviour == .falling)
    }

    @Test func wakingOnAWindowThatWasMovedUnderHerSheStays() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try perchedDriver(sim, on: window(42, x: 200...700, top: 400))
        sim.putToSleep(at: now)
        tick(driver, times: 5)
        try #require(driver.behaviour == .sleeping)
        driver.availablePerches = [window(42, x: 240...740, top: 400)]
        tick(driver, times: 5)
        try #require(driver.behaviour == .sleeping)
        sim.wakeByDragging()
        tick(driver, times: 10)
        #expect(driver.behaviour == .perched)
    }

    @Test func aClickOnHerAsleepLeavesHerWhereSheIs() throws {
        let driver = try makeDriver(sleeper())
        let back = window(1, x: 200...700, top: 600), front = window(2, x: 200...700, top: 500)
        driver.availablePerches = [back]
        driver.moveTo(CGPoint(x: 360, y: 600))
        tick(driver, times: 5)
        try #require(driver.behaviour == .sleeping && driver.position.y == 600)
        driver.availablePerches = [front, back]
        driver.beginDrag()
        tick(driver)
        driver.settle(screen: screen)
        for _ in 0..<40 {
            #expect(driver.behaviour == .sleeping && !driver.frame.name.hasPrefix("fly"))
            tick(driver)
        }
        #expect(driver.position == CGPoint(x: 360, y: 600))
    }

    @Test func releasedFarFromAnyLedgeFliesAwayButNearTheDockSheTakesIt() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        let window = Perch(id: 42,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           isApplicationWindow: true)
        let dock = Perch(id: 99,
                         frame: CGRect(x: 100, y: 0, width: 800, height: 80),
                         exposedTopSpans: [100...900],
                         isApplicationWindow: false)
        driver.availablePerches = [window, dock]

        // Way above the window top edge: flies off as usual.
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 360, y: 600))
        driver.endDrag(screen: screen)
        #expect(driver.behaviour == .flying)

        // Just above the Dock: a ledge like any other.
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 400, y: 95))
        driver.endDrag(screen: screen)
        #expect(driver.behaviour == .perchingApproach)
        run(driver, seconds: 3)
        #expect(driver.behaviour == .perched)
        #expect(driver.position.y == dock.frame.maxY)
    }

    @Test func releasedBetweenTwoWindowsPicksTheClosestTopEdge() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        let lower = Perch(id: 10,
                          frame: CGRect(x: 200, y: 50, width: 500, height: 300),
                          exposedTopSpans: [292...664],
                          isApplicationWindow: true)
        let upper = Perch(id: 20,
                          frame: CGRect(x: 200, y: 130, width: 500, height: 300),
                          exposedTopSpans: [292...664],
                          isApplicationWindow: true)
        driver.availablePerches = [lower, upper]

        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 360, y: 445))
        driver.endDrag(screen: screen)
        #expect(driver.behaviour == .perchingApproach)

        for i in 0..<30 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .perched { break }
        }
        #expect(driver.behaviour == .perched)
        #expect(abs(driver.position.y - 430) < 1)
    }

    /// Windows sitting just below the menu bar (within `Perches.requiredHeadroom` of
    /// `screen.maxY`) must still be perchable without `originBounds` clamping `landing.y`
    /// below the window rim and aborting the approach.
    @Test func releasedNearHighWindowUnderMenuBarStillLandsAndPerches() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        // Top edge at y = 710 on an 800-tall screen: 90 pt of headroom (>= requiredHeadroom 84).
        let highWindow = Perch(id: 77,
                               frame: CGRect(x: 200, y: 310, width: 500, height: 400),
                               exposedTopSpans: [292...664],
                               isApplicationWindow: true)
        driver.availablePerches = [highWindow]

        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 360, y: 700))
        let dropCursor = driver.bodyCentre
        driver.endDrag(screen: screen)

        #expect(driver.behaviour == .perchingApproach)

        var sawPerchLand = false
        for i in 0..<30 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: dropCursor, screen: screen)
            if driver.frame.name.hasPrefix("perch_land") { sawPerchLand = true }
            if driver.behaviour == .perched { break }
        }

        #expect(sawPerchLand, "expected perch_land frames on high window")
        #expect(driver.behaviour == .perched)
        #expect(abs(driver.position.y - 710) < 1)
    }

    // MARK: - Budgerigar animations (stretch, fluff, headbob)

    @Test func wakingFromSleepPlaysStretchBeforeResting() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withBudgieAnims: true)
        let farCursor = CGPoint(x: -5000, y: -5000)

        sim.machineWentIdle()
        for i in 0..<60 {
            driver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                        cursor: farCursor, screen: screen)
            if driver.behaviour == .sleeping { break }
        }
        #expect(driver.behaviour == .sleeping)

        sim.humanReturned()
        var seenStretch: Set<String> = []
        var finishedIntoResting = false
        for i in 0..<30 {
            driver.tick(dt: 0.1, now: now.addingTimeInterval(10 + Double(i) * 0.1),
                        cursor: farCursor, screen: screen)
            if driver.frame.name.hasPrefix("stretch_") {
                seenStretch.insert(driver.frame.name)
            }
            if !seenStretch.isEmpty && driver.behaviour == .resting {
                finishedIntoResting = true
                break
            }
        }
        #expect(seenStretch.contains("stretch_0"))
        #expect(seenStretch.contains("stretch_2"))
        #expect(finishedIntoResting, "expected wake-up stretch to finish into resting")
    }

    @Test func fluffPlaysAndEmitsFeathersAfterDragReleaseAndHumanDrop() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true, withBudgieAnims: true)
        let farCursor = CGPoint(x: -5000, y: -5000)
        var fluffEvents = 0
        driver.onFluff = { fluffEvents += 1 }

        // 1. Open-air drag release -> flies to edge -> fluffs on landing.
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 500, y: 300))
        driver.endDrag(screen: screen)
        #expect(driver.behaviour == .flying)

        var sawFluffAfterOpenDrag = false
        for i in 0..<80 {
            driver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                        cursor: farCursor, screen: screen)
            if driver.frame.name.hasPrefix("fluff_") {
                sawFluffAfterOpenDrag = true
                break
            }
        }
        #expect(sawFluffAfterOpenDrag, "expected fluff & shake when landing after drag")
        #expect(fluffEvents >= 1)

        // 2. Drop onto a window edge -> lands and immediately fluffs on the perch.
        let beforeWindowDrop = fluffEvents
        let window = Perch(id: 88,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           isApplicationWindow: true)
        driver.availablePerches = [window]
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 360, y: 440))
        let dropCursor = driver.bodyCentre
        driver.endDrag(screen: screen)

        var sawFluffOnPerch = false
        for i in 0..<40 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(20 + Double(i) * 0.05),
                        cursor: dropCursor, screen: screen)
            if driver.behaviour == .perched && driver.frame.name.hasPrefix("fluff_") {
                sawFluffOnPerch = true
                break
            }
        }
        #expect(sawFluffOnPerch, "expected fluff & shake upon settling onto dropped window perch")
        #expect(fluffEvents > beforeWindowDrop)

        // 3. Feather particle matrix & source band sanity.
        let matrix = ParticleField.matrix(for: .feather)
        #expect(matrix.count == 5 && matrix.allSatisfy { $0.count == 5 })
        #expect(driver.fluffSource.width > 0 && driver.fluffSource.height > 0)
    }

    @Test func celebrateAndHappyMomentsPlayHeadbobDance() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withBudgieAnims: true)
        let farCursor = CGPoint(x: -5000, y: -5000)

        // celebrate() plays the head-bob dance when sprites are present.
        driver.celebrate()
        var seenCelebrateFrames: Set<String> = []
        var finished = false
        for i in 0..<30 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: farCursor, screen: screen)
            if driver.frame.name.hasPrefix("headbob_") {
                seenCelebrateFrames.insert(driver.frame.name)
            }
            if !seenCelebrateFrames.isEmpty && driver.behaviour == .resting {
                finished = true
                break
            }
        }
        #expect(seenCelebrateFrames.contains("headbob_0"))
        #expect(seenCelebrateFrames.contains("headbob_2"))
        #expect(finished)

        // Happy Coco also occasionally breaks into a spontaneous head-bob dance.
        var sawSpontaneousHeadbob = false
        var chirps = 0
        driver.onChirp = { chirps += 1 }
        for i in 0..<12000 {
            driver.tick(dt: 0.1, now: now.addingTimeInterval(5 + Double(i) * 0.1),
                        cursor: farCursor, screen: screen)
            if driver.behaviour == .resting && driver.frame.name.hasPrefix("headbob_") {
                sawSpontaneousHeadbob = true
                break
            }
        }
        #expect(sawSpontaneousHeadbob, "expected happy Coco to spontaneously head-bob")
        #expect(chirps >= 1)
    }

    /// When a perched window disappears and Coco tumbles (`.falling`), recovers, and lands
    /// on the floor, her post-fall fluff & shake must play through cleanly rather than being
    /// cut off by `startledUntil` on the next tick.
    @Test func fallingFromMovingWindowPlaysFullFluffOnLanding() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true, withBudgieAnims: true)
        let farCursor = CGPoint(x: -5000, y: -5000)
        var fluffEvents = 0
        driver.onFluff = { fluffEvents += 1 }

        // Place her perched on a window at y = 260.
        let window = Perch(id: 55,
                           frame: CGRect(x: 200, y: 60, width: 500, height: 200),
                           exposedTopSpans: [292...664],
                           isApplicationWindow: true)
        driver.availablePerches = [window]
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 360, y: 270))
        driver.endDrag(screen: screen)
        for i in 0..<40 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: farCursor, screen: screen)
            if driver.behaviour == .perched { break }
        }
        #expect(driver.behaviour == .perched)

        // Let any initial drop fluff finish, then pull the window away to trigger `.falling`.
        for i in 0..<25 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(3 + Double(i) * 0.05),
                        cursor: farCursor, screen: screen)
        }
        let beforeFallFluffs = fluffEvents
        driver.availablePerches = []

        var sawFalling = false
        var seenFluffFrames: Set<String> = []
        for i in 0..<120 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(5 + Double(i) * 0.05),
                        cursor: farCursor, screen: screen)
            if driver.behaviour == .falling { sawFalling = true }
            if sawFalling && driver.frame.name.hasPrefix("fluff_") {
                seenFluffFrames.insert(driver.frame.name)
            }
            if seenFluffFrames.contains("fluff_3") { break }
        }

        #expect(sawFalling, "expected Coco to enter .falling when perched window vanished")
        #expect(seenFluffFrames.contains("fluff_1") && seenFluffFrames.contains("fluff_3"),
                "expected full fluff & shake clip after fall, saw \(seenFluffFrames)")
        #expect(fluffEvents > beforeFallFluffs)
    }

    /// Grounded landing frames (`perch_land_1..3`) must only play once Coco has stopped at
    /// `flight.landing`, never while she is still translating across the screen.
    @Test func perchApproachDoesNotSlideWhilePlayingGroundedLandingFrames() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        let farCursor = CGPoint(x: -5000, y: -5000)
        // Put Coco on the far left floor and a window on the right so she makes a long flight.
        driver.moveTo(CGPoint(x: 40, y: 0))
        let window = Perch(id: 64,
                           frame: CGRect(x: 500, y: 120, width: 420, height: 320),
                           exposedTopSpans: [592...884],
                           isApplicationWindow: true)
        driver.availablePerches = [window]

        var startedApproach = false
        var firstGroundedPosition: CGPoint?
        var maxGroundedDrift = 0.0
        var sawFlare = false
        var landed = false

        // Advance past the initial perch cooldown so she flies up autonomously.
        for i in 0..<20000 {
            let t = now.addingTimeInterval(30 + Double(i) * 0.05)
            driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .perchingApproach {
                startedApproach = true
                if driver.frame.name == "perch_land_0" { sawFlare = true }
                if driver.frame.name == "perch_land_1"
                    || driver.frame.name == "perch_land_2"
                    || driver.frame.name == "perch_land_3" {
                    if let anchor = firstGroundedPosition {
                        maxGroundedDrift = max(maxGroundedDrift,
                                               hypot(driver.position.x - anchor.x,
                                                     driver.position.y - anchor.y))
                    } else {
                        firstGroundedPosition = driver.position
                    }
                }
            } else if startedApproach && driver.behaviour == .perched {
                landed = true
                break
            }
        }

        #expect(startedApproach, "expected Coco to autonomously fly to the window perch")
        #expect(sawFlare, "expected airborne wing-flare frame (perch_land_0) before touchdown")
        #expect(firstGroundedPosition != nil, "expected grounded settle frames on touchdown")
        #expect(maxGroundedDrift < 0.01, "Coco slid \(maxGroundedDrift) pt during grounded landing frames")
        #expect(landed)
    }

    // MARK: - Window corner nibbling

    private func dropOntoWindow(_ driver: BehaviourDriver,
                                window: Perch,
                                dropX: Double? = nil,
                                at startTime: Date) {
        let farCursor = CGPoint(x: -5000, y: -5000)
        driver.availablePerches = [window]
        driver.beginDrag()
        let x = dropX ?? Double(window.frame.midX) - Double(Canvas.width) / 2
        driver.dragged(to: CGPoint(x: x, y: Double(window.frame.maxY) + 15))
        driver.endDrag(screen: screen)
        for i in 0..<40 {
            driver.tick(dt: 0.05, now: startTime.addingTimeInterval(Double(i) * 0.05),
                        cursor: farCursor, screen: screen)
            if driver.behaviour == .perched { break }
        }
    }

    /// Drops a fresh Coco onto `window` and ticks until `predicate` matches (retrying across
    /// a few fresh perches so probabilistic micro-action rolls remain rock-solid in CI).
    private func reachPerchedFrame(on window: Perch,
                                   timeOffset: Double = 0,
                                   maxTrials: Int = 12,
                                   matching predicate: (BehaviourDriver) -> Bool) throws
        -> (sim: Simulation, driver: BehaviourDriver, time: Date)? {
        let farCursor = CGPoint(x: -5000, y: -5000)
        for trial in 0..<maxTrials {
            let sim = Simulation(state: .fresh(now: now))
            let driver = try makeDriver(sim, withPerchNibble: true)
            let base = now.addingTimeInterval(timeOffset + Double(trial) * 200)
            dropOntoWindow(driver, window: window, at: base)
            guard driver.behaviour == .perched else { continue }
            for i in 0..<1400 {
                let t = base.addingTimeInterval(3 + Double(i) * 0.05)
                driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
                if driver.behaviour != .perched { break }
                if predicate(driver) { return (sim, driver, t) }
            }
        }
        return nil
    }

    @Test func perchedCocoWalksToWindowCornerNibblesAndReturnsToSafeSpan() throws {
        let farCursor = CGPoint(x: -5000, y: -5000)
        let window = Perch(id: 101,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           unoccludedTopSpans: [200...700],
                           isApplicationWindow: true)

        let started = try #require(
            try reachPerchedFrame(on: window, matching: { $0.isHeadedForCorner }),
            "expected Coco to walk along the top rim toward a corner"
        )
        let driver = started.driver

        var sawNibble = false
        var sawReturnWalk = false
        var returnedToSafeIdle = false
        var nibbleFacingRight: Bool?
        var nibbleOriginX: Double?
        var nibbleChipBursts = 0
        var maxRunStepX = 0.0
        driver.onNibble = { nibbleChipBursts += 1 }

        var lastX = driver.position.x
        for i in 1...1000 {
            let t = started.time.addingTimeInterval(Double(i) * 0.05)
            driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour != .perched { break }
            let name = driver.frame.name
            if !sawNibble && name.hasPrefix("walk_") {
                maxRunStepX = max(maxRunStepX, abs(driver.position.x - lastX))
            }
            lastX = driver.position.x
            if name.hasPrefix("perch_nibble_") {
                sawNibble = true
                nibbleFacingRight = driver.facingRight
                nibbleOriginX = driver.position.x
                #expect(abs(driver.position.y - 400) < 3.0)
            } else if sawNibble && name.hasPrefix("walk_") {
                sawReturnWalk = true
            } else if sawNibble && (name == "idle" || name.hasPrefix("blink_")) {
                if window.supportsFoot(driver.bodyCentre.x, allowFullTopEdge: false) {
                    returnedToSafeIdle = true
                    break
                }
            }
        }

        #expect(maxRunStepX >= 4.0, "expected Coco to run briskly toward the corner (~4.75 pt per 0.05s tick)")
        #expect(sawNibble, "expected Coco to play perch_nibble frames at the window corner")
        #expect(nibbleChipBursts >= 3, "expected repeated chip particle bursts while aggressively nibbling")
        #expect(sawReturnWalk, "expected Coco to walk back inward off the corner")
        #expect(returnedToSafeIdle, "expected Coco to return to perched idle on the safe span")
        #expect(!ParticleField.matrix(for: .chip).isEmpty)
        #expect(driver.nibbleSource.y > Double(Canvas.particleHeadroom))

        // Verify beak-to-corner alignment on whichever corner she picked (within chomp shake range).
        let facing = try #require(nibbleFacingRight as Bool?)
        let originX = try #require(nibbleOriginX)
        let box = try fixture("perch_nibble_1").drawnBounds
        if facing {
            let beakWorldX = originX + Double(box.maxX) - 8.0
            #expect(abs(beakWorldX - (700.0 - 4.0)) < 4.5,
                    "right-corner beak at \(beakWorldX) should align with window.maxX - 4")
        } else {
            let beakWorldX = originX + Double(Canvas.width) - (Double(box.maxX) - 8.0)
            #expect(abs(beakWorldX - (200.0 + 4.0)) < 4.5,
                    "left-corner beak at \(beakWorldX) should align with window.minX + 4")
        }
    }

    @Test func cornerNibbleSkipsOccludedCornerAndOnlyUsesClearCorner() throws {
        // Left corner (200..<292) occluded by another window; only the right corner (..700) is clear.
        let rightOnlyWindow = Perch(id: 102,
                                    frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                                    exposedTopSpans: [292...664],
                                    unoccludedTopSpans: [292...700],
                                    isApplicationWindow: true)
        let hit = try #require(
            try reachPerchedFrame(on: rightOnlyWindow,
                                  matching: { $0.frame.name.hasPrefix("perch_nibble_") }),
            "expected Coco to pick the unoccluded right corner"
        )
        #expect(hit.driver.facingRight, "Coco must only nibble the unoccluded right corner")

        // Off-screen left corner (window.minX = -120 on screen 0..1000): only the on-screen right corner is picked.
        let offscreenLeftWindow = Perch(id: 109,
                                        frame: CGRect(x: -120, y: 100, width: 600, height: 300),
                                        exposedTopSpans: [48...444],
                                        unoccludedTopSpans: [0...480],
                                        isApplicationWindow: true)
        let offscreenHit = try #require(
            try reachPerchedFrame(on: offscreenLeftWindow,
                                  timeOffset: 1500,
                                  matching: { $0.frame.name.hasPrefix("perch_nibble_") }),
            "expected Coco to pick the on-screen right corner when left corner is off-screen"
        )
        #expect(offscreenHit.driver.facingRight, "Coco must skip an off-screen left corner")

        // Both corners occluded: never nibbles.
        let bothOccluded = Perch(id: 103,
                                 frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                                 exposedTopSpans: [292...664],
                                 unoccludedTopSpans: [292...664],
                                 isApplicationWindow: true)
        let occludedHit = try reachPerchedFrame(on: bothOccluded,
                                                maxTrials: 5,
                                                matching: { $0.frame.name.hasPrefix("perch_nibble_") })
        #expect(occludedHit == nil, "Coco must not nibble when both corners are occluded")
    }

    @Test func resizingOrOccludingCornerDuringWalkOrNibbleTriggersFall() throws {
        let farCursor = CGPoint(x: -5000, y: -5000)
        let window = Perch(id: 104,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           unoccludedTopSpans: [200...700],
                           isApplicationWindow: true)

        // 1. Shrinking the nibbled corner edge triggers `.falling`.
        let nibbling = try #require(
            try reachPerchedFrame(on: window, matching: { $0.frame.name.hasPrefix("perch_nibble_") }),
            "expected Coco to reach nibbling phase"
        )
        let resizedFrame = nibbling.driver.facingRight
            ? CGRect(x: 200, y: 100, width: 480, height: 300)
            : CGRect(x: 220, y: 100, width: 480, height: 300)
        nibbling.driver.availablePerches = [
            Perch(id: 104,
                  frame: resizedFrame,
                  exposedTopSpans: [Double(resizedFrame.minX + 92)...Double(resizedFrame.maxX - 36)],
                  unoccludedTopSpans: [Double(resizedFrame.minX)...Double(resizedFrame.maxX)],
                  isApplicationWindow: true)
        ]
        nibbling.driver.tick(dt: 0.05, now: nibbling.time.addingTimeInterval(0.05),
                             cursor: farCursor, screen: screen)
        #expect(nibbling.driver.behaviour == .falling,
                "resizing the nibbled corner away must trigger .falling")

        // 2. Covering the targeted corner mid-walk (even before Coco's feet reach it) triggers `.falling`.
        let walking = try #require(
            try reachPerchedFrame(on: window, timeOffset: 2500,
                                  matching: { $0.isHeadedForCorner }),
            "expected Coco to start walking toward a corner"
        )
        let occludedSpans: [ClosedRange<Double>] = walking.driver.facingRight
            ? [200...660] // right corner covered by an overlapping window
            : [240...700] // left corner covered by an overlapping window
        walking.driver.availablePerches = [
            Perch(id: 104,
                  frame: window.frame,
                  exposedTopSpans: window.exposedTopSpans,
                  unoccludedTopSpans: occludedSpans,
                  isApplicationWindow: true)
        ]
        walking.driver.tick(dt: 0.05, now: walking.time.addingTimeInterval(0.05),
                            cursor: farCursor, screen: screen)
        #expect(walking.driver.behaviour == .falling,
                "occluding the targeted corner during walk-to-corner must trigger .falling")
    }

    @Test func cursorApproachingCornerInterruptsNibbleAndWaryCalmDownWalksBackSafely() throws {
        let farCursor = CGPoint(x: -5000, y: -5000)
        let window = Perch(id: 105,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           unoccludedTopSpans: [200...700],
                           isApplicationWindow: true)

        // 1. Cursor entering personalSpace immediately takes off from the corner.
        let nibbling = try #require(
            try reachPerchedFrame(on: window, matching: { $0.frame.name.hasPrefix("perch_nibble_") }),
            "expected Coco to reach nibbling phase"
        )
        nibbling.driver.tick(dt: 0.05, now: nibbling.time.addingTimeInterval(0.05),
                             cursor: nibbling.driver.bodyCentre, screen: screen)
        #expect(nibbling.driver.behaviour == .perchTakeoff,
                "moving the cursor onto a nibbling Coco must make her take off")

        // 2. Cursor entering wary zone then backing away lets her calmly walk back onto the safe span.
        let waryCase = try #require(
            try reachPerchedFrame(on: window, timeOffset: 2500,
                                  matching: { $0.frame.name.hasPrefix("perch_nibble_") }),
            "expected Coco to reach nibbling phase"
        )
        let waryCursor = CGPoint(x: waryCase.driver.bodyCentre.x,
                                 y: waryCase.driver.bodyCentre.y + 150)
        waryCase.driver.tick(dt: 0.05, now: waryCase.time.addingTimeInterval(0.05),
                             cursor: waryCursor, screen: screen)
        #expect(waryCase.driver.behaviour == .wary)

        var fell = false
        var recoveredWithoutFalling = false
        for j in 1...140 {
            waryCase.driver.tick(dt: 0.05,
                                 now: waryCase.time.addingTimeInterval(0.05 + Double(j) * 0.05),
                                 cursor: farCursor, screen: screen)
            if waryCase.driver.behaviour == .falling { fell = true; break }
            if waryCase.driver.behaviour == .perched
                && (waryCase.driver.frame.name == "idle" || waryCase.driver.frame.name.hasPrefix("blink_"))
                && window.supportsFoot(waryCase.driver.bodyCentre.x, allowFullTopEdge: false) {
                recoveredWithoutFalling = true
                break
            }
        }
        #expect(!fell, "calming down from wary at a corner must not make Coco fall")
        #expect(recoveredWithoutFalling, "expected wary Coco at a corner to calm down and walk back safely")
    }

    @Test func sleepTriggeredAtLeftCornerSettlesCalmlyWithoutFalseStartle() throws {
        let farCursor = CGPoint(x: -5000, y: -5000)
        // Only the left corner is unoccluded so Coco is guaranteed to nibble outside exposedTopSpans.
        let leftOnlyWindow = Perch(id: 108,
                                   frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                                   exposedTopSpans: [292...664],
                                   unoccludedTopSpans: [200...664],
                                   isApplicationWindow: true)
        let nibbling = try #require(
            try reachPerchedFrame(on: leftOnlyWindow,
                                  matching: { $0.frame.name.hasPrefix("perch_nibble_") }),
            "expected Coco to nibble the left corner"
        )
        #expect(!nibbling.driver.facingRight)

        let startY = nibbling.driver.position.y
        nibbling.sim.putToSleep(at: nibbling.time)

        var reachedSleep = false
        var startledUpward = false
        for i in 1...120 {
            nibbling.driver.tick(dt: 0.05, now: nibbling.time.addingTimeInterval(Double(i) * 0.05),
                                 cursor: farCursor, screen: screen)
            if nibbling.driver.position.y > startY + 20 { startledUpward = true }
            if nibbling.driver.behaviour == .sleeping { reachedSleep = true; break }
        }
        #expect(!startledUpward, "falling asleep at the left corner must not falsely startle Coco upward")
        #expect(reachedSleep, "expected Coco to settle cleanly into sleep")
    }

    @Test func sadCocoNibblesCornersOutOfSpiteWhileDrowsyCocoDoesNot() throws {
        let farCursor = CGPoint(x: -5000, y: -5000)
        let window = Perch(id: 106,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           unoccludedTopSpans: [200...700],
                           isApplicationWindow: true)

        // Sad Coco still runs over and aggressively nibbles corners out of spite/restlessness.
        var sadNibbled = false
        for trial in 0..<6 {
            var sadState = SavedState.fresh(now: now)
            sadState.needs.affection = 10
            let sadDriver = try makeDriver(Simulation(state: sadState), withPerchNibble: true)
            let base = now.addingTimeInterval(Double(trial) * 200)
            dropOntoWindow(sadDriver, window: window, at: base)
            for i in 0..<800 {
                sadDriver.tick(dt: 0.05, now: base.addingTimeInterval(3 + Double(i) * 0.05),
                               cursor: farCursor, screen: screen)
                if sadDriver.frame.name.hasPrefix("perch_nibble_") {
                    sadNibbled = true
                    break
                }
            }
            if sadNibbled { break }
        }
        #expect(sadNibbled, "sad Coco should still nibble window corners out of spite")

        // Drowsy Coco (running out of energy before sleep) stays still and does not nibble.
        var drowsyState = SavedState.fresh(now: now)
        drowsyState.needs.energy = 24
        let drowsyDriver = try makeDriver(Simulation(state: drowsyState), withPerchNibble: true)
        dropOntoWindow(drowsyDriver, window: window, at: now)
        var drowsyNibbled = false
        for i in 0..<800 {
            drowsyDriver.tick(dt: 0.05, now: now.addingTimeInterval(3 + Double(i) * 0.05),
                              cursor: farCursor, screen: screen)
            if drowsyDriver.frame.name.hasPrefix("perch_nibble_") { drowsyNibbled = true }
        }
        #expect(!drowsyNibbled, "drowsy Coco should not nibble window corners")
    }

    @Test func perchesFullEdgeValidationSupportsCornersWhileRespectingOcclusion() {
        let clearPerch = Perch(id: 107,
                               frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                               exposedTopSpans: [292...664],
                               unoccludedTopSpans: [200...700],
                               isApplicationWindow: true)

        // Near left corner (x = 245): outside exposedTopSpans, inside unoccludedTopSpans.
        #expect(Perches.validate(perchID: 107, footX: 245, expectedTopY: 400,
                                 allowFullTopEdge: false, in: [clearPerch]) == nil)
        #expect(Perches.validate(perchID: 107, footX: 245, expectedTopY: 400,
                                 allowFullTopEdge: true, in: [clearPerch]) != nil)

        // Occluder covering the left corner trims unoccluded spans cleanly, and validation rejects it.
        let occluder = CGRect(x: 150, y: 360, width: 100, height: 100) // covers x = 150..250 (+18 padding -> 268)
        let spans = Perches.subtractOccluders(from: 200...700, edgeY: 400,
                                              occluders: [occluder], minSpanWidth: 20)
        #expect(spans.count == 1)
        #expect(spans[0].lowerBound >= 268 && spans[0].upperBound == 700)

        let occludedPerch = Perch(id: 107,
                                  frame: clearPerch.frame,
                                  exposedTopSpans: clearPerch.exposedTopSpans,
                                  unoccludedTopSpans: spans,
                                  isApplicationWindow: true)
        #expect(Perches.validate(perchID: 107, footX: 245, expectedTopY: 400,
                                 allowFullTopEdge: true, in: [occludedPerch]) == nil)
        #expect(!occludedPerch.isTopPathUnoccluded(from: 400, to: 204))
        #expect(occludedPerch.isTopPathUnoccluded(from: 400, to: 696))
    }

    @Test func interruptionMidShakeRestoresExactRimHeightAndPriorSingleEdgeResizeDoesNotFalseFall() throws {
        let farCursor = CGPoint(x: -5000, y: -5000)

        // 1. Mid-shake interruption at the right corner (already inside exposedTopSpans) must snap
        // position.y back to perch.topY rather than leaving Coco sunk into the rim.
        let rightOnly = Perch(id: 110,
                              frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                              exposedTopSpans: [292...664],
                              unoccludedTopSpans: [292...700],
                              isApplicationWindow: true)
        let midShake = try #require(
            try reachPerchedFrame(on: rightOnly,
                                  matching: { $0.frame.name.hasPrefix("perch_nibble_") && $0.position.y < 399.8 }),
            "expected Coco to be mid-shake while nibbling the right corner"
        )
        let waryCursor = CGPoint(x: midShake.driver.bodyCentre.x,
                                 y: midShake.driver.bodyCentre.y + 150)
        midShake.driver.tick(dt: 0.05, now: midShake.time.addingTimeInterval(0.05),
                             cursor: waryCursor, screen: screen)
        #expect(midShake.driver.behaviour == .wary)
        #expect(abs(midShake.driver.position.y - 400.0) < 0.01,
                "wary interruption mid-shake must restore exact rim height, got \(midShake.driver.position.y)")

        // Calm down back to perched idle on the right corner: still cleanly at y = 400.
        midShake.driver.tick(dt: 0.05, now: midShake.time.addingTimeInterval(0.10),
                             cursor: farCursor, screen: screen)
        #expect(midShake.driver.behaviour == .perched)
        #expect(abs(midShake.driver.position.y - 400.0) < 0.01)

        // 2. Resizing only the right edge while Coco is peacefully perched, then later nibbling
        // that newly resized right corner, must NOT trigger a false `.falling` from stale edges.
        let initialWindow = Perch(id: 111,
                                  frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                                  exposedTopSpans: [292...664],
                                  unoccludedTopSpans: [292...700],
                                  isApplicationWindow: true)
        let resizedRightWindow = Perch(id: 111,
                                       frame: CGRect(x: 200, y: 100, width: 540, height: 300),
                                       exposedTopSpans: [292...704],
                                       unoccludedTopSpans: [292...740],
                                       isApplicationWindow: true)
        var nibbledResizedCorner = false
        var fellFalsely = false
        for trial in 0..<8 {
            let sim = Simulation(state: .fresh(now: now))
            let driver = try makeDriver(sim, withPerchNibble: true)
            let base = now.addingTimeInterval(3000 + Double(trial) * 200)
            dropOntoWindow(driver, window: initialWindow, at: base)
            guard driver.behaviour == .perched else { continue }

            // Grow the right edge by +40 pt while Coco sits calmly near the middle.
            driver.availablePerches = [resizedRightWindow]
            for i in 0..<1200 {
                let t = base.addingTimeInterval(3 + Double(i) * 0.05)
                driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
                if driver.behaviour == .falling { fellFalsely = true; break }
                if driver.behaviour != .perched { break }
                if driver.frame.name.hasPrefix("perch_nibble_") {
                    nibbledResizedCorner = true
                    break
                }
            }
            if nibbledResizedCorner || fellFalsely { break }
        }
        #expect(!fellFalsely, "a prior single-edge resize must not cause a false fall when nibbling that corner")
        #expect(nibbledResizedCorner, "expected Coco to successfully nibble the newly resized right corner")
    }

    // MARK: - Focus Companion

    @Test func focusPerchesQuietlyOnWindowWithoutNibblingOrLeaving() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.firstLaunchDone = true
            return state
        }())
        let driver = try makeDriver(sim, withPerchPreen: true, withPerchLand: true,
                                    withPerchNibble: true, withBudgieAnims: true)
        let window = Perch(id: 201,
                           frame: CGRect(x: 160, y: 120, width: 580, height: 320),
                           exposedTopSpans: [252...704],
                           unoccludedTopSpans: [160...740],
                           isApplicationWindow: true)
        driver.availablePerches = [window]
        let farCursor = CGPoint(x: -5000, y: -5000)

        var chirps = 0
        var nibbles = 0
        var sawCalmMicroAction = false
        driver.onChirp = { chirps += 1 }
        driver.onNibble = { nibbles += 1 }

        sim.startFocus(at: now, minutes: 25)
        driver.beginFocus(now: now, in: screen)

        var landed = false
        var leftAfterLanding = false
        for i in 1...1600 {
            let t = now.addingTimeInterval(Double(i) * 0.1)
            driver.tick(dt: 0.1, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .perched {
                landed = true
                let name = driver.frame.name
                if name.hasPrefix("perch_preen_") || name.hasPrefix("stretch_") || name.hasPrefix("fluff_") {
                    sawCalmMicroAction = true
                }
            }
            if landed && driver.behaviour != .perched {
                leftAfterLanding = true
                break
            }
        }

        #expect(landed, "expected Coco to fly onto the window perch for Focus")
        #expect(!leftAfterLanding, "Coco must stay calmly perched for the duration of Focus")
        #expect(sawCalmMicroAction, "expected occasional preen, stretch, or fluff micro-action during Focus")
        #expect(chirps == 0 && nibbles == 0,
                "expected no chirping or corner-nibbling during Focus")
    }

    @Test func focusGetsWaryInPlaceWhenCursorApproachesWithoutFleeing() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.firstLaunchDone = true
            return state
        }())
        let driver = try makeDriver(sim, withPerchLand: true)
        let window = Perch(id: 202,
                           frame: CGRect(x: 180, y: 120, width: 560, height: 300),
                           exposedTopSpans: [272...704],
                           unoccludedTopSpans: [180...740],
                           isApplicationWindow: true)
        driver.availablePerches = [window]
        let farCursor = CGPoint(x: -5000, y: -5000)

        var alerts = 0
        driver.onWaryAlert = { alerts += 1 }

        sim.startFocus(at: now, minutes: 25)
        driver.beginFocus(now: now, in: screen)

        var t = now
        for _ in 0..<80 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .perched { break }
        }
        #expect(driver.behaviour == .perched)
        let perchedOrigin = driver.position

        // Move cursor right into personalSpace (40 pt away) and linger for 4 seconds.
        let closeCursor = CGPoint(x: driver.bodyCentre.x + 40, y: driver.bodyCentre.y)
        var enteredWary = false
        var fled = false
        for _ in 0..<80 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: closeCursor, screen: screen)
            if driver.behaviour == .wary { enteredWary = true }
            if driver.behaviour == .perchTakeoff || driver.behaviour == .flying {
                fled = true
                break
            }
        }
        #expect(enteredWary, "Coco should still visibly get wary when the cursor comes close during Focus")
        #expect(alerts >= 1, "expected a wary alert particle when startled in Focus")
        #expect(!fled, "Coco must NOT flee or fly away from the cursor during Focus")
        #expect(hypot(driver.position.x - perchedOrigin.x, driver.position.y - perchedOrigin.y) < 1)

        // Backing the cursor away relaxes her smoothly right back onto her perch.
        t = t.addingTimeInterval(0.05)
        driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
        #expect(driver.behaviour == .perched)
    }

    @Test func focusSettlesInBottomCornerWhenNoWindowsAreAvailable() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.firstLaunchDone = true
            return state
        }())
        let driver = try makeDriver(sim, withBudgieAnims: true)
        driver.availablePerches = []
        driver.moveTo(CGPoint(x: 420, y: 260))
        let farCursor = CGPoint(x: -5000, y: -5000)

        sim.startFocus(at: now, minutes: 25)
        driver.beginFocus(now: now, in: screen)

        var arrivedAtCorner = false
        var wanderedAfterCorner = false
        let bounds = driver.originBounds(in: screen)
        for i in 1...800 {
            let t = now.addingTimeInterval(Double(i) * 0.1)
            driver.tick(dt: 0.1, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .resting {
                let nearLeft = abs(driver.position.x - (bounds.x.lowerBound + 12)) <= 24
                let nearRight = abs(driver.position.x - (bounds.x.upperBound - 12)) <= 24
                if (nearLeft || nearRight) && abs(driver.position.y - max(screen.minY, bounds.y.lowerBound)) <= 5 {
                    arrivedAtCorner = true
                }
            } else if arrivedAtCorner {
                wanderedAfterCorner = true
                break
            }
        }

        #expect(arrivedAtCorner, "expected Coco to settle into a bottom corner when no perches exist")
        #expect(!wanderedAfterCorner, "Coco should stay quietly in her corner throughout Focus")
    }

    @Test func focusResettlesWhenPerchedWindowDisappears() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.firstLaunchDone = true
            return state
        }())
        let driver = try makeDriver(sim, withPerchLand: true)
        let window = Perch(id: 203,
                           frame: CGRect(x: 200, y: 120, width: 520, height: 300),
                           exposedTopSpans: [292...684],
                           unoccludedTopSpans: [200...720],
                           isApplicationWindow: true)
        driver.availablePerches = [window]
        let farCursor = CGPoint(x: -5000, y: -5000)

        sim.startFocus(at: now, minutes: 25)
        driver.beginFocus(now: now, in: screen)

        var t = now
        for _ in 0..<80 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .perched { break }
        }
        #expect(driver.behaviour == .perched)

        // Close the window underneath her: she should recover and settle calmly in a corner.
        driver.availablePerches = []
        let bounds = driver.originBounds(in: screen)
        var resettledInCorner = false
        for _ in 0..<240 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .resting {
                let nearLeft = abs(driver.position.x - (bounds.x.lowerBound + 12)) <= 24
                let nearRight = abs(driver.position.x - (bounds.x.upperBound - 12)) <= 24
                if nearLeft || nearRight {
                    resettledInCorner = true
                    break
                }
            }
        }
        #expect(resettledInCorner, "expected Coco to re-settle into a quiet corner after her focus window closed")
    }

    @Test func focusCompletionFliesIntoViewAndCelebratesWithNotes() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.firstLaunchDone = true
            return state
        }())
        let driver = try makeDriver(sim, withPerchLand: true, withBudgieAnims: true)
        let window = Perch(id: 204,
                           frame: CGRect(x: 160, y: 140, width: 560, height: 320),
                           exposedTopSpans: [252...684],
                           unoccludedTopSpans: [160...720],
                           isApplicationWindow: true)
        driver.availablePerches = [window]
        let farCursor = CGPoint(x: -5000, y: -5000)

        var celebrations = 0
        driver.onFocusCelebration = { celebrations += 1 }

        sim.startFocus(at: now, minutes: 1)
        driver.beginFocus(now: now, in: screen)

        var t = now
        for _ in 0..<80 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .perched { break }
        }
        #expect(driver.behaviour == .perched)

        // End Focus naturally and trigger the celebration flight.
        sim.cancelFocus()
        driver.completeFocus(now: t, in: screen)

        var sawHeadbob = false
        var returnedToResting = false
        for _ in 0..<260 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: farCursor, screen: screen)
            if driver.behaviour == .reacting && driver.frame.name.hasPrefix("headbob_") {
                sawHeadbob = true
            }
            if celebrations > 0 && driver.behaviour == .resting {
                returnedToResting = true
                break
            }
        }

        #expect(celebrations == 1, "expected onFocusCelebration to fire once on arrival")
        #expect(sawHeadbob, "expected Coco to play her headbob celebration dance")
        #expect(returnedToResting, "expected Coco to settle back to normal resting after celebrating")
        #expect(abs(driver.bodyCentre.x - screen.midX) < 260,
                "expected Coco to fly into the visible central area to signal the break")
    }

    @Test func watchingForTossKeepsCocoGroundedFacingCursorWithoutFleeing() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        driver.isWatchingForToss = true

        // Start airborne (y = 400): she should glide smoothly down to the floor.
        var t = now
        let nearCursor = CGPoint(x: driver.bodyCentre.x + 40, y: 40)
        for _ in 0..<120 {
            t = t.addingTimeInterval(1.0 / 30.0)
            driver.tick(dt: 1.0 / 30.0, now: t, cursor: nearCursor, screen: screen)
        }
        #expect(driver.behaviour == .resting, "expected Coco to land and wait attentively")
        #expect(abs(driver.position.y - driver.floorY(in: screen)) <= 1)
        #expect(driver.facingRight, "expected Coco to face the cursor on her right")

        // Moving the cursor close on the left must turn her head without startling or fleeing.
        let leftCursor = CGPoint(x: driver.bodyCentre.x - 45, y: 40)
        for _ in 0..<30 {
            t = t.addingTimeInterval(1.0 / 30.0)
            driver.tick(dt: 1.0 / 30.0, now: t, cursor: leftCursor, screen: screen)
        }
        #expect(driver.behaviour == .resting)
        #expect(!driver.facingRight)
    }

    @Test func driverInterceptsHighTossedSeedInMidAir() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        driver.moveTo(CGPoint(x: 250, y: screen.minY))
        driver.isWatchingForToss = true

        var game = SeedCatchGame()
        _ = game.toss(from: CGPoint(x: 520, y: 420), bird: driver.bodyCentre, in: screen)

        var caught = false
        var t = now
        let reach = driver.reachableCentreX(in: screen)
        for _ in 0..<180 {
            t = t.addingTimeInterval(1.0 / 30.0)
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: driver.bodyCentre,
                                   birdFootY: Double(driver.position.y),
                                   floorFootY: driver.floorY(in: screen),
                                   reach: reach,
                                   flightAimOffset: driver.flightAimOffset,
                                   in: screen)
            if events.contains(.caughtInAir) {
                caught = true
                break
            }
            driver.interactionStyle = .chaseFast
            driver.interactionTarget = game.aimTarget(bird: driver.bodyCentre,
                                                      reach: reach,
                                                      flightAimOffset: driver.flightAimOffset,
                                                      in: screen)
            driver.tick(dt: 1.0 / 30.0, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
        }
        #expect(caught, "expected Coco to take off and intercept a mid-screen tossed seed in mid-air")
    }

    @Test func driverLandsBesideFallenSeedAndPecksIt() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        driver.moveTo(CGPoint(x: 40, y: screen.minY))
        driver.isWatchingForToss = true

        // Low and far away so the seed lands before Coco can catch it in the air.
        var game = SeedCatchGame()
        _ = game.toss(from: CGPoint(x: 860, y: 40), bird: driver.bodyCentre, in: screen)

        var landed = false
        var startedPecking = false
        var sawPeckFrame = false
        var consumed = false
        var readyForNext = false
        var t = now
        let reach = driver.reachableCentreX(in: screen)

        for _ in 0..<360 {
            t = t.addingTimeInterval(1.0 / 30.0)
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: driver.bodyCentre,
                                   birdFootY: Double(driver.position.y),
                                   floorFootY: driver.floorY(in: screen),
                                   reach: reach,
                                   flightAimOffset: driver.flightAimOffset,
                                   in: screen)
            for event in events {
                switch event {
                case .landedOnFloor:
                    landed = true
                case .startedPecking(let seedX):
                    startedPecking = true
                    driver.interactionTarget = nil
                    driver.face(toward: seedX)
                    driver.eat()
                case .consumedOnGround:
                    consumed = true
                case .readyForNextAim:
                    readyForNext = true
                case .caughtInAir, .sessionFinished:
                    break
                }
            }
            if readyForNext { break }
            if let target = game.aimTarget(bird: driver.bodyCentre,
                                           reach: reach,
                                           flightAimOffset: driver.flightAimOffset,
                                           in: screen) {
                if case .inFlight = game.phase {
                    driver.interactionStyle = .chaseFast
                } else {
                    driver.interactionStyle = .chase
                }
                driver.interactionTarget = target
            } else {
                driver.interactionTarget = nil
            }
            driver.tick(dt: 1.0 / 30.0, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .reacting && driver.frame.name.hasPrefix("peck_") {
                sawPeckFrame = true
            }
        }

        #expect(landed, "expected far low seed to hit the floor")
        #expect(startedPecking, "expected Coco to land beside the fallen seed and begin pecking")
        #expect(sawPeckFrame, "expected Coco to play the peck animation")
        #expect(consumed, "expected the fallen seed to be consumed mid-peck")
        #expect(readyForNext, "expected the game to re-arm for the next toss")
        #expect(game.groundPecks == 1)
    }

    /// Regression test: with real 208x168 sprites `originBounds.y.lowerBound` reaches down to
    /// `screen.minY` (her feet on the very bottom edge), which used to let `interactionTarget`
    /// pull Coco's feet below the Dock when chasing or landing beside a fallen berry.
    @Test func fallenBerryNeverPullsCocoBelowTheDock() throws {
        let sim = Simulation(state: .fresh(now: now))
        let dockScreen = CGRect(x: 0, y: 80, width: 1000, height: 720)
        // Build a 1x 208x168 image matching real `idle.png` (opaque rows 60...141 from top).
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(data: nil,
                                         width: Canvas.width,
                                         height: Canvas.height,
                                         bitsPerComponent: 8,
                                         bytesPerRow: Canvas.width * 4,
                                         space: cs,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        // CGContext y=0 is bottom: rows 60...141 from top correspond to y=26..<108 from bottom.
        ctx.fill(CGRect(x: 51, y: 26, width: 105, height: 82))
        let cg = try #require(ctx.makeImage())
        let img = NSImage(cgImage: cg, size: Canvas.size)
        let realSized = try #require(Sprite(name: "idle", source: img))
        let set = BehaviourDriver.SpriteSet(idle: realSized, sad: realSized,
                                           blink: [realSized, realSized, realSized, realSized],
                                           petted: [realSized, realSized, realSized, realSized],
                                           walk: [realSized, realSized, realSized, realSized],
                                           fly: [realSized, realSized, realSized, realSized],
                                           peck: Array(repeating: realSized, count: 8),
                                           struggle: Array(repeating: realSized, count: 8),
                                           hatted: [:])
        let driver = BehaviourDriver(sim: sim, sprites: set,
                                     canvasSize: CGSize(width: Double(Canvas.width),
                                                        height: Double(Canvas.stageHeight)),
                                     scale: 1,
                                     start: CGPoint(x: 100, y: dockScreen.minY))
        #expect(driver.originBounds(in: dockScreen).y.lowerBound <= dockScreen.minY)

        driver.isWatchingForToss = true
        var game = SeedCatchGame()
        _ = game.toss(from: CGPoint(x: 820, y: dockScreen.minY + 35),
                      bird: driver.bodyCentre, in: dockScreen)

        var minFootY = Double.infinity
        var startedPecking = false
        var t = now
        let reach = driver.reachableCentreX(in: dockScreen)
        for _ in 0..<260 {
            t = t.addingTimeInterval(1.0 / 30.0)
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: driver.bodyCentre,
                                   birdFootY: Double(driver.position.y),
                                   floorFootY: driver.floorY(in: dockScreen),
                                   reach: reach,
                                   flightAimOffset: driver.flightAimOffset,
                                   in: dockScreen)
            if events.contains(where: { if case .startedPecking = $0 { return true }; return false }) {
                startedPecking = true
                driver.interactionTarget = nil
                driver.eat()
                break
            }
            driver.interactionStyle = .chaseFast
            driver.interactionTarget = game.aimTarget(bird: driver.bodyCentre,
                                                      reach: reach,
                                                      flightAimOffset: driver.flightAimOffset,
                                                      in: dockScreen)
            driver.tick(dt: 1.0 / 30.0, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: dockScreen)
            minFootY = min(minFootY, Double(driver.position.y))
        }

        #expect(startedPecking)
        #expect(minFootY >= Double(dockScreen.minY) - 0.01,
                "Coco dipped below the Dock: minFootY=\(minFootY), dockTop=\(dockScreen.minY)")
    }

    @Test func celebrateAirCatchFlaresWingsSwoopsUpAndThenGlidesDown() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withAirCatch: true)
        driver.moveTo(CGPoint(x: 400, y: 320))
        driver.isWatchingForToss = true

        let startY = Double(driver.position.y)
        driver.celebrateAirCatch()
        #expect(driver.behaviour == .reacting)
        #expect(driver.isAirborne)
        #expect(driver.frame.name == "air_catch_0")

        var peakY = startY
        var sawChewFrames = Set<String>()
        var finishedReaction = false
        var t = now
        for _ in 0..<45 {
            t = t.addingTimeInterval(1.0 / 30.0)
            driver.tick(dt: 1.0 / 30.0, now: t, cursor: CGPoint(x: 600, y: 200), screen: screen)
            peakY = max(peakY, Double(driver.position.y))
            if driver.behaviour == .reacting, driver.frame.name.hasPrefix("air_catch_") {
                sawChewFrames.insert(driver.frame.name)
            }
            if driver.behaviour != .reacting {
                finishedReaction = true
                break
            }
        }

        #expect(peakY > startY + 20, "expected an upward victory swoop on mid-air catch")
        #expect(sawChewFrames.contains("air_catch_1") && sawChewFrames.contains("air_catch_2")
                && sawChewFrames.contains("air_catch_3"),
                "expected mid-air snap and chew frames to play, saw \(sawChewFrames)")
        #expect(finishedReaction, "expected air catch flourish to finish cleanly")
    }

    @Test func reactionsAndCancellationClearAirCatchFlourishAndSnapToFloorWorks() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withAirCatch: true)
        driver.moveTo(CGPoint(x: 400, y: 320))
        driver.isWatchingForToss = true
        driver.celebrateAirCatch()
        #expect(driver.isAirborne)

        // Starting a different reaction must immediately cancel the upward air-catch swoop.
        let posBeforeRefuse = driver.position
        driver.refuse()
        #expect(!driver.isAirborne)
        var t = now
        for _ in 0..<10 {
            t = t.addingTimeInterval(1.0 / 30.0)
            driver.tick(dt: 1.0 / 30.0, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
        }
        #expect(driver.position == posBeforeRefuse,
                "a subsequent reaction must not inherit the air-catch upward swoop")

        // `snapToFloor` puts feet squarely on `floorY` before pecking.
        driver.moveTo(CGPoint(x: 400, y: driver.floorY(in: screen) + 8))
        driver.snapToFloor(in: screen)
        #expect(Double(driver.position.y) == driver.floorY(in: screen))

        // `beginDrag` and `settle` clear `isWatchingForToss`.
        driver.beginDrag()
        #expect(!driver.isWatchingForToss)
        driver.isWatchingForToss = true
        driver.settle(screen: screen)
        #expect(!driver.isWatchingForToss)
    }

    @Test func happyStrollsOccasionallyMiniHopOnWalkUpBeats() throws {
        // Fresh state starts happy (hunger 100, affection 100, energy 100).
        let sim = Simulation(state: .fresh(now: now))
        #expect(sim.mood == .happy)
        let driver = try makeDriver(sim)
        driver.moveTo(CGPoint(x: 400, y: driver.floorY(in: screen)))

        var sawHoppingWalk = false
        var sawDownBeatZero = false
        var sawUpBeatLift = false
        var t = now

        // Trigger enough autonomous decisions to observe at least one happy hopping stroll.
        for _ in 0..<20000 {
            t = t.addingTimeInterval(0.125)
            driver.tick(dt: 0.125, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .walking, driver.isHopping {
                sawHoppingWalk = true
                let frame = driver.frame.name
                let baseY = (Double(driver.position.y) - driver.floorOffset).rounded()
                let shownY = Double(driver.displayPosition.y)
                if frame == "walk_2" || frame == "walk_1" {
                    #expect(driver.hopOffset == BehaviourDriver.hopLiftPixels)
                    #expect(shownY == (Double(driver.position.y) - driver.floorOffset + BehaviourDriver.hopLiftPixels).rounded())
                    sawUpBeatLift = true
                } else if frame == "walk_0" || frame == "walk_3" {
                    #expect(driver.hopOffset == 0)
                    #expect(shownY == baseY)
                    sawDownBeatZero = true
                }
                if sawUpBeatLift && sawDownBeatZero { break }
            }
        }
        #expect(sawHoppingWalk, "expected happy Coco to occasionally mini-hop while strolling")
        #expect(sawUpBeatLift && sawDownBeatZero, "expected hop lift on walk_2/walk_1 and zero on walk_0/walk_3")

        // Transitioning out of walking clears hopping immediately.
        driver.stay(for: 1)
        #expect(!driver.isHopping)
        #expect(driver.hopOffset == 0)

        // Sad Coco never hops.
        var sadState = SavedState.fresh(now: now)
        sadState.needs.affection = 10
        let sadSim = Simulation(state: sadState)
        #expect(sadSim.mood == .sad)
        let sadDriver = try makeDriver(sadSim)
        sadDriver.moveTo(CGPoint(x: 400, y: sadDriver.floorY(in: screen)))
        var ts = now
        for _ in 0..<600 {
            ts = ts.addingTimeInterval(0.25)
            sadDriver.tick(dt: 0.25, now: ts, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            #expect(!sadDriver.isHopping)
        }
    }

    // MARK: - Need-aware, Drowsy & Simulated-Clock FSM Behaviour

    @Test func hungryCocoForagesOnFloorWhileFullCocoDoesNot() throws {
        let farCursor = CGPoint(x: -5000, y: -5000)

        // Hungry Coco (< 40) occasionally pecks the floor foraging for crumbs.
        var hungryState = SavedState.fresh(now: now)
        hungryState.needs.hunger = 25
        let hungryDriver = try makeDriver(Simulation(state: hungryState))
        hungryDriver.moveTo(CGPoint(x: 400, y: hungryDriver.floorY(in: screen)))

        var sawForage = false
        for i in 0..<20000 {
            hungryDriver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                              cursor: farCursor, screen: screen)
            if hungryDriver.behaviour == .resting && hungryDriver.frame.name.hasPrefix("peck_") {
                sawForage = true
                break
            }
        }
        #expect(sawForage, "expected hungry Coco to occasionally forage by pecking the floor")

        // Well-fed Coco never spontaneously pecks the floor.
        let fullDriver = try makeDriver(Simulation(state: .fresh(now: now)))
        fullDriver.moveTo(CGPoint(x: 400, y: fullDriver.floorY(in: screen)))
        var fullForaged = false
        for i in 0..<600 {
            fullDriver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                            cursor: farCursor, screen: screen)
            if fullDriver.behaviour == .resting && fullDriver.frame.name.hasPrefix("peck_") {
                fullForaged = true
            }
        }
        #expect(!fullForaged, "well-fed Coco should not spontaneously forage on the floor")
    }

    @Test func lonelyCocoToleratesCloserCursorAndPrefersFrontmostWindow() throws {
        // Low affection (< 45) lowers personalSpace and waryDistance so Coco lets the
        // human come closer without bolting.
        var lonelyState = SavedState.fresh(now: now)
        lonelyState.needs.affection = 25
        let lonelyDriver = try makeDriver(Simulation(state: lonelyState))
        lonelyDriver.moveTo(CGPoint(x: 400, y: lonelyDriver.floorY(in: screen)))
        lonelyDriver.stay(for: 60)

        // At 90 pt distance: a normal Coco (< 110) startles immediately, while a lonely
        // Coco (effectivePersonalSpace = 75, effectiveWaryDistance = 155) only gets wary.
        let mediumCursor = CGPoint(x: lonelyDriver.bodyCentre.x + 90, y: lonelyDriver.bodyCentre.y)
        lonelyDriver.tick(dt: 0.1, now: now.addingTimeInterval(0.1), cursor: mediumCursor, screen: screen)
        #expect(lonelyDriver.behaviour == .wary,
                "lonely Coco should stay wary at 90 pt instead of immediately fleeing")

        // Normal high-affection Coco at the exact same 90 pt distance immediately flees.
        let normalDriver = try makeDriver(Simulation(state: .fresh(now: now)))
        normalDriver.moveTo(CGPoint(x: 400, y: normalDriver.floorY(in: screen)))
        normalDriver.stay(for: 60)
        let normalCursor = CGPoint(x: normalDriver.bodyCentre.x + 90, y: normalDriver.bodyCentre.y)
        normalDriver.tick(dt: 0.1, now: now.addingTimeInterval(0.1), cursor: normalCursor, screen: screen)
        #expect(normalDriver.behaviour == .flying || normalDriver.behaviour == .walking,
                "normal Coco should immediately flee at 90 pt")

        // When choosing among multiple windows, lonely Coco prefers the frontmost window.
        let frontWindow = Perch(id: 301,
                                frame: CGRect(x: 150, y: 120, width: 320, height: 280),
                                exposedTopSpans: [242...434],
                                unoccludedTopSpans: [150...470],
                                isApplicationWindow: true)
        let backWindow = Perch(id: 302,
                               frame: CGRect(x: 520, y: 120, width: 320, height: 280),
                               exposedTopSpans: [612...804],
                               unoccludedTopSpans: [520...840],
                               isApplicationWindow: true)
        let perchDriver = try makeDriver(Simulation(state: lonelyState), withPerchLand: true)
        perchDriver.moveTo(CGPoint(x: 40, y: 0))
        perchDriver.availablePerches = [frontWindow, backWindow]
        var landedX: Double?
        // Ten minutes: she perches when she feels like it, and two were not always enough.
        for i in 0..<12000 {
            perchDriver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                             cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if perchDriver.behaviour == .perched {
                landedX = perchDriver.bodyCentre.x
                break
            }
        }
        let x = try #require(landedX, "expected lonely Coco to perch on a window")
        #expect(x >= 150 && x <= 470, "expected lonely Coco to pick the frontmost window, landed at x=\(x)")
    }

    @Test func drowsyCocoStaysPerchedWithoutVoluntarilyDeparting() throws {
        var drowsyState = SavedState.fresh(now: now)
        drowsyState.needs.energy = 24
        let driver = try makeDriver(Simulation(state: drowsyState), withPerchLand: true)
        let window = Perch(id: 305,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           unoccludedTopSpans: [200...700],
                           isApplicationWindow: true)
        dropOntoWindow(driver, window: window, at: now)
        #expect(driver.behaviour == .perched)

        // Tick well past a normal perch stay (~120s): drowsy Coco stays cozily put instead
        // of voluntarily flying off right before Deep Sleep.
        for i in 0..<1200 {
            driver.tick(dt: 0.1, now: now.addingTimeInterval(Double(i) * 0.1),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            #expect(driver.behaviour == .perched)
        }
    }

    @Test func wallClockJumpDoesNotPrematurelyExpireBehaviourTimers() throws {
        let driver = try makeDriver(Simulation(state: .fresh(now: now)), withPerchLand: true)
        let window = Perch(id: 306,
                           frame: CGRect(x: 200, y: 100, width: 500, height: 300),
                           exposedTopSpans: [292...664],
                           unoccludedTopSpans: [200...700],
                           isApplicationWindow: true)
        dropOntoWindow(driver, window: window, at: now)
        #expect(driver.behaviour == .perched)

        // Simulate waking up 10 hours later on the wall clock with normal live `dt = 0.05`:
        // because timers run on `simTime` rather than `Date()`, Coco remains calmly perched.
        let tenHoursLater = now.addingTimeInterval(10 * 3600)
        for i in 0..<20 {
            driver.tick(dt: 0.05, now: tenHoursLater.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            #expect(driver.behaviour == .perched)
        }
    }

    // MARK: - Space Switch Arrival

    @Test func awakeSpaceSwitchFliesInFromNearestOuterEdgeAndLandsOnFloor() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        driver.moveTo(CGPoint(x: 780, y: driver.floorY(in: screen)))
        driver.availablePerches = []

        let arrival = driver.arriveOnNewSpace(visibleScreen: screen,
                                              fullScreen: screen,
                                              openEdges: [.left, .right],
                                              cursor: CGPoint(x: -5000, y: -5000))
        #expect(arrival == .flyIn(fromEdge: .right, needsEdgeFade: false))
        #expect(driver.behaviour == .flying)
        #expect(driver.isAirborne)
        #expect(!driver.facingRight, "entering from right edge should face inward (left)")
        #expect(driver.position.x > screen.maxX - 100, "should start off-screen past the right bezel")
        #expect(screen.contains(driver.screenAnchorPoint),
                "screenAnchorPoint should stay inside target display while starting off-screen")

        var landed = false
        for i in 0..<80 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .resting { landed = true; break }
        }
        #expect(landed, "Coco should finish flying in and rest within 4s")
        #expect(abs(driver.position.y - driver.floorY(in: screen)) < 2.0)
        #expect(driver.bodyCentre.x > screen.midX, "entering from right should settle in right outer third")
    }

    @Test func perchedCocoSwitchingSpaceGlidesOntoNewSpaceWindowWithoutFalling() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        let oldWindow = Perch(id: 401,
                              frame: CGRect(x: 100, y: 120, width: 320, height: 280),
                              exposedTopSpans: [192...384],
                              unoccludedTopSpans: [100...420],
                              isApplicationWindow: true)
        dropOntoWindow(driver, window: oldWindow, at: now)
        #expect(driver.behaviour == .perched)

        // New Space has a completely different window on the left half; oldWindow is gone.
        let newWindow = Perch(id: 402,
                              frame: CGRect(x: 80, y: 160, width: 380, height: 260),
                              exposedTopSpans: [172...424],
                              unoccludedTopSpans: [80...460],
                              isApplicationWindow: true)
        driver.availablePerches = [newWindow]

        let arrival = driver.arriveOnNewSpace(visibleScreen: screen,
                                              fullScreen: screen,
                                              openEdges: [.left, .right],
                                              cursor: CGPoint(x: -5000, y: -5000))
        #expect(arrival == .flyIn(fromEdge: .left, needsEdgeFade: false))
        #expect(driver.behaviour == .perchingApproach)

        var sawFall = false
        var perchedOnNew = false
        for i in 0..<80 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .falling { sawFall = true }
            if driver.behaviour == .perched { perchedOnNew = true; break }
        }
        #expect(!sawFall, "Coco should fly onto the new Space instead of falling off the vanished perch")
        #expect(perchedOnNew, "Coco should land directly onto the new Space's window perch")
        #expect(abs(driver.position.y - Double(newWindow.frame.maxY)) < 2.0)
    }

    @Test func spaceSwitchRespectsBlockedAdjacentMonitorEdges() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        driver.moveTo(CGPoint(x: 800, y: driver.floorY(in: screen)))
        driver.availablePerches = []

        // Right edge touches another display: fall back to the free left bezel.
        let leftFallback = driver.arriveOnNewSpace(visibleScreen: screen,
                                                   fullScreen: screen,
                                                   openEdges: [.left],
                                                   cursor: CGPoint(x: -5000, y: -5000))
        #expect(leftFallback == .flyIn(fromEdge: .left, needsEdgeFade: false))

        // Both edges touch other displays: keep preferred side and request an edge fade.
        driver.stay(for: 10)
        driver.moveTo(CGPoint(x: 800, y: driver.floorY(in: screen)))
        let middleDisplay = driver.arriveOnNewSpace(visibleScreen: screen,
                                                    fullScreen: screen,
                                                    openEdges: [],
                                                    cursor: CGPoint(x: -5000, y: -5000))
        #expect(middleDisplay == .flyIn(fromEdge: .right, needsEdgeFade: true))
    }

    @Test func sleepingCocoFadesInCalmlyOnNewSpaceWithoutFlying() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        let oldWindow = Perch(id: 410,
                              frame: CGRect(x: 200, y: 120, width: 420, height: 280),
                              exposedTopSpans: [292...584],
                              unoccludedTopSpans: [200...620],
                              isApplicationWindow: true)
        dropOntoWindow(driver, window: oldWindow, at: now)
        sim.putToSleep(at: now)
        for i in 0..<20 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
        }
        #expect(driver.behaviour == .sleeping)

        // New Space has no windows under her: she settles quietly on the floor and fades in.
        driver.availablePerches = []
        let arrival = driver.arriveOnNewSpace(visibleScreen: screen,
                                              fullScreen: screen,
                                              openEdges: [.left, .right],
                                              cursor: CGPoint(x: -5000, y: -5000))
        #expect(arrival == .fadeIn)
        #expect(driver.behaviour == .sleeping)
        #expect(!driver.isAirborne)
        #expect(abs(driver.position.y - driver.floorY(in: screen)) < 2.0)
    }

    @Test func focusingCocoFadesInCalmlyOnNewSpaceWithoutFlying() throws {
        let sim = Simulation(state: .fresh(now: now))
        sim.markFirstLaunchDone()
        let driver = try makeDriver(sim, withPerchLand: true)
        driver.availablePerches = []
        sim.startFocus(at: now)
        driver.beginFocus(now: now, in: screen)

        let arrival = driver.arriveOnNewSpace(visibleScreen: screen,
                                              fullScreen: screen,
                                              openEdges: [.left, .right],
                                              cursor: CGPoint(x: -5000, y: -5000))
        #expect(arrival == .fadeIn)
        #expect(driver.behaviour == .resting)
        #expect(!driver.isAirborne)
    }

    @Test func rapidSpaceSwitchMidEntryRestartsCleanlyAndLands() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        driver.moveTo(CGPoint(x: 150, y: driver.floorY(in: screen)))
        driver.availablePerches = []

        _ = driver.arriveOnNewSpace(visibleScreen: screen,
                                    fullScreen: screen,
                                    openEdges: [.left, .right],
                                    cursor: CGPoint(x: -5000, y: -5000))
        // Mid-flight, user immediately swipes again to a third Space.
        for i in 0..<4 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
        }
        let second = driver.arriveOnNewSpace(visibleScreen: screen,
                                             fullScreen: screen,
                                             openEdges: [.left, .right],
                                             cursor: CGPoint(x: -5000, y: -5000))
        #expect(second == .flyIn(fromEdge: .left, needsEdgeFade: false))

        var landed = false
        for i in 4..<100 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .resting { landed = true; break }
        }
        #expect(landed, "rapid consecutive Space switch should still land cleanly")
    }

    @Test func spaceTrackerInfersOppositeEdgeOfDepartingDesktopAndHandlesClosedFullscreenSpace() throws {
        @MainActor final class Box {
            var value: [SpaceTracker.DisplaySpaces]
            init(_ value: [SpaceTracker.DisplaySpaces]) { self.value = value }
        }
        let current = Box([
            SpaceTracker.DisplaySpaces(displayID: "DISP-A", currentSpaceID: 1, orderedSpaceIDs: [1, 25, 42, 33])
        ])
        let tracker = SpaceTracker { current.value }
        tracker.prime()

        // Swipe right (Desktop 1 -> Desktop 2): Desktop 1 slid away to the left -> enter from left.
        current.value = [
            SpaceTracker.DisplaySpaces(displayID: "DISP-A", currentSpaceID: 25, orderedSpaceIDs: [1, 25, 42, 33])
        ]
        #expect(tracker.entryEdge(forDisplayUUID: "DISP-A") == .left)

        // Swipe right again into a full-screen Space (25 -> 33): still moving right -> enter from left.
        current.value = [
            SpaceTracker.DisplaySpaces(displayID: "DISP-A", currentSpaceID: 33, orderedSpaceIDs: [1, 25, 42, 33])
        ]
        #expect(tracker.entryEdge(forDisplayUUID: "DISP-A") == .left)

        // Exit full-screen Space (33 closes, back to 25 at index 1 < previous index 3) -> enter from right.
        current.value = [
            SpaceTracker.DisplaySpaces(displayID: "DISP-A", currentSpaceID: 25, orderedSpaceIDs: [1, 25, 42])
        ]
        #expect(tracker.entryEdge(forDisplayUUID: "DISP-A") == .right)

        // Swipe left (25 -> 1): Desktop 2 slid away to the right -> enter from right.
        current.value = [
            SpaceTracker.DisplaySpaces(displayID: "DISP-A", currentSpaceID: 1, orderedSpaceIDs: [1, 25, 42])
        ]
        #expect(tracker.entryEdge(forDisplayUUID: "DISP-A") == .right)

        // Same Space again (e.g. cancelled Mission Control) -> nil.
        #expect(tracker.entryEdge(forDisplayUUID: "DISP-A") == nil)
    }

    @Test func explicitSpaceDirectionOverridesNearestEdgeAndFadesIfBorderingMonitor() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withPerchLand: true)
        // Coco was sitting on the far right, but user swiped RIGHT (old desktop slid left).
        driver.moveTo(CGPoint(x: 820, y: driver.floorY(in: screen)))
        driver.availablePerches = []

        let fromLeft = driver.arriveOnNewSpace(visibleScreen: screen,
                                               fullScreen: screen,
                                               entryEdge: .left,
                                               openEdges: [.left, .right],
                                               cursor: CGPoint(x: -5000, y: -5000))
        #expect(fromLeft == .flyIn(fromEdge: .left, needsEdgeFade: false))
        #expect(driver.facingRight)

        // When the physically correct edge borders another display, keep the true direction
        // and request an edge fade instead of coming from the wrong side.
        driver.stay(for: 10)
        let borderedLeft = driver.arriveOnNewSpace(visibleScreen: screen,
                                                   fullScreen: screen,
                                                   entryEdge: .left,
                                                   openEdges: [.right],
                                                   cursor: CGPoint(x: -5000, y: -5000))
        #expect(borderedLeft == .flyIn(fromEdge: .left, needsEdgeFade: true))
    }

    // MARK: - Petting & Display Changes

    private var testWindow: Perch {
        Perch(id: 42, frame: CGRect(x: 200, y: 100, width: 500, height: 300),
              exposedTopSpans: [292...664], isApplicationWindow: true)
    }

    @Test func aPettedCocoDoesNotFleeTheHandThatPettedHer() throws {
        let driver = try makeDriver(Simulation(state: .fresh(now: now)))
        driver.moveTo(CGPoint(x: 400, y: driver.floorY(in: screen)))
        driver.stay(for: 60)
        driver.beginDrag()
        driver.acceptPetting()
        let hand = driver.bodyCentre
        for _ in 0..<40 where driver.behaviour != .resting {
            driver.tick(dt: 0.1, now: now, cursor: hand, screen: screen)
        }
        try #require(driver.behaviour == .resting)
        // Rule out the things she does on a whim, so that only the hand could move her.
        driver.stay(for: 60)
        for _ in 0..<20 { driver.tick(dt: 0.1, now: now, cursor: hand, screen: screen) }
        #expect(driver.behaviour == .resting)

        // The welcome lasts only as long as the hand stays.
        driver.tick(dt: 0.1, now: now, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
        driver.stay(for: 60)
        driver.tick(dt: 0.1, now: now, cursor: driver.bodyCentre, screen: screen)
        #expect(driver.behaviour == .walking || driver.behaviour == .flying)
    }

    @Test func aClickNeverShowsHerStruggling() throws {
        let driver = try makeDriver(Simulation(state: .fresh(now: now)))
        driver.moveTo(CGPoint(x: 400, y: driver.floorY(in: screen)))
        driver.stay(for: 60)
        driver.beginDrag()
        for _ in 0..<10 {
            #expect(!driver.frame.name.hasPrefix("struggle"))
            driver.tick(dt: 0.05, now: now, cursor: driver.bodyCentre, screen: screen)
        }
        driver.acceptPetting()
        #expect(!driver.frame.name.hasPrefix("struggle"))

        // Carried off, she does, and moving on does not restart the clip.
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 410, y: 300))
        let first = driver.frame.name
        #expect(first.hasPrefix("struggle"))
        driver.tick(dt: 0.08, now: now, cursor: driver.bodyCentre, screen: screen)
        driver.dragged(to: CGPoint(x: 420, y: 300))
        #expect(driver.frame.name.hasPrefix("struggle"))
        #expect(driver.frame.name != first)
    }

    @Test func pettedPastHerLimitOnAPerchSheAlwaysTakesOff() throws {
        // Repeated because the bug was a 40% roll.
        for _ in 0..<25 {
            let driver = try makeDriver(Simulation(state: .fresh(now: now)))
            driver.availablePerches = [testWindow]
            driver.beginDrag()
            driver.dragged(to: CGPoint(x: 360, y: 430))
            driver.endDrag(screen: screen)
            for _ in 0..<60 where driver.behaviour != .perched {
                driver.tick(dt: 0.05, now: now, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            }
            try #require(driver.behaviour == .perched)
            driver.beginDrag()
            driver.flee(from: driver.bodyCentre, in: screen)
            #expect(driver.behaviour == .perchTakeoff)
        }
    }

    @Test func losingHerDisplayBringsHerBackAwakeOrAsleep() throws {
        let external = CGRect(x: 1000, y: 900, width: 1000, height: 800)
        let nowhere = CGPoint(x: -5000, y: -5000)

        let awake = try makeDriver(Simulation(state: .fresh(now: now)))
        awake.moveTo(CGPoint(x: 1500, y: 1300))
        awake.stay(for: 60)
        #expect(!awake.returnToScreen(external))
        #expect(awake.returnToScreen(screen))
        #expect(screen.contains(awake.bodyCentre))
        #expect(!awake.returnToScreen(screen))

        let sleeper = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.sleep = .deep
            state.needs.energy = 10
            return state
        }())
        let asleep = try makeDriver(sleeper)
        asleep.moveTo(CGPoint(x: 1500, y: 1300))
        for _ in 0..<200 { asleep.tick(dt: 0.05, now: now, cursor: nowhere, screen: external) }
        try #require(asleep.behaviour == .sleeping)
        #expect(asleep.returnToScreen(screen))
        for _ in 0..<20 { asleep.tick(dt: 0.05, now: now, cursor: nowhere, screen: screen) }
        #expect(asleep.behaviour == .sleeping)
        #expect(screen.contains(asleep.bodyCentre))
    }

    // MARK: - The Dock and the bottom of the screen

    private var nowhere: CGPoint { CGPoint(x: -5000, y: -5000) }

    private func dockPerch(_ x: ClosedRange<Double>, height: Double = 90) -> Perch {
        DockGeometry.perch(for: CGRect(x: x.lowerBound, y: 0,
                                       width: x.upperBound - x.lowerBound, height: height))
    }

    private func run(_ driver: BehaviourDriver, seconds: Double, in area: CGRect? = nil,
                     each check: () -> Bool = { true }) {
        for _ in 0..<Int(seconds / 0.05) {
            driver.tick(dt: 0.05, now: now, cursor: nowhere, screen: area ?? screen)
            if !check() { return }
        }
    }

    /// Whether she has stopped below the Dock's top, which stands in for the ground.
    private func covers(_ dock: Perch, _ driver: BehaviourDriver) -> Bool {
        !driver.isAirborne && driver.behaviour != .walking && driver.position.y < dock.frame.maxY - 4
    }

    /// Standing on the bottom edge of the screen at the far left, where no normal Dock reaches.
    private func grounded(_ sim: Simulation) throws -> BehaviourDriver {
        let driver = try makeDriver(sim, withPerchLand: true, withPerchNibble: true, withBudgieAnims: true)
        driver.moveTo(CGPoint(x: -40, y: 0))
        driver.stay(for: 600)
        return driver
    }

    @Test func theDockAndTheGroundStandInForEachOther() throws {
        let dock = dockPerch(180...820)
        for (windows, hasDock) in [([], true), ([testWindow], true), ([], false), ([testWindow], false)] {
            var standing = 0, inTheAir = 0, onWindow = 0, atTheBottom = 0, hovered = false
            let bottom = hasDock ? 90.0 : 0.0
            for _ in 0..<3 {
                let driver = try makeDriver(Simulation(state: .fresh(now: now)),
                                            withPerchLand: true, withPerchNibble: true, withBudgieAnims: true)
                driver.availablePerches = windows + (hasDock ? [dock] : [])
                run(driver, seconds: 3000) {
                    let y = Double(driver.position.y)
                    if !driver.isAirborne, y < bottom - 4 {
                        Issue.record("stopped at \(driver.position), \(driver.behaviour), Dock: \(hasDock)")
                        return false
                    }
                    if driver.behaviour == .resting, y != bottom {
                        hovered = true
                        #expect(y >= bottom + BehaviourDriver.hoverHeight, "just short of the bottom")
                    }
                    // Corner nibbling shakes her by a couple of points.
                    if !driver.isAirborne, abs(y - bottom) <= 4 {
                        standing += 1
                        atTheBottom += 1
                    } else if driver.behaviour == .perched {
                        standing += 1
                        onWindow += 1
                    } else {
                        inTheAir += 1
                    }
                    return true
                }
            }
            let share = Double(standing) / Double(standing + inTheAir)
            #expect(abs(share - 0.6) < 0.12, "standing \(share), windows \(windows.count), Dock \(hasDock)")
            #expect(hovered && atTheBottom > 0 && (onWindow > 0) == !windows.isEmpty)
        }
    }

    @Test func sheNeverFliesFromALedgeStraightBackToTheSameOne() throws {
        let dock = dockPerch(180...820)
        let left = Perch(id: 11, frame: CGRect(x: 60, y: 200, width: 400, height: 250))
        let right = Perch(id: 12, frame: CGRect(x: 540, y: 250, width: 400, height: 300))
        for ledges in [[dock], [left], [left, dock], [left, right, dock]] {
            let driver = try makeDriver(Simulation(state: .fresh(now: now)),
                                        withPerchLand: true, withPerchNibble: true, withBudgieAnims: true)
            driver.availablePerches = ledges
            // The ledge she took off from, until she stops anywhere else.
            var last: Double?, leftIt = false, moves = 0
            run(driver, seconds: 6000) {
                switch driver.behaviour {
                case .perched:
                    // Corner nibbling shakes her by a couple of points.
                    let top = ledges.map { Double($0.frame.maxY) }
                        .min { abs($0 - driver.position.y) < abs($1 - driver.position.y) }
                    if leftIt, let last {
                        moves += 1
                        #expect(top != last, "straight back to the ledge at \(last)")
                    }
                    last = top
                    leftIt = false
                case .perchTakeoff:
                    leftIt = true
                case .resting:
                    last = nil
                    leftIt = false
                default:
                    break
                }
                return true
            }
            #expect((moves > 0) == (ledges.count > 1), "\(moves) moves between \(ledges.count) ledges")
        }
    }

    @Test func neverJustShortOfTheGroundSheComesDownToTheVeryEdge() throws {
        let driver = try makeDriver(Simulation(state: .fresh(now: now)))
        driver.moveTo(CGPoint(x: 400, y: BehaviourDriver.hoverHeight - 1))
        driver.stay(for: 60)
        run(driver, seconds: 5) { driver.behaviour != .resting || driver.position.y != 0 }
        #expect(driver.behaviour == .resting)
        #expect(driver.position.y == 0)
    }

    @Test func aDockAppearingSendsHerOffTheGroundEvenBesideIt() throws {
        for focusing in [false, true] {
            let sim = Simulation(state: .fresh(now: now))
            let driver = try grounded(sim)
            if focusing {
                sim.markFirstLaunchDone()
                sim.startFocus(at: now)
                try #require(sim.isFocusing)
                driver.beginFocus(in: screen)
            } else {
                driver.stay(for: 60)
            }
            run(driver, seconds: 3)
            try #require(driver.behaviour == .resting && driver.position.y == 0)
            let dock = dockPerch(180...820)
            driver.availablePerches = [dock]
            driver.tick(dt: 0.05, now: now, cursor: nowhere, screen: screen)
            #expect(driver.behaviour == .flying)
            run(driver, seconds: 12) { driver.behaviour == .flying }
            #expect(!covers(dock, driver))
            if focusing { #expect(driver.position.y == 90) }
        }
    }

    @Test func aDockCoveringWhereSheIsWalkingToDoesNotStopHerThere() throws {
        for grown in [dockPerch(180...820), dockPerch(0...1000)] {
            let driver = try grounded(Simulation(state: .fresh(now: now)))
            driver.moveTo(CGPoint(x: 400, y: 0))
            // Run off the only sure way: startled, until the roll comes up on foot.
            for _ in 0..<60 where driver.behaviour != .walking {
                driver.moveTo(CGPoint(x: 400, y: 0))
                driver.flee(from: CGPoint(x: 600, y: 0), in: screen)
            }
            try #require(driver.behaviour == .walking)
            driver.availablePerches = [grown]
            run(driver, seconds: 30) {
                #expect(!covers(grown, driver))
                return driver.behaviour == .walking || driver.behaviour == .flying
            }
            #expect(driver.behaviour != .walking)
        }
    }

    @Test func aDockAppearingOverHerInHerSleepStartlesHerToAClearSpot() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.sleep = .deep
            state.needs.energy = 10
            return state
        }())
        let driver = try makeDriver(sim)
        driver.moveTo(CGPoint(x: 400, y: 0))
        run(driver, seconds: 2)
        try #require(driver.behaviour == .sleeping)

        let dock = dockPerch(180...820)
        driver.availablePerches = [dock]
        driver.tick(dt: 0.05, now: now, cursor: nowhere, screen: screen)
        #expect(driver.behaviour == .flying)
        run(driver, seconds: 12)
        #expect(driver.behaviour == .sleeping)
        #expect(driver.position.y == 90)
    }

    @Test func onTheDockSheOnlyMindsLosingHerFooting() throws {
        func perchedOnDock() throws -> BehaviourDriver {
            let driver = try grounded(Simulation(state: .fresh(now: now)))
            driver.availablePerches = [dockPerch(200...800)]
            driver.beginDrag()
            // Off to one side, so that a shorter Dock can leave her behind.
            driver.dragged(to: CGPoint(x: 180, y: 100))
            driver.endDrag(screen: screen)
            run(driver, seconds: 5) { driver.behaviour != .perched }
            try #require(driver.behaviour == .perched)
            return driver
        }

        let calm = try perchedOnDock()
        calm.availablePerches = [dockPerch(160...840)]
        run(calm, seconds: 1)
        #expect(calm.behaviour == .perched)

        for lost in [[dockPerch(200...800, height: 70)], [dockPerch(200...800, height: 110)],
                     [dockPerch(400...600)], []] {
            let driver = try perchedOnDock()
            driver.availablePerches = lost
            driver.tick(dt: 0.05, now: now, cursor: nowhere, screen: screen)
            #expect(driver.isAirborne)
            #expect(driver.behaviour != .falling)
        }
    }

    /// Past its rounded end she once hung in the air, with no footing to come down on.
    @Test func theDockIsTheFloorHoweverWideItIs() throws {
        for (dock, focusing) in [(dockPerch(180...820), false), (dockPerch(180...820), true),
                                 (dockPerch(0...1000), false), (dockPerch(0...1000), true),
                                 (dockPerch(100...900), false), (dockPerch(100...900), true)] {
            let sim = Simulation(state: .fresh(now: now))
            let driver = try grounded(sim)
            // Out by the end of it, where the ledge is rounded.
            driver.moveTo(CGPoint(x: -40, y: 200))
            driver.availablePerches = [dock]
            if focusing {
                sim.markFirstLaunchDone()
                sim.startFocus(at: now)
                try #require(sim.isFocusing)
                driver.beginFocus(in: screen)
            }
            run(driver, seconds: 10) { driver.behaviour != .perched }
            #expect(driver.behaviour == .perched)
            #expect(driver.position.y == 90)
            run(driver, seconds: 120) {
                #expect(!covers(dock, driver))
                return !covers(dock, driver)
            }
        }
    }

    @Test func arrivingWhereThereIsADockSheLandsClearOfIt() throws {
        for side in [Perches.Edge.left, .right] {
            let driver = try grounded(Simulation(state: .fresh(now: now)))
            let dock = dockPerch(180...820)
            driver.availablePerches = [dock]
            driver.arriveOnNewSpace(visibleScreen: screen, fullScreen: screen, entryEdge: side, cursor: nowhere)
            run(driver, seconds: 4) {
                #expect(!covers(dock, driver))
                return driver.isAirborne
            }
            #expect(!driver.isAirborne)
            #expect(driver.position.y == 90)
        }
    }

    private func perchedOnDock(_ dock: Perch, atX x: Double) throws -> BehaviourDriver {
        let driver = try grounded(Simulation(state: .fresh(now: now)))
        driver.availablePerches = [dock]
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: x, y: 100))
        driver.endDrag(screen: screen)
        run(driver, seconds: 5) { driver.behaviour != .perched }
        try #require(driver.behaviour == .perched)
        return driver
    }

    /// With one display above another, the lower one's Dock is out of reach.
    @Test func aDockOnTheDisplayBelowIsNoLedge() throws {
        let upper = CGRect(x: 0, y: 800, width: 1000, height: 800)
        for focusing in [true, false] {
            let sim = Simulation(state: .fresh(now: now))
            let driver = try grounded(sim)
            driver.moveTo(CGPoint(x: 400, y: 1100))
            driver.availablePerches = [dockPerch(180...820)]
            if focusing {
                sim.markFirstLaunchDone()
                sim.startFocus(at: now)
                try #require(sim.isFocusing)
                driver.beginFocus(in: upper)
            } else {
                driver.stay(for: 0)
            }
            var approached = false
            run(driver, seconds: focusing ? 15 : 200, in: upper) {
                approached = approached || driver.behaviour == .perchingApproach
                return true
            }
            #expect(!approached, "headed for a Dock on another display, focusing: \(focusing)")
            if focusing {
                #expect(!driver.isAirborne)
                #expect(driver.position.y == upper.minY)
            }
        }
    }

    @Test func onTheDockSheFleesAwayFromTheCursor() throws {
        for side in [-1.0, 1.0] {
            let driver = try perchedOnDock(dockPerch(100...900), atX: 400)
            let startX = driver.bodyCentre.x
            // Close enough to worry her, then she turns to look at it, then bolts.
            let cursor = CGPoint(x: startX + side * 150, y: driver.bodyCentre.y)
            for _ in 0..<80 { driver.tick(dt: 0.05, now: now, cursor: cursor, screen: screen) }
            #expect((driver.bodyCentre.x - startX) * side < -40, "did not get away from the cursor")
        }
    }

    @Test func arrivingOnADockSheKeepsClearOfTheCursor() throws {
        for (side, cursorX) in [(Perches.Edge.left, 290.0), (.right, 710.0)] {
            for _ in 0..<20 {
                let driver = try grounded(Simulation(state: .fresh(now: now)))
                driver.availablePerches = [dockPerch(240...760)]
                let cursor = CGPoint(x: cursorX, y: 100)
                driver.arriveOnNewSpace(visibleScreen: screen, fullScreen: screen, entryEdge: side, cursor: cursor)
                run(driver, seconds: 4) { driver.isAirborne }
                let centre = driver.bodyCentre
                #expect(hypot(centre.x - cursor.x, centre.y - cursor.y) >= driver.effectivePersonalSpace)
            }
        }
    }

    @Test func aDockAppearingWhileSheFliesInIsWhereSheLands() throws {
        for delay in [0.1, 0.5, 0.9] {
            let driver = try grounded(Simulation(state: .fresh(now: now)))
            let dock = dockPerch(180...820)
            driver.arriveOnNewSpace(visibleScreen: screen, fullScreen: screen, entryEdge: .left, cursor: nowhere)
            run(driver, seconds: delay)
            driver.availablePerches = [dock]
            // One tick may pass before she sees it; after that she must stay clear of it.
            var lowest = Double.infinity
            run(driver, seconds: 4) {
                if !driver.isAirborne { lowest = min(lowest, driver.position.y) }
                return driver.behaviour != .perched
            }
            #expect(driver.behaviour == .perched)
            #expect(lowest >= 90, "touched down in front of the Dock")
        }
    }

    @Test func aTinyDockStillHoldsHer() throws {
        for width in [50.0, 65, 100, 140] {
            let driver = try grounded(Simulation(state: .fresh(now: now)))
            // Too low for a pause in mid-air, so she has to come down.
            driver.moveTo(CGPoint(x: 100, y: 100))
            driver.stay(for: 0)
            driver.availablePerches = [dockPerch((500 - width / 2)...(500 + width / 2), height: 30)]
            run(driver, seconds: 10) { driver.behaviour != .perched }
            #expect(driver.behaviour == .perched, "never landed on a Dock \(width) wide")
        }
    }

    @Test func aHiddenDocksHeightFollowsItsIcons() throws {
        // Recorded: 64 pt icons, a bar 90 pt high, and this fraction.
        let tile = try #require(DockGeometry.tileSize(fraction: 0.42857143))
        #expect(abs(tile - 64) < 0.01)
        #expect(DockGeometry.barHeight(lastSeen: (90, 64), tile: tile) == 90)
        #expect(DockGeometry.barHeight(lastSeen: (90, 64), tile: 128) == 180)
        #expect(DockGeometry.barHeight(lastSeen: (90, 64), tile: 32) == 45)
        #expect(DockGeometry.barHeight(lastSeen: (72, 48), tile: nil) == 72)
        #expect(DockGeometry.tileSize(fraction: .nan) == nil)
    }

    private var ledges: [Perch] {
        [dockPerch(180...820), Perch(id: 7, frame: CGRect(x: 200, y: 200, width: 600, height: 300))]
    }

    private func perched(on ledge: Perch, hunger: Double = 100, focusing: Bool = false) throws -> BehaviourDriver {
        var state = SavedState.fresh(now: now)
        state.needs.hunger = hunger
        let sim = Simulation(state: state)
        let driver = try grounded(sim)
        driver.availablePerches = [ledge]
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 400, y: ledge.frame.maxY + 10))
        driver.endDrag(screen: screen)
        run(driver, seconds: 5) { driver.behaviour != .perched }
        try #require(driver.behaviour == .perched)
        if focusing {
            sim.markFirstLaunchDone()
            sim.startFocus(at: now)
            try #require(sim.isFocusing)
            driver.beginFocus(in: screen)
        }
        return driver
    }

    @Test func onALedgeSheStrollsAndHopsWithoutLeavingIt() throws {
        for ledge in ledges {
            var strolled = false, hopped = false
            for _ in 0..<60 where !(strolled && hopped) {
                let driver = try perched(on: ledge)
                var last = driver.position.x
                run(driver, seconds: 40) {
                    guard driver.behaviour == .perched else { return false }
                    if !ledge.supportsFoot(driver.bodyCentre.x, allowFullTopEdge: true)
                        || abs(driver.position.y - ledge.frame.maxY) > 2.5 {
                        Issue.record("off the ledge at \(driver.position)")
                        return false
                    }
                    let step = abs(driver.position.x - last)
                    last = driver.position.x
                    // A stroll's pace, which no trip to a corner has.
                    if step > 0.5, step < 2.0, driver.frame.name.hasPrefix("walk") {
                        if driver.isHopping { hopped = true } else { strolled = true }
                    }
                    return true
                }
            }
            #expect(strolled)
            #expect(hopped)
        }
    }

    @Test func hungryCocoLooksForCrumbsOnALedgeToo() throws {
        for ledge in ledges {
            for (hunger, expected) in [(25.0, true), (100.0, false)] {
                var pecked = false
                for _ in 0..<(expected ? 100 : 10) where !pecked {
                    let driver = try perched(on: ledge, hunger: hunger)
                    run(driver, seconds: 40) {
                        pecked = pecked || (driver.behaviour == .perched && driver.frame.name.hasPrefix("peck_"))
                        return !pecked && driver.behaviour == .perched
                    }
                }
                #expect(pecked == expected, "hunger \(hunger)")
            }
        }
    }

    @Test func startledOnALedgeSheSometimesRunsAlongItAndSometimesFlies() throws {
        for ledge in ledges {
            var ran = 0, flew = 0
            for _ in 0..<60 {
                let driver = try perched(on: ledge)
                let startX = driver.bodyCentre.x
                let cursor = CGPoint(x: startX - 150, y: driver.bodyCentre.y)
                for _ in 0..<160 where !driver.isAirborne && driver.bodyCentre.x < startX + 100 {
                    driver.tick(dt: 0.05, now: now, cursor: cursor, screen: screen)
                }
                if driver.isAirborne { flew += 1 } else {
                    ran += 1
                    #expect(driver.bodyCentre.x >= startX + 100, "neither ran nor flew")
                }
            }
            #expect(ran > 5 && flew > 5, "ran \(ran), flew \(flew)")
        }
    }

    @Test func aWindowAcrossHerWayStopsHerStrollWithoutAFall() throws {
        let frame = CGRect(x: 200, y: 200, width: 600, height: 300)
        var met = 0
        for _ in 0..<150 where met < 5 {
            let driver = try perched(on: Perch(id: 7, frame: frame))
            var last = driver.position.x
            var strolling = false
            run(driver, seconds: 30) {
                let step = driver.position.x - last
                last = driver.position.x
                strolling = driver.behaviour == .perched && step > 0.5 && step < 2.0
                return !strolling && driver.behaviour == .perched
            }
            guard strolling, driver.bodyCentre.x < 680 else { continue }
            met += 1
            let clear = 200.0...Double(driver.bodyCentre.x + 40)
            driver.availablePerches = [Perch(id: 7, frame: frame, exposedTopSpans: [clear],
                                             unoccludedTopSpans: [clear])]
            run(driver, seconds: 6) { driver.behaviour == .perched }
            #expect(driver.behaviour != .falling)
        }
        #expect(met == 5)
    }

    @Test func inFocusSheStaysPutOnHerLedge() throws {
        for ledge in ledges {
            let driver = try perched(on: ledge, hunger: 25, focusing: true)
            let spot = driver.position
            run(driver, seconds: 300) { driver.position == spot }
            #expect(driver.position == spot)
        }
    }

    @Test func sheWaitsForAFileHeldOutToHerInsteadOfTakingFright() throws {
        for ledge in [nil] + ledges.map(Optional.some) {
            for _ in 0..<10 {
                let driver: BehaviourDriver
                if let ledge { driver = try perched(on: ledge) } else {
                    driver = try grounded(Simulation(state: .fresh(now: now)))
                    driver.moveTo(CGPoint(x: 400, y: 0))
                }
                // Wherever she was heading, she stops for it.
                run(driver, seconds: 6) { driver.behaviour == .perched || driver.behaviour == .resting }
                guard !driver.isAirborne else { continue }
                var hand = CGPoint(x: driver.bodyCentre.x + 300, y: driver.bodyCentre.y)
                for _ in 0..<200 {
                    hand.x = max(hand.x - 4, driver.bodyCentre.x)
                    driver.attentionPoint = hand
                    driver.tick(dt: 0.05, now: now, cursor: hand, screen: screen)
                }
                #expect(!driver.isAirborne && driver.behaviour != .wary)
                #expect(hypot(driver.bodyCentre.x - hand.x, driver.bodyCentre.y - hand.y) < 40)
            }
        }
    }

    @Test func withAPacketInHerBeakSheDoesNothingThatNeedsIt() throws {
        for ledge in [nil] + ledges.map(Optional.some) {
            for _ in 0..<5 {
                let driver: BehaviourDriver
                if let ledge { driver = try perched(on: ledge, hunger: 25) } else {
                    var state = SavedState.fresh(now: now)
                    state.needs.hunger = 25
                    driver = try makeDriver(Simulation(state: state), withPerchPreen: true)
                }
                #expect(driver.packetRect == nil)
                driver.isCarrying = true
                run(driver, seconds: 400) {
                    let frame = driver.frame.name
                    guard !["peck", "perch_preen", "perch_nibble"].contains(where: frame.hasPrefix) else {
                        Issue.record("\(frame) with a packet")
                        return false
                    }
                    return driver.packetRect != nil
                }
                #expect(driver.packetRect != nil)
            }
        }
    }

    /// Ticket 13: that a sad Coco moves less is what reads from across the room.
    @Test func sadCocoChangesPlaceLessOften() throws {
        func moves(affection: Double) throws -> Int {
            var total = 0
            for _ in 0..<3 {
                var state = SavedState.fresh(now: now)
                state.needs.affection = affection
                let driver = try grounded(Simulation(state: state))
                driver.availablePerches = [dockPerch(180...820)]
                driver.moveTo(CGPoint(x: 300, y: 300))
                var wasAirborne = true
                run(driver, seconds: 1800) {
                    if driver.isAirborne, !wasAirborne { total += 1 }
                    wasAirborne = driver.isAirborne
                    return true
                }
            }
            return total
        }
        let sad = try moves(affection: 5), happy = try moves(affection: 95)
        #expect(Double(sad) < Double(happy) * 0.8, "sad \(sad), happy \(happy)")
    }

    @Test func theDockIsReadOnlyWhileItShows() {
        let screens = [(frame: CGRect(x: 0, y: 0, width: 1512, height: 993),
                        visible: CGRect(x: 0, y: 90, width: 1512, height: 858))]
        func window(_ layer: Int) -> [String: Any] {
            [kCGWindowOwnerName as String: "程序坞", kCGWindowOwnerPID as String: 7, kCGWindowLayer as String: layer,
             kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1512, "Height": 993]]
        }
        func read(_ windows: [[String: Any]], _ rect: CGRect?) -> DockGeometry.Reading {
            DockGeometry.interpret(windows: windows, dockID: 7, reported: rect, primaryHeight: 993,
                                   screens: screens, lastHeight: 90)
        }
        // All of these were recorded from a real Dock.
        let bar = CGRect(x: 120, y: 903, width: 1271, height: 90)
        let shown = DockGeometry.Reading.shown(CGRect(x: 120, y: 0, width: 1271, height: 89))
        #expect(read([window(20)], bar) == shown)
        #expect(read([], bar) == .hidden, "a full-screen Space still reports the bar")
        #expect(read([window(27)], bar) == .unchanged, "Mission Control")
        #expect(read([window(20)], CGRect(x: 120, y: 993, width: 1271, height: 0)) == shown,
                "an auto-hiding Dock reports no height even while it shows")
        // On the side it is not a ledge, and without the private call the whole strip is.
        #expect(read([window(20)], CGRect(x: 0, y: 200, width: 90, height: 600)) == .hidden)
        #expect(read([window(20)], nil) == .shown(CGRect(x: 0, y: 0, width: 1512, height: 90)))
    }

    @Test func theDockIsKnownByItsProcess() {
        let named: [String: Any] = [kCGWindowOwnerName as String: "Dock", kCGWindowOwnerPID as String: 8]
        #expect(!DockGeometry.isDock(named, processID: 7))
        #expect(DockGeometry.isDock(named, processID: 8))
        #expect(DockGeometry.isDock(named, processID: nil))
    }

    /// Once she runs she keeps running, however close the cursor stays behind her.
    @Test func aRunAlongTheLedgeIsNotCutShort() throws {
        let long = Perch(id: 22, frame: CGRect(x: 100, y: 200, width: 800, height: 250))
        var runs = 0
        for _ in 0..<60 {
            let driver = try perched(on: long)
            // The hand that dropped her there is welcome until it has been away.
            run(driver, seconds: 0.2)
            guard driver.behaviour == .perched else { continue }
            func behind() -> CGPoint { CGPoint(x: driver.bodyCentre.x - 60, y: driver.bodyCentre.y) }
            let start = driver.position.x
            driver.tick(dt: 0.05, now: now, cursor: behind(), screen: screen)
            guard driver.behaviour == .perched else { continue }
            runs += 1
            for _ in 0..<20 { driver.tick(dt: 0.05, now: now, cursor: behind(), screen: screen) }
            #expect(driver.behaviour == .perched, "took off in the middle of a run")
            #expect(driver.position.x > start + 60)
        }
        #expect(runs > 5)
    }

    // MARK: - Music and Calls

    @Test func recordingAloneIsNoMusicAndNeitherIsACall() {
        typealias Proc = SystemActivity.AudioProcess
        #expect(SystemActivity.isMusic([Proc(records: false, plays: true)]))
        #expect(!SystemActivity.isMusic([Proc(records: true, plays: false)]))
        #expect(SystemActivity.isMusic([Proc(records: true, plays: false), Proc(records: false, plays: true)]))
        #expect(!SystemActivity.isMusic([Proc(records: true, plays: true), Proc(records: false, plays: true)]))
        #expect(!SystemActivity.isMusic([]))
    }

    @Test func ignoredSystemSoundDaemonsDoNotCountAsMusic() {
        typealias Proc = SystemActivity.AudioProcess
        let simd = Proc(records: false, plays: true, bundleID: "systemsoundserver-simd")
        let spotify = Proc(records: false, plays: true, bundleID: "com.spotify.client")
        let cliPlayer = Proc(records: false, plays: true, bundleID: nil)
        let emptyBundle = Proc(records: false, plays: true, bundleID: "")
        let call = Proc(records: true, plays: true, bundleID: "us.zoom.xos")

        #expect(!SystemActivity.isMusic([simd]))
        #expect(SystemActivity.isMusic([simd, spotify]))
        #expect(SystemActivity.isMusic([simd, cliPlayer]))
        #expect(SystemActivity.isMusic([emptyBundle]))
        #expect(!SystemActivity.isMusic([simd, call]))
        #expect(!SystemActivity.isMusic([simd, spotify, call]))
    }

    private var ledge: Perch { Perch(id: 21, frame: CGRect(x: 160, y: 200, width: 580, height: 250)) }

    private func isDancing(_ driver: BehaviourDriver) -> Bool {
        driver.frame.name.hasPrefix("headbob_")
    }

    @Test func sheDancesInBoutsWhileMusicPlaysAndStopsWithIt() throws {
        for onLedge in [true, false] {
            let driver = onLedge
                ? try perched(on: ledge)
                : try grounded(Simulation(state: .fresh(now: now)))
            var notes = 0
            driver.onDance = { notes += 1 }
            driver.isMusicPlaying = true
            run(driver, seconds: 30) { !isDancing(driver) }
            #expect(isDancing(driver), "never danced, on a ledge: \(onLedge)")
            #expect(notes > 0)

            // The bout ends by itself while the music goes on, and she dances again later.
            run(driver, seconds: 20) { isDancing(driver) }
            #expect(!isDancing(driver), "danced without a pause")
            let before = notes
            run(driver, seconds: 200) { notes == before }
            #expect(notes > before, "danced only once")

            driver.isMusicPlaying = false
            run(driver, seconds: 0.2)
            #expect(!isDancing(driver), "still dancing in silence")
            let after = notes
            var moved = false
            run(driver, seconds: 300) {
                moved = moved || driver.isAirborne || driver.behaviour == .walking
                return true
            }
            #expect(notes == after)
            #expect(moved, "stuck where the music left her")
        }
    }

    @Test func sheDoesNotDanceDuringFocusOrACall() throws {
        for focusing in [true, false] {
            let driver = try perched(on: ledge, focusing: focusing)
            if !focusing { driver.beginCall(in: screen) }
            var notes = 0
            driver.onDance = { notes += 1 }
            driver.isMusicPlaying = true
            run(driver, seconds: 200)
            #expect(notes == 0)
        }
    }

    @Test func aCallKeepsHerOnHerLedgeUntilItEnds() throws {
        let driver = try perched(on: ledge)
        driver.beginCall(in: screen)
        var left = false
        run(driver, seconds: 600) {
            left = left || driver.behaviour != .perched
            return !left
        }
        #expect(!left, "she left during the call")
        driver.endCall()
        run(driver, seconds: 600) {
            left = left || driver.behaviour != .perched
            return !left
        }
        #expect(left, "she never went back to her own life")
    }

    @Test func aCallBringsHerDownFromTheAir() throws {
        let driver = try makeDriver(Simulation(state: .fresh(now: now)), withPerchLand: true)
        driver.availablePerches = [ledge]
        driver.beginCall(in: screen)
        run(driver, seconds: 20)
        #expect(driver.behaviour == .perched)
    }

    @Test func focusEndingDuringACallIsNotCelebrated() throws {
        let sim = Simulation(state: {
            var state = SavedState.fresh(now: now)
            state.firstLaunchDone = true
            return state
        }())
        let driver = try makeDriver(sim, withPerchLand: true, withBudgieAnims: true)
        driver.availablePerches = [ledge]
        sim.startFocus(at: now)
        driver.beginFocus(in: screen)
        run(driver, seconds: 20)
        try #require(driver.behaviour == .perched)
        driver.beginCall(in: screen)
        sim.cancelFocus()
        var celebrations = 0
        driver.onFocusCelebration = { celebrations += 1 }
        driver.completeFocus(in: screen)
        run(driver, seconds: 60) { driver.behaviour == .perched }
        #expect(driver.behaviour == .perched)
        #expect(celebrations == 0)
    }

    // MARK: - Expressive Refusals (Too Tired & Full)

    @Test func refuseTooTiredPlaysYawnAndSlumpThenReturnsToResting() throws {
        var state = SavedState.fresh(now: now)
        state.needs.energy = 10
        let sim = Simulation(state: state)
        let driver = try makeDriver(sim, withRefusalAnims: true)
        driver.moveTo(CGPoint(x: 400, y: driver.floorY(in: screen)))
        let initialFacing = driver.facingRight

        driver.refuse(.tooTired)
        #expect(driver.behaviour == .reacting)
        #expect(driver.facingRight == initialFacing,
                "tooTired refusal should not flip facing like the legacy turn-away")

        var seen: Set<String> = [driver.frame.name]
        var finished = false
        var t = now
        for _ in 0..<120 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .reacting {
                seen.insert(driver.frame.name)
            } else {
                finished = true
                break
            }
        }
        #expect(finished, "tired refusal clip should finish cleanly within ~2 s")
        for i in 0..<6 {
            #expect(seen.contains("tired_\(i)"), "expected tired_\(i) to play, saw \(seen)")
        }
        #expect(driver.behaviour == .resting)
        #expect(driver.facingRight == initialFacing)
    }

    @Test func refuseNotHungryPlaysHeadTurnAndHiccupThenReturnsToResting() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withRefusalAnims: true)
        driver.moveTo(CGPoint(x: 400, y: driver.floorY(in: screen)))
        let initialFacing = driver.facingRight

        driver.refuse(.notHungry)
        #expect(driver.behaviour == .reacting)
        #expect(driver.facingRight == initialFacing,
                "notHungry refusal turns her head inside the art instead of flipping the whole sprite")

        var seen: Set<String> = [driver.frame.name]
        var finished = false
        var t = now
        for _ in 0..<120 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .reacting {
                seen.insert(driver.frame.name)
            } else {
                finished = true
                break
            }
        }
        #expect(finished, "full refusal clip should finish cleanly within ~2 s")
        for i in 0..<6 {
            #expect(seen.contains("full_\(i)"), "expected full_\(i) to play, saw \(seen)")
        }
        #expect(driver.behaviour == .resting)
        #expect(driver.facingRight == initialFacing)
    }

    @Test func expressiveRefusalsWorkOnWindowPerchAndReturnToPerch() throws {
        for (reason, prefix) in [(ActionOutcome.Refusal.tooTired, "tired_"),
                                 (ActionOutcome.Refusal.notHungry, "full_")] {
            let sim = Simulation(state: .fresh(now: now))
            let driver = try makeDriver(sim, withPerchLand: true, withRefusalAnims: true)
            driver.availablePerches = [ledge]
            driver.beginDrag()
            driver.dragged(to: CGPoint(x: 400, y: ledge.frame.maxY + 10))
            driver.endDrag(screen: screen)
            run(driver, seconds: 5) { driver.behaviour != .perched }
            try #require(driver.behaviour == .perched)
            let perchY = driver.position.y

            driver.refuse(reason)
            #expect(driver.behaviour == .reacting)
            #expect(driver.needsLivePerchTracking,
                    "perched refusal must keep live window tracking active")
            #expect(driver.frame.name.hasPrefix(prefix))

            var finished = false
            var t = now
            for _ in 0..<120 {
                t = t.addingTimeInterval(0.05)
                driver.tick(dt: 0.05, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
                if driver.behaviour != .reacting {
                    finished = true
                    break
                }
            }
            #expect(finished)
            #expect(driver.behaviour == .perched, "should resume perching on the window after \(reason)")
            #expect(abs(driver.position.y - perchY) <= 1.5)
        }
    }

    @Test func refuseFallsBackToTurnAwayWithoutReasonOrSprites() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim, withRefusalAnims: false)
        driver.moveTo(CGPoint(x: 400, y: driver.floorY(in: screen)))
        let initialFacing = driver.facingRight

        driver.refuse(.tooTired)
        #expect(driver.behaviour == .reacting)
        #expect(driver.facingRight != initialFacing,
                "without tired sprites, refuse(.tooTired) should fall back to turning away")

        var t = now
        for _ in 0..<40 {
            t = t.addingTimeInterval(0.05)
            driver.tick(dt: 0.05, now: t, cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour != .reacting { break }
        }
        #expect(driver.behaviour == .resting)
        #expect(driver.facingRight == initialFacing)
    }
}

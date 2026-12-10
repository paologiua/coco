import AppKit
import Testing
@testable import Coco

@MainActor
struct BehaviourTests {
    let now = Date()
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    /// Named rather than interchangeable, so a test can tell which clip is playing.
    ///
    /// `inset` shifts where the sprite is drawn inside the canvas. The flight frames
    /// use it so that they do NOT all share a drawn centre: with one shape for every
    /// frame, anything reading the current frame's geometry looks stable in a test and
    /// swings with the wingbeat in the app.
    func fixture(_ name: String, inset: CGFloat = 0, lift: CGFloat = 0) throws -> Sprite {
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
        return try #require(Sprite(name: name, source: image))
    }

    func makeDriver(_ sim: Simulation, withPerchPreen: Bool = false,
                    withPerchLand: Bool = false,
                    withBudgieAnims: Bool = false) throws -> BehaviourDriver {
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
                                           stretch: withBudgieAnims ? try many("stretch", 4) : [],
                                           fluff: withBudgieAnims ? try many("fluff", 4) : [],
                                           headbob: withBudgieAnims ? try many("headbob", 4) : [],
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
        for i in 0..<600 {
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

    @Test func walkUsesThreeFramesAndAlwaysRestarts() throws {
        let sim = Simulation(state: .fresh(now: now))
        let driver = try makeDriver(sim)
        driver.moveTo(CGPoint(x: 400, y: screen.minY))
        var seen: Set<String> = []
        for i in 0..<600 {
            driver.tick(dt: 0.05, now: now.addingTimeInterval(Double(i) * 0.05),
                        cursor: CGPoint(x: -5000, y: -5000), screen: screen)
            if driver.behaviour == .walking { seen.insert(driver.frame.name) }
        }
        #expect(seen.contains("walk_0"))
        #expect(!seen.contains("walk_3"), "the closing frame is deliberately unused")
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
        // taller stage, and `drawnBounds` is measured from its floor up, so the band
        // under her feet adds straight onto the window origin.
        let origin = driver.displayPosition
        let box = driver.sprites.idle.drawnBounds
        let landed = CGRect(x: origin.x + box.minX,
                            y: origin.y + box.minY,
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

        for i in 0..<1800 {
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
        for i in 0..<1800 {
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
        for i in 0..<1800 {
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
        #expect(driver.behaviour == .perchTakeoff)
    }

    @Test func releasedFarFromWindowOrOverDockStillFliesAway() throws {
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

        // Right over a non-application Dock surface: flies off rather than snapping to it.
        driver.beginDrag()
        driver.dragged(to: CGPoint(x: 400, y: 95))
        driver.endDrag(screen: screen)
        #expect(driver.behaviour == .flying)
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
        for i in 0..<2400 {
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
}

import Foundation
import Testing
@testable import Coco

struct SeedCatchGameTests {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let reach: ClosedRange<Double> = 60...940

    @Test func tossFollowsParabolicArcAndLandsOnFloor() {
        var game = SeedCatchGame()
        let launch = CGPoint(x: 500, y: 300)
        let origin = game.toss(from: launch, bird: CGPoint(x: 100, y: 40), in: screen)
        #expect(origin == launch)

        var peakY = Double(launch.y)
        var landedPoint: CGPoint?
        // Keep the bird far away so the seed completes its full parabola to the floor.
        for _ in 0..<240 {
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: CGPoint(x: -500, y: 40),
                                   birdFootY: 0,
                                   reach: reach,
                                   flightAimOffset: 5,
                                   in: screen)
            if let pos = game.visibleSeedPosition {
                peakY = max(peakY, Double(pos.y))
                #expect(Double(pos.x) >= SeedCatchGame.seedRadius)
                #expect(Double(pos.x) <= Double(screen.maxX) - SeedCatchGame.seedRadius)
                #expect(Double(pos.y) <= Double(screen.maxY) - SeedCatchGame.seedRadius)
            }
            for event in events {
                if case .landedOnFloor(let pt) = event {
                    landedPoint = pt
                }
            }
            if landedPoint != nil { break }
        }

        #expect(peakY > Double(launch.y) + 40, "expected the tossed seed to rise in an arc")
        #expect(landedPoint != nil, "expected the seed to land on the floor")
        if let landedPoint {
            #expect(abs(Double(landedPoint.y) - SeedCatchGame.seedRadius) < 0.01)
        }
    }

    @Test func seedClampsCeilingAndBouncesOffSideEdge() {
        var game = SeedCatchGame()
        // Launch right near the top-right corner with bird far to the right/outside so it
        // pushes into the ceiling and stays inside horizontal bounds.
        _ = game.toss(from: CGPoint(x: 995, y: 795), bird: CGPoint(x: 990, y: 40), in: screen)
        for _ in 0..<60 {
            _ = game.step(dt: 1.0 / 30.0,
                          bird: CGPoint(x: -500, y: 40),
                          birdFootY: 0,
                          reach: reach,
                          flightAimOffset: 0,
                          in: screen)
            if let pos = game.visibleSeedPosition {
                #expect(Double(pos.x) >= SeedCatchGame.seedRadius - 0.01)
                #expect(Double(pos.x) <= Double(screen.maxX) - SeedCatchGame.seedRadius + 0.01)
                #expect(Double(pos.y) <= Double(screen.maxY) - SeedCatchGame.seedRadius + 0.01)
            }
        }
    }

    @Test func noInstantCatchBeforeGracePeriodEvenWhenClickedOnBird() {
        var game = SeedCatchGame()
        let bird = CGPoint(x: 400, y: 350)
        _ = game.toss(from: bird, bird: bird, in: screen)

        // First two ticks (0.066s < minCatchElapsed 0.12s) must NOT instantly eat the seed.
        for _ in 0..<2 {
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: bird,
                                   birdFootY: 310,
                                   reach: reach,
                                   flightAimOffset: 0,
                                   in: screen)
            #expect(!events.contains(.caughtInAir))
        }
        if case .inFlight = game.phase {
            // Still visibly airborne.
        } else {
            Issue.record("expected seed to remain inFlight during grace period, got \(game.phase)")
        }
    }

    @Test func midAirInterceptionEmitsCaughtInAirAndAdvancesToNextSeed() {
        var game = SeedCatchGame()
        _ = game.toss(from: CGPoint(x: 500, y: 350), bird: CGPoint(x: 350, y: 200), in: screen)

        // Let the grace period elapse while the seed rises.
        for _ in 0..<6 {
            _ = game.step(dt: 1.0 / 30.0,
                          bird: CGPoint(x: 100, y: 100),
                          birdFootY: 60,
                          reach: reach,
                          flightAimOffset: 0,
                          in: screen)
        }
        guard let seedPos = game.visibleSeedPosition else {
            Issue.record("seed disappeared unexpectedly")
            return
        }

        // Move Coco directly onto the airborne seed.
        let catchEvents = game.step(dt: 1.0 / 30.0,
                                    bird: seedPos,
                                    birdFootY: Double(seedPos.y) - 40,
                                    reach: reach,
                                    flightAimOffset: 0,
                                    in: screen)
        #expect(catchEvents == [.caughtInAir])
        #expect(game.visibleSeedPosition == nil)

        // Advance through the brief catch beat to re-arm aiming.
        var ready = false
        for _ in 0..<35 {
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: seedPos,
                                   birdFootY: 0,
                                   reach: reach,
                                   flightAimOffset: 0,
                                   in: screen)
            if events.contains(.readyForNextAim) { ready = true; break }
        }
        #expect(ready)
        #expect(game.phase == .aiming)
        #expect(game.airCatches == 1)
        #expect(game.seedsResolved == 1)
    }

    @Test func fallenSeedGuidesBirdBesideItAndCompletesPeckCycle() {
        var game = SeedCatchGame()
        _ = game.toss(from: CGPoint(x: 500, y: 80), bird: CGPoint(x: 100, y: 40), in: screen)

        var landedPoint: CGPoint?
        for _ in 0..<180 {
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: CGPoint(x: 100, y: 40),
                                   birdFootY: 0,
                                   reach: reach,
                                   flightAimOffset: 5,
                                   in: screen)
            for e in events {
                if case .landedOnFloor(let pt) = e { landedPoint = pt }
            }
            if landedPoint != nil { break }
        }
        guard let landedPoint else {
            Issue.record("expected seed to land")
            return
        }

        let target = game.aimTarget(bird: CGPoint(x: 100, y: 40),
                                    reach: reach,
                                    flightAimOffset: 5,
                                    in: screen)
        #expect(target != nil)
        let standX = SeedCatchGame.standX(beside: Double(landedPoint.x),
                                          birdX: 100,
                                          reach: reach)
        #expect(abs(Double(target!.x) - standX) < 0.01)

        // Bird lands beside the fallen seed -> starts pecking.
        let startEvents = game.step(dt: 1.0 / 30.0,
                                    bird: CGPoint(x: standX, y: 40),
                                    birdFootY: 0,
                                    reach: reach,
                                    flightAimOffset: 5,
                                    in: screen)
        #expect(startEvents == [.startedPecking(seedX: Double(landedPoint.x))])
        #expect(game.visibleSeedPosition != nil, "seed should stay visible until beak hits ground")

        var consumed = false
        var ready = false
        for _ in 0..<60 {
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: CGPoint(x: standX, y: 40),
                                   birdFootY: 0,
                                   reach: reach,
                                   flightAimOffset: 5,
                                   in: screen)
            if events.contains(.consumedOnGround) {
                consumed = true
                #expect(game.visibleSeedPosition == nil)
            }
            if events.contains(.readyForNextAim) {
                ready = true
                break
            }
        }
        #expect(consumed)
        #expect(ready)
        #expect(game.groundPecks == 1)
        #expect(game.seedsResolved == 1)
        #expect(game.phase == .aiming)
    }

    @Test func standXFlipsToOppositeSideNearScreenEdge() {
        // Seed landed right near the left edge: standing left would fall outside reach.
        let leftSeedX = 70.0
        let standNearLeft = SeedCatchGame.standX(beside: leftSeedX, birdX: 60, reach: reach)
        #expect(standNearLeft > leftSeedX, "should stand to the right of a seed near the left edge")
        #expect(reach.contains(standNearLeft))

        let rightSeedX = 930.0
        let standNearRight = SeedCatchGame.standX(beside: rightSeedX, birdX: 940, reach: reach)
        #expect(standNearRight < rightSeedX, "should stand to the left of a seed near the right edge")
        #expect(reach.contains(standNearRight))
    }

    @Test func sessionFinishesAfterThreeResolvedSeeds() {
        var game = SeedCatchGame()
        var finished = false
        for round in 0..<SeedCatchGame.maxSeeds {
            #expect(game.phase == .aiming)
            _ = game.toss(from: CGPoint(x: 500, y: 350), bird: CGPoint(x: 400, y: 200), in: screen)
            for _ in 0..<6 {
                _ = game.step(dt: 1.0 / 30.0, bird: CGPoint(x: 100, y: 100),
                              birdFootY: 60, reach: reach, flightAimOffset: 0, in: screen)
            }
            let pos = game.visibleSeedPosition!
            _ = game.step(dt: 1.0 / 30.0, bird: pos, birdFootY: Double(pos.y) - 40,
                          reach: reach, flightAimOffset: 0, in: screen)
            for _ in 0..<35 {
                let events = game.step(dt: 1.0 / 30.0, bird: pos, birdFootY: 0,
                                       reach: reach, flightAimOffset: 0, in: screen)
                if events.contains(.sessionFinished) {
                    finished = true
                    break
                }
                if events.contains(.readyForNextAim) { break }
            }
            if round < SeedCatchGame.maxSeeds - 1 {
                #expect(!finished)
            }
        }
        #expect(finished)
        #expect(game.phase == .finished)
        #expect(game.seedsResolved == SeedCatchGame.maxSeeds)
        #expect(game.airCatches == SeedCatchGame.maxSeeds)
        #expect(game.toss(from: CGPoint(x: 500, y: 350), bird: CGPoint(x: 400, y: 200), in: screen) == nil)
    }

    @Test func postBounceReboundCannotCountAsMidAirCatch() {
        var game = SeedCatchGame()
        // High toss ensures a strong touchdown velocity (> 90 pt/s) and a visible rebound.
        _ = game.toss(from: CGPoint(x: 500, y: 500), bird: CGPoint(x: 100, y: 40), in: screen)

        var sawBounce = false
        var caughtAfterBounce = false
        var landed = false

        for _ in 0..<240 {
            let birdPos: CGPoint
            if case .inFlight(let seed) = game.phase, seed.hasBounced {
                sawBounce = true
                // Put Coco directly onto the rebounding berry after it already hit the Dock.
                birdPos = seed.position
            } else {
                birdPos = CGPoint(x: -500, y: 40)
            }
            let events = game.step(dt: 1.0 / 30.0,
                                   bird: birdPos,
                                   birdFootY: 0,
                                   reach: reach,
                                   flightAimOffset: 0,
                                   in: screen)
            if events.contains(.caughtInAir) { caughtAfterBounce = true }
            if events.contains(where: { if case .landedOnFloor = $0 { return true }; return false }) {
                landed = true
                break
            }
        }

        #expect(sawBounce, "expected a high drop to perform one damped floor bounce")
        #expect(!caughtAfterBounce, "a berry that already hit the Dock must not score a mid-air catch on rebound")
        #expect(landed, "expected the rebounded berry to settle onto the floor")
    }
}

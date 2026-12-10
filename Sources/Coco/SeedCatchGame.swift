import Foundation

/// Pure physics and state machine for the Seed Catch mini-game.
///
/// Knows nothing about windows, AppKit, or sprites — driven each tick by `AppDelegate`
/// and tested directly in `SeedCatchGameTests`.
struct SeedCatchGame {
    static let maxSeeds = 3
    /// Half the drawn size of `seed.png` (12px at `propScale = 3`).
    static let seedRadius = 18.0
    /// Upward pop on click so every toss traces a readable parabolic arc.
    static let launchVelocityY = 210.0
    /// Gentle cartoon gravity so high/mid tosses are catchable while low far tosses land.
    static let gravity = 300.0
    /// Single damped bounce on first touchdown before coming to rest on the floor.
    static let bounceRestitution = 0.22
    /// Agile intercept speed matching `BehaviourDriver.fastFlySpeed`.
    static let chaseSpeed = 285.0
    /// Mid-air catch radius between Coco's flying body centre and the seed's motion segment.
    static let catchRadius = 42.0
    /// Brief grace after launch so clicking directly on Coco still shows a visible toss.
    static let minCatchElapsed = 0.12
    /// Seed must be genuinely airborne (not skimming the floor) to count as an air catch.
    static let minCatchHeightAboveFloor = 22.0
    /// Horizontal offset from the fallen seed to Coco's `bodyCentre` so her pecking beak
    /// reaches directly onto the seed (measured from `idle` and `peck_4` sprites).
    static let peckStandOffset = 52.0
    static let peckArrivalTolerance = 12.0
    /// Elapsed time into the 7 fps `peck` clip when Coco's beak meets the ground.
    static let peckConsumeDelay = 0.45
    /// Full duration of the 8-frame `peck` clip (~1.14s) before returning to aiming.
    static let peckDuration = 1.15
    /// Short joyful beat after a mid-air catch (matches `BehaviourDriver.celebrateAirCatch`).
    static let catchBeatDuration = 0.70

    struct Seed: Equatable {
        var position: CGPoint
        var velocity: CGVector
        var elapsed: Double = 0
        var hasBounced: Bool = false
    }

    enum Phase: Equatable {
        case aiming
        case inFlight(Seed)
        case landed(CGPoint)
        case pecking(at: CGPoint, elapsed: Double, consumed: Bool)
        case catchBeat(elapsed: Double)
        case finished
    }

    enum Event: Equatable {
        case caughtInAir
        case landedOnFloor(CGPoint)
        case startedPecking(seedX: Double)
        case consumedOnGround
        case readyForNextAim
        case sessionFinished
    }

    private(set) var phase: Phase = .aiming
    private(set) var seedsResolved = 0
    private(set) var airCatches = 0
    private(set) var groundPecks = 0

    /// Current screen-space centre of the thrown seed while visible (nil while aiming,
    /// consumed, or finished).
    var visibleSeedPosition: CGPoint? {
        switch phase {
        case .inFlight(let seed):
            return seed.position
        case .landed(let point):
            return point
        case .pecking(let point, _, let consumed):
            return consumed ? nil : point
        case .aiming, .catchBeat, .finished:
            return nil
        }
    }

    /// Launch a seed along a gentle parabolic arc from `launch` (in screen coordinates).
    /// Returns the clamped starting position, or `nil` if not currently waiting to aim.
    @discardableResult
    mutating func toss(from launch: CGPoint, bird: CGPoint, in screen: CGRect) -> CGPoint? {
        guard phase == .aiming else { return nil }
        let minX = Double(screen.minX) + Self.seedRadius
        let maxX = max(minX, Double(screen.maxX) - Self.seedRadius)
        let minY = Double(screen.minY) + Self.seedRadius + 10
        let maxY = max(minY, Double(screen.maxY) - Self.seedRadius)

        let startX = min(max(Double(launch.x), minX), maxX)
        let startY = min(max(Double(launch.y), minY), maxY)
        let dxToBird = Double(bird.x) - startX
        let vx: Double
        if abs(dxToBird) > 60 {
            let direction = dxToBird > 0 ? 1.0 : -1.0
            vx = direction * min(130.0, max(50.0, abs(dxToBird) * 0.30))
        } else {
            vx = (startX < Double(screen.midX) ? 1.0 : -1.0) * 55.0
        }

        let origin = CGPoint(x: startX, y: startY)
        phase = .inFlight(Seed(position: origin,
                               velocity: CGVector(dx: vx, dy: Self.launchVelocityY)))
        return origin
    }

    /// Advance the active seed or reaction phase by `dt` seconds and return discrete events.
    mutating func step(dt: Double, bird: CGPoint, birdFootY: Double,
                       floorFootY: Double? = nil,
                       reach: ClosedRange<Double>, flightAimOffset: Double,
                       in screen: CGRect) -> [Event] {
        guard dt > 0 else { return [] }
        let floorY = Double(screen.minY) + Self.seedRadius
        let ceilingY = max(floorY, Double(screen.maxY) - Self.seedRadius)
        let minX = Double(screen.minX) + Self.seedRadius
        let maxX = max(minX, Double(screen.maxX) - Self.seedRadius)

        switch phase {
        case .aiming, .finished:
            return []

        case .inFlight(var seed):
            let previous = seed.position
            seed.elapsed += dt
            seed.velocity.dy -= Self.gravity * dt
            seed.position.x += seed.velocity.dx * dt
            seed.position.y += seed.velocity.dy * dt

            if seed.position.x < minX {
                seed.position.x = minX
                seed.velocity.dx = abs(seed.velocity.dx) * 0.6
            } else if seed.position.x > maxX {
                seed.position.x = maxX
                seed.velocity.dx = -abs(seed.velocity.dx) * 0.6
            }

            if seed.position.y > ceilingY {
                seed.position.y = ceilingY
                if seed.velocity.dy > 0 { seed.velocity.dy = 0 }
            }

            let birdAirCentre = CGPoint(x: bird.x, y: bird.y + flightAimOffset)
            let heightAboveFloor = max(Double(previous.y), Double(seed.position.y)) - floorY
            // Only catches BEFORE touching the Dock count as mid-air catches; once a berry
            // has hit the floor and rebounded, Coco lands beside it and pecks it instead.
            if !seed.hasBounced,
               seed.elapsed >= Self.minCatchElapsed,
               heightAboveFloor >= Self.minCatchHeightAboveFloor,
               Self.distanceFromPoint(birdAirCentre, toSegment: previous, seed.position) <= Self.catchRadius {
                phase = .catchBeat(elapsed: 0)
                return [.caughtInAir]
            }

            if seed.position.y <= floorY {
                seed.position.y = floorY
                if !seed.hasBounced, abs(seed.velocity.dy) > 90 {
                    seed.hasBounced = true
                    seed.velocity.dy = abs(seed.velocity.dy) * Self.bounceRestitution
                    seed.velocity.dx *= 0.45
                    phase = .inFlight(seed)
                    return []
                }
                let landedPoint = CGPoint(x: seed.position.x, y: floorY)
                phase = .landed(landedPoint)
                return [.landedOnFloor(landedPoint)]
            }

            phase = .inFlight(seed)
            return []

        case .landed(let point):
            let desiredX = Self.standX(beside: Double(point.x),
                                       birdX: Double(bird.x),
                                       reach: reach)
            let groundedY = floorFootY ?? Double(screen.minY)
            if abs(Double(bird.x) - desiredX) <= Self.peckArrivalTolerance,
               birdFootY <= groundedY + 10.0 {
                phase = .pecking(at: point, elapsed: 0, consumed: false)
                return [.startedPecking(seedX: Double(point.x))]
            }
            return []

        case .pecking(let point, var elapsed, var consumed):
            var events: [Event] = []
            elapsed += dt
            if !consumed, elapsed >= Self.peckConsumeDelay {
                consumed = true
                events.append(.consumedOnGround)
            }
            if elapsed >= Self.peckDuration {
                events.append(finishCurrentSeed(caughtInAir: false))
            } else {
                phase = .pecking(at: point, elapsed: elapsed, consumed: consumed)
            }
            return events

        case .catchBeat(var elapsed):
            elapsed += dt
            if elapsed >= Self.catchBeatDuration {
                return [finishCurrentSeed(caughtInAir: true)]
            }
            phase = .catchBeat(elapsed: elapsed)
            return []
        }
    }

    private mutating func finishCurrentSeed(caughtInAir: Bool) -> Event {
        if caughtInAir {
            airCatches += 1
        } else {
            groundPecks += 1
        }
        seedsResolved += 1
        if seedsResolved >= Self.maxSeeds {
            phase = .finished
            return .sessionFinished
        }
        phase = .aiming
        return .readyForNextAim
    }

    /// Where Coco's `bodyCentre` should fly during the current phase (`nil` when standing
    /// still, pecking, or waiting for the next toss).
    func aimTarget(bird: CGPoint, reach: ClosedRange<Double>,
                   flightAimOffset: Double, in screen: CGRect) -> CGPoint? {
        switch phase {
        case .inFlight(let seed):
            let floorY = Double(screen.minY) + Self.seedRadius
            let dist = hypot(Double(seed.position.x - bird.x),
                             Double(seed.position.y) - (Double(bird.y) + flightAimOffset))
            let lead = min(0.32, (dist / Self.chaseSpeed) * 0.6)
            let predictedX = min(max(Double(seed.position.x) + seed.velocity.dx * lead,
                                     reach.lowerBound), reach.upperBound)
            let predictedY = max(floorY,
                                 Double(seed.position.y)
                                     + seed.velocity.dy * lead
                                     - 0.5 * Self.gravity * lead * lead)
            return CGPoint(x: predictedX, y: predictedY - flightAimOffset)

        case .landed(let point):
            let desiredX = Self.standX(beside: Double(point.x),
                                       birdX: Double(bird.x),
                                       reach: reach)
            return CGPoint(x: desiredX, y: Double(screen.minY))

        case .aiming, .pecking, .catchBeat, .finished:
            return nil
        }
    }

    /// Horizontal `bodyCentre.x` beside a fallen seed so Coco's pecking beak lands on it,
    /// flipping to the opposite side if the near side would clip a screen edge.
    static func standX(beside seedX: Double, birdX: Double,
                       reach: ClosedRange<Double>) -> Double {
        var side = birdX <= seedX ? -1.0 : 1.0
        if seedX + side * peckStandOffset < reach.lowerBound
            || seedX + side * peckStandOffset > reach.upperBound {
            side *= -1
        }
        return min(max(seedX + side * peckStandOffset, reach.lowerBound), reach.upperBound)
    }

    /// Shortest Euclidean distance from point `p` to line segment `a`–`b`.
    static func distanceFromPoint(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let abx = Double(b.x - a.x)
        let aby = Double(b.y - a.y)
        let lenSq = abx * abx + aby * aby
        guard lenSq > 1e-9 else {
            return hypot(Double(p.x - a.x), Double(p.y - a.y))
        }
        let apx = Double(p.x - a.x)
        let apy = Double(p.y - a.y)
        let t = min(1.0, max(0.0, (apx * abx + apy * aby) / lenSq))
        let closestX = Double(a.x) + t * abx
        let closestY = Double(a.y) + t * aby
        return hypot(Double(p.x) - closestX, Double(p.y) - closestY)
    }
}

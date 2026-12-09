import Foundation
import CoreGraphics

/// Discrete pixel-art head/gaze orientations — never arbitrary image rotation.
enum GazeDirection: Equatable, Sendable {
    case left
    case upLeft
    case downLeft
    case front
    case frontTiltLeft
    case frontTiltRight
    case right
    case upRight
    case downRight

    /// Coarse horizontal lane used to step smoothly across the centre instead of snapping
    /// directly from left to right in a single frame.
    enum HorizontalSide: Int, Sendable {
        case left = -1
        case center = 0
        case right = 1
    }

    var side: HorizontalSide {
        switch self {
        case .left, .upLeft, .downLeft: return .left
        case .front, .frontTiltLeft, .frontTiltRight: return .center
        case .right, .upRight, .downRight: return .right
        }
    }
}

/// Pure behavioural state machine for Coco's occasional curiosity toward the mouse cursor.
///
/// Designed to feel like a living budgie rather than a cursor tracker:
/// - Spontaneous and sparse (long randomised cooldowns + probabilistic trigger).
/// - Brief natural pause after noticing motion before turning her head.
/// - Smooth stepped gaze transitions (left <-> front <-> right) with hysteresis.
/// - Brief lingering gaze after the cursor stops, followed by losing interest.
struct MouseCuriosity: Sendable {
    /// Minimum cumulative cursor displacement in the recent window before Coco notices.
    static let triggerDisplacement = 28.0
    /// Curiosity lives comfortably outside `BehaviourDriver.personalSpace` (110 pt) so
    /// watching the cursor never collides with startling from an approaching hand.
    static let minInterestDistance = 130.0
    static let maxInterestDistance = 760.0
    /// Once already attending, allow the cursor to travel a bit further before she drops it.
    static let disengageDistance = 960.0

    private enum Phase {
        case idle(cooldownUntil: Date)
        case noticing(until: Date)
        case attending(current: GazeDirection,
                       target: GazeDirection,
                       nextStepAt: Date,
                       holdUntil: Date?,
                       maxEndAt: Date)
        case disengaging(from: GazeDirection, until: Date)
    }

    private var phase: Phase

    init(now: Date = Date()) {
        // Give her a short settle-in period on launch before she first glances at the mouse.
        self.phase = .idle(cooldownUntil: now.addingTimeInterval(Double.random(in: 8...18)))
    }

    /// Current gaze override when actively attending or smoothly disengaging; `nil` when idle.
    var activeGaze: GazeDirection? {
        switch phase {
        case .attending(let current, _, _, _, _): return current
        case .disengaging(let from, _): return from
        case .idle, .noticing: return nil
        }
    }

    /// True while Coco is actively paying attention to the cursor (used to defer random
    /// autonomous idle micro-movements until she loses interest).
    var isEngaged: Bool {
        if case .attending = phase { return true }
        if case .disengaging = phase { return true }
        return false
    }

    /// Abort immediately whenever Coco starts moving, sleeping, reacting, or being dragged.
    mutating func reset(now: Date, shortCooldown: Bool = false) {
        let wait = shortCooldown ? Double.random(in: 6...14) : Double.random(in: 14...32)
        phase = .idle(cooldownUntil: now.addingTimeInterval(wait))
    }

    /// Advance curiosity by one tick while Coco is stationary (`resting` or `perched`).
    /// Returns the active `GazeDirection` if she is currently looking at the mouse.
    @discardableResult
    mutating func tick(now: Date,
                       birdCentre: CGPoint,
                       facingRight: Bool,
                       stimulus: MouseStimulus,
                       screen: CGRect,
                       mood: Mood) -> GazeDirection? {
        let cursor = stimulus.location
        let distance = hypot(cursor.x - birdCentre.x, cursor.y - birdCentre.y)
        let onSameScreen = screen.insetBy(dx: -40, dy: -40).contains(cursor)

        // Too close belongs to personal-space startle, not quiet curiosity.
        if distance < Self.minInterestDistance {
            if case .idle = phase { return nil }
            reset(now: now, shortCooldown: true)
            return nil
        }

        switch phase {
        case .idle(let cooldownUntil):
            guard now >= cooldownUntil,
                  onSameScreen,
                  distance <= Self.maxInterestDistance,
                  stimulus.isMoving,
                  stimulus.recentDisplacement >= Self.triggerDisplacement
            else { return nil }

            let chance: Double = switch mood {
            case .happy, .content: 0.42
            case .meh: 0.24
            case .sad: 0.10
            }
            if Double.random(in: 0...1) < chance {
                // Natural reaction pause before turning her head.
                let pause = Double.random(in: 0.22...0.58)
                phase = .noticing(until: now.addingTimeInterval(pause))
            } else {
                // Skip this movement burst and wait a random interval before noticing again.
                phase = .idle(cooldownUntil: now.addingTimeInterval(Double.random(in: 5...12)))
            }
            return nil

        case .noticing(let until):
            guard onSameScreen, distance <= Self.maxInterestDistance else {
                phase = .idle(cooldownUntil: now.addingTimeInterval(Double.random(in: 8...18)))
                return nil
            }
            guard now >= until else { return nil }

            let startingGaze: GazeDirection = facingRight ? .right : .left
            let desired = desiredGaze(from: birdCentre, to: cursor, previous: startingGaze)
            let firstStep = nextStep(from: startingGaze, toward: desired)
            let episodeDuration = Double.random(in: 5.5...11.0)
            let hold: Date? = stimulus.isMoving
                ? nil
                : now.addingTimeInterval(Double.random(in: 1.5...3.2))
            phase = .attending(current: firstStep,
                               target: desired,
                               nextStepAt: now.addingTimeInterval(Double.random(in: 0.18...0.28)),
                               holdUntil: hold,
                               maxEndAt: now.addingTimeInterval(episodeDuration))
            return firstStep

        case .attending(var current, _, var nextStepAt, var holdUntil, let maxEndAt):
            if !onSameScreen || distance > Self.disengageDistance || now >= maxEndAt {
                return beginDisengage(from: current, facingRight: facingRight, now: now)
            }

            let desired = desiredGaze(from: birdCentre, to: cursor, previous: current)

            if stimulus.isMoving {
                holdUntil = nil
            } else if holdUntil == nil {
                // Cursor just stopped: linger her gaze briefly before losing interest.
                holdUntil = now.addingTimeInterval(Double.random(in: 1.6...3.4))
            }

            if let hold = holdUntil, now >= hold {
                return beginDisengage(from: current, facingRight: facingRight, now: now)
            }

            if current != desired, now >= nextStepAt {
                current = nextStep(from: current, toward: desired)
                nextStepAt = now.addingTimeInterval(Double.random(in: 0.18...0.30))
            }

            phase = .attending(current: current,
                               target: desired,
                               nextStepAt: nextStepAt,
                               holdUntil: holdUntil,
                               maxEndAt: maxEndAt)
            return current

        case .disengaging(let from, let until):
            if now >= until {
                phase = .idle(cooldownUntil: now.addingTimeInterval(Double.random(in: 20...55)))
                return nil
            }
            return from
        }
    }

    private mutating func beginDisengage(from current: GazeDirection,
                                         facingRight: Bool,
                                         now: Date) -> GazeDirection? {
        // If she was tilted or peering up/down, ease through a neutral pose briefly.
        let easing: GazeDirection = switch current {
        case .frontTiltLeft, .frontTiltRight: .front
        case .upRight, .downRight: .right
        case .upLeft, .downLeft: .left
        default: facingRight ? .right : .left
        }
        phase = .disengaging(from: easing,
                             until: now.addingTimeInterval(Double.random(in: 0.22...0.40)))
        return easing
    }

    /// Compute desired gaze with horizontal and vertical hysteresis to prevent rapid flickering
    /// when the cursor hovers near a zone boundary.
    private func desiredGaze(from origin: CGPoint,
                             to cursor: CGPoint,
                             previous: GazeDirection) -> GazeDirection {
        let dx = cursor.x - origin.x
        let dy = cursor.y - origin.y

        // Horizontal hysteresis: wider frontal band when already looking front.
        let frontThreshold = previous.side == .center ? 86.0 : 58.0
        if abs(dx) < frontThreshold {
            // Slight curious head tilt when the cursor is off-centre or elevated/lowered.
            if dx > 20 || (abs(dx) <= 20 && dy > 90 && previous == .frontTiltRight) {
                return .frontTiltRight
            }
            if dx < -20 || (abs(dx) <= 20 && dy > 90 && previous == .frontTiltLeft) {
                return .frontTiltLeft
            }
            return .front
        }

        let lookingRight = dx > 0
        let angleDeg = atan2(dy, abs(dx)) * 180.0 / .pi

        let wasUp = previous == .upRight || previous == .upLeft
        let wasDown = previous == .downRight || previous == .downLeft
        let upEnter = wasUp ? 16.0 : 24.0
        let downEnter = wasDown ? -14.0 : -22.0

        if angleDeg > upEnter {
            return lookingRight ? .upRight : .upLeft
        }
        if angleDeg < downEnter {
            return lookingRight ? .downRight : .downLeft
        }
        return lookingRight ? .right : .left
    }

    /// Step one transition at a time so turning across the screen passes through `.front`.
    private func nextStep(from current: GazeDirection, toward target: GazeDirection) -> GazeDirection {
        if current == target { return target }
        if current.side == .left && target.side == .right {
            return .front
        }
        if current.side == .right && target.side == .left {
            return .front
        }
        return target
    }
}

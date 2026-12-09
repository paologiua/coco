import AppKit

/// Immutable snapshot of recent global mouse activity, decoupled from AppKit monitors
/// so behavioural logic stays deterministic and free of OS-level event wiring.
struct MouseStimulus: Equatable, Sendable {
    /// Current pointer position in AppKit global screen coordinates (points, y-up).
    let location: CGPoint
    /// True when meaningful, non-jitter cursor motion occurred recently.
    let isMoving: Bool
    /// Cumulative meaningful displacement (in points) over the recent motion window.
    let recentDisplacement: Double
    /// Timestamp of the last meaningful cursor movement.
    let lastMovedAt: Date

    static func stationary(at point: CGPoint, at date: Date = .distantPast) -> MouseStimulus {
        MouseStimulus(location: point,
                      isMoving: false,
                      recentDisplacement: 0,
                      lastMovedAt: date)
    }
}

/// Event-driven global mouse stimulus detector.
///
/// Uses `NSEvent.addGlobalMonitorForEvents` + `addLocalMonitorForEvents` for mouse
/// movement/drag events. On macOS 26+ these monitors require no Accessibility or Input
/// Monitoring TCC permissions and perform zero polling while the pointer is still.
@MainActor
final class MouseTracker {
    /// Per-event displacement below this is ignored as optical sensor noise or micro-tremor.
    private static let microJitterThreshold = 4.5
    /// Rolling window over which displacement is accumulated to recognise deliberate motion.
    private static let motionWindowSeconds = 0.45
    /// How long after the last meaningful move the pointer still counts as moving.
    private static let movingHoldSeconds = 0.45

    private struct Sample {
        let time: Date
        let distance: Double
    }

    private nonisolated(unsafe) var globalMonitor: Any?
    private nonisolated(unsafe) var localMonitor: Any?

    private var lastLocation: CGPoint
    private var lastMovedAt: Date = .distantPast
    private var samples: [Sample] = []

    init() {
        self.lastLocation = NSEvent.mouseLocation
    }

    func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        lastLocation = NSEvent.mouseLocation
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recordCurrentLocation(at: Date())
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.recordCurrentLocation(at: Date())
            }
            return event
        }
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        samples.removeAll()
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    /// Snapshot of current cursor stimulus. Also absorbs any position change that happened
    /// while another app swallowed mouse-moved delivery (e.g. secure input or drag edge cases).
    func stimulus(at now: Date) -> MouseStimulus {
        let current = NSEvent.mouseLocation
        let delta = hypot(current.x - lastLocation.x, current.y - lastLocation.y)
        if delta >= Self.microJitterThreshold {
            record(location: current, distance: delta, at: now)
        } else {
            pruneSamples(before: now.addingTimeInterval(-Self.motionWindowSeconds))
        }

        let recent = samples.reduce(0.0) { $0 + $1.distance }
        let moving = now.timeIntervalSince(lastMovedAt) <= Self.movingHoldSeconds && recent >= 12.0
        return MouseStimulus(location: current,
                             isMoving: moving,
                             recentDisplacement: recent,
                             lastMovedAt: lastMovedAt)
    }

    private func recordCurrentLocation(at now: Date) {
        let current = NSEvent.mouseLocation
        let distance = hypot(current.x - lastLocation.x, current.y - lastLocation.y)
        guard distance >= Self.microJitterThreshold else { return }
        record(location: current, distance: distance, at: now)
    }

    private func record(location: CGPoint, distance: Double, at now: Date) {
        lastLocation = location
        lastMovedAt = now
        samples.append(Sample(time: now, distance: distance))
        pruneSamples(before: now.addingTimeInterval(-Self.motionWindowSeconds))
    }

    private func pruneSamples(before cutoff: Date) {
        if let firstValid = samples.firstIndex(where: { $0.time >= cutoff }) {
            if firstValid > 0 { samples.removeFirst(firstValid) }
        } else {
            samples.removeAll(keepingCapacity: true)
        }
    }
}

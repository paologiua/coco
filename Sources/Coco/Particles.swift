import AppKit

/// Little marks that rise beside Coco and say what just happened, without words.
///
/// Drawn from pixel matrices in code rather than shipped as sprites: at five pixels a
/// side an image file buys nothing, and a mark that has to fade needs its colour chosen
/// at draw time anyway.
@MainActor
final class ParticleField {
    enum Kind { case zzz, heart, note, seed, confetti, refused, wary, feather }

    struct Particle {
        var position: CGPoint       // stage pixels, origin top-left
        var velocity: CGVector      // stage pixels per second
        var age: Double
        let lifetime: Double
        let kind: Kind
        let tint: NSColor

        var fade: Double { max(0, 1 - age / lifetime) }
    }

    private(set) var particles: [Particle] = []
    private var zzzClock = 0.0
    /// Points per particle pixel. They are marks beside her, not part of her, so they
    /// keep a coarser grain than she has: at her own one point per pixel a heart would
    /// be five points across and read as dirt on the screen.
    ///
    /// Their drift and their speed are multiples of this, so raising it makes the marks
    /// bigger AND sends them further — which is what keeps a larger mark from simply
    /// hanging beside her head.
    ///
    /// Three, not five. Five was chosen while every mark was still collapsing into a
    /// solid square nine points across; once the cells were spaced properly a Z came
    /// out at 25 points, nearly three times the blob it replaced, and shouted.
    static let pip = 3

    private var queue: [(kind: Kind, origin: CGPoint)] = []
    private var queueClock = 0.0
    /// Long enough that a mark has cleared the one before it. A mark is five cells
    /// across — fifteen points — and at the old quarter second they rose four points
    /// between one and the next, so three hearts arrived as one violet blob.
    private static let queueInterval = 0.6

    var isEmpty: Bool { particles.isEmpty && queue.isEmpty }

    // MARK: - Emitting

    private static func style(for kind: Kind, unit: Double) -> (colour: NSColor, dy: Double, lifetime: Double) {
        let rise = -Double.random(in: 9...12) * unit
        switch kind {
        case .zzz:
            return (NSColor(srgbRed: 0.91, green: 0.93, blue: 0.98, alpha: 1), rise, 2.2)
        case .heart:
            return (NSColor(srgbRed: 0.357, green: 0.384, blue: 0.722, alpha: 1), rise, 2.2)
        case .note:
            return (NSColor(srgbRed: 0.910, green: 0.812, blue: 0.247, alpha: 1), rise, 2.2)
        case .seed:
            return (NSColor(srgbRed: 0.851, green: 0.769, blue: 0.549, alpha: 1), rise, 2.2)
        case .confetti:
            return (confettiColours.randomElement()!, Double.random(in: 3...8) * unit, 1.6)
        case .refused:
            return (NSColor(srgbRed: 0.86, green: 0.18, blue: 0.13, alpha: 1), rise, 2.2)
        case .wary:
            return (NSColor(srgbRed: 0.96, green: 0.72, blue: 0.14, alpha: 1), rise, 1.15)
        case .feather:
            return (featherColours.randomElement()!, Double.random(in: 2...5) * unit, 1.7)
        }
    }

    func emit(_ kind: Kind, at point: CGPoint, drift: Double = 0) {
        // Confetti and feathers fall; everything else rises. The stage's origin is top-left,
        // so rising means a negative dy.
        // Distances are in stage points, and a point used to be half a pixel: these
        // were written when the stage was drawn at 2x, so at 1x every mark drifted half
        // as far and half as fast beside a Coco who had grown. They scale with the pip.
        let unit = Double(ParticleField.pip)
        let spec = Self.style(for: kind, unit: unit)
        // Scattered rather than identical: marks emitted from one point with one
        // velocity stack into a single thick mark and read as a rendering fault.
        let origin = CGPoint(x: point.x + Double.random(in: -2...2) * unit,
                             y: point.y + Double.random(in: -1...1) * unit)
        particles.append(Particle(position: origin,
                                  // Fanned sideways as they rise. Marks that go straight
                                  // up stay stacked however far apart they start.
                                  velocity: CGVector(dx: drift + Double.random(in: -7...7) * unit,
                                                     dy: spec.dy),
                                  age: 0,
                                  lifetime: spec.lifetime * Double.random(in: 0.8...1.2),
                                  kind: kind,
                                  tint: spec.colour))
    }

    /// Emit over time rather than all at once. A burst of four hearts in one frame is
    /// one heart four times over; spaced out, it reads as a little flurry.
    func stagger(_ kind: Kind, count: Int, at point: CGPoint) {
        queue.append(contentsOf: Array(repeating: (kind, point), count: count))
        queueClock = Self.queueInterval        // so the first one appears at once
    }

    /// Emit all at once, scattered across a band rather than stacked on a point.
    ///
    /// The space counterpart of `stagger`, and for the same reason: fourteen pieces of
    /// confetti from one spot are one piece fourteen times over. Confetti is the case
    /// staggering cannot serve — a shower that trickles out over eight seconds is not a
    /// shower — so it is spread sideways instead.
    func burst(_ kind: Kind, count: Int, across band: CGRect) {
        for _ in 0..<count {
            emit(kind, at: CGPoint(x: Double.random(in: band.minX...band.maxX),
                                   y: Double.random(in: band.minY...band.maxY)))
        }
    }

    /// Sleeping emits on its own clock, so the caller only has to say "still asleep".
    func breatheZzz(dt: Double, at point: CGPoint) {
        zzzClock += dt
        if zzzClock >= 1.4 {
            zzzClock = 0
            emit(.zzz, at: point, drift: Double(Self.pip))
        }
    }

    func stopZzz() { zzzClock = 0 }

    // MARK: - Advancing

    func advance(dt: Double) {
        if !queue.isEmpty {
            queueClock += dt
            while queueClock >= Self.queueInterval, !queue.isEmpty {
                queueClock -= Self.queueInterval
                let next = queue.removeFirst()
                emit(next.kind, at: next.origin)
            }
        }
        for index in particles.indices {
            particles[index].age += dt
            particles[index].position.x += particles[index].velocity.dx * dt
            particles[index].position.y += particles[index].velocity.dy * dt
        }
        particles.removeAll { $0.age >= $0.lifetime }
    }

    func clear() {
        particles.removeAll()
        queue.removeAll()
    }

    // MARK: - Shapes

    private static let confettiColours = [
        NSColor(srgbRed: 0.910, green: 0.812, blue: 0.247, alpha: 1),
        NSColor(srgbRed: 0.357, green: 0.384, blue: 0.722, alpha: 1),
        NSColor(srgbRed: 0.478, green: 0.749, blue: 0.227, alpha: 1),
        NSColor(srgbRed: 0.929, green: 0.914, blue: 0.816, alpha: 1),
    ]

    private static let featherColours = [
        NSColor(srgbRed: 0.478, green: 0.749, blue: 0.227, alpha: 1),
        NSColor(srgbRed: 0.910, green: 0.860, blue: 0.280, alpha: 1),
        NSColor(srgbRed: 0.620, green: 0.840, blue: 0.310, alpha: 1),
    ]

    /// Pixel matrices, drawn as squares at the panel's scale so they stay as chunky as
    /// Coco herself.
    static func matrix(for kind: Kind) -> [String] {
        switch kind {
        case .zzz:
            return ["#####",
                    "...#.",
                    "..#..",
                    ".#...",
                    "#####"]
        case .heart:
            return [".#.#.",
                    "#####",
                    "#####",
                    ".###.",
                    "..#.."]
        case .note:
            return ["..###",
                    "..#.#",
                    "..#..",
                    "###..",
                    "###.."]
        case .seed:
            // The same diamond as the hunger icon in the menu: one mark, one meaning.
            return ["..#..",
                    ".###.",
                    "#####",
                    ".###.",
                    "..#.."]
        case .confetti:
            return ["##",
                    "##"]
        case .refused:
            // A red cross: she has had enough petting for now.
            //
            // It was a bead of sweat first, which is the gentler mark and the wrong
            // one: at fifteen points across nobody could tell what it was, and a sign
            // that has to be explained is not a sign. A cross is read before it is
            // thought about, which is the whole job.
            return ["#...#",
                    ".#.#.",
                    "..#..",
                    ".#.#.",
                    "#...#"]
        case .wary:
            // A crisp exclamation mark when the cursor looms too close.
            return ["..#..",
                    "..#..",
                    "..#..",
                    ".....",
                    "..#.."]
        case .feather:
            // A tiny budgie feather drifting away after a fluff & shake.
            return ["...##",
                    "..###",
                    ".###.",
                    ".##..",
                    "#...."]
        }
    }
}

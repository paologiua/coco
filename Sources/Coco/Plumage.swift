import AppKit

/// The colour of Coco's feathers.
///
/// Every colour is the same art. She is drawn green with a yellow face, and the others are
/// dyed from that when the frames are first shown: greens become the body colour, yellows the
/// face and the edges of the wing feathers. Each pixel keeps its own shade, so nothing has to
/// be drawn again, and a frame edited in the studio is right in every colour at once.
enum Plumage: String, Codable, CaseIterable, Sendable {
    case green, blue, violet, yellow, white

    var displayName: String {
        switch self {
        case .green: "Green"
        case .blue: "Blue"
        case .violet: "Violet"
        case .yellow: "Yellow"
        case .white: "White"
        }
    }

    /// A hue in degrees, and what to multiply the drawn saturation and brightness by.
    private struct Dye {
        let hue, saturation, brightness: Double
    }

    /// `nil` is her as drawn.
    private var dyes: (body: Dye, face: Dye)? {
        let cream = Dye(hue: 50, saturation: 0.12, brightness: 1)
        return switch self {
        case .green: nil
        case .blue: (Dye(hue: 205, saturation: 0.85, brightness: 1.1),
                     Dye(hue: 210, saturation: 0.04, brightness: 0.98))
        case .violet: (Dye(hue: 265, saturation: 0.45, brightness: 1.05), cream)
        case .yellow: (Dye(hue: 52, saturation: 0.85, brightness: 1.2), cream)
        case .white: (Dye(hue: 210, saturation: 0.06, brightness: 1.12),
                      Dye(hue: 210, saturation: 0.02, brightness: 1))
        }
    }

    /// The hues that are feathers. Beak and feet stop at 44 degrees and the yellow of her
    /// face starts at 58, so the lower bound sits in the gap; her cheeks are far above.
    private static let feathers = 52.0...160.0
    /// Between these a feather is part face and part body.
    private static let yellowEnds = 62.0, greenStarts = 84.0

    /// One colour, components 0 to 1. Outlines, eyes, beak, feet and eggshell come back as
    /// they went in.
    func dyed(red r: Double, green g: Double, blue b: Double) -> (Double, Double, Double) {
        guard let dyes else { return (r, g, b) }
        let high = max(r, g, b), range = high - min(r, g, b)
        guard high > 0.12, range / high > 0.25 else { return (r, g, b) }
        var hue = high == r ? (g - b) / range : high == g ? 2 + (b - r) / range : 4 + (r - g) / range
        hue *= 60
        guard Self.feathers.contains(hue) else { return (r, g, b) }

        func apply(_ dye: Dye) -> [Double] {
            let s = min(1, range / high * dye.saturation), v = min(1, high * dye.brightness)
            return [5.0, 3.0, 1.0].map { n in
                let k = (n + dye.hue / 60).truncatingRemainder(dividingBy: 6)
                return v - v * s * max(0, min(k, 4 - k, 1))
            }
        }
        let t = min(1, max(0, (hue - Self.yellowEnds) / (Self.greenStarts - Self.yellowEnds)))
        let face = apply(dyes.face), body = apply(dyes.body)
        let mixed = (0..<3).map { face[$0] * (1 - t) + body[$0] * t }
        return (mixed[0], mixed[1], mixed[2])
    }

    func dyed(_ colour: NSColor) -> NSColor {
        guard self != .green, let c = colour.usingColorSpace(.sRGB) else { return colour }
        let (r, g, b) = dyed(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: c.alphaComponent)
    }

    /// The image with her feathers dyed, the same size. `sparingSpecks` leaves alone whatever
    /// is not joined to the largest drawn shape: the yellow sparkles beside her head in the
    /// menu bar are not feathers, and in white they would vanish on a light bar.
    func dyed(_ image: NSImage, sparingSpecks: Bool = false) -> NSImage {
        guard self != .green,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let w = cg.width, h = cg.height
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        var result: CGImage?

        // The pointer CGContext is given must not outlive this closure.
        raw.withUnsafeMutableBytes { buffer in
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

            let bytes = buffer.bindMemory(to: UInt8.self)
            let drawn = (0..<w * h).map { bytes[$0 * 4 + 3] > 0 }
            let hers = sparingSpecks ? Self.largestShape(in: drawn, width: w) : drawn
            // The art is flat blocks, so neighbouring pixels are mostly the same colour.
            var last: (from: (UInt8, UInt8, UInt8), to: (UInt8, UInt8, UInt8))?
            for i in 0..<w * h where hers[i] {
                let p = i * 4, alpha = Double(bytes[p + 3])
                let from = (bytes[p], bytes[p + 1], bytes[p + 2])
                let to: (UInt8, UInt8, UInt8)
                if let last, last.from == from, alpha == 255 {
                    to = last.to
                } else {
                    let c = dyed(red: Double(from.0) / alpha, green: Double(from.1) / alpha,
                                 blue: Double(from.2) / alpha)
                    to = (UInt8((c.0 * alpha).rounded()), UInt8((c.1 * alpha).rounded()),
                          UInt8((c.2 * alpha).rounded()))
                    last = alpha == 255 ? (from, to) : nil
                }
                (bytes[p], bytes[p + 1], bytes[p + 2]) = to
            }
            result = ctx.makeImage()
        }
        return result.map { NSImage(cgImage: $0, size: image.size) } ?? image
    }

    /// The largest group of drawn pixels that touch, corners included.
    private static func largestShape(in drawn: [Bool], width w: Int) -> [Bool] {
        let h = drawn.count / w
        var seen = [Bool](repeating: false, count: drawn.count)
        var largest: [Int] = []
        for start in drawn.indices where drawn[start] && !seen[start] {
            seen[start] = true
            var shape = [start], next = 0
            while next < shape.count {
                let x = shape[next] % w, y = shape[next] / w
                next += 1
                for ny in max(0, y - 1)...min(h - 1, y + 1) {
                    for nx in max(0, x - 1)...min(w - 1, x + 1) where drawn[ny * w + nx] && !seen[ny * w + nx] {
                        seen[ny * w + nx] = true
                        shape.append(ny * w + nx)
                    }
                }
            }
            if shape.count > largest.count { largest = shape }
        }
        var mask = [Bool](repeating: false, count: drawn.count)
        for i in largest { mask[i] = true }
        return mask
    }
}

/// Coco's frames in the colour she is, each dyed the first time it is shown.
final class DyedSprites {
    private var plumage = Plumage.green
    private var cache: [String: Sprite] = [:]

    /// `base` in `plumage`. It keeps its name, which is what hats are anchored by.
    func sprite(for base: Sprite, in plumage: Plumage) -> Sprite {
        if plumage != self.plumage {
            self.plumage = plumage
            cache = [:]
        }
        guard plumage != .green else { return base }
        if let cached = cache[base.name] { return cached }
        guard let dyed = Sprite(name: base.name, source: plumage.dyed(base.image)) else { return base }
        cache[base.name] = dyed
        return dyed
    }
}

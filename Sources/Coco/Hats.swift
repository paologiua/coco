import AppKit
import Foundation

/// Wearable hats that Coco can put on dynamically over any animation frame.
/// Every hat asset uses a 2× pixel-art grid with a bottom-center pivot `(0.5, 1.0)`
/// aligned to Coco's crown, so one set of per-frame anchors fits all hats.
enum HatKind: String, Codable, CaseIterable, Sendable {
    case party
    case santa
    case crown
    case beanie
    case tophat
    case wizard
    case chef
    case pirate
    case viking
    case cowboy
    case propeller
    case mushroom

    var displayName: String {
        switch self {
        case .party:     return "Party Hat"
        case .santa:     return "Santa Hat"
        case .crown:     return "Crown"
        case .beanie:    return "Beanie"
        case .tophat:    return "Top Hat"
        case .wizard:    return "Wizard Hat"
        case .chef:      return "Chef Hat"
        case .pirate:    return "Pirate Hat"
        case .viking:    return "Viking Helmet"
        case .cowboy:    return "Cowboy Hat"
        case .propeller: return "Propeller Cap"
        case .mushroom:  return "Mushroom Cap"
        }
    }
}

/// Seasonal and birthday automatic hat schedule.
enum HatSchedule {
    struct AutomaticOccasion: Equatable, Sendable {
        let hat: HatKind
        /// Stable identifier for this holiday instance (e.g. `"christmas-2026"`,
        /// `"newyear-2026"`, `"birthday-2026"`). Dismissing an auto-hat stores this key
        /// so the hat stays off for the current holiday without disabling future ones.
        let eventKey: String
    }

    /// Whether `date` is the day `birthday` is celebrated. Someone born on 29 February is
    /// celebrated on the 28th in the years that have no 29th, rather than not at all.
    static func isBirthday(_ birthday: DateComponents?,
                           on date: Date,
                           calendar: Calendar = .current) -> Bool {
        guard let bMonth = birthday?.month, let bDay = birthday?.day else { return false }
        let today = calendar.dateComponents([.month, .day], from: date)
        guard today.month == bMonth else { return false }
        if today.day == bDay { return true }
        return bMonth == 2 && bDay == 29 && today.day == 28
            && calendar.range(of: .day, in: .month, for: date)?.count == 28
    }

    /// Returns the hat that should activate automatically on `date`, if any:
    /// - Coco's birthday: `.party` (takes precedence over seasonal holidays)
    /// - New Year (Dec 31 and Jan 1): `.party`
    /// - Christmas window (Dec 23 – Dec 30 inclusive): `.santa`
    static func automaticHat(on date: Date,
                             birthday: DateComponents?,
                             calendar: Calendar = .current) -> AutomaticOccasion? {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else {
            return nil
        }

        if isBirthday(birthday, on: date, calendar: calendar) {
            return AutomaticOccasion(hat: .party, eventKey: "birthday-\(year)")
        }

        if (month == 12 && day == 31) || (month == 1 && day == 1) {
            let seasonYear = (month == 12) ? year : (year - 1)
            return AutomaticOccasion(hat: .party, eventKey: "newyear-\(seasonYear)")
        }

        if month == 12 && (23...30).contains(day) {
            return AutomaticOccasion(hat: .santa, eventKey: "christmas-\(year)")
        }

        return nil
    }
}

// MARK: - Per-frame anchors & runtime compositing

enum HatLayer: String, Codable, Sendable {
    case above
    case below
}

/// Transform for placing a hat onto a 208×168 facing-right frame (origin top-left).
struct HatTransform: Codable, Equatable, Sendable {
    var visible: Bool
    var layer: HatLayer
    var x: Double
    var y: Double
    var rotation: Double
    var flipX: Bool
    var scaleX: Double
    var scaleY: Double
    var skewX: Double
    var clipBottom: Double
}

struct HatAnchorsFile: Codable, Sendable {
    var schemaVersion: Int?
    var frames: [String: HatTransform]
}

/// Holds loaded hat artwork and per-frame anchors, and caches composited sprites so
/// wearing a hat costs zero allocations after the first time each frame is drawn.
final class HatWardrobe {
    let anchors: [String: HatTransform]
    private let images: [HatKind: NSImage]
    private var cache: [String: Sprite] = [:]
    /// The colour the cached frames are in.
    private var plumage = Plumage.green

    init(anchors: [String: HatTransform], images: [HatKind: NSImage]) {
        self.anchors = anchors
        self.images = images
    }

    /// Loads `hat-anchors.json` and the hat PNGs from `Contents/Resources/Hats`.
    static func loadFromBundle(_ bundle: Bundle = .main) -> HatWardrobe? {
        guard let anchorsURL = bundle.url(forResource: "hat-anchors",
                                          withExtension: "json",
                                          subdirectory: "Hats"),
              let data = try? Data(contentsOf: anchorsURL),
              let decoded = try? JSONDecoder().decode(HatAnchorsFile.self, from: data)
        else { return nil }

        var images: [HatKind: NSImage] = [:]
        for kind in HatKind.allCases {
            if let url = bundle.url(forResource: kind.rawValue,
                                    withExtension: "png",
                                    subdirectory: "Hats"),
               let img = NSImage(contentsOf: url) {
                images[kind] = img
            }
        }
        guard !images.isEmpty else { return nil }
        return HatWardrobe(anchors: decoded.frames, images: images)
    }

    /// Crisp 16×16 menu icon preview for a hat kind, fitted proportionally.
    func menuIcon(for kind: HatKind, size: CGFloat = 16) -> NSImage? {
        guard let src = images[kind],
              let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        let icon = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.interpolationQuality = .none
            let sw = CGFloat(cg.width), sh = CGFloat(cg.height)
            let fit = min((rect.width - 2) / sw, (rect.height - 2) / sh)
            let dw = (sw * fit).rounded(), dh = (sh * fit).rounded()
            let drawRect = CGRect(x: ((rect.width - dw) / 2).rounded(),
                                  y: ((rect.height - dh) / 2).rounded(),
                                  width: dw, height: dh)
            ctx.draw(cg, in: drawRect)
            return true
        }
        icon.isTemplate = false
        return icon
    }

    /// Returns a cached sprite with `hat` composited onto `base`, or `base` unchanged if
    /// the hat is hidden or missing for that frame.
    func sprite(for base: Sprite, wearing hat: HatKind, plumage: Plumage = .green) -> Sprite {
        if plumage != self.plumage {
            self.plumage = plumage
            cache = [:]
        }
        let key = "\(base.name)_hat_\(hat.rawValue)"
        if let cached = cache[key] { return cached }
        guard let transform = anchors[base.name],
              transform.visible,
              let hatImage = images[hat],
              let composed = Self.compose(base: base, hatImage: hatImage, transform: transform, name: key)
        else {
            return base
        }
        cache[key] = composed
        return composed
    }

    /// Composites `hatImage` onto `base` in `208×168` canvas coordinates using the exact
    /// transform order of `tools/animation-studio/hats.js` (`drawHatLayer`).
    static func compose(base: Sprite,
                        hatImage: NSImage,
                        transform: HatTransform,
                        name: String) -> Sprite? {
        let w = Canvas.width, h = Canvas.height
        guard let baseCG = base.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let hatCG = hatImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }

        var raw = [UInt8](repeating: 0, count: w * h * 4)
        var composedCG: CGImage?

        raw.withUnsafeMutableBytes { buffer in
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: buffer.baseAddress,
                                      width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.interpolationQuality = .none

            let drawBase = {
                ctx.draw(baseCG, in: CGRect(x: 0, y: 0, width: w, height: h))
            }

            let drawHat = {
                let hw = CGFloat(hatCG.width)
                let hh = CGFloat(hatCG.height)
                let clipBottom = max(0, min(hh - 2, CGFloat(transform.clipBottom)))

                ctx.saveGState()
                // Flip into top-down canvas coordinates (matching HTML5 Canvas / hat-anchors.json).
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.scaleBy(x: 1, y: -1)

                ctx.translateBy(x: CGFloat(transform.x), y: CGFloat(transform.y))
                if transform.rotation != 0 {
                    ctx.rotate(by: CGFloat(transform.rotation * .pi / 180))
                }
                if transform.skewX != 0 {
                    let shear = CGFloat(tan(transform.skewX * .pi / 180))
                    ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: shear, d: 1, tx: 0, ty: 0))
                }
                let sx = CGFloat((transform.flipX ? -1.0 : 1.0) * transform.scaleX)
                let sy = CGFloat(transform.scaleY)
                if sx != 1 || sy != 1 {
                    ctx.scaleBy(x: sx, y: sy)
                }

                if clipBottom > 0 {
                    ctx.clip(to: CGRect(x: -hw / 2 - 1,
                                        y: -hh - 1,
                                        width: hw + 2,
                                        height: (hh - clipBottom) + 1))
                }

                // Draw upright in top-down space: top of hat at y = -hh, bottom rim at y = 0.
                let hatRect = CGRect(x: -hw / 2, y: -hh, width: hw, height: hh)
                ctx.translateBy(x: 0, y: hatRect.minY + hatRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(hatCG, in: hatRect)
                ctx.restoreGState()
            }

            switch transform.layer {
            case .below:
                drawHat()
                drawBase()
            case .above:
                drawBase()
                drawHat()
            }

            composedCG = ctx.makeImage()
        }

        guard let composedCG else { return nil }
        return Sprite(name: name, source: NSImage(cgImage: composedCG, size: Canvas.size))
    }
}

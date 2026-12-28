import Foundation

/// A choice among named options that may be written by a newer or an older Coco. A name this one
/// does not know reads as no choice, instead of making the whole state unreadable.
protocol SavedChoice: RawRepresentable, Codable where RawValue == String {}
extension UpdateMode: SavedChoice {}
extension SpaceSwitchBehavior: SavedChoice {}
extension HatKind: SavedChoice {}
extension Plumage: SavedChoice {}

extension KeyedDecodingContainer {
    /// Preferred over the standard one by the decoding the compiler writes for `SavedState`.
    func decodeIfPresent<Choice: SavedChoice>(_ type: Choice.Type, forKey key: Key) throws -> Choice? {
        (try? decode(String.self, forKey: key)).flatMap(Choice.init(rawValue:))
    }
}

/// How Coco checks for and applies GitHub Release updates.
enum UpdateMode: String, Codable, CaseIterable, Sendable {
    /// Checks in the background and automatically installs & restarts when Coco is idle.
    case automatic
    /// Checks in the background and asks the human before downloading & restarting.
    case askBeforeUpdating
    /// Never checks automatically; updates only when clicking "Check for Updates…".
    case manual
}

/// How Coco behaves when switching between macOS Desktop Spaces.
enum SpaceSwitchBehavior: String, Codable, CaseIterable, Sendable {
    /// Coco stays fixed on screen in an overlay Space while desktops slide underneath.
    case stayFixed
    /// Coco rides off with the departing desktop and flies in from the matching edge
    /// onto the new desktop (or fades in quietly when asleep / focusing).
    case flyIn
}

/// Everything Coco remembers between launches, as it appears on disk.
///
/// Deliberately readable JSON: this file is the only record of a gift that is meant to
/// last years, and it should be possible to open it and see what happened.
struct SavedState: Codable {
    var needs: Needs
    var lastUpdate: Date
    var sleep: SleepState

    /// The rolling window used to cap petting.
    var pettingWindowStart: Date
    var pettingGivenInWindow: Double
    /// How long this particular window lasts, in seconds. Chosen afresh each time one
    /// opens, so she is not on a clock you could learn: sometimes she will take petting
    /// again after five minutes, sometimes ten. Optional, like every field added after
    /// v1 — an older state file must still decode.
    var pettingWindowSeconds: Double?

    var firstLaunchDone: Bool
    /// Unused. It tracked the year the birthday speech bubble was last shown; the
    /// bubble is gone, replaced by the letter, which has no once-a-year latch. Kept so
    /// that a state file written by an older build still decodes.
    var lastBirthdayCelebrated: Int?
    /// Month and day only — a birthday recurs, it is not a date. Preset to the day
    /// this was made for, so the one setting the whole gift depends on is right before
    /// anyone touches it. A missing birthday costs the letter, and a letter that never
    /// appears is the single failure this app cannot afford.
    var birthdayMonth: Int?
    var birthdayDay: Int?

    var launchAtLogin: Bool
    var hidden: Bool

    /// While set, Coco stays asleep regardless of how rested she is — a nap asked for
    /// from the menu. Optional, like every field added after v1.
    var forcedSleepUntil: Date?

    /// Rendering scale, 1x to 3x. Optional on purpose: every field added after v1 must
    /// be optional, or an older state file fails to decode and Coco forgets everything
    /// she has lived through. This file has to survive years of small changes.
    var scale: Int?

    /// 14 September.
    static let defaultBirthday = (month: 9, day: 14)

    /// Set by "Start Over" in Settings, just before Coco restarts. On the next launch the
    /// state is thrown away and rebuilt, so she is new again: full bars, and the egg to
    /// hatch. Done at launch so that nothing saved while quitting can undo it.
    var resetOnNextLaunch: Bool?

    /// Update preference (automatic / ask before updating / manual only). Optional for
    /// backwards compatibility with pre-updater state files, defaulting to `.automatic`.
    var updateMode: UpdateMode?

    var effectiveUpdateMode: UpdateMode { updateMode ?? .automatic }

    /// Default duration for a Focus (Pomodoro) session, in minutes. Optional for
    /// backwards compatibility with pre-focus state files.
    var focusDurationMinutes: Int?

    /// Hat explicitly selected from the menu (`nil` means automatic seasonal/birthday
    /// behaviour, or no hat on ordinary days). Optional for backwards compatibility.
    var selectedHat: HatKind?

    /// Occasion key (e.g. `"christmas-2026"`, `"newyear-2026"`, `"birthday-2026"`) for
    /// an automatic holiday hat that the user explicitly removed via the menu. Optional
    /// for backwards compatibility.
    var dismissedAutoHatEvent: String?

    /// How Coco behaves when switching between macOS Spaces. Optional for backwards
    /// compatibility with older state files, defaulting to `.stayFixed`.
    var spaceSwitchBehavior: SpaceSwitchBehavior?

    var effectiveSpaceSwitchBehavior: SpaceSwitchBehavior {
        spaceSwitchBehavior ?? .stayFixed
    }

    /// Whether she dances to what is playing on the Mac. Optional for backwards
    /// compatibility, defaulting to on.
    var dancesToMusic: Bool? = nil

    var effectiveDancesToMusic: Bool { dancesToMusic ?? true }

    /// Whether she keeps still and quiet while a camera is on. Optional for backwards
    /// compatibility, defaulting to on.
    var quietDuringCalls: Bool? = nil

    var effectiveQuietDuringCalls: Bool { quietDuringCalls ?? true }

    /// The files she is looking after, if any. Optional for backwards compatibility.
    var packet: Packet? = nil

    /// The version of Coco that last checked her login item with macOS. Optional for
    /// backwards compatibility.
    var loginItemVersion: String? = nil

    /// The colour of her feathers, drawn at random for a new Coco. Missing from the files of
    /// everyone who had her before there was a choice, and they keep the green one they know.
    var plumage: Plumage? = nil

    var effectivePlumage: Plumage { plumage ?? .green }

    /// The last `Changelog.edition` this Coco has shown, or did not need to because she was
    /// new. Missing from the files of everyone who had her before there was one.
    var changelogSeen: Int? = nil

    /// The last update that could not be installed. Optional for backwards compatibility.
    var updateProblem: UpdateProblem? = nil

    static let defaultFocusDurationMinutes = 25
    static let focusDurationPresets = [5, 10, 15, 20, 25, 30, 45, 50, 60]

    static func clampFocusDurationMinutes(_ minutes: Int) -> Int {
        max(1, min(180, minutes))
    }

    var effectiveFocusDurationMinutes: Int {
        Self.clampFocusDurationMinutes(focusDurationMinutes ?? Self.defaultFocusDurationMinutes)
    }

    var birthday: DateComponents? {
        guard let birthdayMonth, let birthdayDay else { return nil }
        return DateComponents(month: birthdayMonth, day: birthdayDay)
    }

    static func fresh(now: Date = Date()) -> SavedState {
        SavedState(needs: .full,
                   lastUpdate: now,
                   sleep: .awake,
                   pettingWindowStart: now,
                   pettingGivenInWindow: 0,
                   pettingWindowSeconds: nil,
                   firstLaunchDone: false,
                   lastBirthdayCelebrated: nil,
                   birthdayMonth: Self.defaultBirthday.month,
                   birthdayDay: Self.defaultBirthday.day,
                   launchAtLogin: false,
                   hidden: false,
                   forcedSleepUntil: nil,
                   scale: nil,
                   resetOnNextLaunch: nil,
                   updateMode: .automatic,
                   focusDurationMinutes: nil,
                   selectedHat: nil,
                   dismissedAutoHatEvent: nil,
                   spaceSwitchBehavior: nil,
                   plumage: Plumage.allCases.randomElement())
    }
}

extension SavedState {
    /// The state after "Start over": new in every way except whether she starts at login.
    /// The login item is registered with macOS and outlives the reset, so forgetting it
    /// here made the next change in Settings silently unregister it.
    func startedOver(now: Date = Date()) -> SavedState {
        var state = SavedState.fresh(now: now)
        state.launchAtLogin = launchAtLogin
        state.loginItemVersion = loginItemVersion
        return state
    }
}

/// Reads and writes `SavedState` to Application Support.
struct Store {
    let url: URL

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Coco", isDirectory: true)
        self.url = base.appendingPathComponent("state.json")
    }

    /// A missing or corrupt file starts Coco fresh rather than crashing. Losing her
    /// needs is a disappointment; refusing to launch on her birthday is a disaster.
    func load(now: Date = Date()) -> SavedState {
        guard FileManager.default.fileExists(atPath: url.path) else { return .fresh(now: now) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url),
              let state = try? decoder.decode(SavedState.self, from: data) else {
            // Keep the unreadable file rather than overwrite it: if it can be salvaged
            // by hand later, it is the only copy of how long she has been alive.
            try? FileManager.default.moveItem(at: url, to: unusedCorruptURL())
            return .fresh(now: now)
        }
        return state
    }

    /// `state.json.corrupt`, then `.corrupt-2`, `.corrupt-3`… Moving onto a name already
    /// taken fails, which left the second unreadable file to be overwritten.
    private func unusedCorruptURL() -> URL {
        var candidate = url.appendingPathExtension("corrupt")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.appendingPathExtension("corrupt-\(n)")
            n += 1
        }
        return candidate
    }

    func save(_ state: SavedState) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

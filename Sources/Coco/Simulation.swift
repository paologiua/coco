import Foundation

/// The result of asking Coco to do something. A refusal is a thing she DOES —
/// she turns her head away — never a greyed-out control.
enum ActionOutcome: Equatable {
    case done
    case refused(Refusal)

    enum Refusal: String, Equatable {
        case notHungry      // already full
        case asleep
        case tooTired       // not enough energy to play
        case pettedEnough   // the hourly cap
    }
}

/// Coco's model layer. Knows nothing about windows, sprites or AppKit, and advances
/// only when handed an explicit date — which is what makes it testable.
final class Simulation {
    private(set) var state: SavedState

    /// The files she is looking after, if any.
    var packet: Packet? {
        get { state.packet }
        set { state.packet = newValue }
    }
    /// Ephemeral deadline for an active Focus session (not persisted across launches).
    private(set) var focusUntil: Date?
    private var focusCompletedPending = false
    /// When set, the simulation is frozen (system standby, locked screen, hidden, or
    /// unhatched). `advance(to:)` becomes a no-op until `resume(at:)` shifts active
    /// deadlines forward by the paused span.
    private var pausedAt: Date?
    /// Until this moment a bird dragged awake while exhausted is allowed to stay up,
    /// drowsy, instead of collapsing again on the next tick. Not persisted.
    private var exhaustionHeldUntil: Date?
    var isPaused: Bool { pausedAt != nil }

    /// Energy thresholds for the two sleeps.
    static let deepSleepBelow = 20.0
    static let wakesAbove = 60.0
    /// How long being dragged awake holds off the collapse from exhaustion, in seconds.
    static let dragWakeGrace = 300.0

    /// Any single `advance` gap longer than this is treated as offline/standby time
    /// rather than live ticking, and freezes Coco's state instead of charging decay or
    /// recovery. Normal live ticks happen every ~1s (and tests step up to 60s).
    static let notTickingAbove = 2.0 / 60

    /// Need thresholds used by `BehaviourDriver` to express individual needs distinctly.
    static let hungryBelow = 40.0
    static let cravesAffectionBelow = 45.0

    /// Petting has to be able to outrun Affection, which now falls by 33 points an
    /// hour: a cap below that would make her impossible to keep happy however much
    /// anyone did. It stays only as a brake on a held-down mouse button — and it bites
    /// far less than it used to, because a bar that empties in three hours gives you a
    /// reason to come back whatever you did a minute ago.
    static let petGain = 8.0
    /// The most petting one window will take. The name says per hour and no longer
    /// means it: a whole hour of being unable to touch her was a long punishment for
    /// enthusiasm, and on her birthday it briefly hid the letter. The window is minutes
    /// now, and the figure is what it always was — enough that ordinary affection is
    /// never refused, low enough to stop a held-down mouse button.
    static let petCapPerHour = 60.0
    /// The shortest and longest a petting window can last.
    static let pettingWindowRange = 240.0...600.0

    /// A fresh window length, so the wait is never the same twice and she cannot be
    /// timed. Ten minutes at the outside; often less.
    static func freshPettingWindow() -> Double { Double.random(in: pettingWindowRange) }

    /// The window currently running, or a default for states written before windows had
    /// a length of their own.
    var currentPettingWindow: Double {
        state.pettingWindowSeconds ?? Self.pettingWindowRange.upperBound
    }

    static let seedAirCatchHunger = 8.0
    static let seedAirCatchAffection = 14.0
    static let seedGroundPeckHunger = 5.0
    static let seedGroundPeckAffection = 5.0
    static let seedCatchEnergyCost = 4.0

    var needs: Needs { state.needs }
    /// Party State overrides Mood entirely. Dated by `lastUpdate` rather than the wall
    /// clock, so the model still only knows the time it has been handed.
    var mood: Mood {
        isBirthday(on: state.lastUpdate) ? .happy : Mood.derived(from: state.needs)
    }
    var sleep: SleepState { state.sleep }
    /// Hunger threshold at or above which Coco is considered full and refuses more food.
    /// Kept slightly below 100 so normal per-tick decay doesn't immediately drop her back
    /// below the refusal threshold a fraction of a second after eating to 100.
    static let fullAt = 98.0

    var isHungry: Bool { state.needs.hunger < Self.hungryBelow }
    var cravesAffection: Bool { state.needs.affection < Self.cravesAffectionBelow }
    var canFeed: Bool { state.sleep == .awake && state.needs.hunger < Self.fullAt }
    var canPlaySeedCatch: Bool { state.sleep == .awake && state.needs.energy >= 15 }
    var isFocusing: Bool { focusUntil != nil }
    var focusDurationMinutes: Int { state.effectiveFocusDurationMinutes }
    var spaceSwitchBehavior: SpaceSwitchBehavior { state.effectiveSpaceSwitchBehavior }

    /// Whether she is in a position to be asked for anything at all.
    ///
    /// Not the same as whether she would say yes. A refusal is something Coco DOES —
    /// she turns her head away — and that only works when there is a Coco on screen to
    /// do it. Still in the egg she has not arrived yet; hidden she is not there; asleep
    /// she cannot react. In all three cases the menu items used to be live and do
    /// nothing whatsoever when clicked, which is worse than either a refusal or a grey
    /// item — and on the first launch it was worse still, because feeding an egg put
    /// the bowl on screen for a bird who was not out of it.
    var canBeAsked: Bool { state.firstLaunchDone && !state.hidden && state.sleep == .awake }

    init(state: SavedState) {
        self.state = state
    }

    // MARK: - Time & Pause

    /// Freeze Coco's state (e.g. before macOS standby, screen sleep/lock, or hiding).
    /// Any live seconds before `now` within a normal tick are accounted for first.
    func pause(at now: Date) {
        guard pausedAt == nil else { return }
        advance(to: now)
        pausedAt = now
    }

    /// Resume Coco after a pause, shifting every active deadline forward so standby,
    /// lock screen, or hidden time never alters her Needs, Sleep state, or Focus timer.
    func resume(at now: Date) {
        guard let started = pausedAt else { return }
        pausedAt = nil
        shiftActiveClocks(by: now.timeIntervalSince(started), anchorTo: now)
    }

    /// Re-anchor persisted timestamps on launch after the app was quit or the Mac was
    /// powered off, preserving Coco's exact Needs, Sleep state, and active timers.
    func resumeAfterRelaunch(at now: Date) {
        shiftActiveClocks(by: now.timeIntervalSince(state.lastUpdate), anchorTo: now)
    }

    /// `delta` is negative when the clock was set back. The deadlines have to follow it
    /// down as well as up, or a trip into the future and back strands them there.
    private func shiftActiveClocks(by delta: TimeInterval, anchorTo now: Date) {
        if delta != 0 {
            if let until = state.forcedSleepUntil {
                state.forcedSleepUntil = until.addingTimeInterval(delta)
            }
            state.pettingWindowStart = state.pettingWindowStart.addingTimeInterval(delta)
            if let until = focusUntil {
                focusUntil = until.addingTimeInterval(delta)
            }
            if let until = exhaustionHeldUntil {
                exhaustionHeldUntil = until.addingTimeInterval(delta)
            }
        }
        state.lastUpdate = now
    }

    /// Charge live elapsed time against the Needs and re-evaluate sleep.
    ///
    /// While paused, on a backwards clock jump, or across an offline/standby gap larger
    /// than `notTickingAbove`, Coco's state is strictly frozen and active deadlines are
    /// shifted by the jump instead of charging decay or recovery.
    func advance(to now: Date) {
        guard pausedAt == nil else { return }

        let rawSeconds = now.timeIntervalSince(state.lastUpdate)
        // A backwards clock — a timezone change, a manual adjustment — must never
        // credit Coco with negative time or stall future ticks.
        if rawSeconds <= 0 {
            shiftActiveClocks(by: rawSeconds, anchorTo: now)
            return
        }

        let elapsed = rawSeconds / 3600
        // Fallback freeze guard: if a large gap occurred without an explicit pause
        // notification (e.g. missed wake, process suspension, relaunch), freeze state.
        if elapsed > Self.notTickingAbove {
            shiftActiveClocks(by: rawSeconds, anchorTo: now)
            return
        }

        var needs = state.needs
        needs.hunger -= 100 / Needs.Decay.hungerHours * elapsed
        needs.affection -= 100 / Needs.Decay.affectionHours * elapsed
        switch state.sleep {
        case .awake: needs.energy -= 100 / Needs.Decay.energyAwakeHours * elapsed
        case .nap:   needs.energy += 100 / Needs.Decay.energyNapHours * elapsed
        case .deep:  needs.energy += 100 / Needs.Decay.energyDeepSleepHours * elapsed
        }
        needs.clampAll()

        state.needs = needs
        state.lastUpdate = now
        updateSleep(now: now)

        if let until = focusUntil, now >= until {
            focusUntil = nil
            // Only celebrate when the timer ran out live while Coco was awake on screen;
            // a focus session that expires while Coco is asleep ends silently.
            if state.sleep == .awake {
                focusCompletedPending = true
            }
        }
    }

    /// Charge the extra cost of being in the air, on top of the ordinary awake drain
    /// `advance` has already applied for the same seconds. Driven from the tick, which
    /// is the only thing that knows she is flying; the model itself has no behaviour.
    ///
    /// Only while she is awake: the flight to a perch happens with sleep already
    /// requested, and charging it would fight the recovery that is the point of it.
    func spendFlightEnergy(seconds: Double) {
        guard pausedAt == nil, state.sleep == .awake, seconds > 0 else { return }
        let extra = Needs.Decay.flyingCostMultiplier - 1
        state.needs.energy -= 100 / Needs.Decay.energyAwakeHours * extra * (seconds / 3600)
        state.needs.clampAll()
    }

    /// The machine has been idle long enough that Coco dozes off.
    func machineWentIdle() {
        guard pausedAt == nil else { return }
        if state.sleep == .awake { state.sleep = .nap }
    }

    /// The human touched the Mac. Ends a nap; a deep sleep is unmoved.
    func humanReturned() {
        guard pausedAt == nil else { return }
        if state.sleep == .nap { state.sleep = .awake }
    }

    private func updateSleep(now: Date) {
        // A hand-asked nap runs its course before the energy rules get a say, and then
        // it ends cleanly — unless energy is still below the exhaustion threshold, in
        // which case she continues smoothly in deep sleep instead of waking for one
        // tick only to immediately collapse again.
        if let until = state.forcedSleepUntil {
            // The second check frees a state file whose deadline was already stranded in
            // the future by a clock change: no nap asked for is ever longer than this.
            if now < until, until.timeIntervalSince(now) <= Self.longestNap + 5 {
                state.sleep = .deep
                return
            }
            state.forcedSleepUntil = nil
            state.sleep = state.needs.energy < Self.deepSleepBelow ? .deep : .awake
            return
        }
        if let held = exhaustionHeldUntil, now >= held { exhaustionHeldUntil = nil }
        switch state.sleep {
        case .awake where state.needs.energy < Self.deepSleepBelow && exhaustionHeldUntil == nil:
            state.sleep = .deep
        case .deep where state.needs.energy >= Self.wakesAbove:
            state.sleep = .awake
        default:
            break
        }
    }

    // MARK: - Actions

    func feed() -> ActionOutcome {
        if state.sleep != .awake { return .refused(.asleep) }
        // Refused once she is full (`>= fullAt`). Exact 100 was unreachable in practice
        // because per-tick decay dropped her to 99.999... milliseconds after eating.
        if state.needs.hunger >= Self.fullAt { return .refused(.notHungry) }
        // One segment of the ten-block bar in the menu: a beakful, not a meal. Feeding
        // is meant to be something you do repeatedly rather than once a day.
        state.needs.hunger += 10
        state.needs.clampAll()
        return .done
    }

    func play() -> ActionOutcome {
        if state.sleep != .awake { return .refused(.asleep) }
        if state.needs.energy < 15 { return .refused(.tooTired) }
        state.needs.affection += 60
        // The flying she does chasing the hoop is charged separately, as it happens;
        // this is the effort of the game itself.
        state.needs.energy -= 20
        state.needs.clampAll()
        return .done
    }

    /// Reward for resolving one tossed seed: a mid-air catch earns more Hunger and
    /// Affection than pecking a fallen seed off the floor.
    func rewardSeedCatch(caughtInAir: Bool) -> ActionOutcome {
        if state.sleep != .awake { return .refused(.asleep) }
        if caughtInAir {
            state.needs.hunger += Self.seedAirCatchHunger
            state.needs.affection += Self.seedAirCatchAffection
            state.needs.energy -= Self.seedCatchEnergyCost
        } else {
            state.needs.hunger += Self.seedGroundPeckHunger
            state.needs.affection += Self.seedGroundPeckAffection
            state.needs.energy -= Self.seedCatchEnergyCost * 0.5
        }
        state.needs.clampAll()
        return .done
    }

    /// A nap asked for from the menu, which is a different thing from collapsing at
    /// the end of a long day.
    ///
    /// Its length scales with how much rest she actually needs: about ten seconds when
    /// she is already wide awake, up to five minutes when she is running on empty. A
    /// fixed long nap would make the menu item feel like it had ignored her state; a
    /// fixed short one would make it pointless when she is tired.
    func putToSleep(at now: Date) {
        cancelFocus()
        exhaustionHeldUntil = nil
        state.sleep = .deep
        let missing = (100 - state.needs.energy) / 100
        state.forcedSleepUntil = now.addingTimeInterval(10 + missing * 290)
    }

    static let shortestNap = 10.0
    static let longestNap = 300.0

    /// Dragging her is the one thing that interrupts a deep sleep — and leaves her
    /// drowsy rather than fully awake, which is the caller's business to show.
    ///
    /// The exhaustion rule is held off for a while: without that, a bird whose Energy is
    /// under the threshold was asleep again within a second, still in the hand.
    func wakeByDragging() {
        exhaustionHeldUntil = state.lastUpdate.addingTimeInterval(Self.dragWakeGrace)
        state.sleep = .awake
        state.forcedSleepUntil = nil
    }

    func pet(at now: Date) -> ActionOutcome {
        if state.sleep != .awake { return .refused(.asleep) }
        let sinceWindowOpened = now.timeIntervalSince(state.pettingWindowStart)
        // A window that opens in the future is a leftover of a clock change, not a wait.
        if sinceWindowOpened < 0 || sinceWindowOpened >= currentPettingWindow {
            state.pettingWindowStart = now
            state.pettingWindowSeconds = Self.freshPettingWindow()
            state.pettingGivenInWindow = 0
        }
        if state.pettingGivenInWindow >= Self.petCapPerHour {
            return .refused(.pettedEnough)
        }
        let gain = min(Self.petGain, Self.petCapPerHour - state.pettingGivenInWindow)
        state.pettingGivenInWindow += gain
        state.needs.affection += gain
        state.needs.clampAll()
        return .done
    }

    // MARK: - Birthday & Hats

    /// True on the configured day. Party State overrides Mood entirely: a birthday
    /// where the celebrant is sad because you forgot to feed them is a bug, not realism.
    func isBirthday(on date: Date, calendar: Calendar = .current) -> Bool {
        HatSchedule.isBirthday(state.birthday, on: date, calendar: calendar)
    }

    /// Automatic seasonal/birthday occasion active on `date`, if any.
    func automaticHatOccasion(on date: Date,
                              calendar: Calendar = .current) -> HatSchedule.AutomaticOccasion? {
        HatSchedule.automaticHat(on: date, birthday: state.birthday, calendar: calendar)
    }

    /// Hat Coco should currently wear on `date`: a manual choice from the menu takes
    /// precedence, otherwise an active seasonal/birthday hat unless the user removed it
    /// for this occasion.
    func activeHat(on date: Date, calendar: Calendar = .current) -> HatKind? {
        if let manual = state.selectedHat { return manual }
        if let auto = automaticHatOccasion(on: date, calendar: calendar),
           state.dismissedAutoHatEvent != auto.eventKey {
            return auto.hat
        }
        return nil
    }

    /// True when the hat currently worn on `date` comes from an automatic holiday/birthday
    /// rule rather than a manual selection.
    func isWearingAutomaticHat(on date: Date, calendar: Calendar = .current) -> Bool {
        guard state.selectedHat == nil,
              let auto = automaticHatOccasion(on: date, calendar: calendar) else { return false }
        return state.dismissedAutoHatEvent != auto.eventKey
    }

    /// Updates the hat from the menu dropdown. Passing `nil` removes any manual or
    /// currently active automatic hat (for this occasion only, so future holidays still
    /// activate automatically).
    func selectHat(_ hat: HatKind?, at date: Date = Date(), calendar: Calendar = .current) {
        let auto = automaticHatOccasion(on: date, calendar: calendar)
        guard let hat else {
            state.selectedHat = nil
            state.dismissedAutoHatEvent = auto?.eventKey
            return
        }
        if auto?.hat == hat {
            // Re-enabling the currently active automatic hat lets it end naturally when
            // the holiday finishes instead of sticking around permanently.
            state.selectedHat = nil
            state.dismissedAutoHatEvent = nil
        } else {
            state.selectedHat = hat
            state.dismissedAutoHatEvent = nil
        }
    }

    func markFirstLaunchDone() {
        state.firstLaunchDone = true
    }

    // MARK: - Focus

    func startFocus(at now: Date, minutes: Int? = nil) {
        guard canBeAsked else { return }
        let mins = SavedState.clampFocusDurationMinutes(minutes ?? focusDurationMinutes)
        focusUntil = now.addingTimeInterval(Double(mins) * 60)
        focusCompletedPending = false
    }

    func cancelFocus() {
        focusUntil = nil
        focusCompletedPending = false
    }

    func focusRemaining(at now: Date) -> TimeInterval? {
        guard let until = focusUntil else { return nil }
        let effectiveNow = pausedAt ?? now
        let remaining = until.timeIntervalSince(effectiveNow)
        return remaining > 0 ? remaining : nil
    }

    /// Returns `true` once after a live Focus session finishes naturally while awake.
    func consumeFocusCompletion() -> Bool {
        guard focusCompletedPending else { return false }
        focusCompletedPending = false
        return true
    }

    // MARK: - Settings

    func setBirthday(month: Int?, day: Int?) {
        state.birthdayMonth = month
        state.birthdayDay = day
    }

    func setLaunchAtLogin(_ on: Bool) { state.launchAtLogin = on }
    func noteLoginItem(isOn: Bool, version: String) {
        state.launchAtLogin = isOn
        state.loginItemVersion = version
    }
    func setUpdateProblem(_ problem: UpdateProblem?) { state.updateProblem = problem }
    func markChangelogSeen() { state.changelogSeen = Changelog.edition }
    func setScale(_ scale: Int) { state.scale = scale }
    func setHidden(_ hidden: Bool) {
        state.hidden = hidden
        if hidden { cancelFocus() }
    }
    func setResetOnNextLaunch(_ on: Bool) { state.resetOnNextLaunch = on }
    func setUpdateMode(_ mode: UpdateMode) { state.updateMode = mode }
    func setFocusDurationMinutes(_ minutes: Int) {
        state.focusDurationMinutes = SavedState.clampFocusDurationMinutes(minutes)
    }
    func setDancesToMusic(_ on: Bool) { state.dancesToMusic = on }
    func setQuietDuringCalls(_ on: Bool) { state.quietDuringCalls = on }
    func setPlumage(_ plumage: Plumage) { state.plumage = plumage }
    func setSpaceSwitchBehavior(_ behavior: SpaceSwitchBehavior) {
        state.spaceSwitchBehavior = behavior
    }
}

/// Pure formatters for Focus countdown labels across the menubar and open menu.
enum FocusCountdownFormat {
    /// Compact whole-minute badge (`25m`..`1m`, `<1m` in the final minute), matching the
    /// minute shown in `minutesAndSeconds` without ticking every second.
    static func compactMinutes(_ seconds: TimeInterval) -> String {
        let total = max(1, Int(ceil(seconds)))
        if total < 60 { return "<1m" }
        return "\(total / 60)m"
    }

    /// Exact `mm:ss` countdown shown inside the open menu.
    static func minutesAndSeconds(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", minutes, secs)
    }
}

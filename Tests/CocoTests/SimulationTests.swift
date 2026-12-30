import ServiceManagement
import Testing
import Foundation
@testable import Coco

/// XCTest ships with Xcode, which is not installed here; swift-testing ships with the
/// Command Line Tools, so these use `Testing`.
struct SimulationTests {
    let epoch = Date(timeIntervalSince1970: 1_757_000_000)

    func sim(_ mutate: (inout SavedState) -> Void = { _ in }) -> Simulation {
        var state = SavedState.fresh(now: epoch)
        mutate(&state)
        return Simulation(state: state)
    }

    /// A Coco who is out of the egg — which is every state but a first launch, and so
    /// the right starting point for anything about what she will and will not do.
    func hatched(_ mutate: (inout SavedState) -> Void = { _ in }) -> Simulation {
        sim { $0.firstLaunchDone = true; mutate(&$0) }
    }

    func hours(_ n: Double) -> Date { epoch.addingTimeInterval(n * 3600) }

    /// Helper to simulate live ticking one minute at a time for `minutes` minutes.
    func tickMinutes(_ s: Simulation, _ minutes: Int, from start: Date? = nil) {
        let base = start ?? epoch
        for minute in 1...minutes {
            s.advance(to: base.addingTimeInterval(Double(minute) * 60))
        }
    }

    // MARK: - Decay

    @Test func hungerEmptiesInFiveHoursOfLiveTime() {
        let half = sim()
        tickMinutes(half, 150) // 2.5 hours
        #expect(abs(half.needs.hunger - 50) < 0.01)

        let empty = sim()
        tickMinutes(empty, 300) // 5 hours
        #expect(empty.needs.hunger < 0.001)
    }

    @Test func allNeedsFreezeAcrossStandbyOrOfflineGaps() {
        // An offline/standby gap (> notTickingAbove) leaves Hunger, Affection, Energy,
        // and Sleep completely untouched instead of charging catch-up decay or recovery.
        let closed = sim { $0.needs = Needs(hunger: 72, affection: 84, energy: 45) }
        closed.advance(to: hours(10))
        #expect(closed.needs == Needs(hunger: 72, affection: 84, energy: 45))
        #expect(closed.sleep == .awake)

        // Ticking live a minute at a time, Affection falls faster than anything else.
        let watching = sim()
        tickMinutes(watching, 60)
        #expect(abs(watching.needs.affection - 66.67) < 0.5)
    }

    // MARK: - Standby, Shutdown & Pause

    @Test func aLongAbsenceLeavesCocoInHerExactState() {
        let away = sim { $0.needs = Needs(hunger: 60, affection: 55, energy: 40) }
        away.advance(to: hours(72))
        #expect(away.needs == Needs(hunger: 60, affection: 55, energy: 40))
        #expect(away.sleep == .awake)
    }

    @Test func pauseAndResumeFreezeAllStateEvenForShortStandby() {
        // Even a 30-second standby (shorter than `notTickingAbove`) must not decay needs,
        // change sleep, expire focus, or burn through a manual nap or petting window.
        let s = hatched {
            $0.needs = Needs(hunger: 70, affection: 65, energy: 50)
            $0.sleep = .awake
        }
        s.startFocus(at: epoch, minutes: 10)
        _ = s.pet(at: epoch)
        let afterPet = s.needs

        s.pause(at: epoch)
        #expect(s.isPaused)
        // Live calls while paused are ignored completely.
        s.advance(to: epoch.addingTimeInterval(30))
        s.spendFlightEnergy(seconds: 30)
        s.machineWentIdle()
        #expect(s.needs == afterPet)
        #expect(s.sleep == .awake)
        #expect(abs((s.focusRemaining(at: epoch.addingTimeInterval(30)) ?? 0) - 600) < 0.01)

        // Resume after 8 hours of standby: Focus still has the full 10 minutes left,
        // and needs/sleep remain identical.
        let wake = hours(8)
        s.resume(at: wake)
        #expect(!s.isPaused)
        #expect(s.needs == afterPet)
        #expect(s.sleep == .awake)
        #expect(abs((s.focusRemaining(at: wake) ?? 0) - 600) < 0.01)

        // After resuming, live time advances normally again.
        s.advance(to: wake.addingTimeInterval(60))
        #expect(s.needs.hunger < afterPet.hunger)
        #expect(s.needs.affection < afterPet.affection)
        #expect(abs((s.focusRemaining(at: wake.addingTimeInterval(60)) ?? 0) - 540) < 0.01)
    }

    @Test func resumeAfterRelaunchPreservesNeedsSleepAndManualNapDeadline() {
        let s = hatched {
            $0.needs = Needs(hunger: 62, affection: 48, energy: 35)
        }
        s.putToSleep(at: epoch)
        let originalRemaining = s.state.forcedSleepUntil!.timeIntervalSince(epoch)

        // Simulate app quit / Mac powered off for 3 days, then relaunched.
        let relaunch = hours(72)
        s.resumeAfterRelaunch(at: relaunch)
        #expect(s.needs == Needs(hunger: 62, affection: 48, energy: 35))
        #expect(s.sleep == .deep)
        let preservedRemaining = s.state.forcedSleepUntil!.timeIntervalSince(relaunch)
        #expect(abs(preservedRemaining - originalRemaining) < 0.01)
    }

    @Test func backwardsClockChargesNothing() {
        let s = sim(); s.advance(to: hours(-10))
        #expect(s.needs == .full)
    }

    @Test func aTripIntoTheFutureAndBackLeavesNoDeadlineStranded() {
        let s = hatched { $0.needs.energy = 50 }
        while s.pet(at: epoch) == .done {}
        s.putToSleep(at: epoch)
        s.advance(to: hours(24 * 100))
        s.advance(to: epoch.addingTimeInterval(1))
        #expect(s.sleep == .deep)

        // The nap still ends, and the petting window still reopens, in minutes.
        for i in 1...20 { s.advance(to: epoch.addingTimeInterval(1 + Double(i) * 60)) }
        #expect(s.sleep == .awake)
        #expect(s.pet(at: epoch.addingTimeInterval(1201)) == .done)
    }

    @Test func aClockSetBackWhilePausedOrQuitMovesTheNapWithIt() {
        let paused = hatched { $0.needs.energy = 50 }
        paused.putToSleep(at: epoch)
        let length = paused.state.forcedSleepUntil!.timeIntervalSince(epoch)
        paused.pause(at: epoch)
        paused.resume(at: hours(-48))
        #expect(abs(paused.state.forcedSleepUntil!.timeIntervalSince(hours(-48)) - length) < 0.01)

        let quit = hatched { $0.needs.energy = 50 }
        quit.putToSleep(at: epoch)
        quit.resumeAfterRelaunch(at: hours(-48))
        #expect(abs(quit.state.forcedSleepUntil!.timeIntervalSince(hours(-48)) - length) < 0.01)
    }

    @Test func deadlinesAlreadyStrandedInAStateFileAreReleased() {
        let s = hatched {
            $0.sleep = .deep
            $0.needs.energy = 80
            $0.forcedSleepUntil = hours(2000)
            $0.pettingWindowStart = hours(2000)
            $0.pettingGivenInWindow = Simulation.petCapPerHour
        }
        s.advance(to: epoch.addingTimeInterval(1))
        #expect(s.sleep == .awake)
        #expect(s.pet(at: epoch.addingTimeInterval(1)) == .done)
    }

    // MARK: - Mood

    @Test func moodIgnoresEnergySoSheIsNotSadEveryEvening() {
        let s = sim { $0.needs = Needs(hunger: 90, affection: 90, energy: 1) }
        #expect(s.mood == .happy)
    }

    @Test func moodTakesTheWorstNeedNotTheAverage() {
        let s = sim { $0.needs = Needs(hunger: 100, affection: 10, energy: 100) }
        #expect(s.mood == .sad)   // an average would have called this "happy"
    }

    // MARK: - Actions

    @Test func feedingIsRefusedWhenFull() {
        let s = sim()
        #expect(!s.canFeed)
        #expect(s.feed() == .refused(.notHungry))

        // Still full shortly after eating to 100 despite continuous per-tick hunger decay.
        s.advance(to: epoch.addingTimeInterval(60))
        #expect(s.needs.hunger >= Simulation.fullAt && s.needs.hunger < 100)
        #expect(!s.canFeed)
        #expect(s.feed() == .refused(.notHungry))

        // Exact threshold boundary: 98 refuses, just below 98 accepts.
        let atBoundary = sim { $0.needs.hunger = Simulation.fullAt }
        #expect(!atBoundary.canFeed)
        #expect(atBoundary.feed() == .refused(.notHungry))

        let justBelow = sim { $0.needs.hunger = Simulation.fullAt - 0.5 }
        #expect(justBelow.canFeed)
        #expect(justBelow.feed() == .done)
        #expect(justBelow.needs.hunger == 100)
    }

    @Test func hungryBirdCanStartAndCompleteFeeding() {
        let s = sim { $0.needs.hunger = 50 }
        #expect(s.canFeed)
        #expect(s.feed() == .done)
        // One segment of the ten-block bar: a beakful, not a meal.
        #expect(s.needs.hunger == 60)
    }

    /// The last notch of the bar is real food, not a dead zone. An older threshold of
    /// 85 lived on in the click handler long after `feed()` moved to 100, and a click
    /// on a nearly-full bird did nothing at all — no beakful, no refusal.
    @Test func theLastNotchOfTheBarCanStillBeFed() {
        let s = sim { $0.needs.hunger = 88 }
        #expect(s.canFeed)
        #expect(s.feed() == .done)
        #expect(s.needs.hunger == 98)
    }

    @Test func playingIsRefusedWhenTooTired() {
        let s = sim { $0.needs = Needs(hunger: 50, affection: 50, energy: 10) }
        #expect(s.play() == .refused(.tooTired))
    }

    @Test func pettingIsCappedPerHour() {
        let s = sim { $0.needs = Needs(hunger: 50, affection: 0, energy: 50) }
        for _ in 0..<20 { _ = s.pet(at: epoch) }
        #expect(abs(s.needs.affection - Simulation.petCapPerHour) < 0.001)
        #expect(s.pet(at: epoch) == .refused(.pettedEnough))
    }

    @Test func pettingCapResetsAfterAnHour() {
        let s = sim { $0.needs = Needs(hunger: 50, affection: 0, energy: 50) }
        for _ in 0..<20 { _ = s.pet(at: epoch) }
        #expect(s.pet(at: epoch.addingTimeInterval(3601)) == .done)
    }

    // MARK: - Sleep

    @Test func emptyEnergyPutsHerIntoDeepSleep() {
        let s = sim { $0.needs = Needs(hunger: 50, affection: 50, energy: 21) }
        // A minute at a time, as the live tick does. One flat one-hour advance means
        // the app was not running for that hour, and rests her instead of tiring her.
        for minute in 1...15 { s.advance(to: epoch.addingTimeInterval(Double(minute) * 60)) }
        #expect(s.sleep == .deep)
    }

    @Test func aClosedLaptopFreezesEveryNeedAndSleepState() {
        // Left awake with lid shut overnight: needs and sleep state stay frozen so
        // reopening the laptop picks up exactly where you left off.
        let s = sim { $0.needs = Needs(hunger: 80, affection: 80, energy: 80) }
        s.advance(to: hours(10))
        #expect(s.needs == Needs(hunger: 80, affection: 80, energy: 80))
        #expect(s.sleep == .awake)
    }

    @Test func aDozeIsWorthLessThanRealSleep() {
        let dozing = sim { $0.needs.energy = 20 }
        dozing.machineWentIdle()
        let sleeping = sim { $0.sleep = .deep; $0.needs.energy = 20 }
        for minute in 1...10 {
            let at = epoch.addingTimeInterval(Double(minute) * 60)
            dozing.advance(to: at)
            sleeping.advance(to: at)
        }
        #expect(sleeping.needs.energy > dozing.needs.energy + 20)
        // The point of the slower rate: a lunch break must not refill her. If it did
        // she would never fall below the Deep Sleep threshold again, and the sleeping
        // pose, the perching and the startle would only ever happen unobserved.
        #expect(dozing.needs.energy < 26)
    }

    @Test func aHandAskedNapEndsWhenItSaysItDoes() {
        // Tired but above exhaustion, so the nap is about three and a half minutes. On
        // expiry she wakes cleanly even though energy is still below `wakesAbove` (60).
        let s = sim { $0.needs = Needs(hunger: 80, affection: 80, energy: 30) }
        s.putToSleep(at: epoch)
        tickMinutes(s, 1)
        #expect(s.sleep == .deep)
        for minute in 2...7 {
            s.advance(to: epoch.addingTimeInterval(Double(minute) * 60))
        }
        #expect(s.sleep == .awake)
        #expect(s.needs.energy < Simulation.wakesAbove)
    }

    @Test func manualSleepExpiryWhileStillExhaustedContinuesDeepSleepWithoutBounce() {
        // At energy = 0, a manual 5-minute nap recovers ~16.7 energy (still < 20).
        // When `forcedSleepUntil` expires she must stay seamlessly in `.deep` instead of
        // waking up for 1 tick only to immediately collapse again on the next tick.
        let s = sim { $0.needs = Needs(hunger: 80, affection: 80, energy: 0) }
        s.putToSleep(at: epoch)
        for second in 1...302 {
            s.advance(to: epoch.addingTimeInterval(Double(second)))
            #expect(s.sleep == .deep, "must not briefly wake at second \(second) while still exhausted")
        }
        #expect(s.state.forcedSleepUntil == nil)
        #expect(s.needs.energy < Simulation.deepSleepBelow)
    }

    @Test func aDeepSleepLastsMinutesNotAnAfternoon() {
        // The number the human actually experiences: how long she is unreachable for,
        // with Feed and Play both refused. Twenty to sixty at the deep rate.
        let s = sim { $0.sleep = .deep; $0.needs.energy = Simulation.deepSleepBelow }
        for minute in 1...12 { s.advance(to: epoch.addingTimeInterval(Double(minute) * 60)) }
        #expect(s.sleep == .awake)
    }

    @Test func flyingCostsMoreThanSittingStill() {
        let flying = sim(); let perched = sim()
        // Ten minutes, a tenth of a second at a time, as the tick does it.
        for step in 1...6000 {
            let at = epoch.addingTimeInterval(Double(step) / 10)
            flying.advance(to: at);  flying.spendFlightEnergy(seconds: 0.1)
            perched.advance(to: at)
        }
        #expect(flying.needs.energy < perched.needs.energy)
        // Three times the resting drain, so ten minutes aloft costs about thirty.
        let restingLoss = 100 - perched.needs.energy
        let flyingLoss = 100 - flying.needs.energy
        #expect(abs(flyingLoss - restingLoss * Needs.Decay.flyingCostMultiplier) < 0.01)
    }

    @Test func sleepingCocoIsNotChargedForFlyingToHerPerch() {
        // She flies to a window edge with sleep already requested; charging that would
        // fight the recovery the flight exists to reach.
        let s = sim { $0.sleep = .deep; $0.needs.energy = 40 }
        s.spendFlightEnergy(seconds: 600)
        #expect(s.needs.energy == 40)
    }

    @Test func activityEndsANapButNotADeepSleep() {
        let napping = sim()
        napping.machineWentIdle()
        napping.humanReturned()
        #expect(napping.sleep == .awake)

        let deep = sim { $0.sleep = .deep; $0.needs.energy = 5 }
        deep.humanReturned()
        #expect(deep.sleep == .deep)
    }

    @Test func aRestedBirdOnlyNapsBriefly() {
        // Full energy: choosing Sleep is a doze, not a night. Ten seconds, then up.
        let s = sim { $0.needs = Needs(hunger: 80, affection: 80, energy: 100) }
        s.putToSleep(at: epoch)
        s.advance(to: epoch.addingTimeInterval(5))
        #expect(s.sleep == .deep)
        s.advance(to: epoch.addingTimeInterval(20))
        #expect(s.sleep == .awake)
    }

    @Test func aTiredBirdNapsForMinutes() {
        let s = sim { $0.needs = Needs(hunger: 80, affection: 80, energy: 25) }
        s.putToSleep(at: epoch)
        s.advance(to: epoch.addingTimeInterval(60))
        #expect(s.sleep == .deep)
    }

    @Test func draggingHerEndsAHandAskedNapImmediately() {
        let s = sim { $0.needs = Needs(hunger: 80, affection: 80, energy: 25) }
        s.putToSleep(at: epoch)
        s.wakeByDragging()
        s.advance(to: epoch.addingTimeInterval(5))
        #expect(s.sleep == .awake)
    }

    @Test func draggedAwakeWhileExhaustedSheStaysUpForAWhile() {
        let s = sim { $0.sleep = .deep; $0.needs.energy = 5 }
        s.wakeByDragging()
        tickMinutes(s, 4)
        #expect(s.sleep == .awake)
        tickMinutes(s, 2, from: epoch.addingTimeInterval(240))
        #expect(s.sleep == .deep)
    }

    @Test func deepSleepEndsOnceRested() {
        let s = sim { $0.sleep = .deep; $0.needs.energy = 10 }
        tickMinutes(s, 20)
        #expect(s.sleep == .awake)
    }

    // MARK: - Birthday

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    @Test func aLeapDayBirthdayIsCelebratedEveryYear() {
        let s = sim { $0.birthdayMonth = 2; $0.birthdayDay = 29 }
        #expect(s.isBirthday(on: day(2027, 2, 28)))
        #expect(!s.isBirthday(on: day(2027, 3, 1)))
        #expect(s.isBirthday(on: day(2028, 2, 29)))
        #expect(!s.isBirthday(on: day(2028, 2, 28)))
        #expect(s.activeHat(on: day(2027, 2, 28)) == .party)
    }

    @Test func partyStateOverridesASadMood() {
        let starving = Needs(hunger: 5, affection: 5, energy: 80)
        #expect(sim { $0.needs = starving; $0.lastUpdate = day(2026, 9, 14) }.mood == .happy)
        #expect(sim { $0.needs = starving; $0.lastUpdate = day(2026, 9, 15) }.mood == .sad)
    }

    @Test func theBirthdayLastsTheWholeDay() {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 9; comps.day = 14; comps.hour = 10
        let morning = Calendar.current.date(from: comps)!
        comps.hour = 23
        let night = Calendar.current.date(from: comps)!
        comps.day = 15; comps.hour = 10
        let after = Calendar.current.date(from: comps)!

        let s = sim { $0.birthdayMonth = 9; $0.birthdayDay = 14 }
        // No once-a-year latch any more: the birthday is a property of the date, and
        // the letter can be opened as many times as she likes while it lasts.
        #expect(s.isBirthday(on: morning))
        #expect(s.isBirthday(on: night))
        #expect(!s.isBirthday(on: after))
    }

    @Test func theHourlyPettingCapRefusesWithoutSayingSheIsAsleep() {
        // The birthday letter is offered on any stroke EXCEPT one refused because she is
        // asleep, so the two refusals have to stay distinguishable: reaching the cap
        // must not report itself as sleep, or eight clicks on the birthday would put
        // the present out of reach for the rest of the hour.
        let now = Date()
        let s = sim { _ in }
        var outcome = ActionOutcome.done
        for _ in 0..<20 where outcome == .done { outcome = s.pet(at: now) }

        #expect(outcome == .refused(.pettedEnough))
        #expect(outcome != .refused(.asleep))
    }

    @Test func sheCanOnlyBeAskedWhenSheIsThereAndAwake() {
        let now = Date()

        // Awake and on screen: every action is live, including the ones she will refuse.
        // Refusing is something she DOES, and a grey menu item would say it worse.
        let ready = hatched { $0.needs.hunger = 100 }
        #expect(ready.canBeAsked)
        #expect(ready.feed() == .refused(.notHungry))

        // Asleep she cannot turn her head away, so there is nothing to see.
        let sleeping = hatched { $0.sleep = .deep }
        #expect(!sleeping.canBeAsked)

        // Hidden she is not on the screen at all.
        let hidden = hatched { $0.hidden = true }
        #expect(!hidden.canBeAsked)

        // And hiding her mid-session takes the actions with her.
        let visible = hatched { _ in }
        #expect(visible.canBeAsked)
        visible.setHidden(true)
        #expect(!visible.canBeAsked)
        _ = now
    }

    @Test func anEggCannotBeAskedForAnything() {
        // A fresh state is an unhatched one, which is the whole of a first launch.
        let egg = sim { _ in }
        #expect(!egg.canBeAsked)

        // Awake and not hidden — the two old conditions both pass, and it still must
        // not be askable: feeding an egg used to put the bowl on screen for a bird who
        // was not out of it yet.
        #expect(egg.sleep == .awake)
        #expect(!egg.state.hidden)

        // She becomes askable at exactly the moment the hatching hands her over.
        egg.markFirstLaunchDone()
        #expect(egg.canBeAsked)
    }

    @Test func pokingASleepingBirdLeavesHerAsleep() {
        // Clicking her used to wake her before anyone knew whether the gesture was a
        // drag: by the time the click finished she was awake, the petting landed, and
        // hearts came out of a bird who was supposed to be asleep.
        let s = sim { $0.sleep = .deep }
        #expect(s.pet(at: Date()) == .refused(.asleep))
        #expect(s.sleep == .deep)

        // A drag is different, and still wakes her.
        s.wakeByDragging()
        #expect(s.sleep == .awake)
    }

    @Test func aFreshCocoIsReadyForHerBirthdayAndHerEgg() {
        let s = SavedState.fresh()
        // The one setting the whole gift depends on is right before anyone touches it.
        #expect(s.birthdayMonth == 9)
        #expect(s.birthdayDay == 14)
        // And she has not hatched yet, so a reset brings the egg back.
        #expect(!s.firstLaunchDone)
        #expect(s.needs == .full)
        #expect(s.resetOnNextLaunch == nil)
    }

    // MARK: - Persistence

    @Test func startingOverKeepsOnlyTheLoginItem() {
        var used = SavedState.fresh(now: epoch)
        used.firstLaunchDone = true
        used.needs.hunger = 3
        used.launchAtLogin = true
        used.loginItemVersion = "1.2.0"
        used.resetOnNextLaunch = true
        let state = used.startedOver(now: epoch)
        #expect(state.launchAtLogin)
        #expect(state.loginItemVersion == "1.2.0")
        #expect(!state.firstLaunchDone)
        #expect(state.needs == .full)
        #expect(state.resetOnNextLaunch == nil)
    }

    @Test func sheIsOpenedAgainOnlyOnceSheHasQuit() throws {
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["1"]
        try old.run()
        let helper = Process(), output = Pipe()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", Relaunch.script, "test", String(old.processIdentifier),
                            "/Some Folder/Coco.app", "/bin/echo"]
        helper.standardOutput = output
        let start = Date()
        try helper.run()
        old.waitUntilExit()
        helper.waitUntilExit()
        #expect(Date().timeIntervalSince(start) > 0.9)
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(text == "/Some Folder/Coco.app\n")
    }

    @Test func aChoiceThisVersionDoesNotKnowDoesNotCostTheRest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("coco-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(directory: dir)
        var state = SavedState.fresh(now: epoch)
        state.needs.hunger = 33
        state.selectedHat = .wizard
        state.updateMode = .manual
        state.spaceSwitchBehavior = .flyIn
        store.save(state)
        let known = store.load()
        #expect(known.selectedHat == .wizard && known.updateMode == .manual)
        #expect(known.spaceSwitchBehavior == .flyIn && known.plumage == state.plumage)

        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
        for key in ["selectedHat", "updateMode", "spaceSwitchBehavior", "plumage"] { json[key] = "from the future" }
        try JSONSerialization.data(withJSONObject: json).write(to: store.url)
        let loaded = store.load()
        #expect(loaded.needs.hunger == 33)
        #expect(loaded.selectedHat == nil && loaded.updateMode == nil)
        #expect(loaded.spaceSwitchBehavior == nil && loaded.plumage == nil)
    }

    @Test func onlyAnUpdateRegistersTheLoginItemAgain() {
        func again(_ wanted: Bool, _ isNew: Bool, _ status: SMAppService.Status) -> Bool {
            LoginItem.shouldRegisterAgain(wanted: wanted, isNewVersion: isNew, status: status)
        }
        #expect(again(true, true, .notRegistered))
        #expect(again(true, true, .notFound))
        #expect(!again(true, false, .notRegistered), "removed in System Settings")
        #expect(!again(true, true, .requiresApproval), "turned off in System Settings")
        #expect(!again(true, true, .enabled))
        #expect(!again(false, true, .notRegistered))
    }

    @Test func aLoginItemWaitingForApprovalIsStillWanted() {
        #expect(LoginItem.isWanted(true, status: .requiresApproval))
        #expect(!LoginItem.isWanted(false, status: .requiresApproval))
        #expect(!LoginItem.isWanted(true, status: .notRegistered))
        #expect(LoginItem.isWanted(false, status: .enabled))
    }

    @Test func everyUnreadableStateFileIsKept() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("coco-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Store(directory: dir)
        for text in ["first", "second", "third"] {
            try Data(text.utf8).write(to: store.url)
            store.save(store.load(now: epoch))
        }
        func read(_ name: String) throws -> String {
            try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        }
        #expect(try read("state.json.corrupt") == "first")
        #expect(try read("state.json.corrupt-2") == "second")
        #expect(try read("state.json.corrupt-3") == "third")
    }

    @Test func stateSurvivesARoundTrip() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("coco-test-\(UUID().uuidString)")
        let store = Store(directory: dir)
        var state = SavedState.fresh(now: epoch)
        state.needs = Needs(hunger: 42, affection: 17, energy: 88)
        state.birthdayMonth = 9; state.birthdayDay = 14
        store.save(state)
        let loaded = store.load()
        #expect(loaded.needs == state.needs)
        #expect(loaded.birthdayDay == 14)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func aMissingFileStartsHerFreshRatherThanCrashing() {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("coco-absent-\(UUID().uuidString)")
        #expect(Store(directory: dir).load(now: epoch).needs == .full)
    }

    // MARK: - Focus

    @Test func focusStartsTracksRemainingAndCompletesOnce() {
        let s = hatched { $0.focusDurationMinutes = 10 }
        #expect(!s.isFocusing)
        #expect(s.focusDurationMinutes == 10)

        s.startFocus(at: epoch)
        #expect(s.isFocusing)
        #expect(abs((s.focusRemaining(at: epoch) ?? 0) - 600) < 0.01)

        // Advance live one minute at a time up to 9 minutes: still focusing.
        for minute in 1...9 {
            s.advance(to: epoch.addingTimeInterval(Double(minute) * 60))
        }
        #expect(s.isFocusing)
        #expect(abs((s.focusRemaining(at: epoch.addingTimeInterval(540)) ?? 0) - 60) < 0.01)
        #expect(!s.consumeFocusCompletion())

        // Cross the 10-minute mark live: completes and notifies once.
        s.advance(to: epoch.addingTimeInterval(600))
        #expect(!s.isFocusing)
        #expect(s.focusRemaining(at: epoch.addingTimeInterval(600)) == nil)
        #expect(s.consumeFocusCompletion())
        #expect(!s.consumeFocusCompletion())
    }

    @Test func focusPausesAcrossClosedLidAndSilentlyExpiresWhileAsleep() {
        // Closed lid (> notTickingAbove): Focus is frozen and shifted forward rather than lost.
        let away = hatched()
        away.startFocus(at: epoch, minutes: 25)
        away.advance(to: hours(1))
        #expect(away.isFocusing)
        #expect(abs((away.focusRemaining(at: hours(1)) ?? 0) - 1500) < 0.01)
        #expect(!away.consumeFocusCompletion())

        // Expiring naturally while Coco is asleep does not wake her or queue a stale celebration.
        let sleeping = hatched { $0.needs.energy = 20.5 }
        sleeping.startFocus(at: epoch, minutes: 5)
        for minute in 1...5 {
            sleeping.advance(to: epoch.addingTimeInterval(Double(minute) * 60))
        }
        #expect(sleeping.sleep == .deep)
        #expect(!sleeping.isFocusing)
        #expect(!sleeping.consumeFocusCompletion())
    }

    @Test func focusLeavesSleepAndIdleNapRulesIntact() {
        let s = hatched { $0.needs = Needs(hunger: 80, affection: 80, energy: 21) }
        s.startFocus(at: epoch, minutes: 25)

        // Idle nap still works normally during Focus.
        s.machineWentIdle()
        #expect(s.sleep == .nap)
        s.humanReturned()
        #expect(s.sleep == .awake)

        // Deep sleep still triggers naturally when energy drops below threshold.
        for minute in 1...15 {
            s.advance(to: epoch.addingTimeInterval(Double(minute) * 60))
        }
        #expect(s.sleep == .deep)
    }

    @Test func sleepHideAndCancelEndFocusWithoutCelebrating() {
        let cancelled = hatched()
        cancelled.startFocus(at: epoch, minutes: 25)
        cancelled.cancelFocus()
        #expect(!cancelled.isFocusing)
        #expect(!cancelled.consumeFocusCompletion())

        let slept = hatched()
        slept.startFocus(at: epoch, minutes: 25)
        slept.putToSleep(at: epoch)
        #expect(!slept.isFocusing)
        #expect(!slept.consumeFocusCompletion())

        let hidden = hatched()
        hidden.startFocus(at: epoch, minutes: 25)
        hidden.setHidden(true)
        #expect(!hidden.isFocusing)
        #expect(!hidden.consumeFocusCompletion())

        // Cannot start focus while asleep, hidden, or unhatched.
        let egg = sim()
        egg.startFocus(at: epoch)
        #expect(!egg.isFocusing)
    }

    @Test func focusDurationPersistsDefaultsAndClamps() {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("coco-focus-test-\(UUID().uuidString)")
        let store = Store(directory: dir)

        let fresh = SavedState.fresh(now: epoch)
        #expect(fresh.effectiveFocusDurationMinutes == SavedState.defaultFocusDurationMinutes)

        let s = hatched()
        s.setFocusDurationMinutes(45)
        store.save(s.state)
        let loaded = store.load(now: epoch)
        #expect(loaded.focusDurationMinutes == 45)
        #expect(loaded.effectiveFocusDurationMinutes == 45)

        s.setFocusDurationMinutes(0)
        #expect(s.focusDurationMinutes == 1)
        s.setFocusDurationMinutes(999)
        #expect(s.focusDurationMinutes == 180)

        try? FileManager.default.removeItem(at: dir)
    }

    @Test func focusCountdownFormattingForMenubarAndMenu() {
        #expect(FocusCountdownFormat.compactMinutes(1500) == "25m")
        #expect(FocusCountdownFormat.compactMinutes(1499) == "24m")
        #expect(FocusCountdownFormat.compactMinutes(1104) == "18m")
        #expect(FocusCountdownFormat.compactMinutes(119) == "1m")
        #expect(FocusCountdownFormat.compactMinutes(60) == "1m")
        #expect(FocusCountdownFormat.compactMinutes(59) == "<1m")
        #expect(FocusCountdownFormat.compactMinutes(0.2) == "<1m")

        #expect(FocusCountdownFormat.minutesAndSeconds(1500) == "25:00")
        #expect(FocusCountdownFormat.minutesAndSeconds(1104) == "18:24")
        #expect(FocusCountdownFormat.minutesAndSeconds(60) == "1:00")
        #expect(FocusCountdownFormat.minutesAndSeconds(42) == "0:42")
        #expect(FocusCountdownFormat.minutesAndSeconds(0) == "0:00")

        // Expired focus never flashes 0:00 even before the next advance tick.
        let s = hatched()
        s.startFocus(at: epoch, minutes: 5)
        #expect(s.focusRemaining(at: epoch.addingTimeInterval(300)) == nil)
    }

    // MARK: - Seed Catch

    @Test func seedCatchRequiresAwakeAndEnoughEnergy() {
        let tired = hatched { $0.needs.energy = 10 }
        #expect(!tired.canPlaySeedCatch)

        let asleep = hatched { $0.sleep = .deep; $0.needs.energy = 50 }
        #expect(!asleep.canPlaySeedCatch)
        #expect(asleep.rewardSeedCatch(caughtInAir: true) == .refused(.asleep))

        let ready = hatched { $0.needs.energy = 40 }
        #expect(ready.canPlaySeedCatch)
    }

    @Test func seedCatchRewardsAirCatchMoreThanGroundPeck() {
        let air = hatched { $0.needs = Needs(hunger: 50, affection: 50, energy: 80) }
        #expect(air.rewardSeedCatch(caughtInAir: true) == .done)
        #expect(air.needs.hunger == 50 + Simulation.seedAirCatchHunger)
        #expect(air.needs.affection == 50 + Simulation.seedAirCatchAffection)
        #expect(air.needs.energy == 80 - Simulation.seedCatchEnergyCost)

        let ground = hatched { $0.needs = Needs(hunger: 50, affection: 50, energy: 80) }
        #expect(ground.rewardSeedCatch(caughtInAir: false) == .done)
        #expect(ground.needs.hunger == 50 + Simulation.seedGroundPeckHunger)
        #expect(ground.needs.affection == 50 + Simulation.seedGroundPeckAffection)
        #expect(ground.needs.energy == 80 - Simulation.seedCatchEnergyCost * 0.5)
        #expect(air.needs.hunger > ground.needs.hunger)
        #expect(air.needs.affection > ground.needs.affection)

        // Clamps cleanly when already full.
        let full = hatched { $0.needs = Needs(hunger: 98, affection: 95, energy: 50) }
        #expect(full.rewardSeedCatch(caughtInAir: true) == .done)
        #expect(full.needs.hunger == 100)
        #expect(full.needs.affection == 100)
    }

    @Test func spaceSwitchBehaviorDefaultsToStayFixedAndPersistsAcrossStoreRoundTrip() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("coco-space-mode-\(UUID().uuidString)")
        let store = Store(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }

        let s = hatched()
        #expect(s.spaceSwitchBehavior == .stayFixed)
        #expect(s.state.spaceSwitchBehavior == nil)

        s.setSpaceSwitchBehavior(.flyIn)
        #expect(s.spaceSwitchBehavior == .flyIn)
        store.save(s.state)

        let reloaded = Simulation(state: store.load())
        #expect(reloaded.spaceSwitchBehavior == .flyIn)

        reloaded.setSpaceSwitchBehavior(.stayFixed)
        store.save(reloaded.state)
        #expect(store.load().effectiveSpaceSwitchBehavior == .stayFixed)
    }

    @Test func aSignalIsBelievedOnlyOnceItHasLasted() {
        var signal = Sustained(onAfter: 3, offAfter: 2)
        for t in 0..<3 { signal.update(true, at: Double(t)) }
        #expect(!signal.isOn)
        signal.update(false, at: 3)                  // a notification sound, over
        for t in 4..<7 { signal.update(true, at: Double(t)) }
        #expect(!signal.isOn)
        signal.update(true, at: 7)
        #expect(signal.isOn)
        signal.update(false, at: 8)
        #expect(signal.isOn)
        signal.update(false, at: 10)
        #expect(!signal.isOn)

        var prompt = Sustained(onAfter: 0, offAfter: 0)
        prompt.update(true, at: 0)
        #expect(prompt.isOn)
        prompt.update(false, at: 1)
        #expect(!prompt.isOn)
    }

    @Test func musicAndCallReactionsAreOnUntilTurnedOff() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("coco-calls-\(UUID().uuidString)")
        let store = Store(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = hatched()
        #expect(s.state.effectiveQuietDuringCalls)
        #expect(s.state.effectiveDancesToMusic)
        s.setDancesToMusic(false)
        store.save(s.state)
        #expect(!store.load().effectiveDancesToMusic)
        #expect(store.load().effectiveQuietDuringCalls)
        s.setQuietDuringCalls(false)
        store.save(s.state)
        #expect(!store.load().effectiveQuietDuringCalls)
    }
}

import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// Overridden by the saved setting. 2 is Medium: the 64x64 canvas drawn at 128
    /// points. This is the size the recipient meets Coco at, so it is the moderate one.
    /// One size. She is stored at the size she is drawn, so there is nothing to
    /// multiply — and nothing to choose between.
    private static let defaultScale = 1
    private static let awakeHz = 10.0
    /// Higher tick rate during physics-driven mini-games (Seed Catch) so the parabolic
    /// arc and Coco's intercept swoop move smoothly in lockstep.
    private static let activeGameHz = 30.0
    /// Asleep she has nowhere to be, but the Zzz still have to rise smoothly, so the
    /// loop slows rather than stopping. When paused (standby, screen lock, hidden, or
    /// unhatched) the timer is stopped completely.
    private static let asleepHz = 4.0
    /// How long the Mac must sit untouched before Coco takes a nap.
    private static let idleNapSeconds = 15.0 * 60

    /// Active reasons Coco's simulation and behaviour loop are frozen. The loop runs
    /// only when this set is empty, so overlapping events (e.g. lock + display sleep +
    /// system standby) keep her frozen until every reason clears.
    private enum PauseReason: Hashable {
        case unhatched
        case hidden
        case systemSleep
        case screenSleep
        case screenLocked
    }

    private var pauseReasons: Set<PauseReason> = []
    /// Wall-clock time when the simulation last became live, used to prevent stale
    /// pre-sleep/pre-launch system idle counters from immediately triggering an idle nap.
    private var resumedAt: Date?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    private var panel: CocoPanel!
    private var view: SpriteView!
    private var statusItem: NSStatusItem!
    private var timer: Timer?

    private let store = Store()
    private var sim: Simulation!
    private var driver: BehaviourDriver!
    private var sprites: BehaviourDriver.SpriteSet!
    /// As drawn, in green.
    private var moodArt: [Mood: NSImage] = [:]
    /// In the colour she is.
    private var moodIcons: [String: NSImage] = [:]

    private var lastShownMood: Mood?
    private var lastShownFocusBadge: String?
    private var menuIsOpen = false
    private var statusBlock: StatusView!
    private let settings = SettingsWindow()
    private let updater = AppUpdater()
    /// A check, a download or an install is under way.
    private var isUpdating = false
    /// The human is waiting for its outcome, whoever started it.
    private var userAskedForUpdate = false
    private var updateStatus = ""
    private var hideItem: NSMenuItem!
    private var focusItem: NSMenuItem!
    private var hatMenuItem: NSMenuItem!
    private var hatChoiceItems: [(kind: HatKind?, item: NSMenuItem)] = []
    /// The three she can be asked for. Held so the menu can grey them itself.
    private var actionItems: [NSMenuItem] = []
    /// Full strength and faded, for every menu glyph. Held because the menu turns its
    /// own items off and has to fade their icons with them.
    ///
    /// Keyed by glyph name for a light menu and by `name_dark` for a dark one: the art
    /// is the same, the rim is not. See `menuGlyph`.
    private var menuIcons: [String: (lit: NSImage, dim: NSImage)] = [:]
    private let particles = ParticleField()
    private let birthdayLetter = BirthdayLetter()
    private let changelog = Changelog()
    private let hatching = Hatching()
    /// Until she is out of the egg there is no bird to answer: the panel stays off
    /// screen and every action is refused before it starts. Set the moment the hatching
    /// animation hands her over — or immediately, if the art for it is missing.
    private var hasHatched: Bool { sim.state.firstLaunchDone }
    private let interaction = InteractionWindow()
    private var interactionKind: InteractionWindow.Kind?
    private var hoopGame = HoopGame()
    private var seedCatchGame = SeedCatchGame()
    private let windowObserver = WindowObserver()
    private let spaceTracker = SpaceTracker()
    private let systemActivity = SystemActivity()
    private var isDragging = false
    private let fileCatcher = FileCatcher()
    /// How long the cursor has been by her while she has a packet. She waits for a hand that
    /// is coming for it, not for one that is simply resting there.
    private var secondsNearPacket = 0.0
    private var ticks = 0
    private var runningHz = AppDelegate.awakeHz
    private var scale = AppDelegate.defaultScale
    /// Points per canvas pixel: the 1x/2x/3x setting times the base grain.
    private var renderScale: CGFloat { CGFloat(scale) * Canvas.pointsPerPixel }
    /// Points per pixel for the things that are NOT Coco. They are drawn at a coarser
    /// grain than she is on purpose: at one point per pixel they would be specks.
    static let propScale = 3
    /// The hoop gets its own, because it is the one prop she has to fit THROUGH.
    /// At this scale the ring stands 180 points tall with an opening 150 points high,
    /// against a bird 119 tall at full wingspan — room to pass and not much more, which
    /// is the point. One step down again and the opening is shorter than she is.
    ///
    /// A whole number, and it has to be: the asset is stored at the grain the ring was
    /// actually drawn at, so showing it is a plain pixel-doubling. Storing it at some
    /// other grain means resampling by a fraction, and then some drawn blocks land on
    /// one point and their neighbours on two — which is what made it look ragged.
    static let hoopScale = 3
    /// Half the height of the hole through the ring, in points.
    ///
    /// Measured from `hoop.png`: the opening is 50 of the asset's 60 rows. This is what
    /// the game scores against, and it has to be the HOLE rather than the image — most
    /// of the first asset was padding, and sizing the game by the image is what let her
    /// score for passing outside the ring. Re-measure it whenever the ring is redrawn:
    /// a thinner band means a bigger hole, and the number does not follow on its own.
    static var hoopOpening: Double { 50.0 / 2 * Double(hoopScale) }

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let set = loadSprites() else {
            fatalError("sprites missing from Contents/Resources/Sprites — check build-app.sh")
        }
        sprites = set

        // "Start Over" was confirmed in Settings: throw the state away and start again, so the
        // first thing seen is the egg and a bird with full bars. Cleared as it is used,
        // and saved at once — a crash between here and the first autosave must not
        // leave it armed to wipe her again.
        var loaded = store.load()
        if loaded.resetOnNextLaunch == true {
            loaded = loaded.startedOver()
            store.save(loaded)
            NSLog("Coco: state reset on launch")
        }
        let launchNow = Date()
        sim = Simulation(state: loaded)
        // Re-anchor timestamps on launch without charging offline decay or recovery:
        // time while Coco was quit or the Mac was off leaves her state untouched.
        sim.resumeAfterRelaunch(at: launchNow)
        store.save(sim.state)

        scale = Self.defaultScale
        buildPanel()
        buildStatusItem()
        showMood()
        installSystemObservers()

        windowObserver.start()
        spaceTracker.prime()
        syncLaunchAtLogin()
        noteUpdateOutcome()
        configureUpdateSchedule()

        if !hasHatched { pauseReasons.insert(.unhatched) }
        if sim.state.hidden { pauseReasons.insert(.hidden) }
        pauseReasons.formUnion(Self.currentSystemPauseReasons())
        if pauseReasons.isEmpty {
            resumedAt = launchNow
            retime(to: targetTickHz())
        } else {
            sim.pause(at: launchNow)
        }
        startHatchingIfNeeded()

        // Whoever meets her now has nothing to catch up on.
        if !hasHatched {
            sim.markChangelogSeen()
            store.save(sim.state)
        }
        showChangelogIfNeeded()

        // A few seconds in, so that a Coco who falls over at once is not taken for a good one.
        let confirm = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updater.confirmStarted() }
        }
        RunLoop.main.add(confirm, forMode: .common)
    }

    /// Once after an update. Not while she is hidden or nobody can see the screen: it is
    /// asked again when that ends. Only closing the card counts as having read it.
    private func showChangelogIfNeeded() {
        guard pauseReasons.isEmpty, !changelog.isOnScreen, Changelog.isNews(for: sim.state) else { return }
        changelog.show(on: currentVisibleFrame()) { [weak self] in
            guard let self else { return }
            self.sim.markChangelogSeen()
            self.store.save(self.sim.state)
        }
    }

    /// Lock and display sleep are otherwise learned only from notifications, and one that
    /// was posted before launch never arrives: an update installed on a locked Mac left
    /// her running all night. The observers are already in place when this is asked, so
    /// the matching unlock or wake is not missed.
    private static func currentSystemPauseReasons() -> Set<PauseReason> {
        var reasons: Set<PauseReason> = []
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { reasons.insert(.screenLocked) }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { reasons.insert(.screenSleep) }
        return reasons
    }

    /// Opening Coco again while she is running. When the menu bar is full macOS drops her
    /// icon, and this is then the only way left to undo Hide Coco.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if hasHatched, sim.state.hidden { toggleHidden() }
        return false
    }

    /// A display was plugged in, unplugged, rearranged or resized. Runs while paused too:
    /// undocking a closed laptop is exactly that case.
    private func returnToScreenIfLost() {
        guard hasHatched, let screen = currentScreen() else { return }
        windowObserver.markDirty(environmentChanged: true)
        driver.availablePerches = windowObserver.refreshIfNeeded(now: Date(), mode: .activePerch)
        guard driver.returnToScreen(Self.habitat(of: screen)) else { return }
        view.sprite = driver.frame
        view.facingRight = driver.facingRight
        panel.setFrameOrigin(driver.displayPosition)
    }

    private func installSystemObservers() {
        workspaceObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.returnToScreenIfLost() }
        })
        let ws = NSWorkspace.shared.notificationCenter
        // When the human switches Spaces, Coco stays behind on the departing desktop
        // rather than popping abruptly via `.canJoinAllSpaces`. Once the new Space
        // settles, bring her across: flying in from the screen edge when awake, or
        // fading in quietly when asleep or focusing.
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleActiveSpaceDidChange()
            }
        })
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.addPauseReason(.systemSleep) }
        })
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.removePauseReason(.systemSleep) }
        })
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.addPauseReason(.screenSleep) }
        })
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.removePauseReason(.screenSleep) }
        })

        let dnc = DistributedNotificationCenter.default()
        distributedObservers.append(dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.addPauseReason(.screenLocked) }
        })
        distributedObservers.append(dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.removePauseReason(.screenLocked) }
        })
    }

    private func addPauseReason(_ reason: PauseReason) {
        fileCatcher.hide()
        let wasPaused = !pauseReasons.isEmpty
        pauseReasons.insert(reason)
        guard !wasPaused else { return }
        let now = Date()
        interaction.finish()
        sim.pause(at: now)
        store.save(sim.state)
        timer?.invalidate()
        timer = nil
    }

    private func removePauseReason(_ reason: PauseReason) {
        guard pauseReasons.remove(reason) != nil else { return }
        guard pauseReasons.isEmpty else { return }
        let now = Date()
        sim.resume(at: now)
        resumedAt = now
        store.save(sim.state)
        updateFocusDisplay(now: now)
        showMood()
        retime(to: targetTickHz())
        // A Space change that arrived while she was paused was ignored. A panel that is
        // not on screen at all is about to be shown by whoever cleared the reason.
        if sim.spaceSwitchBehavior == .flyIn, panel.isVisible, !panel.isOnActiveSpace {
            handleActiveSpaceDidChange()
        }
        showChangelogIfNeeded()
    }

    private func targetTickHz() -> Double {
        if driver.behaviour == .sleeping { return Self.asleepHz }
        if interactionKind == .seedCatch { return Self.activeGameHz }
        return Self.awakeHz
    }

    /// The very first launch: she is not on the screen yet, she is in an egg.
    ///
    /// The panel is ordered out for the duration, so there is no second Coco standing
    /// about while the first one is still hatching.
    private func startHatchingIfNeeded() {
        guard !hasHatched else { return }
        let screen = currentVisibleFrame()
        panel.orderOut(nil)
        hatching.onHatched = { [weak self] bird in
            guard let self else { return }
            // She takes over exactly where the animation left her standing.
            self.driver.land(on: bird)
            self.panel.setFrameOrigin(self.driver.displayPosition)
            // Draw her into the panel BEFORE it is ordered in. The loop that would
            // otherwise put the first frame there does not start until the line below,
            // and a panel shown empty is a blink of nothing where she should be.
            self.view.sprite = self.driver.frame
            self.view.facingRight = self.driver.facingRight
            self.view.display()
            self.sim.markFirstLaunchDone()
            self.showPlumage()
            self.removePauseReason(.unhatched)
            self.store.save(self.sim.state)
            if !self.sim.state.hidden { self.showPanelForCurrentSpaceMode() }
        }
        hatching.plumage = sim.state.effectivePlumage
        hatching.offer(on: screen, scale: Double(renderScale))
    }

    private func loadSprites() -> BehaviourDriver.SpriteSet? {
        func load(_ name: String) -> Sprite? { Sprite(named: name) }
        func sequence(_ stem: String, _ count: Int) -> [Sprite]? {
            let frames = (0..<count).compactMap { load("\(stem)_\($0)") }
            return frames.count == count ? frames : nil
        }
        guard let idle = load("idle"), let sad = load("sad"),
              let blink = sequence("blink", 4), let petted = sequence("petted", 4),
              let walk = sequence("walk", 4),
              let fly = sequence("fly", 4), let peck = sequence("peck", 8),
              let struggle = sequence("struggle", 8)
        else { return nil }

        // Optional window-perching, falling & wary sprites (degrade gracefully if absent).
        // Perched idle & blink intentionally use the classic idle/blink sprites.
        let perchLand = sequence("perch_land", 4) ?? []
        let perchPreen = sequence("perch_preen", 4) ?? []
        let perchNibble = sequence("perch_nibble", 4) ?? []
        let perchTakeoff = sequence("perch_takeoff", 3) ?? []
        let fall = sequence("fall", 8) ?? sequence("fall", 4) ?? []
        let wary = sequence("wary", 4) ?? []
        let stretch = sequence("stretch", 4) ?? []
        let fluff = sequence("fluff", 4) ?? []
        let headbob = sequence("headbob", 4) ?? []
        let airCatch = sequence("air_catch", 4) ?? []
        let tired = sequence("tired", 6) ?? []
        let full = sequence("full", 6) ?? []

        // Dynamic hat wardrobe (`Assets/Hats/hat-anchors.json` + hat PNGs). Only fall back
        // to legacy baked `*_hat.png` twins if the dynamic wardrobe is absent.
        let hats = HatWardrobe.loadFromBundle()
        var hatted: [String: Sprite] = [:]
        if hats == nil {
            let allFrames: [Sprite] = [idle, sad]
                + blink + petted + walk + fly + peck + struggle
                + perchLand + perchPreen + perchNibble + perchTakeoff + fall + wary
                + stretch + fluff + headbob + airCatch + tired + full
            for frame in allFrames {
                if hatted[frame.name] == nil, let worn = load("\(frame.name)_hat") {
                    hatted[frame.name] = worn
                }
            }
        }
        return .init(idle: idle, sad: sad, blink: blink, petted: petted,
                     walk: walk, fly: fly, peck: peck, struggle: struggle,
                     perchIdle: nil, perchBlink: [],
                     perchLand: perchLand, perchPreen: perchPreen,
                     perchNibble: perchNibble,
                     perchTakeoff: perchTakeoff, fall: fall, wary: wary,
                     stretch: stretch, fluff: fluff, headbob: headbob,
                     airCatch: airCatch, tired: tired, full: full,
                     hatted: hatted, hats: hats)
    }

    private var keepPosition: CGPoint?

    private func buildPanel() {
        panel = CocoPanel(scale: renderScale)
        view = SpriteView(frame: panel.contentLayoutRect)
        view.autoresizingMask = [.width, .height]
        view.scale = renderScale
        view.onPress = { [weak self] in self?.beginDrag() }
        view.onDragTo = { [weak self] location in self?.dragTo(location) }
        view.onRelease = { [weak self] wasClick in self?.endDrag(wasClick: wasClick) }
        fileCatcher.canTake = { [weak self] in self?.canTakeFiles ?? false }
        fileCatcher.onFiles = { [weak self] files in self?.take(files) }
        fileCatcher.onReturn = { [weak self] in self?.view.cameBack = true }
        view.filesToHandOver = { [weak self] in self?.filesToHandOver() ?? [] }
        view.onPacketClick = { [weak self] in self?.showPacket() }
        // She forgets about the files, which stay where they are.
        view.onPacketDismissed = { [weak self] in self?.setPacket(nil) }
        view.onHandedOver = { [weak self] taken in self?.handedOver(taken) }
        panel.contentView = view

        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? lastVisibleFrame
        let start = keepPosition ?? CGPoint(x: screen.maxX - panel.frame.width - 60,
                                            y: screen.minY + 10)
        driver = BehaviourDriver(sim: sim, sprites: sprites,
                                 canvasSize: panel.frame.size, scale: Double(renderScale), start: start)
        driver.isCarrying = sim.packet != nil
        driver.onWaryAlert = { [weak self] in
            guard let self else { return }
            self.particles.emit(.wary, at: self.emissionPoint)
        }
        driver.onChirp = { [weak self] in
            guard let self else { return }
            self.particles.stagger(.note, count: Int.random(in: 1...2), at: self.emissionPoint)
        }
        driver.onDance = { [weak self] in
            guard let self else { return }
            self.particles.stagger(.note, count: Int.random(in: 1...2), at: self.emissionPoint)
        }
        driver.onDrowsyZzz = { [weak self] in
            guard let self else { return }
            self.particles.emit(.zzz, at: self.emissionPoint, drift: Double(ParticleField.pip))
        }
        driver.onFluff = { [weak self] in
            guard let self else { return }
            self.particles.burst(.feather, count: Int.random(in: 2...3), across: self.driver.fluffSource)
        }
        driver.onNibble = { [weak self] in
            guard let self else { return }
            self.particles.sprayChips(at: self.driver.nibbleSource,
                                      facingRight: self.driver.facingRight)
        }
        driver.onFocusCelebration = { [weak self] in
            guard let self else { return }
            self.particles.stagger(.note, count: 4, at: self.emissionPoint)
        }
        panel.setFrameOrigin(driver.displayPosition)
        if hasHatched, !sim.state.hidden { showPanelForCurrentSpaceMode() }
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.imagePosition = .imageLeading
        // Our own PNGs, never SF Symbols: a symbol name newer than macOS 15 returns nil
        // on the target machine and the icon silently disappears.
        //
        // Colour, not template: macOS must NOT recolour these. They ship at 44x44 and
        // are declared as 22x22 points, so a Retina bar draws each source pixel as a
        // crisp 2x2 block instead of smoothing the upscale.
        for mood in Mood.allCases {
            guard let url = Bundle.main.url(forResource: "mood_\(mood.rawValue)",
                                            withExtension: "png", subdirectory: "Menubar"),
                  let image = NSImage(contentsOf: url) else { continue }
            image.isTemplate = false
            image.size = NSSize(width: 22, height: 22)
            moodArt[mood] = image
        }
        showPlumage()

        var needIcons: [String: NSImage] = [:]
        var needIconsDark: [String: NSImage] = [:]
        for need in ["hunger", "affection", "energy"] {
            for suffix in ["", "_dark"] {
                guard let url = Bundle.main.url(forResource: "need_\(need)\(suffix)",
                                                withExtension: "png", subdirectory: "UI"),
                      let image = NSImage(contentsOf: url) else { continue }
                image.size = NSSize(width: 18, height: 18)
                if suffix.isEmpty { needIcons[need] = image } else { needIconsDark[need] = image }
            }
        }
        statusBlock = StatusView(icons: needIcons, darkIcons: needIconsDark)

        // The menu's own glyphs, at the 16 points a menu item draws an image at. Drawn
        // on a 16 grid and shipped doubled, so a Retina menu lands one art pixel on
        // exactly four of its own.
        //
        // Both rims are loaded up front, light and dark. Which one an item shows is
        // decided when the menu opens, because that is the only moment the appearance
        // is known to be current.
        for glyph in ["feed", "play", "seed_catch", "sleep", "focus", "hide", "show"] {
            for suffix in ["", "_dark"] {
                guard let url = Bundle.main.url(forResource: "menu_\(glyph)\(suffix)",
                                                withExtension: "png", subdirectory: "UI"),
                      let image = NSImage(contentsOf: url) else { continue }
                image.isTemplate = false
                image.size = NSSize(width: 16, height: 16)
                menuIcons[glyph + suffix] = (image, faded(image))
            }
        }

        let menu = NSMenu()
        menu.delegate = self
        let blockItem = NSMenuItem()
        blockItem.view = statusBlock
        menu.addItem(blockItem)
        menu.addItem(.separator())
        // Enabled by hand rather than by AppKit's automatic validation. That route
        // needs `validateMenuItem` visible to the Objective-C runtime, which a plain
        // Swift method is not — it compiled, it was never called, and the items stayed
        // live. Setting them here is one line longer and cannot silently stop working.
        menu.autoenablesItems = false
        actionItems = [action("Feed", #selector(feed), icon: "feed"),
                       action("Play", #selector(playWith), icon: "play"),
                       action("Toss Berry", #selector(tossSeed), icon: "seed_catch"),
                       action("Sleep", #selector(sleepNow), icon: "sleep")]
        actionItems.forEach(menu.addItem)
        focusItem = action("Focus \(sim.focusDurationMinutes) min",
                           #selector(toggleFocus), icon: "focus")
        menu.addItem(focusItem)

        hatMenuItem = buildHatMenuItem()
        menu.addItem(hatMenuItem)

        menu.addItem(.separator())
        hideItem = action("Hide Coco", #selector(toggleHidden), icon: "hide")
        menu.addItem(hideItem)
        menu.addItem(action("Settings…", #selector(openSettings)))
        menu.addItem(.separator())
        menu.addItem(action("Quit Coco", #selector(quit), key: "q"))
        statusItem.menu = menu

        settings.onChange = { [weak self] month, day, scale, updateMode, focusMinutes, spaceSwitchBehavior, dancesToMusic, quietDuringCalls, plumage in
            self?.applySettings(month: month, day: day,
                                scale: scale,
                                updateMode: updateMode,
                                focusDurationMinutes: focusMinutes,
                                spaceSwitchBehavior: spaceSwitchBehavior,
                                dancesToMusic: dancesToMusic,
                                quietDuringCalls: quietDuringCalls,
                                plumage: plumage)
        }
        settings.onLaunchAtLoginChange = { [weak self] wanted in
            guard let self else { return }
            self.sim.setLaunchAtLogin(wanted)
            self.store.save(self.sim.state)
        }
        settings.onStartOver = { [weak self] in self?.startOver() }
        settings.onCheckForUpdates = { [weak self] in
            self?.checkForUpdates(userInitiated: true)
        }
    }

    private func action(_ title: String, _ selector: Selector, key: String = "",
                        icon: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        // Only the things she does carry a glyph. Settings and Quit are the app's, not
        // hers, and giving those a pixel icon too would say they are the same kind of
        // thing as feeding her.
        if let icon { item.image = menuGlyph(icon, lit: true) }
        return item
    }

    /// A menu glyph in the rim that suits the menu it is about to be drawn in.
    ///
    /// The near-black rim these are drawn with is what gives them their weight on a
    /// light menu, and on a dark one it IS the background: the outer ring of every
    /// glyph disappears and the shape that is left is not the one that was drawn — the
    /// hoop came out a flat-topped hexagon, the Z lost the top and bottom of its bars.
    /// The dark menu gets the same art with a rim light enough to survive it.
    ///
    /// Asked at draw time rather than cached: the appearance can change under a running
    /// app, and a menu that opens after that has to answer for the appearance it is
    /// opening in.
    private func menuGlyph(_ name: String, lit: Bool) -> NSImage? {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // The light rim is the fallback rather than nothing at all: an item with a
        // hard-to-see glyph still reads, an item with no glyph looks like a different
        // kind of item.
        guard let icons = menuIcons[dark ? name + "_dark" : name] ?? menuIcons[name] else {
            return nil
        }
        return lit ? icons.lit : icons.dim
    }

    /// A faded copy, for an item that is switched off.
    ///
    /// AppKit dims a TEMPLATE image on a disabled item by recolouring it, and these are
    /// colour images on purpose — so the glyph stayed bright beside grey text, which
    /// reads as an item that is still live.
    private func faded(_ image: NSImage) -> NSImage {
        let copy = NSImage(size: image.size, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .none
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.3)
            return true
        }
        copy.isTemplate = false
        return copy
    }

    // MARK: - Menu

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        let now = Date()
        interaction.finish()
        statusBlock.moodImage = moodIcons[sim.mood.rawValue]
        statusBlock.needs = sim.needs
        statusBlock.moodLabel = describe(sim.mood)
        statusBlock.needsDisplay = true
        hideItem.title = sim.state.hidden ? "Show Coco" : "Hide Coco"
        // The eye says which way the item goes: struck through to put her away, open to
        // bring her back.
        hideItem.image = menuGlyph(sim.state.hidden ? "show" : "hide", lit: hasHatched)
        // There is nothing to put away while she is still in the egg, and bringing her
        // back would stand a second Coco next to it.
        hideItem.isEnabled = hasHatched
        // Still in the egg she has not arrived; hidden she is not on screen; asleep she
        // cannot react. In none of the three is there a Coco to turn her head away, so
        // the items say so instead.
        let live = sim.canBeAsked
        for (item, glyph) in zip(actionItems, ["feed", "play", "seed_catch", "sleep"]) {
            item.isEnabled = live
            item.image = menuGlyph(glyph, lit: live)
        }
        updateFocusMenuItem(now: now)
        updateHatMenu(now: now)
    }

    private func buildHatMenuItem() -> NSMenuItem {
        let parent = NSMenuItem(title: "Hat", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        hatChoiceItems = []

        let noneItem = NSMenuItem(title: "None", action: #selector(chooseHat(_:)), keyEquivalent: "")
        noneItem.target = self
        noneItem.representedObject = nil
        submenu.addItem(noneItem)
        hatChoiceItems.append((nil, noneItem))

        submenu.addItem(.separator())

        for kind in HatKind.allCases {
            let item = NSMenuItem(title: kind.displayName,
                                  action: #selector(chooseHat(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            item.image = sprites.hats?.menuIcon(for: kind)
            submenu.addItem(item)
            hatChoiceItems.append((kind, item))
        }

        parent.submenu = submenu
        if let icon = sprites.hats?.menuIcon(for: .party) {
            parent.image = icon
        }
        return parent
    }

    private func updateHatMenu(now: Date) {
        let active = sim.activeHat(on: now)
        let isAuto = sim.isWearingAutomaticHat(on: now)
        hatMenuItem.isEnabled = hasHatched
        if let baseIcon = sprites.hats?.menuIcon(for: active ?? .party) {
            hatMenuItem.image = (hasHatched && active != nil) ? baseIcon : faded(baseIcon)
        }
        for (kind, item) in hatChoiceItems {
            item.isEnabled = hasHatched
            item.state = (kind == active) ? .on : .off
            if let kind {
                item.title = (kind == active && isAuto)
                    ? "\(kind.displayName) (Auto)"
                    : kind.displayName
            }
        }
    }

    @objc private func chooseHat(_ sender: NSMenuItem) {
        let chosen = (sender.representedObject as? String).flatMap(HatKind.init(rawValue:))
        sim.selectHat(chosen, at: Date())
        store.save(sim.state)
        view.sprite = driver.frame
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
    }

    private func updateFocusMenuItem(now: Date) {
        let title: String
        let enabled: Bool
        if let remaining = sim.focusRemaining(at: now) {
            title = "Stop Focus (\(FocusCountdownFormat.minutesAndSeconds(remaining)))"
            enabled = true
        } else {
            title = "Focus \(sim.focusDurationMinutes) min"
            enabled = sim.canBeAsked
        }
        if focusItem.title != title { focusItem.title = title }
        if focusItem.isEnabled != enabled { focusItem.isEnabled = enabled }
        focusItem.image = menuGlyph("focus", lit: enabled)
    }

    private func updateFocusDisplay(now: Date) {
        let badge = sim.focusRemaining(at: now).map(FocusCountdownFormat.compactMinutes)
        if badge != lastShownFocusBadge {
            lastShownFocusBadge = badge
            if let badge {
                statusItem.button?.attributedTitle = NSAttributedString(
                    string: " \(badge)",
                    attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)]
                )
                statusItem.length = NSStatusItem.variableLength
            } else {
                statusItem.button?.attributedTitle = NSAttributedString()
                statusItem.length = NSStatusItem.squareLength
            }
        }
        if menuIsOpen {
            updateFocusMenuItem(now: now)
        }
    }

    private func stopFocusUI(at now: Date) {
        driver.cancelFocus(now: now)
        updateFocusDisplay(now: now)
    }

    private func describe(_ mood: Mood) -> String {
        switch mood {
        case .happy:   return "Coco is happy"
        case .content: return "Coco is content"
        case .meh:     return "Coco could use some attention"
        case .sad:     return "Coco is sad"
        }
    }

    @objc private func feed() { startInteraction(.food) }
    @objc private func playWith() { startInteraction(.hoop) }
    @objc private func tossSeed() { startInteraction(.seedCatch) }

    private func startInteraction(_ kind: InteractionWindow.Kind) {
        interaction.finish()
        guard sim.canBeAsked else { return }
        if kind == .food, !sim.canFeed {
            driver.refuse(.notHungry)
            return
        }
        if kind == .hoop, sim.needs.energy < 15 { driver.refuse(.tooTired); return }
        if kind == .seedCatch, !sim.canPlaySeedCatch { driver.refuse(.tooTired); return }
        interactionKind = kind
        pointerReachedScreen = false
        hoopGame = HoopGame()
        seedCatchGame = SeedCatchGame()
        driver.isWatchingForToss = (kind == .seedCatch)
        interaction.onClick = { [weak self] in
            guard let self else { return }
            if self.interactionKind == .seedCatch {
                let screen = self.currentVisibleFrame()
                if let origin = self.seedCatchGame.toss(from: NSEvent.mouseLocation,
                                                        bird: self.driver.bodyCentre,
                                                        in: screen) {
                    self.interaction.setFollowingMouse(false, showsCounter: false)
                    self.interaction.setProjectilePosition(origin)
                }
                return
            }
            // Only how close the click landed is decided here. Whether she is too full
            // to eat is `feed()`'s call, and its answer is a refusal she performs — a
            // second copy of the threshold sat here, left at the old 85, and swallowed
            // every click in the last fifteen points of the bar without a sign.
            guard self.interactionKind == .food,
                  hypot(self.driver.bodyCentre.x - NSEvent.mouseLocation.x,
                        self.driver.bodyCentre.y - NSEvent.mouseLocation.y)
                        < BehaviourDriver.personalSpace else { return }
            self.interaction.finish()
            let outcome = self.sim.feed()
            self.perform(outcome, celebrateWith: .seed, count: 4,
                         reacting: { self.driver.eat() })
            if outcome == .done {
                self.driver.welcomeCursor()
            }
            self.store.save(self.sim.state)
        }
        interaction.onEnd = { [weak self] completed in
            guard let self else { return }
            let endedKind = self.interactionKind
            let earned = completed && endedKind == .hoop && self.hoopGame.passes > 0
            self.interactionKind = nil
            self.driver.isWatchingForToss = false
            self.driver.interactionTarget = nil
            self.driver.interactionStyle = .waitBeside
            self.driver.settle(screen: self.currentHabitat())
            if earned {
                self.perform(self.sim.play(), celebrateWith: .note, count: 4,
                             reacting: { self.driver.celebrate() })
                self.store.save(self.sim.state)
            }
        }
        interaction.show(kind, seconds: 20,
                         scale: kind == .hoop ? Self.hoopScale : Self.propScale)
        panel.ignoresMouseEvents = true
        if kind == .seedCatch {
            interaction.passes = 0
            retime(to: Self.activeGameHz)
        }
    }

    /// Set once the pointer has been on Coco's screen during this interaction. Her menu can
    /// be opened from another display's menu bar, and leaving her screen only means
    /// something after having been on it.
    private var pointerReachedScreen = false

    private func updateInteraction(dt: Double, screen: NSRect) {
        guard let kind = interactionKind else { return }
        guard sim.sleep == .awake else {
            interaction.finish()
            return
        }
        if kind == .seedCatch {
            // Unlike Food/Hoop, Toss Berry relies on its 20s inactivity timeout, Escape,
            // and menu/drag/sleep cancellation rather than aborting if the pointer dips
            // briefly onto the Dock or menubar between throws.
            updateSeedCatch(dt: dt, screen: screen)
            return
        }
        guard screen.contains(NSEvent.mouseLocation) else {
            // Not there yet: the interaction's own timeout ends it if it never arrives.
            if pointerReachedScreen { interaction.finish() }
            return
        }
        pointerReachedScreen = true
        let mouse = NSEvent.mouseLocation
        if kind == .hoop {
            // The hoop is a moving target: she keeps chasing it for as long as it is up.
            driver.interactionStyle = .chase
            // The hoop is drawn at prop scale, so the game has to measure in the same
            // units. Handing it Coco's scale — now 1 — made the opening it looked for
            // half the size of the one on screen, and she kept missing a ring she was
            // visibly flying through.
            // Aim her drawn body at the ring rather than the point `bodyCentre` reports,
            // which in flight sits a little below it. A constant, so arriving does not
            // move the target — making it depend on whether she is flying was tried,
            // and it shifted the target out from under her at the moment she landed.
            let aim = CGPoint(x: mouse.x, y: mouse.y - driver.flightAimOffset)
            driver.interactionTarget = hoopGame.target(bird: driver.bodyCentre, hoop: aim,
                                                       opening: Self.hoopOpening,
                                                       reach: driver.reachableCentreX(in: screen))
            interaction.passes = hoopGame.passes
            if hoopGame.passes >= 3 { interaction.finish(completed: true) }
            return
        }
        // Fly over, stop beside the food rather than directly below the pointer, and
        // then wait: the hand is supposed to come to her from here.
        driver.interactionStyle = .waitBeside
        let side = driver.bodyCentre.x < mouse.x ? -1.0 : 1.0
        driver.interactionTarget = CGPoint(x: mouse.x + side * 65, y: mouse.y)
    }

    private func updateSeedCatch(dt: Double, screen: NSRect) {
        let reach = driver.reachableCentreX(in: screen)
        let events = seedCatchGame.step(dt: dt,
                                        bird: driver.bodyCentre,
                                        birdFootY: Double(driver.position.y),
                                        floorFootY: driver.floorY(in: screen),
                                        reach: reach,
                                        flightAimOffset: driver.flightAimOffset,
                                        in: screen)
        for event in events {
            switch event {
            case .caughtInAir:
                interaction.hideProjectile()
                driver.interactionTarget = nil
                driver.celebrateAirCatch()
                if sim.rewardSeedCatch(caughtInAir: true) == .done {
                    particles.emit(.heart, at: emissionPoint, drift: -14)
                    particles.emit(.note, at: emissionPoint, drift: 14)
                    particles.stagger(.note, count: 1, at: emissionPoint)
                    showMood()
                    store.save(sim.state)
                }
            case .landedOnFloor:
                break
            case .startedPecking(let seedX):
                driver.interactionTarget = nil
                driver.snapToFloor(in: screen)
                driver.face(toward: seedX)
                driver.eat()
            case .consumedOnGround:
                interaction.hideProjectile()
                if sim.rewardSeedCatch(caughtInAir: false) == .done {
                    particles.stagger(.seed, count: 3, at: emissionPoint)
                    showMood()
                    store.save(sim.state)
                }
            case .readyForNextAim:
                interaction.passes = seedCatchGame.seedsResolved
                interaction.setFollowingMouse(true, showsCounter: true)
                interaction.refreshTimeout(seconds: 20)
            case .sessionFinished:
                interaction.passes = seedCatchGame.seedsResolved
                interaction.finish(completed: true)
                return
            }
        }

        if let seedPos = seedCatchGame.visibleSeedPosition {
            interaction.setProjectilePosition(seedPos)
        }
        if let target = seedCatchGame.aimTarget(bird: driver.bodyCentre,
                                                reach: reach,
                                                flightAimOffset: driver.flightAimOffset,
                                                in: screen) {
            if case .inFlight = seedCatchGame.phase {
                driver.interactionStyle = .chaseFast
            } else {
                driver.interactionStyle = .chase
            }
            driver.interactionTarget = target
        } else {
            driver.interactionTarget = nil
        }
    }

    @objc private func sleepNow() {
        interaction.finish()
        guard sim.canBeAsked else { return }
        let now = Date()
        sim.putToSleep(at: now)
        stopFocusUI(at: now)
        particles.clear()
        showMood()
    }

    @objc private func toggleFocus() {
        let now = Date()
        if sim.isFocusing {
            sim.cancelFocus()
            stopFocusUI(at: now)
            return
        }
        interaction.finish()
        guard sim.canBeAsked else { return }
        windowObserver.markDirty()
        driver.availablePerches = windowObserver.refreshIfNeeded(now: now, mode: .activePerch)
        sim.startFocus(at: now)
        driver.beginFocus(now: now, in: currentHabitat())
        updateFocusDisplay(now: now)
    }

    /// A refusal is shown on Coco herself, not by grey text in a menu.
    ///
    /// `reacting` is what she DOES when it worked. It used to be `faceTheHuman` for
    /// every action, which is right for finishing a game and wrong for eating: taking
    /// food and then looking up at you is a bird that has been handed something, not
    /// one that has eaten it.
    private func perform(_ outcome: ActionOutcome,
                         celebrateWith kind: ParticleField.Kind, count: Int,
                         reacting: () -> Void) {
        switch outcome {
        case .done:
            reacting()
            particles.stagger(kind, count: count, at: emissionPoint)
            showMood()
        case .refused(let reason):
            driver.refuse(reason)
        }
    }

    @objc private func toggleHidden() {
        guard hasHatched else { return }
        interaction.finish()
        birthdayLetter.dismissInvitation()
        birthdayLetter.close()
        changelog.hide()
        sim.setHidden(!sim.state.hidden)
        if sim.state.hidden {
            stopFocusUI(at: Date())
            addPauseReason(.hidden)
            panel.detachFromOverlay()
            panel.orderOut(nil)
        } else {
            removePauseReason(.hidden)
            showPanelForCurrentSpaceMode()
        }
        store.save(sim.state)
    }

    @objc private func openSettings() {
        interaction.finish()
        showUpdateProblem()
        settings.show(month: sim.state.birthdayMonth, day: sim.state.birthdayDay,
                      launchAtLogin: sim.state.launchAtLogin,
                      scale: scale,
                      updateMode: sim.state.effectiveUpdateMode,
                      focusDurationMinutes: sim.focusDurationMinutes,
                      spaceSwitchBehavior: sim.spaceSwitchBehavior,
                      dancesToMusic: sim.state.effectiveDancesToMusic,
                      quietDuringCalls: sim.state.effectiveQuietDuringCalls,
                      plumage: sim.state.effectivePlumage, hasHatched: hasHatched,
                      version: updater.currentVersion.description)
    }

    private func applySettings(month: Int?, day: Int?,
                               scale newScale: Int,
                               updateMode: UpdateMode, focusDurationMinutes: Int,
                               spaceSwitchBehavior: SpaceSwitchBehavior,
                               dancesToMusic: Bool, quietDuringCalls: Bool,
                               plumage: Plumage) {
        sim.setBirthday(month: month, day: day)
        sim.setFocusDurationMinutes(focusDurationMinutes)
        sim.setDancesToMusic(dancesToMusic)
        sim.setQuietDuringCalls(quietDuringCalls)
        if sim.state.effectivePlumage != plumage {
            sim.setPlumage(plumage)
            showPlumage()
            // The loop compares names, which are the same in every colour, and is stopped
            // while she is paused.
            view.sprite = driver.frame
        }
        let modeChanged = sim.state.effectiveUpdateMode != updateMode
        sim.setUpdateMode(updateMode)
        if modeChanged { configureUpdateSchedule() }
        let spaceModeChanged = sim.spaceSwitchBehavior != spaceSwitchBehavior
        sim.setSpaceSwitchBehavior(spaceSwitchBehavior)
        if newScale != scale {
            sim.setScale(newScale)
            scale = newScale
            keepPosition = panel.frame.origin
            panel.detachFromOverlay()
            panel.orderOut(nil)
            buildPanel()
            keepPosition = nil
        } else if spaceModeChanged, hasHatched, !sim.state.hidden {
            spaceTracker.prime()
            showPanelForCurrentSpaceMode()
        }
        store.save(sim.state)
    }

    /// Quit and come back as an egg. Confirmed by the human before it gets here.
    private func startOver() {
        sim.setResetOnNextLaunch(true)
        store.save(sim.state)
        do {
            try Relaunch.afterQuitting()
        } catch {
            sim.setResetOnNextLaunch(false)
            store.save(sim.state)
            let alert = NSAlert()
            alert.messageText = "Coco could not restart"
            alert.informativeText = "\(error.localizedDescription)\n\nNothing has been changed."
            alert.runModal()
            return
        }
        NSApp.terminate(nil)
    }

    private func showPanelForCurrentSpaceMode() {
        switch sim.spaceSwitchBehavior {
        case .flyIn:
            panel.showOnActiveSpace()
        case .stayFixed:
            panel.showPinnedOverlay()
        }
    }

    // MARK: - Updates

    /// Ad-hoc signed updates change the app's cdhash, which can invalidate a prior
    /// SMAppService registration. Re-register silently then, and only then: at any other
    /// launch a missing registration is the human's own choice in System Settings.
    private func syncLaunchAtLogin() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let version = updater.currentVersion.description
        if LoginItem.shouldRegisterAgain(wanted: sim.state.launchAtLogin,
                                         isNewVersion: sim.state.loginItemVersion != version,
                                         status: SMAppService.mainApp.status) {
            // If it fails, nothing is noted and the next launch tries again.
            do { try SMAppService.mainApp.register() } catch { return }
        }
        sim.noteLoginItem(isOn: LoginItem.isWanted(sim.state.launchAtLogin,
                                                   status: SMAppService.mainApp.status),
                          version: version)
        store.save(sim.state)
    }

    private func configureUpdateSchedule() {
        updater.configureSchedule(mode: sim.state.effectiveUpdateMode) { [weak self] in
            self?.checkForUpdates(userInitiated: false)
        }
    }

    /// The "what's new" card does not count: only closing it marks it as read, so it comes
    /// back after the restart. Nor does a call while she is paused: nobody sees her, and
    /// only the loop would notice that the call has ended.
    private var canRunBackgroundUpdate: Bool {
        hasHatched && !isDragging && interactionKind == nil && !sim.isFocusing
            && (!pauseReasons.isEmpty || !driver.isOnCall)
            && !view.isHandingOver && !fileCatcher.isFileComing
            && !birthdayLetter.isOnScreen && !settings.isInUse
    }

    /// At launch: what became of the update that restarted her, if one did.
    private func noteUpdateOutcome() {
        if let version = updater.failedVersion, version > updater.currentVersion {
            setUpdateProblem(UpdateProblem(
                version: version,
                message: "Update failed: Coco \(version) could not be installed.",
                retryAfter: Date() + AppUpdater.periodicCheckInterval))
        } else if sim.state.updateProblem?.isSettled(by: updater.currentVersion) == true {
            setUpdateProblem(nil)
        }
    }

    private func setUpdateProblem(_ problem: UpdateProblem?) {
        if sim.state.updateProblem != problem {
            sim.setUpdateProblem(problem)
            store.save(sim.state)
        }
        showUpdateProblem()
    }

    /// Where she is comes first: until that changes, no update can work.
    private func showUpdateProblem() {
        if let problem = updater.locationProblem {
            let reason = problem.localizedDescription
            settings.setUpdateProblem("Can't update: " + reason.prefix(1).lowercased() + reason.dropFirst())
        } else {
            settings.setUpdateProblem(sim.state.updateProblem?.message)
        }
    }

    /// Shown only to who asked, but remembered for who asks halfway through.
    private func setUpdateStatus(_ text: String, checking: Bool) {
        updateStatus = text
        if userAskedForUpdate { settings.setUpdateStatus(text, checking: checking) }
    }

    private func checkForUpdates(userInitiated: Bool) {
        if userInitiated {
            userAskedForUpdate = true
            if isUpdating {
                // Theirs from now on: changing the mode no longer abandons it.
                updater.untrackBackgroundTask()
                settings.setUpdateStatus(updateStatus, checking: true)
                return
            }
        } else {
            guard !isUpdating, updater.isCheckDue, canRunBackgroundUpdate else { return }
        }

        isUpdating = true
        setUpdateStatus("Checking for updates…", checking: true)
        let task = Task { @MainActor [weak self] in
            await self?.runUpdate()
            guard let self else { return }
            // Asked for just after a change of mode had abandoned it.
            let startAgain = Task.isCancelled && self.userAskedForUpdate
            self.isUpdating = false
            self.userAskedForUpdate = false
            if startAgain { self.checkForUpdates(userInitiated: true) }
        }
        if !userInitiated { updater.trackBackgroundTask(task) }
    }

    private func runUpdate() async {
        let release: ReleaseInfo
        do {
            let result = try await updater.checkForUpdates()
            guard !Task.isCancelled else { return }
            switch result {
            case .upToDate(let version), .noReleasesPublished(let version):
                updater.noteCompletedCheck()
                setUpdateProblem(nil)
                setUpdateStatus("Coco \(version) is up to date.", checking: false)
                return
            case .updateAvailable(let found):
                release = found
            }
        } catch {
            guard !Task.isCancelled else { return }
            // Still due, so it is tried again in a few minutes.
            NSLog("Coco updater: \(error.localizedDescription)")
            setUpdateStatus(error.localizedDescription, checking: false)
            return
        }

        setUpdateStatus("Coco \(release.version) is available.", checking: false)
        guard updater.locationProblem == nil else {
            updater.noteCompletedCheck()
            showUpdateProblem()
            return
        }
        guard userAskedForUpdate || mayInstallInBackground(release) else { return }
        if userAskedForUpdate || sim.state.effectiveUpdateMode == .askBeforeUpdating {
            guard confirmInstall(of: release) else {
                updater.noteCompletedCheck()
                return
            }
            userAskedForUpdate = true
            updater.untrackBackgroundTask()
        }
        await downloadAndInstall(release)
    }

    private func mayInstallInBackground(_ release: ReleaseInfo) -> Bool {
        let mode = sim.state.effectiveUpdateMode
        let isHeldBack = sim.state.updateProblem?.holdsBack(release.version) == true
        let isPutOff = mode == .askBeforeUpdating
            && updater.skippedVersionThisSession == release.version
        if mode == .manual || isHeldBack || isPutOff {
            updater.noteCompletedCheck()
            return false
        }
        // Not a good moment: the check stays due.
        return canRunBackgroundUpdate
    }

    private func confirmInstall(of release: ReleaseInfo) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Coco \(release.version) is available"
        var details = "You are currently running Coco \(updater.currentVersion)."
        if !release.notes.isEmpty {
            let preview = release.notes.count > 280
                ? String(release.notes.prefix(280)) + "…"
                : release.notes
            details += "\n\n\(preview)"
        }
        alert.informativeText = details
        alert.addButton(withTitle: "Update and Restart")
        alert.addButton(withTitle: "Later")

        if alert.runModal() == .alertFirstButtonReturn { return true }
        updater.skippedVersionThisSession = release.version
        return false
    }

    private func downloadAndInstall(_ release: ReleaseInfo) async {
        setUpdateStatus("Downloading Coco \(release.version)…", checking: true)
        do {
            let staged = try await updater.downloadAndVerify(release)
            if Task.isCancelled || !(userAskedForUpdate || canRunBackgroundUpdate) {
                try? FileManager.default.removeItem(at: staged.stagingDir)
                return
            }
            setUpdateStatus("Installing Coco \(release.version)…", checking: true)
            try updater.installAndRelaunch(stagedApp: staged.appURL,
                                           stagingDir: staged.stagingDir,
                                           version: release.version) {
                interaction.finish()
                sim.advance(to: Date())
                store.save(sim.state)
            }
        } catch {
            guard !Task.isCancelled else { return }
            NSLog("Coco updater install failed: \(error.localizedDescription)")
            setUpdateStatus("", checking: false)
            setUpdateProblem(UpdateProblem(version: release.version, error: error))
            guard userAskedForUpdate else { return }
            let alert = NSAlert()
            alert.messageText = "Could not install Coco \(release.version)"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Open Release Page")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(release.htmlURL)
            }
        }
    }

    // MARK: - Loop

    /// Swap the timer rather than checking a flag inside it: a sleeping bird should not
    /// wake the CPU ten times a second to decide it has nothing to do.
    ///
    /// `.common` rather than `scheduledTimer`, which is the default mode alone. An open
    /// menu puts the run loop in event-tracking mode, and a default-mode timer stops
    /// dead for as long as it is up: Coco froze mid-step every time her own menubar was
    /// opened, which is precisely when someone is looking at her.
    private func retime(to hz: Double) {
        guard pauseReasons.isEmpty else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard hz != runningHz || timer == nil else { return }
        runningHz = hz
        timer?.invalidate()
        let ticker = Timer(timeInterval: 1 / hz, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func step() {
        guard pauseReasons.isEmpty else {
            timer?.invalidate()
            timer = nil
            return
        }
        ticks += 1
        let now = Date()
        let dt = 1 / runningHz
        letGoIfReleasedUnseen(dt: dt)

        if ticks % Int(runningHz) == 0 {
            // Wake from an idle nap before advancing so returning right as Focus expires
            // still delivers the break celebration.
            updateNapFromMachineIdle(now: now)
            sim.advance(to: now)
            updateSystemActivity()
            if sim.consumeFocusCompletion() {
                interaction.finish()
                driver.completeFocus(now: now, in: currentHabitat())
            }
            updateFocusDisplay(now: now)
            showMood()
        } else if menuIsOpen {
            updateFocusMenuItem(now: now)
        }
        if ticks % Int(runningHz * 60) == 0 {
            // A force-quit or a crash should cost a minute of Coco's life, not all of it.
            store.save(sim.state)
        }

        let screen = currentVisibleFrame()
        let observerMode: WindowObserver.Mode
        if isDragging || interactionKind != nil {
            observerMode = .paused
        } else if driver.needsLivePerchTracking {
            observerMode = .activePerch
        } else {
            observerMode = .idle
        }
        driver.availablePerches = windowObserver.refreshIfNeeded(now: now, mode: observerMode)
        updateInteraction(dt: dt, screen: screen)
        updateAttention(dt: dt)
        driver.tick(dt: dt, now: now, cursor: NSEvent.mouseLocation,
                    screen: interactionKind == nil ? currentHabitat() : screen)
        if driver.isAirborne { sim.spendFlightEnergy(seconds: dt) }

        if driver.behaviour == .sleeping {
            particles.breatheZzz(dt: dt, at: emissionPoint)
        } else {
            particles.stopZzz()
        }
        let hadParticles = !view.particles.isEmpty
        particles.advance(dt: dt)
        if hadParticles || !particles.particles.isEmpty {
            view.particles = particles.particles
            view.needsDisplay = true
        }

        if view.sprite?.name != driver.frame.name { view.sprite = driver.frame }
        view.facingRight = driver.facingRight
        view.packetRect = driver.packetRect

        let origin = driver.displayPosition
        if origin != panel.frame.origin { panel.setFrameOrigin(origin) }

        updateClickThrough()
        retime(to: targetTickHz())
    }

    /// Screen currently containing Coco's drawn body (supports multi-monitor and negative
    /// coordinates reliably, even when dragged across displays or flying in from off-screen).
    /// `nil` only while no display is connected at all.
    private func currentScreen() -> NSScreen? {
        let anchor = driver.screenAnchorPoint
        if let containing = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) {
            return containing
        }
        return panel.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// The area clear of the menu bar and the Dock, where the games are played. Remembered from the last time there was a display: with the
    /// only monitor unplugged she carries on where she was rather than crashing.
    private func currentVisibleFrame() -> NSRect {
        if let frame = currentScreen()?.visibleFrame { lastVisibleFrame = frame }
        return lastVisibleFrame
    }

    private var lastVisibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)

    /// Where Coco lives the rest of the time: down to the real bottom edge of the screen,
    /// beside the Dock. Keeping off the Dock itself is the driver's job.
    private static func habitat(of screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        return NSRect(x: visible.minX, y: screen.frame.minY,
                      width: visible.width, height: visible.maxY - screen.frame.minY)
    }

    private func currentHabitat() -> NSRect {
        currentScreen().map(Self.habitat(of:)) ?? lastVisibleFrame
    }

    /// Horizontal edges of `screen` that are true outer monitor bezels rather than
    /// shared borders with an adjacent display.
    private func openHorizontalEdges(for screen: NSScreen) -> Set<Perches.Edge> {
        let frame = screen.frame
        let others = NSScreen.screens.filter { $0 != screen }
        let tolerance: CGFloat = 2
        let leftBlocked = others.contains { other in
            let verticallyOverlaps = other.frame.maxY > frame.minY && other.frame.minY < frame.maxY
            return verticallyOverlaps && abs(other.frame.maxX - frame.minX) <= tolerance
        }
        let rightBlocked = others.contains { other in
            let verticallyOverlaps = other.frame.maxY > frame.minY && other.frame.minY < frame.maxY
            return verticallyOverlaps && abs(other.frame.minX - frame.maxX) <= tolerance
        }
        var edges: Set<Perches.Edge> = []
        if !leftBlocked { edges.insert(.left) }
        if !rightBlocked { edges.insert(.right) }
        return edges
    }

    private func handleActiveSpaceDidChange() {
        guard let screen = currentScreen() else { return }
        let directionEdge = spaceTracker.entryEdge(for: screen)

        guard hasHatched, !sim.state.hidden, pauseReasons.isEmpty else { return }

        if sim.spaceSwitchBehavior == .stayFixed {
            let now = Date()
            windowObserver.markDirty(environmentChanged: true)
            driver.availablePerches = windowObserver.refreshIfNeeded(now: now, mode: .activePerch)
            if !panel.isPinnedInOverlaySpace {
                panel.showPinnedOverlay()
            }
            return
        }

        // Ignore notifications where Coco is already on the active Space (e.g. entering
        // and cancelling Mission Control, or switching Spaces on a different monitor).
        guard !panel.isOnActiveSpace || panel.usingAllSpacesFallback else { return }

        if isDragging {
            panel.orderOut(nil)
            panel.showOnActiveSpace()
            return
        }

        interaction.finish()
        let now = Date()
        windowObserver.markDirty(environmentChanged: true)
        driver.availablePerches = windowObserver.refreshIfNeeded(now: now, mode: .activePerch)

        let arrival = driver.arriveOnNewSpace(visibleScreen: Self.habitat(of: screen),
                                              fullScreen: screen.frame,
                                              entryEdge: directionEdge,
                                              openEdges: openHorizontalEdges(for: screen),
                                              cursor: NSEvent.mouseLocation)

        if case .flyIn = arrival {
            particles.clear()
            view.particles = []
        }

        panel.orderOut(nil)
        view.sprite = driver.frame
        view.facingRight = driver.facingRight
        view.display()
        panel.setFrameOrigin(driver.displayPosition)

        switch arrival {
        case .flyIn(_, let needsEdgeFade):
            panel.showOnActiveSpace(fadeInDuration: needsEdgeFade ? 0.16 : nil)
        case .fadeIn:
            panel.showOnActiveSpace(fadeInDuration: 0.30)
        case .instant:
            panel.showOnActiveSpace()
        }
        retime(to: targetTickHz())
    }

    /// Just above and beside her head, on whichever side she is facing, in stage
    /// pixels. Particles rise from here into the headroom.
    private var emissionPoint: CGPoint { driver.emissionPoint }

    /// Music to dance to, and calls to keep out of the way of.
    private func updateSystemActivity() {
        systemActivity.refresh(watchMusic: sim.state.effectiveDancesToMusic,
                               watchCamera: sim.state.effectiveQuietDuringCalls)
        driver.isMusicPlaying = systemActivity.isMusicPlaying
        guard systemActivity.isCameraOn != driver.isOnCall else { return }
        if systemActivity.isCameraOn {
            windowObserver.markDirty()
            driver.availablePerches = windowObserver.refreshIfNeeded(now: Date(), mode: .activePerch)
            driver.beginCall(in: currentHabitat(), midGame: interactionKind != nil)
        } else {
            driver.endCall()
        }
    }

    /// No permissions needed for this — unlike anything that inspects other apps.
    private func updateNapFromMachineIdle(now: Date) {
        let anyEvent = CGEventType(rawValue: ~0)!
        let systemIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyEvent)
        // Clamp against time since last resume so waking from standby/lock never
        // immediately naps Coco because the OS idle counter includes sleep duration.
        let sinceResume = resumedAt.map { max(0, now.timeIntervalSince($0)) } ?? .infinity
        let effectiveIdle = min(systemIdle, sinceResume)
        if effectiveIdle >= Self.idleNapSeconds {
            sim.machineWentIdle()
        } else if systemIdle < Self.idleNapSeconds {
            sim.humanReturned()
        }
    }

    /// hitTest cannot pass a click to another application — only ignoresMouseEvents can.
    /// So the window is transparent to the mouse except on Coco's drawn pixels (and always
    /// click-through while an interaction prop like food, hoop, or berry is active so she
    /// never steals clicks meant for feeding or tossing).
    private func updateClickThrough() {
        guard !isDragging, !view.isHandingOver else { return }
        if interactionKind != nil {
            panel.ignoresMouseEvents = true
            return
        }
        let mouse = NSEvent.mouseLocation
        let frame = panel.frame
        guard frame.contains(mouse) else {
            panel.ignoresMouseEvents = true
            return
        }
        // A drag is for the catcher, which lies over her.
        if fileCatcher.isWatching {
            panel.ignoresMouseEvents = true
            return
        }
        if view.isOnPacket(CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)) {
            panel.ignoresMouseEvents = false
            return
        }
        let s = renderScale
        var x = Int((mouse.x - frame.minX) / s)
        // Stage rows run top-down, and the sprite starts below the particle headroom.
        let y = Int((frame.maxY - mouse.y) / s) - Canvas.particleHeadroom
        // The mask is stored facing right, so mirror the lookup when she faces left.
        if !driver.facingRight { x = Canvas.width - 1 - x }
        // One mask now, not two: the hat is drawn into the frame, so it is part of
        // Coco's own alpha and the pixels under it are hers to click.
        // A little slack around her outline. Hitting the exact pixel of a thin tail or
        // a foot is a game of its own, and the window is invisible either way.
        panel.ignoresMouseEvents = !(view.sprite?.isOpaque(x: x, y: y, slack: 3) ?? false)
    }

    // MARK: - Packet

    /// Asleep, away or in a game there is nobody to hold it out to.
    private var canTakeFiles: Bool { sim.canBeAsked && interactionKind == nil && !isDragging }

    private static let offeringDistance = 320.0
    private static let reachingDistance = 170.0
    private static let reachingPatience = 10.0

    /// She keeps still for a file on its way to her, and for a hand coming for the one she has.
    private func updateAttention(dt: Double) {
        let mouse = NSEvent.mouseLocation, bird = driver.bodyCentre
        // The whole of her, wings and air included: a file is dropped on a bird, not a pixel.
        let buttonDown = NSEvent.pressedMouseButtons & 1 != 0
        view.waitForAnswer(dt: dt, buttonDown: buttonDown)
        fileCatcher.update(buttonDown: buttonDown, mouse: mouse,
                           bird: CGRect(x: bird.x - 85, y: bird.y - 75, width: 170, height: 150),
                           reach: Self.offeringDistance, mine: isDragging || view.isHandingOver,
                           returning: view.isHandingOver)
        let distance = hypot(mouse.x - bird.x, mouse.y - bird.y)
        let isReaching = driver.isCarrying && distance < Self.reachingDistance
        secondsNearPacket = isReaching ? secondsNearPacket + dt : 0
        let isOffering = fileCatcher.isFileComing && canTakeFiles && distance < Self.offeringDistance
        let attends = isOffering || view.isHandingOver
            || (isReaching && secondsNearPacket < Self.reachingPatience)
        driver.attentionPoint = attends && interactionKind == nil ? mouse : nil
    }

    private func setPacket(_ packet: Packet?) {
        sim.packet = packet
        driver.isCarrying = packet != nil
        view.packetRect = driver.packetRect
        store.save(sim.state)
    }

    private let folderAccess = FolderAccess()

    /// Files macOS does not let her pass on stay with her. If there are no others, they are shown
    /// in Finder instead, to be taken there.
    private func filesToHandOver() -> [Packet.Found] {
        let found = locatePacket()
        guard !found.isEmpty else { return [] }
        let answers = folderAccess.allows(found.map(\.url), within: 0.3)
        let allowed = zip(found, answers).filter { $1 == true }.map(\.0)
        let refused = zip(found, answers).filter { $1 == false }.map(\.0.url)
        if allowed.count < found.count { particles.stagger(.refused, count: 2, at: emissionPoint) }
        if allowed.isEmpty, !refused.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(refused) }
        return allowed
    }

    /// She keeps what the drag did not carry, and says so if it is because she cannot find it.
    private func handedOver(_ taken: [Packet.Item]) {
        guard !taken.isEmpty, let packet = sim.packet else { return }
        let rest = packet.removing(taken)
        setPacket(rest)
        if let rest, rest.find().count < rest.items.count {
            particles.stagger(.refused, count: 2, at: emissionPoint)
        }
    }

    private func take(_ files: [URL]) {
        // Asked now, while it is plain what for, rather than when they want the file back.
        _ = folderAccess.allows(files, within: 0)
        if var packet = sim.packet {
            packet.add(files)
            setPacket(packet)
        } else if let packet = Packet(files: files) {
            setPacket(packet)
        }
        particles.stagger(.note, count: 2, at: emissionPoint)
    }

    /// The files that are still there. If none is, she has nothing to give and says so. She keeps
    /// the packet while any of them may only be on a disk that is not connected.
    private func locatePacket() -> [Packet.Found] {
        let files = sim.packet?.find() ?? []
        if files.isEmpty, let packet = sim.packet {
            particles.stagger(.refused, count: 2, at: emissionPoint)
            if packet.isGone { setPacket(nil) }
        }
        return files
    }

    private func showPacket() {
        let files = locatePacket().map(\.url)
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    /// Everything drawn of her outside her own frames. Green until she hatches, so that the
    /// menu bar does not give away what is in the egg.
    private func showPlumage() {
        let plumage = hasHatched ? sim.state.effectivePlumage : .green
        particles.plumage = plumage
        for (mood, art) in moodArt {
            let icon = plumage.dyed(art, sparingSpecks: true)
            icon.isTemplate = false
            moodIcons[mood.rawValue] = icon
        }
        lastShownMood = nil
        showMood()
    }

    private func showMood() {
        let mood = sim.mood
        guard mood != lastShownMood else { return }
        lastShownMood = mood
        statusItem.button?.image = moodIcons[mood.rawValue]
    }

    // MARK: - Interaction

    private func beginDrag() {
        guard hasHatched else { return }
        interaction.finish()
        isDragging = true
        let mouse = NSEvent.mouseLocation
        grabOffset = CGSize(width: mouse.x - panel.frame.minX, height: mouse.y - panel.frame.minY)
        driver.beginDrag()
    }

    private var grabOffset: CGSize?

    /// Absolute positioning: the point of Coco you grabbed stays under the pointer,
    /// however many events the system drops along the way.
    private func dragTo(_ mouse: NSPoint) {
        guard let offset = grabOffset else { return }
        let origin = NSPoint(x: mouse.x - offset.width, y: mouse.y - offset.height)
        // The driver thinks in feet, the window in frames, and they differ by the
        // margin kept below her for wingtips.
        driver.dragged(to: CGPoint(x: origin.x, y: origin.y + driver.floorOffset))
        panel.setFrameOrigin(origin)
    }

    /// The screen locked while she was held, and the lock screen kept the `mouseUp`. The wait is
    /// for the one that is only late.
    private func letGoIfReleasedUnseen(dt: Double) {
        guard isDragging, NSEvent.pressedMouseButtons & 1 == 0 else {
            secondsReleasedUnseen = 0
            return
        }
        secondsReleasedUnseen += dt
        guard secondsReleasedUnseen >= 0.5 else { return }
        secondsReleasedUnseen = 0
        isDragging = false
        grabOffset = nil
        if view.abandonPress() {
            windowObserver.markDirty()
            driver.availablePerches = windowObserver.refreshIfNeeded(now: Date(), mode: .activePerch)
            driver.endDrag(screen: currentHabitat())
        } else {
            driver.settle(screen: currentHabitat())
        }
    }

    private var secondsReleasedUnseen = 0.0

    /// Every path out of here must leave the dragged state. An early version only left
    /// it when the pet succeeded, so a refused pet froze Coco mid-air permanently.
    private func endDrag(wasClick: Bool) {
        guard hasHatched else { return }
        isDragging = false
        grabOffset = nil
        let screen = currentHabitat()

        guard wasClick else {
            windowObserver.markDirty()
            driver.availablePerches = windowObserver.refreshIfNeeded(now: Date(), mode: .activePerch)
            driver.endDrag(screen: screen)
            return
        }
        let outcome = sim.pet(at: Date())

        // The letter is offered on any stroke she is awake for, landed or not.
        //
        // It used to need a pet that counted, and that quietly gated the gift: petting
        // is capped at sixty an hour and each stroke is worth eight, so eight clicks on
        // the birthday put the letter out of reach for the rest of the hour — and the
        // birthday is exactly the day someone sits there stroking her. The cap is a
        // brake on a held-down mouse button farming affection; it has no business
        // deciding whether she can be given her present.
        if sim.isBirthday(on: Date()), outcome != .refused(.asleep) {
            birthdayLetter.offer(on: currentVisibleFrame())
        }

        if outcome == .done {
            driver.acceptPetting()
            if sim.isBirthday(on: Date()) {
                particles.burst(.confetti, count: 14, across: driver.confettiSource)
            } else {
                particles.stagger(.heart, count: 3, at: emissionPoint)
            }
            showMood()
        } else if outcome == .refused(.pettedEnough) {
            // She has had enough, and says so and leaves rather than standing there
            // refusing while the hand is still on top of her.
            particles.stagger(.refused, count: 2, at: emissionPoint)
            driver.flee(from: NSEvent.mouseLocation, in: screen)
        } else {
            // Refused too: ticket 10 turns that into her looking away. She settles
            // rather than leaving — `endDrag` is a bird getting out of a hand, and a
            // click that was never a drag has nothing to get out of.
            driver.settle(screen: screen)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        interaction.finish()
        panel?.detachFromOverlay()
        timer?.invalidate()
        timer = nil
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach {
            ws.removeObserver($0)
            NotificationCenter.default.removeObserver($0)
        }
        workspaceObservers.removeAll()
        let dnc = DistributedNotificationCenter.default()
        distributedObservers.forEach { dnc.removeObserver($0) }
        distributedObservers.removeAll()
        windowObserver.stop()
        updater.stopSchedule()
        // Quit within seconds of an update: she had started all the same.
        updater.confirmStarted()
        sim.advance(to: Date())
        store.save(sim.state)
    }
}

import AppKit
import ServiceManagement

/// When an update has cost Coco her login item, and when the human has taken it away.
enum LoginItem {
    static func shouldRegisterAgain(wanted: Bool, isNewVersion: Bool,
                                    status: SMAppService.Status) -> Bool {
        // `.requiresApproval` is the human's switch in System Settings, turned off.
        wanted && isNewVersion && status != .enabled && status != .requiresApproval
    }

    /// Whether she is still meant to start at login. An update can cost her the approval, and
    /// macOS reports that exactly like the human's switch: the wish is kept, and Settings
    /// says what is missing.
    static func isWanted(_ wanted: Bool, status: SMAppService.Status) -> Bool {
        status == .enabled || (wanted && status == .requiresApproval)
    }
}

/// Coco's settings.
///
/// A window, not a panel. Her own window is a non-activating `NSPanel` that can never
/// become key, and a window that cannot become key cannot hold a text insertion point
/// or take keyboard focus — so the settings cannot live there.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let monthPopup = NSPopUpButton()
    private let dayPopup = NSPopUpButton()
    private let plumagePopup = NSPopUpButton()
    private var plumageRow: NSStackView?
    private let focusDurationPopup = NSPopUpButton()
    private var focusDurationValues: [Int] = SavedState.focusDurationPresets
    private let spaceSwitchPopup = NSPopUpButton()
    private let musicCheck = NSButton(checkboxWithTitle: "Dance when music is playing",
                                      target: nil, action: nil)
    private let callsCheck = NSButton(checkboxWithTitle: "Keep still while the camera is on",
                                      target: nil, action: nil)
    private let loginCheck = NSButton(checkboxWithTitle: "Start Coco when I log in", target: nil, action: nil)
    private let approvalLabel = NSTextField(labelWithString: "Needs approval in System Settings")
    private let approvalButton = NSButton(title: "Open", target: nil, action: nil)
    private var approvalRow: NSStackView?
    private var wantsLogin = false
    private let updateModePopup = NSPopUpButton()
    private let checkUpdatesButton = NSButton(title: "Check for Updates…", target: nil, action: nil)
    private let versionLabel = NSTextField(labelWithString: "")
    private let updateStatusLabel = NSTextField(labelWithString: "")
    private let updateProblemLabel = NSTextField(labelWithString: "")
    private let startOverButton = NSButton(title: "Start Over…", target: nil, action: nil)

    /// Being used, not merely left open behind other windows.
    var isInUse: Bool { NSApp.isActive && (window?.isKeyWindow ?? false) }

    /// Called with the new state so the app can persist it and react.
    var onChange: ((_ month: Int?, _ day: Int?,
                    _ scale: Int, _ updateMode: UpdateMode, _ focusDurationMinutes: Int,
                    _ spaceSwitchBehavior: SpaceSwitchBehavior,
                    _ dancesToMusic: Bool, _ quietDuringCalls: Bool,
                    _ plumage: Plumage) -> Void)?
    /// Called only when the login box itself is used. The other settings say nothing about it.
    var onLaunchAtLoginChange: ((Bool) -> Void)?
    /// Called when the user clicks "Check for Updates…".
    var onCheckForUpdates: (() -> Void)?
    /// Called once the human has confirmed that Coco should start over.
    var onStartOver: (() -> Void)?

    func show(month: Int?, day: Int?, launchAtLogin: Bool, scale: Int,
              updateMode: UpdateMode,
              focusDurationMinutes: Int,
              spaceSwitchBehavior: SpaceSwitchBehavior,
              dancesToMusic: Bool, quietDuringCalls: Bool,
              plumage: Plumage, hasHatched: Bool,
              version: String) {
        if window == nil { build() }
        monthPopup.selectItem(at: month ?? 0)      // index 0 is "Not set"
        rebuildDays()
        if let day { dayPopup.selectItem(at: day - 1) }
        plumagePopup.selectItem(at: Plumage.allCases.firstIndex(of: plumage) ?? 0)
        // While she is in the egg her colour is still a surprise.
        plumageRow?.isHidden = !hasHatched
        rebuildFocusDurations(selecting: focusDurationMinutes)
        spaceSwitchPopup.selectItem(at: SpaceSwitchBehavior.allCases.firstIndex(of: spaceSwitchBehavior) ?? 0)
        musicCheck.state = dancesToMusic ? .on : .off
        callsCheck.state = quietDuringCalls ? .on : .off
        wantsLogin = launchAtLogin
        showLoginStatus()
        updateModePopup.selectItem(at: UpdateMode.allCases.firstIndex(of: updateMode) ?? 0)
        versionLabel.stringValue = "Version \(version)"

        // The app is .accessory, so it has to ask for activation explicitly — otherwise
        // the window appears behind whatever the human was using.
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func setUpdateStatus(_ text: String, checking: Bool) {
        updateStatusLabel.stringValue = text
        updateStatusLabel.isHidden = text.isEmpty
        checkUpdatesButton.isEnabled = !checking
    }

    /// The one place that says an update could not be installed. Nil takes it away.
    func setUpdateProblem(_ text: String?) {
        updateProblemLabel.stringValue = text ?? ""
        updateProblemLabel.isHidden = text == nil
    }

    private func build() {
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 14
        content.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)

        let calendar = Calendar.current
        // "Not set" leads the list so that merely opening this window cannot silently
        // choose a birthday. It did: any interaction wrote 1 January, because January
        // was the selected item of a popup nobody had touched.
        monthPopup.addItem(withTitle: "Not set")
        monthPopup.addItems(withTitles: calendar.monthSymbols)
        monthPopup.target = self
        monthPopup.action = #selector(monthChanged)
        dayPopup.target = self
        dayPopup.action = #selector(changed)

        let birthdayRow = NSStackView(views: [label("Birthday"), monthPopup, dayPopup])
        birthdayRow.spacing = 8

        plumagePopup.addItems(withTitles: Plumage.allCases.map(\.displayName))
        plumagePopup.target = self
        plumagePopup.action = #selector(changed)
        let plumageRow = NSStackView(views: [label("Feathers"), plumagePopup])
        plumageRow.spacing = 8
        self.plumageRow = plumageRow

        focusDurationPopup.target = self
        focusDurationPopup.action = #selector(changed)
        let focusRow = NSStackView(views: [label("Focus"), focusDurationPopup])
        focusRow.spacing = 8

        spaceSwitchPopup.addItems(withTitles: [
            "Stay fixed on screen",
            "Fly in on switch",
        ])
        spaceSwitchPopup.target = self
        spaceSwitchPopup.action = #selector(changed)
        let spaceSwitchRow = NSStackView(views: [label("Desktops"), spaceSwitchPopup])
        spaceSwitchRow.spacing = 8

        musicCheck.target = self
        musicCheck.action = #selector(changed)
        callsCheck.target = self
        callsCheck.action = #selector(changed)

        loginCheck.target = self
        loginCheck.action = #selector(loginChanged)
        approvalLabel.font = .systemFont(ofSize: 11)
        approvalLabel.textColor = .secondaryLabelColor
        approvalButton.bezelStyle = .rounded
        approvalButton.controlSize = .small
        approvalButton.target = self
        approvalButton.action = #selector(openLoginItems)
        let approvalRow = NSStackView(views: [approvalLabel, approvalButton])
        approvalRow.spacing = 8
        approvalRow.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        self.approvalRow = approvalRow

        updateModePopup.addItems(withTitles: [
            "Automatic",
            "Ask before updating",
            "Manual only",
        ])
        updateModePopup.target = self
        updateModePopup.action = #selector(changed)
        let updatesRow = NSStackView(views: [label("Updates"), updateModePopup])
        updatesRow.spacing = 8

        checkUpdatesButton.bezelStyle = .rounded
        checkUpdatesButton.target = self
        checkUpdatesButton.action = #selector(checkUpdatesClicked)
        versionLabel.font = .systemFont(ofSize: 11)
        versionLabel.textColor = .secondaryLabelColor
        let checkRow = NSStackView(views: [label(""), checkUpdatesButton, versionLabel])
        checkRow.spacing = 8
        checkRow.alignment = .centerY

        updateStatusLabel.font = .systemFont(ofSize: 11)
        updateStatusLabel.textColor = .secondaryLabelColor
        updateStatusLabel.lineBreakMode = .byWordWrapping
        updateStatusLabel.maximumNumberOfLines = 2
        updateStatusLabel.isHidden = true

        updateProblemLabel.font = .systemFont(ofSize: 11)
        updateProblemLabel.textColor = .systemRed
        updateProblemLabel.lineBreakMode = .byWordWrapping
        updateProblemLabel.maximumNumberOfLines = 3
        updateProblemLabel.preferredMaxLayoutWidth = 380
        updateProblemLabel.isHidden = updateProblemLabel.stringValue.isEmpty

        startOverButton.bezelStyle = .rounded
        startOverButton.target = self
        startOverButton.action = #selector(startOverClicked)
        let resetNote = NSTextField(labelWithString:
            "Forgets everything and hatches again, with her bars full.")
        resetNote.font = .systemFont(ofSize: 11)
        resetNote.textColor = .secondaryLabelColor

        let updateRule = NSBox()
        updateRule.boxType = .separator
        let resetRule = NSBox()
        resetRule.boxType = .separator

        content.addArrangedSubview(birthdayRow)
        content.addArrangedSubview(plumageRow)
        content.addArrangedSubview(focusRow)
        content.addArrangedSubview(spaceSwitchRow)
        content.addArrangedSubview(musicCheck)
        content.addArrangedSubview(callsCheck)
        content.addArrangedSubview(loginCheck)
        content.addArrangedSubview(approvalRow)
        content.addArrangedSubview(updateRule)
        content.addArrangedSubview(updatesRow)
        content.addArrangedSubview(checkRow)
        content.addArrangedSubview(updateStatusLabel)
        content.addArrangedSubview(updateProblemLabel)
        content.addArrangedSubview(resetRule)
        content.addArrangedSubview(startOverButton)
        content.addArrangedSubview(resetNote)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 340),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "Coco"
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.alignment = .right
        field.widthAnchor.constraint(equalToConstant: 70).isActive = true
        return field
    }

    /// Day counts differ by month, and a birthday set to 31 February should not be
    /// selectable at all.
    private func rebuildDays() {
        let month = monthPopup.indexOfSelectedItem
        guard month > 0 else {
            dayPopup.removeAllItems()
            dayPopup.isEnabled = false
            return
        }
        dayPopup.isEnabled = true
        let previous = dayPopup.indexOfSelectedItem
        var comps = DateComponents()
        comps.year = 2024                    // a leap year, so 29 February is offered
        comps.month = month
        let calendar = Calendar.current
        let days = calendar.range(of: .day, in: .month,
                                  for: calendar.date(from: comps) ?? Date())?.count ?? 31
        dayPopup.removeAllItems()
        dayPopup.addItems(withTitles: (1...days).map(String.init))
        dayPopup.selectItem(at: min(max(previous, 0), days - 1))
    }

    private func rebuildFocusDurations(selecting minutes: Int) {
        var values = SavedState.focusDurationPresets
        if !values.contains(minutes) {
            values.append(minutes)
            values.sort()
        }
        focusDurationValues = values
        focusDurationPopup.removeAllItems()
        focusDurationPopup.addItems(withTitles: values.map { "\($0) min" })
        let idx = values.firstIndex(of: minutes) ?? 0
        focusDurationPopup.selectItem(at: idx)
    }

    @objc private func monthChanged() {
        rebuildDays()
        changed()
    }

    @objc private func checkUpdatesClicked() {
        onCheckForUpdates?()
    }

    @objc private func startOverClicked() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Start over with a new egg?"
        alert.informativeText = "Coco will forget everything, including her settings, and restart. This cannot be undone. Files she is looking after stay where they are."
        let confirm = alert.addButton(withTitle: "Start Over")
        confirm.hasDestructiveAction = true
        // Not on Return: this must be meant.
        confirm.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { onStartOver?() }
    }

    /// Only the box itself registers or unregisters her: any other setting leaves alone what
    /// the human may have chosen in System Settings.
    @objc private func loginChanged() {
        let wanted = loginCheck.state == .on
        applyLaunchAtLogin(wanted)
        wantsLogin = LoginItem.isWanted(wanted, status: SMAppService.mainApp.status)
        showLoginStatus()
        onLaunchAtLoginChange?(wantsLogin)
    }

    /// The box says what macOS will do, not what was last asked of it. Asked for but not
    /// approved, it stays on and says what is missing.
    private func showLoginStatus() {
        let status = SMAppService.mainApp.status
        loginCheck.state = LoginItem.isWanted(wantsLogin, status: status) ? .on : .off
        approvalRow?.isHidden = !(wantsLogin && status == .requiresApproval)
    }

    @objc private func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    /// The human may be back from System Settings.
    func windowDidBecomeKey(_ notification: Notification) { showLoginStatus() }

    @objc private func changed() {
        let month = monthPopup.indexOfSelectedItem
        let isSet = month > 0 && dayPopup.indexOfSelectedItem >= 0
        let modeIndex = max(0, min(updateModePopup.indexOfSelectedItem, UpdateMode.allCases.count - 1))
        let mode = UpdateMode.allCases[modeIndex]
        let focusIndex = max(0, min(focusDurationPopup.indexOfSelectedItem, focusDurationValues.count - 1))
        let focusMinutes = focusDurationValues[focusIndex]
        let spaceIndex = max(0, min(spaceSwitchPopup.indexOfSelectedItem, SpaceSwitchBehavior.allCases.count - 1))
        let spaceBehavior = SpaceSwitchBehavior.allCases[spaceIndex]
        onChange?(isSet ? month : nil,
                  isSet ? dayPopup.indexOfSelectedItem + 1 : nil,
                  // One size now: she is stored at the size she is shown at, so there
                  // is nothing to multiply and nothing to choose between.
                  1,
                  mode,
                  focusMinutes,
                  spaceBehavior,
                  musicCheck.state == .on,
                  callsCheck.state == .on,
                  Plumage.allCases[max(0, plumagePopup.indexOfSelectedItem)])
    }

    /// Verified to work with an ad-hoc signature — the API requires a valid signature,
    /// and ad-hoc is one; only LaunchDaemons additionally require notarization.
    private func applyLaunchAtLogin(_ enabled: Bool) {
        if enabled, SMAppService.mainApp.status == .requiresApproval {
            askForApproval()
            return
        }
        do {
            if enabled {
                guard SMAppService.mainApp.status != .enabled else { return }
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval { askForApproval() }
            } else {
                guard [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) else { return }
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Never fail silently here: the whole point of the gift is that she comes
            // back after a restart, and a quiet failure is discovered months later.
            if enabled, SMAppService.mainApp.status == .requiresApproval {
                askForApproval()
                return
            }
            let alert = NSAlert()
            alert.messageText = "Coco could not change the login setting"
            alert.informativeText = "\(error.localizedDescription)\n\nThis usually means Coco is not in the Applications folder. Move her there and try again."
            alert.runModal()
        }
    }

    /// Turned off in System Settings, she can only be turned on again there.
    private func askForApproval() {
        let alert = NSAlert()
        alert.messageText = "Coco is turned off in System Settings"
        alert.informativeText = "To let her start when you log in, turn her on under General > Login Items."
        alert.addButton(withTitle: "Open Login Items")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
    }
}
